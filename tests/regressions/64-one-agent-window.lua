-- #64: an agent shows in one window at a time, and a tab shows at most one agent.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-64" })
local core = require("taskbay.core")
core.setup()
local repository = T.create_repository("repo")
local function workspace(n)
  local w = { id = "regression-64-" .. n, path = repository.root, common = repository.common, branch = "main",
    base_ref = "main", source = "local", repo = "repo", host = "local", number = n, title = "Agent " .. n }
  core.workspaces[w.id] = w
  return w
end
local first, second = workspace(1), workspace(2)
local function agents_in_tab()
  return #vim.tbl_filter(function(win) return vim.b[vim.api.nvim_win_get_buf(win)].taskbay_agent end,
    vim.api.nvim_tabpage_list_wins(0))
end
local function settle() vim.wait(50, function() return false end) end

T.case("splitting an agent window moves it instead of showing it twice", function()
  core.open(first)
  local job = T.job(first)
  core.show(first)
  vim.cmd.split()
  settle()
  assert(#vim.fn.win_findbuf(job.buf) == 1, "The agent must be shown once after :split")
  vim.cmd("tab split")
  settle()
  assert(#vim.fn.win_findbuf(job.buf) == 1, "The agent must be shown once after :tab split")
  vim.cmd.tabclose()
end)

T.case("a second agent in a tab replaces the first", function()
  core.open(first)
  core.show(first)
  settle()
  local other = T.job(second)
  vim.b[other.buf].taskbay_agent = true
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, other.buf)
  settle()
  assert(agents_in_tab() == 1 and vim.api.nvim_get_current_buf() == other.buf,
    "Only the agent shown last stays visible in the tab")
end)

T.case("each task tab shows its own agent; switching tabs shows one at a time", function()
  core.open(second)
  core.show(second)
  core.open(first)
  core.show(first)
  settle()
  assert(agents_in_tab() == 1, "The first task's tab shows one agent")
  core.open(second)
  settle()
  assert(agents_in_tab() == 1, "The second task's tab shows one agent")
end)

T.case("an agent shown on entering its tab is protected like any other", function()
  local job = core.jobs[first.id]
  core.open(first)
  for _, win in ipairs(vim.fn.win_findbuf(job.buf)) do core.hide(win) end
  vim.cmd.tabnew()
  vim.cmd.tabprevious() -- TabEnter shows the live agent again, from inside an autocommand
  settle()
  local agent = vim.fn.win_findbuf(job.buf)[1]
  assert(agent, "Entering the task tab must show its agent")
  vim.api.nvim_set_current_win(agent)
  vim.cmd.enew()
  settle()
  assert(vim.api.nvim_win_get_buf(agent) == job.buf, "The agent must keep its window")
end)

T.case("an issue's task tab shows its URL", function()
  local issue = vim.tbl_extend("force", workspace(3), { id = "regression-64-issue", source = "github",
    host = "github.com", repo = "team/repo", url = "https://github.com/team/repo/issues/3" })
  core.workspaces[issue.id] = issue
  core.open(issue)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  assert(lines[1] == "# team/repo#3: Agent 3" and lines[3] == issue.url, vim.inspect(lines))
end)

T.done("regression #64: one agent window at a time")
