local M = { workspaces = {}, jobs = {} }
local tasks = require("taskbay.store")
local uv = vim.uv
local token = vim.fn.sha256(tostring(uv.hrtime()) .. ":" .. vim.fn.getpid()):sub(1, 24)
local initialized = false
local loaded = false
local opening = false
-- Whether the window focus last left was a float (the panel, a picker, a prompt).
local left_float = false

local function floating(win) return vim.api.nvim_win_get_config(win).relative ~= "" end
M.floating = floating
local function tcd(path) vim.api.nvim_cmd({ cmd = "tcd", args = { path }, magic = { file = false, bar = false } }, {}) end -- a literal path
local function notify(message, level) vim.notify(message, level or vim.log.levels.ERROR, { title = "Taskbay" }) end
M.notify = notify
-- LazyVim caches the root of each buffer: a new task tab or a moved worktree makes it stale.
local function forget_roots()
  if _G.LazyVim and type(LazyVim.root) == "table" then LazyVim.root.cache = {} end
end

-- The buffer named path (literally, without bufnr()'s file-pattern matching), or -1.
function M.find_buffer(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf) == path then return buf end
  end
  return -1
end

-- Name buf after path (a literal path) without making its old name the alternate file.
function M.rename_buffer(buf, path)
  local existing = M.find_buffer(path)
  if existing >= 0 and existing ~= buf and not vim.api.nvim_buf_is_loaded(existing) then
    vim.api.nvim_buf_delete(existing, { force = true })
  end
  vim.api.nvim_buf_call(buf, function() vim.cmd("silent keepalt file " .. vim.fn.fnameescape(path)) end)
end

-- A task's short reference: "repo/3" for a local task, "repo#3" for an issue; short drops the
-- repository's owner ("owner/repo#3" reads "repo#3").
function M.ref(workspace, short)
  local repo = short and vim.fs.basename(workspace.repo) or workspace.repo
  return repo .. (workspace.source == "local" and "/" or "#") .. workspace.number
end

local scoped_explorers = setmetatable({}, { __mode = "k" })
local function explorers(current_only)
  if not (_G.Snacks and Snacks.picker and Snacks.picker.get) then return {} end
  return Snacks.picker.get({ source = "explorer", tab = current_only })
end

-- Snacks' explorer updates its cwd on every DirChanged without checking whether the change happened
-- on its own tab or during a tab switch: switching to a task tab hijacks the main tab's explorer to
-- the worktree, and switching back runs find() twice (DirChanged + TabEnter), duplicating every row.
local function scope_explorers()
  for _, picker in ipairs(explorers(false)) do
    local augroup = picker.list and picker.list.win and picker.list.win.augroup
    if augroup and not scoped_explorers[picker] then
      scoped_explorers[picker] = true
      vim.api.nvim_clear_autocmds({ group = augroup, event = { "DirChanged", "TabEnter" } })
      vim.api.nvim_create_autocmd("DirChanged", {
        group = augroup,
        callback = function(event)
          if picker.closed or vim.v.event.changed_window or not picker:on_current_tab() then return end
          local dir = M.real(event.file)
          local workspace = M.current()
          if workspace and not M.inside(dir, workspace.path) then return end
          if not workspace and vim.api.nvim_get_current_tabpage() == M.main_tab() then dir = M.home(dir) end
          picker:set_cwd(dir)
          picker:find()
        end,
      })
      vim.api.nvim_create_autocmd("TabEnter", {
        group = augroup,
        callback = function()
          if not picker.closed and picker:on_current_tab() then require("snacks.explorer.actions").update(picker) end
        end,
      })
      -- Overlapping find() calls (e.g. TabEnter + WinEnter/BufEnter follow_file) append into the
      -- same finder.items table in Snacks, duplicating every row: serialize while a find runs.
      local find, pending = picker.find, nil
      picker.find = function(self, opts)
        if self.finder.task:running() then
          pending = opts or {}
          return
        end
        find(self, opts)
        if self.finder.task:running() then
          self.finder.task:on("done", vim.schedule_wrap(function()
            local next_opts = pending
            pending = nil
            if next_opts and not self.closed then self:find(next_opts) end
          end))
        end
      end
    end
  end
end

-- Keep the current tab's directory and open Snacks explorer(s) scoped to its branch: a task tab
-- stays in its worktree, and the main tab never shows a task's worktree.
local function sync_tab()
  scope_explorers()
  local workspace = M.current()
  local main = not workspace and vim.api.nvim_get_current_tabpage() == M.main_tab()
  if main then
    local cwd = uv.fs_realpath(vim.fn.getcwd())
    local home = cwd and M.home(cwd)
    if home and home ~= cwd then tcd(home) end
  end
  for _, picker in ipairs(explorers(true)) do
    local cwd, target = picker:cwd(), nil
    if workspace then
      if not uv.fs_stat(cwd) or not M.inside(cwd, workspace.path) then target = workspace.path end
    elseif main and uv.fs_stat(cwd) then
      local home = M.home(cwd)
      if home ~= M.real(cwd) then target = home end
    end
    if target then
      picker:set_cwd(target)
      require("snacks.explorer.tree"):refresh(target)
    end
  end
end

-- Keys taskbay maps (setup) and names in its hints; settings.keys overrides any of them.
local default_keys = {
  panel = "<leader>aw",
  new = "<leader>an",
  agent = "<leader>ap",
  toggle = "<F6>",
  quit = "<leader>aq",
  stop = "<leader>ax",
  remote = "<leader>aG",
  task = "<leader>av",
  send = "<leader>as",
  revise = "<leader>ae",
  publish = "<leader>aP",
}

function M.settings()
  local user = vim.g.taskbay == nil and {} or vim.g.taskbay
  assert(type(user) == "table", "vim.g.taskbay must be a table")
  local settings = vim.tbl_extend("force", {
    max_agents = 3,
    remote = "github", -- the issue tracker driver: taskbay/remotes/<remote>.lua
    remote_enabled = false,
    finish_mode = "ask", -- "local", "pr", or "ask" (PR only when remote_enabled and a GitHub remote exist)
    finish_check = nil, -- a shell command that must pass in the worktree before a task is merged or pushed
    worktree_setup = nil, -- a shell command run once in each new worktree, before its agent starts
    agent = "pi", -- the coding agent driver: taskbay/agents/<agent>.lua
    startup_agent = false, -- true: at startup in a Git repository, the main tab shows its agent
    state_dir = vim.fn.stdpath("state") .. "/taskbay",
  }, user)
  assert(type(settings.keys == nil and {} or settings.keys) == "table", "taskbay.keys must be a table")
  settings.keys = vim.tbl_extend("force", default_keys, settings.keys or {})
  for name in pairs(default_keys) do
    assert(type(settings.keys[name]) == "string" and settings.keys[name] ~= "",
      "taskbay.keys." .. name .. " must be a non-empty key string")
  end
  assert(
    type(settings.max_agents) == "number" and settings.max_agents >= 1 and settings.max_agents % 1 == 0,
    "taskbay.max_agents must be a positive integer"
  )
  assert(type(settings.remote_enabled) == "boolean", "taskbay.remote_enabled must be a boolean")
  assert(
    settings.finish_mode == "local" or settings.finish_mode == "pr" or settings.finish_mode == "ask",
    "taskbay.finish_mode must be 'local', 'pr', or 'ask'"
  )
  assert(type(settings.startup_agent) == "boolean", "taskbay.startup_agent must be a boolean")
  for _, name in ipairs({ "finish_check", "worktree_setup" }) do
    assert(settings[name] == nil or (type(settings[name]) == "string" and vim.trim(settings[name]) ~= ""),
      "taskbay." .. name .. " must be a shell command")
  end
  assert(type(settings.state_dir) == "string" and vim.trim(settings.state_dir) ~= ""
    and vim.trim(settings.state_dir) ~= "/", "taskbay.state_dir must be a non-empty directory path")
  return settings
end

-- The configured issue tracker driver (GitHub by default).
function M.remote() return tasks.remote(M.settings().remote) end

-- Tracker commands stay available everywhere but explain themselves when the
-- integration is off: one actionable hint instead of a deep assert.
function M.require_remote()
  if M.settings().remote_enabled then return true end
  notify("The " .. M.remote().title .. " integration is disabled; press " .. M.key("remote")
    .. " to enable it (or :TaskbayRemote / :TaskbayImport!)", vim.log.levels.WARN)
  return false
end

-- A configured key as hints show it: "<leader>aw" with a Space leader reads "Space a w".
function M.key(name)
  local lhs, words = M.settings().keys[name], {}
  while lhs ~= "" do
    local special = lhs:match("^<([^>]+)>")
    if special then
      local leader = (vim.g.mapleader or "\\") == " " and "Space" or (vim.g.mapleader or "\\")
      words[#words + 1] = special:lower() == "leader" and leader or special
      lhs = lhs:sub(#special + 3)
    else
      words[#words + 1] = vim.fn.strcharpart(lhs, 0, 1)
      lhs = lhs:sub(#words[#words] + 1)
    end
  end
  return table.concat(words, " ")
end

-- The configured coding agent driver (pi by default).
---@return taskbay.AgentDriver
function M.agent()
  local name = M.settings().agent
  assert(type(name) == "string" and name:match("^[%w_]+$"), "Unknown agent: " .. tostring(name))
  local ok, driver = pcall(require, "taskbay.agents." .. name)
  assert(ok and type(driver) == "table", "Unknown agent: " .. name)
  return driver
end

function M.clean(text) return (tostring(text or ""):gsub("[%z\1-\31\127]", " ")) end

-- Resume a task coroutine; errors surface as a notification instead of crashing.
local function resume(thread, ...)
  local ok, err = coroutine.resume(thread, ...)
  -- Without the "…/lua/taskbay/x.lua:12: " position assert and error put in front.
  if not ok then notify((tostring(err):gsub("^[^\n]-/lua/taskbay/[%w_/]+%.lua:%d+: ", ""))) end
end

function M.task(fn)
  local thread = coroutine.create(fn)
  resume(thread)
  return thread
end

-- Runs fn while busy[key] is set; a second call meanwhile raises message instead.
function M.serial(busy, key, message, fn)
  assert(not busy[key], message)
  busy[key] = true
  local ok, result = pcall(fn)
  busy[key] = nil
  if not ok then error(result, 0) end
  return result
end

function M.sleep(ms)
  local thread = coroutine.running()
  -- Through resume(), so an error raised after the wait is shown like any other task error.
  vim.defer_fn(function() resume(thread) end, ms)
  coroutine.yield()
end

-- Polls done() every 50 ms, at most tries (default 600) times; true once it holds.
local function wait_until(done, tries)
  for _ = 1, tries or 600 do
    if done() then return true end
    M.sleep(50)
  end
  return done()
end

-- timeout (ms, default 30 s) kills a hung command; commands that change repositories get longer:
-- a pre-commit hook or a large checkout killed half-way leaves locks and partial state behind.
M.long = 600000
function M.run(argv, cwd, optional, stdin, timeout)
  local thread = coroutine.running()
  assert(thread, "Taskbay commands must run inside task()")
  vim.system(argv, { cwd = cwd, timeout = timeout or 30000, stdin = stdin }, function(result)
    vim.schedule(function() resume(thread, result) end)
  end)
  local result = coroutine.yield()
  if result.code ~= 0 and not optional then
    error(("%s failed (%d): %s"):format(argv[1], result.code, vim.trim(result.stderr or result.stdout or "")), 0)
  end
  return result
end

-- A multi-line prompt: its first line is the title; with snacks the rest shows above the choices.
function M.choose(items, prompt)
  local thread = coroutine.running()
  local lines = vim.split(vim.trim(prompt), "\n")
  local details = vim.tbl_filter(function(line) return line ~= "" end, vim.list_slice(lines, 2))
  local opts = { prompt = prompt }
  if #details > 0 then
    local min_width = math.min(60, math.max(20, vim.o.columns - 4))
    local inner = math.max(20, math.max(math.floor(vim.o.columns * 0.6), min_width) - 2)
    local preview_height = 0
    for _, line in ipairs(details) do
      preview_height = preview_height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / inner))
    end
    preview_height = math.min(preview_height, math.max(1, vim.o.lines - #items - 9))
    opts = {
      prompt = lines[1],
      snacks = {
        preview = function(ctx) ctx.preview:set_lines(details) return true end,
        win = {
          preview = {
            wo = { number = false, relativenumber = false, signcolumn = "no", wrap = true, linebreak = true },
          },
        },
        layout = {
          layout = {
            box = "vertical",
            backdrop = false,
            width = 0.6,
            min_width = min_width,
            height = preview_height + #items + 5,
            border = "rounded",
            title = "{title}",
            title_pos = "center",
            { win = "preview", height = preview_height, border = "bottom" },
            { win = "input", height = 1, border = "bottom" },
            { win = "list" },
          },
        },
      },
    }
  end
  vim.ui.select(items, opts, function(choice)
    vim.schedule(function() resume(thread, choice) end)
  end)
  return coroutine.yield()
end

function M.input(prompt, default)
  local thread = coroutine.running()
  vim.ui.input({ prompt = prompt, default = default }, function(value)
    vim.schedule(function() resume(thread, value) end)
  end)
  return coroutine.yield()
end

local function git_with(timeout)
  return function(root, ...)
    return M.run(vim.list_extend({ "git", "--no-pager" }, { ... }), root, false, nil, timeout).stdout
  end
end
local git, git_long = git_with(), git_with(M.long)
M.git = git

-- Runs a shell command from the settings in the task's worktree, with the main checkout in
-- $TASKBAY_ROOT. Returns nil when it passes, else why it failed and the last lines of its output.
local function shell(command, workspace)
  local root = M.main_checkout(workspace.common) or workspace.task_root or ""
  local result = M.run({ "env", "TASKBAY_ROOT=" .. root, "sh", "-c", "exec 2>&1\n" .. command },
    workspace.path, true, nil, M.long)
  if result.code == 0 then return nil end
  local lines = vim.split(vim.trim((result.stdout:gsub("\27%[[%d;?]*%a", ""))), "\r?\n")
  local tail = vim.tbl_map(M.clean, vim.list_slice(lines, math.max(1, #lines - 14)))
  local reason = result.code == 124 and "timed out" or ("exit code " .. result.code)
  return reason, table.concat(tail, "\n")
end

function M.real(path)
  local canonical, err = uv.fs_realpath(path)
  if canonical then return canonical end
  assert(not uv.fs_lstat(path), "Cannot resolve path " .. path .. ": " .. tostring(err))
  local parent = vim.fs.dirname(path)
  assert(parent and parent ~= path, "Cannot resolve path: " .. path)
  return vim.fs.joinpath(M.real(parent), vim.fs.basename(path))
end

function M.inside(path, root)
  path, root = M.real(path), M.real(root)
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

-- Whether the name (as given, not resolved) is root or below it.
local function under(name, root) return name == root or name:sub(1, #root + 1) == root .. "/" end

-- The file buffers (buftype "") named under root, loaded or not.
local function file_buffers(root)
  return vim.tbl_filter(function(buf)
    return vim.bo[buf].buftype == "" and under(vim.api.nvim_buf_get_name(buf), root)
  end, vim.api.nvim_list_bufs())
end

function M.current() return M.workspaces[vim.t.taskbay_workspace or ""] end

-- The workspaces of a task (one per repository it was started in).
function M.workspaces_of(target)
  local id = tasks.identity(target)
  return vim.tbl_filter(function(w) return tasks.identity(w) == id end, vim.tbl_values(M.workspaces))
end

-- The tabs showing a workspace.
local function tabs_of(workspace)
  return vim.tbl_filter(function(tab) return vim.t[tab].taskbay_workspace == workspace.id end,
    vim.api.nvim_list_tabpages())
end

-- The common Git directory of the repository holding path; nil outside Git.
function M.common(path)
  local git_path = vim.fs.find(".git", { upward = true, path = path, limit = 1 })[1]
  if not git_path then return nil end
  if (uv.fs_stat(git_path) or {}).type == "file" then -- a linked worktree's .git points at the main checkout
    local gitdir = (vim.fn.readfile(git_path, "", 1)[1] or ""):gsub("^gitdir:%s*", ""):gsub("%s+$", "")
    -- Relative (worktree.useRelativePaths) from the .git file's own directory.
    if gitdir:sub(1, 1) ~= "/" then gitdir = vim.fs.dirname(git_path) .. "/" .. gitdir end
    return M.real(gitdir:match("^(.*)/worktrees/[^/]+") or gitdir)
  end
  return M.real(git_path)
end

-- The main checkout of a common Git directory (its primary worktree, where no task runs); nil for a
-- bare repository or outside Git.
function M.main_checkout(common)
  return common and vim.fs.basename(common) == ".git" and vim.fs.dirname(common) or nil
end

-- Where an agent outside task tabs works for root: the main checkout instead of a task's worktree,
-- else root itself (the main checkout, or a worktree of the user's own).
function M.home(root)
  for _, workspace in pairs(M.workspaces) do
    local ok, inside = pcall(M.inside, root, workspace.path)
    if ok and inside then return M.main_checkout(workspace.common) or root end
  end
  return root
end

-- The branch checked out in dir (its short commit when detached); nil outside Git. The tabline asks
-- often, so the main checkout's HEAD file answers without starting Git. Otherwise (detached, a linked
-- worktree, or a reftable repository, whose HEAD names ".invalid") Git does, kept two seconds.
local branches = {}
-- Git's trimmed output in dir, waited for: for redraws and checks outside task(). nil when it fails;
-- raises when git cannot run at all.
local function git_now(dir, ...)
  local result = vim.system({ "git", "-C", dir, ... }, { text = true }):wait()
  return result.code == 0 and vim.trim(result.stdout) or nil
end
function M.branch(dir)
  local head = io.open(dir .. "/.git/HEAD")
  if head then
    local name = (head:read("*l") or ""):match("^ref: refs/heads/(.+)$")
    head:close()
    if name and name ~= ".invalid" then return name end
  end
  local cached = branches[dir]
  if cached and uv.now() - cached.at < 2000 then return cached.name end
  local name = git_now(dir, "symbolic-ref", "--short", "-q", "HEAD") or git_now(dir, "rev-parse", "--short", "HEAD")
  branches[dir] = { name = name, at = uv.now() }
  return name
end

-- The main tab: the first tab that is no task's. Its agent is the standalone one, in the main checkout.
function M.main_tab()
  return vim.iter(vim.api.nvim_list_tabpages()):find(function(tab) return not vim.t[tab].taskbay_workspace end)
end

-- Task tabs never stand alone: with the main tab closed, a new one opens first, in the main checkout
-- of the current task's repository, and the current tab stays current. Not while Neovim exits.
local function restore_main_tab()
  if vim.v.exiting ~= vim.NIL or M.main_tab() then return end
  local workspace = M.current()
  local path = workspace and (M.main_checkout(workspace.common) or workspace.task_root) or vim.fn.getcwd(-1, -1)
  local back = vim.api.nvim_get_current_tabpage()
  scope_explorers()
  opening = true
  vim.cmd("0tabnew")
  tcd(path)
  vim.api.nvim_set_current_tabpage(back)
  opening = false
end

-- Close every tab of workspace, keeping a main tab so Neovim never closes its last tab.
local function close_tabs(workspace)
  local doomed = tabs_of(workspace)
  if #doomed == 0 then return end
  restore_main_tab() -- Neovim cannot close its last tab
  for _, tab in ipairs(doomed) do
    if vim.api.nvim_tabpage_is_valid(tab) then
      vim.api.nvim_cmd({ cmd = "tabclose", bang = true, range = { vim.api.nvim_tabpage_get_number(tab) } }, {})
    end
  end
end

-- Where the user works: the task tab's worktree, else LazyVim's root when LazyVim is
-- loaded, else the buffer's Git root, else the working directory (never a task worktree on the main tab).
function M.root()
  local workspace = M.current()
  if workspace then return workspace.path end
  local root = _G.LazyVim and LazyVim.root() or vim.fs.root(0, ".git") or vim.fn.getcwd()
  return vim.api.nvim_get_current_tabpage() == M.main_tab() and M.home(root) or root
end

-- text hard-wrapped to fit a notification: snacks.nvim draws them unwrapped and at most 40%
-- of the editor wide, so long lines would be cut off on small screens. Paths too long for a
-- line break after a "/".
function M.fit(text)
  local width = math.max(20, math.floor(vim.o.columns * 0.4) - 2)
  local out = {}
  for _, paragraph in ipairs(vim.split(text, "\n", { plain = true })) do
    local line = ""
    for word in paragraph:gmatch("%S+") do
      while vim.fn.strdisplaywidth(word) > width do
        if line ~= "" then out[#out + 1], line = line, "" end
        local head = vim.fn.strcharpart(word, 0, width)
        local slash = head:match(".*()/")
        if slash and slash > 1 then head = head:sub(1, slash) end
        out[#out + 1], word = head, word:sub(#head + 1)
      end
      if line == "" then
        line = word
      elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
        line = line .. " " .. word
      else
        out[#out + 1], line = line, word
      end
    end
    out[#out + 1] = line
  end
  return table.concat(out, "\n")
end

-- A Snacks picker layout: a list box (input over list) beside a preview whose footer names the keys.
function M.picker_layout(list_width, height, footer, preview_first)
  local list = { box = "vertical", width = list_width, border = true, title = "{title}",
    { win = "input", height = 1, border = "bottom" }, { win = "list", border = "none" } }
  local preview = { win = "preview", title = "{preview}", border = true, footer = footer, footer_pos = "center" }
  return { layout = { box = "horizontal", width = 0, height = height,
    preview_first and preview or list, preview_first and list or preview } }
end

-- Taskbay works in one unambiguous Git repository: the working tree around path (default:
-- M.root()) that is not nested inside another. Returns its root, or nil and a friendly
-- message saying what is missing and what to do about it.
function M.scope(path)
  if not path then
    local ok, root = pcall(M.root)
    path = ok and root or vim.fn.getcwd()
  end
  local function toplevel(dir)
    local top = git_now(dir, "rev-parse", "--show-toplevel")
    return top and M.real(top)
  end
  local function home(p) return vim.fn.fnamemodify(p, ":~") end
  local found, root = pcall(toplevel, path)
  if not found then return nil, "Taskbay requires Git.\nThe git command was not found on your PATH." end
  if not root then
    local here = {}
    for name in vim.fs.dir(path) do
      if uv.fs_stat(vim.fs.joinpath(path, name, ".git")) then here[#here + 1] = name end
    end
    table.sort(here)
    if #here > 1 then
      return nil, "Taskbay requires exactly one Git repository, but " .. home(path) .. " holds " .. #here
        .. " (" .. table.concat(vim.list_slice(here, 1, 4), ", ") .. (#here > 4 and ", …" or "") .. ").\n"
        .. ":cd into the one to work on."
    end
    local hint = #here == 0
        and (home(path) .. " is not inside one. :cd into a repository (or run git init) and try again.")
      or (home(path) .. " is not one, but " .. here[1] .. "/ is: :cd " .. here[1] .. " and try again.")
    return nil, "Taskbay requires an active Git repository.\n" .. hint
  end
  -- Git is only asked when a .git lies above: this runs at every startup.
  local above = vim.fs.dirname(root)
  local outer = vim.fs.root(above, ".git") and toplevel(above)
  if outer then
    return nil, "Taskbay requires exactly one Git repository, but " .. home(root) .. " is nested inside "
      .. home(outer) .. ".\nOpen Neovim in a repository that is not nested."
  end
  return root
end

function M.read(path) return table.concat(vim.fn.readfile(path), "\n") end
-- JSON null reads as nil: vim.NIL is truthy and would pass every "is it set" check.
function M.read_json(path) return vim.json.decode(M.read(path), { luanil = { object = true, array = true } }) end

-- Create path exclusively (a short-lived lock file) and return its descriptor, or nil and the error.
-- The holders of these locks never yield, so one older than a few seconds was left by a crash
-- and is replaced instead of blocking every later attempt.
function M.exclusive(path)
  local fd, err, name = uv.fs_open(path, "wx", 384)
  if fd or name ~= "EEXIST" then return fd, err end
  local stat = uv.fs_stat(path)
  if not stat or os.time() - stat.mtime.sec <= 10 then return nil, err end
  uv.fs_unlink(path)
  return uv.fs_open(path, "wx", 384)
end

local function directory(workspace) return M.settings().state_dir .. "/" .. workspace.id end
M.directory = directory

-- Writes data to a temporary file next to path and returns its name; a failed or short
-- write removes it and raises.
local function write_temporary(path, data)
  local temporary = path .. "." .. token .. ".tmp"
  local fd, err = uv.fs_open(temporary, "w", 384)
  assert(fd, err)
  local written, write_err = uv.fs_write(fd, data, 0)
  uv.fs_close(fd)
  if written ~= #data then
    uv.fs_unlink(temporary)
    error("Cannot write " .. path .. ": " .. tostring(write_err or "incomplete write"), 0)
  end
  return temporary
end

function M.write(path, data)
  vim.fn.mkdir(vim.fs.dirname(path), "p", "0o700")
  local temporary = write_temporary(path, data)
  local renamed, rename_err = uv.fs_rename(temporary, path)
  if not renamed then
    uv.fs_unlink(temporary)
    error(rename_err, 0)
  end
end

-- Optional fields are absent or of their one type; a wrong type would only fail later, mid-action.
local REQUIRED_FIELDS = {
  path = "string", common = "string", repo = "string", host = "string", title = "string", branch = "string",
  base_ref = "string", base_sha = "string", session = "string",
}
local OPTIONAL_FIELDS = {
  url = "string", session_file = "string", task_sha = "string", moved_from = "string",
  started = "boolean", finished = "boolean", restarts = "number", pr = "table", setup_pending = "boolean",
}
local function valid_workspace(name, data)
  if type(data) ~= "table" or data.version ~= 1 or data.id ~= name or not tasks.valid_id(data.number) then
    return false
  end
  for field, kind in pairs(REQUIRED_FIELDS) do
    if type(data[field]) ~= kind then return false end
  end
  for field, kind in pairs(OPTIONAL_FIELDS) do
    if data[field] ~= nil and type(data[field]) ~= kind then return false end
  end
  return data.source == nil
    or (type(data.source) == "string" and data.source ~= "local")
    or (data.source == "local" and type(data.task_root) == "string" and type(data.task_file) == "string")
end

-- A saved record as stored by any version: 0.2.2 and earlier saved the finish time.
---@return table?
local function stored(path)
  local ok, data = pcall(M.read_json, path)
  if not ok or type(data) ~= "table" then return nil end
  if type(data.finished) == "number" then data.finished = true end
  return data
end

-- What this editor last read from or wrote to each workspace.json. Another editor that ran the agent
-- may have changed the session fields since: a save, or a start, here takes those it did not change.
local SESSION_FIELDS = { "session", "session_file", "started", "restarts", "moved_from", "task_sha", "finished", "pr",
  "setup_pending" }
local known = {}
local function merge_disk(workspace)
  local disk = stored(directory(workspace) .. "/workspace.json")
  if not disk or not valid_workspace(workspace.id, disk) then return end
  local base = known[workspace.id] or {}
  for _, field in ipairs(SESSION_FIELDS) do
    if workspace[field] == base[field] and disk[field] ~= base[field] then workspace[field] = disk[field] end
  end
  known[workspace.id] = disk
end

function M.save(workspace)
  -- A coroutine still holding a deleted workspace must not bring its state back.
  if workspace.deleted then return end
  merge_disk(workspace)
  local data = { version = 1, id = workspace.id, number = workspace.number, source = workspace.source,
    task_root = workspace.task_root, task_file = workspace.task_file }
  for field in pairs(vim.tbl_extend("error", REQUIRED_FIELDS, OPTIONAL_FIELDS)) do data[field] = workspace[field] end
  M.write(directory(workspace) .. "/workspace.json", vim.json.encode(data))
  known[workspace.id] = vim.deepcopy(data) -- a fresh table of plain values: nothing else holds it
end

function M.load()
  if loaded then return end
  loaded = true
  local root = M.settings().state_dir
  if not uv.fs_stat(root) then return end
  for name, kind in vim.fs.dir(root) do
    if kind == "directory" and name:match("^[a-f0-9]+$") then
      local path = root .. "/" .. name .. "/workspace.json"
      if uv.fs_stat(path) then
        local data = stored(path)
        if data and valid_workspace(name, data) then
          known[name] = vim.deepcopy(data)
          data.title = M.clean(data.title) -- shown as one buffer line
          M.workspaces[name] = data
        else
          notify("Cannot restore workspace metadata: " .. path)
        end
      end
    end
  end
end

function M.worktrees(root)
  local entries, current = {}, nil
  for _, field in ipairs(vim.split(git(root, "worktree", "list", "--porcelain", "-z"), "\0", { plain = true })) do
    if field:sub(1, 9) == "worktree " then
      current = { path = M.real(field:sub(10)) }
      entries[#entries + 1] = current
    elseif current and field:sub(1, 7) == "branch " then
      current.branch = field:sub(8):gsub("^refs/heads/", "")
    elseif current and field:match("^locked") then
      current.locked = true
    end
  end
  return entries
end

M.repository = tasks.repository -- source defaults to "local"

function M.base(repo, ref)
  local result = M.run({ "git", "rev-parse", "--verify", "--end-of-options", ref .. "^{commit}" }, repo.root, true)
  if result.code ~= 0 then return nil end
  return vim.trim(result.stdout)
end

-- True when the current branch has no commits yet (a fresh git init).
function M.unborn(repo)
  return M.run({ "git", "rev-parse", "--verify", "--quiet", "HEAD" }, repo.root, true).code ~= 0
    and M.run({ "git", "symbolic-ref", "--quiet", "HEAD" }, repo.root, true).code == 0
end

local function branch_exists(root, branch)
  return M.run({ "git", "show-ref", "--verify", "--quiet", "refs/heads/" .. branch }, root, true).code == 0
end

-- The first unused "<stem>", "<stem>-2", ... worktree path in parent and its branch. The
-- current path/branch (a rename) and own_branch (a branch being adopted) count as free.
local function free_name(root, parent, target, common, current, own_branch)
  local stem = tasks.stem(target)
  parent = M.real(parent)
  for n = 1, 100 do
    local name = n == 1 and stem or (stem .. "-" .. n)
    local path, branch = parent .. "/" .. name, tasks.branch(target, name)
    local taken = false
    for _, other in pairs(M.workspaces) do
      if other.common == common and other ~= current and (other.path == path or other.branch == branch) then
        taken = true
      end
    end
    if not taken and (current and path == current.path or not uv.fs_lstat(path))
      and ((current and branch == current.branch) or branch == own_branch or not branch_exists(root, branch)) then
      return path, branch
    end
  end
  error("No free worktree name for " .. stem, 0)
end

-- Unique per conversation: pi reopens an existing session with the same id, and a workspace id
-- comes back when a deleted or finished task's number is used again.
local function session_name(workspace)
  return (workspace.source == "local" and "task-" or "issue-") .. workspace.id .. "-"
    .. vim.fn.sha256(token .. tostring(uv.hrtime())):sub(1, 8)
end

-- Number of changed paths in a worktree (a rename counts once), or nil and Git's error.
local function changed_count(path)
  -- Never take index.lock on background status refreshes: a concurrent git add/commit would fail.
  local argv = { "git", "--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all" }
  local result = M.run(argv, path, true)
  if result.code ~= 0 then return nil, M.clean(result.stderr) end
  local records = vim.split(result.stdout, "\0", { plain = true, trimempty = true })
  local count, i = 0, 1
  while i <= #records do
    count = count + 1
    i = i + (records[i]:sub(1, 2):find("[RC]") and 2 or 1)
  end
  return count
end

local function wipe_buffers(bufs)
  for _, buf in ipairs(bufs) do
    if vim.api.nvim_buf_is_valid(buf) then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  end
end

local function close_watcher(job)
  if job.watcher and not job.watcher:is_closing() then
    job.watcher:stop()
    job.watcher:close()
  end
end

local preparing = {}
-- Local task identities being prepared: their task file must not be deleted as a pending task.
local preparing_tasks = {}

local function create(repo, issue, ref, reuse, base_sha, target, id)
  local sha = base_sha or assert(M.base(repo, ref), "Base ref does not resolve to a commit: " .. ref)
  target.title = issue.title
  local path, branch, attached, owned
  for index, entry in ipairs(M.worktrees(repo.root)) do
    if entry.branch and tasks.owns_branch(target, entry.branch) then
      -- The main checkout (listed first) is never a task's worktree: finishing would commit its
      -- unrelated changes and merge into another task's branch.
      assert(index > 1, "The task's branch " .. entry.branch .. " is checked out in the main checkout "
        .. entry.path .. "; switch that checkout to another branch first")
      attached = entry
    end
  end
  if attached then
    assert(reuse, "Branch is already checked out at " .. attached.path)
    assert(not attached.locked, "Worktree is locked: " .. attached.path)
    path, branch = attached.path, attached.branch
  else
    local prefix = tasks.branch(target, "")
    for _, name in ipairs(vim.split(git(repo.root, "for-each-ref", "--format=%(refname:short)",
      "refs/heads/" .. prefix:gsub("/$", "")), "\n", { trimempty = true })) do
      if tasks.owns_branch(target, name) then owned = owned or name end
    end
    assert(not owned or reuse, "Branch already exists: " .. tostring(owned))
    path, branch = free_name(repo.root, tasks.worktrees_dir(repo), target, repo.common, nil, owned)
  end
  for _, existing in pairs(M.workspaces) do
    assert(
      existing.common ~= repo.common or (existing.branch ~= branch and existing.path ~= M.real(path)),
      "This branch/path belongs to a different issue repository; use a separate checkout"
    )
  end
  if not attached then
    if owned then
      if owned ~= branch then git(repo.root, "branch", "-m", owned, branch) end
      git_long(repo.root, "worktree", "add", path, branch)
    else
      git_long(repo.root, "worktree", "add", "-b", branch, path, sha)
    end
  end
  local workspace = {
    id = id,
    common = repo.common,
    repo = repo.repo,
    host = repo.host,
    number = issue.number,
    title = M.clean(issue.title),
    url = repo.source ~= "local" and issue.url or nil, -- a local task's "url" is its file's path
    source = repo.source,
    task_root = target.task_root,
    task_file = target.task_file,
    path = M.real(path),
    branch = branch,
    base_ref = ref,
    base_sha = sha,
    setup_pending = not attached and M.settings().worktree_setup ~= nil or nil,
  }
  workspace.session = session_name(workspace)
  M.save(workspace)
  M.workspaces[id] = workspace
  return workspace
end

function M.prepare(repo, issue, ref, reuse, base_sha)
  M.load()
  tasks.enabled(repo)
  assert(tasks.valid_id(issue.number), "Invalid issue number")
  local target = {
    source = repo.source, host = repo.host, repo = repo.repo, number = issue.number,
    task_root = repo.task_root or (repo.source == "local" and repo.root or nil),
    task_file = issue.task_file,
  }
  if repo.source == "local" then
    local current = tasks.get(target)
    target.task_file = current.task_file
    issue = vim.tbl_extend("force", issue, current)
  end
  local key = repo.source == "local" and tasks.identity(target)
    or (repo.host .. "/" .. repo.repo .. "\0" .. issue.number)
  local id = vim.fn.sha256(repo.common .. "\0" .. key):sub(1, 24)
  -- A second start of the same task while the first still creates its worktree waits for it,
  -- instead of picking the next free name and leaking a duplicate worktree and branch.
  wait_until(function() return not preparing[id] end)
  assert(not preparing[id], tasks.label(target) .. " is still being prepared; try again")
  if M.workspaces[id] then
    M.validate(M.workspaces[id])
    return M.workspaces[id]
  end
  preparing[id], preparing_tasks[key] = true, true
  local ok, result = pcall(create, repo, issue, ref, reuse, base_sha, target, id)
  preparing[id], preparing_tasks[key] = nil, nil
  if not ok then error(result, 0) end
  return result
end

function M.validate(workspace)
  assert(uv.fs_stat(workspace.path), "Worktree is missing: " .. workspace.path)
  local common = M.real(vim.trim(git(workspace.path, "rev-parse", "--path-format=absolute", "--git-common-dir")))
  assert(common == workspace.common, "Worktree now belongs to another repository")
  local branch = vim.trim(git(workspace.path, "branch", "--show-current"))
  assert(branch == workspace.branch, "Worktree branch changed; expected " .. workspace.branch .. ", found " .. branch)
  local found = false
  for _, entry in ipairs(M.worktrees(workspace.path)) do
    if entry.path == workspace.path then
      assert(not entry.locked, "Worktree is locked: " .. workspace.path)
      found = true
    end
  end
  assert(found, "Path is no longer a registered worktree")
end

-- An augroup for buf's own autocommands, removed when buf is wiped out.
function M.buffer_group(name, buf)
  local group = vim.api.nvim_create_augroup(name .. buf, { clear = true })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group, buffer = buf, once = true, callback = function() vim.api.nvim_del_augroup_by_id(group) end,
  })
  return group
end

-- Show a buffer-scoped winbar while buf is displayed; restores the window's inherited
-- winbar as soon as another buffer takes over the window.
function M.winbar(buf, text)
  -- Plain text: a "%" (say in a repository's directory name) must not start a statusline item.
  -- Too narrow, it is cut at the end: the left part names the buffer.
  text = text:gsub("%%", "%%%%") .. "%<"
  local group = M.buffer_group("taskbay_winbar_", buf)
  vim.wo.winbar = text
  vim.api.nvim_create_autocmd("BufWinEnter", { group = group, buffer = buf, callback = function() vim.wo.winbar = text end })
  vim.api.nvim_create_autocmd("BufWinLeave", { group = group, buffer = buf, callback = function() vim.opt_local.winbar = nil end })
end

-- A window of tab (default: the current one), other than except, for files: not a float, terminal,
-- quickfix list, explorer sidebar or preview; the task tab's placeholder (snacks_main) and task/fields
-- buffers (acwrite) count.
local function codeable(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local bt = vim.bo[buf].buftype
  return not floating(win) and not vim.wo[win].winfixbuf and not vim.wo[win].previewwindow
    and (bt == "" or bt == "acwrite" or vim.b[buf].snacks_main)
end

function M.open(workspace)
  local tab = tabs_of(workspace)[1]
  if tab then
    opening = true
    vim.api.nvim_set_current_tabpage(tab)
    opening = false
    -- The code window last used there, else the first one.
    local win = vim.api.nvim_tabpage_get_win(tab)
    win = codeable(win) and win or vim.iter(vim.api.nvim_tabpage_list_wins(tab)):find(codeable)
    if win then vim.api.nvim_set_current_win(win) end
    return
  end
  assert(uv.fs_stat(workspace.path), "Worktree is missing: " .. workspace.path)
  scope_explorers()
  vim.cmd("$tabnew") -- task tabs keep the order they were opened in
  vim.t.taskbay_workspace = workspace.id
  require("taskbay.ui").tabs()
  tcd(workspace.path)
  forget_roots()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  -- Pickers and explorers (Snacks) open files here rather than over the agent terminal.
  vim.b[buf].snacks_main = true
  local lines = { "# " .. M.ref(workspace) .. ": " .. workspace.title, "" }
  if workspace.url and workspace.url ~= "" then
    lines[#lines + 1] = workspace.url
    lines[#lines + 1] = ""
  end
  local function hint(key, text) return ("%-12s %s"):format(M.key(key), text) end
  vim.list_extend(lines, {
    hint("panel", "Tasks"),
    hint("agent", "Agent (" .. M.key("toggle") .. " hides, Ctrl-\\ Ctrl-n leaves its input)"),
    hint("task", "Task text (" .. M.key("revise") .. " revises)"),
    hint("send", "Send file / selection"),
    "",
    "Worktree: " .. vim.fn.fnamemodify(workspace.path, ":~"),
    "Branch:   " .. workspace.branch .. " (from " .. workspace.base_ref
      .. (workspace.base_sha and (" " .. workspace.base_sha:sub(1, 7)) or "") .. ")",
  })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.wo.wrap = false -- beside the agent the window is narrow
end

local function alive(pid)
  if type(pid) ~= "number" or pid <= 0 then return false end
  local result, err = uv.kill(pid, 0)
  return result ~= nil or not tostring(err):find("ESRCH", 1, true)
end

-- The owner.json at path, or nil when it is missing or unreadable.
local function owner_of(path)
  local ok, owner = pcall(M.read_json, path)
  return ok and type(owner) == "table" and owner or nil
end

-- An owner.json nobody can still be using: its editor and agent have exited, or it cannot be read
-- and is older than a few seconds (a live editor writes it in one step, so only a crash leaves it so).
local function abandoned(path)
  local owner = owner_of(path)
  if owner then
    return type(owner.pid) == "number" and not alive(owner.pid) and (not owner.job_pid or not alive(owner.job_pid))
  end
  local stat = uv.fs_stat(path)
  return stat ~= nil and os.time() - stat.mtime.sec > 5
end

function M.lock(workspace, run)
  local path = directory(workspace) .. "/owner.json"
  vim.fn.mkdir(directory(workspace), "p", "0o700")
  -- The lock appears with its content in one step: written to a temporary file, then linked into
  -- place. The link fails when owner.json exists, like an exclusive create.
  local function acquire()
    local temporary = write_temporary(path, vim.json.encode({ token = token, run = run, pid = vim.fn.getpid() }))
    local linked = uv.fs_link(temporary, path)
    uv.fs_unlink(temporary)
    return linked ~= nil
  end
  if acquire() then return end
  assert(abandoned(path), "Workspace is owned by another editor (or has an unknown owner): " .. path)
  assert(
    M.choose(
      { "Cancel", "Recover abandoned lock" },
      "The recorded editor and agent have exited, or the lock is unreadable. Recover " .. tasks.label(workspace) .. "?"
    ) == "Recover abandoned lock",
    "Ownership recovery cancelled"
  )
  local recovery_path = path .. ".recovery"
  local guard =
    assert(M.exclusive(recovery_path), "Another editor is recovering this workspace: " .. recovery_path)
  local recovered, recover_error = pcall(function()
    assert(abandoned(path), "Workspace owner changed during recovery; inspect before retrying")
    assert(uv.fs_unlink(path))
    assert(acquire(), "Another editor took the workspace during recovery: " .. path)
  end)
  uv.fs_close(guard)
  local unlinked, unlink_error = uv.fs_unlink(recovery_path)
  assert(recovered, recover_error)
  assert(unlinked, unlink_error)
end

function M.unlock(workspace)
  local path = directory(workspace) .. "/owner.json"
  local owner = owner_of(path)
  if owner and owner.token == token then assert(uv.fs_unlink(path)) end
end

function M.changed()
  vim.api.nvim_exec_autocmds("User", { pattern = "TaskbayChanged", modeline = false })
  vim.cmd.redrawstatus()
  vim.cmd.redrawtabline()
end

function M.accept_status(workspace, job, data)
  if
    M.jobs[workspace.id] ~= job
    or job.exited
    or type(data) ~= "table"
    or data.version ~= 1
    or data.run ~= job.run
    or type(data.sequence) ~= "number"
    or data.sequence <= (job.sequence or 0)
    -- An infinite or fractional sequence would make every later snapshot look old.
    or data.sequence % 1 ~= 0 or data.sequence >= 2 ^ 53
  then
    return false
  end
  if not vim.tbl_contains({ "starting", "idle", "working", "waiting", "exited" }, data.activity) then return false end
  -- Only "starting" (pi asking whether to trust the worktree, before any session) comes without a session.
  if type(data.cwd) ~= "string" or type(data.session) ~= (data.activity == "starting" and "nil" or "string") then
    return false
  end
  -- In the worktree (also through a symlink): the reported session is the task's. Elsewhere (pi's
  -- /resume opened another directory's session) only the activity counts; the task keeps its session.
  local own = data.cwd == workspace.path or (pcall(M.real, data.cwd) and M.real(data.cwd) == workspace.path)
  if not own and not job.foreign_session then
    job.foreign_session = true
    notify(tasks.label(workspace) .. "'s agent switched to a session outside its worktree; resuming the task "
      .. "returns to the task's own conversation", vim.log.levels.WARN)
  end
  if own then job.foreign_session = nil end
  local settled = job.activity ~= "idle" and data.activity == "idle"
  local needs_input = job.activity ~= "waiting" and data.activity == "waiting" and M.current() ~= workspace
  local outcome = type(data.outcome) == "string" and data.outcome or nil
  -- A stop in progress stays "stopping" until the agent exits.
  job.sequence, job.activity, job.outcome = data.sequence, job.stop_requested and "stopping" or data.activity, outcome
  -- Snapshots can coalesce; a settle outcome also proves a turn ran.
  if data.activity == "working" or (outcome and outcome ~= "unknown") then job.worked = true end
  if settled then job.settled_at = uv.hrtime() end
  job.model = type(data.model) == "string" and M.clean(data.model) or nil
  local session_file = type(data.session_file) == "string" and data.session_file or nil
  if own and data.session then job.session_seen = true end
  if own and data.session and (workspace.session ~= data.session or workspace.session_file ~= session_file) then
    workspace.session, workspace.session_file = data.session, session_file
    M.save(workspace)
  end
  M.changed()
  if needs_input then notify(tasks.label(workspace) .. " is waiting for your input", vim.log.levels.WARN) end
  if settled then M.task(function() M.refresh(workspace) end) end
  return true
end

-- Agent terminals (a task's, or the standalone one) carry b:taskbay_agent; a window showing one
-- remembers it in w:taskbay_agent. The guard in setup() keeps them apart from code:
--   * a file opened over an agent window (any explorer, picker or :edit) moves to a code window;
--   * an agent shows in one window at a time, and a tab shows at most one agent.
local function is_agent(buf) return vim.api.nvim_buf_is_valid(buf) and vim.b[buf].taskbay_agent == true end

local function code_window(tab, except)
  return vim.iter(vim.api.nvim_tabpage_list_wins(tab or 0)):find(function(win) return win ~= except and codeable(win) end)
end

-- Enter a window for code: the current one if codeable, else another, else a new split.
function M.code_window()
  if not codeable(0) then
    local win = code_window()
    if win then vim.api.nvim_set_current_win(win) else vim.cmd("topleft vnew") end
    vim.cmd.stopinsert()
  end
end

-- Take an agent out of win: close it, or give the last window of its tab an empty buffer.
function M.hide(win)
  vim.w[win].taskbay_agent = nil
  local normal = vim.tbl_filter(function(w) return not floating(w) end,
    vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)))
  if #normal <= 1 then
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
  else
    vim.api.nvim_win_close(win, false)
  end
end

local function guard(win)
  if not vim.api.nvim_win_is_valid(win) or floating(win) then return end
  local buf, previous = vim.api.nvim_win_get_buf(win), vim.w[win].taskbay_agent
  local tab = vim.api.nvim_win_get_tabpage(win)
  if not is_agent(buf) then
    vim.w[win].taskbay_agent = nil
    if not (previous and is_agent(previous)) then return end
    -- Something else landed on the agent: put the agent back and show the buffer beside it.
    local focused = vim.api.nvim_get_current_win() == win
    -- A code window that cannot take it (its buffer cannot be abandoned) leaves a new split.
    -- A window already showing the buffer, else the one focused before the agent, else any code window.
    local previous_win = focused and vim.fn.win_getid(vim.fn.winnr("#")) or 0
    local target = vim.iter(vim.fn.win_findbuf(buf)):find(function(other)
      return other ~= win and vim.api.nvim_win_get_tabpage(other) == tab and not floating(other)
    end) or (previous_win ~= 0 and previous_win ~= win and codeable(previous_win) and previous_win)
      or code_window(tab, win)
    if not (target and pcall(vim.api.nvim_win_set_buf, target, buf)) then
      target = vim.api.nvim_open_win(buf, false, { split = "left", win = win })
    end
    vim.api.nvim_win_set_buf(win, previous)
    vim.w[win].taskbay_agent = previous
    if focused then
      vim.api.nvim_set_current_win(target)
      vim.cmd.stopinsert()
    end
    return
  end
  vim.w[win].taskbay_agent = buf
  for _, other in ipairs(vim.api.nvim_list_wins()) do
    local shown = vim.api.nvim_win_get_buf(other)
    if other ~= win and not floating(other) and is_agent(shown)
      and (shown == buf or vim.api.nvim_win_get_tabpage(other) == tab) then
      pcall(M.hide, other) -- not from the command-line window, say; the next change retries
    end
  end
end

function M.show(workspace)
  local job = M.jobs[workspace.id]
  if not job or not vim.api.nvim_buf_is_valid(job.buf) then return end
  vim.b[job.buf].taskbay_agent = true
  M.open(workspace)
  local win = vim.fn.bufwinid(job.buf)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd("botright vsplit")
    vim.api.nvim_win_set_buf(0, job.buf)
    vim.api.nvim_win_set_width(0, math.max(30, math.floor(vim.o.columns * 0.4)))
    vim.wo.number, vim.wo.relativenumber, vim.wo.signcolumn = false, false, "no"
  end
  -- Short enough for a narrow agent window; the tabline has the title.
  M.winbar(job.buf, " \u{f085} " .. M.agent().title .. " " .. M.ref(workspace, true) .. " ")
  -- Registered here too: called from an autocommand (TabEnter), the window change fires none.
  local shown = vim.api.nvim_get_current_win()
  vim.w[shown].taskbay_agent = job.buf
  vim.schedule(function() guard(shown) end)
  if not job.exited then vim.cmd.startinsert() end
end

-- Identifies the task text an agent was given, to notice later edits.
function M.task_hash(task) return vim.fn.sha256((task.title or "") .. "\0" .. (task.body or "")) end

local function unchecked_section(task)
  local items = tasks.unchecked(task, 3)
  return #items > 0 and ("\n\nNext unchecked actions:\n" .. table.concat(items, "\n")) or ""
end

local function send_update(workspace, task)
  local body = task.body or ""
  local summary = body
  if vim.fn.strchars(body) > 1500 then
    summary = vim.fn.strcharpart(body, 0, 1500) -- whole characters: the paste must stay valid UTF-8
      .. (workspace.source == "local" and ("\n\n... (truncated; read " .. tasks.file(workspace) .. " if needed)") or "\n\n... (truncated)")
      .. unchecked_section(task)
  end
  local text = "The task description was updated. Updated task:\n\n# " .. task.title .. "\n\n" .. summary
    .. "\n\nContinue with the updated task in this worktree; keep work that still applies."
  -- Unsent, the old hash stays so the next resume sends the update again.
  if not M.paste(workspace, text, true) then return end
  workspace.task_sha = M.task_hash(task)
  M.save(workspace)
  notify("Sent the updated task to " .. tasks.label(workspace), vim.log.levels.INFO)
end

-- Number of managed agents that have not exited yet.
function M.live() return #vim.tbl_filter(function(job) return not job.exited end, vim.tbl_values(M.jobs)) end

-- The agent shows a question in its terminal: pi starting (it may be asking whether to trust the
-- worktree) or waiting on a prompt. Text pasted then could answer it (its newlines act as Enter).
function M.prompting(job) return job ~= nil and not job.exited and (job.activity == "starting" or job.activity == "waiting") end

-- Bracketed paste of text into a task's agent; a truthy submit adds Enter after a
-- short delay so the agent receives the paste first.
-- Returns whether the text was sent. The channel closes before on_exit marks the job exited.
function M.paste(workspace, text, submit)
  local job = M.jobs[workspace.id]
  if not job or job.exited or M.prompting(job) then return false end
  if not pcall(vim.api.nvim_chan_send, job.channel, require("taskbay.terminal").bracketed(text)) then return false end
  if submit then
    vim.defer_fn(function()
      if M.jobs[workspace.id] == job and not job.exited then pcall(vim.api.nvim_chan_send, job.channel, "\r") end
    end, 150)
  end
  return true
end

local function task_prompt(workspace, issue, agent)
  local body = issue and issue.body or ""
  assert(#body <= 100000, "Task body is too large; provide bounded task context manually")
  local parts = { ("# %s: %s"):format(tasks.label(workspace), workspace.title) }
  if workspace.url and workspace.url ~= "" then parts[#parts + 1] = workspace.url end
  if body ~= "" then parts[#parts + 1] = body end
  parts[#parts + 1] = "## Workspace\n- Worktree (repo root): " .. workspace.path
    .. "\n- Branch: " .. workspace.branch
    .. "\n- Create and edit files only inside this worktree; resolve relative paths from it."
  if workspace.source == "local" then
    parts[#parts + 1] = "## Checklist\n- Task file (in main checkout): " .. tasks.file(workspace)
      .. "\n- Edit ONLY its Actions (`- [ ]`) lines: check off finished items and add discovered actions; change nothing else in the main checkout."
  end
  if (workspace.restarts or 0) > 0 then
    parts[#parts + 1] = "## Resuming\n- A previous run stopped in this worktree."
      .. "\n- Run `git status -s` and `git diff --stat` first (inspect diffs only for files you need)."
      .. "\n- Keep completed work, state what remains, and continue without redoing finished steps."
  end
  local multi_step = #tasks.unchecked(issue or {}, 2) > 1 or (workspace.restarts or 0) > 0
  parts[#parts + 1] = "## Rules\n- Complete `- [ ]` items one by one (if none exist, list concrete actions first, then complete them)."
    .. (multi_step and "\n- Focus on one `- [ ]` item per turn; run /compact if context grows large." or "")
    .. "\n- Stay within this task's scope; do not start background processes."
    .. "\n- Run relevant tests with a timeout and report actual results."
    .. "\n- Leave changes for human review: do not commit, merge, push, close issues, install dependencies, or remove worktrees."
    .. (agent.delegation and ("\n- " .. agent.delegation) or "")
  return table.concat(parts, "\n\n") .. "\n"
end

-- A rename in progress (it yields on git) finishes before the worktree is used.
local function settle_rename(workspace)
  if wait_until(function() return not workspace.renaming end) then return end
  error(tasks.label(workspace) .. "'s worktree rename did not finish; try again", 0)
end

local function watch_status(workspace, job, status_file)
  local function read()
    local ok, data = pcall(M.read_json, status_file)
    if not ok then return notify("Cannot read agent status: " .. status_file) end
    M.accept_status(workspace, job, data)
  end
  local watcher, watcher_error = uv.new_fs_event()
  local started = watcher and watcher:start(
    directory(workspace),
    {},
    vim.schedule_wrap(function(err, filename)
      if err then return notify("Agent status watcher: " .. err) end
      if filename ~= job.run .. ".json" or job.exited then return end
      read()
    end)
  )
  if started then
    job.watcher = watcher
    return true
  end
  if watcher and not watcher:is_closing() then watcher:close() end
  -- No file watcher (the system's inotify limits can be used up): poll the status file instead.
  local timer, timer_error = uv.new_timer()
  if not timer then return nil, tostring(watcher_error or timer_error) end
  job.watcher = timer
  local seen
  timer:start(250, 500, vim.schedule_wrap(function()
    if job.exited then return end
    local stat = uv.fs_stat(status_file)
    local key = stat and (stat.mtime.sec .. "." .. stat.mtime.nsec .. "." .. stat.ino .. "." .. stat.size)
    if key and key ~= seen then
      seen = key
      read()
    end
  end))
  return true
end

-- A new run (resume or restart) takes over the windows of the previous run's terminal.
local function adopt_terminal_windows(previous, job)
  if not (previous and previous ~= job and vim.api.nvim_buf_is_valid(previous.buf)) then return end
  for _, win in ipairs(vim.fn.win_findbuf(previous.buf)) do vim.api.nvim_win_set_buf(win, job.buf) end
  vim.api.nvim_buf_delete(previous.buf, { force = true })
end

-- Entering an agent's window by any route (window keys, a mouse click, a picker closing) lands in
-- its input line rather than in Terminal-Normal mode. Closing a float (the panel, a picker)
-- returns to the mode the agent had. Scheduled, so code that only passes through the window leaves
-- no insert mode behind; a mode change meanwhile (Ctrl-\ Ctrl-n typed ahead) still wins.
function M.attach_input(buf, is_alive)
  local group = M.buffer_group("taskbay_input_", buf)
  local changes = 0
  vim.api.nvim_create_autocmd({ "TermEnter", "TermLeave" }, {
    group = group,
    buffer = buf,
    callback = function() changes = changes + 1 end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    buffer = buf,
    callback = function()
      -- A float opening enters its window while it still shows this buffer: only real windows count.
      local win = vim.api.nvim_get_current_win()
      if left_float or floating(win) then return end
      local before = changes
      vim.schedule(function()
        if vim.api.nvim_get_current_win() == win and vim.api.nvim_win_get_buf(win) == buf and is_alive()
          and changes == before and vim.fn.mode() == "n" then
          vim.cmd.startinsert()
        end
      end)
    end,
  })
end

-- A new worktree lacks what Git ignores (dependencies, .env): settings.worktree_setup provides it.
-- One that failed stays pending, so the next start runs it again.
local function setup_worktree(workspace)
  local command = M.settings().worktree_setup
  if command then
    notify("Setting up " .. tasks.label(workspace) .. "'s worktree: " .. command, vim.log.levels.INFO)
    local reason, output = shell(command, workspace)
    if reason then
      error(("Worktree setup failed (%s): %s\n%s\nNo agent started; p in %s runs it again")
        :format(reason, command, output, M.key("panel")), 0)
    end
  end
  workspace.setup_pending = nil
  M.save(workspace)
end

-- note: text the agent gets once it is ready, before any task update.
function M.start(workspace, issue, note)
  assert(not M.quitting, "Taskbay is quitting; no agent starts")
  settle_rename(workspace)
  M.validate(workspace)
  local existing = M.jobs[workspace.id]
  if existing and not existing.exited then return M.show(workspace) end
  if (workspace.busy or {}).name ~= "restart" then merge_disk(workspace) end -- another editor may have run it
  assert(M.live() < M.settings().max_agents,
    "Agent limit reached; stop a task from " .. M.key("panel") .. " before starting another")
  local agent = M.agent()
  agent.check()
  if workspace.setup_pending then setup_worktree(workspace) end
  if workspace.session_file and not uv.fs_stat(workspace.session_file) then
    local owner = owner_of(directory(workspace) .. "/owner.json")
    assert(not (owner and owner.token ~= token and (alive(owner.pid) or alive(owner.job_pid))),
      "Another Neovim runs " .. tasks.label(workspace) .. "'s agent; resume it there")
    -- pi writes the session file with the first message: stopped (or failed) before that, there is no
    -- conversation to resume and none to lose. A new one starts from the task, told to check the worktree.
    notify(tasks.label(workspace) .. " has no saved conversation (pi saves it with the first message); "
      .. "starting a new one from the task", vim.log.levels.INFO)
    workspace.restarts = (workspace.restarts or 0) + 1
    workspace.session = session_name(workspace) .. "-r" .. workspace.restarts
    workspace.session_file, workspace.started, workspace.moved_from = nil, nil, nil
    M.save(workspace)
  end
  if workspace.session_file then
    assert(agent.session_matches(workspace.session_file, workspace),
      "Saved agent session identity or working directory does not match")
  elseif workspace.started then
    error("The previous agent run did not report a saved session. Inspect its terminal; "
      .. "no new conversation was started. R in " .. M.key("panel") .. " starts one.", 0)
  end
  if not workspace.started and (not issue or issue.body == nil) then
    issue = tasks.get(workspace)
  end
  local update
  if workspace.started and workspace.source == "local" then
    -- The agent edits the task file (its checklist): one it left malformed must not block resuming.
    local ok, current = pcall(tasks.get, workspace)
    if not ok then
      notify(tasks.label(workspace) .. "'s task file cannot be read, so no task update is sent: "
        .. (tostring(current):gsub("^[^\n]-/lua/taskbay/[%w_/]+%.lua:%d+: ", "")), vim.log.levels.WARN)
    elseif workspace.task_sha and M.task_hash(current) ~= workspace.task_sha then
      update = current
    end
  end
  if not workspace.started and workspace.source == "local" then
    workspace.title = M.clean(issue.title)
    workspace.task_sha = M.task_hash(issue)
  end
  local run = vim.fn.sha256(token .. tostring(uv.hrtime())):sub(1, 24)
  local spec = { session = workspace.session, session_file = workspace.session_file, name = tasks.label(workspace) }
  if not workspace.started then
    spec.prompt_file = directory(workspace) .. "/" .. run .. "-task.md"
    M.write(spec.prompt_file, task_prompt(workspace, issue, agent))
  end
  local argv = agent.command(spec)
  assert(M.live() < M.settings().max_agents, "Agent limit reached while preparing; workspace kept for later")
  -- Taskbay quit, or the task was stopped, while the start waited on Git.
  assert(not M.quitting, "Taskbay is quitting; no agent starts")
  if workspace.stop_pending then return end
  local previous = M.jobs[workspace.id]
  M.lock(workspace, run)
  -- The lock may have asked to recover an abandoned owner; a stop meanwhile still wins.
  if workspace.stop_pending or M.quitting then
    M.unlock(workspace)
    return
  end
  if M.live() >= M.settings().max_agents then
    M.unlock(workspace)
    error("Agent limit reached during ownership recovery; workspace kept for later", 0)
  end
  -- Owned now: earlier runs' status and prompt files are spent.
  for name in vim.fs.dir(directory(workspace)) do
    -- (with the temporary snapshots an agent killed mid-write leaves behind)
    if (name:match("^%x+%.json$") or name:match("^%x+%.json%.%d+%.tmp$") or name:match("^%x+%-task%.md$"))
      and name:sub(1, #run) ~= run then
      uv.fs_unlink(directory(workspace) .. "/" .. name)
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.b[buf].taskbay_agent = true
  local job = { buf = buf, run = run, activity = "starting", argv = argv }
  M.jobs[workspace.id] = job
  M.attach_input(buf, function() return not job.exited end)
  local status_file = directory(workspace) .. "/" .. run .. ".json"
  local function fail(message)
    close_watcher(job)
    job.exited, job.activity = true, "error"
    wipe_buffers({ buf })
    -- The previous run's terminal stays the task's: the next start takes over its windows.
    if previous and previous ~= job and vim.api.nvim_buf_is_valid(previous.buf) then job.buf = previous.buf end
    M.unlock(workspace)
    error(message, 0)
  end
  local watching, watch_error = watch_status(workspace, job, status_file)
  if not watching then fail("Cannot watch the agent lifecycle: " .. tostring(watch_error)) end
  local started, start_error = pcall(vim.api.nvim_buf_call, buf, function()
    job.channel = vim.fn.jobstart(argv, {
      term = true,
      cwd = workspace.path,
      env = agent.env(status_file, run),
      on_exit = function(_, code)
        vim.schedule(function()
          -- A last snapshot may not have been read yet (events coalesce, polling lags).
          local read, data = pcall(M.read_json, status_file)
          if read then M.accept_status(workspace, job, data) end
          job.exited, job.activity = true, (job.stop_requested or code == 0) and "stopped" or "error"
          close_watcher(job)
          if M.jobs[workspace.id] == job then
            -- A new conversation whose agent never reported a session (it may have stopped at pi's
            -- trust question) got no prompt: p sends it again.
            if spec.prompt_file and not job.session_seen then
              workspace.started = nil
              M.save(workspace)
            end
            M.unlock(workspace)
            M.changed()
            M.task(function() M.refresh(workspace) end)
            if not job.stop_requested and code ~= 0 then
              notify(tasks.label(workspace) .. " exited with code " .. code .. "; its terminal shows why")
            end
          end
        end)
      end,
    })
  end)
  if not started or job.channel <= 0 then fail(start_error or ("Could not start " .. agent.title)) end
  adopt_terminal_windows(previous, job)
  local ok_pid, pid = pcall(vim.fn.jobpid, job.channel)
  M.write(directory(workspace) .. "/owner.json",
    vim.json.encode({ token = token, run = run, pid = vim.fn.getpid(), job_pid = ok_pid and pid or nil }))
  workspace.started = true
  M.save(workspace)
  vim.defer_fn(function()
    if M.jobs[workspace.id] == job and not job.exited and not job.sequence then
      job.activity = "unknown"
      notify("Agent lifecycle reporting is unavailable for " .. tasks.label(workspace) .. "; inspect its terminal")
      M.changed()
    end
  end, 5000)
  if not agent.show_on_startup or agent.show_on_startup() then M.show(workspace) else M.open(workspace) end
  M.changed()
  local moved = workspace.moved_from
  if update or moved or note then
    -- Resumed after the task file changed or the worktree moved, or with a note from finishing: tell
    -- the conversation once the agent reports it is ready.
    local deadline = uv.now() + 300000 -- the user may first answer pi's trust question
    local function ready()
      if M.jobs[workspace.id] ~= job or job.exited then return end
      -- Not while pi shows a question (whether to trust the worktree, a prompt): Enter would answer it.
      if job.sequence and not M.prompting(job) then
        if moved then
          if M.paste(workspace, "This task's worktree moved from " .. moved .. " to " .. workspace.path
            .. " (branch " .. workspace.branch .. "). Use paths under the new worktree from now on.", not (update or note)) then
            workspace.moved_from = nil
            M.save(workspace)
          end
        end
        if note then M.paste(workspace, note, not update) end
        if update then send_update(workspace, update) end
        return
      end
      if uv.now() < deadline then vim.defer_fn(ready, 100) end
    end
    ready()
  end
end

-- Stop a running agent and yield until it has exited. Finishing, restarting and
-- deleting all need the agent's terminal down first; worktree changes survive.
function M.stop_wait(workspace, job)
  M.stop(workspace)
  return wait_until(function() return job.exited end, 100)
end

-- Another editor's agent owns the workspace: its owner.json names a live process with another token.
local function external(workspace)
  local job = M.jobs[workspace.id]
  if job and not job.exited then return false end
  local owner = owner_of(directory(workspace) .. "/owner.json")
  return owner ~= nil and owner.token ~= token and (alive(owner.pid) or alive(owner.job_pid))
end
local function assert_not_external(workspace, action)
  settle_rename(workspace)
  assert(not external(workspace),
    "Another Neovim runs " .. tasks.label(workspace) .. "'s agent; " .. action .. " it there")
end

-- Start a new conversation from the current task, keeping the worktree.
function M.restart(workspace)
  assert_not_external(workspace, "restart")
  local job = M.jobs[workspace.id]
  if job and not job.exited then
    local prompt = "Restart " .. tasks.label(workspace)
      .. "?\n\nIts conversation stops; worktree changes are kept."
    if M.choose({ "Cancel", "Restart with the current task" }, prompt) ~= "Restart with the current task" then
      return
    end
    assert(M.stop_wait(workspace, job), "The agent did not stop; inspect its terminal before restarting")
    -- A second restart confirmed meanwhile already started the new conversation.
    if M.jobs[workspace.id] ~= job then return end
  end
  -- A restart that cannot start keeps the saved conversation and the finished mark.
  local kept = {}
  for _, field in ipairs(SESSION_FIELDS) do kept[field] = workspace[field] end
  workspace.restarts = (workspace.restarts or 0) + 1
  workspace.finished, workspace.moved_from = nil, nil -- a new conversation never knew the old path
  workspace.session = session_name(workspace) .. "-r" .. workspace.restarts
  workspace.session_file, workspace.started = nil, nil
  M.save(workspace)
  local ok, err = pcall(M.start, workspace)
  if not ok then
    for _, field in ipairs(SESSION_FIELDS) do workspace[field] = kept[field] end
    M.save(workspace)
    error(err, 0)
  end
end

-- Buffers of the main checkout show the files a merge changed: unmodified ones reload, edited ones
-- keep their edits, and ones whose file the merge removed say so. Paths compare by their resolved
-- directory: a file (or a dangling link) may be gone.
local function reload_merged(root, names)
  local function key(path)
    local dir = vim.fs.dirname(path)
    return (uv.fs_realpath(dir) or dir) .. "/" .. vim.fs.basename(path)
  end
  local merged = {}
  for name in names:gmatch("[^%z]+") do merged[key(root .. "/" .. name)] = true end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and name ~= "" and merged[key(name)] then
      if not uv.fs_lstat(name) then
        notify("The merge removed " .. name .. ", which is still open", vim.log.levels.WARN)
      elseif vim.bo[buf].modified then
        notify("Kept unsaved changes in " .. name .. "; the merge changed it on disk", vim.log.levels.WARN)
      else
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent edit!") end)
      end
    end
  end
  local open = explorers(false)
  if #open > 0 then
    require("snacks.explorer.tree"):refresh(root)
    for _, picker in ipairs(open) do
      if uv.fs_stat(picker:cwd()) and M.inside(picker:cwd(), root) and picker:on_current_tab() then
        require("snacks.explorer.actions").update(picker, { refresh = true })
      end
    end
  end
end

-- Reload the buffers of root's files that differ from the commit before (in the commit to, else on
-- disk). The merge is in: a buffer that cannot reload must not fail the finish.
local function reload_since(root, before, to)
  local reloaded, problem = pcall(function()
    reload_merged(root, git(root, "diff", "--name-only", "--no-renames", "-z", before, to or "--"))
  end)
  if not reloaded then notify("Cannot reload merged files: " .. tostring(problem), vim.log.levels.WARN) end
end

-- Files of an unfinished merge in the worktree that are not marked resolved (git add).
local function unmerged(workspace)
  return vim.split(git(workspace.path, "diff", "--name-only", "--diff-filter=U", "-z"), "\0",
    { plain = true, trimempty = true })
end

-- Hand the task back to its agent: a running one gets the note, a stopped one resumes with it.
local function ask_agent(workspace, note)
  local job = M.jobs[workspace.id]
  if not job or job.exited then return M.start(workspace, nil, note) end
  assert(M.paste(workspace, note, true), "The agent is busy with a question; answer it in its terminal first")
  M.show(workspace)
end

-- The destination was merged into the worktree and conflicts there: the main checkout is untouched.
local function resolve_conflicts(workspace, files)
  local list = "- " .. table.concat(vim.tbl_map(M.clean, files), "\n- ")
  local ask, undo = "Ask the agent to resolve them", "Undo the merge in the worktree"
  local choice = M.choose({ "Resolve them myself", ask, undo }, tasks.label(workspace)
    .. " has merge conflicts\n\nIn its worktree (your checkout is unchanged):\n" .. list
    .. "\nOnce they are resolved and marked with git add, finish again.")
  if choice == ask then
    ask_agent(workspace, "Finishing this task merged its destination branch into this worktree, with conflicts in:\n"
      .. list .. "\n\nResolve every conflict, keeping the intent of both sides, and mark each file with git add. "
      .. "Run the relevant tests and report the result. Do not commit or abort the merge.")
  elseif choice == undo then
    local before = vim.trim(git(workspace.path, "rev-parse", "HEAD"))
    local changed = git(workspace.path, "diff", "--name-only", "--no-renames", "-z", before, "--")
    git_long(workspace.path, "merge", "--abort")
    reload_merged(workspace.path, changed)
    notify("Undid the merge in " .. tasks.label(workspace) .. "'s worktree", vim.log.levels.INFO)
  elseif choice then
    M.open(workspace)
  end
  M.changed()
end

-- Merge the destination's commit into the task branch, in its worktree, so conflicts never reach the
-- main checkout and the check sees what will land. Returns the conflicting files.
local function merge_destination(workspace, primary, commit)
  if M.run({ "git", "merge-base", "--is-ancestor", commit, "HEAD" }, workspace.path, true).code == 0 then
    return {}
  end
  local before = vim.trim(git(workspace.path, "rev-parse", "HEAD"))
  local result = M.run({ "git", "merge", "--ff", "-m", "Merge " .. primary.branch .. " into " .. workspace.branch,
    commit }, workspace.path, true, nil, M.long)
  local files = result.code ~= 0 and unmerged(workspace) or {}
  if result.code ~= 0 and #files == 0 then
    M.run({ "git", "merge", "--abort" }, workspace.path, true) -- nothing to resolve: a hook refused it, say
    error(("Cannot merge %s into %s: %s"):format(primary.branch, workspace.branch,
      vim.trim(result.stderr .. "\n" .. result.stdout)), 0)
  end
  reload_since(workspace.path, before)
  return files
end

-- settings.finish_check in the worktree; true when the task may land.
local function passes_check(workspace)
  local command = M.settings().finish_check
  if not command then return true end
  notify("Checking " .. tasks.label(workspace) .. ": " .. command, vim.log.levels.INFO)
  local reason, output = shell(command, workspace)
  if not reason then return true end
  local ask, anyway = "Ask the agent to fix it", "Finish anyway"
  local choice = M.choose({ "Cancel", ask, anyway }, ("The check failed for %s (%s)\n\n%s\n%s")
    :format(tasks.label(workspace), reason, command, output))
  if choice == ask then
    ask_agent(workspace, ("The check that runs before this task is finished failed (%s): %s\n\n%s\n\n"
      .. "Fix the cause in this worktree, run the check again and report the result. Do not commit.")
      :format(reason, command, output))
  end
  return choice == anyway
end

-- Stop a running agent and commit any uncommitted worktree changes before finishing.
local function commit_worktree(workspace, running, job)
  if running then
    assert(M.stop_wait(workspace, job), "The agent did not stop; inspect its terminal before finishing")
  end
  -- git add -A would mark conflicts as resolved and commit their markers.
  assert(#unmerged(workspace) == 0, "The worktree has unresolved merge conflicts; finish again to handle them")
  -- Count again: files can change while the dialog is open or before the agent has stopped.
  local count, status_error = changed_count(workspace.path)
  assert(count, "Cannot inspect worktree status: " .. tostring(status_error))
  -- A merge resolved to the task's own side changes no file but still needs its commit.
  local merging = M.run({ "git", "rev-parse", "--verify", "--quiet", "MERGE_HEAD" }, workspace.path, true).code == 0
  if count > 0 or merging then
    git_long(workspace.path, "add", "-A")
    git_long(workspace.path, "commit", "-m", tasks.label(workspace))
    workspace.files = 0
  end
end

-- The primary checkout must still be on the branch the user confirmed. Returns its commit.
local function destination(primary, what)
  local branch = vim.trim(git(primary.path, "branch", "--show-current"))
  assert(branch == primary.branch, what .. " branch changed; expected " .. primary.branch .. ", found "
    .. (branch ~= "" and branch or "detached HEAD") .. ". Review and finish again")
  return vim.trim(git(primary.path, "rev-parse", "HEAD"))
end

-- Merge workspace.branch into the primary checkout's current branch and mark finished. The branch
-- already holds the destination's commit before.
local function finish_local(workspace, primary, primary_label, before)
  assert(destination(primary, "Merge destination") == before,
    primary.branch .. " got new commits while finishing; finish again to include them")
  -- Once the destination was merged into the task branch (now or in an earlier finish), a fast-forward
  -- would make the task's commits the destination's first-parent history: merge with a commit then.
  local oldest = vim.trim(git(primary.path, "rev-list", "--first-parent", "--parents", "--end-of-options",
    before .. ".." .. workspace.branch, "--")):match("[^\n]*$")
  local forward = oldest == "" or vim.split(oldest, " ")[2] == before
  -- Git itself refuses a merge that would overwrite uncommitted changes in the primary checkout.
  local ok, err = pcall(git_long, primary.path, "merge", forward and "--ff" or "--no-ff", "--no-edit", "--",
    workspace.branch)
  if not ok then
    error("Merge failed: " .. tostring(err)
      .. "\nResolve in " .. primary.path .. " or back out with: git merge --abort", 0)
  end
  reload_since(primary.path, before, "HEAD")
  local first = not workspace.finished
  workspace.finished = true
  M.save(workspace)
  close_tabs(workspace)
  M.changed()
  notify(tasks.label(workspace) .. (first and " finished" or " merged again") .. ": " .. workspace.branch
    .. " -> " .. primary.branch .. " in " .. primary_label, vim.log.levels.INFO)
end

-- Resolve the Git remote name to push workspace.branch to (branch tracking, primary tracking, origin, or sole remote).
local function push_remote(workspace, primary)
  local branch_remote = git_now(workspace.path, "config", "--get", "branch." .. workspace.branch .. ".remote")
  if branch_remote and branch_remote ~= "" then return branch_remote end
  local primary_remote = git_now(primary.path, "config", "--get", "branch." .. primary.branch .. ".remote")
  if primary_remote and primary_remote ~= "" then return primary_remote end
  local list = vim.split(git_now(primary.path, "remote") or "", "\n", { plain = true, trimempty = true })
  if vim.tbl_contains(list, "origin") then return "origin" end
  assert(#list > 0, "No Git remote configured to push " .. workspace.branch)
  return list[1]
end

-- Push workspace.branch and open (or update) a Pull Request on GitHub for review and merge.
local function finish_pr(workspace, primary, remote, repo)
  destination(primary, "PR base")
  local existing
  if type(workspace.pr) == "table" and type(workspace.pr.number) == "number" and remote.pr_status then
    local ok_pr, status = pcall(remote.pr_status, repo, workspace.pr.number)
    if ok_pr and status and status.state == "open" then existing = status end
  end
  if not existing and remote.find_pr then
    existing = remote.find_pr(repo, workspace.branch)
  end
  local open_existing = existing and existing.state == "open"
  if not open_existing then
    local ahead = tonumber(vim.trim(git(workspace.path, "rev-list", "--count", "--end-of-options",
      primary.branch .. ".." .. workspace.branch, "--"))) or 0
    assert(ahead > 0,
      "No commits on " .. workspace.branch .. " ahead of " .. primary.branch .. "; nothing to open a PR for")
  end
  local remote_name = push_remote(workspace, primary)
  local push_ref = (open_existing and existing.head and existing.head ~= "" and existing.head ~= workspace.branch)
    and (workspace.branch .. ":" .. existing.head) or workspace.branch
  local ok_push, push_err = pcall(git_long, workspace.path, "push", "-u", "--", remote_name, push_ref)
  if not ok_push then
    error(("Push failed for %s (%s): %s\nPull or rebase in %s, then finish again")
      :format(workspace.branch, remote_name, tostring(push_err), workspace.path), 0)
  end
  local pr
  if open_existing then
    pr = existing
  else
    local ok_task, task = pcall(tasks.get, workspace)
    local title = ok_task and task.title and task.title ~= "" and task.title or tasks.label(workspace)
    local body = ok_task and task.body or ""
    local ok_meta, meta = pcall(tasks.get_meta, workspace)
    -- Origins are "<host>/<owner>/<repo>#<number>" (tasks.identity). GitHub closes "#N" in the PR's own
    -- repository and "owner/repo#N" elsewhere on the same host; an issue on another host cannot be linked.
    local origin = ok_meta and type(meta.origin) == "string" and meta.origin or ""
    local host, issue_repo, issue_num = origin:match("^([^/]+)/([^#]+)#(%d+)$")
    if host == repo.host then
      local ref = (issue_repo == repo.repo and "#" or (issue_repo .. "#")) .. issue_num
      if not body:lower():find(ref:lower(), 1, true) then
        body = (body ~= "" and (body .. "\n\n") or "") .. "Closes " .. ref
      end
    end
    pr = remote.create_pr(repo, {
      head = workspace.branch,
      base = primary.branch,
      title = title,
      body = body,
    })
  end
  workspace.pr = { number = pr.number, url = pr.url, state = pr.state or "open" }
  workspace.finished = nil
  M.save(workspace)
  close_tabs(workspace)
  M.changed()
  local verb = open_existing and "Updated" or "Opened"
  notify(("%s PR #%d for %s: %s"):format(verb, pr.number, tasks.label(workspace), pr.url or ""), vim.log.levels.INFO)
end

-- Finish a task: stop the agent if it is still running, commit whatever the agent left
-- in its worktree, run the check, and either merge locally or push and open a GitHub PR for review.
-- A human decision from the panel (m); agents never merge.
function M.finish(workspace)
  assert_not_external(workspace, "finish")
  M.validate(workspace)
  assert(workspace.source == "local", "Only local tasks are finished this way")
  local job = M.jobs[workspace.id]
  local running = job and not job.exited
  -- The primary checkout is the main worktree (listed first), never another task's worktree.
  local primary = M.worktrees(workspace.path)[1]
  assert(primary and primary.path ~= workspace.path, "The task runs in the main checkout; finish it there by hand")
  assert(primary.branch, "No checked-out branch in the primary worktree to merge into")
  local count, status_error = changed_count(workspace.path)
  assert(count, "Cannot inspect worktree status: " .. tostring(status_error))
  local conflicts = unmerged(workspace)
  if #conflicts > 0 then return resolve_conflicts(workspace, conflicts) end
  local settings = M.settings()
  local mode = settings.finish_mode
  local remote, repo
  if mode ~= "local" then
    local candidate = M.remote()
    if settings.remote_enabled and candidate.create_pr and (git_now(primary.path, "remote") or "") ~= "" then
      local ok_repo, resolved = pcall(candidate.repository, primary.path)
      if ok_repo and resolved and resolved.repo then remote, repo = candidate, resolved end
    end
    if mode == "pr" then
      assert(settings.remote_enabled, "GitHub integration is disabled; enable it before finishing via PR")
      assert(remote and repo, "No GitHub repository available to open a PR")
    end
  end
  local primary_label = vim.fn.fnamemodify(primary.path, ":~")
  local worktree_state = count == 0 and "clean"
    or ("%d changed %s will be committed"):format(count, count == 1 and "file" or "files")
  local local_action = running and "Stop the agent, commit and merge" or "Commit and merge"
  local pr_action = running and "Stop the agent, commit, push and open PR" or "Commit, push and open PR"
  local choices = { "Cancel" }
  if mode ~= "pr" then choices[#choices + 1] = local_action end
  if remote and repo then choices[#choices + 1] = pr_action end
  local message = "Finish " .. tasks.label(workspace) .. "\n\n"
    .. (running and "The agent is stopped first; worktree changes are kept.\n" or "")
    .. "Worktree: " .. worktree_state .. "\n"
    .. (mode ~= "pr" and ("Merges " .. workspace.branch .. " into " .. primary.branch .. " (at " .. primary_label .. ")\n") or "")
    .. (remote and repo and ("PR target: " .. repo.repo .. " (" .. workspace.branch .. " -> " .. primary.branch .. ")\n") or "")
    .. (settings.finish_check and ("Check: " .. settings.finish_check .. "\n") or "")
    .. (workspace.finished and "Already finished before; the merge is repeated." or "")
  local chosen = M.choose(choices, message)
  if chosen ~= local_action and chosen ~= pr_action then return end
  commit_worktree(workspace, running, job)
  local before
  if chosen == local_action then
    before = destination(primary, "Merge destination")
    conflicts = merge_destination(workspace, primary, before)
    if #conflicts > 0 then return resolve_conflicts(workspace, conflicts) end
  end
  if not passes_check(workspace) then return end
  if chosen == pr_action then
    finish_pr(workspace, primary, remote, repo)
  else
    finish_local(workspace, primary, primary_label, before)
  end
end

-- Poll open Pull Requests for workspaces in repo and mark merged ones finished.
function M.sync_prs(repo)
  local remote = M.remote()
  if not remote.pr_status then return { merged = 0, closed = 0 } end
  local merged, closed = 0, 0
  for _, workspace in pairs(M.workspaces) do
    local ok_in, in_repo = pcall(M.inside, workspace.task_root or workspace.path, repo.root)
    if ok_in and in_repo and type(workspace.pr) == "table" and workspace.pr.state == "open"
      and type(workspace.pr.number) == "number" then
      local ok, pr = pcall(remote.pr_status, repo, workspace.pr.number)
      if ok and pr then
        if pr.state == "merged" then
          workspace.pr = { number = pr.number, url = pr.url or workspace.pr.url, state = "merged" }
          workspace.finished = true
          M.save(workspace)
          close_tabs(workspace)
          merged = merged + 1
        elseif pr.state == "closed" then
          workspace.pr = { number = pr.number, url = pr.url or workspace.pr.url, state = "closed" }
          M.save(workspace)
          closed = closed + 1
        end
      end
    end
  end
  if merged > 0 or closed > 0 then M.changed() end
  return { merged = merged, closed = closed }
end

-- A stop the user asks for (x in the panel, the stop key, :TaskbayStop): the agent stops and the
-- task's tabs close. The worktree and conversation stay; Enter or p in the panel brings them back.
-- Finishing, restarting, deleting and quitting stop agents through M.stop and handle tabs themselves.
function M.stop_task(workspace)
  local job = M.jobs[workspace.id]
  local live = job and not job.exited
  local starting = workspace.busy and (workspace.busy.name == "start" or workspace.busy.name == "restart")
  if not live and not starting then return false end
  M.stop(workspace)
  if live then assert(wait_until(function() return job.exited end, 100), "The agent did not stop; inspect its terminal") end
  close_tabs(workspace)
  M.changed()
  return true
end

function M.stop(workspace)
  local job = M.jobs[workspace.id]
  local starting = workspace.busy and (workspace.busy.name == "start" or workspace.busy.name == "restart")
  if starting and (not job or job.exited) then
    workspace.stop_pending = true
    return notify(tasks.label(workspace) .. " is still starting; its agent will not start", vim.log.levels.INFO)
  end
  if not job or job.exited then return end
  job.activity = "stopping"
  job.stop_requested = true
  vim.fn.jobstop(job.channel)
  M.changed()
end

local function collect_task_buffers(target)
  local ok_task, task_path = pcall(tasks.file, target)
  local target_id = tasks.identity(target)
  local owned = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local buf_loaded = vim.api.nvim_buf_is_loaded(buf)
    local is_task = ok_task and vim.api.nvim_buf_get_name(buf) == task_path
    local is_fields = buf_loaded and vim.b[buf].taskbay_fields_for == target_id
    if is_task or is_fields then
      assert(not (buf_loaded and vim.bo[buf].modified),
        "Save or discard modified task buffers before deleting " .. tasks.label(target))
      owned[#owned + 1] = buf
    end
  end
  return owned
end

function M.delete_pending(target)
  -- A stale "new" row: the task may have been started meanwhile (from another row, key or editor).
  local key = tasks.identity(target)
  assert(not preparing_tasks[key], tasks.label(target) .. " is being started; delete it once its row shows it")
  for _, workspace in pairs(M.workspaces) do
    assert(workspace.source ~= "local" or tasks.identity(workspace) ~= key,
      tasks.label(target) .. " has a worktree now; refresh the panel and delete it from its row")
  end
  local owned = collect_task_buffers(target)
  tasks.delete(target)
  wipe_buffers(owned)
  M.changed()
end

function M.delete(workspace)
  assert(workspace.source == "local", "Only local tasks can be deleted")
  assert_not_external(workspace, "delete")
  local job = M.jobs[workspace.id]
  -- The worktree or task file may already be gone (removed externally, or a
  -- partially failed delete); tolerate that so a stale row can always be cleaned.
  local missing_worktree = not uv.fs_stat(workspace.path)
  -- Every check runs before anything changes, so a refused delete leaves the agent running.
  local owned_bufs = collect_task_buffers(workspace)
  local worktree_bufs = file_buffers(workspace.path)
  for _, buf in ipairs(worktree_bufs) do
    assert(not (vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified),
      "Save or discard modified files before deleting " .. tasks.label(workspace))
  end
  local doomed = tabs_of(workspace)
  for _, tab in ipairs(doomed) do
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      local buffer = vim.api.nvim_win_get_buf(win)
      -- The agent's own terminal goes with the task.
      assert(vim.bo[buffer].buftype == "terminal" or not vim.bo[buffer].modified,
        "Save or discard modified files before deleting " .. tasks.label(workspace))
    end
  end
  -- The caller has already confirmed the deletion; a running agent is stopped first
  -- (its worktree changes were kept only until this point anyway).
  if job and not job.exited then
    assert(M.stop_wait(workspace, job), "The agent did not stop; inspect its terminal, then delete again")
  end
  close_tabs(workspace)
  local root = assert(workspace.task_root, "Local task repository is missing")
  if missing_worktree then
    git(root, "worktree", "prune") -- drop the registration left behind by an external removal
  else
    M.validate(workspace)
    git_long(root, "worktree", "remove", "--force", workspace.path)
  end
  -- Task numbers are reused, so the branch goes too; the user confirmed losing its work.
  local removed = M.run({ "git", "branch", "-D", workspace.branch }, root, true)
  -- Optional: the branch may be gone already. One that stays would be adopted, with its commits,
  -- by a later task with this number: say so.
  if removed.code ~= 0 and branch_exists(root, workspace.branch) then
    notify("Kept branch " .. workspace.branch .. ": " .. vim.trim(removed.stderr or "")
      .. "; delete it by hand before a new task takes number " .. workspace.number, vim.log.levels.WARN)
  end
  tasks.delete(workspace)
  workspace.deleted = true
  wipe_buffers(owned_bufs)
  wipe_buffers(worktree_bufs)
  assert(vim.fn.delete(directory(workspace), "rf") == 0, "Cannot remove workspace state: " .. directory(workspace))
  if job then
    close_watcher(job)
    wipe_buffers({ job.buf }) -- the stopped agent's terminal is hidden, not closed with its tabs
  end
  M.jobs[workspace.id] = nil
  M.workspaces[workspace.id] = nil
  M.changed()
end

-- Ask a live, settled agent to keep going; Enter is sent after the paste so the agent submits it.
function M.continue(workspace)
  local job = M.jobs[workspace.id]
  assert(job and not job.exited, "Start the agent first (p)")
  assert(job.activity == "idle", "The agent is " .. tostring(job.activity) .. "; continue once it is idle")
  local text = M.status(workspace) == "no changes"
      and "Your last turn left the worktree unchanged, so the task is not done. Implement it now in this "
        .. "worktree with your tools, then report what changed."
    or "Continue this task where you left off in this worktree, then report what changed."
  if workspace.source == "local" then
    local ok, task = pcall(tasks.get, workspace)
    if ok and task then
      text = text .. unchecked_section(task)
      if tasks.actions(task).done >= 3 then
        text = text .. "\n(Run /compact first if your context is getting full.)"
      end
    end
  end
  assert(M.paste(workspace, text, true), "The agent exited before it could be asked to continue")
  -- Until the agent's next snapshot: a second c must not ask again.
  job.activity = "working"
  M.changed()
  -- No turn started (the paste went to one of pi's own selectors, which report nothing): not working.
  local sequence = job.sequence
  vim.defer_fn(function()
    if M.jobs[workspace.id] == job and not job.exited and job.sequence == sequence and job.activity == "working" then
      job.activity = "idle"
      M.changed()
    end
  end, 10000)
  notify("Asked " .. tasks.label(workspace) .. " to continue", vim.log.levels.INFO)
end

function M.quit()
  M.task(function()
    local function check_buffers()
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        assert(
          not (vim.bo[buf].modified and (vim.bo[buf].buftype == "" or vim.bo[buf].buftype == "acwrite")),
          "Save or discard modified files before :TaskbayQuit. Agents are still running."
        )
      end
    end
    check_buffers()
    local live = M.live()
    if live > 0 then
      local choice = M.choose(
        { "Cancel", "Stop agents and quit" },
        ("Stop %d %s and quit?\n\nWorktrees and sessions are kept."):format(live, live == 1 and "agent" or "agents")
      )
      if choice ~= "Stop agents and quit" then return end
      check_buffers()
      -- From here no agent starts: a restart or start still waiting would outlive the quit. The
      -- agents are listed again, as one may have started while the dialog was open.
      M.quitting = true
      for id, job in pairs(M.jobs) do
        if not job.exited and M.workspaces[id] then M.stop(M.workspaces[id]) end
      end
      local stopped = vim.wait(4000, function() return M.live() == 0 end, 20)
      M.quitting = false
      assert(stopped, "Agents are still stopping; inspect " .. M.key("panel") .. " before quitting")
    end
    vim.cmd.qall()
  end)
end

function M.status(workspace)
  local job = M.jobs[workspace.id]
  if not job then
    if workspace.finished then return "finished" end
    if external(workspace) then return "external" end
    if workspace.pr and workspace.pr.state == "open" then return "in review" end
    if workspace.pr and workspace.pr.state == "closed" then return "pr closed" end
    return uv.fs_stat(workspace.path) and (workspace.started and "stopped" or "prepared") or "missing"
  end
  if workspace.finished and job.exited then return "finished" end
  if job.exited and external(workspace) then return "external" end
  if job.exited and workspace.pr and workspace.pr.state == "open" then return "in review" end
  if job.exited and workspace.pr and workspace.pr.state == "closed" then return "pr closed" end
  if job.activity == "idle" and job.outcome == "error" then return "error" end
  -- A finished turn that left the worktree clean (counted after it settled) did not do the task.
  if job.activity == "idle" and job.worked and workspace.files == 0
    and (workspace.refreshed_at or 0) > (job.settled_at or 0) then
    return "no changes"
  end
  return job.activity
end

function M.files(workspace, scope)
  assert(scope == nil or scope == "working" or scope == "issue", "Unknown diff scope: " .. tostring(scope))
  local rows = {}
  local function diff(staged)
    local argv = { "git", "--no-pager", "diff", "--no-ext-diff", "--no-textconv", "--name-status", "-z", "-M" }
    if scope == "issue" then
      argv[#argv + 1] = workspace.base_sha
    elseif staged then
      argv[#argv + 1] = "--cached"
    end
    argv[#argv + 1] = "--"
    local result = M.run(argv, workspace.path)
    local fields = vim.split(result.stdout, "\0", { plain = true, trimempty = true })
    local i = 1
    while i <= #fields do
      local status, path, old = fields[i], fields[i + 1], nil
      i = i + 2
      if status:match("^[RC]") then
        old, path, i = path, fields[i], i + 1
      end
      assert(path, "Invalid git diff record")
      rows[#rows + 1] = {
        file = path,
        old = old,
        status = status,
        cwd = workspace.path,
        staged = staged,
        base = scope == "issue" and workspace.base_sha or nil,
        text = ("%s [%s] %s"):format(
          status,
          scope == "issue" and "issue" or (staged and "staged" or "unstaged"),
          M.clean(old and (old .. " -> " .. path) or path)
        ),
      }
    end
  end
  diff(false)
  if scope ~= "issue" then diff(true) end
  local untracked = git(workspace.path, "ls-files", "--others", "--exclude-standard", "-z")
  for _, path in ipairs(vim.split(untracked, "\0", { plain = true, trimempty = true })) do
    rows[#rows + 1] = { file = path, cwd = workspace.path, untracked = true, text = "? [untracked] " .. M.clean(path) }
  end
  return rows
end

local function refresh_local(workspace)
  if workspace.source ~= "local" then return end
  local ok, current = pcall(tasks.get, workspace)
  if not ok then
    local message = tostring(current)
    if workspace.task_error ~= message then
      notify("Cannot read " .. tasks.label(workspace) .. ": " .. message, vim.log.levels.WARN)
    end
    workspace.task_error = message
    return
  end
  workspace.task_error = nil
  -- actions_*: progress over the task's action list, shown next to the title in the panel.
  local progress, changed = tasks.actions(current), false
  for field, value in pairs({ title = M.clean(current.title), task_file = current.task_file,
    actions_done = progress.done, actions_total = progress.total }) do
    if workspace[field] ~= value then workspace[field], changed = value, true end
  end
  if changed then
    M.save(workspace)
    M.changed()
  end
end

-- Point the saved agent session at the moved worktree: pi resumes in its header's cwd.
local function move_session(workspace, old_path)
  local file = workspace.session_file
  if not file or not uv.fs_stat(file) then return end
  local handle = assert(io.open(file, "rb"))
  local raw = handle:read("*a")
  handle:close()
  local newline = raw:find("\n", 1, true)
  local first = newline and raw:sub(1, newline - 1) or raw
  local ok, header = pcall(vim.json.decode, first)
  if not ok or type(header) ~= "table" or header.type ~= "session" or type(header.cwd) ~= "string" then return end
  local ok_cwd, current_cwd = pcall(M.real, header.cwd)
  if not ok_cwd or current_cwd ~= old_path then return end
  header.cwd = workspace.path
  M.write(file, vim.json.encode(header) .. (newline and raw:sub(newline) or ""))
end

-- Keep the worktree directory and branch named after the task ("3-add-a-farewell-function"):
-- after a title change, and for worktrees made before names had titles. Waits while an agent
-- runs, another editor owns the task or a file under the worktree has unsaved changes.
local renaming = false
function M.rename(workspace)
  -- Only Taskbay's own <repo>-worktrees/ entries; adopted worktrees elsewhere keep their place.
  if renaming or workspace.busy or workspace.deleted
    or not vim.fs.basename(vim.fs.dirname(workspace.path)):find("%-worktrees$")
    or not uv.fs_stat(workspace.path) then
    return
  end
  local job = M.jobs[workspace.id]
  if (job and not job.exited) or external(workspace) then return end
  local old_path, old_branch = workspace.path, workspace.branch
  -- Named after the task already: no Git needed. Every panel, tab switch and focus refreshes.
  local stem = tasks.stem(workspace)
  if vim.fs.basename(old_path) == stem and old_branch == tasks.branch(workspace, stem) then return end
  local function busy()
    if workspace.busy or workspace.deleted then return true end
    for _, buf in ipairs(file_buffers(old_path)) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified then return true end
    end
    local now = M.jobs[workspace.id]
    return now and not now.exited
  end
  if busy() then return end
  -- Set before any yielding Git call (validate, worktrees) so start/finish/delete wait for it.
  renaming, workspace.renaming = true, true
  local ok, err = pcall(function()
    if not pcall(M.validate, workspace) then return end
    local root
    for _, entry in ipairs(M.worktrees(old_path)) do root = root or entry.path end
    local path, branch = free_name(root, vim.fs.dirname(old_path), workspace, workspace.common, workspace)
    if (path == old_path and branch == old_branch) or busy() then return end
    if branch ~= old_branch then git(root, "branch", "-m", old_branch, branch) end
    if path ~= old_path then
      local moved, move_error = pcall(git_long, root, "worktree", "move", old_path, path)
      if not moved then
        if branch ~= old_branch then M.run({ "git", "branch", "-m", branch, old_branch }, root, true) end
        error(move_error, 0)
      end
    end
    workspace.path, workspace.branch = M.real(path), branch
    -- Saved before the session moves: the worktree already moved, so the saved path must follow
    -- even when updating the session file fails.
    if path ~= old_path then workspace.moved_from = workspace.started and (workspace.moved_from or old_path) or nil end
    M.save(workspace)
    if path ~= old_path then
      local moved, session_error = pcall(move_session, workspace, old_path)
      if not moved then
        notify("Moved " .. tasks.label(workspace) .. "'s worktree, but its agent session was not updated: "
          .. tostring(session_error), vim.log.levels.WARN)
      end
    end
    if path == old_path then return end
    for _, tab in ipairs(tabs_of(workspace)) do
      vim.api.nvim_win_call(vim.api.nvim_tabpage_get_win(tab), function() tcd(workspace.path) end)
    end
    for _, picker in ipairs(explorers(false)) do
      local cwd = picker:cwd()
      if under(cwd, old_path) then picker:set_cwd(workspace.path .. cwd:sub(#old_path + 1)) end
    end
    -- Each buffer on its own: one that cannot be written must not leave the others on the old path.
    for _, buf in ipairs(file_buffers(old_path)) do
      local target = workspace.path .. vim.api.nvim_buf_get_name(buf):sub(#old_path + 1)
      local followed, problem = pcall(vim.api.nvim_buf_call, buf, function()
        M.rename_buffer(buf, target)
        if not (vim.api.nvim_buf_is_loaded(buf) and uv.fs_stat(target)) then return end
        -- Rewriting identical content clears the "not edited" state so plain :w keeps working.
        -- When the file changed on disk (the agent edited it) the unmodified buffer is stale:
        -- reload it rather than overwrite the agent's work.
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local text = table.concat(lines, "\n") .. ((vim.bo[buf].eol and #lines > 0) and "\n" or "")
        local fd = io.open(target, "rb")
        local disk = fd and fd:read("*a")
        if fd then fd:close() end
        if disk == text and vim.bo[buf].fileformat == "unix" then
          vim.cmd("silent noautocmd write!")
        elseif vim.bo[buf].modified then
          -- Edited while Git moved the worktree: keep the edits; the user saves them.
          notify("Kept unsaved changes in " .. target .. "; :write! saves them over the moved file",
            vim.log.levels.WARN)
        else
          vim.cmd("silent edit!")
        end
      end)
      if not followed then
        notify("Cannot update the buffer of " .. target .. ": " .. tostring(problem), vim.log.levels.WARN)
      end
    end
    forget_roots()
    notify("Moved " .. tasks.label(workspace) .. "'s worktree to " .. workspace.path, vim.log.levels.INFO)
  end)
  renaming, workspace.renaming = false, nil
  M.changed()
  if not ok then
    notify("Cannot rename " .. tasks.label(workspace) .. "'s worktree: " .. tostring(err), vim.log.levels.WARN)
  end
end

-- A delete removes the worktree meanwhile: refreshing it would only report noise.
local function gone(workspace) return workspace.deleted or (workspace.busy and workspace.busy.name == "delete") end

function M.refresh(workspace)
  if gone(workspace) or not uv.fs_stat(workspace.path) then return end
  refresh_local(workspace)
  M.rename(workspace)
  settle_rename(workspace) -- another refresh may be moving it; count the final path
  if not uv.fs_stat(workspace.path) then return end
  -- A refresh requested while one runs (e.g. an agent settling) must not be dropped:
  -- the running one may have read the worktree before the agent's last write.
  -- The caller still waits for that rerun, so its counts are current when it returns.
  if workspace.refreshing then
    workspace.refresh_again = true
    local wanted = workspace.refresh_runs + 1
    wait_until(function() return (workspace.refreshed_run or 0) >= wanted or not uv.fs_stat(workspace.path) end)
    return
  end
  workspace.refreshing = true
  workspace.refresh_runs = (workspace.refresh_runs or 0) + 1
  local run = workspace.refresh_runs
  -- Git cannot even spawn when the worktree vanished meanwhile; refreshing must still be cleared.
  local spawned, count, message = pcall(changed_count, workspace.path)
  workspace.refreshing = false
  if gone(workspace) then
    workspace.refreshed_run, workspace.refresh_again = run, false -- callers waiting on this run may go on
    return
  end
  if not spawned then count, message = nil, M.clean(count) end
  if workspace.refresh_again then
    workspace.refresh_again = false
    return M.refresh(workspace)
  end
  workspace.refreshed_run = run
  if not count then
    if workspace.git_error ~= message then
      notify("Cannot refresh " .. tasks.label(workspace) .. ": " .. message)
    end
    workspace.files = nil
    workspace.git_error = message
    M.changed()
    return
  end
  local status_before = M.status(workspace)
  local files_before, err_before = workspace.files, workspace.git_error
  workspace.files, workspace.git_error, workspace.refreshed_at = count, nil, uv.hrtime()
  if files_before ~= count or err_before ~= nil or status_before ~= M.status(workspace) then
    M.changed()
  end
end

-- Starting, restarting, finishing and deleting use the worktree across yields: a rename
-- (started by any refresh, e.g. when the agent exits) must not move it meanwhile.
-- One of them at a time per workspace: a start while a delete stops the old agent would run in a
-- removed worktree, and a finish would commit and merge under a restarted agent. Nested calls
-- (restart starting the agent) run in the same coroutine and are allowed.
for _, entry in ipairs({
  { "start", M.start }, { "restart", M.restart }, { "finish", M.finish }, { "delete", M.delete },
}) do
  local name, action = entry[1], entry[2]
  rawset(M, name, function(workspace, ...)
    local thread = coroutine.running()
    if workspace.busy and workspace.busy.thread ~= thread then
      error(tasks.label(workspace) .. " is busy (" .. workspace.busy.name .. "); try again once it is done", 0)
    end
    local outer = not workspace.busy
    if outer then workspace.busy = { name = name, thread = thread } end
    local result = { pcall(action, workspace, ...) }
    if outer then workspace.busy, workspace.stop_pending = nil, nil end
    if not result[1] then error(result[2], 0) end
    return unpack(result, 2, table.maxn(result))
  end)
end

function M.setup()
  if initialized then return end
  initialized = true
  local group = vim.api.nvim_create_augroup("taskbay", { clear = true })
  if _G.LazyVim and type(LazyVim.root) == "table" and LazyVim.root.detectors then
    LazyVim.root.detectors.taskbay = function()
      local workspace = M.current()
      if workspace then return { workspace.path } end
      if vim.api.nvim_get_current_tabpage() == M.main_tab() then
        local root = vim.fs.root(0, ".git") or vim.fn.getcwd()
        local home = M.home(root)
        if home ~= root then return { home } end
      end
      return {}
    end
    local spec = vim.g.root_spec or { "lsp", { ".git", "lua" }, "cwd" }
    table.insert(spec, 1, "taskbay")
    vim.g.root_spec = spec
  end
  sync_tab()
  -- Entering a task tab or returning from the agent re-counts the task's changed files.
  vim.api.nvim_create_autocmd({ "TabEnter", "TermLeave", "FocusGained" }, {
    group = group,
    callback = function(event)
      if event.event == "TabEnter" then
        forget_roots()
        sync_tab()
      end
      local workspace = M.current()
      if workspace then
        local job = M.jobs[workspace.id]
        if event.event == "TabEnter" and not opening and job and not job.exited then M.show(workspace) end
        M.task(function() M.refresh(workspace) end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "snacks_picker_list",
    callback = function() vim.schedule(scope_explorers) end,
  })
  vim.api.nvim_create_autocmd("TabLeave", { group = group, callback = scope_explorers })
  -- Scheduled: the command that changed the window (an :edit, a :split) finishes first. An agent
  -- entering a window marks it at once, so a file opened over it before then is still caught.
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew" }, {
    group = group,
    callback = function(event)
      local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
      if event.event == "BufWinEnter" and is_agent(buf) then vim.w.taskbay_agent = buf end
      -- Snacks guards its terminal window too, and with no file window beside it closes the terminal
      -- instead: give it one (a normal buffer: Snacks skips nofile windows).
      local previous = vim.w.taskbay_agent
      if event.event == "BufWinEnter" and vim.w.snacks_win and previous and previous ~= buf and is_agent(previous)
        and not floating(win) and not code_window(0, win) then
        local spare = vim.api.nvim_create_buf(false, false)
        vim.bo[spare].bufhidden = "wipe"
        vim.api.nvim_open_win(spare, false, { split = "left", win = win })
      end
      vim.schedule(function() guard(win) end)
    end,
  })
  -- Quitting the last window beside agents closes them too: :q and :wq leave as without them (a
  -- commit message edited from Git returns to it).
  vim.api.nvim_create_autocmd("QuitPre", { group = group, callback = function()
    local win = vim.api.nvim_get_current_win()
    local others = vim.tbl_filter(function(other) return other ~= win and not floating(other) end,
      vim.api.nvim_tabpage_list_wins(0))
    local function agent(other) return is_agent(vim.api.nvim_win_get_buf(other)) end
    if floating(win) or agent(win) or #others == 0 or not vim.iter(others):all(agent) then return end
    for _, other in ipairs(others) do M.hide(other) end
  end })
  vim.api.nvim_create_autocmd("TabClosed", { group = group, callback = function() vim.schedule(restore_main_tab) end })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function() left_float = floating(0) end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      local stopping = {}
      for id, job in pairs(M.jobs) do
        if not job.exited then
          vim.fn.jobstop(job.channel)
          stopping[#stopping + 1] = id
        end
        close_watcher(job)
        if job.exited then M.unlock(M.workspaces[id]) end
      end
      -- Agents stopped here release their locks once they are gone, so the next session does not
      -- find them owned; one that outlives the wait keeps its lock (start offers recovery).
      local channels = vim.tbl_map(function(id) return M.jobs[id].channel end, stopping)
      for index, code in ipairs(#channels > 0 and vim.fn.jobwait(channels, 2000) or {}) do
        if code ~= -1 then pcall(M.unlock, M.workspaces[stopping[index]]) end
      end
    end,
  })
end

return M
