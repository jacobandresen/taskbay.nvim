-- #70: start, restart, finish and delete run one at a time per task, a takeover by another editor
-- shows as external, and a delete's own agent exit reports no refresh error.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-70" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }
local function prepare(title)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", true) end)
end
local function said(text) return table.concat(T.messages, "\n"):find(text, 1, true) ~= nil end

T.case("a start while the finish dialog is open is refused", function()
  local workspace = prepare("Finish first")
  local job = T.start(workspace)
  assert(T.await(function() return core.stop_wait(workspace, job) end))
  T.choose({ { match = "Finish", answer = "Commit and merge", before = function()
    core.task(function() core.start(workspace) end) -- p pressed meanwhile
  end } })
  T.await(function() core.finish(workspace) end)
  assert(core.jobs[workspace.id] == job and workspace.finished, "Finish must complete without a new agent")
  assert(said("is busy (finish)"), "The start must say why it was refused")
end)

T.case("a start while a delete stops the agent is refused, and the delete stays quiet", function()
  vim.env.TASKBAY_SLOW = "git status=400ms"
  local workspace = prepare("Delete first")
  T.start(workspace)
  T.messages = {}
  local done = false
  core.task(function() core.delete(workspace) done = true end)
  core.task(function() core.start(workspace) end)
  assert(vim.wait(8000, function() return done end, 10), "The delete must finish")
  vim.wait(600, function() return false end)
  vim.env.TASKBAY_SLOW = nil
  assert(core.live() == 0 and not core.jobs[workspace.id] and not vim.uv.fs_stat(workspace.path),
    "No agent may outlive the delete")
  assert(said("is busy (delete)") and not said("Cannot refresh"), table.concat(T.messages, "\n"))
end)

T.case("a stopped task taken over by another editor shows as external", function()
  local workspace = prepare("Taken over")
  assert(workspace.url == nil, "A local task has no URL; its file path is not one")
  local job = T.start(workspace)
  assert(T.await(function() return core.stop_wait(workspace, job) end))
  T.owner(workspace, "live")
  assert(core.status(workspace) == "external", core.status(workspace))
end)

T.done("regression #70: one action at a time per task")
