local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local remote = require("taskbay.remote")
local review = require("taskbay.review")
local dashboard
local dashboard_rows = {}
local accents = vim.api.nvim_create_namespace("taskbay_panel")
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

-- Centered floating window for a scratch buffer; keeps its size on VimResized.
local function float(buf, width, height, extra, redraw)
  local win = vim.api.nvim_open_win(buf, true, vim.tbl_extend("force", geometry(width, height), extra))
  local resize = vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      if not vim.api.nvim_win_is_valid(win) then return end
      vim.api.nvim_win_set_config(win, geometry(width, height))
      if redraw then redraw() end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function() vim.api.nvim_del_autocmd(resize) end,
  })
  return win
end

local function show_help(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden, vim.bo[buf].filetype, vim.bo[buf].modifiable = "wipe", "markdown", false
  local back = vim.api.nvim_get_current_win() -- the panel; closing the help returns to it
  local win = float(buf, 72, #lines, {
    style = "minimal", border = "rounded", title = " Taskbay Keys ", title_pos = "center",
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
  idle = "\u{f017}", ["no changes"] = "\u{f056}", stopping = "\u{f011}", stopped = "\u{f011}", exited = "\u{f011}",
  finished = "\u{f00c}", error = "\u{f06a}", missing = "\u{f06a}", new = "\u{f067}",
  prepared = "\u{f28b}", external = "\u{f08e}", ["in review"] = "\u{f407}", ["pr closed"] = "\u{f00d}",
}

local function icon(status) return glyph[status] or "\u{f059}" end

-- The main tab names its checkout and branch.
local function main_label(tab)
  if tab ~= core.main_tab() then return end
  local root = vim.fs.root(vim.fn.getcwd(-1, vim.api.nvim_tabpage_get_number(tab)), ".git")
  local home = root and core.home(root)
  local branch = home and core.branch(home)
  return branch and ("\u{e725} " .. vim.fs.basename(home) .. " " .. branch)
end

-- Taskbay's tabs (the main tab and task tabs) carry a mark; any other tab is dim and named by its file.
function M.tabline()
  local parts, current, tabs = {}, vim.api.nvim_get_current_tabpage(), vim.api.nvim_list_tabpages()
  -- Titles share the width; only the current tab spells out its status (the icon carries it).
  local budget = math.max(12, math.floor(vim.o.columns / #tabs) - 18)
  for i, tab in ipairs(tabs) do
    local workspace = core.workspaces[vim.t[tab].taskbay_workspace or ""]
    local status = workspace and core.status(workspace)
    local title = workspace and vim.trim(core.clean(workspace.title or ""))
    local label = workspace
        and (icon(status) .. " " .. core.ref(workspace, true)
          .. " " .. (title ~= "" and clip(title, budget) or ("task-" .. workspace.number))
          .. (tab == current and ("  " .. status) or ""))
      or main_label(tab)
    local hl = tab == current and "TabLineSel" or label and "TabLine" or "TaskbayTabOther"
    local mark = label and ("%#TaskbayTabMark#\u{258e}%#" .. hl .. "#") or ""
    local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(vim.api.nvim_tabpage_get_win(tab))), ":t")
    label = label or ("Tab " .. i .. ": " .. (name ~= "" and name or "[No Name]"))
    local select = workspace and ("%%%d@v:lua.require'taskbay.ui'.tab_click@"):format(i) or ("%%%dT"):format(i)
    parts[#parts + 1] = ("%%#%s#%s%s %s %s"):format(hl, mark, select, safe(label), workspace and "%X" or "%T")
    -- Too long, the line is cut from here on: tabs after the current one go first.
    if tab == current then parts[#parts + 1] = "%<" end
  end
  return table.concat(parts) .. "%#TabLineFill#%="
end

function M.tabs()
  vim.api.nvim_set_hl(0, "TaskbayTabMark", { link = "Special", default = true })
  vim.api.nvim_set_hl(0, "TaskbayTabOther", { link = "Comment", default = true })
  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require'taskbay.ui'.tabline()"
end

function M.statusline()
  local workspace = core.current()
  if not workspace then return "" end
  local job = core.jobs[workspace.id]
  local model = job and job.model -- left out until the agent reports it
  return safe(("\u{f085} %s %s | %s%s"):format(
    core.agent().title, tasks.label(workspace), core.status(workspace), model and (" | " .. model) or ""))
end

-- Jump to a task: its agent terminal while the agent runs, otherwise its code tab.
-- A worktree that no longer validates (branch switched, removed) still has its tab to go to.
local function focus(workspace)
  core.task(function()
    local valid, problem = pcall(core.validate, workspace)
    if not valid then
      core.open(workspace)
      return core.notify(tostring(problem), vim.log.levels.WARN)
    end
    local job = core.jobs[workspace.id]
    if job and not job.exited then core.show(workspace) else core.open(workspace) end
  end)
end

function M.tab_click(number, _, button, _)
  if button ~= "l" then return end
  local tab = vim.api.nvim_list_tabpages()[number]
  if not tab then return end
  local workspace = core.workspaces[vim.t[tab].taskbay_workspace or ""]
  if workspace then focus(workspace) end
end

-- The repository the panel shows, fixed when it opens: a task tab's own (also when its worktree is
-- gone), else the root's. Whichever tab is current later, its rows stay this repository's.
local scope = {}
local function scope_here()
  local current = core.current()
  local root = current and (core.main_checkout(current.common) or current.task_root) or core.root()
  scope = { common = current and current.common or core.common(root), root = root }
end

local function ordered()
  -- Workspaces of other repositories than the panel's are scoped out (none outside Git).
  local common = scope.common
  local items = vim.tbl_filter(function(w) return not common or w.common == common end, vim.tbl_values(core.workspaces))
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
  ["in review"] = "DiagnosticInfo",
  ["pr closed"] = "DiagnosticWarn",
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
    local repo = core.repository(scope.root or core.root(), "local")
    local items, problems = tasks.list(repo, nil, math.huge) -- the panel pages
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

local function start_pending(entry) M.launch(entry.repo, entry.pending) end

-- Dashboard paging: the panel shows one page of rows at a time.
local page, page_count, visible_rows, paged = 1, 1, {}, false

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
    return "Enter agent  " .. cont .. "x stop  d diff  m finish  X delete"
  end
  return "Enter open  p resume  R restart  d diff  m finish  X delete"
end

local function set_footer()
  local tail = core.settings().remote_enabled and "n new  I import  S sync  ? help" or "n new  ? help"
  for _, win in ipairs(vim.fn.win_findbuf(dashboard)) do
    local keys = row_keys(dashboard_rows[vim.api.nvim_win_get_cursor(win)[1]])
    local function footer_of(k, t) return " " .. k .. (k ~= "" and "  ·  " or "") .. t .. " " end
    -- In a narrow panel X delete goes first, then the general keys (? lists them all).
    local width = vim.api.nvim_win_get_width(win) - 2
    local footer = footer_of(keys, tail)
    if vim.fn.strdisplaywidth(footer) > width then keys = keys:gsub("  X delete", "") footer = footer_of(keys, tail) end
    if vim.fn.strdisplaywidth(footer) > width then footer = footer_of(keys, "? help") end
    vim.api.nvim_win_set_config(win, { footer = footer, footer_pos = "center" })
  end
end

local function help_lines()
  local lines = {
    "# Tasks",
    "",
    "Enter / 1-9   go to task (starts new)    p / x   start / stop",
    "c / R         continue / restart         m       finish (commit + merge)",
    "d             diff (Ctrl-g scope)        v / f   task text / fields",
    "X             delete task and worktree   n  new task  ·  r  refresh",
    "[ ]           pages                      q / ?   close",
    "",
    "## Global",
    core.key("agent") .. " / " .. core.key("toggle") .. "  agent  ·  "
      .. core.key("new") .. "  new  ·  " .. core.key("quit") .. "  quit",
    core.key("task") .. "  task  ·  " .. core.key("revise") .. "  revise (in task)  ·  "
      .. core.key("stop") .. "  stop",
    core.key("send") .. "  send file/selection",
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
  local wins = vim.fn.win_findbuf(dashboard)
  local cursor_id
  for _, win in ipairs(wins) do
    local entry = dashboard_rows[vim.api.nvim_win_get_cursor(win)[1]]
    cursor_id = entry and entry_id(entry)
  end
  local revealing, current_id = reveal_id ~= nil, reveal_id or cursor_id
  reveal_id = nil
  local all = entries()
  local waiting = #vim.tbl_filter(function(j) return not j.exited and j.activity == "waiting" end,
    vim.tbl_values(core.jobs))
  local active = core.live()
  -- Unfinished tasks first, each group in list order.
  local function finished(e) return not e.pending and core.status(e) == "finished" end
  local sorted = vim.tbl_filter(function(e) return not finished(e) end, all)
  vim.list_extend(sorted, vim.tbl_filter(finished, all))
  local page_size = math.max(1, vim.o.lines - 10) -- the float's border, header and last line
  page_count = math.max(1, math.ceil(#sorted / page_size))
  -- The row under the cursor (or revealed) keeps its page in view, unless [ ] just turned the page.
  for i, entry in ipairs(paged and {} or sorted) do
    if entry_id(entry) == current_id then page = math.ceil(i / page_size) end
  end
  paged = false
  page = math.min(math.max(page, 1), page_count)
  visible_rows = vim.list_slice(sorted, (page - 1) * page_size + 1, page * page_size)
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
  local tracker_glyph = (pcall(core.remote) and core.remote().glyph) or "\u{f09b}"
  local marks = {}
  local selected, under_cursor
  for index, entry in ipairs(visible_rows) do
    local new = entry.pending
    local status = new and "new" or core.status(entry)
    local done, total = entry.actions_done, entry.actions_total
    if new then done, total = new.actions.done, new.actions.total end
    local progress = (total or 0) > 0 and ("  %d/%d"):format(done, total) or ""
    -- A task copied from an issue names it, and says when the issue is closed.
    local meta = new and new.meta or {}
    local issue = type(meta.origin) == "string" and meta.origin:match("#(%d+)$")
    local pr_link = not new and entry.pr and entry.pr.number and ("  PR #" .. entry.pr.number) or ""
    local link = (issue and ("  " .. tracker_glyph .. " #" .. issue .. (tostring(meta.state):lower() == "closed" and " closed" or "")) or "")
      .. pr_link
    local num_text = "#" .. (new and new.number or entry.number)
    local title_clip = math.max(8, width - 28 - #num_text - 1 - #progress - vim.fn.strdisplaywidth(link))
    local task_text = ("%s %s%s%s"):format(num_text, clip(new and new.title or entry.title, title_clip), progress, link)
    local files_text = new and "-"
      or (entry.files ~= nil and tostring(entry.files) or (entry.refreshing and "..." or "?"))
    lines[#lines + 1] = row(index <= 9 and tostring(index) or "", icon(status) .. " " .. status, files_text, task_text)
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
    if entry_id(entry) == current_id then selected = r end
    if entry_id(entry) == cursor_id then under_cursor = r end
  end
  -- A reveal before its row loaded (panel closed at write time) survives until it can apply;
  -- meanwhile the cursor stays on its row, so keys act on the task the user chose.
  if revealing and not selected then reveal_id, selected = current_id, under_cursor end
  if #all == 0 then
    lines[#lines + 1] = vim.tbl_count(core.workspaces) > 0
        and "  No tasks in this repository (other repositories have workspaces)."
      or ("  No tasks yet. Press n to write one" .. (core.settings().remote_enabled and ", or I to import an issue." or "."))
  end
  vim.bo[dashboard].modifiable = true
  vim.api.nvim_buf_set_lines(dashboard, 0, -1, false, lines)
  vim.bo[dashboard].modifiable = false
  highlight_panel(lines, waiting_label, marks)
  for _, win in ipairs(wins) do
    if core.floating(win) then
      vim.api.nvim_win_set_config(win, geometry(112, math.max(6, #lines + 1)))
    end
    vim.api.nvim_win_set_cursor(win, { math.min(selected or 4, #lines), 0 })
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

-- reveal: the row to land on ("new:<number>" for a task just written); else the current task's.
function M.dashboard(reveal)
  core.load()
  if panel_open() then
    local open, tab = vim.fn.win_findbuf(dashboard), vim.api.nvim_get_current_tabpage()
    local here = vim.iter(open):find(function(w) return vim.api.nvim_win_get_tabpage(w) == tab end)
    if here then
      if type(reveal) == "string" then reveal_id = reveal end
      vim.api.nvim_set_current_win(here)
      return reload()
    end
    for _, w in ipairs(open) do vim.api.nvim_win_close(w, true) end
  end
  -- A new panel may be for another repository: draw no stale rows before they are reloaded.
  pending = { items = {} }
  scope_here()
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
    title = " \u{f07b} Tasks ",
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
  local function action(fn, on_new, keep_open)
    return function()
      local entry = selected()
      if not entry then return end
      if entry.pending and on_new == nil then return not_started() end
      if not keep_open then vim.cmd.close() end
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
    return tasks.local_target(entry.repo, entry.pending.number, entry.pending.task_file)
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
  local function run(fn, on_new, keep_open)
    return action(function(w) core.task(function() fn(w) end) end, on_new, keep_open)
  end
  local function delete(entry)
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
  end
  -- key = { handler, description }
  local maps = {
    ["<CR>"] = { function() go(selected()) end, "Go to Task" },
    p = { run(core.start, start_pending), "Start / Resume Agent" },
    R = { run(core.restart), "Restart in a New Conversation" },
    m = { run(core.finish), "Finish (Commit + Merge)" },
    -- Stopping and continuing keep the panel open so the status change shows live.
    -- The task's tabs close; a panel shown over one of them opens again where the user lands.
    x = { run(function(w)
      if core.stop_task(w) and not panel_open() then M.dashboard(w.id) end
    end, nil, true), "Stop Agent and Close Its Tab" },
    c = { run(core.continue, nil, true), "Continue" },
    d = { action(review.review), "Diff" },
    -- In a task: a missing worktree is then reported, not raised out of the key mapping.
    v = { run(function(w)
      core.open(w)
      edit.open(w)
    end, function(entry) edit.open(draft_target(entry)) end), "Task Text" },
    f = { run(function(w)
      if core.current() ~= w then core.open(w) end
      fields.open(w)
    end, function(entry) fields.open(draft_target(entry)) end), "Fields" },
    X = { action(delete, delete), "Delete Task" },
    n = { popup(function() new_task(nil, nil, true) end), "New Task" },
    r = { function() refresh() end, "Refresh" },
    ["?"] = { function() show_help(help_lines()) end, "Help" },
    q = { vim.cmd.close, "Close" },
    ["<Esc>"] = { vim.cmd.close, "Close" },
    ["["] = { function()
      page, paged = page > 1 and page - 1 or page_count, true
      draw()
    end },
    ["]"] = { function()
      page, paged = page < page_count and page + 1 or 1, true
      draw()
    end },
  }
  for index = 1, 9 do
    maps[tostring(index)] = { function() go(visible_rows[index]) end }
  end
  -- Tracker actions exist only while the integration is on; issues enter through import or sync.
  if core.settings().remote_enabled then
    local tracker = core.remote().title
    maps.e = { action(remote.export_task, function(entry) remote.export_task(draft_target(entry)) end),
      "Export to a New " .. tracker .. " Issue" }
    maps.I = { popup(remote.import_task), "Import " .. tracker .. " Issues" }
    maps.S = { popup(remote.sync_issues), "Sync All " .. tracker .. " Issues" }
  end
  -- The panel is read-only: keep edit keys from entering insert mode or raising E21.
  for _, key in ipairs({ "i", "a", "A", "o", "O", "s" }) do
    vim.keymap.set("n", key, "<Nop>", { buffer = dashboard })
  end
  -- Tracker keys explain how to turn the integration on (mapped below while it is on).
  for _, key in ipairs({ "I", "S", "e" }) do
    vim.keymap.set("n", key, core.require_remote, { buffer = dashboard })
  end
  for key, map in pairs(maps) do
    vim.keymap.set("n", key, map[1], { buffer = dashboard, nowait = true, desc = map[2] })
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
  -- A command passes its options table: only a string names a row.
  reveal_id = type(reveal) == "string" and reveal or initial_reveal(initial, origin_id)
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
    -- Another launch may take the last slot while this one waits on Git: then it stays prepared.
    local started, problem = false, nil
    if core.live() < core.settings().max_agents then started, problem = pcall(core.start, workspace) end
    if not started and problem and not tostring(problem):find("Agent limit reached", 1, true) then error(problem, 0) end
    if not started then
      core.notify("Prepared " .. tasks.label(workspace) .. "; start it with p in " .. core.key("panel")
        .. " when a slot is free", vim.log.levels.INFO)
    end
    core.refresh(workspace)
    core.changed()
  end)
end

-- A written task becomes selectable in the workspace panel immediately: the
-- panel's pending rows are reloaded and redrawn, focused on the new task.
function M.task_created(target)
  if not panel_open() then return end -- a panel opened later lands on its own row
  reveal_id = "new:" .. target.number
  reload()
end

-- from_panel reopens the panel on the new task after :write.
function new_task(title, root, from_panel)
  core.task(function()
    local repo = core.repository(root or core.root(), "local")
    if not title then return require("taskbay.editor").compose(repo, from_panel and function(target) M.dashboard("new:" .. target.number) end or nil) end
    local target = tasks.create(repo, title)
    require("taskbay.editor").open(target)
    M.task_created(target)
    if from_panel then M.dashboard() end
  end)
end

-- Runtime switch for the issue tracker integration (Space a G / :TaskbayRemote); an open panel
-- reopens with the new keys and footer.
function M.toggle_remote()
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { remote_enabled = not core.settings().remote_enabled })
  local on = core.settings().remote_enabled
  core.notify(core.remote().title .. " integration " .. (on
    and ("enabled for this session (remote_enabled = true keeps it); in " .. core.key("panel") .. ": I import, S sync")
    or "disabled"), vim.log.levels.INFO)
  local open = dashboard and vim.fn.win_findbuf(dashboard) or {}
  for _, win in ipairs(open) do vim.api.nvim_win_close(win, true) end
  if #open > 0 then vim.schedule(M.dashboard) end
end

-- Keys that work in standby and once set up.
local function entry_maps()
  local keys = core.settings().keys
  return {
    { keys.panel, M.dashboard, "Tasks" },
    { keys.new, function() new_task() end, "New Task" },
    { keys.agent, function() require("taskbay.terminal").toggle(true) end, "Agent: Start / Focus / Hide" },
    { keys.remote, M.toggle_remote, "Toggle the Issue Tracker" },
  }
end

-- User commands: name = { handler, options }. Task actions live in the panel; these cover the rest.
local function commands()
  local function arg(opts) return opts.args ~= "" and opts.args or nil end
  return {
    Taskbay = { M.dashboard, { desc = "The task panel" } },
    TaskbayNew = { function(opts) new_task(arg(opts)) end, { nargs = "*", desc = "Create a local Markdown task" } },
    TaskbayRemote = { M.toggle_remote, { desc = "Enable / disable the issue tracker integration" } },
    TaskbayImport = { function(opts) remote.import_task(arg(opts), opts.bang) end,
      { nargs = "?", bang = true, desc = "Copy a remote issue into a local task (! enables integration)" } },
    TaskbaySync = { function(opts) remote.sync_issues(nil, { enable = opts.bang, state = arg(opts) }) end,
      { nargs = "?", bang = true, desc = "Sync remote issues into local tasks (! enables integration)" } },
    TaskbayExport = { function()
      -- From the panel: the task under the cursor.
      local entry = dashboard == vim.api.nvim_get_current_buf() and dashboard_rows[vim.api.nvim_win_get_cursor(0)[1]]
      remote.export_task(entry and entry.pending and tasks.local_target(entry.repo, entry.pending.number,
        entry.pending.task_file) or nil)
    end,
      { desc = "Copy a local task to a new remote issue after confirmation" } },
    TaskbayReload = { function()
      local info = vim.b.taskbay_task
      require("taskbay.editor").open(info and info.target or nil, true)
    end, { desc = "Reload the remote issue after confirming draft replacement" } },
    TaskbayStop = { function() require("taskbay.terminal").stop() end,
      { desc = "Stop the current task's agent (work and session are kept)" } },
    TaskbayQuit = { core.quit, { desc = "Confirm stopping managed agents and quit safely" } },
  }
end

-- Outside a single Git repository Taskbay waits in standby: its entry points explain what it
-- needs, and it starts on the first use from inside one, or as soon as :cd or a buffer enters one.
function M.standby()
  local group = vim.api.nvim_create_augroup("taskbay_standby", { clear = true })
  local function start(quiet)
    local root, problem = core.scope()
    if not root then
      if not quiet then core.notify(core.fit(problem), vim.log.levels.WARN) end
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
  for _, map in ipairs(entry_maps()) do
    vim.keymap.set("n", map[1], function() if start() then map[2]() end end, { desc = map[3] })
  end
  -- Each stand-in replays itself once setup has defined the real command.
  for name, command in pairs(commands()) do
    vim.api.nvim_create_user_command(name, function(opts)
      if not start() then return end
      assert((command[2].nargs or opts.args == "") and (command[2].nargs ~= "?" or #opts.fargs <= 1),
        "Trailing characters: " .. opts.args)
      command[1](opts)
    end, { nargs = "*", bang = command[2].bang, desc = "Taskbay (needs a Git repository)" })
  end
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
  M.tabs() -- the main tab is Taskbay's from the start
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
    -- Stopping needs a running (or starting) agent in the current task tab.
    { keys.stop, agents.stop, "Stop the Task's Agent", "stop", "n" },
    -- Sending context needs a live agent anywhere (a task's or a standalone terminal).
    { keys.send, function() agents.send(false) end, "Send File to the Agent", "agent", "n" },
    { keys.send, function() agents.send(true) end, "Send Selection to the Agent", "agent", "x" },
  }
  local function refresh_dynamic_maps()
    local state = { task = task_selected(), agent = agents.available(), stop = agents.stoppable() }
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
  local maps = vim.list_extend(entry_maps(), {
    { keys.toggle, function()
      vim.cmd.stopinsert()
      agents.toggle()
    end, "Hide / Show the Agent", { "n", "t" } },
    { keys.quit, core.quit, "Stop Agents and Quit" },
  })
  for _, map in ipairs(maps) do
    vim.keymap.set(map[4] or "n", map[1], map[2], { desc = map[3] })
  end
  -- setup() can run again (a second require("taskbay").setup()); keep a single poll.
  if switch_timer then switch_timer:close() end
  switch_timer = assert(vim.uv.new_timer())
  switch_timer:start(500, 2000, vim.schedule_wrap(function()
    local ok, err = pcall(refresh_dynamic_maps)
    -- Report a failing poll once, not every two seconds.
    if not ok and tostring(err) ~= switch_error then
      core.notify(tostring(err), vim.log.levels.ERROR)
    end
    switch_error = not ok and tostring(err) or nil
  end))
  for name, command in pairs(commands()) do vim.api.nvim_create_user_command(name, command[1], command[2]) end
  vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("taskbay_ui", { clear = true }),
    pattern = "TaskbayChanged",
    callback = function()
      draw()
      refresh_dynamic_maps()
    end,
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "TabEnter" }, {
    group = vim.api.nvim_create_augroup("taskbay_maps", { clear = true }),
    callback = function() vim.schedule(refresh_dynamic_maps) end,
  })
end

return M
