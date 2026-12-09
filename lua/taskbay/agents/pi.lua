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
---@class taskbay.AgentSpec
---@field session string
---@field session_file? string
---@field name string
---@field prompt_file? string

---@class taskbay.AgentDriver
---@field title string
---@field dir? string
---@field delegation? string
local M = { title = "Pi" }
local function core() return require("taskbay.core") end

M.dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":h:h:h:h") .. "/agents/pi"

-- Taskbay chooses the session, mode and messages of each run: these arguments in settings.pi.args
-- would open another session, keep none (nothing to resume), leave the terminal UI, or turn the
-- extension and prompt arguments that follow into messages.
local RESERVED = {
  ["--session"] = true, ["--session-id"] = true, ["--no-session"] = true, ["--continue"] = true, ["-c"] = true,
  ["--resume"] = true, ["-r"] = true, ["--fork"] = true, ["--mode"] = true, ["--print"] = true, ["-p"] = true,
  ["--export"] = true, ["--help"] = true, ["-h"] = true, ["--version"] = true, ["-v"] = true,
  ["--list-models"] = true, ["--name"] = true, ["-n"] = true, ["--"] = true,
}

-- settings.pi: cmd (default "pi"), args (extra arguments, e.g. a theme or --thinking), provider, model.
local function options()
  local opts = vim.tbl_extend("force", { cmd = "pi", args = {} }, core().settings().pi or {})
  assert(type(opts.cmd) == "string" and vim.trim(opts.cmd) ~= "", "taskbay pi.cmd must be a command name or path")
  assert(vim.islist(opts.args) and vim.iter(opts.args):all(function(a) return type(a) == "string" end),
    "taskbay pi.args must be a list of strings, e.g. { \"--thinking\", \"high\" }")
  for _, arg in ipairs(opts.args) do
    local flag = arg:match("^([^=]+)=") or arg
    assert(not RESERVED[flag], "taskbay pi.args must not contain " .. flag .. ": Taskbay sets each run's session and prompt")
  end
  for _, key in ipairs({ "provider", "model" }) do
    assert(opts[key] == nil or (type(opts[key]) == "string" and vim.trim(opts[key]) ~= ""
      and not vim.startswith(opts[key], "-")), "taskbay pi." .. key .. " must be a non-flag string")
  end
  assert(not opts.provider or opts.model, "taskbay pi.provider needs pi.model (pi only uses --provider with --model)")
  return opts
end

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
  local ok, matches = pcall(function()
    local header = vim.json.decode(vim.fn.readfile(file, "", 1)[1] or "")
    return type(header) == "table" and header.type == "session" and type(header.cwd) == "string"
      and core().real(header.cwd) == workspace.path and header.id == workspace.session
  end)
  return ok and matches or false
end

function M.terminal() return (base()) end

function M.show_on_startup() return options().show_on_startup == true end

function M.review(model)
  return "Use the existing subagent tool with agent: reviewer, async: false, model: " .. model
    .. " and the current cwd. Review this task's changes against its description and repository instructions. "
    .. "Do not edit files, use workflow scripts, or start background agents."
end

M.delegation = "If explicitly asked to delegate, use pi-subagents in the foreground with async: false, "
  .. "the current cwd, an explicit provider/model ID matching your active session model, "
  .. "and no managed worktree. Do not start background or external agents."

local installing = false
function M.install()
  assert(vim.fn.executable("npm") == 1, "npm is required to install pi-subagents")
  -- Two npm ci runs in one directory corrupt node_modules.
  assert(not installing, "The pi extension is already being installed")
  installing = true
  local ok, result = pcall(core().run, { "npm", "ci", "--ignore-scripts", "--omit=dev" }, M.dir, false, nil, core().long)
  installing = false
  if not ok then error(result, 0) end
  return "Pinned pi-subagents installed.\n" .. vim.trim(result.stdout)
end

return M
