-- #91: finish_check must pass in the worktree before a task lands.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-91" })
local core = require("taskbay.core")
local repository = T.create_repository("repo")
local root = core.real(repository.root)
core.setup()
vim.cmd.cd(vim.fn.fnameescape(root))
local merge = { match = "Check: ", answer = "Commit and merge" }

T.case("finish_check and worktree_setup must be commands", function()
  for _, name in ipairs({ "finish_check", "worktree_setup" }) do
    for _, value in ipairs({ " ", 1 }) do
      vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay, { [name] = value })
      T.fails(core.settings, "taskbay." .. name .. " must be a shell command")
    end
    local settings = vim.g.taskbay
    settings[name] = nil
    vim.g.taskbay = settings
  end
end)

local workspace = T.prepare(repository, "Checked")
T.write(workspace.path .. "/result.txt", { "wrong" })
T.configure({ finish_check = [[printf '\033[31mchecking %s\033[0m\n' "$TASKBAY_ROOT" >&2; grep -q right result.txt]] })

T.case("a failing check shows its output and lands nothing when cancelled", function()
  T.choose({ merge, { match = "exit code 1", before = function(message)
    assert(message:find("\nchecking " .. root, 1, true), "Plain output with the main checkout: " .. message)
  end, answer = "Cancel" } })
  T.await(function() core.finish(workspace) end)
  assert(not workspace.finished and not vim.uv.fs_stat(root .. "/result.txt"))
end)

T.case("the agent can be asked to fix it", function()
  T.choose({ merge, { match = "check failed", answer = "Ask the agent to fix it" } })
  T.await(function() core.finish(workspace) end)
  assert(vim.wait(5000, function() return T.received(workspace):find("Fix the cause", 1, true) ~= nil end, 10))
  assert(not workspace.finished)
  local job = core.jobs[workspace.id]
  assert(T.await(function() return core.stop_wait(workspace, job) end))
end)

T.case("a passing check lands the task", function()
  T.write(workspace.path .. "/result.txt", { "right" })
  T.choose({ merge })
  T.await(function() core.finish(workspace) end)
  assert(workspace.finished and vim.uv.fs_stat(root .. "/result.txt"))
end)

T.case("a failing check can be overruled", function()
  local other = T.prepare(repository, "Overruled")
  T.write(other.path .. "/result.txt", { "wrong" })
  T.choose({ merge, { match = "check failed", answer = "Finish anyway" } })
  T.await(function() core.finish(other) end)
  assert(other.finished)
end)

T.case("a destination that moved during the check is not merged into unseen", function()
  local other = T.prepare(repository, "Moved")
  T.write(other.path .. "/moved.txt", { "task" })
  T.configure({ finish_check = 'git -C "$TASKBAY_ROOT" commit -q --allow-empty -m moved' })
  T.choose({ merge })
  T.fails(function() T.await(function() core.finish(other) end) end, "got new commits while finishing")
  assert(not other.finished and not vim.uv.fs_stat(root .. "/moved.txt"))
end)

T.done("regression #91: the finish check guards the merge")
