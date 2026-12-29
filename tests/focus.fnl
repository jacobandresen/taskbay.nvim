;; Focus into and out of a task's agent terminal with real keys and mouse clicks: every way in lands
;; in the agent's input (Terminal mode), and the ways out leave the code window in Normal mode.
;; Run: make test T=focus
(local H ((require :harness) {:name :focus}))
(local {:lua child : keys : wait_for : step} H)

;; These run in the editor.
(fn in-agent []
  (and (= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 1) :buf)) (= :t (vim.fn.mode))))
(fn in-code [] (and (not= :terminal vim.bo.buftype) (= :n (vim.fn.mode))))
(fn normal-mode [] (= :n (vim.fn.mode)))
(fn hidden []
  (and (= 0 (length (vim.fn.win_findbuf (. (_G.e2e.job 1) :buf)))) (= :n (vim.fn.mode))))

(fn leave []
  (keys "<C-\\><C-n><C-w>h")
  (wait_for "Ctrl-\\ Ctrl-n then Ctrl-w h must return to the code window in Normal mode" in-code))

(H.run "taskbay focus: window keys, mouse, Space a p and F6 move focus into the agent's input and back out"
  (fn []
    (H.boot)
    (vim.fn.writefile [] H.release)
    (keys "<Esc>:TaskbayNew Focus<CR>")
    (wait_for "The task must open" #(not= nil vim.b.taskbay_task))
    (keys "Go<CR>Nothing to change. [no changes]<Esc>:write<CR>")
    (wait_for "The task must save" #(not vim.bo.modified))
    (keys "<Esc><Space>aw")
    (wait_for "The panel must list the task" #(not= nil (_G.e2e.dashboard_row 1)))
    (child #(vim.api.nvim_win_set_cursor 0 [(_G.e2e.dashboard_row 1) 0]))
    (keys :p)
    (wait_for "The agent must start and settle"
              #(let [job (_G.e2e.job 1)]
                 (and (not= nil job) (= :idle job.activity) (= :success job.outcome)))
              15000)

    (step "a started agent takes input; the task tab says how to leave it")
    (wait_for "A new agent has focus in Terminal mode" in-agent)
    (let [text (child #(let [code (or (. (vim.fn.win_findbuf (vim.fn.bufnr "#")) 1)
                                      (. (vim.api.nvim_tabpage_list_wins 0) 1))
                             buf (vim.api.nvim_win_get_buf code)]
                         (table.concat (vim.api.nvim_buf_get_lines buf 0 -1 false) "\n")))]
      (assert (text:find "F6 hides, Ctrl-\\ Ctrl-n leaves its input" 1 true)
              "The task tab names the keys out of the agent"))
    (keys :hello)
    (wait_for "Typed text must reach the agent"
              (fn [temp]
                (let [file (. (vim.fn.glob (.. temp "/**/paste.txt") false true) 1)]
                  (and (not= nil file)
                       (not= nil (: (table.concat (vim.fn.readfile file)) :find :hello 1 true)))))
              8000 H.temp)

    (step "Ctrl-w h types into the agent; Ctrl-\\ Ctrl-n first leaves its input")
    (keys "<C-w>h")
    (vim.wait 200)
    (assert (child in-agent) "Window keys in Terminal mode belong to the agent")
    (leave)

    (step "Ctrl-w l back into the agent lands in its input, even scrolled away from it")
    (keys "<C-w>l")
    (wait_for "Window keys must enter the agent in Terminal mode" in-agent)
    (keys "<C-\\><C-n>gg<C-w>h")
    (wait_for "Back in code" in-code)
    (keys "<C-w>l")
    (wait_for "Re-entering a scrolled agent must still enter Terminal mode" in-agent)
    (leave)

    (step "a mode chosen by keys typed ahead stays")
    (child #(vim.api.nvim_feedkeys (vim.keycode "<C-w>li<C-\\><C-n>") :t false))
    (wait_for "Into the agent" #(= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 1) :buf)))
    (vim.wait 200)
    (assert (child normal-mode) "Entering must not start insert mode again")
    (keys "<C-w>h")
    (wait_for "Back in code" in-code)

    (step "a mouse click into the agent lands in its input")
    (let [[row col] (child #(let [win (. (vim.fn.win_findbuf (. (_G.e2e.job 1) :buf)) 1)
                                  [row col] (vim.api.nvim_win_get_position win)]
                              [(+ row 3) (+ col 5)]))]
      (H.rpc :nvim_input_mouse :left :press "" 0 row col)
      (H.rpc :nvim_input_mouse :left :release "" 0 row col))
    (wait_for "A click must enter the agent in Terminal mode" in-agent)
    (leave)

    (step "closing the panel returns to the agent in the mode it had")
    (keys "<C-w>l")
    (wait_for "Into the agent" in-agent)
    (keys "<C-\\><C-n><Space>aw")
    (wait_for "The panel must open" #(not= nil (_G.e2e.float_lines :Tasks)))
    (keys :q)
    (wait_for "Closing the panel must return to the agent"
              #(and (= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 1) :buf))
                    (= nil (_G.e2e.float_lines :Tasks))))
    (vim.wait 200)
    (assert (child normal-mode) "Closing the panel must not switch the agent back into input")
    (keys "<C-w>h")
    (wait_for "Back in code" in-code)

    (step "Space a p focuses a visible agent instead of hiding it")
    (keys "<Space>ap")
    (wait_for "Space a p must focus the visible agent" in-agent)
    (keys "<C-\\><C-n><Space>ap")
    (wait_for "Space a p in the agent's own window hides it" hidden)
    (keys "<Space>ap")
    (wait_for "Space a p shows the hidden agent again with focus" in-agent)

    (step "F6 hides the agent from its input and brings it back into input")
    (keys :<F6>)
    (wait_for "F6 must hide the agent and leave Normal mode in code" hidden)
    (keys :<F6>)
    (wait_for "F6 must show the agent with focus in its input" in-agent)
    (leave)

    (step "code that passes through the agent's window leaves no insert mode behind")
    (child #(let [code (vim.api.nvim_get_current_win)]
              (vim.api.nvim_set_current_win (. (vim.fn.win_findbuf (. (_G.e2e.job 1) :buf)) 1))
              (vim.api.nvim_set_current_win code)))
    (vim.wait 200)
    (assert (child in-code) "Passing through the agent must not start insert mode in code")

    (step "an exited agent's window is entered in Normal mode")
    (child #(vim.fn.jobstop (. (_G.e2e.job 1) :channel)))
    (wait_for "The agent must exit" #(. (_G.e2e.job 1) :exited))
    (keys "<C-w>l")
    (wait_for "An exited agent is entered without Terminal mode"
              #(and (= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 1) :buf))
                    (= :n (vim.fn.mode))))
    (vim.wait 200)
    (assert (child normal-mode) "An exited agent must stay in Normal mode")))
