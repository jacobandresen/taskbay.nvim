(local H ((require :harness) {:name :regression-39}))
(local {: wait_for} H)

(fn mouse [button row col]
  (H.rpc :nvim_input_mouse button :press "" 0 row col)
  (H.rpc :nvim_input_mouse button :release "" 0 row col))

(fn click [label ?button]
  (mouse (or ?button :left) 0
         (H.lua (fn [label]
                  (vim.cmd.redrawtabline)
                  (let [{:str text} (vim.api.nvim_eval_statusline vim.o.tabline {:use_tabline true})
                        start (assert (text:find label 1 true) text)]
                    (vim.fn.strdisplaywidth (text:sub 1 (- start 1)))))
                label)))

(H.run "regression #39: real tabline clicks focus selected task agents"
  (fn []
    (H.boot)
    (H.lua (fn [root]
             (set vim.o.mouse :a)
             (local core (require :taskbay.core))
             (set _G.mouse_other (vim.api.nvim_get_current_tabpage))
             (set _G.mouse_ws {:id :mouse
                               :path root
                               :common (.. root "/.git")
                               :branch :main
                               :base_ref :main
                               :source :github
                               :repo :test/repo
                               :host :github.com
                               :number 42
                               :title "Mouse focus"})
             (set core.workspaces.mouse _G.mouse_ws)
             (core.open _G.mouse_ws)
             (set _G.mouse_tab (vim.api.nvim_get_current_tabpage))
             (set _G.mouse_code (vim.api.nvim_get_current_win))
             (local buf (vim.api.nvim_create_buf false true))
             (tset (. vim.bo buf) :bufhidden :hide)
             (local job {: buf :activity :idle})
             (vim.api.nvim_buf_call buf
               (fn []
                 (set job.channel
                      (vim.fn.jobstart [:sleep :120]
                                       {:term true :on_exit (fn [] (set job.exited true))}))))
             (set core.jobs.mouse job)
             (core.show _G.mouse_ws)
             (set _G.mouse_terminal (vim.api.nvim_get_current_win))
             (vim.cmd.stopinsert)
             (vim.api.nvim_set_current_win _G.mouse_code))
           H.repo)

    (click "repo#42")
    (wait_for "Clicking the selected task must focus its terminal in input mode"
              #(and (= _G.mouse_tab (vim.api.nvim_get_current_tabpage))
                    (= _G.mouse_terminal (vim.api.nvim_get_current_win))
                    (= :t (vim.fn.mode))))

    (H.lua (fn []
             (vim.cmd.stopinsert)
             ((. (require :taskbay.terminal) :toggle))
             (assert (not (vim.api.nvim_win_is_valid _G.mouse_terminal)))))
    (click "repo#42")
    (wait_for "Clicking the selected task must reveal its hidden live terminal"
              #(and (= (. (require :taskbay.core) :jobs :mouse :buf) (vim.api.nvim_get_current_buf))
                    (= :t (vim.fn.mode))))

    (click "project main")
    (wait_for "Unrelated tabs retain native mouse selection"
              #(= _G.mouse_other (vim.api.nvim_get_current_tabpage)))
    (click "repo#42")
    (wait_for "Clicking another task tab must focus its live terminal"
              #(and (= _G.mouse_tab (vim.api.nvim_get_current_tabpage))
                    (= (. (require :taskbay.core) :jobs :mouse :buf) (vim.api.nvim_get_current_buf))
                    (= :t (vim.fn.mode))))

    (H.lua (fn []
             (vim.cmd.stopinsert)
             (vim.api.nvim_set_current_win _G.mouse_code)))
    (click "repo#42" :right)
    (assert (H.lua #(= _G.mouse_code (vim.api.nvim_get_current_win)))
            "Right click must not focus the agent")

    (let [[row col] (H.lua #(let [{: buf} (. (require :taskbay.core) :jobs :mouse)]
                              (vim.api.nvim_win_get_position (. (vim.fn.win_findbuf buf) 1))))]
      (mouse :left (+ row 1) (+ col 1)))
    (wait_for "Clicking inside the terminal must retain normal window focus"
              #(= (. (require :taskbay.core) :jobs :mouse :buf) (vim.api.nvim_get_current_buf)))

    (H.lua (fn []
             (vim.cmd.stopinsert)
             (vim.fn.jobstop (. (require :taskbay.core) :jobs :mouse :channel))))
    (wait_for "The agent must stop" #(= true (. (require :taskbay.core) :jobs :mouse :exited)))
    (H.lua (fn []
             ((. (require :taskbay.terminal) :toggle))
             (set _G.mouse_windows (length (vim.api.nvim_tabpage_list_wins _G.mouse_tab)))
             ;; The click waits on Git: only once it opened the tab may the next one follow.
             (let [core (require :taskbay.core)
                   open core.open]
               (set core.open (fn [workspace]
                                (set core.open open)
                                (open workspace)
                                (set _G.mouse_opened true))))))
    (click "repo#42")
    (wait_for "Clicking the selected stopped task must preserve its code window"
              #(and (= true _G.mouse_opened) (= _G.mouse_code (vim.api.nvim_get_current_win))
                    (= _G.mouse_windows (length (vim.api.nvim_tabpage_list_wins _G.mouse_tab)))))

    (H.lua (fn []
             (let [core (require :taskbay.core)
                   prepared (vim.tbl_extend :force _G.mouse_ws
                                            {:id :prepared :number 43 :title :Prepared})]
               (set core.workspaces.prepared prepared)
               (core.open prepared)
               (set _G.mouse_prepared_tab (vim.api.nvim_get_current_tabpage))
               (vim.api.nvim_set_current_tabpage _G.mouse_other))))
    (click "repo#43")
    (wait_for "Prepared tasks keep their code tab without starting an agent"
              #(and (= _G.mouse_prepared_tab (vim.api.nvim_get_current_tabpage))
                    (not= :terminal vim.bo.buftype)
                    (= nil (. (require :taskbay.core) :jobs :prepared))))))
