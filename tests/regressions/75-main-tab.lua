-- #75: a tab for the main checkout always exists beside task tabs, its agent works in the main
-- checkout, and finishing a task reloads the main checkout's buffers of the merged files.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-75" })
local core, tasks, ui = require("taskbay.core"), require("taskbay.store"), require("taskbay.ui")
T.snacks()
core.setup()
local repository = T.create_repository("repo")
local root = core.real(repository.root)
vim.cmd.cd(vim.fn.fnameescape(root))
local function prepare(title)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", true) end)
end
local function settle() vim.wait(50, function() return false end) end
local workspace = prepare("Main tab")

T.case("closing the main tab reopens it first, in the main checkout", function()
  core.open(workspace)
  local task_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabonly!")
  settle()
  local tabs = vim.api.nvim_list_tabpages()
  assert(#tabs == 2 and tabs[2] == task_tab and vim.api.nvim_get_current_tabpage() == task_tab,
    "The main tab must come back first and the task tab stay current")
  assert(core.main_tab() == tabs[1] and core.real(vim.fn.getcwd(-1, 1)) == root, "The main tab works in the main checkout")
  assert(ui.tabline():find("repo main", 1, true), "The main tab names the main checkout and its branch")
end)

T.case("the main tab's agent works in the main checkout, also for a task's file", function()
  vim.api.nvim_set_current_tabpage(core.main_tab())
  local bin = T.temp .. "/bin"
  vim.fn.mkdir(bin, "p")
  vim.fn.writefile({ "#!/bin/sh", "exec sleep 300" }, bin .. "/pi")
  vim.uv.fs_chmod(bin .. "/pi", 493)
  vim.env.PATH = bin .. ":" .. vim.env.PATH
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { pi = { cmd = "pi" } })
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/README.md"))
  require("taskbay.terminal").toggle()
  local term = vim.b.snacks_terminal
  assert(type(term) == "table" and core.real(term.cwd) == root, "The agent must run in the main checkout: " .. vim.inspect(term))
  vim.fn.jobstop(vim.bo.channel)
  vim.cmd.stopinsert()
  vim.api.nvim_buf_delete(0, { force = true })
end)

T.case("finishing reloads the main checkout's buffers of merged files", function()
  vim.cmd.only()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  local readme = vim.api.nvim_get_current_buf()
  vim.cmd.split(vim.fn.fnameescape(root .. "/new.txt"))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "typed, unsaved" })
  local typed = vim.api.nvim_get_current_buf()
  vim.fn.writefile({ "merged" }, workspace.path .. "/README.md")
  vim.fn.writefile({ "from the task" }, workspace.path .. "/new.txt")
  T.choose({ { match = "Finish", answer = "Commit and merge" } })
  T.messages = {}
  T.await(function() core.finish(workspace) end)
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(readme, 0, -1, false), { "merged" }), "README must show the merge")
  assert(vim.api.nvim_buf_get_lines(typed, 0, -1, false)[1] == "typed, unsaved", "Unsaved edits must stay")
  assert(table.concat(T.messages, "\n"):find("Kept unsaved changes in", 1, true), table.concat(T.messages, "\n"))
  vim.bo[typed].modified = false
end)

T.case("taskbay's tabs are marked; any other tab is dim and named by its file", function()
  vim.cmd("$tabnew " .. vim.fn.fnameescape(root .. "/README.md"))
  local line = ui.tabline()
  assert(line:find("%#TaskbayTabMark#", 1, true) and line:find("%#TabLineSel#%3T Tab 3: README.md", 1, true), line)
  vim.cmd.tabprevious()
  assert(ui.tabline():find("%#TaskbayTabOther#%3T Tab 3: README.md", 1, true), ui.tabline())
  vim.cmd("tabclose 3")
end)

T.case("at startup in a Git repository the main tab shows its agent, focus staying put", function()
  vim.env.NVIM = nil -- run.lua and coverage.lua start the tests from Neovim
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.only()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  require("taskbay").setup({ startup_agent = false }) -- first setup: startup waits for SafeState
  settle()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 1, "startup_agent = false shows no agent")
  local terminal = require("taskbay.terminal")
  T.configure({ startup_agent = true })
  vim.cmd.cd(vim.fn.fnameescape(T.temp))
  vim.cmd.enew()
  terminal.startup()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 1, "Outside a Git repository no agent shows")
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  local snacks = _G.Snacks
  _G.Snacks = nil -- not loaded yet: waited for
  terminal.startup()
  _G.Snacks = snacks
  local code = vim.api.nvim_get_current_win()
  assert(vim.wait(2000, function() return #vim.api.nvim_tabpage_list_wins(0) == 2 end, 10), "The agent must show")
  assert(vim.api.nvim_get_current_win() == code and vim.fn.mode() == "n", "Focus stays in the code window")
  local agent = vim.fn.winbufnr(vim.fn.winnr("l"))
  assert(core.real(vim.b[agent].snacks_terminal.cwd) == root, "The agent works in the main checkout")
  terminal.startup() -- already running: nothing more
  assert(#vim.api.nvim_tabpage_list_wins(0) == 2, "A running agent is not shown twice")
  vim.fn.jobstop(vim.bo[agent].channel)
end)

T.done("regression #75: the main tab")
