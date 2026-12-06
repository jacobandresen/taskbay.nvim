-- #79: task files under concurrent changes: Fields saved while a publish runs stay for the next
-- publish; a buffer whose task file was renamed elsewhere saves to the current file instead of
-- making a second file with its number; a task file cut short by a failed write leaves nothing.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-79", settings = { remote_enabled = true } })
local core, tasks, editor, fields = require("taskbay.core"), require("taskbay.store"), require("taskbay.editor"),
  require("taskbay.fields")
local repository = T.create_repository("repo")
_G.LazyVim = { root = function() return repository.root end }

T.case("Fields saved while a publish runs are kept for the next publish", function()
  local gh = tasks.remote("github")
  local remote = { number = 7, title = "Issue", body = "Body", state = "open", labels = {}, assignees = {}, raw = { number = 7 } }
  local get, update = gh.get, gh.update
  gh.get = function() return vim.deepcopy(remote) end
  gh.update = function(target, title, body)
    vim.defer_fn(function() -- the user saves Fields while gh issue edit runs
      local fbuf = vim.fn.bufnr("task://fields/" .. vim.fn.sha256(tasks.identity(target)))
      vim.api.nvim_buf_call(fbuf, function()
        for i, line in ipairs(vim.api.nvim_buf_get_lines(fbuf, 0, -1, false)) do
          if line:match("^labels:") then vim.api.nvim_buf_set_lines(fbuf, i - 1, i, false, { "labels: saved-during-publish" }) end
        end
        vim.cmd("silent write")
      end)
    end, 50)
    core.sleep(400)
    remote.title, remote.body = title, body
  end
  local target = { source = "github", host = "github.com", repo = "o/r", number = 7, path = repository.root }
  editor.open(target)
  assert(vim.wait(3000, function() return vim.b.taskbay_task ~= nil end, 10))
  local buf = vim.api.nvim_get_current_buf()
  fields.open(target)
  vim.wait(200, function() return false end)
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "# Issue retitled" })
  T.choose({ { match = "Publish", answer = "Publish title and body" } })
  editor.publish(buf)
  assert(vim.wait(3000, function() return T.notified("Published") end, 10), table.concat(T.messages, "\n"))
  local _, baseline = editor.paths(target)
  local saved = core.read_json(baseline).fields
  assert(saved and saved.labels and saved.labels[1] == "saved-during-publish", vim.inspect(saved))
  gh.get, gh.update = get, update
  vim.cmd("silent! %bwipeout!")
end)

T.case("a task renamed elsewhere is saved to its current file, not a second one", function()
  local target = tasks.create(repository, "Old title")
  target.task_root = repository.root
  editor.open(target)
  assert(vim.wait(3000, function() return vim.b.taskbay_task ~= nil end, 10))
  local buf = vim.api.nvim_get_current_buf()
  vim.fn.writefile({ "# New title", "", "Their body" }, repository.root .. "/.tasks/001-old-title.md")
  tasks.rename(vim.deepcopy(target)) -- another editor retitled and saved
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "My body" })
  T.messages = {}
  vim.cmd("write")
  vim.wait(300, function() return false end)
  local items, problems = tasks.list(repository, nil, 50)
  assert(#problems == 0 and #vim.fn.readdir(repository.root .. "/.tasks") == 1, vim.inspect(problems))
  assert(T.notified("renamed to 001-new-title.md meanwhile"), table.concat(T.messages, "\n"))
  assert(pcall(tasks.create, repository, "Another task"), "New tasks must still be created")
end)

T.case("a task file cut short by a failed write leaves nothing behind", function()
  local write = vim.uv.fs_write
  vim.uv.fs_write = function(fd, data, offset) return write(fd, data:sub(1, 4), offset) end -- disk full
  local ok = pcall(tasks.create, repository, "Cut short")
  vim.uv.fs_write = write
  local _, problems = tasks.list(repository, nil, 50)
  assert(not ok and #problems == 0, vim.inspect(problems))
end)

T.done("regression #79: task file races")
