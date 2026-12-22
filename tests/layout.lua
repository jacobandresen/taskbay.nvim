-- Window geometry, pickers and the panel in an embedded editor (tests/harness.lua).
-- Run: timeout 60 nvim --headless -u NONE -i NONE -l tests/layout.lua
local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/harness.lua")({ name = "taskbay-layout" })
local rpc, lua, uv = H.rpc, H.lua, vim.uv
-- Poll the child without nesting vim.wait, so a stuck rpc() fails instead of hanging.
local function poll(timeout, condition)
  local deadline = uv.now() + timeout
  while not condition() do
    if uv.now() >= deadline then return false end
    vim.wait(10)
    uv.update_time()
  end
  return true
end
-- A committed file with a worktree change, so the diff picker has something to preview.
vim.fn.writefile({ "before" }, H.repo .. "/file.txt")
H.sh({ "git", "add", "file.txt" })
H.sh({ "git", "commit", "-m", "Add file.txt" })
vim.fn.writefile({ "after" }, H.repo .. "/file.txt")

H.run("taskbay layout: diff geometry, live resizing, multiselection, scoped search and dashboard refresh passed", function()
  H.boot()
  rpc("nvim_ui_try_resize", 140, 40)
  lua([[
    local temp = ...
    local core = require("taskbay.core")
    vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { state_dir = temp .. "/layout-state", remote_enabled = true })
    _G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, { __call = function() return temp end }) }
    _G.workspace = {
      id = "test", path = temp, common = temp .. "/.git", branch = "main",
      repo = "test/repo", number = 42, title = "Readable issue review", base_ref = "main",
    }
    core.workspaces.test = workspace
    core.open(workspace)
  ]], H.repo)
  lua([[
    local core = require("taskbay.core")
    _G.pi_terminal_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[pi_terminal_buf].bufhidden = "hide"
    vim.api.nvim_buf_call(pi_terminal_buf, function()
      _G.pi_terminal_job = vim.fn.jobstart({ "sleep", "30" }, { term = true })
    end)
    core.jobs.test = { buf = pi_terminal_buf, channel = pi_terminal_job, activity = "idle" }
    core.show(workspace)
  ]])
  assert(poll(3000, function() return rpc("nvim_get_mode").mode == "t" end))
  rpc("nvim_input", "<F6>")
  assert(poll(3000, function() return lua("return #vim.fn.win_findbuf(pi_terminal_buf) == 0") end),
    "F6 must hide Pi directly from terminal input")
  lua("assert(vim.fn.jobwait({pi_terminal_job}, 0)[1] == -1, 'Hiding must leave Pi running')")
  rpc("nvim_input", "<F6>")
  assert(poll(3000, function() return lua("return vim.api.nvim_get_current_buf() == pi_terminal_buf") end),
    "F6 must restore the same Pi terminal")
  lua([[
    assert(vim.bo[pi_terminal_buf].channel == pi_terminal_job)
    vim.cmd.stopinsert()
    require("taskbay.terminal").toggle()
    vim.fn.jobstop(pi_terminal_job)
    vim.fn.jobwait({ pi_terminal_job }, 3000)
    require("taskbay.core").jobs.test = nil
  ]])
  -- Let the pending stopinsert land before the standalone terminal requests insert mode.
  assert(poll(3000, function() return rpc("nvim_get_mode").mode == "n" end), "Leaving the issue terminal")
  lua([[
    local core = require("taskbay.core")
    local executable = workspace.path .. "/.git/pi-test-bin/pi"
    core.write(executable, "#!/bin/sh\ntrap 'exit 0' TERM HUP\nwhile :; do sleep 1; done\n")
    assert(vim.uv.fs_chmod(executable, 493))
    _G.original_path = vim.env.PATH
    vim.env.PATH = vim.fs.dirname(executable) .. ":" .. original_path
    vim.t.taskbay_workspace = nil
    require("taskbay.terminal").toggle()
    _G.standalone_pi_buf = vim.api.nvim_get_current_buf()
    _G.standalone_pi_job = vim.bo.channel
    assert(vim.bo.buftype == "terminal" and standalone_pi_job > 0)
  ]])
  assert(poll(3000, function() return rpc("nvim_get_mode").mode == "t" end),
    "Standalone pi must open in terminal input: " .. vim.inspect(lua([[return { mode = vim.fn.mode(),
      buf = vim.api.nvim_get_current_buf(), pi = standalone_pi_buf, buftype = vim.bo.buftype,
      running = vim.fn.jobwait({ standalone_pi_job }, 0)[1] }]])))
  rpc("nvim_input", "<F6>")
  assert(poll(3000, function() return lua("return #vim.fn.win_findbuf(standalone_pi_buf) == 0") end),
    "F6 must also hide a standalone Pi session")
  lua("assert(vim.fn.jobwait({standalone_pi_job}, 0)[1] == -1, 'Standalone Pi must keep running')")
  rpc("nvim_input", "<F6>")
  assert(poll(3000, function() return lua("return vim.api.nvim_get_current_buf() == standalone_pi_buf") end),
    "F6 must restore the same standalone conversation")
  lua([[
    assert(vim.bo.channel == standalone_pi_job)
    vim.cmd.stopinsert()
    require("taskbay.terminal").toggle()
    vim.fn.jobstop(standalone_pi_job)
    assert(vim.fn.jobwait({ standalone_pi_job }, 3000)[1] ~= -1)
    vim.env.PATH = original_path
    vim.t.taskbay_workspace = "test"
  ]])
  for _, width in ipairs({ 140, 80 }) do
    rpc("nvim_ui_try_resize", width, 40)
    lua("require('taskbay.review').review(workspace)")
    assert(
      poll(
        5000,
        function()
          return lua([[
        local picker = Snacks.picker.get()[1]
        if not picker or not picker.preview.win:valid() then return false end
        return table.concat(vim.api.nvim_buf_get_lines(picker.preview.win.buf, 0, -1, false), "\n"):find("+after", 1, true) ~= nil
      ]])
        end
      ),
      "Preview did not render at " .. width .. " columns"
    )
    lua([[
      local p = Snacks.picker.get()[1]
      local preview, files = p.preview.win.win, p.list.win.win
      assert(p.opts.title:find("working changes (1)", 1, true), "Diff title leads with scope and count: " .. tostring(p.opts.title))
      local preview_footer = vim.inspect(vim.api.nvim_win_get_config(preview).footer)
      assert(preview_footer:find("C-g working/base", 1, true), "Diff preview shows keybinding hints: " .. preview_footer)
      assert(vim.api.nvim_win_get_position(preview)[2] + vim.api.nvim_win_get_width(preview)
        <= vim.api.nvim_win_get_position(files)[2], "Selector overlaps the diff")
      assert(vim.api.nvim_win_get_width(preview) > vim.api.nvim_win_get_width(files), "Preview must be wider")
      p.opts.confirm(p, nil)
      assert(not p.closed, "Confirming an empty diff filter keeps the picker open")
      p:close()
    ]])
  end
  lua([[
    local reset_called = false
    require("taskbay.review").preview({ item = nil, preview = { reset = function() reset_called = true end } })
    assert(reset_called, "Empty diff filter preview resets cleanly without error")
  ]])
  lua([[
    local ui = require("taskbay.ui")
    ui.dashboard()
    local config = vim.api.nvim_win_get_config(0)
    assert(config.relative == "editor" and config.width <= vim.o.columns - 4)
    assert(vim.wo.cursorline and vim.wo.signcolumn == "no")
    vim.cmd.close()
  ]])
  rpc("nvim_ui_try_resize", 140, 40)
  lua("require('taskbay.ui').dashboard()")
  rpc("nvim_ui_try_resize", 80, 24)
  lua([[
    local config = vim.api.nvim_win_get_config(0)
    assert(config.width + 2 <= vim.o.columns, "Workspace panel is wider than the resized editor")
    assert(config.col + config.width + 2 <= vim.o.columns, "Workspace panel is off-screen after resize")
    vim.cmd.close()
  ]])
  lua([[
    local core, ui = require("taskbay.core"), require("taskbay.ui")
    _G.original_repository, _G.original_run, _G.original_import = core.repository, core.run, require("taskbay.remote").import_issues
    core.repository = function(root, kind)
      if kind == "local" then return original_repository(root, kind) end
      return { source = "github", root = workspace.path, host = "github.com", repo = "test/repo", default_branch = "main" }
    end
    core.run = function(argv, ...)
      if argv[1] == "gh" then
        if argv[3] == "list" then _G.last_gh_list_argv = argv end
        if argv[3] == "view" then
          if _G.fail_gh_view then error("view failed") end
          return { code = 0, stdout = vim.json.encode({
            number = tonumber(argv[4]), title = "First issue", body = "Issue preview body",
            state = "CLOSED", author = { login = "octo" }, labels = { { name = "bug" } },
            assignees = { { login = "kate" } }, milestone = { title = "v1" },
            comments = { { author = { login = "kate" }, body = "Note" } },
          }) }
        end
        return { code = 0, stdout = vim.json.encode({
          { number = 1, title = "First issue", labels = { { name = "bug" } }, state = "closed" },
          { number = 2, title = "Second issue" }, { number = 3, title = "Third issue" },
        }) }
      end
      return original_run(argv, ...)
    end
    local tasks_store = require("taskbay.store")
    local lrepo = { root = workspace.path, source = "local", host = "local", repo = "test/repo" }
    _G.dup_task = tasks_store.create(lrepo, "Already imported")
    tasks_store.set_meta(dup_task, { origin = "github.com/test/repo#1" })
    require("taskbay.remote").import_issues = function(repo, issues) _G.selected_issues = { repo = repo.repo, issues = issues } end
    ui.dashboard()
    _G.issue_dashboard_win = vim.api.nvim_get_current_win()
  ]])
  lua("vim.cmd.close(); require('taskbay.remote').import_picker()")
  assert(poll(3000, function() return lua("return Snacks.picker.get()[1] ~= nil") end))
  assert(poll(3000, function()
    return lua([[
      local p = Snacks.picker.get()[1]
      if not p or not p.preview.win:valid() then return false end
      local text = table.concat(vim.api.nvim_buf_get_lines(p.preview.win.buf, 0, -1, false), "\n")
      return text:find("Issue preview body", 1, true) ~= nil and text:find("author: @octo", 1, true) ~= nil
    ]])
  end), "Import picker previews issue body and metadata")
  lua([[
    local editor = require("taskbay.editor")
    local open = editor.open
    local viewed
    editor.open = function(target) viewed = target end
    local picker = Snacks.picker.get()[1]
    -- Second preview on the same item uses the cached detail.
    picker.opts.preview({ item = picker:current(), picker = picker, preview = picker.preview })
    local issue = picker:current()
    local first = vim.tbl_filter(function(item) return item.number == 1 end, picker:items())[1]
    assert(first.text:find("[bug]", 1, true) and first.text:find("(closed)", 1, true)
      and first.text:find("(imported #1)", 1, true), "Rows show labels, state, and imported badge: " .. first.text)
    picker.opts.actions.view_issue(picker)
    assert(viewed and viewed.number == issue.number and viewed.repo == "test/repo")
    assert(viewed.path == workspace.path and viewed.host == "github.com")
    editor.open = open
    _G.fail_gh_view = true
    require("taskbay.remote").import_picker()
  ]])
  assert(poll(3000, function()
    return lua([[
      local p = Snacks.picker.get()[1]
      if not p or not p.preview.win:valid() then return false end
      return table.concat(vim.api.nvim_buf_get_lines(p.preview.win.buf, 0, -1, false), "\n"):find("Failed to load issue", 1, true) ~= nil
    ]])
  end), "Failed preview surfaces an inline message")
  lua([[
    _G.fail_gh_view = nil
    local p = Snacks.picker.get()[1]
    p.opts.actions.toggle_mine(p)
  ]])
  assert(poll(3000, function()
    return lua("local p = Snacks.picker.get()[1]; return p ~= nil and p.opts.title:find('(@me)', 1, true) ~= nil")
  end), "Ctrl-a toggles @me assignee filter")
  lua([[
    assert(vim.tbl_contains(last_gh_list_argv, "--assignee") and vim.tbl_contains(last_gh_list_argv, "@me"))
    local p = Snacks.picker.get()[1]
    local footer = vim.inspect(vim.api.nvim_win_get_config(p.preview.win.win).footer)
    assert(footer:find("C-a everyone", 1, true) and footer:find("C-t all", 1, true),
      "Import footer reflects next toggle state: " .. footer)
    p.opts.actions.toggle_state(p)
  ]])
  assert(poll(3000, function()
    return lua("local p = Snacks.picker.get()[1]; return p ~= nil and p.opts.title:find('(@me, all)', 1, true) ~= nil")
  end), "Ctrl-t toggles all/open state filter")
  lua([[
    assert(vim.tbl_contains(last_gh_list_argv, "--state") and vim.tbl_contains(last_gh_list_argv, "all"))
    require("taskbay.store").delete(dup_task)
    local picker = Snacks.picker.get()[1]
    local footer = vim.inspect(vim.api.nvim_win_get_config(picker.preview.win.win).footer)
    assert(footer:find("C-t open", 1, true), "All-state footer offers C-t open: " .. footer)
    picker:close()
    require("taskbay.remote").import_picker()
  ]])
  assert(poll(3000, function() return lua("return Snacks.picker.get()[1] ~= nil") end))
  lua("local picker = Snacks.picker.get()[1]; picker.opts.actions.more_issues(picker)")
  assert(poll(3000, function() return lua("return Snacks.picker.get()[1] ~= nil") end), "Ctrl-l reloads with more issues")
  lua(
    "assert(not vim.api.nvim_win_is_valid(issue_dashboard_win), 'GitHub picker replaces the workspace panel')"
  )
  rpc("nvim_input", "<Tab><Tab>")
  assert(
    poll(3000, function() return lua("return #Snacks.picker.get()[1]:selected() == 2") end),
    "Tab must select multiple GitHub issues"
  )
  rpc("nvim_input", "<CR>")
  assert(poll(3000, function() return lua("return _G.selected_issues ~= nil") end))
  lua([[
    assert(selected_issues.repo == "test/repo" and #selected_issues.issues == 2)
    assert(selected_issues.issues[1].number ~= selected_issues.issues[2].number)
    require("taskbay.remote").import_picker()
  ]])
  assert(poll(3000, function() return lua("return Snacks.picker.get()[1] ~= nil") end))
  lua([[
    local core = require("taskbay.core")
    core.repository = function() error("Server search must retain the selected repository") end
    core.input = function()
      _G.search_thread = coroutine.running()
      return coroutine.yield()
    end
    local picker = Snacks.picker.get()[1]
    picker.opts.actions.server_search(picker)
  ]])
  -- The prompt opens once the picker has closed (scheduled).
  assert(poll(3000, function() return lua("return _G.search_thread ~= nil") end), "The search prompt must open")
  lua([[assert(coroutine.resume(search_thread, "needle"))]])
  assert(
    poll(3000, function() return lua("return Snacks.picker.get()[1] ~= nil") end),
    "Server search must keep its original repository across asynchronous input"
  )
  lua([[
    local title = Snacks.picker.get()[1].opts.title
    assert(title:find('(search: "needle")', 1, true), "Import title shows active search query: " .. tostring(title))
  ]])
  lua([[
    local core, ui = require("taskbay.core"), require("taskbay.ui")
    Snacks.picker.get()[1]:close()
    core.repository, core.run, require("taskbay.remote").import_issues = original_repository, original_run, original_import
    core.workspaces.second = vim.tbl_extend("force", workspace, { id = "second", number = 43, title = "Second issue" })
    vim.t.taskbay_workspace = "second"
    ui.dashboard()
    local initial_row = vim.api.nvim_win_get_cursor(0)[1]
    assert(vim.api.nvim_buf_get_lines(0, initial_row - 1, initial_row, false)[1]:find("#43", 1, true),
      "Opening the panel from a task tab pre-selects that task")
    local function footer_text()
      return vim.inspect(vim.api.nvim_win_get_config(0).footer)
    end
    assert(footer_text():find("p start", 1, true), "Prepared footer must say p start: " .. footer_text())
    assert(footer_text():find("I import", 1, true), "Footer shows I import when remote is enabled: " .. footer_text())
    -- Moving the cursor into the panel header clamps back to the first task row.
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    assert(vim.api.nvim_win_get_cursor(0)[1] == 4, "Cursor must clamp to the first task row")
    core.workspaces.missing_ws = vim.tbl_extend("force", workspace,
      { id = "missing_ws", number = 44, title = "Missing worktree", path = workspace.path .. "/no-such-dir" })
    core.changed()
    local function move_to(number)
      for r = 4, vim.api.nvim_buf_line_count(0) do
        if vim.api.nvim_buf_get_lines(0, r - 1, r, false)[1]:find("#" .. number, 1, true) then
          vim.api.nvim_win_set_cursor(0, { r, 0 })
          vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
          return
        end
      end
      error("Row not found: #" .. number)
    end
    move_to(44)
    assert(footer_text():find("worktree missing", 1, true), "Missing footer: " .. footer_text())
    core.workspaces.missing_ws = nil
    local status = core.status
    core.status = function(w) return w.id == "second" and "external" or status(w) end
    core.changed()
    move_to(43)
    assert(footer_text():find("running elsewhere", 1, true), "External footer: " .. footer_text())
    core.status = status
    vim.t.taskbay_workspace = "test"
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    core.workspaces.earlier = vim.tbl_extend("force", workspace, { id = "earlier", number = 1, title = "Inserted issue" })
    core.changed()
    local row = vim.api.nvim_win_get_cursor(0)[1]
    assert(vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]:find("#43", 1, true),
      "Live refresh must preserve the selected workspace, not its old row")
    -- The header names agents waiting for an answer only when there are any.
    core.jobs.second = { activity = "waiting" }
    core.changed()
    local header = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]
    assert(header:find("1 of 3 agents running  ·  1 waiting for you  ·  3 tasks", 1, true), header)
    assert(not footer_text():find("c continue", 1, true), "Busy agent must hide c continue")
    core.jobs.second.activity = "idle"
    core.changed()
    assert(footer_text():find("c continue", 1, true), "Idle agent shows c continue")
    core.workspaces.second.title = string.rep("Long task title ", 10)
    core.workspaces.second.actions_done, core.workspaces.second.actions_total = 2, 5
    core.changed()
    local long_line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]
    assert(long_line:find("  2/5$", 1), "Checklist progress must not be clipped: " .. long_line)
    assert(vim.fn.strdisplaywidth(long_line) <= vim.api.nvim_win_get_width(0),
      "Row with progress must fit window width: " .. long_line)
    core.jobs.second = nil
    vim.cmd.close()
    -- Pressing f on a workspace from outside its tab opens that workspace's tab first.
    local lt = require("taskbay.store").create({ root = workspace.path, source = "local", host = "local", repo = "test/repo" }, "Local field routing")
    core.workspaces.local_f = {
      id = "local_f", source = "local", task_root = workspace.path, task_file = lt.task_file,
      path = workspace.path, common = workspace.common, branch = "main", base_ref = "main",
      repo = "test/repo", host = "local", number = lt.number, title = lt.title,
    }
    vim.cmd.tabnew()
    -- Opening the panel from a standalone task buffer pre-selects that task's row.
    require("taskbay.editor").open(lt)
    assert(vim.wait(3000, function() return vim.b.taskbay_task ~= nil end, 10))
    ui.dashboard()
    local pre_row = vim.api.nvim_win_get_cursor(0)[1]
    assert(vim.api.nvim_buf_get_lines(0, pre_row - 1, pre_row, false)[1]:find("Local field routing", 1, true),
      "Panel pre-selects the edited local task buffer")
    vim.fn.feedkeys("f", "xt")
    assert(vim.wait(3000, function() return vim.api.nvim_buf_get_name(0):find("task://fields/", 1, true) ~= nil end, 10))
    assert(core.current() == core.workspaces.local_f, "Pressing f on a workspace switches to its tab")
    -- Opening the panel from Fields also pre-selects that task.
    vim.t.taskbay_workspace = nil
    ui.dashboard()
    local fields_row = vim.api.nvim_win_get_cursor(0)[1]
    assert(vim.api.nvim_buf_get_lines(0, fields_row - 1, fields_row, false)[1]:find("Local field routing", 1, true),
      "Panel pre-selects the task when opened from its Fields buffer")
    vim.cmd.close()
    vim.t.taskbay_workspace = "local_f"
    vim.cmd("tabclose")
    vim.cmd("tabclose")
    core.workspaces.local_f = nil
    -- As X does, with its buffers: one left open on the deleted file raises E211 at some later
    -- point, and that prompt swallows the next key.
    core.delete_pending(lt)
  ]])
  lua([[
    local core, ui = require("taskbay.core"), require("taskbay.ui")
    core.repository = function()
      return { root = workspace.path, task_root = workspace.path, source = "local", host = "local", repo = "test/empty" }
    end
    core.run = function(argv, ...)
      if argv[1] == "gh" then return { code = 0, stdout = "[]" } end
      return original_run(argv, ...)
    end
    ui.dashboard()
    _G.empty_dashboard_win = vim.api.nvim_get_current_win()
  ]])
  lua([[
    assert(vim.api.nvim_win_is_valid(empty_dashboard_win), "The empty panel must stay open before creating")
    assert(vim.fn.maparg("i", "n", false, true).buffer ~= nil, "i must stay a panel key")
  ]])
  rpc("nvim_input", "?")
  assert(poll(3000, function()
    return lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
        if table.concat(lines, "\n"):find("n  new task", 1, true) then return true end
      end
      return false
    ]])
  end), "The visible help shortcut must open actionable task help")
  rpc("nvim_input", "? n")
  assert(poll(3000, function() return lua("return vim.bo.buftype == 'acwrite'") end),
    "n must open an editable blank task from an empty workspace panel")
  lua([[
    assert(not vim.api.nvim_win_is_valid(empty_dashboard_win), "Creating a task closes the empty panel")
  ]])
  lua([[
    assert(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "# ")
  ]])
  assert(poll(3000, function() return rpc("nvim_get_mode").mode == "i" end),
    "A blank task must be ready for typing its title")
  rpc("nvim_input", "My self-written task<CR><CR>My own instructions.<Esc>:write<CR>")
  -- The panel the task was written from comes back, focused, on the new task.
  assert(poll(3000, function() return lua("return vim.bo.filetype == 'taskbay'") end),
    "Saving a task written from the panel brings the panel back")
  rpc("nvim_input", "q")
  assert(poll(3000, function()
    return lua("return vim.b.taskbay_task ~= nil and vim.b.taskbay_task.target.source == 'local'")
  end), "A user must be able to type and save a new task using normal editor keys")
  lua([[
    local task = require("taskbay.store").get(vim.b.taskbay_task.target)
    assert(task.title == "My self-written task" and task.body:find("My own instructions.", 1, true))
    assert(not task.body:find("Acceptance criteria", 1, true), "Do not insert a predefined task")
    assert(not vim.bo.modified and vim.bo.buftype == "")
    local core = require("taskbay.core")
    core.repository, core.run = original_repository, original_run
  ]])
  lua([[
    local core = require("taskbay.core")
    core.repository = function() return { root = workspace.path, host = "github.com", repo = "test/none" } end
    core.run = function(argv, ...)
      if argv[1] == "gh" then return { code = 0, stdout = "[]" } end
      return original_run(argv, ...)
    end
    require("taskbay.remote").import_picker()
  ]])
  assert(poll(3000, function()
    return lua("local p = Snacks.picker.get()[1]; return p ~= nil and p.opts.title:find('No open issues', 1, true) ~= nil")
  end), "An empty import says there are no open issues")
  lua([[
    Snacks.picker.get()[1]:close()
    local core = require("taskbay.core")
    core.repository, core.run = original_repository, original_run
  ]])
end)
