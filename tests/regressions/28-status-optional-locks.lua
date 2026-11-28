-- #28: background git status in core.refresh must not take index.lock and race with git add/commit.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-28" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo", { ["tracked.txt"] = { "initial" } })
_G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, { __call = function() return repository.root end }) }

T.case("core.refresh does not lock the index during concurrent git writes", function()
  local task = tasks.create(repository, "Status lock race")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  local tracked = workspace.path .. "/tracked.txt"
  local gitdir = T.git(workspace.path, "rev-parse", "--path-format=absolute", "--git-dir")
  local lock_seen = false
  local watcher = assert(vim.uv.new_fs_event())
  assert(watcher:start(gitdir, {}, function(_, filename)
    if filename == "index.lock" then lock_seen = true end
  end))
  -- Touch mtime without changing contents so git status has a stat-cache update to write if locks are allowed.
  local now = os.time() + 10
  assert(vim.uv.fs_utime(tracked, now, now))
  T.await(function() core.refresh(workspace) end)
  watcher:stop()
  watcher:close()
  assert(not lock_seen, "core.refresh must not create index.lock")

  -- Trigger TabEnter-driven background refresh right before synchronous git add/commit.
  core.setup()
  for i = 1, 5 do
    core.open(workspace)
    T.write(tracked, { "edit " .. i })
    T.git(workspace.path, "add", "tracked.txt")
    T.git(workspace.path, "commit", "-q", "-m", "Edit " .. i)
    vim.cmd.tabnew()
    vim.cmd.tabclose()
  end
  assert(vim.wait(3000, function() return not workspace.refreshing end, 10))
end)

T.done("regression #28: background status refreshes never acquire index.lock")
