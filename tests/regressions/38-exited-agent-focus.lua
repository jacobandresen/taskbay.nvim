local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-38",
})
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
core.setup()

T.case("returning to a stopped task preserves code focus and hidden terminals", function()
  local other = vim.api.nvim_get_current_tabpage()
  local task = tasks.create(repository, "Stopped agent focus")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  core.open(workspace)
  local tab, code = vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win()
  local job = T.job(workspace)
  core.show(workspace)
  local terminal = vim.api.nvim_get_current_win()
  vim.cmd.stopinsert()

  local function return_to_task()
    vim.api.nvim_set_current_win(code)
    vim.api.nvim_set_current_tabpage(other)
    vim.api.nvim_set_current_tabpage(tab)
  end

  return_to_task()
  assert(vim.api.nvim_get_current_win() == terminal, "A live agent still receives focus on TabEnter")
  vim.cmd.stopinsert()
  vim.api.nvim_win_close(terminal, false)
  vim.api.nvim_set_current_tabpage(other)
  core.open(workspace)
  assert(vim.api.nvim_get_current_win() == code and #vim.api.nvim_tabpage_list_wins(tab) == 1,
    "core.open keeps code focus and a hidden live terminal closed")
  core.show(workspace)
  terminal = vim.api.nvim_get_current_win()
  vim.cmd.stopinsert()
  vim.fn.jobstop(job.channel)
  assert(vim.wait(5000, function() return job.exited end, 10), "The terminal job must exit")

  return_to_task()
  assert(vim.api.nvim_get_current_win() == code, "A visible exited terminal must not steal code focus")

  vim.api.nvim_win_close(terminal, false)
  local count = #vim.api.nvim_tabpage_list_wins(tab)
  return_to_task()
  assert(vim.api.nvim_get_current_win() == code, "A hidden exited terminal must not steal code focus")
  assert(#vim.api.nvim_tabpage_list_wins(tab) == count, "Returning must not reopen an exited terminal")
end)

T.done("regression #38: stopped task tabs preserve code focus and layout")
