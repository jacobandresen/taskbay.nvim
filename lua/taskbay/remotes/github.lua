-- GitHub driver for remote issue trackers, through the gh CLI.
--
-- A driver is a module taskbay/remotes/<name>.lua; the name is the target's `source`.
-- Everything above the driver (import, drafts, Fields, publish, export) uses only this
-- interface and the normalised issue shape, so another tracker (GitLab: glab) is one file.
--
--   title, glyph                       display name and Nerd Font icon
--   repository(root) -> repo           tasks.checkout(root) plus repo ("owner/name") and host
--   list(repo, query, limit, opts) -> issues
--                                      opts: state ("all"), assignee ("@me");
--                                      rows: { number, title, url, state, labels }
--   get(target) -> issue               one issue, normalised (below)
--   update(target, title, body, changes)
--                                      changes: add_labels, remove_labels, add_assignees,
--                                      remove_assignees (lists), milestone ("" clears), state
--   create(repo, title, body) -> target
--
-- Normalised issue: number, title, body, url, state ("open" / "closed"), labels and
-- assignees (lists of names), milestone (name or nil), author, created_at, updated_at,
-- closed_at, comments (count) and raw: the tracker's own data, kept verbatim.
local M = { title = "GitHub", glyph = "\u{f09b}" }
local LIST_FIELDS = "number,title,url,labels,state"
-- No projectItems: it needs the read:project scope, which a default gh login lacks, and gh then
-- refuses the whole request.
local FULL_FIELDS = "assignees,author,body,closed,closedAt,comments,createdAt,id,labels,milestone,"
  .. "number,state,stateReason,title,updatedAt,url"
local function core() return require("taskbay.core") end
local function tasks() return require("taskbay.store") end

-- gh prints JSON null for missing values; decode those as nil, not vim.NIL.
local function decode(text)
  local ok, data = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  assert(ok and type(data) == "table", "Unexpected JSON output from gh")
  return data
end
local function slug(target) return target.host .. "/" .. target.repo end
local function names(list, key)
  return type(list) == "table" and vim.tbl_map(function(entry) return entry[key] end, list) or {}
end
-- Old sidecars may hold JSON null (vim.NIL) for any value: read those as missing.
local function text(value) return type(value) == "string" and value or nil end
local function field(value, key) return type(value) == "table" and text(value[key]) or nil end

function M.normalise(raw)
  assert(type(raw) == "table" and (raw.number == nil or tasks().valid_id(raw.number)), "Unexpected issue data from gh")
  return {
    -- Issues written in a browser can have CRLF line endings; tasks use \n.
    number = raw.number,
    title = text(raw.title) and (raw.title:gsub("\r", "")),
    body = ((text(raw.body) or ""):gsub("\r\n?", "\n")), -- a lone CR too: task files cannot keep it
    url = text(raw.url),
    state = (text(raw.state) or "open"):lower(), -- gh reports OPEN / CLOSED
    labels = names(raw.labels, "name"),
    assignees = names(raw.assignees, "login"),
    milestone = field(raw.milestone, "title"),
    author = field(raw.author, "login"),
    created_at = text(raw.createdAt),
    updated_at = text(raw.updatedAt),
    closed_at = text(raw.closedAt),
    comments = type(raw.comments) == "table" and #raw.comments or nil,
    raw = raw,
  }
end

function M.repository(root)
  local repo = tasks().checkout(root)
  local info = decode(core().run({ "gh", "repo", "view", "--json", "nameWithOwner,url" }, root).stdout)
  local host = text(info.url) and info.url:match("^https?://([^/]+)")
  assert(text(info.nameWithOwner) and host, "Unexpected repository details from gh")
  repo.repo, repo.host = info.nameWithOwner, host
  return repo
end

function M.list(repo, query, limit, opts)
  opts = opts or {}
  local argv = { "gh", "issue", "list", "--repo", slug(repo), "--limit", tostring(limit),
    "--json", opts.full and FULL_FIELDS or LIST_FIELDS }
  if opts.state then vim.list_extend(argv, { "--state", opts.state }) end
  if opts.assignee then vim.list_extend(argv, { "--assignee", opts.assignee }) end
  if query and query ~= "" then vim.list_extend(argv, { "--search", query }) end
  -- A full listing (sync) fetches up to 1000 issues with bodies: it gets the long timeout.
  return vim.tbl_map(function(raw)
    local issue = M.normalise(raw)
    assert(issue.number, "Unexpected issue data from gh")
    return issue
  end, decode(core().run(argv, repo.root, false, nil, opts.full and core().long or nil).stdout))
end

function M.get(target)
  -- Everything gh exposes about the issue; imports keep it verbatim (raw).
  return M.normalise(decode(core().run({
    "gh", "issue", "view", tostring(target.number), "--repo", slug(target), "--json", FULL_FIELDS,
  }, target.path or target.root).stdout))
end

function M.update(target, title, body, changes)
  changes = changes or {}
  local argv = {
    "gh", "issue", "edit", tostring(target.number), "--repo", slug(target),
    "--title", title, "--body-file", "-",
  }
  local list_flags = { add_labels = "--add-label", remove_labels = "--remove-label",
    add_assignees = "--add-assignee", remove_assignees = "--remove-assignee" }
  for key, flag in pairs(list_flags) do
    for _, value in ipairs(changes[key] or {}) do vim.list_extend(argv, { flag, value }) end
  end
  if changes.milestone then
    vim.list_extend(argv, changes.milestone == "" and { "--remove-milestone" } or { "--milestone", changes.milestone })
  end
  local cwd = target.path or target.root
  core().run(argv, cwd, false, body, core().long)
  -- gh issue edit has no state flag: state changes are gh issue close / reopen.
  if changes.state then
    core().run({ "gh", "issue", changes.state == "closed" and "close" or "reopen", tostring(target.number), "--repo", slug(target) }, cwd, false, nil, core().long)
  end
end

function M.create(repo, title, body)
  local result = core().run({ "gh", "issue", "create", "--repo", slug(repo), "--title", title, "--body-file", "-" },
    repo.root, false, body or "", core().long)
  local url = vim.trim(result.stdout)
  local number = tonumber(url:match("^https?://" .. vim.pesc(slug(repo)) .. "/issues/(%d+)$"))
  assert(tasks().valid_id(number), "Unexpected issue URL; inspect GitHub before retrying: " .. url)
  return { source = "github", host = repo.host, repo = repo.repo, number = number, title = title,
    body = body or "", url = url, path = repo.root }
end

local function normalise_pr(raw)
  assert(type(raw) == "table" and tasks().valid_id(raw.number), "Unexpected PR data from gh")
  return {
    number = raw.number,
    url = text(raw.url),
    head = text(raw.headRefName),
    state = (text(raw.state) or "open"):lower(), -- gh reports OPEN / MERGED / CLOSED
  }
end

-- gh matches --head by branch name alone, so a fork's PR from a same-named branch is listed too:
-- skip those, or finishing would adopt someone else's PR and push to a branch it does not use.
function M.find_pr(repo, head)
  local result = core().run({
    "gh", "pr", "list", "--repo", slug(repo), "--head", head, "--state", "open",
    "--limit", "20", "--json", "number,url,state,headRefName,isCrossRepository",
  }, repo.root, false, nil, core().long)
  for _, raw in ipairs(decode(result.stdout)) do
    if type(raw) == "table" and raw.isCrossRepository ~= true then return normalise_pr(raw) end
  end
end

function M.create_pr(repo, opts)
  local argv = {
    "gh", "pr", "create", "--repo", slug(repo),
    "--head", opts.head, "--base", opts.base,
    "--title", opts.title, "--body-file", "-",
  }
  local result = core().run(argv, repo.root, false, opts.body or "", core().long)
  local url = (result.stdout or ""):match("https?://" .. vim.pesc(slug(repo)) .. "/pull/%d+")
  local number = url and tonumber(url:match("/pull/(%d+)$"))
  assert(tasks().valid_id(number), "Unexpected PR URL; inspect GitHub before retrying: " .. vim.trim(result.stdout or ""))
  return { number = number, url = url, head = opts.head, state = "open" }
end

function M.pr_status(repo, number)
  local result = core().run({
    "gh", "pr", "view", tostring(number), "--repo", slug(repo), "--json", "number,url,state,headRefName",
  }, repo.root, false, nil, core().long)
  return normalise_pr(decode(result.stdout))
end

return M
