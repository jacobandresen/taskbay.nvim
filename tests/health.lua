-- :checkhealth taskbay. Run: timeout 60 nvim --headless -u NONE -i NONE -l tests/health.lua
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/lib.lua")({ name = "health" })
local health = require("taskbay.health")
local restores, report = {}, {}
local function stub(...) restores[#restores + 1] = T.stub(...) end
for _, kind in ipairs({ "start", "ok", "info", "error" }) do
  stub(vim.health, kind, function(message) report[#report + 1] = kind .. ": " .. message end)
end
local function check()
  report = {}
  health.check()
  return table.concat(report, "\n")
end
local function has(text, wanted) assert(text:find(wanted, 1, true), "Expected " .. wanted .. " in:\n" .. text) end
local missing, logged_in = {}, true
local executable, system = vim.fn.executable, vim.system
stub(vim.fn, "executable", function(name)
  if missing[name] then return 0 end
  return name == "gh" and 1 or executable(name)
end)
stub(vim, "system", function(argv, ...)
  if argv[1] ~= "gh" then return system(argv, ...) end
  return { wait = function() return { code = logged_in and 0 or 1 } end }
end)
package.loaded.snacks = {}

T.case("a working setup reports no errors", function()
  local text = check()
  assert(not text:find("error:", 1, true), text)
  has(text, "ok: Agent is available: Pi")
  has(text, "info: The issue tracker integration is off")
  T.configure({ remote_enabled = true })
  has(check(), "ok: gh is logged in")
  T.configure({ remote = "gitlab" })
  has(check(), "info: Issue tracker driver: gitlab")
  T.configure({ remote = "github" })
end)

T.case("everything missing is reported at once", function()
  logged_in = false
  has(check(), "error: gh is not logged in")
  missing = { git = true, gh = true }
  package.loaded.snacks = nil
  package.preload.snacks = function() error("no snacks") end
  local pi, state_dir = vim.g.taskbay.pi, vim.g.taskbay.state_dir
  T.write(T.temp .. "/file", { "" })
  T.configure({ pi = { cmd = "no-such-agent" }, state_dir = T.temp .. "/file/state" })
  local restore = T.stub(vim.fn, "has", function() return 0 end)
  local text = check()
  restore()
  for _, wanted in ipairs({ "error: Neovim 0.12", "error: git is not", "error: snacks.nvim is not",
    "error: State directory is not writable", "error: pi is not installed", "error: gh is not installed" }) do
    has(text, wanted)
  end
  T.configure({ pi = pi, state_dir = state_dir, max_agents = 0 })
  has(check(), "error: Invalid options: taskbay.max_agents must be a positive integer")
end)

for _, restore in ipairs(restores) do restore() end
T.done("taskbay health: working, missing and misconfigured setups")
