-- #72: a new run removes the spent status and prompt files of earlier runs, and a status snapshot
-- arriving while the agent stops does not hide the stop.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-72" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }

T.case("only the current run's files remain", function()
  local task = tasks.create(repository, "Runs")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  local job = T.start(workspace)
  job.stop_requested = true
  assert(core.accept_status(workspace, job, { version = 1, run = job.run, sequence = job.sequence + 1,
    activity = "idle", cwd = workspace.path, session = workspace.session }), "The snapshot must be accepted")
  assert(core.status(workspace) == "stopping", "A stop must stay visible: " .. core.status(workspace))
  job.stop_requested = nil
  assert(T.await(function() return core.stop_wait(workspace, job) end))
  T.await(function() core.restart(workspace) end)
  local second = core.jobs[workspace.id]
  assert(second ~= job and not second.exited, "The restart must start a new run")
  for name in vim.fs.dir(core.directory(workspace)) do
    assert(not (name:match("^%x+%.json$") or name:match("%-task%.md$")) or name:sub(1, #second.run) == second.run,
      "A spent run file was left behind: " .. name)
  end
  assert(T.await(function() return core.stop_wait(workspace, second) end))
end)

T.done("regression #72: run files and stops")
