-- Fields edits labels, assignees, milestone, state and relations.
-- Local tasks use .tasks/NNN.json; remote drafts keep editable fields beside
-- the original issue snapshot. Drivers normalise issue data.
local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")

local KINDS = { "relates", "blocks", "blocked_by", "duplicate_of" }
local KIND_TEXT = {
  relates = "relates to",
  blocks = "blocks",
  blocked_by = "blocked by",
  duplicate_of = "duplicate of",
}
local KIND_OF = {
  relates = "relates",
  blocks = "blocks",
  ["blocked-by"] = "blocked_by",
  ["duplicate-of"] = "duplicate_of",
}
local STATE = { open = true, closed = true, [""] = true }

local function editor() return require("taskbay.editor") end
local identity = tasks.identity

-- Read-only issue data shown below the editable fields (a normalised issue's details).
local function readonly(origin, issue)
  return {
    origin = origin,
    author = issue.author,
    created_at = issue.created_at,
    updated_at = issue.updated_at,
    closed_at = issue.closed_at,
    comments = issue.comments,
  }
end

-- Task buffers (Task tab) showing this target.
local function task_bufs(target)
  local target_id = identity(target)
  return vim.tbl_filter(function(buf)
    local draft = vim.b[buf].taskbay_task
    return draft and draft.target and identity(draft.target) == target_id or false
  end, vim.api.nvim_list_bufs())
end
local ns = vim.api.nvim_create_namespace("taskbay_relations")

-- Show buf in the current tab, splitting beside a pinned or terminal window instead of replacing it.
local function show_buf(buf)
  local tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_win_get_tabpage(win) == tab then
      return vim.api.nvim_set_current_win(win)
    end
  end
  if vim.wo.winfixbuf or vim.bo.buftype == "terminal" then vim.cmd("botright vsplit") end
  vim.api.nvim_set_current_buf(buf)
end

local EDITABLE_KEYS = { "labels", "assignees", "milestone", "state", "relations" }

-- Hand-edited sidecars can hold anything (null, a string for a list, unknown relation kinds):
-- values of the wrong type fall back to their defaults instead of breaking the editor.
local function strings(value)
  return type(value) == "table" and vim.tbl_filter(function(v) return type(v) == "string" end, value) or {}
end
local function editable_from(src)
  local relations = type(src.relations) == "table" and vim.tbl_filter(function(r)
    return type(r) == "table" and KIND_TEXT[r.kind] ~= nil and type(r.target) == "string"
  end, src.relations) or {}
  return {
    labels = strings(src.labels),
    assignees = strings(src.assignees),
    milestone = type(src.milestone) == "string" and src.milestone or nil,
    -- Tasks imported before state was normalised hold OPEN.
    state = type(src.state) == "string" and src.state:lower() or "open",
    relations = relations,
  }
end

-- Normalised, editable view of a target's issue data. `write(values)` persists
-- the edited fields; everything outside the editable keys keeps its storage.
function M.fields(target)
  if target.source == "local" then
    local meta = tasks.get_meta(target)
    local result = editable_from(meta)
    -- Imports from before the tracker drivers kept only GitHub's raw issue; read details from it.
    local details = meta.details or (meta.issue and tasks.remote("github").normalise(meta.issue)) or {}
    result.readonly = readonly(meta.origin, details)
    result.write = function(values)
      local raw = tasks.get_meta(target) -- keep the snapshot and any custom keys
      for _, key in ipairs(EDITABLE_KEYS) do raw[key] = values[key] end
      tasks.set_meta(target, raw)
    end
    return result
  end
  local _, baseline_path = editor().paths(target)
  local base = core.read_json(baseline_path)
  local issue = base.issue or {}
  -- Saved Fields replace the issue's values as a whole (a cleared milestone stays cleared).
  local result = editable_from(base.fields or issue)
  result.readonly = readonly(identity(target), issue)
  result.write = function(values)
    base = core.read_json(baseline_path)
    base.fields = {}
    for _, key in ipairs(EDITABLE_KEYS) do base.fields[key] = values[key] end
    core.write(baseline_path, vim.json.encode(base))
  end
  return result
end

-- Editable section (one 'key: values' line per field), then a read-only
-- section. The write handler parses only the editable top part; anything below
-- the read-only marker is decoration.
function M.render(target, fields)
  local by_kind = {}
  for _, kind in ipairs(KINDS) do by_kind[kind] = {} end
  for _, relation in ipairs(fields.relations or {}) do
    if not KIND_TEXT[relation.kind] then error("Unknown relation kind: " .. tostring(relation.kind)) end
    table.insert(by_kind[relation.kind], relation.target)
  end
  local lines = { "# Fields — " .. tasks.label(target), "" }
  local function line(key, values)
    lines[#lines + 1] = key .. ": " .. table.concat(vim.tbl_map(tostring, values or {}), ", ")
  end
  line("labels", fields.labels)
  line("assignees", fields.assignees)
  line("milestone", { fields.milestone })
  line("state", { fields.state or "open" })
  for _, kind in ipairs(KINDS) do
    line(kind:gsub("_", "-"), by_kind[kind])
  end
  local readonly_lines = {}
  for _, key in ipairs({ "origin", "author", "created_at", "updated_at", "closed_at", "comments" }) do
    local value = fields.readonly[key]
    if value then readonly_lines[#readonly_lines + 1] = key .. ": " .. tostring(value) end
  end
  if #readonly_lines > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "---  read only"
    vim.list_extend(lines, readonly_lines)
  end
  return lines
end

local function split_values(text)
  local values = {}
  for value in vim.gsplit(text, ",", { plain = true }) do
    value = vim.trim(value)
    if value ~= "" then values[#values + 1] = value end
  end
  return values
end

-- Parse edited buffer lines back into a values table. Each relation belongs to
-- the 'kind:' line it was written under.
function M.values(lines)
  local values = { labels = {}, assignees = {}, state = "open", relations = {} }
  for _, raw in ipairs(lines) do
    local line = vim.trim(raw)
    if line:match("^%-%-%-") then break end
    if line ~= "" and not line:match("^%s*#") then
      local key, rest = line:match("^([%a%-_]+)%s*:%s*(.*)$")
      if not key then
        error("Fields lines look like 'key: values' — fix or delete: " .. line)
      end
      rest = vim.trim(rest)
      if key == "labels" then
        values.labels = split_values(rest)
      elseif key == "assignees" then
        values.assignees = split_values(rest)
      elseif key == "milestone" then
        values.milestone = rest ~= "" and rest or nil
      elseif key == "state" then
        assert(STATE[rest] ~= nil, "state must be open or closed")
        values.state = rest ~= "" and rest or "open"
      elseif KIND_OF[key] then
        for _, text in ipairs(split_values(rest)) do
          values.relations[#values.relations + 1] = { kind = KIND_OF[key], target = text }
        end
      else
        error("Unknown editable field: " .. key)
      end
    end
  end
  return values
end

-- Relations shown as virtual lines under the body in the Task buffer.
function M.decorate(buf, target)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local lines = {}
  for _, relation in ipairs(M.fields(target).relations or {}) do
    lines[#lines + 1] = { { "↳ " .. KIND_TEXT[relation.kind] .. " " .. relation.target, "Comment" } }
  end
  if #lines == 0 then return end
  vim.api.nvim_buf_set_extmark(buf, ns, vim.api.nvim_buf_line_count(buf) - 1, 0, {
    virt_lines = lines, strict = false,
  })
end

function M.open(target)
  target = target or core.current() or (vim.b.taskbay_task and vim.b.taskbay_task.target)
  if not target then return core.notify("Choose a task in " .. core.key("panel") .. " first", vim.log.levels.WARN) end
  if target.source ~= "local" then
    -- A remote draft's fields live on its baseline; make sure it exists first.
    local _, baseline = editor().paths(target)
    if not vim.uv.fs_stat(baseline) then
      return core.notify(
        "Open the issue first (Ctrl-o in the import picker); press Tab there for Fields",
        vim.log.levels.INFO
      )
    end
  end
  core.task(function()
    local fields = M.fields(target)
    local lines = M.render(target, fields)
    local name = "task://fields/" .. vim.fn.sha256(identity(target))
    local buf = vim.fn.bufnr(name)
    local existing = buf >= 0
    if buf < 0 then
      buf = vim.api.nvim_create_buf(true, false)
      vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "acwrite", "hide", false
      vim.api.nvim_buf_set_name(buf, name)
      vim.b[buf].taskbay_fields_for = identity(target)
      vim.api.nvim_create_autocmd("BufWriteCmd", {
        buffer = buf,
        callback = function()
          core.task(function()
            -- Re-read storage before saving editable fields; preserve unrelated metadata.
            local values = M.values(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
            fields.write(values)
            vim.bo[buf].modified = false
            core.notify("Saved fields for " .. tasks.label(target), vim.log.levels.INFO)
            for _, probe in ipairs(task_bufs(target)) do M.decorate(probe, target) end
            for _, workspace in pairs(core.workspaces) do
              if identity(workspace) == identity(target) then core.changed() end
            end
          end)
        end,
      })
    end
    -- Re-render saved fields, but keep unsaved buffer edits.
    if not (existing and vim.bo[buf].modified) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modified = false
    end
    vim.bo[buf].filetype = "text"
    show_buf(buf)
    if vim.api.nvim_win_get_cursor(0)[1] == 1 and #lines >= 3 then
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
    end
    -- Tab flips back to the Task tab, matching Tab in the Task tab.
    core.winbar(buf, " \u{f02c} Fields  ·  :write save  ·  Tab task ")
    vim.keymap.set("n", "<Tab>", function() M.close(target) end, { buffer = buf, nowait = true, desc = "Task Tab" })
  end)
end

-- Return from Fields to the task's own buffer (opening it through the editor's
-- normal flow when it is not already loaded).
function M.close(target)
  target = target or core.current()
  assert(target, "Return to a task with the Task/Fields tabs open")
  if vim.b.taskbay_fields_for and vim.bo.modified then
    core.notify("Unsaved field edits kept; run :write in Fields to save", vim.log.levels.INFO)
  end
  local buf = task_bufs(target)[1]
  if buf then return show_buf(buf) end
  editor().open(target)
end

return M
