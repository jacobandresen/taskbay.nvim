-- #78: the panel keeps the repository it was opened for, also from a task tab whose worktree is
-- gone; a reveal that could not apply does not outlive the panel; a redraw keeps the row under the
-- cursor on its page.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-78" })
local core, tasks, ui = require("taskbay.core"), require("taskbay.store"), require("taskbay.ui")
core.setup()
ui.setup()
local function settle(ms) vim.wait(ms or 200, function() return false end) end
local function panel() return vim.iter(vim.api.nvim_list_bufs()):find(function(b) return vim.bo[b].filetype == "taskbay" end) end
local function text() return table.concat(vim.api.nvim_buf_get_lines(panel(), 0, -1, false), "\n") end
local function row() return vim.api.nvim_get_current_line() end
local function prepare(repository, title)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", true) end)
end
local alpha, beta = T.create_repository("alpha"), T.create_repository("beta")
local alpha_work, beta_work = prepare(alpha, "Alpha work"), prepare(beta, "Beta work")
tasks.create(alpha, "Alpha pending")
vim.cmd.cd(vim.fn.fnameescape(core.real(alpha.root)))

T.case("the open panel keeps its repository when another repository's tab becomes current", function()
  ui.dashboard()
  settle(500)
  core.open(beta_work)
  core.changed()
  settle()
  local shown = text()
  assert(shown:find("Alpha work", 1, true) and shown:find("Alpha pending", 1, true) and not shown:find("Beta", 1, true),
    shown)
  vim.cmd.tabfirst()
  vim.api.nvim_set_current_win(vim.fn.win_findbuf(panel())[1])
  vim.cmd.close()
end)

T.case("from a task tab whose worktree is gone the panel still shows only its repository", function()
  core.open(alpha_work)
  T.sh({ "git", "worktree", "remove", "--force", alpha_work.path }, alpha.root)
  ui.dashboard()
  settle(500)
  local shown = text()
  assert(shown:find("Alpha pending", 1, true) and not shown:find("Beta", 1, true), shown)
  vim.cmd.close()
end)

T.case("a task written while the panel is closed does not take over the next panel's cursor", function()
  vim.cmd.tabfirst()
  local target = tasks.create(alpha, "Written elsewhere")
  ui.task_created(target)
  core.open(beta_work) -- from beta's tab, the panel lands on beta's task
  ui.dashboard()
  settle(500)
  assert(row():find("Beta work", 1, true), row())
  vim.cmd.close()
end)

T.case("a resize keeps the row under the cursor in view", function()
  vim.cmd.tabfirst()
  for i = 1, 14 do tasks.create(alpha, "Many " .. i) end
  local lines = vim.o.lines
  vim.o.lines = 40
  ui.dashboard()
  settle(500)
  vim.fn.search("Many 12")
  local chosen = row()
  vim.o.lines = 16
  vim.api.nvim_exec_autocmds("VimResized", {})
  settle()
  assert(row() == chosen or row():find("Many 12", 1, true), "Still on Many 12: " .. row())
  vim.cmd("normal ]")
  vim.o.lines = lines
  vim.cmd.close()
end)

T.done("regression #78: panel scope, reveal and paging")
