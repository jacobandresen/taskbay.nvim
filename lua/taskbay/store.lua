local M = {}
local providers = {}

local function core() return require("taskbay.core") end

-- A target's source is "local" (the .tasks store) or the name of a remote driver
-- (taskbay/remotes/<name>.lua). Workspaces saved before sources existed were GitHub issues.
local function source(target)
  local kind = target.source == nil and "github" or target.source
  assert(type(kind) == "string" and kind:match("^[%w_]+$"), "Unknown task source: " .. tostring(kind))
  return kind
end

local function valid_id(id)
  return type(id) == "number" and id > 0 and id <= 9007199254740991 and id % 1 == 0
end
M.valid_id = valid_id

-- A task file: '# Title', a blank line, the Markdown body.
function M.text(title, body) return "# " .. title .. "\n\n" .. (body or "") .. "\n" end

local function check_title(title)
  assert(type(title) == "string" and vim.trim(title) ~= "" and not title:find("[\r\n]"),
    "Enter a single-line task title")
end

local function slug(title)
  local value = title:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""):sub(1, 60)
  return value == "" and "task" or value
end

local function id(target)
  assert(valid_id(target.number), "Task ID must be a positive safe integer")
  return ("%.0f"):format(target.number)
end

-- The title's slug cut to width; nil without a title.
local function titled(target, width)
  local title = vim.trim(target.title or "")
  return title ~= "" and (slug(title):sub(1, width):gsub("%-+$", "")) or nil
end

---@class taskbay.RemoteDriver
---@field title? string
---@field glyph? string
---@field repository fun(root: string): table
---@field list fun(repo: table, query?: string, limit?: number, opts?: table): table[], string[]?
---@field get fun(target: table): table
---@field update fun(target: table, title: string, body: string, extra?: table)
---@field create fun(repo: table, title: string, body?: string): table
---@field normalise? fun(raw: table): table
---@field find_pr? fun(repo: table, head: string): table?
---@field create_pr? fun(repo: table, opts: table): table
---@field pr_status? fun(repo: table, number: integer): table

---@return taskbay.RemoteDriver
function M.remote(name)
  if not providers[name] then
    local ok, driver = pcall(require, "taskbay.remotes." .. name)
    assert(ok and type(driver) == "table", "Unknown task source: " .. name)
    providers[name] = driver
  end
  return providers[name]
end

-- The driver behind a target (local store or remote tracker).
function M.driver(target) return M.remote(source(target)) end

function M.identity(target)
  if source(target) == "local" then
    return "local:" .. assert(target.task_root or target.root, "Local task repository is missing") .. "#" .. id(target)
  end
  return target.host .. "/" .. target.repo .. "#" .. id(target)
end

function M.label(target)
  local kind = source(target)
  -- Short display name derived from the title ("2-fix-kitty-clip"); without a title or a valid
  -- ID the number alone (invalid IDs keep failing loudly in id()).
  local title = valid_id(target.number) and titled(target, 24)
  local name = title and (tostring(target.number) .. "-" .. title)
  if name then
    return kind == "local" and (target.repo .. "/" .. name) or (target.repo .. "#" .. name)
  end
  return target.repo .. (kind == "local" and "/task-" or "#") .. id(target)
end
-- Worktree directory and branch name: the ID, then the slugified title ("3-add-a-farewell-function").
function M.stem(target)
  local title = titled(target, 40)
  return title and (id(target) .. "-" .. title) or id(target)
end

local function branch_prefix(target) return source(target) == "local" and "task/" or "issue/" end
function M.branch(target, name) return branch_prefix(target) .. (name or M.stem(target)) end

-- Whether a branch is this task's: task/3 (before titles were added) or task/3-<anything>.
function M.owns_branch(target, branch)
  local prefix, number = branch_prefix(target), id(target)
  if branch:sub(1, #prefix) ~= prefix then return false end
  local rest = branch:sub(#prefix + 1)
  return rest == number or rest:sub(1, #number + 1) == number .. "-"
end
function M.worktrees_dir(repo) return vim.fs.dirname(repo.root) .. "/" .. vim.fs.basename(repo.root) .. "-worktrees" end

-- The Git side of a repository: its primary checkout and common Git directory.
function M.checkout(root)
  local common = core().real(vim.trim(core().git(root, "rev-parse", "--path-format=absolute", "--git-common-dir")))
  local primary = core().worktrees(root)[1]
  assert(primary and primary.path, "No primary Git worktree")
  return { root = primary.path, common = common }
end

local function task_directory(target)
  local root = assert(target.task_root or target.root, "Local task repository is missing")
  local directory = root .. "/.tasks"
  assert(core().inside(directory, root), "Local task directory must stay inside its repository")
  return directory
end

local function number(name)
  local digits = name:match("^(%d+)[%w_.-]*%.md$")
  if not digits then return end
  local value = tonumber(digits)
  assert(valid_id(value), "Invalid task ID in " .. name)
  return value
end

-- problems: when given, malformed entries are recorded there and skipped instead of raising.
local function task_files(target, problems)
  local directory, files, seen, sidecars = task_directory(target), {}, {}, {}
  local function check(condition, message)
    if condition then return true end
    if not problems then error(message, 0) end
    problems[#problems + 1] = message
    return false
  end
  if not vim.uv.fs_stat(directory) then return files end
  for name, kind in vim.fs.dir(directory) do
    local parsed, task_id = pcall(number, name)
    local sidecar = name:match("^(%d+)%.json$")
    if not parsed then
      check(false, tostring(task_id))
    elseif task_id and (kind == "file" or kind == "link") then
      if check(task_id > 0 and not seen[task_id], "Invalid or duplicate local task ID: " .. name) then
        seen[task_id] = true
        files[#files + 1] = { number = task_id, task_file = name }
      end
    elseif sidecar then
      sidecars[tonumber(sidecar)] = name
    end
  end
  -- A metadata sidecar without its Markdown file means the task was mangled.
  for task_id, name in pairs(sidecars) do
    check(seen[task_id], "Task metadata " .. name .. " has no 'NNN-...' Markdown file")
  end
  table.sort(files, function(a, b) return a.number < b.number end)
  return files
end

-- A local task's target in repo (a local repository) without reading its file.
function M.local_target(repo, task_number, task_file)
  return { source = "local", task_root = repo.root, repo = repo.repo, host = "local", number = task_number,
    path = repo.root, task_file = task_file }
end

function M.file(target)
  assert(source(target) == "local", "Only local tasks have a source file")
  id(target)
  local directory, name = task_directory(target), target.task_file
  -- A remembered filename goes stale when the title (and so the file) is renamed.
  local stale = name and not name:find("/", 1, true) and number(name) == target.number
    and not vim.uv.fs_lstat(directory .. "/" .. name)
  if not name or stale then
    local item = vim.iter(task_files(target)):find(function(item) return item.number == target.number end)
    name = item and item.task_file
  end
  assert(type(name) == "string" and number(name) == target.number, "Local task file does not match its ID")
  local path = directory .. "/" .. name
  assert(core().inside(path, directory), "Local task files must stay inside .tasks")
  return path
end

providers["local"] = {
  repository = function(root)
    local repo = M.checkout(root)
    repo.source, repo.task_root, repo.host, repo.repo = "local", repo.root, "local", vim.fs.basename(repo.root)
    return repo
  end,
  get = function(target)
    local path = M.file(target)
    local task = M.parse(vim.fn.readfile(path))
    task.url, task.task_file, task.meta = path, vim.fs.basename(path), M.get_meta(target, path)
    return task
  end,
  -- Returns the readable tasks, and a list of problems with the files that were skipped.
  list = function(repo, query, limit)
    local items, problems = {}, {}
    for _, item in ipairs(task_files(repo, problems)) do
      item.source, item.task_root, item.repo, item.host = "local", repo.root, repo.repo, "local"
      local ok, task = pcall(providers["local"].get, item)
      if not ok then
        problems[#problems + 1] = item.task_file .. ": " .. tostring(task)
      else
        item.title, item.url, item.meta, item.actions = task.title, task.url, task.meta, M.actions(task)
        if not query or query == "" or (task.title .. "\n" .. task.body):lower():find(query:lower(), 1, true) then
          items[#items + 1] = item
          if #items >= limit then break end
        end
      end
    end
    return items, problems
  end,
  update = function(target, title, body)
    core().write(M.file(target), M.text(title, body))
    target.task_file = M.rename(target)
  end,
  create = function(repo, title, body)
    local directory = task_directory(repo)
    vim.fn.mkdir(directory, "p")
    local lock_path = directory .. "/.create.lock"
    local lock = assert(core().exclusive(lock_path),
      "Task creation is locked; retry or inspect " .. lock_path)
    local ok, item = pcall(function()
      local files = task_files(repo)
      -- The numeric maximum: directory order is not numeric order (1000-b.md sorts before 999-a.md).
      local next_id = 1
      for _, file in ipairs(files) do next_id = math.max(next_id, file.number + 1) end
      -- A number still held by a workspace (its task file deleted or moved away outside Taskbay) is
      -- never reused: the new task would inherit that worktree, and deleting the old row its file.
      local root = core().real(repo.root)
      for _, workspace in pairs(core().workspaces) do
        if workspace.source == "local" and workspace.task_root and core().real(workspace.task_root) == root then
          next_id = math.max(next_id, workspace.number + 1)
        end
      end
      local task = M.local_target(repo, next_id, ("%03d-%s.md"):format(next_id, slug(title)))
      task.title = title
      local path = directory .. "/" .. task.task_file
      assert(core().inside(path, directory), "Local task files must stay inside .tasks")
      local data = M.text(title, body)
      local fd, err = vim.uv.fs_open(path, "wx", 384)
      assert(fd, "Cannot create local task: " .. tostring(err))
      local written, write_err = vim.uv.fs_write(fd, data, 0)
      vim.uv.fs_close(fd)
      if written ~= #data then vim.uv.fs_unlink(path) end -- no half task keeps its number
      assert(written == #data, write_err or ("Incomplete task write: " .. path))
      return task
    end)
    vim.uv.fs_close(lock)
    local unlinked, unlink_err = vim.uv.fs_unlink(lock_path)
    if not ok then error(item, 0) end
    assert(unlinked, unlink_err)
    return item
  end,
}

-- Keep the filename in step with the title: same number prefix, new slug.
-- Returns the (possibly new) filename and the old one when it changed.
function M.rename(target)
  local path = M.file(target)
  local old = vim.fs.basename(path)
  local task = M.parse(vim.fn.readfile(path))
  local name = old:match("^(%d+)") .. "-" .. slug(task.title) .. ".md"
  if name == old then return old end
  local destination = vim.fs.dirname(path) .. "/" .. name
  -- link fails atomically when the name is taken; rename would silently replace another task.
  local linked, _, code = vim.uv.fs_link(path, destination)
  assert(code ~= "EEXIST", "Cannot rename task: " .. destination .. " already exists")
  if linked then
    assert(vim.uv.fs_unlink(path))
  else
    -- Filesystems without hard links fall back to check-then-rename.
    assert(not vim.uv.fs_lstat(destination), "Cannot rename task: " .. destination .. " already exists")
    assert(vim.uv.fs_rename(path, destination))
  end
  return name, old
end

function M.parse(lines)
  local title = lines[1] and lines[1]:match("^# (.+)$")
  assert(not (lines[1] or ""):match("^#%s*$"), "Write the task's title after '# ' on the first line")
  assert(title and vim.trim(title) ~= "" and not title:find("[\r\n]") and lines[2] == "",
    "Keep '# Title', then a blank line and the Markdown body")
  return { title = title, body = table.concat(lines, "\n", 3) }
end

-- Action list progress: counts '- [ ]' / '- [x]' checklist lines in the body.
-- Tasks should carry actionable items; the agent keeps the list current.
function M.actions(task)
  local total, done = 0, 0
  for line in vim.gsplit(task.body or "", "\n", { plain = true }) do
    local box = line:match("^%s*[-*] %[(.)%]")
    if box then
      total = total + 1
      if box == "x" or box == "X" then done = done + 1 end
    end
  end
  return { done = done, total = total }
end

-- Up to limit unchecked '- [ ]' lines from task.body (trimmed), for focused continuation prompts.
function M.unchecked(task, limit)
  local items = {}
  for line in vim.gsplit(task.body or "", "\n", { plain = true }) do
    if line:match("^%s*[-*] %[ %]") then
      items[#items + 1] = vim.trim(line)
      if limit and #items >= limit then break end
    end
  end
  return items
end

-- Task metadata: a '.tasks/NNN.json' sidecar next to the Markdown file. The
-- Markdown stays minimal (title, body, nothing else); the sidecar holds the
-- full snapshot of imported remote issues verbatim plus editable fields and
-- relations, and is itself a plain editable JSON file.
local function sidecar(target)
  id(target)
  local directory = task_directory(target)
  local path = directory .. ("/%03d.json"):format(target.number)
  assert(core().inside(path, directory), "Task metadata must stay inside .tasks")
  return path
end

-- Without task_path the Markdown file must still exist.
function M.meta_path(target, task_path)
  assert(source(target) == "local", "Only local tasks have a metadata sidecar")
  if not task_path then M.file(target) end
  return sidecar(target)
end

function M.get_meta(target, task_path)
  local path = M.meta_path(target, task_path)
  if not vim.uv.fs_stat(path) then return {} end
  local ok, data = pcall(core().read_json, path)
  assert(ok and type(data) == "table" and not vim.islist(data), "Task metadata must be one JSON object: " .. path)
  return data
end

-- Written fields replace their previous values; every other key (an imported
-- snapshot, custom keys) is preserved untouched.
function M.set_meta(target, meta)
  assert(type(meta) == "table", "Task metadata must be a JSON object")
  local path = M.meta_path(target)
  if next(meta) == nil then
    if vim.uv.fs_stat(path) then assert(vim.uv.fs_unlink(path)) end
    return
  end
  core().write(path, vim.json.encode(meta) .. "\n")
end

function M.enabled(target)
  assert(source(target) == "local" or core().settings().remote_enabled,
    "The issue tracker integration is disabled; set vim.g.taskbay.remote_enabled = true to enable it")
end

function M.repository(root, kind)
  local target = { source = kind == nil and "local" or kind }
  local driver = M.driver(target)
  M.enabled(target)
  local repo = driver.repository(root)
  repo.source = target.source
  return repo
end

function M.list(repo, query, limit, opts)
  M.enabled(repo)
  return M.driver(repo).list(repo, query, limit or 50, opts)
end

function M.get(target)
  M.enabled(target)
  return M.driver(target).get(target)
end

function M.update(target, title, body, extra)
  M.enabled(target)
  check_title(title)
  assert(type(body) == "string", "Task body must be Markdown text")
  return M.driver(target).update(target, title, body, extra)
end

function M.delete(target)
  assert(source(target) == "local", "Only local tasks can be deleted")
  -- Delete tolerates an already-missing Markdown file (stale dashboard row):
  -- resolve the sidecar from the ID, the Markdown only when it still exists.
  local meta = sidecar(target)
  local ok, path = pcall(M.file, target)
  if ok and vim.uv.fs_stat(path) then assert(vim.uv.fs_unlink(path)) end
  if vim.uv.fs_stat(meta) then assert(vim.uv.fs_unlink(meta)) end
end

function M.create(repo, title, body)
  M.enabled(repo)
  check_title(title)
  assert(body == nil or type(body) == "string", "Task body must be Markdown text")
  return M.driver(repo).create(repo, title, body)
end

return M
