-- #90: finishing merges the destination into the task's worktree first, so conflicts stay there.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-90" })
local core = require("taskbay.core")
local repository = T.create_repository("repo")
local root = core.real(repository.root)
core.setup()
vim.cmd.cd(vim.fn.fnameescape(root))

local function commit(file, lines)
  T.write(root .. "/" .. file, lines)
  T.git(root, "add", file)
  T.git(root, "commit", "-q", "-m", "Change " .. file)
  return T.git(root, "rev-parse", "HEAD")
end
local function finish(workspace, steps)
  T.choose(steps)
  T.await(function() core.finish(workspace) end)
end
local function merging(workspace)
  return vim.system({ "git", "-C", workspace.path, "rev-parse", "-q", "--verify", "MERGE_HEAD" }):wait().code == 0
end
local function clean(head)
  assert(T.git(root, "status", "--porcelain", "-uno") == "" and T.git(root, "rev-parse", "HEAD") == head,
    "The main checkout must stay untouched")
end
local merge = { match = "Finish", answer = "Commit and merge" }

T.case("a branch behind its destination merges without conflicts and keeps first-parent history", function()
  local workspace = T.prepare(repository, "Behind")
  T.write(workspace.path .. "/task.txt", { "task" })
  local head = commit("main.txt", { "main" })
  finish(workspace, { merge })
  assert(workspace.finished and T.git(root, "rev-parse", "HEAD^1") == head, "The destination stays the first parent")
  assert(vim.uv.fs_stat(root .. "/task.txt") and vim.uv.fs_stat(root .. "/main.txt"))
end)

local workspace, head
T.case("a conflict stays in the worktree and can be undone", function()
  workspace = T.prepare(repository, "Conflict")
  T.write(workspace.path .. "/README.md", { "task" })
  head = commit("README.md", { "main" })
  finish(workspace, { merge, { match = "README.md", answer = "Undo the merge in the worktree" } })
  assert(not merging(workspace) and not workspace.finished)
  assert(vim.fn.readfile(workspace.path .. "/README.md")[1] == "task", "The task's work is back")
  clean(head)
end)

T.case("unresolved conflicts are never committed", function()
  finish(workspace, { merge, { match = "merge conflicts", answer = "Resolve them myself" } })
  assert(core.current() == workspace and merging(workspace), "The task's tab opens on the conflict")
  -- Finishing again asks about the conflicts instead of committing their markers.
  local before = T.git(workspace.path, "rev-parse", "HEAD")
  finish(workspace, { { match = "README.md", answer = "Resolve them myself" } })
  assert(T.git(workspace.path, "rev-parse", "HEAD") == before and merging(workspace))
  clean(head)
end)

T.case("the agent is asked to resolve them, stopped or running", function()
  local ask = { match = "merge conflicts", answer = "Ask the agent to resolve them" }
  finish(workspace, { ask })
  local job = core.jobs[workspace.id]
  local function asked()
    return select(2, T.received(workspace):gsub("Resolve every conflict", ""))
  end
  assert(vim.wait(5000, function() return asked() == 1 end, 10), "A started agent gets the conflicts")
  finish(workspace, { ask })
  assert(vim.wait(5000, function() return asked() == 2 end, 10) and core.jobs[workspace.id] == job,
    "A running agent gets them in the same conversation")
  clean(head)
end)

T.case("a resolution finishes, also one that keeps the task's side", function()
  T.write(workspace.path .. "/README.md", { "task" })
  T.git(workspace.path, "add", "README.md")
  assert(T.git(workspace.path, "status", "--porcelain") == "" and merging(workspace), "Nothing changed but the merge")
  finish(workspace, { { match = "Finish", answer = "Stop the agent, commit and merge" } })
  assert(workspace.finished and not merging(workspace))
  assert(T.git(root, "rev-parse", "HEAD^1") == head, "The destination stays the first parent after a retry too")
  assert(vim.fn.readfile(root .. "/README.md")[1] == "task" and T.git(root, "status", "--porcelain", "-uno") == "")
end)

T.case("a merge refused without conflicts is reported and leaves no merge behind", function()
  local refused = T.prepare(repository, "Refused")
  T.write(refused.path .. "/refused.txt", { "task" })
  head = commit("other.txt", { "main" })
  local hook = root .. "/.git/hooks/pre-merge-commit"
  T.write(hook, { "#!/bin/sh", "echo no merges today >&2", "exit 1" })
  assert(vim.uv.fs_chmod(hook, 493))
  T.choose({ merge })
  T.fails(function() T.await(function() core.finish(refused) end) end, "no merges today")
  vim.uv.fs_unlink(hook)
  assert(not merging(refused) and not refused.finished)
  clean(head)
end)

T.done("regression #90: merge conflicts stay in the task's worktree")
