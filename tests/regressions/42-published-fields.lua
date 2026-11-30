-- #42: the next field edit must compare against published values, not the original snapshot.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-42", settings = { remote_enabled = true },
})
local core, editor, fields = require("taskbay.core"), require("taskbay.editor"), require("taskbay.fields")
local issue = {
  title = "Issue", body = "Body", labels = { "bug" }, assignees = { "alice" },
  milestone = "v1", state = "open",
  raw = { labels = { { name = "bug" } }, comments = { { body = "Original comment" } } },
}
local original = vim.deepcopy(issue.raw)
local updates = {}
local target = { source = "probe42", host = "test", repo = "team/repo", number = 42, path = T.temp }

local function update_list(list, add, remove)
  for _, value in ipairs(add) do table.insert(list, value) end
  return vim.tbl_filter(function(value) return not vim.tbl_contains(remove, value) end, list)
end

package.loaded["taskbay.remotes.probe42"] = {
  title = "Probe", glyph = "P",
  get = function() return vim.deepcopy(issue) end,
  update = function(_, title, body, changes)
    issue.title, issue.body = title, body
    updates[#updates + 1] = vim.deepcopy(changes or {})
    if not changes then return end
    issue.labels = update_list(issue.labels, changes.add_labels, changes.remove_labels)
    issue.assignees = update_list(issue.assignees, changes.add_assignees, changes.remove_assignees)
    if changes.milestone then issue.milestone = changes.milestone ~= "" and changes.milestone or nil end
    if changes.state then issue.state = changes.state end
  end,
}

local function save_fields(lines)
  fields.open(target)
  assert(vim.b.taskbay_fields_for, table.concat(T.messages, "\n"))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.cmd("silent write")
  fields.close(target)
end

local function publish(action)
  T.choose({ { answer = action } })
  local before = #updates
  editor.publish()
  assert(#updates == before + 1, table.concat(T.messages, "\n"))
end

T.case("reopening and removing published fields", function()
  editor.open(target)
  save_fields({ "labels: bug, ui", "assignees: alice, bob", "milestone: v2", "state: closed",
    "blocks: team/repo#7" })
  publish("Publish title, body and fields")
  assert(vim.deep_equal(issue.labels, { "bug", "ui" }) and vim.deep_equal(issue.assignees, { "alice", "bob" }))
  assert(issue.milestone == "v2" and issue.state == "closed")
  fields.open(target)
  local reopened = fields.values(vim.api.nvim_buf_get_lines(0, 0, -1, false))
  assert(vim.deep_equal(reopened.labels, issue.labels) and vim.deep_equal(reopened.assignees, issue.assignees))
  assert(reopened.milestone == "v2" and reopened.state == "closed", vim.inspect(reopened))
  assert(reopened.relations[1].kind == "blocks" and reopened.relations[1].target == "team/repo#7",
    "Local-only relations must survive publication")
  save_fields({ "labels: bug", "assignees: alice", "milestone:", "state: open", "blocks: team/repo#7" })
  publish("Publish title, body and fields")
  assert(updates[2].remove_labels[1] == "ui" and updates[2].remove_assignees[1] == "bob")
  assert(updates[2].milestone == "" and updates[2].state == "open")
  assert(vim.deep_equal(issue.labels, { "bug" }) and vim.deep_equal(issue.assignees, { "alice" }))
  assert(issue.milestone == nil and issue.state == "open")
  local _, path = editor.paths(target)
  local baseline = core.read_json(path)
  assert(baseline.fields == nil and vim.deep_equal(baseline.issue.raw, original),
    "Advance editable fields without changing the original raw snapshot")
end)

T.case("text-only publication retains the current field baseline", function()
  vim.api.nvim_buf_set_lines(0, 0, 1, false, { "# Updated title" })
  publish("Publish title and body")
  fields.open(target)
  local current = fields.values(vim.api.nvim_buf_get_lines(0, 0, -1, false))
  assert(vim.deep_equal(current.labels, issue.labels) and vim.deep_equal(current.assignees, issue.assignees))
  assert(current.milestone == nil and current.state == "open" and #current.relations == 1)
  local _, path = editor.paths(target)
  local baseline = core.read_json(path)
  assert(baseline.issue.title == "Updated title" and vim.deep_equal(baseline.issue.raw, original))
end)

T.done("regression #42: repeated field publication keeps an accurate baseline and original snapshot")
