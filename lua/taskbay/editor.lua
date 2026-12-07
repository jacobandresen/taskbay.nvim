local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")
local fields = require("taskbay.fields")
local publishing = {}

local identity, fetch, read = tasks.identity, tasks.get, core.read
-- A file's contents, or nil when it does not exist.
local function contents(path) return vim.uv.fs_stat(path) and read(path) end

function M.read_baseline(path)
  assert(path and vim.uv.fs_stat(path), "Draft baseline is missing; use :TaskbayReload to reload explicitly")
  local ok, data = pcall(core.read_json, path)
  assert(ok and type(data) == "table" and not vim.islist(data) and type(data.target) == "table",
    "Draft baseline is corrupt; use :TaskbayReload to reload explicitly")
  return data
end

local function paths(target)
  if target.source == "local" then return tasks.file(target) end
  local id = vim.fn.sha256(identity(target))
  local directory = core.settings().state_dir .. "/issue-drafts/" .. id
  return directory .. "/issue.md", directory .. "/baseline.json"
end
M.paths = paths -- also used by the Fields tab for remote draft baselines

local function refresh(target, title, body)
  local progress = body and tasks.actions({ body = body }) or nil
  for _, workspace in ipairs(core.workspaces_of(target)) do
    workspace.title = core.clean(title)
    if progress then workspace.actions_done, workspace.actions_total = progress.done, progress.total end
    core.save(workspace)
    core.task(function() core.refresh(workspace) end) -- renames the worktree after the title
  end
  core.changed()
end

-- Point a task buffer's draft info at the renamed or retitled target.
function M.retarget(buf, values)
  local info = vim.b[buf].taskbay_task
  if info then
    info.target = vim.tbl_extend("force", info.target, values)
    vim.b[buf].taskbay_task = info
  end
end

-- Runs fn in buf with the BufWritePost rename and refresh suspended; returns pcall's results.
-- A failure must not leave the flag set: later saves would skip rename and refresh.
function M.quietly(buf, fn)
  vim.b[buf].taskbay_renaming = true
  local ok, err = pcall(vim.api.nvim_buf_call, buf, fn)
  vim.b[buf].taskbay_renaming = false
  return ok, err
end

-- Pick up on-disk changes, then write pending buffer edits.
function M.save(buf)
  vim.api.nvim_buf_call(buf, function()
    vim.cmd("checktime")
    vim.cmd("silent update")
  end)
end

local function draft(buf)
  assert(vim.api.nvim_buf_is_valid(buf), "Task buffer was closed")
  local info = vim.b[buf].taskbay_task
  assert(info, "Open a task with " .. core.key("task") .. " first")
  return info
end

-- After a save that changed the title: rename the file, then point the buffer, its draft info
-- and any workspace at the new name. The buffer keeps its undo history.
local function follow_rename(buf, target)
  local name, old = tasks.rename(target)
  if not old then return end
  target.task_file = name
  M.retarget(buf, { task_file = name })
  for _, workspace in ipairs(core.workspaces_of(target)) do
    workspace.task_file = name
    core.save(workspace)
  end
  local path = tasks.file(target)
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local ok, err = M.quietly(buf, function()
      core.rename_buffer(buf, path)
      if not vim.bo[buf].modified then vim.cmd("silent write!") end -- clears "not edited" unless edited meanwhile
    end)
    if not ok then vim.notify("Cannot save renamed task file: " .. tostring(err), vim.log.levels.ERROR) end
  end)
  core.notify("Renamed task file to " .. name, vim.log.levels.INFO)
end

local function attach_local_autosave(buf, target)
  local group = core.buffer_group("taskbay_task_", buf)
  -- Renamed elsewhere meanwhile (another editor, a sync): write to the task's current file rather
  -- than make a second file with its number, which would block creating tasks.
  vim.api.nvim_create_autocmd("BufWritePre", {
    group = group,
    buffer = buf,
    callback = function()
      local name = vim.api.nvim_buf_get_name(buf)
      local ok, path = pcall(tasks.file, target)
      if vim.uv.fs_lstat(name) or not ok or path == name then return end
      target.task_file = vim.fs.basename(path)
      M.retarget(buf, { task_file = target.task_file })
      core.rename_buffer(buf, path)
      core.notify("The task file was renamed to " .. target.task_file .. " meanwhile; saved there", vim.log.levels.WARN)
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    buffer = buf,
    callback = function()
      if vim.b[buf].taskbay_renaming then return end
      core.task(function()
        follow_rename(buf, target)
        local current = fetch(target)
        target.title = core.clean(current.title)
        M.retarget(buf, { title = target.title })
        refresh(target, current.title, current.body)
        fields.decorate(buf, target)
        for _, workspace in ipairs(core.workspaces_of(target)) do
          -- Only when the agent's copy is stale: a save without changes says nothing.
          if workspace.started and workspace.task_sha ~= core.task_hash(current) then
            local job = core.jobs[workspace.id]
            core.notify(tasks.label(workspace) .. ": " .. (job and not job.exited
              and "the agent still has the old text; R in " .. core.key("panel") .. " restarts with it"
              or "p in " .. core.key("panel") .. " resumes with the new text"), vim.log.levels.INFO)
          end
        end
      end)
    end,
  })
end

function M.open(target, reload)
  target = target or core.current() or (vim.b.taskbay_task and vim.b.taskbay_task.target)
  if not target then
    return core.notify("Choose a task in " .. core.key("panel") .. " first", vim.log.levels.WARN)
  end
  core.task(function()
    local path, baseline = paths(target)
    local local_task = target.source == "local"
    local previous = contents(path)
    local buf = core.find_buffer(path)
    local tick = buf >= 0 and vim.api.nvim_buf_get_changedtick(buf)
    if reload then
      local from = local_task and " from disk?" or (" from " .. tasks.driver(target).title .. "?")
      local prompt = "Discard buffer edits and reload " .. identity(target) .. from
      if core.choose({ "Cancel", "Replace local draft" }, prompt) ~= "Replace local draft" then return end
    end
    local fetched = not local_task and (reload or not vim.uv.fs_stat(path))
    if fetched then
      local issue = fetch(target)
      assert(buf < 0 or vim.api.nvim_buf_get_changedtick(buf) == tick,
        "Draft changed while fetching; no local edits were replaced")
      assert(contents(path) == previous,
        "Draft changed on disk while fetching; no local edits were replaced")
      core.write(path, tasks.text(issue.title, issue.body))
      -- The full issue snapshot (labels, assignees, milestone, comments, ...)
      -- stays in the local baseline: editing or publishing the draft never
      -- drops information from the original issue.
      core.write(assert(baseline), vim.json.encode({
        target = target, title = issue.title, body = issue.body or "", url = issue.url, issue = issue,
      }))
    end
    if local_task then fetch(target) end -- fails early on a missing or unreadable task file
    if (reload or fetched) and buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_call(buf, function() vim.cmd("silent edit!") end)
    end
    local info = local_task and { target = target } or M.read_baseline(baseline)
    assert(identity(info.target) == identity(target), "Task identity does not match")
    info.target = target
    buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    vim.b[buf].taskbay_task = info
    vim.bo[buf].buflisted = true
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].autoread = true
    vim.api.nvim_buf_call(buf, function() vim.cmd("checktime") end)
    -- Stay in the task's own tab even when the file is still shown where it was written.
    core.code_window() -- from the agent: its code window, not a third column
    local tab = vim.api.nvim_get_current_tabpage()
    local windows = vim.tbl_filter(function(win) return vim.api.nvim_win_get_tabpage(win) == tab end,
      vim.fn.win_findbuf(buf))
    if #windows > 0 then
      vim.api.nvim_set_current_win(windows[1])
    elseif vim.b.snacks_main and vim.bo.buftype == "nofile" then
      vim.api.nvim_win_set_buf(0, buf)
    else
      vim.cmd("botright vsplit")
      vim.api.nvim_win_set_buf(0, buf)
    end
    -- Two tabs: Task (this buffer: title, body, relations) and Fields.
    local driver = tasks.driver(target)
    core.winbar(buf, local_task
        and (" \u{f0f6} Task  ·  :write save  ·  Tab fields  ·  " .. core.key("revise")
          .. " revise  ·  " .. core.key("panel") .. " panel ")
      or (" " .. driver.glyph .. " " .. driver.title .. " draft #" .. target.number .. "  ·  :write save  ·  Tab fields  ·  "
        .. core.key("publish") .. " publish  ·  " .. core.key("revise") .. " revise "))
    if local_task then
      attach_local_autosave(buf, target)
      vim.keymap.set("n", core.settings().keys.publish, function()
        core.notify("Local tasks save with :write; e in " .. core.key("panel") .. " exports one as a new issue",
          vim.log.levels.INFO)
      end, { buffer = buf, desc = "Publish (Drafts Only)" })
    else
      vim.keymap.set("n", core.settings().keys.publish, function() M.publish(buf) end,
        { buffer = buf, desc = "Publish Issue Draft (Confirm)" })
    end
    -- Tab flips to the Fields tab; Tab there flips back.
    vim.keymap.set("n", "<Tab>", function() fields.open(target) end,
      { buffer = buf, nowait = true, desc = "Fields Tab" })
    vim.keymap.set("n", core.settings().keys.revise, function() M.agent(buf) end,
      { buffer = buf, desc = "Ask the Agent to Edit Task" })
    -- Last: the buffer is fully wired even if its metadata cannot be shown.
    fields.decorate(buf, target)
  end)
end

-- Field changes made in the Fields tab of a remote draft, compared against the
-- normalised issue snapshot, as the driver's update() changes; nil when the Fields
-- tab has not touched anything. A milestone of "" clears it.
function M.field_diffs(overlay, issue)
  if not overlay then return nil end
  issue = issue or {}
  -- The values of list a missing from list b.
  local function missing(a, b)
    return vim.tbl_filter(function(value) return not vim.tbl_contains(b or {}, value) end, a or {})
  end
  local diffs = {
    add_labels = missing(overlay.labels, issue.labels), remove_labels = missing(issue.labels, overlay.labels),
    add_assignees = missing(overlay.assignees, issue.assignees),
    remove_assignees = missing(issue.assignees, overlay.assignees),
    milestone = (overlay.milestone or "") ~= (issue.milestone or "") and (overlay.milestone or "") or nil,
    state = (overlay.state or "open") ~= (issue.state or "open") and overlay.state or nil,
  }
  local untouched = #diffs.add_labels + #diffs.remove_labels + #diffs.add_assignees + #diffs.remove_assignees == 0
  if untouched and not diffs.milestone and not diffs.state then return nil end
  return diffs
end

-- Human summary of a field diff for the publish confirmation.
function M.field_changes(diffs)
  local changes = {}
  for _, list in ipairs({ { "add_labels", "+label " }, { "remove_labels", "-label " },
    { "add_assignees", "+assignee " }, { "remove_assignees", "-assignee " } }) do
    for _, value in ipairs(diffs[list[1]] or {}) do changes[#changes + 1] = list[2] .. value end
  end
  if diffs.milestone then
    changes[#changes + 1] = "milestone " .. (diffs.milestone == "" and "(none)" or diffs.milestone)
  end
  if diffs.state then changes[#changes + 1] = "state " .. diffs.state end
  return changes
end

function M.publish(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  core.task(function()
    core.serial(publishing, buf, "Issue draft is already being published", function()
      local info = draft(buf)
      assert(info.target.source ~= "local", "Local tasks save with :write; there is nothing to publish")
      -- Fields edited after this buffer was opened live in the baseline; pick
      -- them (and the current snapshot reference) up before diffing.
      local path, baseline = paths(info.target)
      assert(baseline, "Remote draft baseline path is missing")
      if vim.uv.fs_stat(baseline) then
        local fresh = M.read_baseline(baseline)
        info.issue, info.fields = fresh.issue or info.issue, fresh.fields
      end
      M.save(buf)
      local task = tasks.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      local title, body = task.title, task.body
      local diffs = M.field_diffs(info.fields, info.issue)
      local action = diffs and "Publish title, body and fields" or "Publish title and body"
      local saved = read(path)
      -- Fields saved during the confirmation live in the baseline; they must not be published stale
      -- or overwritten below.
      local fields_saved = contents(baseline)
      if core.choose({ "Cancel", action },
        "Publish this draft to " .. identity(info.target) .. "?"
          .. (diffs and ("\nFields: " .. table.concat(M.field_changes(diffs), ", ")) or "")) ~= action then return end
      local current = fetch(info.target)
      assert(current.title == info.title and (current.body or "") == info.body,
        "Issue changed on " .. tasks.driver(info.target).title
          .. "; publishing was blocked. Review it and use :TaskbayReload before retrying")
      assert(vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified and read(path) == saved
        and contents(baseline) == fields_saved,
        "Draft changed during confirmation; review it and publish again")
      local function record()
        info.title, info.body = title, body
        -- Fields saved while the update ran are newer than the ones sent: they stay for the next publish.
        if contents(baseline) ~= fields_saved then info.fields = M.read_baseline(baseline).fields end
        core.write(baseline, vim.json.encode(info))
        if vim.api.nvim_buf_is_valid(buf) then vim.b[buf].taskbay_task = info end
      end
      local updated, update_error = pcall(tasks.update, info.target, title, body, diffs)
      if not updated then
        -- Part of the update may have arrived (gh edits the text and changes the state in
        -- separate calls). Record what did, keeping the fields, so a retry sends the rest.
        local now = fetch(info.target)
        if now.title == title and (now.body or "") == body then record() end
        error(update_error, 0)
      end
      info.issue = vim.tbl_extend("force", info.issue or {}, { title = title, body = body })
      if info.fields then
        for _, key in ipairs({ "labels", "assignees", "milestone", "state", "relations" }) do
          info.issue[key] = info.fields[key]
        end
      end
      info.fields = nil -- pushed; the next Fields edit starts from the current issue
      record()
      refresh(info.target, title)
      core.notify("Published " .. identity(info.target), vim.log.levels.INFO)
    end)
  end)
end

function M.agent(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  core.task(function()
    local info = draft(buf)
    local workspace = core.current()
    if not (workspace and identity(workspace) == identity(info.target)) then
      local started = #core.workspaces_of(info.target) > 0
      error(started and ("Switch to this task's tab first (Enter in " .. core.key("panel") .. ")")
        or ("Start this task from " .. core.key("panel") .. " first"), 0)
    end
    local job = core.jobs[workspace.id]
    assert(job and not job.exited, "Start the agent first (" .. core.key("agent") .. ")")
    if core.prompting(job) then
      core.show(workspace)
      error("The agent is asking a question in its terminal; answer it first", 0)
    end
    local request = core.input("How should the agent revise this task? ", "")
    if not request or vim.trim(request) == "" then
      return core.notify("No revision request entered; nothing was sent to the agent", vim.log.levels.WARN)
    end
    draft(buf)
    assert(core.jobs[workspace.id] == job and not job.exited, "The task's agent stopped; no request was sent")
    M.save(buf)
    local path = paths(info.target)
    local prompt = (info.target.source == "local" and "Edit only the local task file at "
      or "Edit only the local issue draft at ") .. vim.json.encode(path)
      .. " for " .. identity(info.target) .. ". The first line is a '# Title' heading, followed by a blank line "
      .. "and the Markdown task body. Read the existing file first. Do not publish the issue, "
      .. "run issue tracker commands (gh, glab, ...), change other repository files, or delegate this task. "
      .. "Leave the revised draft for human review in Neovim.\nRequested revision:\n" .. request
    assert(core.paste(workspace, prompt), "The agent is busy with a question or has stopped; nothing was sent")
    core.show(workspace)
    core.notify("Draft revision pasted into the agent; press Enter there to submit", vim.log.levels.INFO)
  end)
end

function M.compose(repo, on_created)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "acwrite", "hide", false
  vim.bo[buf].filetype = "markdown"
  local name = "task://new/" .. buf
  vim.api.nvim_buf_set_name(buf, name)
  -- New tasks start with an Actions checklist: the agent works through and keeps it current.
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# ", "", "## Actions", "", "- [ ] " })
  core.code_window()
  vim.api.nvim_win_set_buf(0, buf)
  core.winbar(buf, " \u{f0f6} New task  ·  :write creates  ·  " .. core.key("panel") .. " starts ")
  local write
  write = vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function(event)
      core.task(function()
        if event.match ~= name then
          vim.api.nvim_buf_set_name(buf, name)
          error("Use :write without a filename; the task filename is allocated automatically")
        end
        local task = tasks.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
        local target = tasks.create(repo, task.title, task.body)
        vim.api.nvim_del_autocmd(write)
        vim.bo[buf].buftype = ""
        core.rename_buffer(buf, tasks.file(target))
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent edit!") end)
        M.open(target)
        core.notify("Created " .. tasks.label(target), vim.log.levels.INFO)
        require("taskbay.ui").task_created(target)
        -- After the write: Neovim puts back the window BufWriteCmd started in once it returns.
        if on_created then vim.schedule(function() on_created(target) end) end
      end)
    end,
  })
  vim.api.nvim_win_set_cursor(0, { 1, 2 })
  vim.schedule(function()
    if vim.api.nvim_get_current_buf() == buf then vim.cmd("startinsert!") end
  end)
end

return M
