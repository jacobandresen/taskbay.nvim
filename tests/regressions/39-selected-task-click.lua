local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/harness.lua")({
  name = "taskbay-regression-39",
})
local lua = H.lua

local function click(label, button)
  local col = lua([[
    vim.cmd.redrawtabline()
    local text = vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str
    local start = assert(text:find(..., 1, true), text)
    return vim.fn.strdisplaywidth(text:sub(1, start - 1))
  ]], label)
  H.rpc("nvim_input_mouse", button or "left", "press", "", 0, 0, col)
  H.rpc("nvim_input_mouse", button or "left", "release", "", 0, 0, col)
end

H.run("regression #39: real tabline clicks focus selected task agents", function()
  H.boot()
  lua([[
    local root = ...
    vim.o.mouse = "a"
    local core = require("taskbay.core")
    _G.mouse_other = vim.api.nvim_get_current_tabpage()
    _G.mouse_ws = { id = "mouse", path = root, common = root .. "/.git", branch = "main", base_ref = "main",
      source = "github", repo = "test/repo", host = "github.com", number = 42, title = "Mouse focus" }
    core.workspaces.mouse = mouse_ws
    core.open(mouse_ws)
    _G.mouse_tab, _G.mouse_code = vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "hide"
    local job = { buf = buf, activity = "idle" }
    vim.api.nvim_buf_call(buf, function()
      job.channel = vim.fn.jobstart({ "sleep", "120" }, {
        term = true, on_exit = function() job.exited = true end,
      })
    end)
    core.jobs.mouse = job
    core.show(mouse_ws)
    _G.mouse_terminal = vim.api.nvim_get_current_win()
    vim.cmd.stopinsert()
    vim.api.nvim_set_current_win(mouse_code)
  ]], H.repo)

  click("repo#42")
  H.wait_for("Clicking the selected task must focus its terminal in input mode", [[
    return vim.api.nvim_get_current_tabpage() == mouse_tab
      and vim.api.nvim_get_current_win() == mouse_terminal and vim.fn.mode() == "t"
  ]])

  lua([[
    vim.cmd.stopinsert()
    require("taskbay.terminal").toggle()
    assert(not vim.api.nvim_win_is_valid(mouse_terminal))
  ]])
  click("repo#42")
  H.wait_for("Clicking the selected task must reveal its hidden live terminal", [[
    return vim.api.nvim_get_current_buf() == require("taskbay.core").jobs.mouse.buf and vim.fn.mode() == "t"
  ]])

  click("project main")
  H.wait_for("Unrelated tabs retain native mouse selection", "return vim.api.nvim_get_current_tabpage() == mouse_other")
  click("repo#42")
  H.wait_for("Clicking another task tab must focus its live terminal", [[
    return vim.api.nvim_get_current_tabpage() == mouse_tab
      and vim.api.nvim_get_current_buf() == require("taskbay.core").jobs.mouse.buf and vim.fn.mode() == "t"
  ]])

  lua("vim.cmd.stopinsert(); vim.api.nvim_set_current_win(mouse_code)")
  click("repo#42", "right")
  assert(lua("return vim.api.nvim_get_current_win() == mouse_code"), "Right click must not focus the agent")

  local pos = lua([[
    local win = vim.fn.win_findbuf(require("taskbay.core").jobs.mouse.buf)[1]
    return vim.api.nvim_win_get_position(win)
  ]])
  H.rpc("nvim_input_mouse", "left", "press", "", 0, pos[1] + 1, pos[2] + 1)
  H.rpc("nvim_input_mouse", "left", "release", "", 0, pos[1] + 1, pos[2] + 1)
  H.wait_for("Clicking inside the terminal must retain normal window focus", [[
    return vim.api.nvim_get_current_buf() == require("taskbay.core").jobs.mouse.buf
  ]])

  lua("vim.cmd.stopinsert(); vim.fn.jobstop(require('taskbay.core').jobs.mouse.channel)")
  H.wait_for("The agent must stop", "return require('taskbay.core').jobs.mouse.exited == true")
  lua("require('taskbay.terminal').toggle(); _G.mouse_windows = #vim.api.nvim_tabpage_list_wins(mouse_tab)")
  click("repo#42")
  H.wait_for("Clicking the selected stopped task must preserve its code window", [[
    return vim.api.nvim_get_current_win() == mouse_code
      and #vim.api.nvim_tabpage_list_wins(mouse_tab) == mouse_windows
  ]])

  lua([[
    local core = require("taskbay.core")
    _G.mouse_prepared = vim.tbl_extend("force", mouse_ws, { id = "prepared", number = 43, title = "Prepared" })
    core.workspaces.prepared = mouse_prepared
    core.open(mouse_prepared)
    _G.mouse_prepared_tab = vim.api.nvim_get_current_tabpage()
    vim.api.nvim_set_current_tabpage(mouse_other)
  ]])
  click("repo#43")
  H.wait_for("Prepared tasks keep their code tab without starting an agent", [[
    return vim.api.nvim_get_current_tabpage() == mouse_prepared_tab
      and vim.bo.buftype ~= "terminal" and require("taskbay.core").jobs.prepared == nil
  ]])
end)
