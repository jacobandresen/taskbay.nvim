-- #44: contextual keys may remove only mappings Taskbay installed and still owns.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-44", settings = { keys = { task = "<F8>", review = "<F9>", send = "<F10>" } },
})
local terminal = require("taskbay.terminal")
local keys = require("taskbay.core").settings().keys
local active = false
terminal.available = function() return active end
local function mapped(key, mode) return vim.fn.maparg(key, mode or "n", false, true) end
local function refresh(available)
  active = available
  vim.b.taskbay_task = available and { target = {} } or nil
  vim.api.nvim_exec_autocmds("BufEnter", { modeline = false })
  local done = false
  vim.schedule(function() done = true end)
  assert(vim.wait(1000, function() return done end, 10), "Mapping refresh did not run")
end
local function clear()
  for _, key in ipairs({ keys.task, keys.review, keys.send }) do
    for _, mode in ipairs({ "n", "x" }) do pcall(vim.keymap.del, mode, key) end
  end
end

T.case("existing user mappings survive setup and refresh", function()
  local user = function() end
  vim.keymap.set("n", keys.task, "<Nop>")
  vim.keymap.set("n", keys.review, user)
  vim.keymap.set("n", keys.send, user)
  vim.keymap.set("x", keys.send, "<Nop>")
  require("taskbay.ui").setup()
  refresh(false)
  assert(mapped(keys.task).rhs == "<Nop>")
  assert(mapped(keys.review).callback == user and mapped(keys.send).callback == user)
  assert(mapped(keys.send, "x").rhs == "<Nop>")
  refresh(true)
  assert(mapped(keys.task).rhs == "<Nop>" and mapped(keys.send).callback == user)
  refresh(false)
  assert(mapped(keys.review).callback == user and mapped(keys.send, "x").rhs == "<Nop>")
  clear()
end)

T.case("Taskbay mappings disappear when their actions are unavailable", function()
  refresh(true)
  for _, key in ipairs({ keys.task, keys.review, keys.send }) do assert(mapped(key).callback) end
  assert(mapped(keys.send, "x").callback)
  refresh(false)
  for _, key in ipairs({ keys.task, keys.review, keys.send }) do assert(next(mapped(key)) == nil) end
  assert(next(mapped(keys.send, "x")) == nil)
end)

T.case("user replacements of installed mappings survive", function()
  refresh(true)
  local replacement = function() end
  vim.keymap.set("n", keys.send, replacement)
  vim.keymap.set("x", keys.send, "<Nop>")
  refresh(false)
  assert(mapped(keys.send).callback == replacement)
  assert(mapped(keys.send, "x").rhs == "<Nop>")
  assert(next(mapped(keys.task)) == nil and next(mapped(keys.review)) == nil)
  clear()
end)

T.case("buffer-local shadows are not mistaken for owned global mappings", function()
  refresh(true)
  local owned = mapped(keys.send).callback
  vim.keymap.set("n", keys.send, owned, { buffer = 0 })
  refresh(false)
  assert(mapped(keys.send).buffer == 1 and mapped(keys.send).callback == owned)
  local global
  for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
    if map.lhs == keys.send then global = map end
  end
  assert(global and global.callback == owned, "A buffer-local shadow must not delete the global mapping")
  vim.keymap.del("n", keys.send, { buffer = 0 })
  refresh(false)
  assert(next(mapped(keys.send)) == nil, "The owned global mapping is removed once it is visible again")
end)

T.done("regression #44: contextual keys preserve foreign mappings and remove only owned globals")
