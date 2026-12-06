-- #73: a file chosen in the Snacks explorer opens in a buffer of its own, never in the agent's
-- window: with a code window beside the agent, and with the agent alone in its tab.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-73" })
local core = require("taskbay.core")
T.snacks()
Snacks.setup({ picker = { enabled = true }, explorer = { enabled = true }, notifier = { enabled = false } })
core.setup()
local repository = T.create_repository("repo")
local readme = repository.root .. "/README.md"
local workspace = { id = "regression-73", path = repository.root, common = repository.common, branch = "main",
  base_ref = "main", source = "local", repo = "repo", host = "local", number = 1, title = "Explorer" }
core.workspaces[workspace.id] = workspace

local function pick_readme(agent)
  local picker = Snacks.explorer({ cwd = repository.root })
  assert(vim.wait(3000, function() return #picker:items() > 0 end, 10), "The explorer must list files")
  for index, item in ipairs(picker:items()) do
    if item.file and vim.fs.basename(item.file) == "README.md" then picker.list:view(index) end
  end
  assert(vim.wait(3000, function() -- the cursor moves asynchronously
    local item = picker:current()
    return item and item.file and vim.fs.basename(item.file) == "README.md"
  end, 10), "The explorer cursor must reach README.md")
  picker.main = agent -- the window the explorer came from: the agent
  picker:action("confirm")
  vim.wait(3000, function() return vim.api.nvim_buf_get_name(0) == readme end, 10) -- slower under coverage tracing
  vim.wait(100, function() return false end) -- the guard settles
  local focused = vim.api.nvim_buf_get_name(0)
  picker:close()
  return focused
end

for _, alone in ipairs({ false, true }) do
  T.case(alone and "the agent alone in its tab" or "a code window beside the agent", function()
    core.open(workspace)
    local job = core.jobs[workspace.id] or T.job(workspace)
    core.show(workspace)
    local agent = vim.api.nvim_get_current_win()
    if alone then vim.cmd.only() end
    local focused = pick_readme(agent)
    assert(vim.api.nvim_win_get_buf(agent) == job.buf, "The agent must keep its window")
    assert(#vim.fn.win_findbuf(vim.fn.bufnr(readme)) == 1 and focused == readme,
      "The file must open, focused, in a window of its own: focused " .. focused .. ", windows "
        .. vim.inspect(vim.tbl_map(function(w) return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)) end,
          vim.api.nvim_tabpage_list_wins(0))))
    vim.api.nvim_buf_delete(vim.fn.bufnr(readme), { force = true })
  end)
end

T.case("a file opened over the standalone agent alone in its tab gets a window beside it", function()
  vim.cmd.tabnew()
  local bin = T.temp .. "/bin"
  vim.fn.mkdir(bin, "p")
  vim.fn.writefile({ "#!/bin/sh", "exec sleep 300" }, bin .. "/pi")
  vim.uv.fs_chmod(bin .. "/pi", 493)
  vim.env.PATH = bin .. ":" .. vim.env.PATH
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay or {}, { pi = { cmd = "pi" } })
  vim.cmd.edit(vim.fn.fnameescape(readme))
  require("taskbay.terminal").toggle()
  local agent, agent_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.wait(100, function() return false end)
  vim.cmd.stopinsert()
  vim.cmd.only() -- Snacks' own window, now without a file window to move files to
  vim.cmd.edit(vim.fn.fnameescape(readme))
  vim.wait(300, function() return false end)
  assert(vim.api.nvim_win_is_valid(agent) and vim.api.nvim_win_get_buf(agent) == agent_buf,
    "The standalone agent must keep its window")
  assert(#vim.fn.win_findbuf(vim.fn.bufnr(readme)) == 1, "The file must open beside it")
  vim.fn.jobstop(vim.bo[agent_buf].channel)
end)

T.done("regression #73: Snacks explorer files keep out of the agent window")
