-- #69: the panel lists every local task; it used to stop at 200 and hide the newest.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-69" })
local tasks, ui = require("taskbay.store"), require("taskbay.ui")
local repository = T.create_repository("repo")
_G.LazyVim = { root = setmetatable({}, { __call = function() return repository.root end }) }

T.case("201 tasks show as 201", function()
  for i = 1, 201 do tasks.create(repository, "Task " .. i) end
  ui.setup()
  ui.dashboard()
  assert(vim.wait(5000, function()
    return (vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""):find("201 tasks", 1, true) ~= nil
  end, 20), "The panel must count all 201 tasks: " .. (vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""))
end)

T.done("regression #69: the panel lists every task")
