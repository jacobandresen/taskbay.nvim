-- #92: worktree_setup prepares each new worktree once, before its agent starts.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-92" })
local core = require("taskbay.core")
local repository = T.create_repository("repo", { [".gitignore"] = { ".env", "runs" } })
core.setup()
T.write(repository.root .. "/.env", { "SECRET=1" })

T.case("a failed setup starts no agent and runs again on the next start", function()
  T.configure({ worktree_setup = "echo no network; exit 3" })
  local workspace = T.prepare(repository, "Setup")
  assert(T.saved(workspace).setup_pending)
  T.fails(function() T.await(function() core.start(workspace) end) end, "Worktree setup failed (exit code 3)")
  assert(not core.jobs[workspace.id] and T.saved(workspace).setup_pending)

  T.configure({ worktree_setup = 'cp "$TASKBAY_ROOT/.env" . && echo run >> runs' })
  local job = T.start(workspace)
  assert(vim.fn.readfile(workspace.path .. "/.env")[1] == "SECRET=1", "Ignored files reach the worktree")
  assert(not T.saved(workspace).setup_pending)
  assert(T.await(function() return core.stop_wait(workspace, job) end))
  job = T.start(workspace)
  assert(#vim.fn.readfile(workspace.path .. "/runs") == 1, "A resumed agent needs no second setup")
  assert(T.await(function() return core.stop_wait(workspace, job) end))
end)

T.case("a setup that hangs is reported as timed out", function()
  local workspace = T.prepare(repository, "Hangs")
  T.configure({ worktree_setup = "exec sleep 20" })
  local long = core.long
  core.long = 100
  local ok, err = pcall(T.await, function() core.start(workspace) end)
  core.long = long
  assert(not ok and tostring(err):find("timed out", 1, true), tostring(err))
end)

T.done("regression #92: new worktrees are set up before their agent starts")
