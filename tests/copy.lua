-- Run: timeout 30 nvim --headless -u NONE -i NONE -l tests/copy.lua
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/lib.lua")({ name = "copy" })
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local ui = require("taskbay.ui")
local temp = T.temp
_G.LazyVim = { root = setmetatable({}, { __call = function() return temp .. "/repo" end }) }
local messages, gh_calls, creations = T.messages, {}, {}
local choice, last_prompt = "Cancel", nil
local on_confirm, fail_create, create_url
core.choose = function(_, prompt)
  last_prompt = prompt
  if on_confirm then on_confirm() end
  return choice
end
local remote = { number = 42, title = 'Remote "task"', body = "## Description\n\n- [ ] First step\n- [x] Existing progress",
  url = "https://github.com/test/repo/issues/42", labels = { { name = "bug" }, { name = "cli" } },
  assignees = { { login = "jacob" } },
  state = "open", milestone = { title = "v1" },
  comments = { { author = { login = "jacob" }, body = "Original comment" } } }
local gh_issues = {
  [42] = remote,
  [43] = { number = 43, title = "Second issue", body = "Second body", url = "https://github.com/test/repo/issues/43",
    labels = { { name = "docs" } }, assignees = {}, state = "OPEN", comments = {} },
  [44] = { number = 44, title = "Third issue", body = "Third body", url = "https://github.com/test/repo/issues/44",
    labels = {}, assignees = {}, state = "OPEN", comments = {} },
  [45] = { number = 45, title = "Closed issue", body = "Already done", url = "https://github.com/test/repo/issues/45",
    labels = { { name = "done" } }, assignees = {}, state = "CLOSED", comments = {} },
}
local list_override
local original_run = core.run
core.run = function(argv, cwd, optional, stdin)
  if argv[1] ~= "gh" then return original_run(argv, cwd, optional, stdin) end
  assert(core.settings().remote_enabled, "Disabled integration must not invoke gh")
  gh_calls[#gh_calls + 1] = argv
  if argv[2] == "repo" then
    return { code = 0, stdout = vim.json.encode({
      nameWithOwner = "test/repo", url = "https://github.com/test/repo", defaultBranchRef = { name = "main" },
    }) }
  end
  if argv[3] == "list" then
    if list_override then return { code = 0, stdout = vim.json.encode(list_override) } end
    local state = "open"
    for i, arg in ipairs(argv) do if arg == "--state" then state = argv[i + 1] end end
    local found = {}
    for _, issue in pairs(gh_issues) do
      if state == "all" or issue.state:lower() == state then found[#found + 1] = issue end
    end
    return { code = 0, stdout = vim.json.encode(found) }
  end
  if argv[3] == "view" then
    return { code = 0, stdout = vim.json.encode(gh_issues[tonumber(argv[4])] or remote) }
  end
  assert(argv[3] == "create" and argv[4] == "--repo" and argv[5] == "github.com/test/repo")
  assert(argv[6] == "--title" and argv[8] == "--body-file" and argv[9] == "-")
  if fail_create then error("GitHub creation failed") end
  creations[#creations + 1] = { title = argv[7], body = stdin }
  local number = 98 + #creations
  if not create_url then
    gh_issues[number] = {
      number = number, title = argv[7], body = stdin, state = "OPEN", labels = {}, assignees = {}, comments = {},
      url = "https://github.com/test/repo/issues/" .. number,
    }
  end
  return { code = 0, stdout = create_url or ("https://github.com/test/repo/issues/" .. number .. "\n") }
end
local await = T.await
local function action(fn)
  local thread = fn()
  assert(vim.wait(5000, function() return coroutine.status(thread) == "dead" end, 10), table.concat(messages, "\n"))
end
local function enabled(value)
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay, { remote_enabled = value })
end

T.create_repository("repo", { ["code.txt"] = { "Original" } })
T.case("disabled integration, confirmed import/export, preserved Markdown and originals", function()
  local repo = await(function() return core.repository(temp .. "/repo") end)
  -- Disabled integration: import refuses early with an actionable message (no coroutine).
  require("taskbay.remote").import_task("42")
  assert(#gh_calls == 0 and messages[#messages]:find("disabled", 1, true))
  require("taskbay.remote").import_picker()
  assert(#gh_calls == 0 and messages[#messages]:find("disabled", 1, true))
  -- :TaskbayImport! enables the integration on demand and runs the import.
  ui.setup()
  vim.cmd("TaskbayImport! 42")
  assert(vim.wait(5000, function() return last_prompt ~= nil end, 10) and core.settings().remote_enabled)
  assert(#tasks.list(repo) == 0 and #creations == 0, "Cancelling import must not create a task")
  choice = "Import as local task"
  action(function() return require("taskbay.remote").import_task("https://github.com/test/repo/issues/42") end)
  local imported = vim.b.taskbay_task.target
  assert(imported.source == "local" and imported.number == 1)
  local copied = tasks.get(imported)
  assert(copied.title == remote.title and copied.body == remote.body, "Import must preserve title and Markdown")
  local sidecar = vim.json.decode(table.concat(vim.fn.readfile(temp .. "/repo/.tasks/001.json"), "\n"))
  assert(sidecar.labels[1] == "bug" and sidecar.assignees[1] == "jacob" and sidecar.milestone == "v1"
    and sidecar.issue.milestone.title == "v1" and sidecar.issue.comments[1].body == "Original comment"
    and sidecar.origin == "github.com/test/repo#42",
    "Import must store the full issue snapshot and normalized fields in the sidecar")
  assert(next(core.workspaces) == nil and next(core.jobs) == nil, "Import must not move or start workspaces")
  assert(#creations == 0, "Import must not create or modify GitHub issues")
  local buf = vim.api.nvim_get_current_buf()
  local path = tasks.file(imported)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Local revision", "", "Updated acceptance criteria." })
  enabled(false)
  local calls = #gh_calls
  -- Disabled integration: export refuses early with an actionable message (no coroutine).
  require("taskbay.remote").export_task()
  assert(#gh_calls == calls and #creations == 0 and messages[#messages]:find("disabled", 1, true))
  enabled(true)
  choice = "Cancel"
  action(require("taskbay.remote").export_task)
  assert(#creations == 0 and tasks.get(imported).title == "Local revision",
    "Cancelled export may save locally but must not publish")
  choice = "Create GitHub issue"
  on_confirm = function() vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "Changed while confirming" }) end
  action(require("taskbay.remote").export_task)
  assert(#creations == 0 and messages[#messages]:find("changed during confirmation", 1, true))
  on_confirm = nil
  fail_create = true
  action(require("taskbay.remote").export_task)
  assert(#creations == 0 and messages[#messages]:find("GitHub creation failed", 1, true))
  fail_create = false
  action(require("taskbay.remote").export_task)
  assert(#creations == 1 and creations[1].title == "Local revision"
    and creations[1].body == "Changed while confirming", "Export must publish saved title/body via stdin")
  assert(vim.uv.fs_stat(tasks.file(imported)) and tasks.get(imported).title == "Local revision")
  assert(vim.b.taskbay_task.target.source == "local" and next(core.jobs) == nil,
    "Export must not switch task identity or launch an agent")
  assert(remote.title == 'Remote "task"' and remote.body:find("Existing progress", 1, true),
    "Copying must not alter the source GitHub issue")
  on_confirm = function()
    on_confirm = nil
    action(require("taskbay.remote").export_task)
    assert(messages[#messages]:find("already in progress", 1, true))
  end
  action(require("taskbay.remote").export_task)
  assert(#creations == 2, "Concurrent export requests must not create duplicate issues")
  for _, url in ipairs({
    "https://github.com/other/repo/issues/42", "https://other.example/test/repo/issues/42",
    "https://github.com/test/repo/issues/9007199254740992",
  }) do
    create_url = url
    action(require("taskbay.remote").export_task)
    assert(messages[#messages]:find("Unexpected issue URL; inspect GitHub before retrying", 1, true),
      "Do not report success for an unexpected issue destination or ID")
  end
  create_url = nil
  vim.t.taskbay_workspace = "active-github"
  core.workspaces["active-github"] = {
    source = "github", host = "github.com", repo = "test/repo", number = 42, path = repo.root,
  }
  choice = "Import as local task"
  last_prompt = nil
  action(function() return require("taskbay.remote").import_task() end)
  assert(last_prompt == nil and #tasks.list(repo) == 1
    and messages[#messages]:find("#42 is already imported as local #1", 1, true),
    "Re-importing an already-imported issue must be refused: " .. tostring(messages[#messages]))
  assert(vim.b.taskbay_task and vim.b.taskbay_task.target.number == 1,
    "Refused duplicate import opens the existing local task")
  core.workspaces["active-github"].number = 43
  action(function() return require("taskbay.remote").import_task() end)
  assert(vim.b.taskbay_task.target.number == 2 and #tasks.list(repo) == 2,
    "Import without an argument uses the active GitHub issue")
  action(function() return require("taskbay.remote").import_task("https://github.com/other/repo/issues/42") end)
  assert(messages[#messages]:find("belongs to github.com/other/repo", 1, true), tostring(messages[#messages]))
  action(function() return require("taskbay.remote").import_task("https://github.com/test/repo/issues/42abc") end)
  assert(messages[#messages]:find("positive issue number or GitHub issue URL", 1, true))
  choice = "Cancel"
  last_prompt = nil
  action(function() return require("taskbay.remote").import_task("https://github.com/test/repo/issues/44#issuecomment-1") end)
  assert(last_prompt and last_prompt:find("test/repo#44 into local tasks", 1, true), "Issue URLs with fragments are accepted")
  action(function() return require("taskbay.remote").import_task("not-an-issue") end)
  assert(messages[#messages]:find("positive issue number or GitHub issue URL", 1, true))
  choice = "Import as local task"
  local gh_repo = { source = "github", host = "github.com", repo = "test/repo", root = repo.root }
  -- Mixed picker selection skips already-imported issues and deduplicates within the selection.
  action(function()
    return require("taskbay.remote").import_issues(gh_repo, { { number = 42 }, { number = 44 }, { number = 44 } })
  end)
  assert(last_prompt and last_prompt:find("Skipping already imported: #42 (local #1)", 1, true), tostring(last_prompt))
  assert(#tasks.list(repo) == 3, "Only fresh unique picker selections are imported")
  -- Multi-select where every issue is already imported refuses without prompting.
  last_prompt = nil
  action(function()
    return require("taskbay.remote").import_issues(gh_repo, { { number = 42 }, { number = 43 } })
  end)
  assert(last_prompt == nil and #tasks.list(repo) == 3
    and messages[#messages]:find("All 2 selected issues are already imported", 1, true), tostring(messages[#messages]))
  vim.t.taskbay_workspace, core.workspaces["active-github"] = nil, nil
  local picker, opened = require("taskbay.remote").import_picker, false
  require("taskbay.remote").import_picker = function() opened = true end
  require("taskbay.remote").import_task()
  require("taskbay.remote").import_picker = picker
  assert(opened, "Import without a number or active issue opens the picker")

  -- Exporting a brand-new local task links its origin so later sync does not duplicate it.
  local standalone = tasks.create(repo, "Fresh local task", "Written locally.")
  choice = "Create GitHub issue"
  action(function() return require("taskbay.remote").export_task(standalone) end)
  assert(tasks.get_meta(standalone).origin == "github.com/test/repo#" .. (98 + #creations),
    "Exporting an unlinked local task records its remote origin: " .. tostring(tasks.get_meta(standalone).origin))

  -- Sync: disabled refuses, :TaskbaySync! enables on demand, syncs all states without duplicates.
  enabled(false)
  require("taskbay.remote").sync_issues()
  assert(messages[#messages]:find("disabled", 1, true))
  choice = "Cancel"
  vim.cmd("TaskbaySync!")
  assert(vim.wait(5000, function() return core.settings().remote_enabled and last_prompt:find("Sync ", 1, true) end, 10))
  assert(#tasks.list(repo) == 4, "Cancelling sync makes no changes")
  -- Empty remote list reports cleanly; invalid state fails loudly.
  list_override = {}
  action(function() return require("taskbay.remote").sync_issues() end)
  assert(messages[#messages]:find("No GitHub issues in test/repo", 1, true), tostring(messages[#messages]))
  list_override = nil
  action(function() return require("taskbay.remote").sync_issues(nil, { state = "bogus" }) end)
  assert(messages[#messages]:find("Sync state must be all, open or closed", 1, true))
  -- Sync all issues: imports closed #45 and #99/#100, keeps #42/#43/#44/#101 deduplicated.
  choice = "Sync issues"
  action(function() return require("taskbay.remote").sync_issues() end)
  assert(messages[#messages]:find("Synced GitHub issues: 3 imported", 1, true), tostring(messages[#messages]))
  assert(#tasks.list(repo) == 7, "All 7 GitHub issues map 1-to-1 to 7 local tasks, got " .. #tasks.list(repo))
  -- Running sync again with no remote changes reports everything already in sync.
  action(function() return require("taskbay.remote").sync_issues() end)
  assert(messages[#messages]:find("already in sync", 1, true), tostring(messages[#messages]))
  assert(#tasks.list(repo) == 7, "Repeated sync must never duplicate tasks")
  -- Fast-forward update on unmodified #43 (with open clean buffer and workspace) vs conflict on locally-edited #42.
  local task2 = tasks.list(repo)[2]
  require("taskbay.editor").open(task2)
  assert(vim.wait(3000, function() return vim.b.taskbay_task and vim.b.taskbay_task.target.number == 2 end, 10))
  local buf2 = vim.api.nvim_get_current_buf()
  core.workspaces["sync-ws"] = {
    id = "sync-ws", source = "local", task_root = repo.root, task_file = task2.task_file,
    repo = repo.repo, host = "local", number = 2, title = task2.title,
    path = repo.root, common = repo.common, branch = "task/2", base_ref = "main", base_sha = "0", session = "s",
  }
  gh_issues[43].title = "Second issue renamed"
  gh_issues[43].body = "Updated body\n\n- [x] Done"
  gh_issues[43].state = "CLOSED"
  gh_issues[42].body = "Remote edit conflicting with local revision"
  action(function() return require("taskbay.remote").sync_issues() end)
  assert(messages[#messages]:find("0 imported, 1 updated", 1, true)
    and messages[#messages]:find("kept local edits in #", 1, true), tostring(messages[#messages]))
  assert(tasks.get(task2).title == "Second issue renamed"
    and vim.api.nvim_buf_get_name(buf2):find("002%-second%-issue%-renamed%.md$") ~= nil
    and core.workspaces["sync-ws"].title == "Second issue renamed"
    and core.workspaces["sync-ws"].actions_done == 1,
    "Fast-forward sync updates file, open buffer and workspace")
  assert(tasks.get(imported).title == "Local revision" and tasks.get(imported).body == "Changed while confirming",
    "Sync must preserve diverged local Markdown edits")
  core.workspaces["sync-ws"] = nil
  -- A sidecar from before v0.2.0 has no synced baseline: its import snapshot stands in, so saved
  -- local edits are kept rather than replaced by the issue's text.
  local legacy
  for _, task in ipairs(tasks.list(repo)) do
    if tostring(tasks.get_meta(task).origin):match("#44$") then legacy = task end
  end
  local legacy_meta = tasks.get_meta(legacy)
  legacy_meta.synced = nil
  tasks.set_meta(legacy, legacy_meta)
  tasks.update(legacy, "Edited before syncing", "Local body")
  gh_issues[44].body = "Remote change after the old import"
  action(function() return require("taskbay.remote").sync_issues() end)
  assert(tasks.get(legacy).title == "Edited before syncing" and messages[#messages]:find("kept local edits in #", 1, true),
    "Old sidecars keep saved local edits: " .. tostring(messages[#messages]))
  -- A task file deleted outside Taskbay is reported; sync reports it instead of stopping with a raw error.
  local orphan = repo.root .. "/.tasks/098.json"
  vim.fn.writefile({ vim.json.encode({ origin = "github.com/test/repo#999" }) }, orphan)
  gh_issues[43].title = "Synced despite a broken task"
  action(function() return require("taskbay.remote").sync_issues() end)
  vim.fn.delete(orphan)
  local text = table.concat(messages, "\n")
  assert(text:find("Could not sync", 1, true) and text:find("098.json", 1, true), text)
end)

T.done("taskbay copy: disabled integration, confirmed import/export, preserved Markdown and originals passed")
