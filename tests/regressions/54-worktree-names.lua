-- #54: worktrees and branches are named <number>-<slugified title> and follow title changes.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-54" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local uv = vim.uv
local repository = T.create_repository("repo")
T.root(repository.root)
local worktrees = core.real(repository.root .. "-worktrees")

local function prepare(title, reuse)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", reuse) end), task
end
local function next_number() return #tasks.list(repository) + 1 end
local function refresh(workspace) T.await(function() core.refresh(workspace) end) end
local function branch_of(path) return vim.trim(T.git(path, "branch", "--show-current")) end
local function retitle(workspace, title)
  tasks.update(workspace, title, tasks.get(workspace).body)
  refresh(workspace)
end

T.case("new worktrees start with the task number, then the title", function()
  local a = prepare("Add a Farewell function!")
  assert(a.path == worktrees .. "/1-add-a-farewell-function" and a.branch == "task/1-add-a-farewell-function", a.path)
  assert(branch_of(a.path) == a.branch)
  local long = prepare(("Very long title "):rep(6))
  assert(vim.fs.basename(long.path) == "2-very-long-title-very-long-title-very-lon", long.path)
  T.configure({ remote_enabled = true })
  local github = { source = "github", host = "github.com", repo = "test/repo", root = repository.root,
    common = repository.common }
  local issue = T.await(function() return core.prepare(github, { number = 1, title = "Add a farewell function" }, "main") end)
  T.configure({ remote_enabled = false })
  assert(issue.path == worktrees .. "/1-add-a-farewell-function-2" and issue.branch == "issue/1-add-a-farewell-function-2",
    "A name taken by another task gets a numbered suffix: " .. issue.path)
end)

T.case("a title change moves the worktree, branch, tab, buffers and agent session", function()
  local ws = prepare("Greeting tests")
  local old = ws.path
  core.open(ws)
  T.write(old .. "/notes.txt", { "kept" })
  vim.cmd.edit(vim.fn.fnameescape(old .. "/notes.txt"))
  local buf = vim.api.nvim_get_current_buf()
  local job = T.start(ws)
  retitle(ws, "Cover greet with pytest")
  assert(ws.path == old, "A running agent keeps its worktree in place")
  assert(T.await(function() return core.stop_wait(ws, job) end))
  assert(vim.wait(5000, function() return ws.path ~= old and not ws.renaming end, 10), table.concat(T.messages, "\n"))
  assert(ws.path == worktrees .. "/" .. ws.number .. "-cover-greet-with-pytest" and not uv.fs_stat(old), ws.path)
  assert(ws.branch == "task/" .. ws.number .. "-cover-greet-with-pytest" and branch_of(ws.path) == ws.branch)
  assert(T.saved(ws).path == ws.path and T.saved(ws).moved_from == old)
  assert(vim.api.nvim_buf_get_name(buf) == ws.path .. "/notes.txt" and not vim.bo[buf].modified)
  vim.api.nvim_buf_call(buf, function() vim.cmd("silent write") end) -- plain :w still works
  assert(core.real(vim.fn.getcwd(-1, 0)) == ws.path, "The task tab follows the worktree")
  local header = vim.json.decode(vim.fn.readfile(ws.session_file, "", 1)[1])
  assert(header.cwd == ws.path, "The saved session resumes in the new worktree")
  local resumed = T.start(ws)
  assert(vim.tbl_contains(resumed.argv, "--session"))
  assert(vim.wait(3000, function() return T.received(ws):find("worktree moved from " .. old, 1, true) ~= nil end, 10),
    "The resumed agent is told about the move")
  assert(vim.wait(1000, function() return T.saved(ws).moved_from == nil end, 10))
  assert(T.await(function() return core.stop_wait(ws, resumed) end))
  vim.cmd("tabonly!")
end)

T.case("unsaved files, another editor and adopted worktrees keep their place", function()
  vim.cmd.tabnew()
  local ws = prepare("Unsaved work")
  local old = ws.path
  vim.cmd.edit(vim.fn.fnameescape(old .. "/draft.txt"))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
  retitle(ws, "Renamed while unsaved")
  assert(ws.path == old, "Unsaved changes under the worktree defer the rename")
  vim.cmd("silent write")
  T.owner(ws, "live")
  refresh(ws)
  assert(ws.path == old, "Another editor's agent defers the rename")
  vim.fn.delete(core.directory(ws) .. "/owner.json")
  refresh(ws)
  assert(ws.path == worktrees .. "/" .. ws.number .. "-renamed-while-unsaved", ws.path)
  vim.cmd("bwipeout!")

  local elsewhere = T.temp .. "/elsewhere"
  local n = next_number()
  T.git(repository.root, "worktree", "add", "-q", "-b", "task/" .. n, elsewhere, "main")
  local adopted = prepare("Adopted", true)
  refresh(adopted)
  assert(adopted.path == core.real(elsewhere) and adopted.branch == "task/" .. n,
    "Worktrees outside <repo>-worktrees are left where the user put them")
end)

T.case("a rename keeps what the agent wrote over a stale, unmodified buffer", function()
  local ws = prepare("Stale buffer")
  vim.cmd.tabnew()
  T.write(ws.path .. "/stale.txt", { "original" })
  vim.cmd.edit(vim.fn.fnameescape(ws.path .. "/stale.txt"))
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd.enew()
  T.write(ws.path .. "/stale.txt", { "agent edit" })
  retitle(ws, "Fresh buffer")
  assert(vim.wait(5000, function() return not ws.renaming and vim.fs.basename(ws.path):find("fresh", 1, true) end, 10),
    ws.path)
  assert(vim.fn.readfile(ws.path .. "/stale.txt")[1] == "agent edit", "The agent's edit must survive the rename")
  assert(vim.api.nvim_buf_get_name(buf) == ws.path .. "/stale.txt"
    and vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] == "agent edit" and not vim.bo[buf].modified,
    "The stale buffer is reloaded under its new name")
end)

T.case("a rename whose session cannot be updated still saves the new path", function()
  local ws = prepare("Session stays")
  local job = T.start(ws)
  assert(T.await(function() return core.stop_wait(ws, job) end))
  assert(vim.wait(3000, function() return ws.session_file ~= nil end, 10), "The agent reports its session")
  local old, write = ws.path, core.write
  rawset(core, "write", function(path, ...)
    if path == ws.session_file then error("read-only session", 0) end
    return write(path, ...)
  end)
  retitle(ws, "Session moved")
  assert(vim.wait(5000, function() return ws.path ~= old and not ws.renaming end, 10), table.concat(T.messages, "\n"))
  rawset(core, "write", write)
  assert(T.saved(ws).path == ws.path, "The saved path follows the moved worktree")
  assert(table.concat(T.messages, "\n"):find("agent session was not updated: read-only session", 1, true),
    table.concat(T.messages, "\n"))
end)

T.case("worktrees and branches with the old names are migrated", function()
  local n = next_number()
  T.git(repository.root, "worktree", "add", "-q", "-b", "task/" .. n, repository.root .. "-worktrees/task-" .. n, "main")
  local old = prepare("Old style", true)
  assert(old.path == worktrees .. "/task-" .. n and old.branch == "task/" .. n)
  refresh(old)
  assert(old.path == worktrees .. "/" .. n .. "-old-style" and old.branch == "task/" .. n .. "-old-style"
    and branch_of(old.path) == old.branch)
  n = next_number()
  T.git(repository.root, "branch", "task/" .. n)
  local task = tasks.create(repository, "Branch only")
  T.fails(function() T.await(function() return core.prepare(repository, task, "main") end) end,
    "Branch already exists: task/" .. n)
  local adopted = T.await(function() return core.prepare(repository, task, "main", true) end)
  assert(adopted.branch == "task/" .. n .. "-branch-only" and adopted.path == worktrees .. "/" .. n .. "-branch-only")
end)

T.case("a failed move restores the branch name", function()
  local ws = prepare("Move fails")
  T.faults({ "git" })
  vim.env.TASKBAY_FAIL = "git worktree move"
  retitle(ws, "Never moved")
  vim.env.TASKBAY_FAIL = nil
  local stem = worktrees .. "/" .. ws.number
  assert(ws.path == stem .. "-move-fails" and ws.branch == "task/" .. ws.number .. "-move-fails" and branch_of(ws.path) == ws.branch)
  assert(T.notified("Cannot rename"), table.concat(T.messages, "\n"))
  refresh(ws)
  assert(ws.path == stem .. "-never-moved", "The next refresh retries")
end)

T.case("edge cases: exhausted names, stuck renames and foreign sessions", function()
  local n = next_number()
  for i = 1, 100 do vim.fn.mkdir(worktrees .. "/" .. n .. "-crowded" .. (i > 1 and "-" .. i or ""), "p") end
  T.fails(function() prepare("Crowded") end, "No free worktree name for " .. n .. "-crowded")

  local ws = prepare("Foreign session")
  ws.session_file = T.temp .. "/foreign.jsonl"
  T.write(ws.session_file, { vim.json.encode({ type = "session", cwd = "/elsewhere" }) })
  retitle(ws, "Moved anyway")
  assert(ws.path == worktrees .. "/" .. ws.number .. "-moved-anyway", ws.path)
  assert(vim.json.decode(vim.fn.readfile(ws.session_file, "", 1)[1]).cwd == "/elsewhere",
    "A session started elsewhere is left alone")

  local sleep = core.sleep
  rawset(core, "sleep", function() end)
  ws.renaming = true
  T.fails(function() core.start(ws) end, "worktree rename did not finish")
  ws.renaming = nil
  rawset(core, "sleep", sleep)
end)

T.case("a refresh during another refresh's move counts the moved worktree", function()
  local ws = prepare("Racing refresh")
  T.write(ws.path .. "/changed.txt", { "new" })
  tasks.update(ws, "Raced", tasks.get(ws).body)
  local run = core.run
  rawset(core, "run", function(argv, ...)
    if argv[4] == "move" then core.sleep(200) end
    return run(argv, ...)
  end)
  core.task(function() core.refresh(ws) end)
  assert(vim.wait(3000, function() return ws.renaming end, 5), "The first refresh is moving the worktree")
  ws.files = nil
  refresh(ws)
  rawset(core, "run", run)
  assert(ws.path == worktrees .. "/" .. ws.number .. "-raced" and ws.files == 1, vim.inspect({ ws.path, ws.files }))
end)

T.done("regression #54: worktrees are named <number>-<title> and follow renames")
