-- pi driver hardening: option validation, resuming a conversation pi never saved, and status from
-- a symlinked worktree or another directory's session.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({
  name = "regression-85",
})
local core, tasks, pi = require("taskbay.core"), require("taskbay.store"), require("taskbay.agents.pi")
local repository = T.create_repository("repo")
core.setup()
local stub = vim.g.taskbay.pi

local function fails(fn, text)
  local ok, err = pcall(fn)
  assert(not ok and tostring(err):find(text, 1, true), "Expected an error with " .. text .. ", got " .. tostring(err))
end
local function with_pi(opts, fn)
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay, { pi = opts })
  local ok, err = pcall(fn)
  vim.g.taskbay = vim.tbl_extend("force", vim.g.taskbay, { pi = stub })
  assert(ok, err)
end

T.case("pi options are validated with clear errors", function()
  local spec = { session = "s", name = "n" }
  with_pi({ cmd = stub.cmd, args = "--thinking high" }, function()
    fails(function() pi.command(spec) end, "pi.args must be a list of strings")
  end)
  for _, arg in ipairs({ "--no-session", "--session=x", "-c", "--", "--mode" }) do
    with_pi({ cmd = stub.cmd, args = { arg } }, function()
      fails(function() pi.command(spec) end, "must not contain")
    end)
  end
  with_pi({ cmd = stub.cmd, provider = "ollama" }, function()
    fails(function() pi.command(spec) end, "pi.provider needs pi.model")
  end)
  with_pi({ cmd = "" }, function() fails(function() pi.check() end, "pi.cmd") end)
  with_pi({ cmd = stub.cmd, args = { "--thinking", "high" }, provider = "p", model = "m" }, function()
    local argv = pi.command(spec)
    assert(vim.tbl_contains(argv, "--thinking") and vim.tbl_contains(argv, "--provider"), vim.inspect(argv))
  end)
end)

local task = tasks.create(repository, "Pi hardening")
local workspace = T.await(function() return core.prepare(repository, task, "main", true) end)
core.open(workspace)

T.case("review and install use the configured pi driver", function()
  local review = pi.review("test-model")
  assert(review:find("model: test%-model") and review:find("Do not edit files", 1, true), review)
  local run = core.run
  local calls = {}
  rawset(core, "run", function(argv, cwd, quiet, input, timeout)
    calls = { argv = argv, cwd = cwd, quiet = quiet, input = input, timeout = timeout }
    return { stdout = "installed\n" }
  end)
  local result = pi.install()
  rawset(core, "run", run)
  assert(result == "Pinned pi-subagents installed.\ninstalled", result)
  assert(calls.cwd == pi.dir and calls.argv[1] == "npm" and calls.argv[2] == "ci")
end)

T.case("status from a symlinked cwd counts; another directory's session keeps the task's", function()
  local job = T.start(workspace)
  local session, session_file = workspace.session, workspace.session_file
  local link = T.temp .. "/link"
  assert(vim.uv.fs_symlink(workspace.path, link))
  local function report(cwd, activity, id)
    return core.accept_status(workspace, job, { version = 1, run = job.run, sequence = job.sequence + 1,
      activity = activity, cwd = cwd, session = id or session, session_file = session_file })
  end
  assert(report(link, "working"), "A symlink to the worktree is the worktree")
  assert(job.activity == "working")
  assert(report("/elsewhere", "idle", "other-session"), "Another directory's session still reports activity")
  assert(job.activity == "idle" and workspace.session == session and workspace.session_file == session_file,
    "The task keeps its own session")
  assert(T.messages[#T.messages]:find("outside its worktree", 1, true), table.concat(T.messages, "\n"))
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
end)

T.case("a pre-session starting snapshot (pi asking for trust) is accepted without touching the session", function()
  local job = T.start(workspace)
  local session = workspace.session
  local function report(fields)
    return core.accept_status(workspace, job, vim.tbl_extend("force",
      { version = 1, run = job.run, sequence = job.sequence + 1, cwd = workspace.path }, fields))
  end
  assert(report({ activity = "starting" }), "starting needs no session")
  assert(job.activity == "starting" and workspace.session == session)
  assert(not report({ activity = "starting", session = "x" }), "starting carries no session")
  assert(not report({ activity = "idle" }), "Other activities need a session")
  assert(report({ activity = "idle", session = session, session_file = workspace.session_file }))
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
end)

T.case("a task file the agent left malformed does not block resuming", function()
  local job = T.start(workspace)
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
  local path = tasks.file(workspace)
  local original = vim.fn.readfile(path)
  vim.fn.writefile({ "no title heading", "- [x] mangled" }, path)
  T.messages = {}
  local resumed = T.start(workspace)
  vim.fn.writefile(original, path)
  assert(not resumed.exited and vim.tbl_contains(resumed.argv, "--session"), "The saved conversation resumes")
  assert(table.concat(T.messages, "\n"):find("task file cannot be read", 1, true), table.concat(T.messages, "\n"))
  core.stop(workspace)
  assert(vim.wait(5000, function() return resumed.exited end, 10))
end)

T.case("a long task update is cut at a character boundary", function()
  local job = T.start(workspace)
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
  local path = tasks.file(workspace)
  local original = vim.fn.readfile(path)
  vim.fn.writefile({ original[1], "", "x" .. ("æ"):rep(1600) }, path) -- a byte cut would split a character
  local resumed = T.start(workspace)
  assert(vim.wait(5000, function() return T.received(workspace):find("truncated", 1, true) ~= nil end, 20),
    "The update reaches the agent: " .. T.received(workspace):sub(-200))
  local pasted = T.received(workspace)
  local lead, trail = select(2, pasted:gsub("\195", "")), select(2, pasted:gsub("\166", ""))
  assert(lead == trail and lead >= 1499, ("Whole characters only: %d lead and %d continuation bytes"):format(lead, trail))
  vim.fn.writefile(original, path)
  core.stop(workspace)
  assert(vim.wait(5000, function() return resumed.exited end, 10))
end)

T.case("a conversation pi never saved starts again from the task instead of failing", function()
  local old_session = workspace.session
  workspace.session_file = T.temp .. "/never-written.jsonl"
  core.save(workspace)
  local job = T.start(workspace)
  assert(vim.tbl_contains(job.argv, "--session-id") and not vim.tbl_contains(job.argv, "--session"),
    "A new conversation starts: " .. vim.inspect(job.argv))
  local prompt = job.argv[#job.argv - 1]:sub(2)
  assert(vim.startswith(job.argv[#job.argv - 1], "@") and core.read(prompt):find("## Resuming", 1, true),
    "The new conversation is told a previous run stopped in this worktree")
  assert(workspace.session ~= old_session and workspace.restarts == 1, "It gets a new session id")
  assert(T.messages[#T.messages - 0] and table.concat(T.messages, "\n"):find("no saved conversation", 1, true))
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
end)

T.case("a new task stopped at pi's trust question sends its prompt again on the next start", function()
  local script = T.temp .. "/trust-pi"
  T.write(script, {
    "#!/usr/bin/env python3",
    "import json, os, signal, sys, time",
    "signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))",
    "status = os.environ['NVIM_PI_STATUS']",
    "open(status + '.tmp', 'w').write(json.dumps({'version': 1, 'run': os.environ['NVIM_PI_RUN'], 'sequence': 1,",
    "  'outcome': 'unknown', 'activity': 'starting', 'cwd': os.getcwd()}))",
    "os.replace(status + '.tmp', status)",
    "while True: time.sleep(1)",
  })
  assert(vim.uv.fs_chmod(script, 493))
  local other = T.await(function() return core.prepare(repository, tasks.create(repository, "Trust stop"), "main", true) end)
  core.open(other)
  with_pi({ cmd = script }, function()
    T.await(function() core.start(other) end)
    local job = core.jobs[other.id]
    assert(vim.wait(5000, function() return job.activity == "starting" and job.sequence ~= nil end, 10), "starting reported")
    core.stop(other)
    assert(vim.wait(5000, function() return job.exited end, 10))
  end)
  assert(not other.started, "No session was reported: the next start is a new conversation with the prompt")
end)

T.case("a continue that starts no turn does not leave the task working", function()
  local job = T.start(workspace)
  assert(vim.wait(5000, function() return job.activity == "idle" end, 10))
  local later
  local defer_fn = vim.defer_fn
  rawset(vim, "defer_fn", function(fn, ms) if ms == 10000 then later = fn else return defer_fn(fn, ms) end end)
  T.await(function() core.continue(workspace) end)
  rawset(vim, "defer_fn", defer_fn)
  assert(job.activity == "working" and later, "Working until the agent reports")
  later()
  assert(job.activity == "idle", "No snapshot followed: idle again, so c works")
  core.stop(workspace)
  assert(vim.wait(5000, function() return job.exited end, 10))
end)

T.case("a stop pressed while the lock asks to recover an owner starts no agent", function()
  local lock = core.lock
  rawset(core, "lock", function(w, run)
    lock(w, run)
    w.stop_pending = true -- what a stop during the recovery dialog leaves behind
  end)
  local before = core.jobs[workspace.id]
  local ok, err = pcall(function() T.await(function() core.start(workspace) end) end)
  rawset(core, "lock", lock)
  workspace.stop_pending = nil
  assert(ok, err)
  assert(core.jobs[workspace.id] == before, "No agent started")
  assert(not vim.uv.fs_stat(core.directory(workspace) .. "/owner.json"), "The lock is released")
end)

T.case("an invalid pi setting is reported by the standalone agent key", function()
  vim.cmd.tabnew()
  T.messages = {}
  with_pi({ cmd = "" }, function() require("taskbay.terminal").toggle() end)
  assert(table.concat(T.messages, "\n"):find("pi.cmd", 1, true), table.concat(T.messages, "\n"))
  vim.cmd.tabclose()
end)

T.done("regression #85: pi options, unsaved conversations and status cwd")
