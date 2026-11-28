-- #31: core.refresh tolerates a missing or malformed local task file without uncaught errors.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-31" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
_G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, { __call = function() return repository.root end }) }

T.case("core.refresh reports missing task files once and still counts worktree changes", function()
  local task = tasks.create(repository, "Vanishing task")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  T.write(workspace.path .. "/change.txt", { "worktree change" })
  local path = tasks.file(task)
  assert(vim.uv.fs_unlink(path))

  local count = #T.messages
  T.await(function() core.refresh(workspace) end)
  assert(#T.messages == count + 1 and T.messages[#T.messages]:find("Cannot read", 1, true),
    "Missing task file is reported once: " .. table.concat(T.messages, "\n"))
  assert(workspace.files == 1 and workspace.task_error ~= nil,
    "Worktree file count must still refresh despite missing task file")

  -- A repeated refresh with the same problem does not spam notifications.
  T.await(function() core.refresh(workspace) end)
  assert(#T.messages == count + 1, "Repeated refresh must not repeat the same task error")

  -- Restoring a valid task file clears task_error and resumes syncing title/actions.
  T.write(path, { "# Restored task", "", "- [x] done" })
  T.await(function() core.refresh(workspace) end)
  assert(workspace.task_error == nil and workspace.title == "Restored task" and workspace.actions_done == 1,
    "Restoring the task file resumes metadata refresh")
end)

T.done("regression #31: core.refresh handles missing or malformed local task files gracefully")
