-- Run: timeout 30 nvim --headless -u NONE -i NONE -l tests/editor.lua
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/lib.lua")({
  name = "editor", settings = { remote_enabled = true },
})
local core = require("taskbay.core")
local editor = require("taskbay.editor")
local temp = T.temp
local messages, edits = T.messages, {}
local target = { id = "test", host = "github.com", repo = "test/repo", number = 42, path = temp }
local other = vim.tbl_extend("force", target, { id = "other", number = 43 })
core.workspaces[target.id], core.workspaces[other.id] = target, other
vim.t.taskbay_workspace = target.id
local remote = { title = "Original issue", body = "Original body", url = "https://github.com/test/repo/issues/42",
  labels = { { name = "bug" }, { name = "cli" } }, state = "open", milestone = { title = "v1" },
  comments = { { author = { login = "jacob" }, body = "Original comment" } } }
---@type string, string?
local choice, request = "Cancel", "Clarify the acceptance criteria."
local run = core.run
local on_fetch
rawset(core, "run", function(argv, cwd, _, stdin)
  assert(argv[1] == "gh" and cwd == temp, "Use the selected repository's working directory")
  assert(argv[4] == "42" and argv[6] == "github.com/test/repo", "Keep the explicit issue identity")
  if argv[3] == "view" then
    if on_fetch then on_fetch() end
    return { code = 0, stdout = vim.json.encode(remote) }
  end
  assert(argv[3] == "edit", vim.inspect(argv))
  assert(argv[7] == "--title" and argv[9] == "--body-file" and argv[10] == "-")
  edits[#edits + 1] = { argv = argv, body = stdin }
  remote.title, remote.body = argv[8], stdin
  return { code = 0, stdout = "updated" }
end)
rawset(core, "choose", function() return choice end)
rawset(core, "input", function() return request end)
local function lines(buf) return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end
local function expect_message(fn, pattern)
  local count = #messages
  fn()
  assert(#messages > count and messages[#messages]:find(pattern, 1, true), table.concat(messages, "\n"))
end

T.case("local edits, confirmed publication, conflicts, reload and agent routing", function()
  editor.open()
  local buf = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(buf)
  assert(vim.b[buf].taskbay_task.target.number == 42)
  assert(lines(buf)[1] == "# Original issue" and lines(buf)[3] == "Original body")
  assert(#edits == 0 and not next(core.jobs), "Viewing an issue must not publish or start agents")
  local body = 'Acceptance criteria:\n"quotes" and --flags stay literal.'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Revised issue", "", 'Acceptance criteria:', '"quotes" and --flags stay literal.' })
  editor.publish(buf)
  assert(#edits == 0 and not vim.bo[buf].modified, "Cancelling publication saves only the local draft")
  editor.open(target)
  assert(vim.api.nvim_get_current_buf() == buf and lines(buf)[1] == "# Revised issue",
    "Reopening must retain the existing draft")
  choice = "Publish title and body"
  editor.publish(buf)
  assert(#edits == 1 and edits[1].body == body, "Publish the Markdown body through stdin")
  assert(remote.title == "Revised issue" and target.title == "Revised issue")
  assert(other.title == nil, "Publishing one issue must not retitle another")
  assert(vim.b[buf].taskbay_task.body == body, "Advance the conflict baseline after publishing")
  local baseline = vim.json.decode(table.concat(
    vim.fn.readfile(temp .. "/state/issue-drafts/" .. vim.fn.sha256("github.com/test/repo#42")
      .. "/baseline.json"), "\n"))
  assert(baseline.issue and baseline.issue.raw.labels[1].name == "bug" and baseline.issue.raw.comments[1].body
    == "Original comment" and baseline.issue.raw.milestone.title == "v1" and baseline.issue.milestone == "v1",
    "Publishing must keep the full original issue snapshot in the local draft")

  remote.body = "Someone else's edit"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Local changes", "", "Keep my draft" })
  expect_message(function() editor.publish(buf) end, "Issue changed on GitHub")
  assert(#edits == 1 and lines(buf)[1] == "# Local changes", "Never overwrite concurrent GitHub changes")
  choice = "Cancel"
  editor.open(target, true)
  assert(lines(buf)[1] == "# Local changes", "Cancelling reload preserves the draft")
  choice = "Replace local draft"
  editor.open(target, true)
  assert(lines(buf)[3] == "Someone else's edit" and not vim.bo[buf].modified)

  choice = "Publish title and body"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Missing title heading", "", "Body" })
  expect_message(function() editor.publish(buf) end, "Keep '# Title'")
  assert(#edits == 1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Revised again", "", "Body" })
  on_fetch = function() vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "Changed during confirmation" }) end
  expect_message(function() editor.publish(buf) end, "Draft changed during confirmation")
  assert(#edits == 1, "Concurrent local edits must not be published without review")
  local _, baseline_file = editor.paths(target)
  assert(baseline_file)
  local function baseline_data() return vim.json.decode(table.concat(vim.fn.readfile(baseline_file), "\n")) end
  local original_baseline = vim.fn.readfile(baseline_file)
  on_fetch = function()
    local data = baseline_data()
    data.fields = { labels = { "late" }, assignees = {}, state = "open", relations = {} }
    vim.fn.writefile({ vim.json.encode(data) }, baseline_file)
  end
  expect_message(function() editor.publish(buf) end, "Draft changed during confirmation")
  assert(#edits == 1 and baseline_data().fields.labels[1] == "late",
    "Fields saved during the confirmation are neither published stale nor overwritten")
  vim.fn.writefile(original_baseline, baseline_file)
  on_fetch = function() error("GitHub unavailable") end
  expect_message(function() editor.publish(buf) end, "GitHub unavailable")
  on_fetch = nil
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "Before formatting" })
  vim.api.nvim_create_autocmd("BufWritePre", {
    buffer = buf,
    once = true,
    callback = function() vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "Formatted on save" }) end,
  })
  editor.publish(buf)
  assert(#edits == 2, "A failed publication must release its in-flight guard")
  assert(edits[2].body == "Formatted on save", "Publish the saved content, including format-on-save changes")

  core.jobs[target.id] = { channel = 123, exited = false }
  local shown, sent
  rawset(core, "show", function(workspace) shown = workspace end)
  local restore_send = T.stub(vim.api, "nvim_chan_send", function(channel, text)
    assert(channel == 123)
    sent = text
  end)
  vim.t.taskbay_workspace = other.id
  expect_message(function() editor.agent(buf) end, "Switch to this task's tab first")
  local own = core.workspaces[target.id]
  core.workspaces[target.id] = nil
  expect_message(function() editor.agent(buf) end, "Start this task from Space a w")
  core.workspaces[target.id] = own
  assert(not sent, "Never send an issue draft to another issue's agent")
  vim.t.taskbay_workspace = target.id
  core.jobs[target.id].activity = "waiting"
  request = "Never asked"
  expect_message(function() editor.agent(buf) end, "asking a question in its terminal")
  assert(not sent and shown == target, "Nothing is pasted while pi asks a question; its terminal is shown")
  core.jobs[target.id].activity = nil
  shown = nil
  request = nil
  editor.agent(buf)
  assert(not sent, "Cancelled revision instructions must not reach pi")
  request = "Clarify acceptance criteria."
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "Unsaved draft body" })
  editor.agent(buf)
  assert(shown == target and sent:find(vim.json.encode(path), 1, true))
  assert(sent:find("Do not publish the issue", 1, true) and sent:find(request, 1, true))
  assert(not vim.bo[buf].modified and vim.fn.readfile(path)[3] == "Unsaved draft body",
    "Save local edits before asking pi to revise them")
  local count = #edits
  assert(count == 2, "Requesting agent revisions must not edit the live issue")
  core.jobs[target.id].exited = true
  expect_message(function() editor.agent(buf) end, "Start the agent first")
  restore_send()

  rawset(core, "run", run)
  local output
  core.task(function()
    output = core.run({ "python3", "-c", "import sys; print(sys.stdin.read())" }, temp, false, body)
  end)
  assert(vim.wait(5000, function() return output ~= nil end, 10))
  assert(vim.trim(output.stdout) == body, "The command runner must pass stdin without shell expansion")
end)

T.done("taskbay editor: local edits, confirmed publication, conflicts, reload and agent routing passed")
