-- The agent terminal outside the task panel: show / hide a task's agent, a standalone
-- agent elsewhere, and sending files and selections to it.
local M = {}
local core = require("taskbay.core")

-- The standalone agent's argv, or nil and why (an invalid agent setting); background checks stay quiet.
local function command()
  local ok, argv = pcall(function() return core.agent().terminal() end)
  if ok then return argv end
  return nil, tostring(argv)
end

-- Whether buf is a terminal whose process still runs (Snacks keeps an errored agent's buffer).
local function running_in(buf)
  return vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "terminal"
    and vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1
end

local function start_first() core.notify("Start the agent first (" .. core.key("agent") .. ")", vim.log.levels.WARN) end

-- Bracketed paste of text. An end-of-paste marker inside the text would end the paste early and
-- type the rest as keys, so it is removed.
function M.bracketed(text)
  -- Repeated: removing a nested marker ("\27[20\27[201~1~") would leave a real one behind.
  local found
  repeat text, found = text:gsub("\27%[201~", "") until found == 0
  return "\27[200~" .. text .. "\27[201~"
end

-- Pastes text into an agent terminal; a closed channel (the agent just exited) only explains.
local function deliver(channel, text)
  if pcall(vim.api.nvim_chan_send, channel, M.bracketed(text)) then return true end
  core.notify("The agent has exited; start it with " .. core.key("agent"), vim.log.levels.WARN)
end

-- The standalone agent works in the main checkout (on the main branch), never in a task's worktree.
local function opts()
  local cwd = core.home(core.root())
  -- Inside the agent's own terminal, keep the directory it was opened with: Snacks finds a terminal
  -- by command, directory and count, and the terminal buffer's own root can differ (#25, #14).
  local term = vim.b.snacks_terminal
  if vim.bo.buftype == "terminal" and type(term) == "table" and term.cwd and vim.deep_equal(term.cmd, command()) then
    cwd = term.cwd
  end
  return { cwd = cwd, count = 1, start_insert = true, auto_insert = false, win = {
    b = { taskbay_agent = true }, position = "right", width = 0.5,
    wo = { number = false, relativenumber = false, signcolumn = "no",
      winbar = " \u{f085} " .. core.agent().title .. " " },
    on_buf = function(self)
      core.attach_input(self.buf, function() return running_in(self.buf) end)
    end,
  } }
end

local function running()
  if not Snacks then return end
  local argv = command()
  if not argv then return end
  local term = Snacks.terminal.get(argv, vim.tbl_extend("force", opts(), { create = false }))
  if term and term:buf_valid() and running_in(term.buf) then return term end
end

-- resume: a stopped task's leftover terminal starts (resumes) the agent in its place instead of hiding.
function M.toggle(resume)
  local workspace = core.current()
  if workspace then
    local job = core.jobs[workspace.id]
    if job then
      local current = vim.api.nvim_get_current_win()
      local win = vim.api.nvim_win_get_buf(current) == job.buf and current or vim.fn.bufwinid(job.buf)
      if win ~= -1 then
        if resume and job.exited then return core.task(function() core.start(workspace) end) end
        -- The agent key focuses a visible agent from elsewhere in the tab; it hides it only from
        -- its own window.
        if resume and win ~= current then return core.show(workspace) end
        return core.hide(win)
      end
      if not job.exited then return core.show(workspace) end
    end
    return core.task(function() core.start(workspace); core.show(workspace) end)
  end
  local argv, problem = command()
  if not argv then return core.notify(problem, vim.log.levels.WARN) end
  if vim.fn.executable(argv[1]) ~= 1 then return core.notify(argv[1] .. " is not installed", vim.log.levels.WARN) end
  if not Snacks then
    return core.notify("Snacks is not available yet; try again shortly", vim.log.levels.WARN)
  end
  local term = running()
  if term and term:win_valid() then
    -- Shown in another tab: bring it here rather than hide it out of sight.
    if vim.api.nvim_win_get_tabpage(term.win) ~= vim.api.nvim_get_current_tabpage() then
      term:hide()
      term:show():focus()
      return vim.cmd.startinsert()
    end
    if resume and term.win ~= vim.api.nvim_get_current_win() then
      term:focus()
      return vim.cmd.startinsert()
    end
  end
  Snacks.terminal.toggle(argv, opts())
end

-- At startup in a Git repository the main tab shows its agent, the cursor in its input line.
-- Snacks may load after Taskbay: waited for, briefly.
function M.startup(tries)
  tries = tries or 20
  local argv = command()
  -- Not in a Neovim opened from a terminal inside Neovim, nor for a file Git hands over (a commit message).
  if not core.settings().startup_agent or core.current() or vim.env.NVIM
    or vim.api.nvim_buf_get_name(0):find("/%.git/") or vim.bo.filetype:find("^git")
    or not argv or vim.fn.executable(argv[1]) ~= 1 then
    return
  end
  if not Snacks then
    if tries > 0 then vim.defer_fn(function() M.startup(tries - 1) end, 100) end
    return
  end
  if running() or not core.common(core.root()) then return end
  M.toggle()
  -- Ready to type: focus the agent's window (a plugin may have moved focus) in Terminal mode.
  -- Scheduled: startup runs from SafeState, after which a :startinsert would wait for the next key.
  vim.schedule(function()
    local term = running()
    if term and term:win_valid() and vim.api.nvim_win_get_tabpage(term.win) == vim.api.nvim_get_current_tabpage() then
      vim.api.nvim_set_current_win(term.win)
      -- In Terminal-Normal mode a :startinsert from here does not take; an "i" does, as if typed.
      if vim.fn.mode(1) == "nt" then vim.api.nvim_feedkeys("i", "n", false) end
    end
  end)
end

-- The current tab's task has an agent to stop: running, or still starting.
function M.stoppable()
  local workspace = core.current()
  if not workspace then return false end
  local job = core.jobs[workspace.id]
  local busy = workspace.busy and workspace.busy.name
  return (job ~= nil and not job.exited) or busy == "start" or busy == "restart"
end

-- Stop the current tab's task agent without going through the panel; work and session are kept.
function M.stop()
  local workspace = core.current()
  if not workspace then return core.notify("Not in a task tab; stop tasks with x in " .. core.key("panel"), vim.log.levels.WARN) end
  if not M.stoppable() then return core.notify(require("taskbay.store").label(workspace) .. " has no running agent", vim.log.levels.INFO) end
  vim.cmd.stopinsert()
  core.task(function()
    local job = core.jobs[workspace.id]
    core.stop_task(workspace)
    if not job or job.exited ~= true then return end -- still starting: core.stop said the agent will not start
    core.notify("Stopped " .. require("taskbay.store").label(workspace) .. " and closed its tab; p in "
      .. core.key("panel") .. " resumes it (work is kept)", vim.log.levels.INFO)
  end)
end

-- True while context can be sent: a managed agent runs or an agent terminal exists.
function M.available() return core.live() > 0 or running() ~= nil end

function M.send(visual)
  local workspace = core.current()
  local source = vim.api.nvim_get_current_buf()
  if visual then
    if vim.fn.mode():sub(1, 1) == "\22" then
      return core.notify("Use a character or line selection, not a rectangular selection", vim.log.levels.WARN)
    end
    vim.cmd("normal! \27")
  end
  local term = not workspace and running() or nil
  local job = workspace and core.jobs[workspace.id]
  if not term and (not job or job.exited) then return start_first() end
  if core.prompting(job) then
    core.show(workspace)
    return core.notify("The agent is asking a question in its terminal; answer it, then send again", vim.log.levels.WARN)
  end
  local file = vim.api.nvim_buf_get_name(source)
  if file == "" or vim.bo[source].buftype ~= "" or vim.fn.isdirectory(file) == 1 then
    return core.notify("Only file buffers can be sent; switch to a file (or :write a new one)", vim.log.levels.WARN)
  end
  local root = workspace and workspace.path or opts().cwd
  local ok_in, inside = pcall(core.inside, file, root)
  if not (ok_in and inside) then
    return core.notify(
      workspace and "This file is outside the current task's worktree; switch task tabs before sending"
        or "This file is outside the agent's directory",
      vim.log.levels.WARN
    )
  end
  local path = core.real(file):sub(#core.real(root) + 2)
  -- The whole file, or the precise selection (which may cover part of one line). Only selections
  -- read the visual marks: for whole-file sends they may be stale or unset.
  local content, label = table.concat(vim.api.nvim_buf_get_lines(source, 0, -1, false), "\n"), ""
  if visual then
    local first, last, mode = vim.fn.line("'<"), vim.fn.line("'>"), vim.fn.visualmode()
    -- getregion keeps a multibyte last character whole; '> marks only its first byte.
    content = table.concat(vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"), { type = mode }), "\n")
    label = mode == "V" and (" lines %d-%d"):format(first, last)
      or (" %d:%d-%d:%d"):format(first, vim.fn.col("'<"), last, vim.fn.col("'>"))
  end
  if #content > 100000 then
    return core.notify("Context is larger than 100 KB; send a smaller selection", vim.log.levels.WARN)
  end
  local text = ("File: %s%s (%sbuffer snapshot)\n```%s\n%s\n```\n"):format(vim.json.encode(path), label,
    vim.bo[source].modified and "unsaved " or "", vim.bo[source].filetype, content)
  -- The channel closes just before on_exit marks a job exited.
  if not deliver(job and job.channel or vim.bo[assert(term).buf].channel, text) then return end
  if workspace then
    core.show(workspace)
  else
    assert(term):show():focus()
  end
  vim.cmd("startinsert")
end

return M
