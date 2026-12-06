-- #81: switching tabs keeps Snacks explorers, tab working directories, code windows and root
-- detection scoped to each tab's branch: returning to the main tab with the explorer open shows
-- only the main branch's files (no worktree leakage, no duplicate rows), renames move explorers
-- with their worktree, and merges refresh the main explorer.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-81" })
local core, tasks = require("taskbay.core"), require("taskbay.store")
T.snacks(true)

local repository = T.create_repository("repo", {
  ["README.md"] = { "# repo" },
  ["main-only.txt"] = { "main" },
  ["src/a.lua"] = { "return 1" },
})
local root = core.real(repository.root)
vim.cmd.cd(vim.fn.fnameescape(root))
vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))

-- Set up LazyVim stub before core.setup() so taskbay registers its root detector.
_G.LazyVim = { root = setmetatable({ detectors = {}, cache = {} }, {
  __call = function(self)
    local found = self.detectors.taskbay()
    return found[1] or vim.fs.root(0, ".git") or vim.fn.getcwd()
  end,
}) }
core.setup()

local function prepare(title) return (T.prepare(repository, title)) end

local open_explorer, item_files = T.explorer, T.explorer_files

local function has_basename(files, name)
  return vim.iter(files):any(function(f) return vim.fs.basename(f) == name end)
end

local ws = prepare("Feature branch")
T.write(ws.path .. "/task-only.txt", { "only on task branch" })

T.case("switching back to the main tab keeps its explorer on the main branch with no duplicates", function()
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.tcd(vim.fn.fnameescape(root .. "/src")) -- explorer root differs from tab cwd
  local main_ex = open_explorer(root)
  assert(core.real(main_ex:cwd()) == root, "Main explorer starts at repo root")

  -- Opening a task tab runs :tcd on the new tab: main explorer must not follow it.
  core.open(ws)
  T.sleep(200)
  assert(core.real(main_ex:cwd()) == root, "Opening task tab must not hijack main explorer: " .. main_ex:cwd())
  local task_ex = open_explorer(ws.path)
  assert(core.real(task_ex:cwd()) == ws.path, "Task explorer starts at task worktree")

  -- Round-trip repeatedly between main tab and task tab.
  local task_tab = vim.api.nvim_get_current_tabpage()
  for _ = 1, 3 do
    vim.api.nvim_set_current_tabpage(core.main_tab())
    T.sleep(150)
    assert(core.real(main_ex:cwd()) == root, "Main explorer must stay on main checkout: " .. main_ex:cwd())
    local main_files = item_files(main_ex)
    assert(has_basename(main_files, "main-only.txt") and not has_basename(main_files, "task-only.txt"),
      "Main explorer must show only main-branch files: " .. vim.inspect(main_files))

    vim.api.nvim_set_current_tabpage(task_tab)
    T.sleep(150)
    assert(core.real(task_ex:cwd()) == ws.path, "Task explorer must stay on task worktree: " .. task_ex:cwd())
    local task_files = item_files(task_ex)
    assert(has_basename(task_files, "task-only.txt"),
      "Task explorer must show task-branch files: " .. vim.inspect(task_files))
  end

  -- Explicit :tcd inside the current tab updates only its own explorer, and stays scoped.
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.tcd(vim.fn.fnameescape(root))
  T.sleep(150)
  assert(core.real(main_ex:cwd()) == root and core.real(task_ex:cwd()) == ws.path)
  -- Explicit :tcd into a task worktree on the main tab keeps main explorer on the main checkout.
  vim.cmd.tcd(vim.fn.fnameescape(ws.path))
  T.sleep(150)
  assert(core.real(main_ex:cwd()) == root, "Main explorer must map worktree :tcd back to main checkout")
  -- Switching away and back also restores main tab's drifted cwd.
  vim.api.nvim_set_current_tabpage(task_tab)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  T.sleep(150)
  assert(core.real(vim.fn.getcwd()) == root, "Returning to main tab must restore cwd from task worktree")

  -- Explicit :cd outside worktree on a task tab must not pull task explorer out of its worktree.
  vim.api.nvim_set_current_tabpage(task_tab)
  vim.cmd.cd(vim.fn.fnameescape(root))
  T.sleep(150)
  assert(core.real(task_ex:cwd()) == ws.path, "Task explorer must ignore cwd outside its worktree")

  -- Drifted explorers are re-scoped on TabEnter (main -> home, task -> workspace.path).
  main_ex:set_cwd(ws.path)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  T.sleep(200)
  assert(core.real(main_ex:cwd()) == root, "Drifted main explorer must snap back to main checkout")
  assert(not has_basename(item_files(main_ex), "task-only.txt"), "Main explorer must list only main files")

  task_ex:set_cwd(root)
  vim.api.nvim_set_current_tabpage(task_tab)
  T.sleep(200)
  assert(core.real(task_ex:cwd()) == ws.path, "Drifted task explorer must snap back to task worktree")
  assert(has_basename(item_files(task_ex), "task-only.txt"), "Task explorer must list task files")

  main_ex:close()
  task_ex:close()
end)

T.case("core.code_window and core.open never overwrite or focus the explorer sidebar", function()
  core.open(ws)
  local task_tab = vim.api.nvim_get_current_tabpage()
  local code_win = vim.api.nvim_get_current_win()
  local task_ex = open_explorer(ws.path)
  local ex_win = task_ex.list.win.win
  vim.api.nvim_set_current_win(ex_win)
  assert(vim.bo.filetype == "snacks_picker_list")

  -- core.code_window leaves the explorer sidebar for the code window.
  core.code_window()
  assert(vim.api.nvim_get_current_win() == code_win and vim.api.nvim_win_is_valid(ex_win),
    "core.code_window must move out of the explorer sidebar")

  -- core.open returns to the code window even if the explorer was last focused on the task tab.
  vim.api.nvim_set_current_win(ex_win)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  core.open(ws)
  assert(vim.api.nvim_get_current_tabpage() == task_tab and vim.api.nvim_get_current_win() == code_win,
    "core.open must focus the code window, not the explorer sidebar")

  task_ex:close()
end)

T.case("core.root and LazyVim root detector never resolve to a task worktree on the main tab", function()
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
  assert(vim.deep_equal(LazyVim.root.detectors.taskbay(), {}), "Normal main-tab file lets LazyVim detect root")
  assert(core.real(core.root()) == root)

  vim.cmd.edit(vim.fn.fnameescape(ws.path .. "/task-only.txt"))
  assert(core.real(LazyVim.root.detectors.taskbay()[1]) == root,
    "LazyVim detector must map task worktree buffer on main tab back to main checkout")
  assert(core.real(core.root()) == root, "core.root must stay on main checkout on main tab")

  core.open(ws)
  assert(core.real(LazyVim.root.detectors.taskbay()[1]) == ws.path, "Task tab detector returns worktree")
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.edit(vim.fn.fnameescape(root .. "/README.md"))
end)

T.case("worktree rename moves open task explorers with it (on-tab and off-tab)", function()
  core.open(ws)
  local task_tab = vim.api.nvim_get_current_tabpage()
  local task_ex = open_explorer(ws.path)
  local old_path = ws.path
  ws.title = "Renamed feature"
  T.await(function() core.rename(ws) end)
  assert(ws.path ~= old_path, "Worktree must have moved")
  T.sleep(200)
  assert(core.real(task_ex:cwd()) == ws.path, "On-tab task explorer must follow worktree rename: " .. task_ex:cwd())
  assert(has_basename(item_files(task_ex), "task-only.txt"), "Renamed task explorer must list task files")

  -- Rename again while on the main tab: the off-tab task explorer must still move to the new path.
  vim.api.nvim_set_current_tabpage(core.main_tab())
  local prev_path = ws.path
  ws.title = "Renamed off tab"
  T.await(function() core.rename(ws) end)
  assert(ws.path ~= prev_path, "Worktree must have moved again")
  assert(core.real(task_ex:cwd()) == ws.path, "Off-tab task explorer must follow rename: " .. task_ex:cwd())
  vim.api.nvim_set_current_tabpage(task_tab)
  T.sleep(200)
  assert(has_basename(item_files(task_ex), "task-only.txt"), "Off-tab renamed explorer must list task files")
  task_ex:close()
end)

T.case("finishing a task refreshes an open main-tab explorer with merged files", function()
  vim.api.nvim_set_current_tabpage(core.main_tab())
  local main_ex = open_explorer(root)
  assert(not has_basename(item_files(main_ex), "task-only.txt"), "Before merge, task-only.txt is not on main")

  -- Finish from the task tab, then switch back to the main tab: explorer must show merged file.
  core.open(ws)
  T.choose({ { match = "Finish", answer = "Commit and merge" } })
  T.await(function() core.finish(ws) end)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  assert(vim.wait(3000, function() return has_basename(item_files(main_ex), "task-only.txt") end, 20),
    "Main explorer must show merged file after returning to main tab")

  -- Also finish while the main tab is current: main explorer refreshes immediately.
  local ws2 = prepare("Second merge")
  T.write(ws2.path .. "/second-merge.txt", { "2" })
  T.choose({ { match = "Finish", answer = "Commit and merge" } })
  T.await(function() core.finish(ws2) end)
  assert(vim.wait(3000, function() return has_basename(item_files(main_ex), "second-merge.txt") end, 20),
    "Main explorer must refresh immediately when finishing from main tab")

  main_ex:close()
end)

T.case("returning to the main tab with a code window focused and follow_file does not duplicate explorer rows", function()
  T.sleep(50)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  vim.cmd.edit(vim.fn.fnameescape(root .. "/src/a.lua"))
  local code_win = vim.api.nvim_get_current_win()
  local main_ex = open_explorer(root)
  vim.api.nvim_set_current_win(code_win)
  T.sleep(150)
  local ws_follow = prepare("Follow file")
  core.open(ws_follow)
  local task_tab = vim.api.nvim_get_current_tabpage()
  T.sleep(150)

  -- Close src/ and mark tree dirty so TabEnter and follow_file both want to refresh.
  require("snacks.explorer.tree"):close(root .. "/src")
  require("snacks.explorer.tree"):refresh(root)
  vim.api.nvim_set_current_tabpage(core.main_tab())
  T.sleep(300)
  local files = item_files(main_ex) -- asserts zero duplicates
  assert(has_basename(files, "a.lua"), "follow_file must still reveal src/a.lua: " .. vim.inspect(files))
  main_ex:close()

  -- Opening the panel on another tab moves it there instead of yanking back to the old tab.
  local ui = require("taskbay.ui")
  ui.dashboard()
  T.sleep(200)
  local main_panel_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_tabpage(task_tab)
  ui.dashboard()
  T.sleep(200)
  assert(vim.api.nvim_get_current_tabpage() == task_tab and not vim.api.nvim_win_is_valid(main_panel_win),
    "Opening the panel on a task tab must reopen it there, not jump back to the main tab")
  -- Calling ui.dashboard(reveal) while open on the same tab keeps it here and honors reveal.
  ui.dashboard(ws_follow.id)
  T.sleep(200)
  assert(vim.api.nvim_get_current_tabpage() == task_tab)
  vim.cmd.close()

  -- Deleting a task from the main tab keeps the main tab current, guards hidden modified buffers,
  -- and wipes clean hidden worktree buffers.
  vim.api.nvim_set_current_tabpage(task_tab)
  vim.cmd.edit(vim.fn.fnameescape(ws_follow.path .. "/README.md"))
  local hidden_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(hidden_buf, 0, 1, false, { "unsaved edit" })
  vim.cmd.enew() -- hide the modified worktree buffer
  vim.api.nvim_set_current_tabpage(core.main_tab())
  T.fails(function() T.await(function() core.delete(ws_follow) end) end, "Save or discard modified files")
  vim.bo[hidden_buf].modified = false
  local main_tab = core.main_tab()
  T.await(function() core.delete(ws_follow) end)
  assert(vim.api.nvim_get_current_tabpage() == main_tab, "Deleting another tab's task must keep the main tab current")
  assert(not vim.api.nvim_buf_is_valid(hidden_buf), "Unmodified worktree buffer must be wiped on delete")
end)

T.done("regression #81: tab switching keeps explorers, cwd, code windows and root scoped to each branch")
