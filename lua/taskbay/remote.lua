-- The issue tracker flows: import issues as local tasks (picker, by number, or the open
-- remote workspace) and export a local task as a new issue. Drivers do the tracker work.
local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")

local function imported_map(root)
  local map, dir = {}, root .. "/.tasks"
  if not vim.uv.fs_stat(dir) then return map end
  for name, kind in vim.fs.dir(dir) do
    local id = (kind == "file" or kind == "link") and tonumber(name:match("^(%d+)%.json$"))
    if id and tasks.valid_id(id) then
      local ok, meta = pcall(core.read_json, dir .. "/" .. name)
      local origin = ok and type(meta) == "table" and not vim.islist(meta) and meta.origin
      if type(origin) == "string" and origin ~= "" then
        map[origin] = map[origin] or {}
        table.insert(map[origin], id)
      end
    end
  end
  for _, ids in pairs(map) do table.sort(ids) end
  return map
end

local function issue_target(repo, number, path)
  return { source = repo.source, host = repo.host, repo = repo.repo, number = number, path = path }
end

local function preview_lines(issue)
  local lines = { "# " .. core.clean(issue.title), "" }
  local meta = {}
  if issue.state then meta[#meta + 1] = "state: " .. issue.state end
  if issue.author then meta[#meta + 1] = "author: @" .. issue.author end
  for _, key in ipairs({ "labels", "assignees" }) do
    if issue[key] and #issue[key] > 0 then meta[#meta + 1] = key .. ": " .. table.concat(issue[key], ", ") end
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
      issue.text = remote.glyph .. " " .. (dup and "\u{2713} " or "") .. ("%d %s"):format(issue.number, core.clean(issue.title))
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
    -- The picker again, with another limit or filter.
    local function reopen(l, o) return function(picker) picker:close() M.import_picker(repo, query, l, o) end end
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
        -- The user moved on or closed the picker: the preview is no longer this item's.
        local function stale()
          return ctx.picker.closed or ctx.picker:current() ~= item or not ctx.preview.win:valid()
        end
        vim.defer_fn(function()
          if stale() then return end
          core.task(function()
            local ok, issue = pcall(tasks.get, issue_target(repo, item.number, repo.root))
            if stale() then return end
            if not ok then
              ctx.preview:set_lines({ "Failed to load issue:", core.clean(tostring(issue)) })
              return
            end
            item._detail = issue
            show_issue(ctx, issue)
          end)
        end, 120)
      end,
      layout = core.picker_layout(vim.o.columns < 100 and 0.45 or 0.4, 0.85,
        (" Enter import  Tab select  C-o view  C-s search  %s  %s%s "):format(
          opts.assignee and "C-a everyone" or "C-a mine",
          opts.state == "all" and "C-t open" or "C-t all",
          #items >= limit and "  C-l more" or "" -- only when the list may go on
        )),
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
          -- Once the picker has left Insert mode, or the first keys typed go to it.
          vim.schedule(function()
            core.task(function()
              local search = core.input(remote.title .. " issue search: ", query or "")
              if search then M.import_picker(repo, search, limit, opts) end
            end)
          end)
        end,
        toggle_mine = reopen(limit, { assignee = not opts.assignee and "@me" or nil, state = opts.state }),
        toggle_state = reopen(limit, { assignee = opts.assignee, state = opts.state ~= "all" and "all" or nil }),
        more_issues = reopen(limit + 50, opts),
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

-- Imports and syncs can enable the integration on demand (:TaskbayImport!, :TaskbaySync!).
local function enable_remote(enable)
  if enable and not core.settings().remote_enabled then require("taskbay.ui").toggle_remote() end
  return core.require_remote()
end

local copying = {}
local function copy_task(fn)
  return core.task(function() core.serial(copying, 1, "A task copy is already in progress", fn) end)
end

-- Copy remote issues into the local .tasks store after confirmation. The tracker's
-- own issue data goes verbatim into the sidecar, so nothing from the original is dropped.
-- synced_fields holds the issue's field values as of the last sync: a field edited locally since
-- then keeps its local value (a conflict when the issue changed it too). Returns meta, conflict.
local SYNCED_FIELDS = { "labels", "assignees", "milestone", "state" }
-- Unset reads as the field's default: a task never given labels has the same labels as {}.
local DEFAULTS = { labels = {}, assignees = {}, state = "open" }
local function same(key, a, b)
  if a == nil then a = DEFAULTS[key] end
  if b == nil then b = DEFAULTS[key] end
  return vim.deep_equal(a, b)
end
local function meta_for_issue(origin, issue, existing)
  local meta = vim.deepcopy(existing or {})
  local base = type(meta.synced_fields) == "table" and meta.synced_fields or nil
  local remote = { labels = issue.labels or {}, assignees = issue.assignees or {}, milestone = issue.milestone,
    state = issue.state }
  local conflict = false
  meta.origin, meta.synced_fields = origin, {}
  for _, key in ipairs(SYNCED_FIELDS) do
    if base and not same(key, meta[key], base[key]) then
      meta.synced_fields[key] = base[key]
      conflict = conflict or not same(key, remote[key], base[key])
    else
      meta[key], meta.synced_fields[key] = remote[key], remote[key]
    end
  end
  meta.relations = meta.relations or {}
  meta.synced = { title = issue.title, body = issue.body or "" }
  meta.details = require("taskbay.fields").details(issue)
  meta.issue = issue.raw -- the tracker's verbatim data; the fields above are editable views
  return meta, conflict
end

-- A new local task holding a copy of a remote issue.
local function import_issue(local_repo, origin, issue)
  local created = tasks.create(local_repo, issue.title, issue.body)
  tasks.set_meta(created, (meta_for_issue(origin, issue)))
  return created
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
      require("taskbay.editor").open(tasks.local_target(local_repo, ids[1]))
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
  local title = tasks.driver(repo).title
  local what = #fetched == 1
      and ("%s#%d into local tasks?\n\n#%d %s"):format(repo.repo, fetched[1].number, fetched[1].number,
        core.clean(fetched[1].issue.title))
    or ("%d %s issues from %s into local tasks?"):format(#fetched, title, repo.repo)
  local skipped_note = #skipped > 0 and ("\n\nSkipping already imported: " .. table.concat(vim.tbl_map(function(entry)
    return ("#%d (local #%s)"):format(entry.number, table.concat(entry.local_ids, ", #"))
  end, skipped), ", ")) or ""
  local destination = "\n\u{2192} " .. vim.fn.fnamemodify(local_repo.root, ":~") .. "/.tasks/"
  if core.choose({ "Cancel", "Import as local task" }, "Import " .. what .. destination .. skipped_note)
    ~= "Import as local task" then return end
  local last
  for _, entry in ipairs(fetched) do
    last = import_issue(local_repo, tasks.identity(issue_target(repo, entry.number)), entry.issue)
  end
  if last then require("taskbay.editor").open(last) end
  core.changed()
  core.notify(#fetched == 1 and ("Imported %s #%d as local task #%d"):format(title, fetched[1].number, last.number)
    or ("Imported %d %s issues as local tasks"):format(#fetched, title), vim.log.levels.INFO)
end

local function reload_synced_buffer(old_path, target)
  local buf = core.find_buffer(old_path)
  if buf < 0 or not vim.api.nvim_buf_is_loaded(buf) then return end
  local new_path = tasks.file(target)
  local editor = require("taskbay.editor")
  assert(editor.quietly(buf, function()
    if new_path ~= old_path then core.rename_buffer(buf, new_path) end
    vim.cmd("silent edit!")
  end))
  editor.retarget(buf, { task_file = target.task_file, title = target.title })
  require("taskbay.fields").decorate(buf, target)
end

local function sync_existing(local_repo, local_id, origin, issue)
  local target = tasks.local_target(local_repo, local_id)
  local existing = tasks.get(target)
  target.task_file = existing.task_file
  local old_meta = existing.meta or {}
  local next_meta, conflict = meta_for_issue(origin, issue, old_meta)
  local remote_title, remote_body = issue.title, issue.body or ""
  local local_title, local_body = existing.title, existing.body or ""
  local text_updated = false
  if local_title ~= remote_title or local_body ~= remote_body then
    local buf = core.find_buffer(existing.url)
    local dirty = buf >= 0 and vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified
    -- Sidecars from before v0.2.0 lack a synced baseline; the issue snapshot taken at import is one.
    -- With no baseline at all the local text is kept: it may hold edits.
    local raw = type(old_meta.issue) == "table" and type(old_meta.issue.title) == "string" and old_meta.issue or nil
    local synced = old_meta.synced
      or (raw and { title = (raw.title:gsub("\r", "")), body = ((raw.body or ""):gsub("\r\n?", "\n")) }) or nil
    local local_edited = not synced or local_title ~= synced.title or local_body ~= synced.body
    if dirty or local_edited then
      next_meta.synced = synced
      conflict = conflict or not synced or remote_title ~= synced.title or remote_body ~= synced.body
    else
      tasks.update(target, remote_title, remote_body)
      target.title = core.clean(remote_title)
      reload_synced_buffer(existing.url, target)
      local progress = tasks.actions({ body = remote_body })
      for _, workspace in ipairs(core.workspaces_of(target)) do
        workspace.title, workspace.task_file = target.title, target.task_file
        workspace.actions_done, workspace.actions_total = progress.done, progress.total
        core.save(workspace)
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
  if not enable_remote(opts.enable) then return end
  local state = opts.state or "all"
  return copy_task(function()
    assert(state == "all" or state == "open" or state == "closed",
      "Sync state must be all, open or closed")
    local repo = repository or core.repository(root, core.settings().remote)
    local remote = tasks.driver(repo)
    local items = tasks.list(repo, nil, 1000, { state = state, full = true })
    if #items == 0 then
      local prs = core.sync_prs(repo)
      if prs.merged > 0 then
        core.notify(("Synced %d merged %s PR(s) (no issues in %s)"):format(prs.merged, remote.title, repo.repo), vim.log.levels.INFO)
      else
        core.notify(("No %s issues in %s"):format(remote.title, repo.repo), vim.log.levels.INFO)
      end
      return
    end
    table.sort(items, function(a, b) return a.number < b.number end)
    local local_repo = core.repository(repo.root, "local")
    local imported = imported_map(local_repo.root)
    local fresh, existing = unique_items(repo, items, imported)
    local total = #fresh + #existing
    local prompt = ("Sync %d %s %s into local tasks?\n\n%d new, %d to check \u{00b7} into %s/.tasks/"):format(
      total, remote.title, total == 1 and "issue" or "issues", #fresh, #existing,
      vim.fn.fnamemodify(local_repo.root, ":~"))
    if core.choose({ "Cancel", "Sync issues" }, prompt) ~= "Sync issues" then return end
    core.notify(("Syncing %d %s %s..."):format(total, remote.title, total == 1 and "issue" or "issues"), vim.log.levels.INFO)
    local created_count, updated_count, unchanged_count, conflicts = 0, 0, 0, {}
    local failures, seen = {}, {}
    for _, item in ipairs(items) do
      if not seen[item.number] then
        seen[item.number] = true
        -- One broken task (a task file deleted outside Taskbay) is reported; the rest still sync.
        local synced, sync_error = pcall(function()
          local issue = item.body ~= nil and item or tasks.get(issue_target(repo, item.number, repo.root))
          local origin = tasks.identity(issue_target(repo, item.number))
          if not imported[origin] then
            imported[origin] = { import_issue(local_repo, origin, issue).number }
            created_count = created_count + 1
            return
          end
          local updated, conflict = sync_existing(local_repo, imported[origin][1], origin, issue)
          -- Each issue counts once: one with kept local edits is named, whatever else updated.
          if conflict then
            conflicts[#conflicts + 1] = "#" .. item.number
          elseif updated then
            updated_count = updated_count + 1
          else
            unchanged_count = unchanged_count + 1
          end
        end)
        if not synced then failures[#failures + 1] = "#" .. item.number .. ": " .. tostring(sync_error) end
      end
    end
    local prs = core.sync_prs(repo)
    core.changed()
    if #failures > 0 then
      core.notify(("Could not sync %d %s issue(s):\n%s"):format(#failures, remote.title, table.concat(failures, "\n")))
    end
    local pr_note = prs.merged > 0 and ("; %d PR(s) merged"):format(prs.merged) or ""
    if created_count == 0 and updated_count == 0 and #conflicts == 0 and prs.merged == 0 then
      core.notify(("All %d %s issues are already in sync"):format(unchanged_count, remote.title), vim.log.levels.INFO)
      return
    end
    local extra = #conflicts > 0 and ("; kept local edits in " .. table.concat(conflicts, ", ")) or ""
    core.notify(("Synced %s issues: %d imported, %d updated, %d unchanged%s%s")
      :format(remote.title, created_count, updated_count, unchanged_count, extra, pr_note), vim.log.levels.INFO)
  end)
end

function M.import_issues(repo, items)
  return copy_task(function() import_now(repo, items) end)
end

local function resolve_target(spec, root)
  local text = vim.trim(tostring(spec))
  local number = text:match("^#?(%d+)$")
  local host, slug, url_number, tail = text:match("^https?://([^/]+)/([^/]+/[^/]+)/issues/(%d+)(.*)$")
  if not (number or host and (tail == "" or tail:match("^[/#?]"))) then
    error("Enter a positive issue number or " .. core.remote().title .. " issue URL", 0)
  end
  local id = tonumber(number or url_number)
  assert(tasks.valid_id(id), "Enter a positive issue number")
  local repo = core.repository(root, core.settings().remote)
  if host then
    assert(host == repo.host and slug == repo.repo,
      ("Issue URL belongs to %s/%s, not %s/%s"):format(host, slug, repo.host, repo.repo))
  end
  return repo, id
end

-- Import by number or URL (:TaskbayImport 42, or from an open remote issue workspace); without
-- one, pick from the repository's open issues instead. Pass enable = true (:TaskbayImport!) to
-- enable the integration on demand.
function M.import_task(number, enable)
  local current = core.current()
  local root = core.root()
  if not enable_remote(enable) then return end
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
    local repo = core.repository(target.task_root or target.root, core.settings().remote)
    local path = tasks.file(target)
    local buf = core.find_buffer(path)
    if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) then require("taskbay.editor").save(buf) end
    local task = tasks.get(target)
    local action = "Create " .. core.remote().title .. " issue"
    -- A task imported from (or exported to) an issue already has one: say so before a second.
    local origin = tasks.get_meta(target).origin
    if core.choose({ "Cancel", action },
      "Publish " .. tasks.label(target) .. " as a NEW issue in " .. repo.host .. "/" .. repo.repo .. "?"
        .. (origin and ("\n\nIt is already linked to " .. origin .. "; S syncs it. This creates ANOTHER issue.") or ""))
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
      -- The new issue has none of the local fields: they are local edits, not to be synced away.
      meta.synced_fields = { labels = {}, assignees = {}, state = "open" }
      tasks.set_meta(target, meta)
    end)
    core.notify("Created " .. repo.repo .. "#" .. created.number .. ": " .. created.url
      .. (linked and "" or " (the local task is gone, so it was not linked)"), vim.log.levels.INFO)
  end)
end

return M
