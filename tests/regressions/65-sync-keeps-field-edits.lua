-- #65: syncing remote issues keeps labels, assignees, milestone and state edited locally in Fields;
-- a field the issue changed too is reported as a conflict, like the title and body.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-65", settings = { remote = "fake", remote_enabled = true },
})
local root = T.create_repository("repo", {}).root
_G.LazyVim = { root = setmetatable({}, { __call = function() return root end }) }
local issue = { number = 7, title = "Tracker issue", body = "Body.", state = "open", labels = { "triage" },
  assignees = {}, raw = { iid = 7 } }
package.loaded["taskbay.remotes.fake"] = {
  title = "Fake", glyph = "F",
  repository = function(path)
    local repo = require("taskbay.store").checkout(path)
    repo.repo, repo.host = "team/proj", "fake.example"
    return repo
  end,
  list = function() return { vim.deepcopy(issue) } end,
  get = function() return vim.deepcopy(issue) end,
}
local core, tasks, remote = require("taskbay.core"), require("taskbay.store"), require("taskbay.remote")
core.choose = function(items) return items[2] end
local target = tasks.local_target({ root = root, repo = "repo" }, 1)
-- Imports and syncs run in their own task: wait for the notification that ends one.
local function finish(fn, text)
  local count = #T.messages
  fn()
  assert(vim.wait(5000, function() return T.notified(text, count + 1) end, 10), table.concat(T.messages, "\n"))
end
local function sync()
  finish(remote.sync_issues, "Synced Fake issues")
  return tasks.get_meta(target)
end

T.case("local field edits survive a sync; untouched fields follow the issue", function()
  finish(function() remote.import_task(7) end, "Imported Fake #7 as local task")
  local meta = tasks.get_meta(target)
  meta.labels, meta.milestone = { "triage", "local-only" }, "v1" -- edited in Fields
  tasks.set_meta(target, meta)
  issue.assignees, issue.state = { "kim" }, "closed"
  meta = sync()
  assert(vim.deep_equal(meta.labels, { "triage", "local-only" }) and meta.milestone == "v1", vim.inspect(meta))
  assert(vim.deep_equal(meta.assignees, { "kim" }) and meta.state == "closed", vim.inspect(meta))
  assert(not T.notified("kept local edits"), "Fields the issue did not change are no conflict")
end)

T.case("a field changed on both sides keeps the local value and is reported", function()
  issue.labels = { "triage", "p1" }
  local meta = sync()
  assert(vim.deep_equal(meta.labels, { "triage", "local-only" }), vim.inspect(meta.labels))
  assert(T.notified("kept local edits in #7"), table.concat(T.messages, "\n"))
end)

T.case("a field reverted to the synced value follows the issue again", function()
  local meta = tasks.get_meta(target)
  meta.labels = { "triage" }
  tasks.set_meta(target, meta)
  assert(vim.deep_equal(sync().labels, { "triage", "p1" }))
end)

T.done("regression #65: sync keeps local Fields edits")
