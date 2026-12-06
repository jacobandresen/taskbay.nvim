-- #68: a worktree rename keeps edits typed into one of its files while Git moves it.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-68" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
T.faults({ "git" })

T.case("edits made during the move stay in the buffer, unsaved", function()
  local task = tasks.create(repository, "Old title")
  local workspace = T.await(function() return core.prepare(repository, task, "HEAD", true) end)
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/README.md"))
  local buf = vim.api.nvim_get_current_buf()
  tasks.update(vim.tbl_extend("force", task, { task_root = repository.root }), "New title", "")
  vim.env.TASKBAY_SLOW = "git worktree move=800ms"
  local done = false
  core.task(function() core.refresh(workspace) done = true end)
  T.sleep(300)
  vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "typed during the move" })
  assert(vim.wait(10000, function() return done end, 20))
  vim.env.TASKBAY_SLOW = nil
  assert(workspace.path:find("1%-new%-title$"), "The worktree must move: " .. workspace.path)
  assert(vim.api.nvim_buf_get_name(buf) == workspace.path .. "/README.md", "The buffer must follow the move")
  assert(vim.bo[buf].modified and vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1] == "typed during the move",
    "The edit must survive")
  assert(table.concat(T.messages, "\n"):find("Kept unsaved changes", 1, true), "The user must be told")
end)

T.case("a failing buffer update during rename reports a warning and still updates other buffers", function()
  local repo2 = T.create_repository("repo2", { ["README.md"] = { "# repo2" }, ["other.txt"] = { "other" } })
  local ws, task = T.prepare(repo2, "First title")
  vim.cmd.edit(vim.fn.fnameescape(ws.path .. "/README.md"))
  local readme = vim.api.nvim_get_current_buf()
  vim.cmd.edit(vim.fn.fnameescape(ws.path .. "/other.txt"))
  local other = vim.api.nvim_get_current_buf()
  -- Pre-create a buffer already named after the destination of README.md so renaming readme raises E95.
  local expected_path = vim.fs.dirname(ws.path) .. "/1-second-title"
  local blocker = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(blocker, expected_path .. "/README.md")
  T.messages = {}
  tasks.update(vim.tbl_extend("force", task, { task_root = repo2.root }), "Second title", "")
  T.await(function() core.refresh(ws) end)
  assert(ws.path == expected_path, "The worktree must move: " .. ws.path)
  assert(T.notified("Cannot update the buffer of " .. expected_path .. "/README.md"),
    "A failed buffer update must warn: " .. table.concat(T.messages, "\n"))
  assert(vim.api.nvim_buf_get_name(other) == expected_path .. "/other.txt",
    "Other buffers must still update to the new worktree path")
  assert(vim.api.nvim_buf_get_name(readme) ~= expected_path .. "/README.md",
    "The blocked buffer stays on its old name")
end)

T.done("regression #68: worktree renames keep unsaved edits")
