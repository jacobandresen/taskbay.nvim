-- #43: finishing must not merge into a branch changed after the destination was confirmed.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-43" })
local core, tasks = require("taskbay.core"), require("taskbay.store")

local function changed_destination(name, change, with_agent)
  local repo = T.create_repository(name)
  local task = tasks.create(repo, "Destination check")
  local workspace = T.await(function() return core.prepare(repo, task, "HEAD", true) end)
  local original = T.git(repo.root, "rev-parse", "main")
  T.write(workspace.path .. "/result.txt", { name })
  local job = with_agent and T.job(workspace)
  T.choose({ {
    match = "into main",
    before = function() if not with_agent then change(repo) end end,
    answer = with_agent and "Stop the agent, commit and merge" or "Commit and merge",
  } })
  local stop_wait = core.stop_wait
  if with_agent then
    rawset(core, "stop_wait", function(...)
      local stopped = stop_wait(...)
      change(repo)
      return stopped
    end)
  end
  local ok, err = pcall(T.await, function() core.finish(workspace) end)
  rawset(core, "stop_wait", stop_wait)
  assert(not ok and tostring(err):find("Merge destination branch changed", 1, true), tostring(err))
  assert(not workspace.finished and not T.saved(workspace).finished, "A refused merge must not mark the task finished")
  assert(T.git(repo.root, "rev-parse", "main") == original, "The approved branch must remain unchanged")
  assert(T.git(repo.root, "rev-parse", "HEAD") == original, "The unapproved destination must remain unchanged")
  assert(not vim.uv.fs_stat(repo.root .. "/result.txt"), "No task files may reach the unapproved checkout")
  assert(T.git(workspace.path, "status", "--porcelain") == "", "Task work must survive in its own commit")
  if job then assert(job.exited, "The agent must have stopped before checking the destination") end
  T.git(repo.root, "checkout", "-q", "main")
  T.choose({ { answer = "Commit and merge" } })
  T.await(function() core.finish(workspace) end)
  assert(workspace.finished and vim.uv.fs_stat(repo.root .. "/result.txt"), "Retry on the approved branch must work")
end

T.case("branch switches while confirming", function()
  changed_destination("confirm", function(repo) T.git(repo.root, "checkout", "-q", "-b", "unintended") end)
end)

T.case("HEAD detaches while confirming", function()
  changed_destination("detached", function(repo) T.git(repo.root, "checkout", "-q", "--detach") end)
end)

T.case("branch switches while stopping the agent", function()
  changed_destination("stopping", function(repo) T.git(repo.root, "checkout", "-q", "-b", "unintended") end, true)
end)

T.done("regression #43: finish refuses changed merge destinations and supports retry")
