-- #29: opening Fields from the panel while a pinned agent window is focused splits instead of failing with E1513.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-29" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local ui, fields = require("taskbay.ui"), require("taskbay.fields")
local repository = T.create_repository("repo")
_G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, { __call = function() return repository.root end }) }

T.case("Fields opens beside a pinned agent window without E1513", function()
  local task = tasks.create(repository, "Pinned Fields")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  core.open(workspace)
  local job = T.job(workspace)
  core.show(workspace)
  vim.cmd.stopinsert()
  local agent_win = vim.api.nvim_get_current_win()
  assert(vim.wo[agent_win].winfixbuf and vim.api.nvim_win_get_buf(agent_win) == job.buf)

  ui.dashboard()
  assert(vim.wait(3000, function() return vim.api.nvim_buf_line_count(0) > 3 end, 10))
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  vim.fn.feedkeys("f", "xt")
  assert(vim.wait(3000, function() return vim.api.nvim_buf_get_name(0):find("task://fields/", 1, true) ~= nil end, 10),
    "Fields must open from the panel: " .. table.concat(T.messages, "\n"))
  local fields_win = vim.api.nvim_get_current_win()
  assert(fields_win ~= agent_win and vim.api.nvim_win_get_buf(agent_win) == job.buf and vim.wo[agent_win].winfixbuf,
    "The agent terminal window must remain pinned to its buffer")

  -- Reopening Fields from the pinned window focuses the existing Fields window rather than opening another split.
  local wins_before = #vim.api.nvim_tabpage_list_wins(0)
  vim.api.nvim_set_current_win(agent_win)
  fields.open(workspace)
  assert(vim.api.nvim_get_current_win() == fields_win and #vim.api.nvim_tabpage_list_wins(0) == wins_before,
    "Reopening Fields must reuse its existing window")

  -- Returning from Fields when the Task buffer is not loaded opens it cleanly, and when loaded focuses it.
  vim.api.nvim_set_current_win(agent_win)
  fields.close(workspace)
  assert(vim.wait(3000, function() return vim.b.taskbay_task ~= nil end, 10))
  local task_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_current_win(agent_win)
  fields.close(workspace)
  assert(vim.api.nvim_win_get_buf(0) == task_buf)
end)

T.done("regression #29: Fields opens safely from pinned agent windows")
