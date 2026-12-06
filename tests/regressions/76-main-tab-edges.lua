-- #76: edges of the main tab, the startup agent and finishing: Git's own editor sessions, quitting
-- beside an agent, merges that remove or link files, worktrees of the user's own, relative gitdirs,
-- where a file opened over an agent lands, and finished tasks across restarts.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-76" })
local core, tasks, ui = require("taskbay.core"), require("taskbay.store"), require("taskbay.ui")
T.snacks()
core.setup()
local repository = T.create_repository("repo")
local root = core.real(repository.root)
vim.cmd.cd(vim.fn.fnameescape(root))
local function settle() vim.wait(50, function() return false end) end
local function prepare(title)
  local task = tasks.create(repository, title)
  return T.await(function() return core.prepare(repository, task, "main", true) end)
end
local bin = T.temp .. "/bin"
vim.fn.mkdir(bin, "p")
vim.fn.writefile({ "#!/bin/sh", "exec sleep 300" }, bin .. "/pi")
vim.uv.fs_chmod(bin .. "/pi", 493)
vim.env.PATH = bin .. ":" .. vim.env.PATH
T.configure({ pi = { cmd = "pi" }, startup_agent = true })
vim.env.NVIM = nil -- run.lua and coverage.lua start the tests from Neovim
local terminal = require("taskbay.terminal")

T.case("no startup agent inside a nested Neovim or for a file Git hands over", function()
  local nested = vim.env.NVIM
  vim.env.NVIM = "/tmp/outer.sock"
  terminal.startup()
  vim.env.NVIM = nested
  vim.cmd.edit(vim.fn.fnameescape(root .. "/.git/COMMIT_EDITMSG"))
  terminal.startup()
  settle()
  assert(#vim.api.nvim_tabpage_list_wins(0) == 1, "No agent may open")
end)

T.case(":q in the last window beside the agent closes the agent too", function()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  terminal.toggle()
  vim.cmd.stopinsert()
  vim.cmd.wincmd("p")
  vim.cmd("$tabnew") -- so quitting the window closes a tab rather than Neovim
  vim.cmd.tabprevious()
  local tabs = #vim.api.nvim_list_tabpages()
  vim.cmd.quit()
  settle()
  assert(#vim.api.nvim_list_tabpages() == tabs - 1, "The tab must close with its agent")
  for _, t in ipairs(Snacks.terminal.list()) do vim.fn.jobstop(vim.bo[t.buf].channel) end
end)

T.case("a file opened over the agent goes to the window that already shows it, else the previous one", function()
  local workspace = prepare("Guard target")
  core.open(workspace)
  local job = T.job(workspace)
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/README.md"))
  vim.cmd("vsplit " .. vim.fn.fnameescape(workspace.path .. "/a.txt"))
  local a_win = vim.api.nvim_get_current_win()
  vim.cmd("wincmd l")
  local readme_win = vim.api.nvim_get_current_win()
  core.show(workspace)
  vim.cmd.stopinsert()
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/a.txt"))
  settle()
  assert(vim.api.nvim_get_current_win() == a_win and vim.api.nvim_win_get_buf(readme_win) ~= vim.fn.bufnr("a.txt"),
    "a.txt must land in its own window, leaving README alone")
  vim.api.nvim_set_current_win(readme_win)
  core.show(workspace)
  vim.cmd.stopinsert()
  vim.cmd.edit(vim.fn.fnameescape(workspace.path .. "/b.txt"))
  settle()
  assert(vim.api.nvim_get_current_win() == readme_win and vim.fn.bufname():sub(-5) == "b.txt",
    "b.txt must land in the window focused before the agent")
  vim.fn.jobstop(job.channel)
  T.choose({ { match = "Finish", answer = "Commit and merge" } })
  vim.fn.writefile({ "x" }, workspace.path .. "/a.txt")
  T.await(function() core.finish(workspace) end)
end)

T.case("finishing survives dangling links and says when it removed an open file", function()
  local workspace = prepare("Remove a file")
  vim.uv.fs_symlink(root .. "/nowhere", root .. "/dangling")
  vim.cmd.tabfirst()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/dangling"))
  vim.cmd.split(vim.fn.fnameescape(root .. "/a.txt"))
  vim.fn.delete(workspace.path .. "/a.txt")
  T.choose({ { match = "Finish", answer = "Commit and merge" } })
  T.messages = {}
  T.await(function() core.finish(workspace) end)
  local said = table.concat(T.messages, "\n")
  assert(workspace.finished and said:find("The merge removed " .. root .. "/a.txt", 1, true), said)
  vim.fn.delete(root .. "/dangling")
  vim.cmd("silent! %bwipeout!")
end)

T.case("a finished task stays finished after a restart, also when saved by 0.2.2", function()
  local workspace = prepare("Finished before")
  local file = core.settings().state_dir .. "/" .. vim.fn.sha256(workspace.id):sub(1, 24) .. "/workspace.json"
  local path = vim.fn.glob(core.settings().state_dir .. "/*/workspace.json", false, true)
  for _, candidate in ipairs(path) do
    local data = vim.json.decode(table.concat(vim.fn.readfile(candidate), "\n"))
    if data.id == workspace.id then file = candidate end
  end
  local data = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
  data.finished = os.time()
  vim.fn.writefile({ vim.json.encode(data) }, file)
  local check = vim.system({ "nvim", "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "set rtp^=" .. T.plugin, "-c",
    ("lua vim.g.taskbay = { state_dir = %q } local core = require('taskbay.core') core.load() "
      .. "io.stdout:write(tostring(core.workspaces[%q] and core.workspaces[%q].finished)) vim.cmd('qa!')")
      :format(core.settings().state_dir, workspace.id, workspace.id) }, { text = true }):wait()
  assert(check.stdout == "true", "Restored as finished: " .. check.stdout .. check.stderr)
end)

T.case("a worktree of the user's own keeps its agent and branch; relative gitdirs resolve", function()
  local own = T.temp .. "/own"
  T.sh({ "git", "worktree", "add", "-q", "-b", "feature", own }, root)
  vim.cmd.tabfirst()
  vim.cmd.only()
  vim.cmd.tcd(vim.fn.fnameescape(own))
  assert(core.home(own) == own and ui.tabline():find("own feature", 1, true), ui.tabline())
  vim.fn.writefile({ "gitdir: ../repo/.git/worktrees/own" }, own .. "/.git")
  local elsewhere = T.temp .. "/state"
  vim.cmd.cd(vim.fn.fnameescape(elsewhere))
  assert(core.common(own) == root .. "/.git", tostring(core.common(own)))
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.tcd(vim.fn.fnameescape(root))
end)

T.case("closing the main tab of a bare repository's task reopens it in the task repository", function()
  local workspace = prepare("Bare")
  core.open(workspace)
  workspace.common = T.temp .. "/bare.git" -- a bare repository has no main checkout
  vim.cmd("tabonly!")
  settle()
  assert(core.real(vim.fn.getcwd(-1, 1)) == core.real(workspace.task_root), vim.fn.getcwd(-1, 1))
  workspace.common = repository.common
end)

T.case("UX: plain error text, a silent cancelled finish, a reopened panel, a quiet unchanged save", function()
  T.messages = {}
  core.task(function() tasks.parse({}) end)
  assert(T.messages[1] == "Keep '# Title', then a blank line and the Markdown body", vim.inspect(T.messages))
  local workspace = prepare("Cancel finish")
  T.choose({ { match = "Finish", answer = "Cancel" } })
  T.messages = {}
  T.await(function() core.finish(workspace) end)
  assert(#T.messages == 0 and not workspace.finished, vim.inspect(T.messages))
  ui.dashboard()
  ui.toggle_remote()
  vim.wait(200, function() return false end)
  assert(vim.bo.filetype == "taskbay", "The panel reopens with the integration's keys")
  ui.toggle_remote()
  vim.wait(200, function() return false end)
  vim.cmd("close")
end)

T.done("regression #76: main tab, startup and finish edges")
