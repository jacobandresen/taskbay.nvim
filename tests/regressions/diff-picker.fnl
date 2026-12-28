;; #2: opening a changed file from the diff picker must take its name literally: no shell
;; command from backticks, no %/# file-name expansion, no $VAR expansion.
;; #4: with only the agent terminal left in the task tab, the diff picker opens files beside it.
(local H ((require :harness) {:name :regression-2-4}))
(local names ["`touch PWNED`.txt" "a#b.txt" "c%d.txt" "g$HOME.txt" "sp ace.txt"])
(each [_ name (ipairs names)] (vim.fn.writefile [:x] (.. H.repo "/" name)))
(vim.fn.writefile [:changed] (.. H.repo :/README.md))

(H.run "regressions #2, #4: the diff picker opens hostile names literally, beside a pinned agent"
  (fn []
    (H.boot)
    (H.lua (fn [root]
             (let [core (require :taskbay.core)
                   workspace {:id :regression
                              :path root
                              :common (.. root :/.git)
                              :branch :main
                              :base_ref :main
                              :source :github
                              :repo :test/repo
                              :host :github.com
                              :number 42
                              :title "Hostile names"}]
               (tset core.workspaces workspace.id workspace)
               (core.open workspace)
               ;; Give % and # values, so expansion would show.
               (vim.cmd.edit (vim.fn.fnameescape (.. root :/README.md)))
               (vim.cmd.edit (vim.fn.fnameescape (.. root :/app.py)))
               nil))
           H.repo)
    (each [_ name (ipairs names)]
      (H.diff 42 name)
      (H.wait_for (.. "The diff picker must open " name) #(= $ (vim.api.nvim_buf_get_name 0))
                  5000 (.. H.repo "/" name)))
    ;; The task tab's working directory is literal too: worktrees live where the repository is.
    (let [odd (.. H.temp "/c#-%-project")]
      (vim.fn.mkdir odd :p)
      (assert (= odd (H.lua (fn [path]
                              (let [core (require :taskbay.core)]
                                (set core.workspaces.odd {:id :odd
                                                          : path
                                                          :branch :main
                                                          :base_ref :main
                                                          :source :github
                                                          :repo :test/repo
                                                          :host :github.com
                                                          :number 43
                                                          :title "Odd directory"})
                                (core.open core.workspaces.odd)
                                (vim.fn.getcwd)))
                            odd))
              "The task tab's directory must be the worktree's literal path"))
    (assert (and (not (vim.uv.fs_stat (.. H.repo :/PWNED)))
                 (not (vim.uv.fs_stat (.. H.temp :/PWNED))))
            "A backtick file name must not run a shell command")

    ;; #4
    (H.lua (fn []
             (let [core (require :taskbay.core)
                   ws core.workspaces.regression
                   buf (vim.api.nvim_create_buf false true)]
               (set _G.ws ws)
               (core.open ws)
               (vim.api.nvim_buf_call buf #(set _G.agent_job
                                                (vim.fn.jobstart [:sleep :30] {:term true})))
               (set _G.agent_buf buf)
               (tset core.jobs ws.id {: buf :channel _G.agent_job :activity :idle})
               (core.show ws)
               (vim.cmd.stopinsert)
               nil)))
    (H.layout :agent_only)
    (H.diff 42 :README.md)
    (H.wait_for "README.md must open" #(= $ (vim.api.nvim_buf_get_name 0))
                5000 (.. H.repo :/README.md))
    (assert (H.lua #(= 1 (length (vim.fn.win_findbuf _G.agent_buf))))
            "The agent terminal must still be shown")
    (H.invariants)
    (H.lua (fn []
             (vim.fn.jobstop _G.agent_job)
             (tset (require :taskbay.core) :jobs _G.ws.id nil)))))
