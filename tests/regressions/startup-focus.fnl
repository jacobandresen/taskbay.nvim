;; At startup the main tab's agent opens with the cursor in its input line, ready to type.
(local bin (assert (vim.uv.fs_mkdtemp (.. (vim.uv.os_tmpdir) :/taskbay-regression-86-bin-XXXXXX))))
;; A pi that just waits (the harness's scripted one needs a task's status file).
(vim.fn.writefile ["#!/bin/sh" "trap 'exit 0' TERM HUP" "while :; do sleep 1; done"] (.. bin :/pi))
(assert (vim.uv.fs_chmod (.. bin :/pi) 493))
;; run.lua starts the tests from Neovim; its editor would skip the startup agent.
(set vim.env.NVIM nil)
(local H ((require :harness) {:name :regression-86
                     :cleanup [bin]
                     :env {:TASKBAY_STARTUP_AGENT :1 :PATH (.. bin ":" vim.env.PATH)}}))

(H.run "regression #86: startup focuses the main agent's input"
  (fn []
    (H.boot)
    (H.wait_for "The startup agent must open focused, in Terminal mode"
                #(and (= true vim.b.taskbay_agent) (= :terminal vim.bo.buftype)
                      (= :t (vim.fn.mode))))
    (assert (= 2 (H.lua #(length (vim.api.nvim_tabpage_list_wins 0))))
            "The agent shows beside the file")
    (H.keys :hello)
    (vim.wait 200)
    (assert (= :t (H.lua #(vim.fn.mode))) "Typing goes to the agent")))
