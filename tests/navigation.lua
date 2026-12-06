-- Navigation between tabs, windows and agents, case by case: every way to reach a task (the panel's
-- Enter and digits, tabline clicks, tab switches, core.open, the agent key) for every state a task
-- can be in (new, prepared, live, hidden, stopped, missing, finished), and the window commands that
-- move or close an agent (:only, :q, Ctrl-w T, :tabclose, :tabonly, :bwipeout).
-- Run: nvim --headless -u NONE -i NONE -l tests/navigation.lua
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/lib.lua")({ name = "navigation" })
local core, ui, tasks, terminal = require("taskbay.core"), require("taskbay.ui"), require("taskbay.store"),
  require("taskbay.terminal")
local repository = T.create_repository("repo", { ["README.md"] = { "# repo" }, ["a.txt"] = { "a" } })
local root = core.real(repository.root)
vim.cmd.cd(vim.fn.fnameescape(root))
vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
ui.setup()

-- Helpers -------------------------------------------------------------------------------------

local function wins(tab) return vim.api.nvim_tabpage_list_wins(tab or 0) end
local function buf_of(win) return vim.api.nvim_win_get_buf(win or 0) end
local function tab_of(workspace)
  return vim.iter(vim.api.nvim_list_tabpages()):find(function(tab) return vim.t[tab].taskbay_workspace == workspace.id end)
end
-- Focus is in a window for code: not a float, not a terminal.
local function in_code()
  return not core.floating(0) and vim.bo.buftype ~= "terminal"
end
local function shown(job) return vim.fn.win_findbuf(job.buf) end
local function in_agent(job) return buf_of() == job.buf end
local function panel_open()
  return vim.iter(vim.api.nvim_list_wins()):any(function(win) return vim.bo[buf_of(win)].filetype == "taskbay" end)
end
local function settle_panel()
  assert(vim.wait(3000, function() return vim.bo.filetype == "taskbay" and vim.api.nvim_buf_line_count(0) > 3 end, 10),
    "The panel must open")
  T.sleep(150) -- its pending rows reload asynchronously
end
local function open_panel()
  ui.dashboard()
  settle_panel()
end
-- Put the panel's cursor on the row of task number; returns the row.
local function select_row(number)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  for row = 4, #lines do
    if lines[row]:find(" #" .. number .. " ", 1, true) then
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      return row
    end
  end
  error("No panel row for #" .. number .. ":\n" .. table.concat(lines, "\n"))
end
-- Run the panel's own mapping for key, as pressing it would.
local function press(key)
  local map = vim.fn.maparg(key, "n", false, true)
  assert(map.buffer == 1 and map.callback, "The panel maps no " .. key)
  map.callback()
end
-- Wait until predicate holds; failures name what was expected and the messages shown.
local function until_(what, predicate, ms)
  assert(vim.wait(ms or 3000, predicate, 10), what .. "; messages:\n" .. table.concat(T.messages, "\n"))
end
local function go_main() vim.api.nvim_set_current_tabpage(core.main_tab()) end
local function enter_row(number, key, what, predicate, ms)
  open_panel()
  select_row(number)
  press(key or "<CR>")
  if what then until_(what, predicate, ms) end
end
local function delete_workspaces(...)
  for _, workspace in ipairs({ ... }) do
    go_main()
    T.await(function() core.delete(workspace) end)
  end
end
local function stop(job)
  vim.fn.jobstop(job.channel)
  until_("The agent must exit", function() return job.exited end)
end
-- A clean slate between cases: only the main tab, showing README, outside insert mode.
local function reset()
  vim.cmd.stopinsert()
  if core.floating(0) then vim.cmd.close() end
  go_main()
  vim.cmd("silent! tabonly!")
  vim.cmd("silent! only!")
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  T.sleep(60) -- TabClosed handlers
  T.messages = {}
end

local prepared = T.prepare(repository, "Prepared task")
local live = T.prepare(repository, "Live task")
local stopped = T.prepare(repository, "Stopped task")
local finished = T.prepare(repository, "Finished task")
finished.finished = true
local live_job = T.job(live)
local stopped_job = T.job(stopped)
stopped.started = true
stop(stopped_job)

-- The panel's Enter and digits ----------------------------------------------------------------

T.case("Enter on a prepared row opens its tab at the code window, without an agent", function()
  reset()
  enter_row(prepared.number, "<CR>", "Enter must reach the task's tab", function() return vim.t.taskbay_workspace == prepared.id end)
  assert(in_code() and not panel_open() and core.jobs[prepared.id] == nil, "A prepared task opens for code only")
  assert(core.real(vim.fn.getcwd()) == prepared.path, "The task tab works in its worktree")
end)

T.case("Enter on a live row shows its hidden agent and focuses it, from any tab", function()
  reset()
  assert(#shown(live_job) == 0, "The agent starts hidden")
  enter_row(live.number, "<CR>", "Enter must focus the live agent", function() return in_agent(live_job) end)
  assert(vim.t.taskbay_workspace == live.id and #shown(live_job) == 1, "The agent shows once, in its own tab")
  -- From the code window beside it, Enter focuses the already-visible agent without opening another.
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  assert(in_code())
  enter_row(live.number, "<CR>", "Enter from code must focus the visible agent", function() return in_agent(live_job) end)
  assert(#shown(live_job) == 1, "The visible agent is not shown twice")
  -- From another task's tab the same key moves there; the agent is not shown twice.
  core.open(prepared)
  enter_row(live.number, "<CR>", "Enter from another task tab must focus the live agent", function() return in_agent(live_job) end)
  assert(#shown(live_job) == 1 and vim.t.taskbay_workspace == live.id, vim.inspect(shown(live_job)))
end)

T.case("Enter on a stopped row opens the code window, not the exited terminal", function()
  reset()
  core.open(stopped)
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, stopped_job.buf) -- the exited terminal is still on screen
  local count = #wins()
  go_main()
  enter_row(stopped.number, "<CR>", "Enter must reach the stopped task's tab", function() return vim.t.taskbay_workspace == stopped.id end)
  assert(in_code(), "A stopped task opens at its code window")
  assert(#wins() == count, "No window opens or closes")
end)

T.case("Enter on a finished row opens its tab", function()
  reset()
  enter_row(finished.number, "<CR>", "Enter must reach the finished task's tab", function() return vim.t.taskbay_workspace == finished.id end)
  assert(in_code(), "A finished task opens at its code window")
end)

T.case("Enter on an external row opens its tab at the code window without starting an agent", function()
  reset()
  local ext = T.prepare(repository, "External task")
  T.owner(ext, "live")
  enter_row(ext.number, "<CR>", "Enter must reach the external task's tab", function() return vim.t.taskbay_workspace == ext.id end)
  assert(in_code() and core.jobs[ext.id] == nil, "An external task opens for code without a local agent")
  T.fails(function() T.await(function() core.delete(ext) end) end, "Another Neovim")
  core.write(core.directory(ext) .. "/owner.json", "{}")
  delete_workspaces(ext)
end)

T.case("digits jump to their row; a digit past the last row keeps the panel open", function()
  reset()
  open_panel()
  local first = vim.api.nvim_buf_get_lines(0, 3, 4, false)[1]
  press("1")
  until_("1 must go to the first row's task", function() return not panel_open() and core.current() ~= nil end)
  local workspace = core.current()
  assert(workspace and first:find(" #" .. workspace.number .. " ", 1, true), first)
  reset()
  open_panel()
  press("9")
  T.sleep(50)
  assert(panel_open() and vim.bo.filetype == "taskbay", "9 without a ninth row must keep the panel")
  vim.cmd.close()
end)

T.case("the panel's cursor never rests on its header lines", function()
  reset()
  open_panel()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  assert(vim.api.nvim_win_get_cursor(0)[1] == 4, "The cursor must move to the first row")
  vim.cmd.close()
end)

T.case("the panel opened from a task tab starts on that task's row", function()
  reset()
  core.open(stopped)
  open_panel()
  local line = vim.api.nvim_get_current_line()
  assert(line:find(" #" .. stopped.number .. " ", 1, true), "The cursor must start on the current task: " .. line)
  vim.cmd.close()
end)

T.case("Enter on a row whose worktree is gone reports it; with a tab, goes there and warns", function()
  reset()
  local gone = T.prepare(repository, "Gone task")
  T.git(root, "worktree", "remove", "--force", gone.path)
  open_panel()
  select_row(gone.number)
  press("<CR>")
  until_("Enter must say the worktree is missing", function() return T.notified("Worktree is missing") end)
  assert(core.current() == nil, "No tab opens for a missing worktree")
  -- A task tab opened before the worktree went away is still a place to go.
  local back = T.prepare(repository, "Back task")
  core.open(back)
  local tab = vim.api.nvim_get_current_tabpage()
  T.git(root, "worktree", "remove", "--force", back.path)
  go_main()
  T.messages = {}
  open_panel()
  select_row(back.number)
  press("<CR>")
  until_("Enter must reach the tab of the missing worktree", function() return vim.api.nvim_get_current_tabpage() == tab end)
  until_("Enter must warn about the missing worktree", function() return T.notified("Worktree is missing") end)
  delete_workspaces(gone, back)
end)

-- Tabline clicks --------------------------------------------------------------------------------

local function tab_number(tab) return vim.fn.index(vim.api.nvim_list_tabpages(), tab) + 1 end

T.case("a left click on a task tab focuses its live agent; other buttons and numbers do nothing", function()
  reset()
  core.open(live)
  local task_tab = vim.api.nvim_get_current_tabpage()
  local code = vim.api.nvim_get_current_win()
  go_main()
  local main_win = vim.api.nvim_get_current_win()
  ui.tab_click(tab_number(task_tab), 1, "r", "    ")
  ui.tab_click(tab_number(task_tab), 1, "m", "    ")
  ui.tab_click(99, 1, "l", "    ")
  ui.tab_click(tab_number(core.main_tab()), 1, "l", "    ")
  T.sleep(100)
  assert(vim.api.nvim_get_current_win() == main_win, "Only a left click on a task tab navigates")
  ui.tab_click(tab_number(task_tab), 1, "l", "    ")
  until_("The click must focus the agent", function() return in_agent(live_job) end)
  assert(vim.api.nvim_win_is_valid(code) and #shown(live_job) == 1, "The code window stays beside the agent")
end)

T.case("a left click on a stopped task's tab keeps its code window", function()
  reset()
  core.open(stopped)
  local task_tab, code = vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win()
  go_main()
  ui.tab_click(tab_number(task_tab), 1, "l", "    ")
  until_("The click must reach the task's tab", function() return vim.api.nvim_get_current_tabpage() == task_tab end)
  assert(vim.api.nvim_get_current_win() == code, "The click lands in the code window")
end)

-- Tab switches ------------------------------------------------------------------------------------

T.case("entering a live task's tab shows its agent; a stopped task's tab opens nothing", function()
  reset()
  core.open(live)
  local live_tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(shown(live_job)) do core.hide(win) end
  core.open(stopped)
  local stopped_tab = vim.api.nvim_get_current_tabpage()
  local count = #wins()
  vim.cmd.tabnext(tab_number(live_tab))
  until_("Entering the tab must show the live agent", function() return #shown(live_job) == 1 end)
  assert(vim.api.nvim_win_get_tabpage(shown(live_job)[1]) == live_tab, "The agent shows in its own tab")
  vim.cmd.tabnext(tab_number(stopped_tab))
  T.sleep(50)
  assert(#wins() == count and in_code(), "A stopped task's tab keeps its windows and code focus")
end)

T.case("each tab keeps its own directory across switches", function()
  reset()
  core.open(prepared)
  local task_tab = vim.api.nvim_get_current_tabpage()
  for _ = 1, 2 do
    vim.cmd.tabfirst()
    assert(core.real(vim.fn.getcwd()) == root, "The main tab works in the main checkout: " .. vim.fn.getcwd())
    vim.api.nvim_set_current_tabpage(task_tab)
    assert(core.real(vim.fn.getcwd()) == prepared.path, "The task tab works in its worktree: " .. vim.fn.getcwd())
  end
  -- A :tcd into the worktree on the main tab snaps back to the main checkout on the next visit.
  vim.cmd.tabfirst()
  vim.cmd.tcd(vim.fn.fnameescape(prepared.path))
  vim.api.nvim_set_current_tabpage(task_tab)
  vim.cmd.tabfirst()
  assert(core.real(vim.fn.getcwd()) == root, "The main tab returns to the main checkout")
end)

-- core.open --------------------------------------------------------------------------------------

T.case("core.open from inside an agent lands in the other task's code window", function()
  reset()
  core.show(live)
  assert(in_agent(live_job))
  core.open(prepared)
  assert(vim.t.taskbay_workspace == prepared.id and in_code(), "core.open must land in code")
end)

T.case("core.open of a tab that shows only its agent focuses the agent instead of failing", function()
  reset()
  core.show(live)
  vim.cmd.only()
  local live_tab = vim.api.nvim_get_current_tabpage()
  go_main()
  core.open(live)
  assert(vim.api.nvim_get_current_tabpage() == live_tab and in_agent(live_job), "The agent alone is the place to go")
end)

T.case("a task tab closed by the user reopens at the end, and only once", function()
  reset()
  core.open(prepared)
  vim.cmd.tabclose()
  core.open(stopped)
  go_main()
  local before = #vim.api.nvim_list_tabpages()
  core.open(prepared)
  assert(#vim.api.nvim_list_tabpages() == before + 1, "The tab reopens")
  assert(tab_number(vim.api.nvim_get_current_tabpage()) == before + 1, "Task tabs keep the order they were opened in")
  go_main()
  core.open(prepared)
  assert(#vim.api.nvim_list_tabpages() == before + 1, "A second open reuses the tab")
end)

T.case("closing a live task's tab keeps its agent running; Enter shows it again", function()
  reset()
  core.show(live)
  vim.cmd.tabclose()
  T.sleep(60)
  assert(not live_job.exited and vim.api.nvim_buf_is_valid(live_job.buf), "The agent must keep running")
  open_panel()
  select_row(live.number)
  press("<CR>")
  until_("Enter must show the agent again", function() return in_agent(live_job) end)
  assert(vim.t.taskbay_workspace == live.id)
end)

-- The agent key in a task tab ------------------------------------------------------------------

T.case("the agent keys: hide from its window, focus from beside it, show when hidden", function()
  reset()
  core.show(live)
  local agent = vim.api.nvim_get_current_win()
  vim.cmd.stopinsert()
  terminal.toggle(true) -- the agent key, in the agent's own window: hides it
  assert(#shown(live_job) == 0, "The agent key hides the agent from its own window")
  terminal.toggle(true)
  assert(in_agent(live_job) and #shown(live_job) == 1, "The agent key shows the hidden agent")
  agent = vim.api.nvim_get_current_win()
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  assert(in_code())
  terminal.toggle(true) -- from beside it: focuses it
  assert(vim.api.nvim_get_current_win() == agent, "The agent key focuses a visible agent")
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  terminal.toggle() -- F6 from beside it: hides it
  assert(#shown(live_job) == 0 and in_code(), "F6 hides a visible agent from anywhere in its tab")
  terminal.toggle()
  assert(in_agent(live_job), "F6 shows it again")
end)

T.case("F6 hides an exited agent's terminal; the agent key over it starts nothing twice", function()
  reset()
  core.open(stopped)
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, stopped_job.buf)
  terminal.toggle()
  assert(#shown(stopped_job) == 0, "F6 hides the exited terminal")
end)

T.case("an agent moved to its own tab with Ctrl-w T comes back to its task tab once", function()
  reset()
  core.show(live)
  vim.cmd.stopinsert()
  vim.cmd.wincmd("T")
  T.sleep(60)
  local stray = vim.api.nvim_get_current_tabpage()
  assert(vim.t[stray].taskbay_workspace == nil and in_agent(live_job), "Ctrl-w T made a plain tab with the agent")
  core.open(live)
  terminal.toggle()
  T.sleep(60)
  local here = vim.tbl_filter(function(win) return vim.api.nvim_win_get_tabpage(win) == tab_of(live) end, shown(live_job))
  assert(#here == 1 and #shown(live_job) == 1, "The agent shows in its task tab only: " .. vim.inspect(shown(live_job)))
end)

-- Window commands -------------------------------------------------------------------------------

T.case(":only in the code window hides the agent; it keeps running and comes back", function()
  reset()
  core.show(live)
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  vim.cmd.only()
  assert(#shown(live_job) == 0 and not live_job.exited, ":only hides the agent")
  terminal.toggle()
  assert(in_agent(live_job), "The agent comes back")
end)

T.case(":q in the agent's window closes only that window", function()
  reset()
  core.show(live)
  local count = #wins()
  vim.cmd.stopinsert()
  vim.cmd.quit()
  T.sleep(60)
  assert(#wins() == count - 1 and in_code() and not live_job.exited, ":q closes the agent window only")
end)

T.case(":q in the last code window beside a task's agent closes the tab with it", function()
  reset()
  core.show(live)
  local live_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  vim.cmd.quit()
  T.sleep(60)
  assert(not vim.api.nvim_tabpage_is_valid(live_tab), "The task tab closes with its agent")
  assert(not live_job.exited, "The agent keeps running hidden")
end)

T.case(":tabonly in a task tab reopens the main tab first, keeping the task tab current", function()
  reset()
  core.open(prepared)
  local task_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabonly")
  T.sleep(60)
  assert(vim.api.nvim_get_current_tabpage() == task_tab, "The task tab stays current")
  local main = core.main_tab()
  assert(main and tab_number(main) == 1, "The main tab reopens first")
  assert(core.real(vim.fn.getcwd(-1, 1)) == root, "The main tab works in the main checkout")
end)

T.case("a wiped agent buffer leaves every way back to the task working", function()
  reset()
  local wiped = T.prepare(repository, "Wiped agent")
  local job = T.job(wiped)
  core.show(wiped)
  vim.cmd.stopinsert()
  vim.cmd("bwipeout! " .. job.buf)
  until_("The wiped agent must exit", function() return job.exited end)
  core.show(wiped) -- nothing to show; no error
  go_main()
  open_panel()
  select_row(wiped.number)
  press("<CR>")
  until_("Enter must reach the task's tab", function() return vim.t.taskbay_workspace == wiped.id end)
  assert(in_code(), "The task opens at its code window")
  assert(not T.notified("Invalid buffer") and not T.notified("E5108"), table.concat(T.messages, "\n"))
end)

T.case("Enter on a new row starts it in a new tab", function()
  reset()
  local target = tasks.create(repository, "Brand new")
  open_panel()
  until_("The new row must load", function()
    return pcall(select_row, target.number)
  end)
  press("<CR>")
  until_("Enter must prepare the task and open its tab", function()
    local workspace = core.current()
    return workspace ~= nil and workspace.number == target.number
  end, 10000)
  local workspace = core.current()
  until_("Its agent must start", function()
    local job = core.jobs[workspace.id]
    return job ~= nil and (job.sequence ~= nil or job.exited)
  end, 10000)
  stop(core.jobs[workspace.id])
end)

T.case("panel q and Esc close the panel and return to the prior window", function()
  reset()
  local main_win = vim.api.nvim_get_current_win()
  open_panel()
  press("q")
  assert(not panel_open() and vim.api.nvim_get_current_win() == main_win, "q closes panel back to code")
  core.show(live)
  vim.cmd.stopinsert()
  open_panel()
  press("<Esc>")
  assert(not panel_open() and in_agent(live_job) and vim.fn.mode() == "n", "Esc closes panel back to agent in Normal mode")
end)

T.case("panel v and f open task text and fields in the task tab, and Tab flips between them", function()
  reset()
  enter_row(prepared.number, "v", "v must open task text in its tab", function()
    return vim.t.taskbay_workspace == prepared.id and vim.b.taskbay_task ~= nil
  end)
  local map = vim.fn.maparg("<Tab>", "n", false, true)
  assert(map.buffer == 1 and map.callback, "Task text maps <Tab> to fields")
  map.callback()
  until_("Tab flips from task text to fields", function()
    return vim.b.taskbay_fields_for ~= nil
  end)
  local back_map = vim.fn.maparg("<Tab>", "n", false, true)
  assert(back_map.buffer == 1 and back_map.callback, "Fields maps <Tab> back to task text")
  back_map.callback()
  until_("Tab flips back from fields to task text", function() return vim.b.taskbay_task ~= nil end)
  go_main()
  enter_row(stopped.number, "f", "f must open fields in its tab", function()
    return vim.t.taskbay_workspace == stopped.id and vim.b.taskbay_fields_for ~= nil
  end)
end)

T.case("panel pagination with ] and [ updates visible rows for digit jumps", function()
  reset()
  local page_size = math.max(1, vim.o.lines - 10)
  local pending = {}
  for i = 1, page_size do pending[#pending + 1] = tasks.create(repository, "Paged " .. i) end
  open_panel()
  until_("Page 2 indicator must appear", function()
    return (vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""):find("page 1/2", 1, true) ~= nil
  end)
  press("]")
  local page2_first = vim.api.nvim_buf_get_lines(0, 3, 4, false)[1]
  assert((vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""):find("page 2/2", 1, true), "] must advance to page 2")
  assert(page2_first and page2_first:find(" #", 1, true), "Page 2 must show rows")
  press("[")
  local page1_first = vim.api.nvim_buf_get_lines(0, 3, 4, false)[1]
  assert(page1_first ~= page2_first, "[ must return to page 1")
  press("]")
  press("1")
  until_("1 on page 2 must jump to page 2's first row", function()
    return not panel_open() and core.current() ~= nil
  end, 10000)
  local workspace = core.current()
  assert(workspace and page2_first:find(" #" .. workspace.number .. " ", 1, true), page2_first)
  until_("Its agent must start and finish starting", function()
    local job = core.jobs[workspace.id]
    return job ~= nil and (job.sequence ~= nil or job.exited) and not workspace.busy
  end, 10000)
  local job = core.jobs[workspace.id]
  if job and not job.exited then stop(job) end
  go_main()
  for _, task in ipairs(pending) do
    if task.number == workspace.number then
      delete_workspaces(workspace)
    else
      T.await(function() core.delete_pending(task) end)
    end
  end
end)

T.case("plain tabs coexist with main and task tabs without hijacking cwd or tab clicks", function()
  reset()
  core.open(prepared)
  local task_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("$tabnew " .. vim.fn.fnameescape(root .. "/a.txt"))
  local plain_tab = vim.api.nvim_get_current_tabpage()
  assert(core.current() == nil and core.main_tab() ~= plain_tab, "Plain tab has no workspace and is not main_tab")
  local line = ui.tabline()
  assert(line:find("Tab " .. tab_number(plain_tab) .. ": a.txt", 1, true), "Plain tab is named by its file: " .. line)
  go_main()
  ui.tab_click(tab_number(plain_tab), 1, "l", "    ")
  T.sleep(50)
  assert(vim.api.nvim_get_current_tabpage() == core.main_tab(), "tab_click ignores plain tabs")
  vim.api.nvim_set_current_tabpage(task_tab)
  assert(core.real(vim.fn.getcwd()) == prepared.path, "Task tab keeps its worktree cwd")
  vim.api.nvim_set_current_tabpage(plain_tab)
  assert(core.current() == nil)
end)

T.case("core.open skips a winfixbuf window and focuses the code window", function()
  reset()
  core.open(prepared)
  local code = vim.api.nvim_get_current_win()
  vim.cmd("botright vnew")
  vim.wo.winfixbuf = true
  go_main()
  core.open(prepared)
  assert(vim.api.nvim_get_current_win() == code and in_code(), "core.open must focus the code window, not a winfixbuf sidebar")
end)

T.case(":q in one of two code windows beside a live agent keeps the tab and agent", function()
  reset()
  core.show(live)
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  vim.cmd.split(vim.fn.fnameescape(live.path .. "/a.txt"))
  local task_tab = vim.api.nvim_get_current_tabpage()
  local count = #wins()
  vim.cmd.quit()
  T.sleep(60)
  assert(vim.api.nvim_tabpage_is_valid(task_tab) and #wins() == count - 1, "Only the extra code window closes")
  assert(#shown(live_job) == 1 and not live_job.exited, "The live agent remains open beside the remaining code window")
end)

T.case("Space a p over a visible exited terminal resumes the agent instead of hiding", function()
  reset()
  local ws = T.prepare(repository, "Resume over exited")
  local job = T.start(ws)
  stop(job)
  core.open(ws)
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, job.buf)
  terminal.toggle(true)
  until_("Space a p over exited terminal must start a new live job", function()
    local current = core.jobs[ws.id]
    return current ~= nil and current ~= job and not current.exited
  end, 10000)
  stop(core.jobs[ws.id])
  delete_workspaces(ws)
end)

T.case("standalone agent on main tab toggles, focuses from code, and moves across tabs", function()
  reset()
  T.snacks()
  T.idle_agent()
  local code_win = vim.api.nvim_get_current_win()
  terminal.toggle()
  until_("Standalone agent must open on main tab", function() return vim.bo.buftype == "terminal" end)
  local term_buf = vim.api.nvim_get_current_buf()
  vim.cmd.stopinsert()
  vim.api.nvim_set_current_win(code_win)
  terminal.toggle(true) -- Space a p from code focuses standalone agent
  assert(vim.api.nvim_get_current_buf() == term_buf, "Space a p from code focuses standalone agent")
  vim.cmd.stopinsert()
  terminal.toggle() -- F6 hides standalone agent
  assert(#vim.fn.win_findbuf(term_buf) == 0 and vim.api.nvim_get_current_win() == code_win, "F6 hides standalone agent")
  -- Shown on a plain tab, toggling on main tab brings it back here instead of hiding.
  vim.cmd("$tabnew " .. vim.fn.fnameescape(root .. "/a.txt"))
  terminal.toggle()
  until_("Standalone agent opens on plain tab", function() return vim.api.nvim_get_current_buf() == term_buf end)
  vim.cmd.stopinsert()
  go_main()
  terminal.toggle()
  until_("Toggling on main tab brings standalone agent here", function()
    return vim.api.nvim_get_current_tabpage() == core.main_tab() and vim.api.nvim_get_current_buf() == term_buf
  end)
  vim.fn.jobstop(vim.bo[term_buf].channel)
  vim.cmd.stopinsert()
  vim.api.nvim_buf_delete(term_buf, { force = true })
end)

stop(live_job)
T.done("taskbay navigation: panel, tabline, tab switches, core.open, agent keys and window commands")
