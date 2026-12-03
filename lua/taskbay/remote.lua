-- The issue tracker flows: import issues as local tasks (picker, by number, or the open
-- remote workspace) and export a local task as a new issue. Drivers do the tracker work.
local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")

local function imported_map(root)
  local map, dir = {}, root .. "/.tasks"
  if not vim.uv.fs_stat(dir) then return map end
  for name, kind in vim.fs.dir(dir) do
    local digits = (kind == "file" or kind == "link") and name:match("^(%d+)%.json$")
    if digits then
      local ok, meta = pcall(core.read_json, dir .. "/" .. name)
      local origin = ok and type(meta) == "table" and meta.origin
      if type(origin) == "string" and origin ~= "" then
        map[origin] = map[origin] or {}
        table.insert(map[origin], tonumber(digits))
      end
    end
  end
  for _, ids in pairs(map) do table.sort(ids) end
  return map
end

local function issue_target(repo, number, path)
  return {
    source = repo.source,
    host = repo.host,
    repo = repo.repo,
    number = number,
    path = path,
  }
end

local function preview_lines(issue)
  local lines = { "# " .. core.clean(issue.title), "" }
  local meta = {}
  if issue.state then meta[#meta + 1] = "state: " .. issue.state end
  if issue.author then meta[#meta + 1] = "author: @" .. issue.author end
  if issue.labels and #issue.labels > 0 then
    meta[#meta + 1] = "labels: " .. table.concat(issue.labels, ", ")
  end
  if issue.assignees and #issue.assignees > 0 then
    meta[#meta + 1] = "assignees: " .. table.concat(issue.assignees, ", ")
  end
  if issue.milestone then meta[#meta + 1] = "milestone: " .. issue.milestone end
  if issue.comments and issue.comments > 0 then meta[#meta + 1] = "comments: " .. issue.comments end
  if #meta > 0 then
    lines[#lines + 1] = "> " .. table.concat(meta, "  ·  ")
    lines[#lines + 1] = ""
  end
  local body = issue.body and vim.trim(issue.body) ~= ""
    and vim.split(issue.body, "\n", { plain = true }) or { "_No description._" }
  return vim.list_extend(lines, body)
end

local function picker_title(repo, remote, items, query, limit, opts)
  local tags = {}
  if opts.assignee then tags[#tags + 1] = opts.assignee end
  if opts.state == "all" then tags[#tags + 1] = "all" end
  if query and query ~= "" then tags[#tags + 1] = 'search: "' .. core.clean(query) .. '"' end
  local suffix = #tags > 0 and (" (" .. table.concat(tags, ", ") .. ")") or ""
  if #items == 0 then
    local empty = (query and query ~= "" or opts.assignee or opts.state == "all")
      and "No matching issues / " or "No open issues / "
    return empty .. repo.repo .. suffix
  end
  local count = #items >= limit and (limit .. "+") or #items
  return ("%s / Import %s Issues%s [%s]"):format(repo.repo, remote.title, suffix, count)
end

-- Import remote issues as local tasks without starting agents.
function M.import_picker(repository, query, limit, opts)
  if not core.require_remote() then return end
  local root = repository and repository.root or core.root()
  limit, opts = limit or 50, opts or {}
  core.task(function()
    local repo = repository or core.repository(root, core.settings().remote)
    local remote = tasks.driver(repo)
    local items = tasks.list(repo, query, limit, opts)
    local imported = imported_map(repo.root)
    for _, issue in ipairs(items) do
      local labels = issue.labels or {}
      local dup = imported[tasks.identity(issue_target(repo, issue.number))]
      issue.text = remote.glyph .. " " .. ("%d %s"):format(issue.number, core.clean(issue.title))
        .. (#labels > 0 and ("  [" .. table.concat(labels, ", ") .. "]") or "")
        .. (issue.state == "closed" and "  (closed)" or "")
        .. (dup and ("  (imported #" .. table.concat(dup, ", #") .. ")") or "")
    end
    local title = picker_title(repo, remote, items, query, limit, opts)
    -- Ctrl-o opens the issue under the cursor as a draft (Tab there opens Fields); nothing starts.
    local function open_issue(picker)
      local issue = picker:current()
      if not issue then return end
      picker:close()
      require("taskbay.editor").open(issue_target(repo, issue.number, repo.root))
    end
    local function show_issue(ctx, issue)
      ctx.preview:set_lines(preview_lines(issue))
      ctx.preview:highlight({ ft = "markdown" })
    end
    Snacks.picker({
      title = " " .. title .. " ",
      items = items,
      show_empty = true,
      format = "text",
      preview = function(ctx)
        local item = ctx.item
        ctx.preview:reset()
        if not item then return end
        ctx.preview:set_title((" #%d %s "):format(item.number, core.clean(item.title)))
        if item._detail then return show_issue(ctx, item._detail) end
        ctx.preview:set_lines({ "# " .. core.clean(item.title), "", "Loading issue..." })
        ctx.preview:highlight({ ft = "markdown" })
        vim.defer_fn(function()
          if ctx.picker.closed or ctx.picker:current() ~= item or not ctx.preview.win:valid() then return end
          core.task(function()
            local ok, issue = pcall(tasks.get, issue_target(repo, item.number, repo.root))
            if ctx.picker.closed or ctx.picker:current() ~= item or not ctx.preview.win:valid() then return end
            if not ok then
              ctx.preview:set_lines({ "Failed to load issue:", core.clean(tostring(issue)) })
              return
            end
            item._detail = issue
            show_issue(ctx, issue)
          end)
        end, 120)
      end,
      layout = {
        layout = {
          box = "horizontal",
          width = 0,
          height = 0.85,
          {
            box = "vertical",
            width = vim.o.columns < 100 and 0.45 or 0.4,
            border = true,
            title = "{title}",
            { win = "input", height = 1, border = "bottom" },
            { win = "list", border = "none" },
          },
          {
            win = "preview",
            title = "{preview}",
            border = true,
            footer = (" Enter import  Tab select  C-o view  C-s search  %s  %s  C-l more "):format(
              opts.assignee and "C-a everyone" or "C-a mine",
              opts.state == "all" and "C-t open" or "C-t all"
            ),
            footer_pos = "center",
          },
        },
      },
      confirm = function(picker)
        local selected = picker:selected({ fallback = true })
        picker:close()
        if #selected == 0 then return end
        M.import_issues(repo, selected)
      end,
      actions = {
        view_issue = open_issue,
        server_search = function(picker)
          picker:close()
          core.task(function()
            local search = core.input(remote.title .. " issue search: ", query or "")
            if search then M.import_picker(repo, search, limit, opts) end
          end)
        end,
        toggle_mine = function(picker)
          picker:close()
          M.import_picker(repo, query, limit, {
            assignee = not opts.assignee and "@me" or nil, state = opts.state,
          })
        end,
        toggle_state = function(picker)
          picker:close()
          M.import_picker(repo, query, limit, {
            assignee = opts.assignee, state = opts.state ~= "all" and "all" or nil,
          })
        end,
        more_issues = function(picker)
          picker:close()
          M.import_picker(repo, query, limit + 50, opts)
        end,
      },
      win = {
        preview = { wo = { wrap = true, linebreak = true } },
        input = {
          keys = {
            ["<C-s>"] = { "server_search", mode = { "n", "i" } },
            ["<C-a>"] = { "toggle_mine", mode = { "n", "i" } },
            ["<C-t>"] = { "toggle_state", mode = { "n", "i" } },
            ["<C-l>"] = { "more_issues", mode = { "n", "i" } },
            ["<C-o>"] = { "view_issue", mode = { "n", "i" } },
          },
        },
      },
    })
  end)
end

local copying = false
local function copy_task(fn)
  return core.task(function()
    assert(not copying, "A task copy is already in progress")
    copying = true
    local ok, err = pcall(fn)
    copying = false
    if not ok then error(err, 0) end
  end)
end

-- Copy remote issues into the local .tasks store after confirmation. The tracker's
-- own issue data goes verbatim into the sidecar, so nothing from the original is dropped.
local function meta_for_issue(origin, issue, existing)
  local meta = vim.deepcopy(existing or {})
  meta.origin = origin
  meta.labels = issue.labels or {}
  meta.assignees = issue.assignees or {}
  meta.milestone = issue.milestone
  meta.state = issue.state
  meta.relations = meta.relations or {}
  meta.synced = { title = issue.title, body = issue.body or "" }
  meta.details = {
    author = issue.author,
    created_at = issue.created_at,
    updated_at = issue.updated_at,
    closed_at = issue.closed_at,
    comments = issue.comments,
  }
  meta.issue = issue.raw -- the tracker's verbatim data; the fields above are editable views
  return meta
end

local function local_target_for(local_repo, number)
  return {
    source = "local",
    task_root = local_repo.root,
    repo = local_repo.repo,
    host = "local",
    number = number,
    path = local_repo.root,
  }
end

local function unique_items(repo, items, imported)
  local fresh, skipped, seen = {}, {}, {}
  for _, item in ipairs(items) do
    if not seen[item.number] then
      seen[item.number] = true
      local origin = tasks.identity(issue_target(repo, item.number))
      if imported[origin] then
        skipped[#skipped + 1] = { number = item.number, local_ids = imported[origin] }
      else
        fresh[#fresh + 1] = item
      end
    end
  end
  return fresh, skipped
end

local function import_now(repo, items)
  local root = repo.root or (items[1] and items[1].path) or core.root()
  local local_repo = core.repository(root, "local")
  local imported = imported_map(local_repo.root)
  local fresh, skipped = unique_items(repo, items, imported)
  if #fresh == 0 then
    if #skipped == 1 then
      local ids = skipped[1].local_ids
      require("taskbay.editor").open(local_target_for(local_repo, ids[1]))
      core.notify(("#%d is already imported as local #%s"):format(skipped[1].number, table.concat(ids, ", #")),
        vim.log.levels.WARN)
    else
      core.notify(("All %d selected issues are already imported"):format(#skipped), vim.log.levels.WARN)
    end
    return
  end
  local fetched = {}
  for _, item in ipairs(fresh) do
    fetched[#fetched + 1] = {
      number = item.number,
      issue = item._detail or tasks.get(issue_target(repo, item.number, root)),
    }
  end
  local what = #fetched == 1
      and ("%s issue #%d in %s?"):format(tasks.driver(repo).title, fetched[1].number, repo.repo)
    or (#fetched .. " issues in " .. repo.repo .. "?")
  local skipped_note = ""
  if #skipped > 0 then
    local parts = {}
    for _, entry in ipairs(skipped) do
      parts[#parts + 1] = ("#%d (local #%s)"):format(entry.number, table.concat(entry.local_ids, ", #"))
    end
    skipped_note = "\n\nSkipping already imported: " .. table.concat(parts, ", ")
  end
  local destination = vim.fn.fnamemodify(local_repo.root, ":~") .. "/.tasks/?"
  if core.choose({ "Cancel", "Import as local task" }, "Copy " .. what .. " into " .. destination .. skipped_note)
    ~= "Import as local task"
  then
    return
  end
  local last
  for _, entry in ipairs(fetched) do
    local issue = entry.issue
    local origin = tasks.identity(issue_target(repo, entry.number))
    local imported_task = tasks.create(local_repo, issue.title, issue.body)
    tasks.set_meta(imported_task, meta_for_issue(origin, issue))
    last = imported_task
  end
  if last then require("taskbay.editor").open(last) end
  core.changed()
  core.notify(("Imported %d issue(s) as local tasks; original issue data is in each task's metadata")
    :format(#fetched), vim.log.levels.INFO)
end

local function reload_synced_buffer(old_path, target)
  local buf = vim.fn.bufnr(old_path)
  if buf < 0 or not vim.api.nvim_buf_is_loaded(buf) then return end
  local new_path = tasks.file(target)
  vim.b[buf].taskbay_renaming = true
  -- A failed reload must not leave the flag set: later saves would skip rename and refresh.
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    if new_path ~= old_path then vim.cmd("silent keepalt file " .. vim.fn.fnameescape(new_path)) end
    vim.cmd("silent edit!")
  end)
  vim.b[buf].taskbay_renaming = false
  assert(ok, err)
  local info = vim.b[buf].taskbay_task
  if info then
    info.target.task_file, info.target.title = target.task_file, target.title
    vim.b[buf].taskbay_task = info
  end
  require("taskbay.fields").decorate(buf, target)
end

local function sync_existing(local_repo, local_id, origin, issue)
  local target = local_target_for(local_repo, local_id)
  local existing = tasks.get(target)
  target.task_file = existing.task_file
  local old_meta = existing.meta or {}
  local next_meta = meta_for_issue(origin, issue, old_meta)
  local remote_title, remote_body = issue.title, issue.body or ""
  local local_title, local_body = existing.title, existing.body or ""
  local text_updated, conflict = false, false
  if local_title ~= remote_title or local_body ~= remote_body then
    local buf = vim.fn.bufnr(existing.url)
    local dirty = buf >= 0 and vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified
    -- Sidecars from before v0.2.0 lack a synced baseline; the issue snapshot taken at import is one.
    -- With no baseline at all the local text is kept: it may hold edits.
    local raw = type(old_meta.issue) == "table" and type(old_meta.issue.title) == "string" and old_meta.issue or nil
    local synced = old_meta.synced
      or (raw and { title = (raw.title:gsub("\r", "")), body = ((raw.body or ""):gsub("\r\n", "\n")) }) or nil
    local local_edited = not synced or local_title ~= synced.title or local_body ~= synced.body
    if dirty or local_edited then
      next_meta.synced = synced
      conflict = not synced or remote_title ~= synced.title or remote_body ~= synced.body
    else
      tasks.update(target, remote_title, remote_body)
      target.title = core.clean(remote_title)
      reload_synced_buffer(existing.url, target)
      local progress = tasks.actions({ body = remote_body })
      for _, workspace in pairs(core.workspaces) do
        if tasks.identity(workspace) == tasks.identity(target) then
          workspace.title, workspace.task_file = target.title, target.task_file
          workspace.actions_done, workspace.actions_total = progress.done, progress.total
          core.save(workspace)
        end
      end
      text_updated = true
    end
  end
  local meta_changed = not vim.deep_equal(old_meta, next_meta)
  if meta_changed then tasks.set_meta(target, next_meta) end
  return text_updated or meta_changed, conflict
end

-- Sync remote issues (all states by default) into local .tasks/ without duplicating existing ones.
function M.sync_issues(repository, opts)
  opts = opts or {}
  local root = repository and repository.root or core.root()
  if opts.enable and not core.settings().remote_enabled then require("taskbay.ui").toggle_remote() end
  if not core.require_remote() then return end
  local state = opts.state or "all"
  return copy_task(function()
    assert(state == "all" or state == "open" or state == "closed",
      "Sync state must be all, open or closed")
    local repo = repository or core.repository(root, core.settings().remote)
    local remote = tasks.driver(repo)
    local items = tasks.list(repo, nil, 1000, { state = state, full = true })
    if #items == 0 then
      core.notify(("No %s issues in %s"):format(remote.title, repo.repo), vim.log.levels.INFO)
      return
    end
    table.sort(items, function(a, b) return a.number < b.number end)
    local local_repo = core.repository(repo.root, "local")
    local imported = imported_map(local_repo.root)
    local fresh, existing = unique_items(repo, items, imported)
    local destination = vim.fn.fnamemodify(local_repo.root, ":~") .. "/.tasks/?"
    local prompt = ("Sync %d %s %s into %s\n\n%d new to import, %d existing to check for updates."):format(
      #fresh + #existing,
      remote.title,
      (#fresh + #existing) == 1 and "issue" or "issues",
      destination,
      #fresh,
      #existing
    )
    if core.choose({ "Cancel", "Sync issues" }, prompt) ~= "Sync issues" then return end
    local created_count, updated_count, unchanged_count, conflict_count = 0, 0, 0, 0
    local failures = {}
    local seen = {}
    for _, item in ipairs(items) do
      -- One broken task (a task file deleted outside Taskbay) is reported; the rest still sync.
      local synced, sync_error = pcall(function()
      if not seen[item.number] then
        seen[item.number] = true
        local issue = item.body ~= nil and item or tasks.get(issue_target(repo, item.number, repo.root))
        local origin = tasks.identity(issue_target(repo, item.number))
        if not imported[origin] then
          local created = tasks.create(local_repo, issue.title, issue.body)
          tasks.set_meta(created, meta_for_issue(origin, issue))
          imported[origin] = { created.number }
          created_count = created_count + 1
        else
          local updated, conflict = sync_existing(local_repo, imported[origin][1], origin, issue)
          if conflict then conflict_count = conflict_count + 1 end
          if updated then
            updated_count = updated_count + 1
          elseif not conflict then
            unchanged_count = unchanged_count + 1
          end
        end
      end
      end)
      if not synced then failures[#failures + 1] = "#" .. item.number .. ": " .. tostring(sync_error) end
    end
    core.changed()
    if #failures > 0 then
      core.notify(("Could not sync %d %s issue(s):\n%s"):format(#failures, remote.title, table.concat(failures, "\n")))
    end
    if created_count == 0 and updated_count == 0 and conflict_count == 0 then
      core.notify(("All %d %s issues are already in sync"):format(unchanged_count, remote.title), vim.log.levels.INFO)
      return
    end
    local extra = conflict_count > 0 and (", %d kept local edits"):format(conflict_count) or ""
    core.notify(("Synced %s issues: %d imported, %d updated, %d unchanged%s")
      :format(remote.title, created_count, updated_count, unchanged_count, extra), vim.log.levels.INFO)
  end)
end

function M.import_issues(repo, items)
  return copy_task(function() import_now(repo, items) end)
end

local function resolve_target(spec, root)
  local text = vim.trim(tostring(spec))
  local number = text:match("^#?(%d+)$")
  if number then
    local id = tonumber(number)
    assert(tasks.valid_id(id), "Enter a positive issue number")
    return core.repository(root, core.settings().remote), id
  end
  local host, slug, url_number, tail = text:match("^https?://([^/]+)/([^/]+/[^/]+)/issues/(%d+)(.*)$")
  if host and (tail == "" or tail:match("^[/#?]")) then
    local id = tonumber(url_number)
    assert(tasks.valid_id(id), "Enter a positive issue number")
    local repo = core.repository(root, core.settings().remote)
    assert(host == repo.host and slug == repo.repo,
      ("Issue URL belongs to %s/%s, not %s/%s"):format(host, slug, repo.host, repo.repo))
    return repo, id
  end
  error("Enter a positive issue number or " .. core.remote().title .. " issue URL", 0)
end

-- Import by number or URL (:TaskbayImport 42, or from an open remote issue workspace); without
-- one, pick from the repository's open issues instead. Pass enable = true (:TaskbayImport!) to
-- enable the integration on demand.
function M.import_task(number, enable)
  local current = core.current()
  local root = core.root()
  if enable and not core.settings().remote_enabled then require("taskbay.ui").toggle_remote() end
  if not core.require_remote() then return end
  if not number and current and current.source ~= "local" then
    return copy_task(function()
      import_now({ source = current.source, repo = current.repo, host = current.host }, { current })
    end)
  end
  if number then
    return copy_task(function()
      local repo, id = resolve_target(number, root)
      import_now(repo, { { number = id } })
    end)
  end
  return M.import_picker()
end

function M.export_task(target)
  if not core.require_remote() then return end
  target = target or (vim.b.taskbay_task and vim.b.taskbay_task.target) or core.current()
  return copy_task(function()
    assert(target and target.source == "local", "Open a local task or activate its workspace before exporting")
    local repo = core.repository(target.task_root, core.settings().remote)
    local path = tasks.file(target)
    local buf = vim.fn.bufnr(path)
    if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then require("taskbay.editor").save(buf) end
    local task = tasks.get(target)
    local action = "Create " .. core.remote().title .. " issue"
    if core.choose({ "Cancel", action },
      "Publish " .. tasks.label(target) .. " as a NEW issue in " .. repo.host .. "/" .. repo.repo .. "?")
      ~= action then return end
    local current_task = tasks.get(target)
    assert(current_task.title == task.title and current_task.body == task.body
      and (buf < 0 or not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].modified),
      "Local task changed during confirmation; review it and export again")
    local created = tasks.create(repo, task.title, task.body)
    -- The issue exists now: whatever happened to the task meanwhile, report its URL.
    -- A task that already has an origin keeps that link.
    local linked = pcall(function()
      local meta = tasks.get_meta(target)
      if meta.origin then return end
      meta.origin = tasks.identity(created)
      meta.synced = { title = task.title, body = task.body or "" }
      tasks.set_meta(target, meta)
    end)
    core.notify("Created " .. tasks.label(created) .. ": " .. created.url
      .. (linked and "" or " (the local task is gone, so it was not linked)"), vim.log.levels.INFO)
  end)
end

return M
