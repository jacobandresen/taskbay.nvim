-- Stopping a task's agent from its tab: Space a x and :TaskbayStop, without the panel.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-84",
})
local core, tasks = require("taskbay.core"), require("taskbay.store")
local repository = T.create_repository("repo")
vim.api.nvim_set_current_dir(repository.root)
require("taskbay.ui").setup()
local key = core.settings().keys.stop

local function mapped() return next(vim.fn.maparg(key, "n", false, true)) ~= nil end
local function refresh()
  vim.api.nvim_exec_autocmds("BufEnter", { modeline = false })
  local done = false
  vim.schedule(function() done = true end)
  assert(vim.wait(1000, function() return done end, 10), "Mapping refresh did not run")
end

T.case("the stop key exists only while the current task's agent runs, and stops it", function()
  refresh()
  assert(not mapped(), "No task tab: no stop key")
  local task = tasks.create(repository, "Stop from the tab")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  core.open(workspace)
  refresh()
  assert(not mapped(), "A prepared task without an agent has nothing to stop")
  local job = T.start(workspace)
  refresh()
  assert(mapped(), "A running agent maps the stop key")
  vim.fn.feedkeys(vim.keycode(key), "xt")
  assert(vim.wait(5000, function() return job.exited end, 10), "The stop key stops the agent")
  assert(core.status(workspace) == "stopped", "Stopped by request, not an error: " .. core.status(workspace))
  local function tab_open()
    for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
      if vim.t[tab].taskbay_workspace == workspace.id then return true end
    end
    return false
  end
  assert(vim.wait(5000, function() return not tab_open() end, 10), "Stopping closes the task's tab")
  assert(T.messages[#T.messages]:find("closed its tab", 1, true), table.concat(T.messages, "\n"))
  refresh()
  assert(not mapped(), "The stop key disappears once the agent has stopped")
  core.open(workspace)
  job = T.start(workspace)
  vim.cmd.TaskbayStop()
  assert(vim.wait(5000, function() return job.exited and not tab_open() end, 10), ":TaskbayStop stops the agent and closes its tab")
end)

T.case("x in a panel opened over the task's own tab closes the tab and reopens the panel", function()
  local ui = require("taskbay.ui")
  local task = tasks.create(repository, "Stop from the panel")
  local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
  core.open(workspace)
  local job = T.start(workspace)
  vim.cmd.stopinsert()
  ui.dashboard(workspace.id)
  assert(vim.wait(3000, function() return vim.bo.filetype ~= "" and vim.api.nvim_win_get_config(0).relative ~= "" end, 10), "Panel open")
  vim.fn.feedkeys("x", "xt")
  assert(vim.wait(5000, function() return job.exited end, 10), "x stops the agent")
  local function open()
    for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
      if vim.t[tab].taskbay_workspace == workspace.id then return true end
    end
    return false
  end
  assert(vim.wait(3000, function() return not open() end, 10), "The task's tab is closed: " .. table.concat(T.messages, "\n"))
  assert(vim.wait(3000, function() return vim.api.nvim_win_get_config(0).relative ~= "" end, 10),
    "The panel is open again where the user landed")
  vim.cmd.close()
end)

T.case(":TaskbayStop outside a task tab only explains", function()
  vim.cmd.tabnew()
  vim.cmd.TaskbayStop()
  assert(T.messages[#T.messages]:find("Not in a task tab", 1, true), table.concat(T.messages, "\n"))
  vim.cmd.tabclose()
end)

T.done("regression #84: the stop key and :TaskbayStop stop the current task's agent")
