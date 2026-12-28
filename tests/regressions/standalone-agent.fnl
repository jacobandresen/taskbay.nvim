;; #25 (and #14, #73): F6 in a standalone agent terminal hides it, also when Neovim's working
;; directory is outside the repository the agent was opened for.
(local H ((require :harness) {:name :regression-25}))
(local {: wait_for : keys} H)
(local elsewhere (.. H.temp "/elsewhere"))
(local bin (.. H.temp "/standalone-bin"))
(local readme (.. H.repo "/README.md"))
(vim.fn.mkdir elsewhere :p)
;; A pi that just waits, ahead of the harness's scripted one (which needs a task's status file).
(vim.fn.mkdir bin :p)
(vim.fn.writefile ["#!/bin/sh" "trap 'exit 0' TERM HUP" "while :; do sleep 1; done"]
                  (.. bin "/pi"))
(assert (vim.uv.fs_chmod (.. bin "/pi") 493))

;; These run in the editor.
(fn terminal-input? [] (= :t (vim.fn.mode)))
(fn agent-input? []
  (and (= _G.agent_buf (vim.api.nvim_get_current_buf)) (= :t (vim.fn.mode))))
(fn in-code? []
  (and (not= _G.agent_buf (vim.api.nvim_get_current_buf)) (= :n (vim.fn.mode))))
(fn terminals []
  (length (vim.tbl_filter #(= true (. vim.b $ :taskbay_agent)) (vim.api.nvim_list_bufs))))

(H.run "regression #25: F6 hides the standalone agent terminal"
  (fn []
    (H.boot {:cwd elsewhere})
    (H.lua (fn [bin file]
             (set vim.env.PATH (.. bin ":" vim.env.PATH))
             (vim.cmd.edit (vim.fn.fnameescape file))
             ((. (require :taskbay.terminal) :toggle))
             (set _G.agent_buf (vim.api.nvim_get_current_buf)))
           bin readme)
    (assert (= :terminal (H.lua #(. vim.bo _G.agent_buf :buftype))) "The agent terminal must open")
    (wait_for "Terminal input" terminal-input?)
    ;; Leaving to code and re-entering via window keys or Space a p lands back in terminal input.
    (keys "<C-\\><C-n><C-w>h")
    (wait_for "In code window" in-code?)
    (keys "<C-w>l")
    (wait_for "Window keys into standalone agent must enter terminal input" agent-input?)
    (keys "<C-\\><C-n><C-w>h")
    (wait_for "Back in code" in-code?)
    (keys "<Space>ap")
    (wait_for "Space a p into standalone agent must enter terminal input" agent-input?)
    ;; Closing a float over Normal-mode standalone agent keeps Normal mode.
    (keys "<C-\\><C-n><Space>aw")
    (wait_for "Panel open" #(not= nil (_G.e2e.float_lines :Tasks)))
    (keys :q)
    (wait_for "Closing panel keeps standalone agent in Normal mode"
              #(and (= _G.agent_buf (vim.api.nvim_get_current_buf))
                    (= nil (_G.e2e.float_lines :Tasks))))
    (vim.wait 150)
    (assert (H.lua #(= :n (vim.fn.mode)))
            "Closing a float must not force Normal-mode standalone agent into input")
    (keys :i)
    (wait_for "Back in terminal input" terminal-input?)
    (keys :<F6>)
    (wait_for "F6 must hide the agent terminal" #(= 0 (length (vim.fn.win_findbuf _G.agent_buf))))
    (assert (= 1 (H.lua terminals)) "F6 must not start a second agent")
    (keys :<F6>)
    (wait_for "F6 must show the same agent again"
              #(= _G.agent_buf (vim.api.nvim_get_current_buf)))
    (assert (= 1 (H.lua terminals)) "Showing it again must not start another agent")
    (assert (= true (H.lua #(. vim.b _G.agent_buf :taskbay_agent)))
            "The standalone terminal is an agent")
    ;; A file opened over the standalone agent goes to a code window; the agent stays.
    (H.lua (fn [file]
             (vim.cmd.stopinsert)
             (vim.cmd.edit (vim.fn.fnameescape file)))
           readme)
    (wait_for "The file must open beside the standalone agent"
              #(and (= 1 (length (vim.fn.win_findbuf _G.agent_buf)))
                    (= "" vim.bo.buftype)
                    (= :README.md (: (vim.api.nvim_buf_get_name 0) :sub -9))))
    (H.lua (fn []
             (vim.api.nvim_set_current_win (. (vim.fn.win_findbuf _G.agent_buf) 1))
             (vim.cmd.split)))
    (wait_for "A split of the standalone agent must not show it twice"
              #(= 1 (length (vim.fn.win_findbuf _G.agent_buf))))
    (H.lua (fn [file]
             (vim.cmd.stopinsert)
             (vim.api.nvim_set_current_win (. (vim.fn.win_findbuf _G.agent_buf) 1))
             (vim.cmd.only)
             (vim.cmd.edit (vim.fn.fnameescape file)))
           readme)
    (wait_for "Alone in its tab, the standalone agent must keep its window"
              #(and (= 1 (length (vim.fn.win_findbuf _G.agent_buf)))
                    (= 1 (length (vim.fn.win_findbuf (vim.fn.bufnr $)))))
              nil readme)
    ;; F6 in another tab brings the agent there instead of hiding it out of sight.
    (H.lua (fn [file]
             (vim.cmd.stopinsert)
             (vim.cmd (.. "tabedit " (vim.fn.fnameescape file)))
             ((. (require :taskbay.terminal) :toggle))
             nil)
           readme)
    (wait_for "F6 in another tab must move the agent there"
              #(let [wins (vim.fn.win_findbuf _G.agent_buf)]
                 (and (= 1 (length wins))
                      (= (vim.api.nvim_win_get_tabpage (. wins 1))
                         (vim.api.nvim_get_current_tabpage)))))
    (H.lua (fn []
             (vim.cmd.stopinsert)
             (vim.fn.jobstop (. vim.bo _G.agent_buf :channel))))))
