-- #30: hiding the sole non-floating agent window swaps to a blank buffer even when a floating window is open.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-30" })
local core, tasks, terminal = require("taskbay.core"), require("taskbay.store"), require("taskbay.terminal")
local repository = T.create_repository("repo")
_G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, { __call = function() return repository.root end }) }

T.case("toggle hides the sole agent window while a float is visible", function()
  local task = tasks.create(repository, "Toggle with float")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  core.open(workspace)
  local job = T.job(workspace)
  core.show(workspace)
  vim.cmd.stopinsert()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) ~= job.buf then vim.api.nvim_win_close(win, true) end
  end
  local float_buf = vim.api.nvim_create_buf(false, true)
  local float_win = vim.api.nvim_open_win(float_buf, false, { relative = "editor", width = 12, height = 2, row = 0, col = 0 })

  terminal.toggle()
  assert(vim.api.nvim_get_current_buf() ~= job.buf and not vim.wo.winfixbuf and not job.exited,
    "The sole normal window must swap to an unpinned blank buffer while the float stays open")
  vim.api.nvim_win_close(float_win, true)
end)

T.done("regression #30: toggling agent terminal works alongside floating windows")
