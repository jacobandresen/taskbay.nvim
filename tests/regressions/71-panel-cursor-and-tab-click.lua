-- #71: a panel reveal that cannot apply leaves the cursor where the user put it, and a task's tab
-- label switches to it even when its worktree no longer validates.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-71" })
local core, ui, tasks, editor = require("taskbay.core"), require("taskbay.ui"), require("taskbay.store"), require("taskbay.editor")
local repo = T.create_repository("alpha")
_G.LazyVim = { root = function() return repo.root end }
ui.setup()

T.case("redraws keep the cursor while a reveal waits for its row", function()
  tasks.create(repo, "One")
  tasks.create(repo, "Two")
  editor.open(tasks.create(repo, "Three"))
  vim.api.nvim_buf_set_lines(0, 1, 2, false, { "not blank" }) -- a malformed header hides the task
  vim.cmd("silent write")
  ui.dashboard()
  assert(vim.wait(3000, function() return vim.api.nvim_buf_line_count(0) >= 5 end, 10))
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  core.changed() -- any agent status update redraws
  assert(vim.api.nvim_win_get_cursor(0)[1] == 5, "The cursor must stay on the chosen row")
  vim.cmd.close()
end)

T.case("a tab label click switches tabs despite a changed branch", function()
  local target = tasks.create(repo, "Tab click")
  local workspace = T.await(function()
    return core.prepare(repo, { number = target.number, title = "Tab click", task_file = target.task_file }, "HEAD", true)
  end)
  local first = vim.api.nvim_get_current_tabpage()
  core.open(workspace)
  local task_tab = vim.api.nvim_get_current_tabpage()
  vim.api.nvim_set_current_tabpage(first)
  T.git(workspace.path, "checkout", "-q", "-b", "experiment")
  ui.tab_click(vim.fn.index(vim.api.nvim_list_tabpages(), task_tab) + 1, 1, "l", "    ")
  assert(vim.wait(1500, function() return vim.api.nvim_get_current_tabpage() == task_tab end, 10),
    "The click must reach the task's tab: " .. table.concat(T.messages, " | "))
end)

T.done("regression #71: panel cursor and tab clicks")
