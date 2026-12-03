-- The agent terminal outside the task panel: show / hide a task's agent, a standalone
-- agent elsewhere, and sending files, selections and review requests to it.
local M = {}
local core = require("taskbay.core")

local function command() return core.agent().terminal() end

-- Bracketed paste of text. An end-of-paste marker inside the text would end the paste early and
-- type the rest as keys, so it is removed.
function M.bracketed(text) return "\27[200~" .. (text:gsub("\27%[201~", "")) .. "\27[201~" end

local function opts()
  local cwd = core.root()
  -- Inside the agent's own terminal, keep the directory it was opened with: Snacks finds a terminal
  -- by command, directory and count, and the terminal buffer's own root can differ (#25, #14).
  local term = vim.b.snacks_terminal
  if vim.bo.buftype == "terminal" and type(term) == "table" and term.cwd and vim.deep_equal(term.cmd, command()) then
    cwd = term.cwd
  end
  return {
    cwd = cwd,
    count = 1,
    win = {
      position = "right",
      width = 0.5,
      wo = {
        number = false,
        relativenumber = false,
        signcolumn = "no",
        winbar = " \u{f085} " .. core.agent().title .. " (standalone) ",
      },
    },
  }
end

local function running()
  if not Snacks then return end
  local options = opts()
  options.create = false
  local term = Snacks.terminal.get(command(), options)
  -- Snacks keeps the buffer of an agent that exited with an error; its channel is closed.
  if term and term:buf_valid() and vim.bo[term.buf].buftype == "terminal"
    and vim.fn.jobwait({ vim.bo[term.buf].channel }, 0)[1] == -1 then
    return term
  end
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
        local normal = vim.tbl_filter(function(w)
          return vim.api.nvim_win_get_config(w).relative == ""
        end, vim.api.nvim_tabpage_list_wins(0))
        if #normal <= 1 then
          vim.wo[win].winfixbuf = false
          vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
        else
          vim.api.nvim_win_close(win, false)
        end
        return
      end
      if not job.exited then return core.show(workspace) end
    end
    return core.task(function() core.start(workspace) end)
  end
  local argv = command()
  if vim.fn.executable(argv[1]) ~= 1 then return core.notify(argv[1] .. " is not installed", vim.log.levels.WARN) end
  if not Snacks then
    return core.notify("Snacks is not available yet; try again shortly", vim.log.levels.WARN)
  end
  local term = resume and running()
  if term and term:win_valid() and term.win ~= vim.api.nvim_get_current_win() then return term:focus() end
  Snacks.terminal.toggle(argv, opts())
end

-- True while context can be sent: a managed agent runs or an agent terminal exists.
function M.available() return core.live() > 0 or running() ~= nil end

-- The exact text to transfer: whole file, whole selected lines, or the precise
-- character-wise range (a selection may cover part of one line).
local function transfer_text()
  local first, last_line = vim.fn.line("'<"), vim.fn.line("'>")
  local mode = vim.fn.visualmode()
  -- getregion keeps a multibyte last character whole; '> marks only its first byte.
  local text = table.concat(vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"), { type = mode }), "\n")
  local range = mode == "V" and (" lines %d-%d"):format(first, last_line)
    or (" %d:%d-%d:%d"):format(first, vim.fn.col("'<"), last_line, vim.fn.col("'>"))
  return text, range
end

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
  if not term and (not job or job.exited) then
    return core.notify("Start the agent with " .. core.key("agent"), vim.log.levels.WARN)
  end
  local file = vim.api.nvim_buf_get_name(source)
  if file == "" or vim.bo[source].buftype ~= "" then
    return core.notify("Save the buffer first", vim.log.levels.WARN)
  end
  local root = workspace and workspace.path or opts().cwd
  if not core.inside(file, root) then
    return core.notify(
      workspace and "This file is outside the current task's worktree; switch task tabs before sending"
        or "This file is outside the agent's directory",
      vim.log.levels.WARN
    )
  end
  local path = core.real(file):sub(#core.real(root) + 2)
  -- Only selections read the visual marks: for whole-file sends they may be stale or unset.
  local content, label = table.concat(vim.api.nvim_buf_get_lines(source, 0, -1, false), "\n"), ""
  if visual then content, label = transfer_text() end
  if #content > 100000 then
    return core.notify("Context is larger than 100 KB; send a smaller selection", vim.log.levels.WARN)
  end
  local text = ("File: %s%s (%sbuffer snapshot)\n```%s\n%s\n```\n"):format(
    vim.json.encode(path),
    label,
    vim.bo[source].modified and "unsaved " or "",
    vim.bo[source].filetype,
    content
  )
  -- The channel closes just before on_exit marks a job exited.
  if not pcall(vim.api.nvim_chan_send, job and job.channel or vim.bo[term.buf].channel, M.bracketed(text)) then
    return core.notify("The agent has exited; start it with " .. core.key("agent"), vim.log.levels.WARN)
  end
  if workspace then
    core.show(workspace)
  else
    term:show():focus()
  end
  vim.cmd("startinsert")
end

function M.review()
  local workspace = core.current()
  local job = workspace and core.jobs[workspace.id]
  if not job or job.exited then
    return core.notify("Start the task's agent with " .. core.key("agent") .. " first", vim.log.levels.WARN)
  end
  if not job.model or job.model == "" then
    return core.notify("The agent has not reported its active model yet; inspect its terminal", vim.log.levels.WARN)
  end
  local text = core.agent().review(job.model)
  if not pcall(vim.api.nvim_chan_send, job.channel, M.bracketed(text)) then
    return core.notify("The agent has exited; start it with " .. core.key("agent"), vim.log.levels.WARN)
  end
  core.show(workspace)
  core.notify("Review request pasted into the agent; press Enter there to submit", vim.log.levels.INFO)
end

return M
