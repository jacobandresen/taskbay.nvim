local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local remote = require("taskbay.remote")
local review = require("taskbay.review")
local dashboard
local dashboard_rows = {}
local accents = vim.api.nvim_create_namespace("taskbay_panel")
local switch_timer
local new_task

local function geometry(max_width, desired_height)
  local width = math.max(1, math.min(max_width, vim.o.columns - 6))
  local height = math.max(1, math.min(desired_height, vim.o.lines - 6))
  return {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
  }
end

local function resize_with_editor(win, max_width, desired_height, redraw)
  local resize = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      vim.api.nvim_win_set_config(win, geometry(max_width, desired_height))
      if redraw then redraw() end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function() vim.api.nvim_del_autocmd(resize) end,
  })
end

-- Centered floating window for a scratch buffer; keeps its size on VimResized.
local function float(buf, width, height, extra, redraw)
  local win = vim.api.nvim_open_win(buf, true, vim.tbl_extend("force", geometry(width, height), extra))
  resize_with_editor(win, width, height, redraw)
  return win
end

local function show_help(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden, vim.bo[buf].filetype, vim.bo[buf].modifiable = "wipe", "markdown", false
  local back = vim.api.nvim_get_current_win() -- the panel; closing the help returns to it
  local win = float(buf, 72, #lines, {
    style = "minimal", border = "rounded", title = " Task Help ", title_pos = "center",
    footer = " q / ? close ", footer_pos = "center",
  })
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  for _, key in ipairs({ "q", "<Esc>", "?" }) do
    vim.keymap.set("n", key, function()
      vim.api.nvim_win_close(win, false)
      if vim.api.nvim_win_is_valid(back) then vim.api.nvim_set_current_win(back) end
    end, { buffer = buf, nowait = true })
  end
end

local function clip(text, width)
  text = core.clean(text)
  if vim.fn.strdisplaywidth(text) <= width then return text end
  local chars = vim.fn.strchars(text)
  while chars > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, chars)) > width - 1 do
    chars = chars - 1
  end
  return vim.fn.strcharpart(text, 0, chars):gsub("%s+$", "") .. "…"
end

local function safe(text) return (core.clean(text):gsub("%%", "%%%%")) end

-- Nerd Font glyphs for agent states; the plain text always follows.
local glyph = {
  starting = "\u{f110}", working = "\u{f110}", waiting = "\u{f252}", unknown = "\u{f059}",
  idle = "\u{f017}", ["no changes"] = "\u{f056}", stopping = "\u{f011}", stopped = "\u{f011}",
  finished = "\u{f00c}", error = "\u{f06a}", missing = "\u{f06a}", new = "\u{f067}",
  prepared = "\u{f28b}", external = "\u{f08e}",
}

local function icon(status) return glyph[status] or "\u{f059}" end

function M.tabline()
  local parts = {}
  for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local workspace = core.workspaces[vim.t[tab].taskbay_workspace or ""]
    local status = workspace and core.status(workspace)
    local title = workspace and vim.trim(core.clean(workspace.title or ""))
    local label = workspace
        and (icon(status) .. " "
          .. vim.fs.basename(workspace.repo) .. (workspace.source == "local" and "/" or "#") .. workspace.number
          .. " " .. (title ~= "" and clip(title, 28) or ("task-" .. workspace.number)) .. "  " .. status)
      or ("Tab " .. i)
    local select = workspace and ("%%%d@v:lua.require'taskbay.ui'.tab_click@"):format(i) or ("%%%dT"):format(i)
    parts[#parts + 1] = ("%s%s %s %s"):format(
      tab == vim.api.nvim_get_current_tabpage() and "%#TabLineSel#" or "%#TabLine#",
      select,
      safe(label),
      workspace and "%X" or "%T"
    )
  end
  return table.concat(parts) .. "%#TabLineFill#%="
end

function M.tabs()
  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require'taskbay.ui'.tabline()"
end

function M.statusline()
  local workspace = core.current()
  if not workspace then return "" end
  local job = core.jobs[workspace.id]
  local model = job and job.model or (job and not job.exited and "pending" or nil)
  return safe(("\u{f085} %s %s | %s%s"):format(
    core.agent().title, tasks.label(workspace), core.status(workspace), model and (" | " .. model) or ""))
end

-- Jump to a task: its agent terminal while the agent runs, otherwise its code tab.
local function focus(workspace)
  core.task(function()
    core.validate(workspace)
    local job = core.jobs[workspace.id]
    if job and not job.exited then core.show(workspace) else core.open(workspace) end
  end)
end

function M.tab_click(number, _, button)
  if button ~= "l" then return end
  local tab = vim.api.nvim_list_tabpages()[number]
  if not tab then return end
  local workspace = core.workspaces[vim.t[tab].taskbay_workspace or ""]
  if workspace then focus(workspace) end
end

-- Common Git dir of the repository the panel is opened from; workspaces of other
-- repositories are scoped out of the task list. Nil outside any Git repository,
-- in which case every workspace is still shown.
local function current_common()
  local local_root = core.root()
  local git_path = vim.fs.find(".git", { upward = true, path = local_root, limit = 1 })[1]
  if not git_path then return nil end
  local stat = vim.uv.fs_stat(git_path)
  if stat and stat.type == "file" then -- a linked worktree's .git points at the main checkout
    local gitdir = (vim.fn.readfile(git_path, "", 1)[1] or ""):gsub("^gitdir:%s*", ""):gsub("%s+$", "")
    return core.real(gitdir:match("^(.*)/worktrees/[^/]+") or gitdir)
  end
  return core.real(git_path)
end

local function ordered()
  local common = current_common()
  local items = {}
  for _, workspace in pairs(core.workspaces) do
    if not common or workspace.common == common then items[#items + 1] = workspace end
  end
  table.sort(items, function(a, b) return a.repo == b.repo and a.number < b.number or a.repo < b.repo end)
  return items
end

-- Dashboard row color for each agent status; unknown statuses stay dim.
local status_groups = {
  error = "DiagnosticError",
  missing = "DiagnosticError",
  waiting = "DiagnosticWarn",
  ["no changes"] = "DiagnosticWarn",
  external = "DiagnosticWarn",
  working = "DiagnosticInfo",
  starting = "DiagnosticInfo",
  idle = "DiagnosticOk",
  new = "DiagnosticHint",
  prepared = "DiagnosticHint",
  finished = "Comment",
}

-- Local tasks of the current repository that have no workspace yet ("new" rows).
local pending = { items = {} }
local function entry_id(entry) return entry.pending and ("new:" .. entry.pending.number) or entry.id end
local function entries()
  local list, started = ordered(), {}
  for _, workspace in ipairs(list) do
    if workspace.source == "local" then started[tasks.identity(workspace)] = true end
  end
  for _, item in ipairs(pending.items) do
    if not started[tasks.identity(item)] then list[#list + 1] = { pending = item, repo = pending.repo } end
  end
  return list
end
-- Best effort: the panel must open even outside Git or with an unreadable .tasks directory.
-- Malformed task files are skipped and reported, once for each new set of problems.
local reported_problems
local function load_pending()
  local ok, result = pcall(function()
    local repo = core.repository(core.root(), "local")
    local items, problems = tasks.list(repo, nil, 200)
    return { repo = repo, items = items, problems = problems or {} }
  end)
  result = ok and result or { items = {} }
  local problems = table.concat(result.problems or {}, "\n")
  if problems ~= "" and problems ~= reported_problems then
    core.notify("Skipped malformed task files in .tasks/:\n" .. problems, vim.log.levels.WARN)
  end
  reported_problems = problems
  return result
end

local function start_pending(entry)
  local item = entry.pending
  M.launch(entry.repo, { number = item.number, title = item.title, task_file = item.task_file })
end

-- Dashboard paging: the panel shows one page of rows at a time.
local page, page_count, visible_rows = 1, 1, {}

-- When set, the next draw focuses this entry ("new:<number>" for a task that
-- was just written); kept until a draw could actually land on the row.
local reveal_id

local STATIC_ROW_KEYS = {
  finished = "Enter open  d diff  X delete",
  external = "Enter open  d diff  (running elsewhere)",
  missing = "X delete  (worktree missing)",
  prepared = "Enter open  p start  d diff  X delete",
}

-- The footer names only what the row under the cursor can do.
local function row_keys(entry)
  if not entry then return "" end
  if entry.pending then return "Enter start  v edit  f fields  X delete" end
  local static = STATIC_ROW_KEYS[core.status(entry)]
  if static then return static end
  local job = core.jobs[entry.id]
  if job and not job.exited then
    local cont = job.activity == "idle" and "c continue  " or ""
    return "Enter agent  " .. cont .. "x stop  d diff  m finish"
  end
  return "Enter open  p resume  R restart  d diff  m finish"
end

local function set_footer()
  local tail = core.settings().remote_enabled and "n new  I import  S sync  ? help" or "n new  ? help"
  for _, win in ipairs(vim.fn.win_findbuf(dashboard)) do
    local keys = row_keys(dashboard_rows[vim.api.nvim_win_get_cursor(win)[1]])
    local footer = " " .. keys .. (keys ~= "" and "  ·  " or "") .. tail .. " "
    vim.api.nvim_win_set_config(win, { footer = footer, footer_pos = "center" })
  end
end

local function help_lines()
  local lines = {
    "# Task workspaces",
    "",
    "Enter / 1-9   go to task (starts new)    p / x   start / stop",
    "c / R         continue / restart         m       commit and merge",
    "d             diff (Ctrl-g scope)        v / f   task text / fields",
    "X             delete task and worktree   n  new task  ·  r  refresh",
    "[ ]           pages                      q / ?   close",
    "",
    "## Global",
    core.key("agent") .. " / " .. core.key("toggle") .. "  agent  ·  "
      .. core.key("new") .. "  new  ·  " .. core.key("quit") .. "  quit",
    core.key("task") .. "  task  ·  " .. core.key("revise") .. "  revise (in task)",
    core.key("send") .. "  send file/selection  ·  " .. core.key("review") .. "  review",
    "",
    '"finished" means merged into your checkout.',
  }
  local tracker = core.remote().title
  lines[#lines + 1] = core.settings().remote_enabled
      and (tracker .. ": e export, I import, S sync.")
    or (tracker .. " is off; " .. core.key("remote") .. " enables e / I / S.")
  return lines
end

local function highlight_panel(lines, waiting_label, marks)
  vim.api.nvim_buf_clear_namespace(dashboard, accents, 0, -1)
  local function highlight(row, col, group, last)
    vim.api.nvim_buf_set_extmark(dashboard, accents, row, col, { end_col = last or #lines[row + 1], hl_group = group })
  end
  highlight(0, 0, "Comment")
  if waiting_label then
    local start = lines[1]:find(waiting_label, 1, true)
    highlight(0, start - 1, "DiagnosticWarn", start - 1 + #waiting_label)
  end
  highlight(2, 0, "Comment")
  for r, m in pairs(marks) do
    if m.status == "finished" then
      highlight(r - 1, 0, "Comment")
    else
      if m.indexed then highlight(r - 1, 0, "Special", 2) end
      highlight(r - 1, 4, status_groups[m.status] or "Comment", 4 + #(icon(m.status) .. " " .. m.status))
      if m.dim_files then highlight(r - 1, m.task_col - 8, "Comment", m.task_col - 3) end
      highlight(r - 1, m.task_col, "Comment", m.task_col + m.num_len)
      if m.progress_len > 0 then
        local line_len = #lines[r]
        highlight(r - 1, line_len - m.progress_len + 2, m.complete and "DiagnosticOk" or "DiagnosticHint", line_len)
      end
    end
  end
end

local function draw()
  if not dashboard or not vim.api.nvim_buf_is_valid(dashboard) then return end
  local revealing = reveal_id ~= nil
  local current_id = reveal_id
  reveal_id = nil
  if not current_id then
    for _, win in ipairs(vim.fn.win_findbuf(dashboard)) do
      local row = vim.api.nvim_win_get_cursor(win)[1]
      current_id = dashboard_rows[row] and entry_id(dashboard_rows[row])
    end
  end
  local matched = false
  local all = entries()
  local waiting = 0
  for _, job in pairs(core.jobs) do
    if not job.exited and job.activity == "waiting" then waiting = waiting + 1 end
  end
  local active = core.live()
  -- Unfinished tasks first; the index tiebreak keeps the order stable across redraws.
  local sortable = {}
  for index, entry in ipairs(all) do
    sortable[index] = {
      entry = entry,
      index = index,
      finished = not entry.pending and core.status(entry) == "finished",
    }
  end
  table.sort(sortable, function(a, b)
    if a.finished ~= b.finished then return b.finished end
    return a.index < b.index
  end)
  local page_size = math.max(5, vim.o.lines - 16)
  page_count = math.max(1, math.ceil(#sortable / page_size))
  -- A revealed row brings its page into view.
  for i, item in ipairs(revealing and sortable or {}) do
    if entry_id(item.entry) == current_id then page = math.ceil(i / page_size) end
  end
  page = math.min(math.max(page, 1), page_count)
  visible_rows = {}
  for i = (page - 1) * page_size + 1, math.min(page * page_size, #sortable) do
    visible_rows[#visible_rows + 1] = sortable[i].entry
  end
  local wins = vim.fn.win_findbuf(dashboard)
  local width = #wins > 0 and vim.api.nvim_win_get_width(wins[1]) or 100
  -- Columns: index, status (padded by display width: glyphs are wider in bytes), files, task.
  local status_width = 14
  local function row(index, status, files, task)
    return ("%2s  %s%5s   %s"):format(
      index, status .. (" "):rep(math.max(1, status_width - vim.fn.strdisplaywidth(status))), files, task
    )
  end
  local waiting_label = waiting > 0 and ("%d waiting for you"):format(waiting) or nil
  local lines = {
    ("  %d of %d agents running%s  ·  %d %s%s"):format(active, core.settings().max_agents,
      waiting_label and ("  ·  " .. waiting_label) or "", #all, #all == 1 and "task" or "tasks",
      page_count > 1 and ("  ·  page %d/%d  [ ]"):format(page, page_count) or ""),
    "",
    row("", "STATUS", "FILES", "TASK"),
  }
  dashboard_rows = {}
  local marks = {}
  local selected = 4
  for index, entry in ipairs(visible_rows) do
    local new = entry.pending
    local status = new and "new" or core.status(entry)
    local done, total = entry.actions_done, entry.actions_total
    if new then done, total = new.actions.done, new.actions.total end
    local progress = (total or 0) > 0 and ("  %d/%d"):format(done, total) or ""
    local num_text = "#" .. (new and new.number or entry.number)
    local title_clip = math.max(8, width - 28 - #num_text - 1 - #progress)
    local task_text = ("%s %s%s"):format(num_text, clip(new and new.title or entry.title, title_clip), progress)
    local files_text = new and "-"
      or (entry.files ~= nil and tostring(entry.files) or (entry.refreshing and "..." or "?"))
    lines[#lines + 1] = row(
      index <= 9 and tostring(index) or "",
      icon(status) .. " " .. status,
      files_text,
      task_text
    )
    local r = #lines
    marks[r] = {
      status = status,
      indexed = index <= 9,
      dim_files = (tonumber(files_text) or 0) == 0,
      task_col = #lines[r] - #task_text,
      num_len = #num_text,
      progress_len = #progress,
      complete = (total or 0) > 0 and done == total,
    }
    dashboard_rows[r] = entry
    if entry_id(entry) == current_id then
      selected = r
      matched = true
    end
  end
  -- A reveal before its row loaded (panel closed at write time) survives until it can apply.
  if revealing and not matched then reveal_id = current_id end
  if #all == 0 then
    lines[#lines + 1] = vim.tbl_count(core.workspaces) > 0
        and "  No tasks in this repository (other repositories have workspaces)."
      or "  No tasks yet. Press n to write one."
  end
  vim.bo[dashboard].modifiable = true
  vim.api.nvim_buf_set_lines(dashboard, 0, -1, false, lines)
  vim.bo[dashboard].modifiable = false
  highlight_panel(lines, waiting_label, marks)
  for _, win in ipairs(vim.fn.win_findbuf(dashboard)) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then
      vim.api.nvim_win_set_config(win, geometry(112, math.max(6, #lines + 1)))
    end
    vim.api.nvim_win_set_cursor(win, { math.min(selected, #lines), 0 })
  end
  set_footer()
end

-- Re-read written tasks and redraw; tasks may have been written since the panel opened.
-- Reloads yield on Git: only the latest one applies, so a slow earlier reload (perhaps for
-- another repository) cannot overwrite newer rows.
local reloads = 0
local function reload()
  reloads = reloads + 1
  local generation = reloads
  core.task(function()
    local result = load_pending()
    if generation ~= reloads then return end
    pending = result
    draw()
  end)
end

local function panel_open()
  return dashboard and vim.api.nvim_buf_is_valid(dashboard) and #vim.fn.win_findbuf(dashboard) > 0
end

local function initial_reveal(initial, origin_id)
  local current = core.current()
  if current and vim.tbl_contains(initial, current) then return current.id end
  if not origin_id then return nil end
  for _, workspace in ipairs(initial) do
    if (workspace.source == "local" or workspace.host) and tasks.identity(workspace) == origin_id then
      return workspace.id
    end
  end
  if origin_id:match("^local:") then return "new:" .. origin_id:match("#(%d+)$") end
end

function M.dashboard()
  core.load()
  if panel_open() then
    vim.api.nvim_set_current_win(vim.fn.win_findbuf(dashboard)[1])
    return reload()
  end
  -- A new panel may be for another repository: draw no stale rows before they are reloaded.
  pending = { items = {} }
  dashboard = vim.api.nvim_create_buf(false, true)
  vim.bo[dashboard].bufhidden = "wipe"
  vim.bo[dashboard].filetype = "taskbay"
  vim.api.nvim_buf_set_name(dashboard, "taskbay://panel/" .. dashboard)
  local origin_task = vim.b.taskbay_task and vim.b.taskbay_task.target
  local origin_id = (origin_task and origin_task.source == "local" and tasks.identity(origin_task))
    or vim.b.taskbay_fields_for
  local initial = ordered()
  local height = math.max(6, #initial + 5)
  local win = float(dashboard, 112, height, {
    style = "minimal",
    border = "rounded",
    title = " \u{f07b} Task Workspaces ",
    title_pos = "center",
    -- draw() replaces this with only the currently applicable keys.
    footer = "",
    footer_pos = "center",
  }, draw)
  vim.wo.number, vim.wo.relativenumber, vim.wo.wrap, vim.wo.cursorline = false, false, false, true
  vim.wo.winblend, vim.wo.signcolumn = 0, "no"
  local function selected() return dashboard_rows[vim.api.nvim_win_get_cursor(0)[1]] end
  local function not_started() core.notify("Not started yet; press p (or Enter) to start it", vim.log.levels.INFO) end
  -- on_new: what the key does on a "new" row (default: explain that it has not started).
  local function action(fn, on_new)
    return function()
      local entry = selected()
      if not entry then return end
      if entry.pending and on_new == nil then return not_started() end
      vim.cmd.close()
      if entry.pending then on_new(entry) else fn(entry) end
    end
  end
  local function refresh(list)
    for _, workspace in ipairs(list or ordered()) do
      core.task(function() core.refresh(workspace) end)
    end
    reload()
    draw()
  end
  -- The editor/fields target for a "new" row: a written local task with no workspace yet.
  local function draft_target(entry)
    return {
      source = "local", task_root = entry.repo.root, number = entry.pending.number,
      task_file = entry.pending.task_file, repo = entry.repo.repo, host = "local", path = entry.repo.root,
    }
  end
  local function popup(fn)
    return function()
      vim.api.nvim_win_close(win, false)
      fn()
    end
  end
  local edit, fields = require("taskbay.editor"), require("taskbay.fields")
  -- Enter and 1-9 go to a task: a new one starts, a live one shows its agent, others open their tab.
  local function go(entry)
    if not entry then return end
    vim.cmd.close()
    if entry.pending then start_pending(entry) else focus(entry) end
  end
  local function run(fn, on_new) return action(function(w) core.task(function() fn(w) end) end, on_new) end
  local function inline_run(fn)
    return function()
      local entry = selected()
      if entry and entry.pending then return not_started() end
      if entry then core.task(function() fn(entry) end) end
    end
  end
  local maps = {
    ["<CR>"] = function() go(selected()) end,
    p = run(core.start, start_pending),
    R = run(core.restart),
    m = run(core.finish),
    -- Stopping and continuing keep the panel open so the status change shows live.
    x = inline_run(core.stop),
    c = inline_run(core.continue),
    d = action(review.review),
    v = action(function(w)
      core.open(w)
      edit.open(w)
    end, function(entry) edit.open(draft_target(entry)) end),
    f = action(function(w)
      if core.current() ~= w then core.open(w) end
      fields.open(w)
    end, function(entry) fields.open(draft_target(entry)) end),
    X = function()
      local entry = selected()
      if not entry then return end
      vim.cmd.close()
      core.task(function()
        local new = entry.pending ~= nil
        local label = tasks.label(new and entry.pending or entry)
        local choice = new and "Delete local task file" or "Delete task, worktree and session"
        local prompt = "Delete " .. label
          .. (new and "?" or "?\n\nThis removes its task file, worktree, branch and session.")
        if core.choose({ "Cancel", choice }, prompt) ~= choice then return end
        if new then core.delete_pending(entry.pending) else core.delete(entry) end
        core.notify("Deleted " .. label, vim.log.levels.INFO)
      end)
    end,
    n = popup(function() new_task(nil, nil, true) end),
    r = function() refresh() end,
    ["?"] = function() show_help(help_lines()) end,
    q = function() vim.cmd.close() end,
    ["<Esc>"] = function() vim.cmd.close() end,
  }
  for index = 1, 9 do
    maps[tostring(index)] = function() go(visible_rows[index]) end
  end
  maps["["] = function()
    page = page > 1 and page - 1 or page_count
    draw()
  end
  maps["]"] = function()
    page = page < page_count and page + 1 or 1
    draw()
  end
  -- Tracker actions exist only while the integration is on; issues enter through import or sync.
  if core.settings().remote_enabled then
    maps.e = action(remote.export_task, function(entry) remote.export_task(draft_target(entry)) end)
    maps.I = popup(remote.import_task)
    maps.S = popup(remote.sync_issues)
  end
  local tracker = core.remote().title
  local desc = {
    ["<CR>"] = "Go to Task",
    p = "Start / Resume Agent",
    R = "Restart in a New Conversation",
    c = "Continue",
    m = "Finish: Commit, Merge, Mark Finished",
    d = "Diff",
    x = "Stop Agent",
    v = "Task Text",
    f = "Fields",
    r = "Refresh",
    e = "Export to a New " .. tracker .. " Issue",
    I = "Import " .. tracker .. " Issues",
    S = "Sync All " .. tracker .. " Issues",
    X = "Delete Task",
    n = "New Task",
    ["?"] = "Help",
    q = "Close",
    ["<Esc>"] = "Close",
  }
  -- The panel is read-only: keep edit keys from entering insert mode or raising E21.
  for _, key in ipairs({ "i", "a", "A", "o", "O", "s", "S" }) do
    vim.keymap.set("n", key, "<Nop>", { buffer = dashboard })
  end
  for key, fn in pairs(maps) do
    vim.keymap.set("n", key, fn, { buffer = dashboard, nowait = true, desc = desc[key] })
  end
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = dashboard,
    callback = function()
      local current_win = vim.api.nvim_get_current_win()
      if vim.api.nvim_win_get_cursor(current_win)[1] < 4 then
        vim.api.nvim_win_set_cursor(current_win, { math.min(4, vim.api.nvim_buf_line_count(dashboard)), 0 })
      end
      set_footer()
    end,
  })
  if not reveal_id then reveal_id = initial_reveal(initial, origin_id) end
  refresh(initial)
end

-- Start a written task: its worktree branches from HEAD, and the agent starts when a slot is free.
function M.launch(repo, issue)
  core.task(function()
    local sha = core.base(repo, "HEAD")
    if not sha and core.unborn(repo) then
      error("This repository has no commits yet. Each task runs in a Git worktree branched from a commit, "
        .. "so commit your project first (for example: git add -A && git commit -m 'Initial commit'), "
        .. "then start the task again.", 0)
    end
    assert(sha, "HEAD does not resolve to a commit")
    local workspace = core.prepare(repo, issue, "HEAD", true, sha)
    core.open(workspace)
    if core.live() < core.settings().max_agents then
      core.start(workspace)
    else
      core.notify(
        "Prepared " .. tasks.label(workspace) .. "; start it with p in " .. core.key("panel") .. " when a slot is free",
        vim.log.levels.INFO
      )
    end
    core.refresh(workspace)
    core.changed()
  end)
end

-- A written task becomes selectable in the workspace panel immediately: the
-- panel's pending rows are reloaded and redrawn, focused on the new task.
function M.task_created(target)
  reveal_id = "new:" .. target.number
  if panel_open() then reload() end
end

-- from_panel reopens the panel on the new task after :write.
function new_task(title, root, from_panel)
  core.task(function()
    local repo = core.repository(root or core.root(), "local")
    if not title then return require("taskbay.editor").compose(repo, from_panel and M.dashboard or nil) end
    local target = tasks.create(repo, title)
    require("taskbay.editor").open(target)
    M.task_created(target)
    if from_panel then M.dashboard() end
  end)
end

-- One-time agent setup (:TaskbaySetup), when the agent driver has any.
function M.install()
  local agent = core.agent()
  if not agent.install then return core.notify(agent.title .. " needs no setup", vim.log.levels.INFO) end
  core.task(function()
    core.notify(
      agent.install() .. "\nStart tasks from the workspace panel (" .. core.key("panel") .. ").",
      vim.log.levels.INFO
    )
  end)
end

-- Runtime switch for the issue tracker integration (Space a G / :TaskbayRemote); open
-- panels are closed so the next open rebuilds their keys and footers.
function M.toggle_remote()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = not core.settings().remote_enabled })
  local state = core.settings().remote_enabled and "enabled" or "disabled"
  core.notify("Taskbay " .. core.remote().title .. " integration " .. state, vim.log.levels.INFO)
  if dashboard and vim.api.nvim_buf_is_valid(dashboard) then
    for _, win in ipairs(vim.fn.win_findbuf(dashboard)) do
      vim.api.nvim_win_close(win, true)
    end
  end
end

-- Outside a single Git repository Taskbay waits in standby: its entry points explain what it
-- needs, and it starts on the first use from inside one, or as soon as :cd or a buffer enters one.
function M.standby()
  local group = vim.api.nvim_create_augroup("taskbay_standby", { clear = true })
  local function start(quiet)
    local root, problem = core.scope()
    if not root then
      if not quiet then core.notify(core.fit(problem)) end
      return false
    end
    vim.api.nvim_del_augroup_by_id(group)
    M.setup()
    if quiet then
      core.notify(core.fit("Taskbay is ready in " .. vim.fn.fnamemodify(root, ":~") .. "; " .. core.key("panel")
        .. " opens the task panel."), vim.log.levels.INFO)
    end
    return true
  end
  local keys = core.settings().keys
  for _, map in ipairs({
    { keys.panel, M.dashboard, "Task Workspaces" },
    { keys.new, function() new_task() end, "New Task" },
    { keys.agent, function() require("taskbay.terminal").toggle(true) end, "Agent: Start / Show / Hide" },
    { keys.remote, M.toggle_remote, "Toggle the Issue Tracker" },
  }) do
    vim.keymap.set("n", map[1], function() if start() then map[2]() end end, { desc = map[3] })
  end
  -- Each stand-in replays itself once setup has defined the real command.
  local commands = {
    "Taskbay", "TaskbayNew", "TaskbayImport", "TaskbaySync", "TaskbayExport", "TaskbayReload",
    "TaskbayRemote", "TaskbayQuit",
  }
  for _, name in ipairs(commands) do
    local bang = name == "TaskbayImport" or name == "TaskbaySync"
    vim.api.nvim_create_user_command(name, function(opts)
      if start() then vim.cmd(name .. (opts.bang and "!" or "") .. (opts.args ~= "" and " " .. opts.args or "")) end
    end, { nargs = "*", bang = bang, desc = "Taskbay (needs a Git repository)" })
  end
  vim.api.nvim_create_user_command("TaskbaySetup", M.install, { desc = "One-time setup of the coding agent" })
  -- Wake up on :cd into a repository or on opening one of its files; the filesystem check
  -- spares Git calls for buffers outside any repository.
  vim.api.nvim_create_autocmd({ "DirChanged", "BufEnter" }, {
    group = group,
    callback = function(event)
      if vim.fs.root(event.event == "DirChanged" and vim.fn.getcwd() or 0, ".git") then start(true) end
    end,
  })
end

-- Module-level so a repeated setup() still removes the mappings an earlier one created.
local switch_timer, switch_error, owned_maps = nil, nil, {}
function M.setup()
  core.setup()
  core.load()
  -- Context-bound keys exist (and are listed by which-key) only while they work:
  -- task keys need a task in the current tab or buffer, sending needs a live agent.
  -- Jobs and buffers change outside this module, so a light poll plus BufEnter
  -- keeps the mappings in sync.
  local edit = require("taskbay.editor")
  local agents = require("taskbay.terminal")
  local function task_selected()
    local info = vim.b.taskbay_task
    return core.current() ~= nil or (info and info.target) ~= nil
  end
  local keys = core.settings().keys
  local dynamic_maps = {
    { keys.task, edit.open, "Task Text", "task", "n" },
    { keys.review, agents.review, "Review Task with a Subagent", "task", "n" },
    -- Sending context needs a live agent anywhere (a task's or a standalone terminal).
    { keys.send, function() agents.send(false) end, "Send File to the Agent", "agent", "n" },
    { keys.send, function() agents.send(true) end, "Send Selection to the Agent", "agent", "x" },
  }
  local function refresh_dynamic_maps()
    local state = { task = task_selected(), agent = agents.available() }
    for _, map in ipairs(dynamic_maps) do
      local mode, active = map[5], state[map[4]]
      local id = mode .. ":" .. map[1]
      -- maparg in dict mode yields an EMPTY table when nothing is mapped.
      local mapped = vim.fn.maparg(map[1], mode, false, true)
      local exists = type(mapped) == "table" and next(mapped) ~= nil
      if active and not exists then
        vim.keymap.set(mode, map[1], map[2], { desc = map[3] })
        owned_maps[id] = map[2]
      elseif not active and owned_maps[id] and mapped.buffer == 0 and mapped.callback == owned_maps[id] then
        vim.keymap.del(mode, map[1])
        owned_maps[id] = nil
      end
    end
  end
  refresh_dynamic_maps()
  -- Keys that always work; the panel holds every per-task action.
  for _, map in ipairs({
    { keys.panel, M.dashboard, "Task Workspaces" },
    { keys.new, function() new_task() end, "New Task" },
    { keys.agent, function() agents.toggle(true) end, "Agent: Start / Show / Hide" },
    { keys.toggle, function()
      vim.cmd.stopinsert()
      agents.toggle()
    end, "Hide / Show the Agent", { "n", "t" } },
    { keys.quit, core.quit, "Stop Agents and Quit" },
    { keys.remote, M.toggle_remote, "Toggle the Issue Tracker" },
  }) do
    vim.keymap.set(map[4] or "n", map[1], map[2], { desc = map[3] })
  end
  -- setup() can run again (a second require("taskbay").setup()); keep a single poll.
  if switch_timer then switch_timer:close() end
  switch_timer = vim.uv.new_timer()
  switch_timer:start(500, 2000, vim.schedule_wrap(function()
    local ok, err = pcall(refresh_dynamic_maps)
    -- Report a failing poll once, not every two seconds.
    if not ok and tostring(err) ~= switch_error then
      core.notify(tostring(err), vim.log.levels.ERROR)
    end
    switch_error = not ok and tostring(err) or nil
  end))
  -- Task actions live in the workspace panel; commands cover what has no key there.
  local command = vim.api.nvim_create_user_command
  command("Taskbay", M.dashboard, { desc = "Task workspace panel" })
  command("TaskbayNew", function(opts) new_task(opts.args ~= "" and opts.args or nil) end,
    { nargs = "*", desc = "Create a local Markdown task" })
  command("TaskbayRemote", M.toggle_remote, { desc = "Enable / disable the issue tracker integration" })
  command("TaskbayImport", function(opts) remote.import_task(opts.args ~= "" and opts.args or nil, opts.bang) end,
    { nargs = "?", bang = true, desc = "Copy a remote issue into a local task (! enables integration)" })
  command("TaskbaySync", function(opts)
    remote.sync_issues(nil, { enable = opts.bang, state = opts.args ~= "" and opts.args or nil })
  end, { nargs = "?", bang = true, desc = "Sync remote issues into local tasks (! enables integration)" })
  command("TaskbayExport", function() remote.export_task() end,
    { desc = "Copy a local task to a new remote issue after confirmation" })
  command("TaskbayReload", function()
    local info = vim.b.taskbay_task
    edit.open(info and info.target or nil, true)
  end, { desc = "Reload the remote issue after confirming draft replacement" })
  command("TaskbaySetup", M.install, { desc = "One-time setup of the coding agent" })
  command("TaskbayQuit", core.quit, { desc = "Confirm stopping managed agents and quit safely" })
  vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("taskbay_ui", { clear = true }),
    pattern = "TaskbayChanged",
    callback = function()
      draw()
      refresh_dynamic_maps()
    end,
  })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = vim.api.nvim_create_augroup("taskbay_maps", { clear = true }),
    callback = function() vim.schedule(refresh_dynamic_maps) end,
  })
end

return M
