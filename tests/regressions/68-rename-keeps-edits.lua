-- #68: a worktree rename keeps edits typed into one of its files while Git moves it.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-68" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
T.faults({ "git" })

T.case("edits made during the move stay in the buffer, unsaved", function()
  local task = tasks.create(repository, "Old title")
  local workspace = T.await(function() return core.prepare(repository, task, "HEAD", true) end)
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/README.md"))
  local buf = vim.api.nvim_get_current_buf()
  tasks.update(vim.tbl_extend("force", task, { task_root = repository.root }), "New title", "")
  vim.env.TASKBAY_SLOW = "git worktree move=800ms"
  local done = false
  core.task(function() core.refresh(workspace) done = true end)
  vim.wait(300, function() return false end)
  vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "typed during the move" })
  assert(vim.wait(10000, function() return done end, 20))
  vim.env.TASKBAY_SLOW = nil
  assert(workspace.path:find("1%-new%-title$"), "The worktree must move: " .. workspace.path)
  assert(vim.api.nvim_buf_get_name(buf) == workspace.path .. "/README.md", "The buffer must follow the move")
  assert(vim.bo[buf].modified and vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1] == "typed during the move",
    "The edit must survive")
  assert(table.concat(T.messages, "\n"):find("Kept unsaved changes", 1, true), "The user must be told")
end)

T.done("regression #68: worktree renames keep unsaved edits")
