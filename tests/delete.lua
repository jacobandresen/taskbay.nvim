-- Run: timeout 60 nvim --headless -u NONE -i NONE -l tests/delete.lua
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/lib.lua")({ name = "delete" })
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local root = T.create_repository("repo", { README = { "test" } }).root
_G.LazyVim = { root = function() return root end }
local repo = T.await(function() return core.repository(root) end)

local function gone(path) return not vim.uv.fs_stat(path) end
local function registered(path)
  for _, entry in ipairs(T.await(function() return core.worktrees(repo.root) end)) do
    if entry.path == path then return true end
  end
  return false
end

T.case("a pending task file", function()
  local pending = tasks.create(repo, "Pending deletion")
  local path = tasks.file(pending)
  tasks.delete(pending)
  assert(gone(path))
end)

T.case("a prepared worktree with its state", function()
  local prepared = tasks.create(repo, "Prepared deletion")
  local workspace = T.await(function() return core.prepare(repo, prepared, "HEAD", true) end)
  local task_path, worktree_path, state_path = tasks.file(prepared), workspace.path, core.directory(workspace)
  T.await(function() return core.delete(workspace) end)
  assert(gone(task_path), "Task file was not deleted")
  assert(gone(worktree_path), "Worktree was not deleted")
  assert(gone(state_path), "Workspace state was not deleted")
  assert(core.workspaces[workspace.id] == nil and core.jobs[workspace.id] == nil)
  assert(#tasks.list(repo) == 0)
  assert(not registered(worktree_path))
end)

T.case("a branch Git refuses to delete is reported", function()
  local workspace = T.await(function() return core.prepare(repo, tasks.create(repo, "Kept branch"), "HEAD", true) end)
  local lock = repo.common .. "/refs/heads/" .. workspace.branch .. ".lock"
  vim.fn.writefile({}, lock)
  T.await(function() return core.delete(workspace) end)
  vim.uv.fs_unlink(lock)
  assert(table.concat(T.messages, "\n"):find("Kept branch " .. workspace.branch, 1, true), table.concat(T.messages, "\n"))
  T.git(root, "branch", "-D", workspace.branch)
end)

T.case("a task being started is not deleted as a pending one", function()
  local pending = tasks.create(repo, "Starting now")
  local workspace
  core.task(function() workspace = core.prepare(repo, pending, "HEAD", true) end)
  T.fails(function() T.await(function() core.delete_pending(pending) end) end, "is being started")
  assert(vim.wait(10000, function() return workspace ~= nil end, 10), "The start must finish")
  T.fails(function() T.await(function() core.delete_pending(pending) end) end, "has a worktree now")
  assert(vim.uv.fs_stat(tasks.file(pending)), "The started task keeps its file")
  T.await(function() return core.delete(workspace) end)
end)

-- A workspace whose worktree and task file were already removed externally
-- (stale dashboard row) must still delete cleanly.
T.case("a stale workspace", function()
  tasks.delete(tasks.create(repo, "Stale deletion"))
  local stale = tasks.create(repo, "Stale deletion 2")
  local workspace = T.await(function() return core.prepare(repo, stale, "HEAD", true) end)
  vim.fn.delete(workspace.path, "rf") -- remove without git worktree remove
  vim.uv.fs_unlink(tasks.file(workspace))
  T.await(function() return core.delete(workspace) end)
  assert(core.workspaces[workspace.id] == nil)
  assert(gone(core.directory(workspace)), "Stale workspace state was not deleted")
  assert(not registered(workspace.path))
end)

T.case("an already-missing task file", function()
  local missing = tasks.create(repo, "Already gone")
  vim.uv.fs_unlink(tasks.file(missing))
  T.await(function() return tasks.delete(missing) end)
end)

T.case("pending and started deletes guard unsaved Fields/Task buffers and wipe clean ones", function()
  local function expect_error(fn, pattern)
    local ok, err = pcall(fn)
    assert(not ok and tostring(err):find(pattern, 1, true), "Expected error '" .. pattern .. "', got " .. tostring(err))
  end
  local editor, fields = require("taskbay.editor"), require("taskbay.fields")
  local pending = tasks.create(repo, "Pending with buffers")
  local pending_path = tasks.file(pending)
  T.await(function() editor.open(pending) end)
  local task_buf = vim.api.nvim_get_current_buf()
  T.await(function() fields.open(pending) end)
  local fields_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(fields_buf, 2, 3, false, { "labels: dirty" })
  expect_error(function() core.delete_pending(pending) end, "Save or discard modified task buffers")
  assert(not gone(pending_path), "Refused pending delete must keep the task file")
  vim.bo[fields_buf].modified = false
  core.delete_pending(pending)
  assert(gone(pending_path) and not vim.api.nvim_buf_is_valid(task_buf) and not vim.api.nvim_buf_is_valid(fields_buf),
    "Pending delete removes the file and wipes unmodified Task and Fields buffers")

  local started = tasks.create(repo, "Started with fields")
  local ws = T.await(function() return core.prepare(repo, started, "HEAD", true) end)
  T.await(function() editor.open(ws) end)
  local ws_task_buf = vim.api.nvim_get_current_buf()
  T.await(function() fields.open(ws) end)
  local ws_fields_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(ws_fields_buf, 2, 3, false, { "labels: unsaved" })
  expect_error(function() T.await(function() core.delete(ws) end) end, "Save or discard modified task buffers")
  vim.bo[ws_fields_buf].modified = false
  T.await(function() core.delete(ws) end)
  assert(not vim.api.nvim_buf_is_valid(ws_task_buf) and not vim.api.nvim_buf_is_valid(ws_fields_buf),
    "Workspace delete wipes unmodified Task and Fields buffers")
end)

T.done("taskbay delete: pending files, prepared worktrees and persisted sessions passed")
