-- taskbay: task workspaces for coding agents. Write tasks as Markdown in .tasks/, run each
-- in its own Git worktree with its own agent, review the diff and merge it back; optionally
-- import and publish issues from a tracker. See the README for options and keys.
local M = {}

-- opts become vim.g.taskbay (later changes to vim.g.taskbay apply at once). Inside a single
-- Git repository the keys, commands and autocommands are set up; elsewhere Taskbay waits in
-- standby until it is used from (or :cd enters) one.
local started
function M.setup(opts)
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, opts or {})
  local ui = require("taskbay.ui")
  if not require("taskbay.core").scope() then return ui.standby() end
  ui.setup()
  -- The first setup is Neovim's startup (also when a plugin manager loads Taskbay after VimEnter).
  if started then return end
  started = true
  -- Once Neovim first waits for input: after VimEnter, and at once when loaded after it.
  vim.api.nvim_create_autocmd("SafeState", { once = true, callback = function() require("taskbay.terminal").startup() end })
end

-- For a statusline: the current task tab's agent, task and status.
function M.statusline() return require("taskbay.ui").statusline() end

-- The changed-files picker of the current task (or of the current repository).
function M.review() return require("taskbay.review").review(require("taskbay.core").current()) end

return M
