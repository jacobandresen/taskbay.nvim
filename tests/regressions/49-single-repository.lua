-- #49: Taskbay starts only inside a single Git repository; elsewhere it waits in standby and
-- explains what it needs.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-49",
})
local core = require("taskbay.core")
local keys = core.settings().keys
local temp = core.real(T.temp)
-- Notifications are wrapped to the screen: compare them with whitespace collapsed.
local function said(text, from)
  local want = text:gsub("%s+", " ")
  for index = from, #T.messages do
    if T.messages[index]:gsub("%s+", " "):find(want, 1, true) then return true end
  end
  return false
end
local function scope(path)
  local root, problem = core.scope(path)
  return root, problem or ""
end

local repo = T.create_repository("repo").root
T.create_repository("other")
local empty = temp .. "/empty"
vim.fn.mkdir(empty, "p")

T.case("one repository root, and its linked worktrees, are accepted", function()
  assert(scope(repo) == repo)
  vim.fn.mkdir(repo .. "/sub", "p")
  assert(scope(repo .. "/sub") == repo, "Subdirectories resolve to their repository root")
  T.git(repo, "worktree", "add", "-q", "-b", "task/1", temp .. "/repo-worktrees/task-1")
  assert(scope(temp .. "/repo-worktrees/task-1") == temp .. "/repo-worktrees/task-1")
end)

T.case("outside Git the message says what to do", function()
  local root, problem = scope(empty)
  assert(not root and problem:find("^Taskbay requires an active Git repository%.\n")
    and problem:find("git init", 1, true), problem)
  root, problem = scope(temp)
  assert(not root and problem:find("^Taskbay requires exactly one Git repository, but ")
    and problem:find("holds 2 (other, repo).\n:cd into the one", 1, true), problem)
  vim.fn.mkdir(empty .. "/only", "p")
  T.git(empty .. "/only", "init", "-q")
  root, problem = scope(empty)
  assert(not root and problem:find("only/ is: :cd only", 1, true), problem)
  for _, name in ipairs({ "a", "b", "c", "d" }) do T.git(temp, "init", "-q", "many/" .. name) end
  root, problem = scope(temp .. "/many")
  assert(not root and problem:find("(a, b, c, d)", 1, true) and not problem:find("…", 1, true), problem)
  T.git(temp, "init", "-q", "many/e")
  root, problem = scope(temp .. "/many")
  assert(not root and problem:find("holds 5 (a, b, c, d, …)", 1, true), problem)
  vim.fn.delete(empty .. "/only", "rf")
end)

T.case("nested repositories are ambiguous", function()
  T.git(repo, "init", "-q", "inner")
  local root, problem = scope(repo .. "/inner")
  assert(not root and problem:find("^Taskbay requires exactly one Git repository, but ")
    and problem:find("is nested inside", 1, true), problem)
  vim.fn.delete(repo .. "/inner", "rf")
end)

T.case("a missing git binary is named", function()
  local path = vim.env.PATH
  vim.env.PATH = empty
  local root, problem = scope(repo)
  vim.env.PATH = path
  assert(not root and problem:find("^Taskbay requires Git%."), problem)
end)

T.case("standby explains itself, then starts on :cd into a repository", function()
  vim.cmd.cd(empty)
  require("taskbay").setup({})
  assert(next(vim.fn.maparg(keys.toggle, "n", false, true)) == nil, "Standby maps no task keys")
  assert(vim.fn.exists(":TaskbaySetup") == 2, "Agent setup works anywhere")
  local first = #T.messages + 1
  vim.cmd("TaskbayNew")
  vim.fn.maparg(keys.panel, "n", false, true).callback()
  assert(said("Taskbay requires an active Git repository.", first)
    and #T.messages == first + 1, table.concat(T.messages, "\n"))
  vim.cmd.cd(repo)
  assert(said("Taskbay is ready in", first), table.concat(T.messages, "\n"))
  assert(next(vim.fn.maparg(keys.toggle, "n", false, true)) ~= nil, "Taskbay set itself up")
  assert(#vim.api.nvim_get_autocmds({ group = "taskbay" }) > 0, "Setup must install core lifecycle autocmds")
  vim.cmd.cd(empty) -- leaving does not stop a started Taskbay
  assert(vim.fn.exists(":TaskbayQuit") == 2)
end)

T.case("standby starts when a buffer of a repository is opened", function()
  require("taskbay.ui").standby()
  vim.cmd.enew() -- outside any repository: stays in standby
  assert(vim.fn.exists(":TaskbayQuit") == 2 and vim.api.nvim_get_commands({}).TaskbayQuit.nargs == "*")
  local first = #T.messages + 1
  vim.cmd.edit(vim.fn.fnameescape(repo .. "/README.md"))
  assert(said("Taskbay is ready in", first) and vim.api.nvim_get_commands({}).TaskbayQuit.nargs == "0",
    table.concat(T.messages, "\n"))
end)

T.case("standby starts on :cd even when a file outside Git is open", function()
  local outside = empty .. "/notes.txt"
  vim.fn.writefile({ "note" }, outside)
  vim.cmd.cd(empty)
  vim.cmd.edit(vim.fn.fnameescape(outside))
  require("taskbay.ui").standby()
  local first = #T.messages + 1
  vim.cmd.cd(repo)
  assert(said("Taskbay is ready in", first) and vim.api.nvim_get_commands({}).TaskbayQuit.nargs == "0",
    table.concat(T.messages, "\n"))
end)

T.case("standby keys and commands run once inside a repository", function()
  vim.cmd.cd(repo)
  require("taskbay.ui").standby()
  local remote = core.settings().remote_enabled
  vim.cmd("TaskbayRemote")
  assert(core.settings().remote_enabled ~= remote, "The command replays after setup")
  require("taskbay.ui").standby()
  vim.fn.maparg(keys.remote, "n", false, true).callback()
  assert(core.settings().remote_enabled == remote, "The key runs its action after setup")
end)

T.case("starting in a folder holding two repositories waits until :cd picks one", function()
  local two = temp .. "/two"
  for _, name in ipairs({ "api", "web" }) do T.git(temp, "init", "-q", "two/" .. name) end
  vim.cmd.cd(two)
  vim.cmd.enew()
  local first = #T.messages + 1
  require("taskbay").setup({})
  local function standby() return vim.api.nvim_get_commands({}).TaskbayQuit.nargs == "*" end
  assert(standby(), "Startup must wait outside a single repository")
  vim.cmd("Taskbay")
  assert(said("Taskbay requires exactly one Git repository, but ", first)
    and said("holds 2 (api, web).\n:cd into the one to work on.", first),
    table.concat(T.messages, "\n"))
  assert(standby(), "A refused :Taskbay must not set Taskbay up")
  vim.cmd.cd(two .. "/api")
  assert(not standby() and said("Taskbay is ready in", first), table.concat(T.messages, "\n"))
end)

T.case("messages fit narrow screens, breaking long paths after a slash", function()
  local columns = vim.o.columns
  vim.o.columns = 60 -- a 24-cell wide notification
  local deep = temp .. "/some-long-folder/another-folder"
  vim.fn.mkdir(deep, "p")
  vim.cmd.cd(deep)
  require("taskbay.ui").standby()
  local first = #T.messages + 1
  vim.cmd("Taskbay")
  vim.o.columns = columns
  local message = T.messages[first]
  for _, line in ipairs(vim.split(message, "\n")) do
    assert(vim.fn.strdisplaywidth(line) <= 22, "Line overflows: " .. line .. "\n" .. message)
  end
  assert(message:find("\nsome%-long%-folder/", 1), message)
  assert(said("Taskbay requires an active Git repository.", first), message)
  assert(core.fit(string.rep("x", 50)) == string.rep("x", 30) .. "\n" .. string.rep("x", 20),
    "Words without a slash are cut at the width")
end)

T.done("regression #49: Taskbay starts only inside a single Git repository")
