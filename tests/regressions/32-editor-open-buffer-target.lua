-- #32: editor.open and fields.open resolve vim.b.taskbay_task when outside a task tab.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-32" })
local editor, fields, tasks, core = require("taskbay.editor"), require("taskbay.fields"), require("taskbay.store"), require("taskbay.core")
local repository = T.create_repository("repo")

T.case("editor.open and fields.open use vim.b.taskbay_task outside a task tab", function()
  local task = tasks.create(repository, "Standalone task")
  local target = vim.tbl_extend("force", task, { task_root = repository.root, path = repository.root })
  T.await(function() editor.open(target) end)
  local task_buf = vim.api.nvim_get_current_buf()
  assert(vim.b[task_buf].taskbay_task ~= nil and core.current() == nil)

  local count = #T.messages
  editor.open()
  assert(vim.api.nvim_get_current_buf() == task_buf and #T.messages == count,
    "editor.open() must resolve vim.b.taskbay_task instead of warning: " .. table.concat(T.messages, "\n"))

  fields.open()
  assert(vim.wait(3000, function() return vim.api.nvim_buf_get_name(0):find("task://fields/", 1, true) ~= nil end, 10),
    "fields.open() must resolve vim.b.taskbay_task outside a task tab: " .. table.concat(T.messages, "\n"))
end)

T.done("regression #32: standalone task buffers resolve their target without a task tab")
