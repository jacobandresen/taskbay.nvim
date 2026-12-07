-- Cross-module hardening: literal buffer lookup, unloaded buffer E95 collisions, settings and
-- baseline validation, session header binary rewrite, duplicate/uppercase fields, GitHub output
-- guards, standby command replay without Ex injection, gitcommit startup skip, and symlink sends.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-87",
})
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local editor = require("taskbay.editor")
local fields = require("taskbay.fields")
local remote = require("taskbay.remote")
local github = require("taskbay.remotes.github")
local ui = require("taskbay.ui")
local terminal = require("taskbay.terminal")
local pi = require("taskbay.agents.pi")

local repo1 = T.create_repository("repo1")
local repo_bracket = T.create_repository("repo[1]")
core.setup()

local function read_bytes(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

T.case("find_buffer avoids bufnr glob collisions and rename_buffer clears unloaded E95 buffers", function()
  local task1 = tasks.create(repo1, "Same slug")
  local task_bracket = tasks.create(repo_bracket, "Same slug")
  local path1 = tasks.file(task1)
  local path_bracket = tasks.file(task_bracket)
  local buf1 = vim.fn.bufadd(path1)
  vim.fn.bufload(buf1)
  -- vim.fn.bufnr(path_bracket) treats "[1]" as a file pattern matching "repo1"; find_buffer must not.
  assert(core.find_buffer(path1) == buf1)
  assert(core.find_buffer(path_bracket) == -1, "Bracketed path must not match sibling directory buffer")

  -- An unloaded buffer holding the destination path must not cause E95 on rename_buffer or compose.
  local stale = vim.fn.bufadd(path_bracket)
  vim.fn.bufload(stale)
  vim.cmd("bunload " .. stale)
  assert(not vim.api.nvim_buf_is_loaded(stale) and vim.api.nvim_buf_is_valid(stale))

  local active = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(active, 0, -1, false, { "# Same slug" })
  core.rename_buffer(active, path_bracket)
  assert(not vim.api.nvim_buf_is_valid(stale), "Unloaded colliding buffer must be deleted")
  assert(vim.api.nvim_buf_get_name(active) == path_bracket)

  -- Unloaded task and worktree buffers are wiped on delete_pending and delete.
  vim.cmd("bunload! " .. active)
  assert(not vim.api.nvim_buf_is_loaded(active) and vim.api.nvim_buf_is_valid(active))
  T.choose({ { match = "Delete", answer = "Delete task file" } })
  T.await(function() core.delete_pending(task_bracket) end)
  assert(not vim.api.nvim_buf_is_valid(active), "Unloaded task buffer must be wiped when task is deleted")

  local ws = T.prepare(repo1, "Unloaded worktree buffer")
  local wt_file = ws.path .. "/note.txt"
  T.write(wt_file, { "hello" })
  local wt_buf = vim.fn.bufadd(wt_file)
  vim.fn.bufload(wt_buf)
  vim.cmd("bunload " .. wt_buf)
  assert(not vim.api.nvim_buf_is_loaded(wt_buf) and vim.api.nvim_buf_is_valid(wt_buf))
  T.choose({ { match = "Delete", answer = "Delete workspace" } })
  T.await(function() core.delete(ws) end)
  assert(not vim.api.nvim_buf_is_valid(wt_buf), "Unloaded worktree buffer must be wiped when workspace is deleted")
end)

T.case("compose renames cleanly even if an unloaded buffer already holds the allocated task path", function()
  local next_path = repo_bracket.root .. "/.tasks/001-composed-task.md"
  local ghost = vim.fn.bufadd(next_path)
  vim.bo[ghost].buflisted = true
  assert(not vim.api.nvim_buf_is_loaded(ghost))
  local created
  editor.compose(repo_bracket, function(target) created = target end)
  local compose_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(compose_buf, 0, -1, false, { "# Composed task", "", "Body" })
  vim.cmd("silent write")
  assert(vim.wait(2000, function() return created ~= nil end, 10), "compose must finish creating task")
  assert(not vim.api.nvim_buf_is_valid(ghost) and vim.api.nvim_buf_get_name(compose_buf) == next_path)
end)

T.case("follow_rename preserves unsaved edits made before its scheduled write fires", function()
  local task = tasks.create(repo1, "Before rename")
  editor.open(task)
  local buf = -1
  assert(vim.wait(2000, function()
    buf = core.find_buffer(tasks.file(task))
    return buf >= 0 and vim.b[buf].taskbay_task ~= nil
  end, 10))
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# After rename", "", "Saved body" })
  vim.api.nvim_buf_call(buf, function() vim.cmd("silent write") end)
  -- Wait until follow_rename renames the file on disk, then edit the buffer before vim.schedule runs.
  local new_path = repo1.root .. "/.tasks/" .. ("%03d-after-rename.md"):format(task.number)
  assert(vim.wait(2000, function() return vim.uv.fs_stat(new_path) ~= nil end, 5))
  vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "Unsaved edit after write" })
  assert(vim.bo[buf].modified)
  T.sleep(80)
  assert(vim.api.nvim_buf_get_name(buf) == new_path, "Buffer must follow the renamed task path")
  assert(vim.bo[buf].modified, "Unsaved buffer modification must remain marked modified")
  assert(core.read(new_path):find("Saved body", 1, true) and not core.read(new_path):find("Unsaved edit", 1, true),
    "Scheduled rename callback must not flush unsaved edits to disk")
  vim.bo[buf].modified = false
end)

T.case("settings validation rejects non-table taskbay, invalid keys, and empty or root state_dir", function()
  local saved = vim.g.taskbay
  local function bad(value, expected)
    vim.g.taskbay = value
    local ok, err = pcall(core.settings)
    vim.g.taskbay = saved
    assert(not ok and tostring(err):find(expected, 1, true),
      "Expected " .. expected .. ", got " .. tostring(err))
  end
  bad("not-a-table", "vim.g.taskbay must be a table")
  bad(vim.tbl_extend("force", saved, { keys = "bad" }), "taskbay.keys must be a table")
  bad(vim.tbl_extend("force", saved, { keys = { panel = "" } }), "taskbay.keys.panel")
  bad(vim.tbl_extend("force", saved, { keys = { panel = 42 } }), "taskbay.keys.panel")
  bad(vim.tbl_extend("force", saved, { state_dir = "   " }), "taskbay.state_dir")
  bad(vim.tbl_extend("force", saved, { state_dir = "/" }), "taskbay.state_dir")
end)

T.case("home, sync_prs, and move_session tolerate broken symlinks and preserve JSONL payloads", function()
  local broken = T.temp .. "/broken-worktree"
  assert(vim.uv.fs_symlink(T.temp .. "/does-not-exist", broken))
  core.workspaces["broken-ws"] = {
    id = "broken-ws", source = "local", host = "local", repo = "repo1", number = 99,
    path = broken, task_root = broken, common = repo1.common, pr = { number = 1, state = "open" },
  }
  local restore_remote = T.stub(core, "remote", function()
    return { pr_status = function() return { number = 1, state = "merged" } end }
  end)
  local ok, err = pcall(function()
    assert(core.home(repo1.root) == repo1.root)
    local res = core.sync_prs({ root = repo1.root, host = "github.com", repo = "o/r" })
    assert(res.merged == 0)
  end)
  restore_remote()
  core.workspaces["broken-ws"] = nil
  assert(ok, err)

  -- Retitling a workspace moves its worktree and rewrites only line 1 of session_file in binary mode.
  local ws, ws_task = T.prepare(repo1, "Session move original")
  local session_path = T.temp .. "/session.jsonl"
  local tail = '{"type":"message","text":"line 2"}\n{"type":"raw","keep":  true }\n'
  core.write(session_path, vim.json.encode({ type = "session", id = ws.session, cwd = ws.path }) .. "\n" .. tail)
  ws.session_file = session_path
  core.save(ws)
  tasks.update(ws_task, "Session move retitled", "Body")
  ws.title = "Session move retitled"
  T.await(function() core.refresh(ws) end)
  local rewritten = read_bytes(session_path)
  local nl = assert(rewritten:find("\n", 1, true))
  local header = vim.json.decode(rewritten:sub(1, nl - 1))
  assert(header.cwd == ws.path, "Header cwd must update to moved worktree")
  assert(rewritten:sub(nl + 1) == tail, "Subsequent JSONL lines and trailing newline must stay byte-identical")

  -- A broken symlink in session header.cwd is ignored without throwing or warning.
  core.write(session_path, vim.json.encode({ type = "session", id = ws.session, cwd = broken }) .. "\n" .. tail)
  local before_msgs = #T.messages
  tasks.update(ws_task, "Session move third", "Body")
  ws.title = "Session move third"
  T.await(function() core.refresh(ws) end)
  assert(not T.notified("Could not", before_msgs), "Unmatched broken header.cwd must not warn: " .. table.concat(T.messages, "\n"))
end)

T.case("store metadata, imported_map, read_baseline, and fields handle corrupt JSON arrays and casing", function()
  local task = tasks.create(repo1, "Array meta")
  T.write(tasks.meta_path(task), { "[1, 2, 3]" })
  T.fails(function() tasks.get_meta(task) end, "Task metadata must be one JSON object")
  vim.fn.delete(tasks.meta_path(task))

  -- imported_map ignores 000.json and JSON array sidecars during import.
  T.write(repo1.root .. "/.tasks/000.json", { '{"origin":"github.com/o/r#7"}' })
  T.write(repo1.root .. "/.tasks/999.json", { '["not-an-object"]' })
  T.configure({ remote_enabled = true })
  local real_run = core.run
  local restore_run = T.stub(core, "run", function(argv, ...)
    if argv[1] ~= "gh" then return real_run(argv, ...) end
    if argv[2] == "repo" then
      return { code = 0, stdout = '{"nameWithOwner":"o/r","url":"https://github.com/o/r"}' }
    end
    return { code = 0, stdout = '{"number":7,"title":"Issue seven","body":"Body","state":"OPEN"}' }
  end)
  local ok, err = pcall(function()
    local count_before = #T.messages
    T.choose({ { match = "Import o/r#7", answer = "Cancel" } })
    remote.import_issues({ source = "github", host = "github.com", repo = "o/r", root = repo1.root }, { { number = 7 } })
    assert(vim.wait(2000, function() return vim.uv.fs_stat(repo1.root .. "/.tasks/000.json") ~= nil end, 10))
    T.sleep(80)
    assert(#T.messages == count_before, "Cancelled import must not warn on 000.json/array sidecars")

    -- Remote draft with corrupt baseline is rejected cleanly and recovered by reload = true.
    local issue_target = { source = "github", host = "github.com", repo = "o/r", number = 7, path = repo1.root }
    editor.open(issue_target)
    local draft_path, baseline_path = editor.paths(issue_target)
    local draft_buf = -1
    assert(vim.wait(2000, function()
      draft_buf = core.find_buffer(draft_path)
      return draft_buf >= 0 and vim.b[draft_buf].taskbay_task ~= nil
    end, 10))
    assert(baseline_path)

    T.write(baseline_path, { "[]" })
    T.fails(function() editor.read_baseline(baseline_path) end, "Draft baseline is corrupt")
    T.fails(function() fields.fields(issue_target) end, "Draft baseline is corrupt")
    local first_msg = #T.messages + 1
    editor.publish(draft_buf)
    assert(vim.wait(2000, function() return T.notified("Draft baseline is corrupt", first_msg) end, 10),
      table.concat(T.messages, "\n"))

    -- Reloading replaces the corrupt baseline cleanly.
    T.choose({ { match = "Discard buffer edits", answer = "Replace local draft" } })
    local reload_msg = #T.messages + 1
    editor.open(issue_target, true)
    assert(vim.wait(2000, function()
      local ok_read, b = pcall(editor.read_baseline, baseline_path)
      return ok_read and b.target.number == 7
    end, 10), table.concat(vim.list_slice(T.messages, reload_msg), "\n"))
  end)
  restore_run()
  T.configure({ remote_enabled = false })
  vim.fn.delete(repo1.root .. "/.tasks/000.json")
  vim.fn.delete(repo1.root .. "/.tasks/999.json")
  assert(ok, err)

  -- fields.values deduplicates comma-separated items and normalises uppercase state.
  local parsed = fields.values({
    "labels: bug, docs, bug, , docs",
    "assignees: alice, alice, bob",
    "state: CLOSED",
    "blocks: #1, #2, #1",
  })
  assert(vim.deep_equal(parsed.labels, { "bug", "docs" }), vim.inspect(parsed.labels))
  assert(vim.deep_equal(parsed.assignees, { "alice", "bob" }), vim.inspect(parsed.assignees))
  assert(parsed.state == "closed", parsed.state)
  assert(#parsed.relations == 2 and parsed.relations[1].target == "#1" and parsed.relations[2].target == "#2")
end)

T.case("github driver validates JSON shapes, repository fields, issue/PR numbers, and open PR lookup", function()
  local seen_state
  local output = "not-json"
  local real_run = core.run
  local restore_run = T.stub(core, "run", function(argv, ...)
    if argv[1] ~= "gh" then return real_run(argv, ...) end
    for i, a in ipairs(argv) do
      if a == "--state" then seen_state = argv[i + 1] end
    end
    return { code = 0, stdout = output }
  end)
  local gh_repo = { root = repo1.root, host = "github.com", repo = "o/r", source = "github" }
  local ok, err = pcall(function()
    T.fails(function() T.await(function() github.repository(repo1.root) end) end, "Unexpected JSON output from gh")
    output = '{"nameWithOwner":"o/r","url":"ssh://github.com/o/r"}'
    T.fails(function() T.await(function() github.repository(repo1.root) end) end, "Unexpected repository details from gh")
    output = '[{"title":"Missing number"}]'
    T.fails(function() github.list(gh_repo, nil, 10) end, "Unexpected issue data from gh")
    T.fails(function() github.normalise({ number = 0 }) end, "Unexpected issue data from gh")
    output = '{"number":0,"state":"OPEN"}'
    T.fails(function() github.pr_status(gh_repo, 0) end, "Unexpected PR data from gh")
    output = '[{"number":12,"url":"https://github.com/o/r/pull/12","state":"OPEN","headRefName":"feat","isCrossRepository":false}]'
    local pr = github.find_pr(gh_repo, "feat")
    assert(seen_state == "open", "find_pr must query --state open so closed PRs never shadow active ones")
    assert(pr and pr.number == 12 and pr.state == "open")
  end)
  restore_run()
  assert(ok, err)
end)

T.case("standby command replay rejects trailing args and never executes pipe-separated Ex commands", function()
  vim.cmd("silent! tabonly!")
  vim.t.taskbay_workspace = nil
  vim.cmd("enew")
  vim.cmd.cd(repo1.root)
  ui.standby()
  T.fails(function() vim.cmd("Taskbay unexpected") end, "Trailing characters")
  ui.standby()
  rawset(_G, "_taskbay_injected", nil)
  vim.cmd("TaskbayNew Pipe title | lua _G._taskbay_injected = true")
  assert(vim.wait(2000, function()
    for _, item in ipairs(tasks.list(repo1)) do
      if item.title:find("Pipe title | lua", 1, true) then return true end
    end
    return false
  end, 10), "Literal title with pipe must be created as a single task")
  assert(rawget(_G, "_taskbay_injected") == nil, "Pipe in :TaskbayNew from standby must not execute Lua/Ex code")
end)

T.case("terminal startup skips git filetypes and send handles directories and broken symlinks", function()
  local started = false
  local restore_toggle = T.stub(terminal, "toggle", function() started = true end)
  local saved_nvim = vim.env.NVIM
  vim.env.NVIM = nil
  T.configure({ startup_agent = true, pi = { cmd = "sh" } })
  vim.cmd("enew")
  vim.bo.filetype = "gitcommit"
  terminal.startup(0)
  vim.env.NVIM = saved_nvim
  T.configure({ startup_agent = false, pi = { cmd = T.plugin .. "/tests/fixtures/pi_stub.py" } })
  restore_toggle()
  assert(not started, "startup must not open an agent for gitcommit buffers")

  local ws = T.prepare(repo1, "Send guards")
  core.open(ws)
  T.job(ws)

  local dir_buf = vim.fn.bufadd(ws.path)
  vim.api.nvim_set_current_buf(dir_buf)
  T.messages = {}
  terminal.send(false)
  assert(T.notified("Only file buffers can be sent"), table.concat(T.messages, "\n"))

  local broken_link = ws.path .. "/dangling.lua"
  assert(vim.uv.fs_symlink(ws.path .. "/missing-target.lua", broken_link))
  local link_buf = vim.fn.bufadd(broken_link)
  vim.bo[link_buf].buftype = ""
  vim.api.nvim_set_current_buf(link_buf)
  T.messages = {}
  terminal.send(false)
  assert(T.notified("outside the current task's worktree"), table.concat(T.messages, "\n"))
end)

T.case("pi driver rejects whitespace cmd, flag-like provider/model, and unreadable or broken sessions", function()
  local saved_pi = vim.g.taskbay.pi
  local function bad_pi(opts, expected)
    T.configure({ pi = opts })
    local ok, err = pcall(pi.command, { session = "s", name = "n" })
    T.configure({ pi = saved_pi })
    assert(not ok and tostring(err):find(expected, 1, true), "Expected " .. expected .. ", got " .. tostring(err))
  end
  bad_pi({ cmd = "   " }, "pi.cmd")
  bad_pi({ cmd = saved_pi.cmd, provider = "-p", model = "m" }, "pi.provider")
  bad_pi({ cmd = saved_pi.cmd, provider = "p", model = "--bad" }, "pi.model")
  bad_pi({ cmd = saved_pi.cmd, model = "   " }, "pi.model")

  local ws = { path = repo1.root, session = "sess-1" }
  assert(pi.session_matches(T.temp .. "/no-such-session.jsonl", ws) == false)
  assert(pi.session_matches(T.temp, ws) == false)
  local broken_session = T.temp .. "/broken-cwd-session.jsonl"
  local dangling = T.temp .. "/dangling-cwd"
  assert(vim.uv.fs_symlink(T.temp .. "/nowhere", dangling))
  core.write(broken_session, vim.json.encode({ type = "session", id = "sess-1", cwd = dangling }))
  assert(pi.session_matches(broken_session, ws) == false)
end)

T.done("regression #87: cross-module hardening")
