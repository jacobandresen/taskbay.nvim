-- #1: choosing a file in an explorer or a picker must not replace the agent terminal: it opens in
-- a code window of its own, whichever window the explorer targets.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-1" })
local core = require("taskbay.core")
T.snacks()
core.setup()
local repository = T.create_repository("repo")
local workspace = {
  id = "regression-1", path = repository.root, common = repository.common, branch = "main", base_ref = "main",
  source = "local", repo = "repo", host = "local", number = 1, title = "Explorer and agent",
}
core.workspaces[workspace.id] = workspace
local readme = repository.root .. "/README.md"
-- The guard runs once the command that changed the window has finished.
local function settle() vim.wait(50, function() return false end) end

T.case("picked files open in the task window, not over the agent", function()
  core.open(workspace)
  local job = T.job(workspace)
  core.show(workspace)
  local agent = vim.fn.win_findbuf(job.buf)[1]
  local main = require("snacks.picker.core.main").new():find()
  assert(main ~= agent and vim.api.nvim_win_get_buf(main) ~= job.buf,
    "Snacks must choose the task window for picked files")
  -- An explorer that edits in the window it last saw (netrw, neo-tree, ...) targets the agent.
  vim.api.nvim_set_current_win(agent)
  vim.cmd.edit(vim.fn.fnameescape(readme))
  settle()
  assert(vim.api.nvim_win_get_buf(agent) == job.buf, "The agent terminal must still be shown")
  assert(vim.api.nvim_get_current_win() ~= agent and vim.api.nvim_buf_get_name(0) == readme,
    "The file must open, focused, in a code window of its own")
end)

T.case("a file opened over the only window, the agent's, gets a split beside it", function()
  local job = core.jobs[workspace.id]
  local agent = vim.fn.win_findbuf(job.buf)[1]
  vim.api.nvim_set_current_win(agent)
  vim.cmd.only()
  vim.cmd.edit(vim.fn.fnameescape(readme))
  settle()
  assert(vim.api.nvim_win_get_buf(agent) == job.buf, "The agent terminal must still be shown")
  assert(vim.api.nvim_buf_get_name(0) == readme and #vim.api.nvim_tabpage_list_wins(0) == 2,
    "The file must open in a new window beside the agent")
end)

T.case("a code window whose buffer cannot be abandoned keeps it; the file gets a split", function()
  local job = core.jobs[workspace.id]
  local agent = vim.fn.win_findbuf(job.buf)[1]
  vim.api.nvim_set_current_win(agent)
  vim.cmd.only()
  vim.cmd("leftabove vnew")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
  local unsaved = vim.api.nvim_get_current_buf()
  vim.o.hidden = false
  vim.api.nvim_set_current_win(agent)
  vim.cmd.edit(vim.fn.fnameescape(readme))
  settle()
  vim.o.hidden = true
  assert(vim.api.nvim_win_get_buf(agent) == job.buf and #vim.fn.win_findbuf(unsaved) == 1,
    "The agent and the unsaved buffer must both stay shown")
  assert(vim.api.nvim_buf_get_name(0) == readme and #vim.api.nvim_tabpage_list_wins(0) == 3,
    "The file must open in a split of its own")
  vim.api.nvim_buf_delete(unsaved, { force = true })
end)

T.case("a quickfix list or explorer sidebar is not taken for the file", function()
  local job = core.jobs[workspace.id]
  local agent = vim.fn.win_findbuf(job.buf)[1]
  vim.api.nvim_set_current_win(agent)
  vim.cmd.only()
  vim.cmd("leftabove vnew")
  vim.bo.buftype, vim.wo.winfixbuf = "nofile", true
  local sidebar = vim.api.nvim_get_current_buf()
  vim.fn.setqflist({ { filename = readme, lnum = 1, text = "x" } })
  vim.cmd("topleft copen")
  vim.api.nvim_set_current_win(agent)
  vim.cmd.edit(vim.fn.fnameescape(readme))
  settle()
  assert(vim.api.nvim_win_get_buf(agent) == job.buf and #vim.fn.win_findbuf(sidebar) == 1
    and vim.fn.getqflist({ winid = 0 }).winid ~= 0 and vim.api.nvim_buf_get_name(0) == readme,
    "The file must get a window of its own")
  vim.cmd.cclose()
  vim.api.nvim_buf_delete(sidebar, { force = true })
end)

T.case("a new task opens beside a window pinned with winfixbuf", function()
  vim.cmd.tabnew()
  vim.wo.winfixbuf = true
  local pinned = vim.api.nvim_get_current_win()
  require("taskbay.editor").compose({ root = repository.root, repo = "repo", source = "local" })
  assert(vim.api.nvim_get_current_win() ~= pinned and vim.api.nvim_buf_get_name(0):find("^task://new/"),
    "The draft must open in a window of its own")
  vim.cmd("tabclose!")
end)

T.case("hiding the agent does not bring it back", function()
  local job = core.jobs[workspace.id]
  core.hide(vim.fn.win_findbuf(job.buf)[1])
  assert(#vim.fn.win_findbuf(job.buf) == 0, "A hidden agent stays hidden")
end)

T.done("regression #1: picked files keep out of the agent window")
