-- #88: the tabline's branch comes from the HEAD file; Git is asked only when that names none.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-88" })
local core = require("taskbay.core")
local repo = T.create_repository("repo").root

-- core.branch(dir) and how many processes it started.
local function branch(dir)
  local system, spawned = vim.system, 0
  vim.system = function(...) spawned = spawned + 1; return system(...) end
  local ok, name = pcall(core.branch, dir)
  vim.system = system
  assert(ok, name)
  return name, spawned
end

T.case("a branch is read without Git and a checkout shows at once", function()
  local name, spawned = branch(repo)
  assert(name == "main" and spawned == 0, name)
  T.git(repo, "switch", "-q", "-c", "feature/one")
  name, spawned = branch(repo)
  assert(name == "feature/one" and spawned == 0, name)
end)

T.case("a detached HEAD, a linked worktree and a reftable repository ask Git", function()
  T.git(repo, "checkout", "-q", "--detach")
  local name, spawned = branch(repo)
  assert(name == T.git(repo, "rev-parse", "--short", "HEAD") and spawned == 2, name)
  assert(select(2, branch(repo)) == 0, "Git's answer is kept")
  local linked = T.temp .. "/linked"
  T.git(repo, "worktree", "add", "-q", "-b", "side", linked)
  assert(branch(linked) == "side")
  T.git(T.temp, "init", "-q", "-b", "tables", "--ref-format=reftable", "reftable")
  assert(branch(T.temp .. "/reftable") == "tables")
end)

T.case("outside Git there is no branch", function() assert(branch(T.temp) == nil) end)

T.done("regression #88: the branch is read without starting Git")
