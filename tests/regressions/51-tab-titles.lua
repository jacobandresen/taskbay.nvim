-- #51: tab headers show the readable task title, not the slugified file name.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-51",
})
local core, ui = require("taskbay.core"), require("taskbay.ui")
local root = vim.fn.getcwd()

local function label(fields)
  local ws = vim.tbl_extend("force", { id = "titles", path = root, common = root .. "/.git", branch = "main",
    base_ref = "main", source = "github", repo = "test/repo", host = "github.com", number = 42 }, fields)
  core.workspaces.titles = ws
  vim.t.taskbay_workspace = "titles"
  local text = vim.api.nvim_eval_statusline(ui.tabline(), { use_tabline = true }).str
  vim.t.taskbay_workspace, core.workspaces.titles = nil, nil
  return text
end

T.case("the title keeps its casing, spaces and punctuation", function()
  local text = label({ title = "Fix Login: 100% broken" })
  assert(text:find("repo#42 Fix Login: 100% broken  ", 1, true), text)
  assert(not text:find("fix-login", 1, true), text)
end)

T.case("local tasks keep the / marker", function()
  local text = label({ source = "local", title = "Local work" })
  assert(text:find("repo/42 Local work", 1, true), text)
end)

T.case("long titles are clipped with an ellipsis", function()
  local columns = vim.o.columns
  vim.o.columns = 46
  local text = label({ title = "A very long task title that keeps going on and on" })
  vim.o.columns = columns
  assert(text:find("repo#42 A very long task title that…", 1, true), text)
  assert(not text:find("on and on", 1, true), text)
end)

T.case("a missing title falls back to task-<number>", function()
  local text = label({ title = "  " })
  assert(text:find("repo#42 task-42", 1, true), text)
end)

T.done("regression #51: tab titles")
