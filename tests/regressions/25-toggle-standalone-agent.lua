-- #25 (and #14): F6 in a standalone agent terminal hides it, also when Neovim's working
-- directory is outside the repository the agent was opened for.
local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/harness.lua")({ name = "taskbay-regression-25" })
local lua, wait_for, keys = H.lua, H.wait_for, H.keys
local elsewhere = H.temp .. "/elsewhere"
vim.fn.mkdir(elsewhere, "p")
-- A pi that just waits, ahead of the harness's scripted one (which needs a task's status file).
vim.fn.mkdir(H.temp .. "/standalone-bin", "p")
vim.fn.writefile({ "#!/bin/sh", "trap 'exit 0' TERM HUP", "while :; do sleep 1; done" }, H.temp .. "/standalone-bin/pi")
assert(vim.uv.fs_chmod(H.temp .. "/standalone-bin/pi", 493))

H.run("regression #25: F6 hides the standalone agent terminal", function()
  H.boot({ cwd = elsewhere })
  lua([[
    local bin, file = ...
    vim.env.PATH = bin .. ":" .. vim.env.PATH
    -- Even when Snacks' own terminal auto_insert is off, entering the standalone agent enters input.
    Snacks.config.terminal = { auto_insert = false, start_insert = false }
    vim.cmd.edit(vim.fn.fnameescape(file))
    require("taskbay.terminal").toggle()
    _G.agent_buf = vim.api.nvim_get_current_buf()
  ]], H.temp .. "/standalone-bin", H.repo .. "/README.md")
  assert(lua("return vim.bo[agent_buf].buftype") == "terminal", "The agent terminal must open")
  wait_for("Terminal input", "return vim.fn.mode() == 't'")
  -- Leaving to code and re-entering via window keys or Space a p lands back in terminal input.
  keys("<C-\\><C-n><C-w>h")
  wait_for("In code window", "return vim.api.nvim_get_current_buf() ~= agent_buf and vim.fn.mode() == 'n'")
  keys("<C-w>l")
  wait_for("Window keys into standalone agent must enter terminal input",
    "return vim.api.nvim_get_current_buf() == agent_buf and vim.fn.mode() == 't'")
  keys("<C-\\><C-n><C-w>h")
  wait_for("Back in code", "return vim.api.nvim_get_current_buf() ~= agent_buf and vim.fn.mode() == 'n'")
  keys("<Space>ap")
  wait_for("Space a p into standalone agent must enter terminal input",
    "return vim.api.nvim_get_current_buf() == agent_buf and vim.fn.mode() == 't'")
  -- Closing a float over Normal-mode standalone agent keeps Normal mode.
  keys("<C-\\><C-n><Space>aw")
  wait_for("Panel open", "return e2e.float_lines('Tasks') ~= nil")
  keys("q")
  wait_for("Closing panel keeps standalone agent in Normal mode",
    "return vim.api.nvim_get_current_buf() == agent_buf and e2e.float_lines('Tasks') == nil")
  vim.wait(150)
  assert(lua("return vim.fn.mode() == 'n'"), "Closing a float must not force Normal-mode standalone agent into input")
  keys("i")
  wait_for("Back in terminal input", "return vim.fn.mode() == 't'")
  keys("<F6>")
  wait_for("F6 must hide the agent terminal", "return #vim.fn.win_findbuf(agent_buf) == 0")
  assert(lua("return #Snacks.terminal.list()") == 1, "F6 must not start a second agent")
  keys("<F6>")
  wait_for("F6 must show the same agent again", "return vim.api.nvim_get_current_buf() == agent_buf")
  assert(lua("return #Snacks.terminal.list()") == 1, "Showing it again must not start another agent")
  assert(lua("return vim.b[agent_buf].taskbay_agent") == true, "The standalone terminal is an agent")
  -- A file opened over the standalone agent goes to a code window; the agent stays.
  lua("vim.cmd.stopinsert() vim.cmd.edit(vim.fn.fnameescape(...))", H.repo .. "/README.md")
  wait_for("The file must open beside the standalone agent", [[
    return #vim.fn.win_findbuf(agent_buf) == 1 and vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0):sub(-9) == "README.md"
  ]])
  lua("vim.api.nvim_set_current_win(vim.fn.win_findbuf(agent_buf)[1]) vim.cmd.split()")
  wait_for("A split of the standalone agent must not show it twice", "return #vim.fn.win_findbuf(agent_buf) == 1")
  -- Alone in its tab, Snacks would close the agent's window for a file opened over it.
  lua("vim.cmd.stopinsert() vim.api.nvim_set_current_win(vim.fn.win_findbuf(agent_buf)[1]) vim.cmd.only() vim.cmd.edit(vim.fn.fnameescape(...))",
    H.repo .. "/README.md")
  wait_for("Alone in its tab, the standalone agent must keep its window", [[
    return #vim.fn.win_findbuf(agent_buf) == 1 and #vim.fn.win_findbuf(vim.fn.bufnr(...)) == 1
  ]], nil, H.repo .. "/README.md")
  -- F6 in another tab brings the agent there instead of hiding it out of sight.
  lua("vim.cmd.stopinsert() vim.cmd('tabedit ' .. vim.fn.fnameescape(...)) require('taskbay.terminal').toggle()",
    H.repo .. "/README.md")
  wait_for("F6 in another tab must move the agent there", [[
    local wins = vim.fn.win_findbuf(agent_buf)
    return #wins == 1 and vim.api.nvim_win_get_tabpage(wins[1]) == vim.api.nvim_get_current_tabpage()
  ]])
  lua("vim.cmd.stopinsert(); for _, t in ipairs(Snacks.terminal.list()) do vim.fn.jobstop(vim.bo[t.buf].channel) end")
end)
