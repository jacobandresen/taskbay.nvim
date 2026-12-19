-- #89: refreshing a task whose worktree already has its name only counts the changed files.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-89" })
local core = require("taskbay.core")
local repo = T.create_repository("repo")
local workspace, task = T.prepare(repo, "First title")

-- The Git commands a refresh runs.
local function refresh()
  local commands = {}
  local restore = T.stub(core, "run", (function(run)
    return function(argv, ...)
      commands[#commands + 1] = table.concat(argv, " ")
      return run(argv, ...)
    end
  end)(core.run))
  T.await(function() core.refresh(workspace) end)
  restore()
  return commands
end

T.case("a named worktree is refreshed with git status alone", function()
  local commands = refresh()
  assert(#commands == 1 and commands[1]:find(" status ", 1, true), vim.inspect(commands))
end)

T.case("a new title still renames the worktree and its branch", function()
  T.write(repo.root .. "/.tasks/" .. task.task_file, { "# Second title", "", "" })
  refresh()
  assert(vim.fs.basename(workspace.path) == "1-second-title", workspace.path)
  assert(T.git(workspace.path, "branch", "--show-current") == "task/1-second-title")
  assert(#refresh() == 1)
end)

T.done("regression #89: a refresh runs Git only where needed")
