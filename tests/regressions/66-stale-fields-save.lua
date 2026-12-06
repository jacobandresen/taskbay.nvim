-- #66: saving a Fields buffer writes only the fields edited in it; metadata changed meanwhile
-- (a sync, another editor) is kept, and the buffer shows the merged result.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-66" })
local tasks, fields = require("taskbay.store"), require("taskbay.fields")
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }

T.case("a stale Fields buffer does not revert newer metadata", function()
  local target = vim.tbl_extend("force", tasks.create(repository, "Fields task"), { task_root = repository.root })
  tasks.set_meta(target, { labels = { "triage" }, custom = "kept" })
  fields.open(target)
  assert(vim.wait(3000, function() return vim.api.nvim_buf_get_name(0):find("task://fields/", 1, true) ~= nil end, 10))
  local buf = vim.api.nvim_get_current_buf()
  local meta = tasks.get_meta(target)
  meta.labels = { "triage", "p1" } -- written elsewhere while the buffer is open
  tasks.set_meta(target, meta)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for index, line in ipairs(lines) do
    if line:match("^state:") then vim.api.nvim_buf_set_lines(buf, index - 1, index, false, { "state: closed" }) end
  end
  vim.cmd("silent write")
  assert(vim.wait(3000, function() return tasks.get_meta(target).state == "closed" end, 10), table.concat(T.messages, "\n"))
  meta = tasks.get_meta(target)
  assert(vim.deep_equal(meta.labels, { "triage", "p1" }) and meta.custom == "kept", vim.inspect(meta))
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  assert(text:find("labels: triage, p1", 1, true) and not vim.bo[buf].modified, text)
end)

T.done("regression #66: stale Fields saves keep newer metadata")
