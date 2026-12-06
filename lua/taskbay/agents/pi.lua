-- pi agent driver (https://github.com/earendil-works/pi).
--
-- An agent driver is a module taskbay.agents.<name>; settings.agent picks it. Core starts
-- the command in a terminal inside the task's worktree and watches the status file the
-- agent writes (JSON: version 1, run, sequence, activity idle/working/waiting/exited,
-- outcome, cwd, session, session_file, model). Here pi reports through the bundled
-- extension (agents/pi/extension.ts).
--
--   title                          display name
--   check()                        assert the agent can start
--   command(spec) -> argv          spec: session, session_file, name, prompt_file (new
--                                  conversations only)
--   env(status_file, run) -> env   process environment for status reporting
--   session_matches(file, workspace) -> bool
--                                  a saved session belongs to the workspace
--   terminal() -> argv             a standalone agent outside any task
local M = { title = "Pi" }
local function core() return require("taskbay.core") end

M.dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h:h") .. "/agents/pi"

-- settings.pi: cmd (default "pi"), args (extra arguments, e.g. a theme or --thinking), provider, model.
local function options() return vim.tbl_extend("force", { cmd = "pi", args = {} }, core().settings().pi or {}) end

function M.check() assert(vim.fn.executable(options().cmd) == 1, "pi is not installed") end

local function base()
  local opts = options()
  return vim.list_extend({ opts.cmd }, opts.args), opts
end

function M.command(spec)
  local argv, opts = base()
  vim.list_extend(argv, { "--extension", M.dir .. "/extension.ts" })
  if opts.provider then vim.list_extend(argv, { "--provider", opts.provider }) end
  if opts.model then vim.list_extend(argv, { "--model", opts.model }) end
  if spec.session_file then
    vim.list_extend(argv, { "--session", spec.session_file })
  else
    vim.list_extend(argv, { "--session-id", spec.session, "--name", spec.name })
  end
  if spec.prompt_file then vim.list_extend(argv, { "--", "@" .. spec.prompt_file, "Implement the attached task." }) end
  return argv
end

function M.env(status_file, run) return { NVIM_PI_STATUS = status_file, NVIM_PI_RUN = run } end

function M.session_matches(file, workspace)
  local ok, header = pcall(vim.json.decode, vim.fn.readfile(file, "", 1)[1] or "")
  return ok and type(header) == "table" and header.type == "session" and type(header.cwd) == "string"
    and core().real(header.cwd) == workspace.path and header.id == workspace.session
end

function M.terminal() return (base()) end

return M
