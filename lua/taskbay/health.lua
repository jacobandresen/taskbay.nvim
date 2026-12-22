-- :checkhealth taskbay
local M = {}
local health = vim.health

-- Whether files can be created in dir, or in the nearest existing directory it would be made in.
local function writable(dir)
  while not vim.uv.fs_stat(dir) and vim.fs.dirname(dir) ~= dir do dir = vim.fs.dirname(dir) end
  return vim.fn.isdirectory(dir) == 1 and vim.uv.fs_access(dir, "W") == true
end

-- Failures as Taskbay words them, without the source position in front.
local function reason(err) return (tostring(err):gsub("^[^\n]-%.lua:%d+: ", "")) end

local function check_tracker(settings)
  if not settings.remote_enabled then return health.info("The issue tracker integration is off (remote_enabled)") end
  if settings.remote ~= "github" then return health.info("Issue tracker driver: " .. tostring(settings.remote)) end
  if vim.fn.executable("gh") == 0 then
    return health.error("gh is not installed", "Install it from https://cli.github.com")
  end
  local result = vim.system({ "gh", "auth", "status" }, { text = true, timeout = 10000 }):wait()
  if result.code == 0 then return health.ok("gh is logged in") end
  health.error("gh is not logged in, or GitHub cannot be reached", "Run: gh auth login")
end

function M.check()
  local core = require("taskbay.core")
  health.start("taskbay")
  if vim.fn.has("nvim-0.12") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.12 or newer is required")
  end
  if vim.fn.executable("git") == 1 then health.ok("git is installed") else health.error("git is not installed") end
  if pcall(require, "snacks") then
    health.ok("snacks.nvim is installed")
  else
    health.error("snacks.nvim is not installed", "Add folke/snacks.nvim to the plugin's dependencies")
  end

  local valid, settings = pcall(core.settings)
  if not valid then return health.error("Invalid options: " .. reason(settings)) end
  health.ok("Options are valid")
  if writable(settings.state_dir) then
    health.ok("State directory is writable: " .. settings.state_dir)
  else
    health.error("State directory is not writable: " .. settings.state_dir)
  end
  local ready, problem = pcall(function() core.agent().check() end)
  if ready then health.ok("Agent is available: " .. core.agent().title) else health.error(reason(problem)) end
  check_tracker(settings)
end

return M
