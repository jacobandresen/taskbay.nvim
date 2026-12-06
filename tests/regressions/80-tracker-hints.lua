-- #80: the tracker integration explains itself: exporting a task already linked to an issue warns
-- before creating another, Space a P in a local task says how local tasks are saved and exported,
-- tracker keys in the panel say how to turn the integration on, and a narrow winbar keeps its left.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-80", settings = { remote_enabled = true } })
local core, tasks, editor, ui = require("taskbay.core"), require("taskbay.store"), require("taskbay.editor"),
  require("taskbay.ui")
T.snacks()
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }

T.case("exporting a linked task warns that it creates another issue", function()
  local target = tasks.create(repository, "Linked")
  target.task_root = repository.root
  local meta = tasks.get_meta(target)
  meta.origin = "github:github.com/team/repo#9"
  tasks.set_meta(target, meta)
  local asked
  core.repository = (function(original)
    return function(root, kind) return kind == "local" and original(root, kind) or { host = "github.com", repo = "team/repo", root = root } end
  end)(core.repository)
  core.choose = function(_, prompt) asked = prompt return "Cancel" end
  T.await(function() require("taskbay.remote").export_task(target) end)
  vim.wait(500, function() return asked ~= nil end, 10)
  assert(asked and asked:find("already linked to github:github.com/team/repo#9", 1, true), tostring(asked))
end)

T.case("Space a P in a local task explains instead of typing", function()
  local target = tasks.create(repository, "Local text")
  target.task_root = repository.root
  editor.open(target)
  assert(vim.wait(3000, function() return vim.b.taskbay_task ~= nil end, 10))
  T.messages = {}
  vim.api.nvim_feedkeys(vim.keycode(core.settings().keys.publish), "x", false)
  assert(not vim.bo.modified and T.notified("Local tasks save with :write"), table.concat(T.messages, "\n"))
end)

T.case("tracker keys in the panel explain while the integration is off", function()
  T.configure({ remote_enabled = false })
  ui.dashboard()
  T.messages = {}
  vim.api.nvim_feedkeys("I", "x", false)
  assert(T.notified("integration is disabled"), table.concat(T.messages, "\n"))
  vim.cmd.close()
end)

T.case("a task copied from an issue names it in the panel, and :TaskbayExport there takes the row", function()
  T.configure({ remote_enabled = true })
  local target = tasks.create(repository, "Copied")
  target.task_root = repository.root
  local meta = tasks.get_meta(target)
  meta.origin, meta.state = "github.com/team/repo#12", "closed"
  tasks.set_meta(target, meta)
  ui.dashboard()
  assert(vim.wait(2000, function()
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("#12 closed", 1, true) ~= nil
  end, 10), table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"))
  for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find("Copied", 1, true) then vim.api.nvim_win_set_cursor(0, { i, 0 }) end
  end
  local remote, exported = require("taskbay.remote"), nil
  local export = remote.export_task
  remote.export_task = function(t) exported = t end
  if vim.fn.exists(":TaskbayExport") == 0 then ui.setup() end
  vim.cmd("TaskbayExport")
  remote.export_task = export
  assert(exported and exported.number == target.number, vim.inspect(exported))
  vim.cmd.close()
end)

T.case("a winbar too long for its window keeps its start", function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.cmd("vsplit")
  vim.api.nvim_win_set_buf(0, buf)
  vim.api.nvim_win_set_width(0, 20)
  core.winbar(buf, " Start of a long winbar text that cannot fit ")
  local shown = vim.api.nvim_eval_statusline(vim.wo.winbar, { winid = 0, use_winbar = true }).str
  assert(shown:find("^ Start of"), shown)
  vim.cmd.close()
end)

T.done("regression #80: tracker hints")
