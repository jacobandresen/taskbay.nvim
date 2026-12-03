-- Focus into and out of a task's agent terminal with real keys and mouse clicks: every way in lands
-- in the agent's input (Terminal mode), and the ways out leave the code window in Normal mode.
-- Run: timeout 180 nvim --headless -u NONE -i NONE -l tests/focus.lua
local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/harness.lua")({ name = "taskbay-focus" })
local lua, keys, wait_for, step = H.lua, H.keys, H.wait_for, H.step

local in_agent = "return vim.api.nvim_get_current_buf() == e2e.job(1).buf and vim.fn.mode() == 't'"
local in_code = "return vim.bo.buftype ~= 'terminal' and vim.fn.mode() == 'n'"
local function leave()
  keys("<C-\\><C-n><C-w>h")
  wait_for("Ctrl-\\ Ctrl-n then Ctrl-w h must return to the code window in Normal mode", in_code)
end

H.run("taskbay focus: window keys, mouse, Space a p and F6 move focus into the agent's input and back out", function()
  H.boot()
  vim.fn.writefile({}, H.release)
  keys("<Esc>:TaskbayNew Focus<CR>")
  wait_for("The task must open", "return vim.b.taskbay_task ~= nil")
  keys("Go<CR>Nothing to change. [no changes]<Esc>:write<CR>")
  wait_for("The task must save", "return not vim.bo.modified")
  keys("<Esc><Space>aw")
  wait_for("The panel must list the task", "return e2e.dashboard_row(1) ~= nil")
  lua("vim.api.nvim_win_set_cursor(0, { e2e.dashboard_row(1), 0 })")
  keys("p")
  wait_for("The agent must start and settle", "local job = e2e.job(1) return job ~= nil and job.activity == 'idle'", 15000)

  step("a started agent takes input; the task tab says how to leave it")
  wait_for("A new agent has focus in Terminal mode", in_agent)
  assert(lua([[
    local code = vim.fn.win_findbuf(vim.fn.bufnr("#"))[1] or vim.api.nvim_tabpage_list_wins(0)[1]
    return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(code), 0, -1, false), "\n")
  ]]):find("F6 hides, Ctrl-\\ Ctrl-n leaves its input", 1, true), "The task tab names the keys out of the agent")
  -- Enter: a stand-in agent that has not switched its terminal to raw mode yet only reads whole lines.
  keys("hello<CR>")
  wait_for("Typed text must reach the agent", [[
    local file = vim.fn.glob(... .. "/**/paste.txt", false, true)[1]
    return file ~= nil and table.concat(vim.fn.readfile(file)):find("hello", 1, true) ~= nil
  ]], 8000, H.temp)

  step("Ctrl-w h types into the agent; Ctrl-\\ Ctrl-n first leaves its input")
  keys("<C-w>h")
  vim.wait(200)
  assert(lua(in_agent), "Window keys in Terminal mode belong to the agent")
  leave()

  step("Ctrl-w l back into the agent lands in its input, even scrolled away from it")
  keys("<C-w>l")
  wait_for("Window keys must enter the agent in Terminal mode", in_agent)
  keys("<C-\\><C-n>gg<C-w>h")
  wait_for("Back in code", in_code)
  keys("<C-w>l")
  wait_for("Re-entering a scrolled agent must still enter Terminal mode", in_agent)
  leave()

  step("a mouse click into the agent lands in its input")
  local pos = lua([[
    local win = vim.fn.win_findbuf(e2e.job(1).buf)[1]
    local position = vim.api.nvim_win_get_position(win)
    return { position[1] + 3, position[2] + 5 }
  ]])
  H.rpc("nvim_input_mouse", "left", "press", "", 0, pos[1], pos[2])
  H.rpc("nvim_input_mouse", "left", "release", "", 0, pos[1], pos[2])
  wait_for("A click must enter the agent in Terminal mode", in_agent)
  leave()

  step("closing the panel returns to the agent in the mode it had")
  keys("<C-w>l")
  wait_for("Into the agent", in_agent)
  keys("<C-\\><C-n><Space>aw")
  wait_for("The panel must open", "return e2e.float_lines('Task Workspaces') ~= nil")
  keys("q")
  wait_for("Closing the panel must return to the agent",
    "return vim.api.nvim_get_current_buf() == e2e.job(1).buf and e2e.float_lines('Task Workspaces') == nil")
  vim.wait(200)
  assert(lua("return vim.fn.mode() == 'n'"), "Closing the panel must not switch the agent back into input")
  keys("<C-w>h")
  wait_for("Back in code", in_code)

  step("Space a p focuses a visible agent instead of hiding it")
  keys("<Space>ap")
  wait_for("Space a p must focus the visible agent", in_agent)
  keys("<C-\\><C-n><Space>ap")
  wait_for("Space a p in the agent's own window hides it",
    "return #vim.fn.win_findbuf(e2e.job(1).buf) == 0 and vim.fn.mode() == 'n'")
  keys("<Space>ap")
  wait_for("Space a p shows the hidden agent again with focus", in_agent)

  step("F6 hides the agent from its input and brings it back into input")
  keys("<F6>")
  wait_for("F6 must hide the agent and leave Normal mode in code",
    "return #vim.fn.win_findbuf(e2e.job(1).buf) == 0 and vim.fn.mode() == 'n'")
  keys("<F6>")
  wait_for("F6 must show the agent with focus in its input", in_agent)
  leave()

  step("code that passes through the agent's window leaves no insert mode behind")
  lua([[
    local code = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(vim.fn.win_findbuf(e2e.job(1).buf)[1])
    vim.api.nvim_set_current_win(code)
  ]])
  vim.wait(200)
  assert(lua(in_code), "Passing through the agent must not start insert mode in code")

  step("an exited agent's window is entered in Normal mode")
  lua("vim.fn.jobstop(e2e.job(1).channel)")
  wait_for("The agent must exit", "return e2e.job(1).exited")
  keys("<C-w>l")
  wait_for("An exited agent is entered without Terminal mode",
    "return vim.api.nvim_get_current_buf() == e2e.job(1).buf and vim.fn.mode() == 'n'")
  vim.wait(200)
  assert(lua("return vim.fn.mode() == 'n'"), "An exited agent must stay in Normal mode")
end)
