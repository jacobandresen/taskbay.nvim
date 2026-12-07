-- At startup the main tab's agent opens with the cursor in its input line, ready to type.
local bin = assert(vim.uv.fs_mkdtemp(vim.uv.os_tmpdir() .. "/taskbay-regression-86-bin-XXXXXX"))
-- A pi that just waits (the harness's scripted one needs a task's status file).
vim.fn.writefile({ "#!/bin/sh", "trap 'exit 0' TERM HUP", "while :; do sleep 1; done" }, bin .. "/pi")
assert(vim.uv.fs_chmod(bin .. "/pi", 493))
vim.env.NVIM = nil -- run.lua starts the tests from Neovim; its editor would skip the startup agent
local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/harness.lua")({
  name = "taskbay-regression-86",
  env = { TASKBAY_STARTUP_AGENT = "1", PATH = bin .. ":" .. vim.env.PATH },
})

H.run("regression #86: startup focuses the main agent's input", function()
  H.boot()
  H.wait_for("The startup agent must open focused, in Terminal mode", [[
    return vim.b.taskbay_agent == true and vim.bo.buftype == "terminal" and vim.fn.mode() == "t"
  ]])
  assert(H.lua("return #vim.api.nvim_tabpage_list_wins(0)") == 2, "The agent shows beside the file")
  H.keys("hello")
  vim.wait(200)
  assert(H.lua("return vim.fn.mode()") == "t", "Typing goes to the agent")
end)
vim.fn.delete(bin, "rf")
