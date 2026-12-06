
-- #74: after exporting a task, labels and state set on the tracker reach it on the next sync; the
-- exported task's unset fields count as the issue's defaults, not as local edits.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-74", settings = { remote = "fake", remote_enabled = true },
})
local root = T.create_repository("repo", {}).root
_G.LazyVim = { root = setmetatable({}, { __call = function() return root end }) }
local issue
package.loaded["taskbay.remotes.fake"] = {
  title = "Fake", glyph = "F",
  repository = function(path)
    local repo = require("taskbay.store").checkout(path)
    repo.repo, repo.host = "team/proj", "fake.example"
    return repo
  end,
  create = function(repo, title, body)
    issue = { number = 9, title = title, body = body, state = "open", labels = {}, assignees = {}, raw = { iid = 9 } }
    return { source = "fake", host = repo.host, repo = repo.repo, number = 9, url = "https://x/9", title = title }
  end,
  list = function() return { vim.deepcopy(issue) } end,
  get = function() return vim.deepcopy(issue) end,
}
local core, tasks, remote = require("taskbay.core"), require("taskbay.store"), require("taskbay.remote")
core.choose = function(items) return items[2] end
local function finish(fn, text)
  local count = #T.messages
  fn()
  assert(vim.wait(5000, function() return T.notified(text, count + 1) end, 10), table.concat(T.messages, "\n"))
end
T.case("tracker triage after an export reaches the task", function()
  local t = T.await(function() return tasks.create(tasks.repository(root, "local"), "Local task", "Body.") end)
  finish(function() remote.export_task(t) end, "Created")
  issue.labels = { "bug" }
  issue.state = "closed"
  finish(remote.sync_issues, "Synced Fake issues")
  local meta = tasks.get_meta(t)
  assert(vim.deep_equal(meta.labels, { "bug" }) and meta.state == "closed", vim.inspect(meta))
  assert(not T.notified("kept local edits", 1), "Nothing was edited locally")
end)
T.done("regression #74: exported tasks follow tracker triage")
