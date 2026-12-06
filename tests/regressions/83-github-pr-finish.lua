-- #83: finishing a task via GitHub PR review and merge: enablement gating, PR creation/update,
-- issue linking, tab closing, PR sync (merged/closed), persistence, and panel rendering.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-83" })
local core = require("taskbay.core")
local remote = require("taskbay.remote")
local tasks = require("taskbay.store")
local ui = require("taskbay.ui")

T.snacks()
core.setup()

-- Set up an offline gh_stub.py on PATH and a bare origin remote for real git push.
local plugin = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local stub_dir = T.temp .. "/gh"
local bin_dir = T.temp .. "/bin"
vim.fn.mkdir(stub_dir, "p")
vim.fn.mkdir(bin_dir, "p")
local state_file = stub_dir .. "/issues.json"
local function write_gh_state(state)
  vim.fn.writefile({ vim.json.encode(state) }, state_file)
end
local function read_gh_state()
  return vim.json.decode(table.concat(vim.fn.readfile(state_file), "\n"))
end
write_gh_state({
  issues = {
    ["42"] = {
      number = 42, title = "Linked issue", body = "Fix it.", state = "OPEN",
      url = "https://github.com/octo/project/issues/42",
      labels = {}, assignees = {}, comments = {},
    },
  },
  prs = {},
})
vim.fn.writefile({
  "#!/bin/sh",
  'exec python3 ' .. vim.fn.shellescape(plugin .. "/tests/fixtures/gh_stub.py") .. ' "$@"',
}, bin_dir .. "/gh")
vim.uv.fs_chmod(bin_dir .. "/gh", 493)
vim.env.GH_STUB_DIR = stub_dir
vim.env.PATH = bin_dir .. ":" .. vim.env.PATH

local origin = T.temp .. "/origin.git"
assert(vim.system({ "git", "init", "--bare", origin }):wait().code == 0)

local repository = T.create_repository("repo")
local root = core.real(repository.root)
assert(vim.system({ "git", "-C", root, "remote", "add", "origin", origin }):wait().code == 0)
assert(vim.system({ "git", "-C", root, "push", "-u", "origin", "main" }):wait().code == 0)
vim.cmd.cd(vim.fn.fnameescape(root))

local function read_calls()
  local path = stub_dir .. "/calls.jsonl"
  if not vim.uv.fs_stat(path) then return {} end
  return vim.tbl_map(vim.json.decode, vim.fn.readfile(path))
end

T.case("gating: remote_enabled, finish_mode validation, and offline fallback", function()
  local ws = T.prepare(repository, "Gated task")
  core.open(ws)
  local task_tab = vim.api.nvim_get_current_tabpage()

  -- 1. remote_enabled = false: only local merge is offered.
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = false, finish_mode = "ask" })
  local seen_choices
  local orig_choose = core.choose
  core.choose = function(choices, message)
    seen_choices = choices
    return "Cancel"
  end
  T.await(function() core.finish(ws) end)
  core.choose = orig_choose
  assert(vim.deep_equal(seen_choices, { "Cancel", "Commit and merge" }), vim.inspect(seen_choices))
  assert(vim.api.nvim_tabpage_is_valid(task_tab))

  -- 2. finish_mode = "pr" with remote_enabled = false errors clearly.
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = false, finish_mode = "pr" })
  local ok, err = pcall(T.await, function() core.finish(ws) end)
  assert(not ok and tostring(err):find("GitHub integration is disabled", 1, true), tostring(err))

  -- 3. Invalid finish_mode is rejected.
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { finish_mode = "invalid" })
  local ok_bad, err_bad = pcall(core.settings)
  assert(not ok_bad and tostring(err_bad):find("finish_mode", 1, true), tostring(err_bad))

  -- 4. remote_enabled = true but gh fails (e.g. non-GitHub repo): ask mode falls back to local only.
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "ask" })
  local orig_gh_dir = vim.env.GH_STUB_DIR
  vim.env.GH_STUB_DIR = T.temp .. "/missing-gh"
  core.choose = function(choices)
    seen_choices = choices
    return "Cancel"
  end
  T.await(function() core.finish(ws) end)
  core.choose = orig_choose
  vim.env.GH_STUB_DIR = orig_gh_dir
  assert(vim.deep_equal(seen_choices, { "Cancel", "Commit and merge" }), vim.inspect(seen_choices))
end)

T.case("finish via PR pushes branch, creates PR with linked issue, closes tab, and updates on re-finish", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "ask" })
  local ws = T.prepare(repository, "PR workflow")
  -- Link workspace's task to GitHub issue #42.
  local meta = tasks.get_meta(ws)
  meta.origin = "github.com/octo/project#42"
  tasks.set_meta(ws, meta)

  core.open(ws)
  local task_tab = vim.api.nvim_get_current_tabpage()
  T.write(ws.path .. "/feature.txt", { "v1" })

  -- Finish with "Commit, push and open PR".
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  T.messages = {}
  T.await(function() core.finish(ws) end)

  assert(not ws.finished, "PR creation must not mark task finished before PR is merged")
  assert(core.status(ws) == "in review", "Status must be 'in review', got: " .. core.status(ws))
  assert(type(ws.pr) == "table" and ws.pr.number == 1 and ws.pr.state == "open", vim.inspect(ws.pr))
  assert(ws.pr.url == "https://github.com/octo/project/pull/1", vim.inspect(ws.pr))
  assert(not vim.api.nvim_tabpage_is_valid(task_tab), "Task tab must close after opening PR")
  assert(vim.api.nvim_get_current_tabpage() ~= task_tab)

  -- Verify PR body in stub includes "Closes #42" and branch was pushed to origin.
  local st = read_gh_state()
  assert(st.prs["1"].body:find("Closes #42", 1, true), st.prs["1"].body)
  assert(vim.system({ "git", "-C", origin, "rev-parse", "--verify", ws.branch }):wait().code == 0,
    "Branch must be pushed to origin")

  -- Panel shows "in review" and "PR #1".
  ui.dashboard()
  T.sleep(100)
  local panel_lines = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  vim.cmd.close()
  assert(panel_lines:find("in review", 1, true) and panel_lines:find("PR #1", 1, true), panel_lines)

  -- Reopen task tab, make another edit, and finish with finish_mode = "pr" (only PR choice offered).
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { finish_mode = "pr" })
  core.open(ws)
  local task_tab_2 = vim.api.nvim_get_current_tabpage()
  T.write(ws.path .. "/feature.txt", { "v2" })
  local pr_choices
  local orig_choose = core.choose
  core.choose = function(choices)
    pr_choices = choices
    return choices[2]
  end
  T.await(function() core.finish(ws) end)
  core.choose = orig_choose

  assert(vim.deep_equal(pr_choices, { "Cancel", "Commit, push and open PR" }), vim.inspect(pr_choices))
  assert(not vim.api.nvim_tabpage_is_valid(task_tab_2), "Reopened tab must close after updating PR")
  assert(#vim.tbl_keys(read_gh_state().prs) == 1, "Must update existing PR, not create a second one")
end)

T.case("sync_issues / sync_prs marks merged PRs finished, closes tabs, and handles closed PRs", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "pr" })

  -- Reopen PR #1's tab and mark PR #1 MERGED on GitHub.
  local ws1
  for _, w in pairs(core.workspaces) do
    if w.pr and w.pr.number == 1 then ws1 = w end
  end
  assert(ws1, "PR #1 workspace must exist")
  core.open(ws1)
  local open_tab = vim.api.nvim_get_current_tabpage()

  local st = read_gh_state()
  st.prs["1"].state = "MERGED"
  write_gh_state(st)

  -- Also create a second PR that gets CLOSED without merging.
  local ws2 = T.prepare(repository, "Closed PR task")
  core.open(ws2)
  T.write(ws2.path .. "/closed.txt", { "x" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  T.await(function() core.finish(ws2) end)
  assert(ws2.pr and ws2.pr.number == 2)

  st = read_gh_state()
  st.prs["2"].state = "CLOSED"
  write_gh_state(st)

  -- Run remote.sync_issues() which runs asynchronously and syncs open PRs.
  T.choose({ { match = "Sync", answer = "Sync issues" } })
  T.messages = {}
  remote.sync_issues()
  assert(vim.wait(3000, function() return T.notified("Synced") end, 20), table.concat(T.messages, "\n"))

  assert(ws1.finished and ws1.pr.state == "merged" and core.status(ws1) == "finished",
    "Merged PR must mark workspace finished: " .. vim.inspect(ws1.pr))
  assert(not vim.api.nvim_tabpage_is_valid(open_tab), "Syncing a merged PR must close its open tab")

  assert(not ws2.finished and ws2.pr.state == "closed" and core.status(ws2) == "pr closed",
    "Closed-without-merge PR must show 'pr closed' and stay unfinished: " .. vim.inspect(ws2.pr))
end)

T.case("hardening: zero-commit PR refusal, non-fast-forward push, and cross-repo Closes", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "pr" })

  -- 1. Zero commits ahead of main: fails before pushing or creating a PR.
  local ws_empty = T.prepare(repository, "Empty PR")
  core.open(ws_empty)
  local empty_tab = vim.api.nvim_get_current_tabpage()
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  local ok_empty, err_empty = pcall(T.await, function() core.finish(ws_empty) end)
  assert(not ok_empty and tostring(err_empty):find("No commits on", 1, true), tostring(err_empty))
  assert(vim.api.nvim_tabpage_is_valid(empty_tab), "Empty PR refusal must keep tab open")

  -- 2. Cross-repo issue origin produces "Closes other/repo#99".
  local ws_cross = T.prepare(repository, "Cross repo link")
  local meta = tasks.get_meta(ws_cross)
  meta.origin = "github.com/other/repo#99"
  tasks.set_meta(ws_cross, meta)
  core.open(ws_cross)
  T.write(ws_cross.path .. "/cross.txt", { "cross" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  T.await(function() core.finish(ws_cross) end)
  local pr_num = ws_cross.pr.number
  local st = read_gh_state()
  assert(st.prs[tostring(pr_num)].body:find("Closes other/repo#99", 1, true), st.prs[tostring(pr_num)].body)

  -- 3. Diverged remote branch (non-fast-forward push) reports actionable error and keeps tab open.
  -- Advance the remote branch independently by cloning origin to a temp dir and pushing a commit.
  local other_clone = T.temp .. "/other-clone"
  assert(vim.system({ "git", "clone", "-b", ws_cross.branch, origin, other_clone }):wait().code == 0)
  assert(vim.system({ "git", "-C", other_clone, "config", "user.email", "t@t" }):wait().code == 0)
  assert(vim.system({ "git", "-C", other_clone, "config", "user.name", "t" }):wait().code == 0)
  T.write(other_clone .. "/remote.txt", { "remote" })
  assert(vim.system({ "git", "-C", other_clone, "add", "-A" }):wait().code == 0)
  assert(vim.system({ "git", "-C", other_clone, "commit", "-m", "remote commit" }):wait().code == 0)
  assert(vim.system({ "git", "-C", other_clone, "push", "origin", ws_cross.branch }):wait().code == 0)

  core.open(ws_cross)
  local cross_tab = vim.api.nvim_get_current_tabpage()
  T.write(ws_cross.path .. "/local.txt", { "local" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  local ok_push, err_push = pcall(T.await, function() core.finish(ws_cross) end)
  assert(not ok_push and tostring(err_push):find("Push failed for", 1, true), tostring(err_push))
  assert(vim.api.nvim_tabpage_is_valid(cross_tab), "Failed push must keep tab open")
  vim.cmd("tabclose!")
end)

T.case("hardening: renamed local branch updates existing PR, and non-origin remote works", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "pr" })

  -- Rename origin -> upstream in the repo to verify non-origin remote resolution.
  assert(vim.system({ "git", "-C", root, "remote", "rename", "origin", "upstream" }):wait().code == 0)
  local ws = T.prepare(repository, "Original PR branch")
  core.open(ws)
  T.write(ws.path .. "/u.txt", { "1" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  T.await(function() core.finish(ws) end)
  local pr_num = ws.pr.number
  local old_branch = ws.branch
  assert(vim.system({ "git", "-C", origin, "rev-parse", "--verify", old_branch }):wait().code == 0,
    "Branch must be pushed to upstream")

  -- Rename the local branch so it differs from the PR's headRefName, then push an update to the same PR.
  local new_branch = old_branch .. "-renamed"
  assert(vim.system({ "git", "-C", root, "branch", "-m", old_branch, new_branch }):wait().code == 0)
  ws.branch = new_branch
  core.open(ws)
  T.write(ws.path .. "/u.txt", { "2" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  local before_count = #vim.tbl_keys(read_gh_state().prs)
  T.await(function() core.finish(ws) end)
  assert(#vim.tbl_keys(read_gh_state().prs) == before_count, "Must update existing PR #" .. pr_num)
  assert(ws.pr.number == pr_num and ws.pr.state == "open")

  -- Restore remote name origin for any later tests.
  assert(vim.system({ "git", "-C", root, "remote", "rename", "upstream", "origin" }):wait().code == 0)
end)

T.case("hardening: sync_prs works with 0 GitHub issues and survives transient gh errors", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "pr" })
  local ws = T.prepare(repository, "Zero issues sync")
  core.open(ws)
  T.write(ws.path .. "/z.txt", { "z" })
  T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
  T.await(function() core.finish(ws) end)
  local pr_num = ws.pr.number

  -- Transient gh error during sync_prs leaves PR open without crashing.
  local orig_gh_dir = vim.env.GH_STUB_DIR
  vim.env.GH_STUB_DIR = T.temp .. "/missing-gh"
  local res_err = T.await(function() return core.sync_prs({ root = root, host = "github.com", repo = "octo/project" }) end)
  vim.env.GH_STUB_DIR = orig_gh_dir
  assert(res_err.merged == 0 and ws.pr.state == "open")

  -- Empty issues list on GitHub, PR marked MERGED: remote.sync_issues() still syncs the merged PR.
  local st = read_gh_state()
  st.issues = {}
  st.prs[tostring(pr_num)].state = "MERGED"
  write_gh_state(st)
  T.messages = {}
  remote.sync_issues()
  assert(vim.wait(3000, function() return T.notified("merged") end, 20), table.concat(T.messages, "\n"))
  assert(ws.finished and ws.pr.state == "merged" and core.status(ws) == "finished")
end)

T.case("hardening: fork PRs, other-host issues, PR lookup by branch, and untracked remotes", function()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = true, finish_mode = "pr" })
  local function finish(ws)
    T.choose({ { match = "Finish", answer = "Commit, push and open PR" } })
    T.await(function() core.finish(ws) end)
  end

  -- No branch tracks a remote and the only remote is not named origin: push goes to that remote.
  assert(vim.system({ "git", "-C", root, "remote", "rename", "origin", "upstream" }):wait().code == 0)
  assert(vim.system({ "git", "-C", root, "config", "--unset", "branch.main.remote" }):wait().code == 0)
  local ok, err = pcall(function()
    local ws = T.prepare(repository, "Fork named branch")
    local meta = tasks.get_meta(ws)
    meta.origin = "ghe.example.com/octo/project#7"
    tasks.set_meta(ws, meta)
    -- A fork's open PR from a branch with the same name is not this task's PR.
    local st = read_gh_state()
    st.prs["90"] = {
      number = 90, title = "Fork", body = "", state = "OPEN", headRefName = ws.branch, baseRefName = "main",
      isCrossRepository = true, url = "https://github.com/octo/project/pull/90",
    }
    write_gh_state(st)
    core.open(ws)
    T.write(ws.path .. "/fork.txt", { "1" })
    finish(ws)
    local own = ws.pr.number
    assert(own ~= 90, "Must not adopt the fork's PR")
    assert(vim.system({ "git", "-C", origin, "rev-parse", "--verify", ws.branch }):wait().code == 0,
      "Branch must be pushed to the sole remote")
    -- An issue on another host cannot be closed from this PR.
    assert(not read_gh_state().prs[tostring(own)].body:find("Closes", 1, true), read_gh_state().prs[tostring(own)].body)

    -- Without a saved PR number, finishing again finds the task's own PR by branch name.
    ws.pr = nil
    core.save(ws)
    core.open(ws)
    T.write(ws.path .. "/fork.txt", { "2" })
    local before_count = #vim.tbl_keys(read_gh_state().prs)
    finish(ws)
    assert(ws.pr.number == own and #vim.tbl_keys(read_gh_state().prs) == before_count, vim.inspect(ws.pr))
  end)
  vim.system({ "git", "-C", root, "remote", "rename", "upstream", "origin" }):wait()
  vim.system({ "git", "-C", root, "branch", "--set-upstream-to", "origin/main", "main" }):wait()
  assert(ok, err)
end)

T.done("regression #83: GitHub PR finish and sync")
