-- #77: the agent lifecycle across editors and races: a second editor keeps the session the first
-- recorded, quitting or stopping while a start waits starts no agent, a restart forgets an old
-- worktree move, an agent that never reported gets its prompt again, and a launch that loses the
-- last slot stays prepared.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-77" })
local core, tasks, ui = require("taskbay.core"), require("taskbay.store"), require("taskbay.ui")
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }
local function prepare(title)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", true) end)
end
local function said(text) return table.concat(T.messages, "\n"):find(text, 1, true) ~= nil end

T.case("a save keeps the session another editor recorded meanwhile, and a start resumes it", function()
  local workspace = prepare("Two editors")
  local record = T.saved(workspace)
  record.started, record.session_file = true, T.temp .. "/session.jsonl" -- what the other editor saved
  core.write(core.directory(workspace) .. "/workspace.json", vim.json.encode(record))
  workspace.title = "Retitled here"
  core.save(workspace)
  local saved = T.saved(workspace)
  assert(saved.started == true and saved.session_file == record.session_file and saved.title == "Retitled here",
    vim.inspect(saved))
  T.messages = {}
  T.await(function() pcall(core.start, workspace) end)
  assert(workspace.started and workspace.session_file == record.session_file, "The start must see the session")
end)

T.case("quitting or stopping while a start waits on Git starts no agent", function()
  local workspace = prepare("Quit while starting")
  T.messages = {}
  local done = false
  core.task(function() core.start(workspace) done = true end)
  core.quitting = true
  assert(vim.wait(5000, function() return said("Taskbay is quitting") end, 10), table.concat(T.messages, "\n"))
  core.quitting = false
  assert(not core.jobs[workspace.id], "No agent may start during a quit")
  core.task(function() core.start(workspace) done = true end)
  core.stop(workspace)
  assert(vim.wait(5000, function() return done end, 10) and not core.jobs[workspace.id], "No agent after a stop")
  assert(said("is still starting; its agent will not start"), table.concat(T.messages, "\n"))
end)

T.case("a restart forgets an old worktree move", function()
  local workspace = prepare("Moved before")
  T.start(workspace)
  workspace.moved_from = "/old/path"
  T.choose({ { match = "Restart", answer = "Restart with the current task" } })
  T.await(function() core.restart(workspace) end)
  assert(workspace.moved_from == nil and T.saved(workspace).moved_from == nil, "moved_from must be cleared")
  T.await(function() core.stop_wait(workspace, core.jobs[workspace.id]) end)
end)

T.case("a failed restart keeps the task hash of the conversation it keeps", function()
  local workspace = prepare("Edited then restarted")
  local job = T.start(workspace)
  assert(T.await(function() return core.stop_wait(workspace, job) end))
  local before = workspace.task_sha
  local file = tasks.file(workspace)
  vim.fn.writefile(vim.list_extend(vim.fn.readfile(file), { "An edit the old conversation has not seen." }), file)
  local done = false
  core.task(function() pcall(core.restart, workspace) done = true end)
  core.quitting = true -- a quit confirmed while the restart waits on Git
  assert(vim.wait(5000, function() return done end, 10))
  core.quitting = false
  assert(workspace.session_file and workspace.task_sha == before, "The next p must still send the edit")
end)

T.case("an agent that exits before reporting leaves the task unstarted", function()
  local workspace = prepare("Exits at once")
  local bin = T.temp .. "/exiting"
  vim.fn.mkdir(bin, "p")
  vim.fn.writefile({ "#!/bin/sh", "exit 3" }, bin .. "/pi")
  vim.uv.fs_chmod(bin .. "/pi", 493)
  local pi = vim.g.taskbay.pi
  T.configure({ pi = { cmd = bin .. "/pi" } })
  T.await(function() core.start(workspace) end)
  local job = core.jobs[workspace.id]
  assert(vim.wait(5000, function() return job.exited end, 10))
  vim.wait(100, function() return false end)
  T.configure({ pi = pi })
  assert(not workspace.started and not T.saved(workspace).started, "p must send the prompt again")
end)

T.case("a launch that loses the last slot while waiting stays prepared", function()
  T.configure({ max_agents = 1 })
  local first, second = tasks.create(repository, "First launch"), tasks.create(repository, "Second launch")
  T.messages = {}
  ui.launch(repository, first)
  ui.launch(repository, second)
  assert(vim.wait(10000, function() return said("Prepared ") end, 10), table.concat(T.messages, "\n"))
  assert(not said("Agent limit reached"), table.concat(T.messages, "\n"))
  for _, job in pairs(core.jobs) do if not job.exited then vim.fn.jobstop(job.channel) end end
  T.configure({ max_agents = 3 })
end)

T.done("regression #77: lifecycle races")
