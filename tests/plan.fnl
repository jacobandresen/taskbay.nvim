;; :TaskbayPlan with the real wei core: every key's change reaches the tasks' files.
;; Run: make test T=plan
(local T ((require :lib) {:name :plan}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local plan (require :taskbay.plan))
(local ui (require :taskbay.ui))
((. (require :taskbay) :setup) {})
(local repository (T.create_repository :repo))
(vim.cmd.cd (vim.fn.fnameescape repository.root))
(local repo (T.await #(core.repository repository.root :local)))

(fn create [title ?meta]
  (let [task (tasks.create repo title)]
    (when ?meta (tasks.set_meta task ?meta))
    task))
(fn meta [task] (tasks.get_meta task))
(fn said [] (table.concat T.messages "\n"))
(fn wait-for [label condition]
  (assert (vim.wait 5000 condition 10) (.. label "\n" (said) "\n" (vim.inspect (T.lines)))))
(fn plan? [] (= "taskbay://plan" (vim.api.nvim_buf_get_name 0)))
(fn T.lines [] (vim.api.nvim_buf_get_lines 0 0 -1 false))
(fn shows? [text] (T.has (table.concat (T.lines) "\n") text))
(fn open [...]
  (set T.messages [])
  (plan.open ...)
  (wait-for "The plan must open" plan?))

(fn changed [] ; announced once Neovim gets to it
  (core.changed)
  (T.sleep 10))

(fn press [...]
  (set T.messages [])
  (each [_ key (ipairs [...])]
    ((. (vim.fn.maparg key :n false true) :callback)))
  (T.sleep 20))

(fn swap [line old new] (pick-values 1 (line:gsub (vim.pesc old) new)))

;; Writes text over the lines wei's E gives.
(fn edit [change]
  (press :E)
  (let [buf (vim.api.nvim_get_current_buf)
        lines (T.lines)]
    (assert (and (T.has (vim.api.nvim_buf_get_name buf) "taskbay://plan/edit/") (not (. vim.bo buf :modified))))
    (vim.api.nvim_buf_set_lines buf 0 -1 false (change lines))
    (vim.cmd.write)
    (wait-for "Writing must close the edit window" plan?)
    (T.sleep 50)))

(fn states []
  (let [ns (vim.api.nvim_create_namespace :taskbay_plan)]
    (vim.tbl_map #(vim.trim (. $ 4 :virt_text 1 1))
                 (vim.api.nvim_buf_get_extmarks 0 ns 0 -1 {:details true}))))

;; The highlight of the first piece of a line with this text.
(fn colour [text]
  (let [ns (vim.api.nvim_create_namespace :taskbay_picker)]
    (accumulate [found nil _ [_ row col {: end_col : hl_group}]
                 (ipairs (vim.api.nvim_buf_get_extmarks 0 ns 0 -1 {:details true})) &until found]
      (when (T.has (. (vim.api.nvim_buf_get_text 0 row col row end_col {}) 1) text) hl_group))))

(T.case "without open tasks there is nothing to plan"
  (fn []
    (plan.open)
    (wait-for "It must say so" #(T.has (said) "No open tasks to plan"))
    (plan.open "v9 beta")
    (wait-for "It must name the milestone" #(T.has (said) "No open tasks in milestone v9 beta"))))

(local foundation (create "Foundation task"))
(local storage (create "Storage task"))
(local interface (create "UI task"))
(local hostile (create "x Fix #3 (A) +plus @home #gui 2024-06-20 _1"
                       {:labels [:bug] :custom 1 ;; no such task, and itself
                        :relations [{:kind :blocks :target "#99"} {:kind :blocks :target "#4"}]}))

(T.case "one line per open task; words wei would read as something else are quoted"
  (fn []
    (vim.cmd :TaskbayPlan)
    (wait-for "The command opens the plan" plan?)
    (assert (= 4 (length (T.lines))))
    (assert (and (shows? "0   Foundation task") (not (T.has (. (T.lines) 1) "_1"))) (vim.inspect (T.lines)))
    (assert (shows? "\"x\" Fix \"#3\" \"(A)\" \"+plus\" @home #gui \"2024-06-20\" \"_1\"")
            (vim.inspect (T.lines)))
    (assert (vim.deep_equal ["#1 ready" "#2 ready" "#3 ready" "#4 ready"] (states)))
    (assert (and (= :Special (colour "#gui")) (= nil (colour :Foundation))))
    (assert (not (vim.uv.fs_stat (.. repository.root "/.tasks/001.json")))
            "Opening the plan writes nothing")))

(T.case "V sets priority labels and estimates, on the selected or the cursor line"
  (fn []
    (press :0 :1 :V :A)
    (assert (and (vim.deep_equal [:P1] (. (meta foundation) :labels))
                 (vim.deep_equal [:P1] (. (meta storage) :labels)))
            (vim.inspect (meta foundation)))
    (press :0 :1 :3 :V :B)
    (assert (vim.deep_equal [:bug :P2] (. (meta hostile) :labels)) "Other labels stay")
    (assert (= 1 (. (meta hostile) :custom)) "Other metadata stays")
    (press :V :3)
    (assert (= 3 (. (meta hostile) :plan :estimate)))
    (press :V :<Space>)
    (assert (and (vim.deep_equal [:bug] (. (meta hostile) :labels))
                 (= nil (. (meta hostile) :plan)))
            "Space clears both")
    (press :V :E)
    (assert (T.has (said) "Priorities are (A), (B) and (C)"))
    (assert (vim.deep_equal [:bug] (. (meta hostile) :labels)))
    (assert (not (shows? "(E)")) "A refused change leaves the line")))

(T.case "a mode's question shows in the winbar; Escape cancels it or clears selection"
  (fn []
    (press :O)
    (assert (T.has vim.wo.winbar "press target line") vim.wo.winbar)
    (press :<Esc>)
    (assert (and (T.has vim.wo.winbar "O order") (T.has (said) :cancelled)))
    (press :V)
    (assert (and (T.has vim.wo.winbar "A-C priority") (not (T.has vim.wo.winbar "A-F"))) vim.wo.winbar)
    (press :<Esc> :S)
    (assert (and (T.has vim.wo.winbar "p priority, e estimate") (not (T.has vim.wo.winbar "importance")))
            vim.wo.winbar)
    (press :<Esc> :0 :1)
    (assert (= 3 (length (vim.tbl_filter #(T.has $ "●") (T.lines)))))
    (press :<Esc>)
    (assert (= 0 (length (vim.tbl_filter #(T.has $ "●") (T.lines)))) "Esc clears selection")
    (press :3))) ; restore line 3 selection for the next case

(T.case "order is kept in plan.rank; U and R follow"
  (fn []
    (fn ranks [] (vim.tbl_map #(?. (meta $) :plan :rank) [foundation storage interface hostile]))
    (press :3 :<Home> :<S-Down>) ; line 3 was selected: 3 deselects it
    (assert (vim.deep_equal [2 1 3 4] (ranks)) (vim.inspect (ranks)))
    (press :U)
    (assert (vim.deep_equal [1 2 3 4] (ranks)) (vim.inspect (ranks)))
    (press :R)
    (assert (vim.deep_equal [2 1 3 4] (ranks)) (vim.inspect (ranks)))
    (press :Q)
    (assert (not (plan?)) "Q closes the plan")
    (open)
    (assert (= "" (said)) "Nothing to warn about")
    (assert (T.has (. (T.lines) 1) "Storage task") "The order lasts")
    (press :U)
    (assert (T.has (said) "nothing to undo"))))

(T.case "an edit closed right after :write is applied"
  (fn []
    (press :E)
    (vim.api.nvim_buf_set_lines 0 0 -1 false (T.lines)) ; modified, though the same
    (vim.cmd "silent write | close")
    (assert (plan?))
    (T.sleep 50)))

(T.case "E links tasks and gives milestones; G selects the prerequisites"
  (fn []
    (vim.api.nvim_win_set_cursor 0 [3 0])
    (edit (fn [[line]] [(swap line " _3" " +v0.3 #1 #2 _3")]))
    (let [{: milestone : relations} (meta interface)]
      (assert (= :v0.3 milestone))
      (assert (vim.deep_equal [{:kind :blocked_by :target :repo/1-foundation-task}
                               {:kind :blocked_by :target :repo/2-storage-task}]
                              relations)
              (vim.inspect relations)))
    (assert (vim.deep_equal ["#3 blocked by #1, #2"] (vim.list_slice (states) 3 3)) (vim.inspect (states)))
    (press :G)
    (assert (T.has (said) "selected 2 lines"))
    (assert (= 2 (length (vim.tbl_filter #(T.has $ "●") (T.lines)))))
    (press :0 :1)
    (vim.api.nvim_win_set_cursor 0 [3 0])
    (edit (fn [[line]] [(swap line " #1" "")]))
    (assert (vim.deep_equal [{:kind :blocked_by :target :repo/2-storage-task}]
                            (. (meta interface) :relations)))))

(T.case "what a line cannot say is refused and taken back"
  (fn []
    (fn refused [change why]
      (vim.api.nvim_win_set_cursor 0 [3 0])
      (let [before (T.lines)
            stored (meta interface)]
        (edit change)
        (assert (T.has (said) why) (.. why " expected:\n" (said)))
        (assert (vim.deep_equal before (T.lines)) (vim.inspect (T.lines)))
        (assert (vim.deep_equal stored (meta interface)))))
    (refused (fn [[line]] [(swap line "UI" "Other")]) "Edit a task's title in its text")
    (refused (fn [[line]] [(swap line "+v0.3" "+a +b")]) "can have one milestone")
    (refused (fn [[line]] [(.. "(A) (B) " line)]) "can have one priority")
    (refused (fn [[line]] [(swap line " #2" " #2 #z")]) "refers to task #35, which is missing")
    (refused (fn [[line]] [(swap line " #2" " #2 #3")]) "would block each other")
    (refused (fn [[line]] [line line]) "is there twice")
    (refused (fn [[line]] [(swap line "_3" "_9")]) "is not a task in this plan")
    (refused #["other #1"] "has no line left")
    (refused (fn [[line]] [line "+v1"]) "needs a title")
    (vim.api.nvim_win_set_cursor 0 [1 0])
    (edit (fn [[line]] [(swap line " _2" " #3 _2")]))
    (assert (T.has (said) "#2 and #3 would block each other") (said))
    (press :E :q)
    (T.sleep 50)
    (assert (and (plan?) (T.has (said) :cancelled)) "q leaves the lines alone")
    (assert (not (T.has (vim.fn.execute "ls!") "plan/edit")) "and no buffer")))

(T.case "A writes a new task, which gets its id; milestones may have spaces"
  (fn []
    (tasks.set_meta foundation (vim.tbl_extend :force (meta foundation) {:milestone "big one"}))
    (vim.cmd.new)
    (vim.cmd.wincmd :p)
    (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
    (assert (shows? "+big_one") "Changes made elsewhere show on return")
    (vim.cmd.only)
    (let [restore (T.stub core :input #"(B) (2) Integration tests +big_one #1")]
      (press :A)
      (restore))
    (wait-for "The new line shows its task number" #(vim.tbl_contains (states) "#5 blocked by #1"))
    (let [task (T.await #(tasks.get (tasks.local_target repo 5)))]
      (assert (= "Integration tests" task.title))
      (assert (and (vim.deep_equal [:P2] task.meta.labels) (= 2 task.meta.plan.estimate)
                   (= "big one" task.meta.milestone)
                   (= :repo/1-foundation-task (. task.meta.relations 1 :target)))
              (vim.inspect task.meta)))))

(T.case "A without a line writes nothing; a task whose agent runs shows what it does"
  (fn []
    (let [before (T.lines)
          files (length (vim.fn.glob (.. repository.root "/.tasks/*") true true))]
      (each [_ line (ipairs [false ""])]
        (let [restore (T.stub core :input #(or line nil))]
          (press :A)
          (restore)))
      (assert (and (vim.deep_equal before (T.lines)) (not (T.has (said) "stack"))) (said))
      (assert (= files (length (vim.fn.glob (.. repository.root "/.tasks/*") true true)))))
    (let [workspace (T.await #(core.prepare repo interface :main true))]
      (T.job workspace)
      (changed)
      (assert (= "#3 idle" (. (states) 3)) "Not what blocks it")
      (tset core.jobs workspace.id nil)
      (tset core.workspaces workspace.id nil)
      (changed))))

(fn add [line]
  (let [restore (T.stub core :input #line)
        before (length (T.lines))]
    (press :A)
    (restore)
    (wait-for "The new task must show" #(< before (length (T.lines))))
    (let [items (tasks.list repo nil math.huge)] (. items (length items)))))

(T.case "a new task keeps every word of its title; repeated references are one relation"
  (fn []
    (each [_ [line title] (ipairs [["see http://x.y/z at 12:30 on 2026-02-03 now" "see http://x.y/z at 12:30 on 2026-02-03 now"]
                                   ["Fix \"#3\" and \"(A)\" #1 #1" "Fix #3 and (A)"]])]
      (let [task (add line)]
        (assert (= title task.title) task.title)
        (assert (>= 1 (length (or task.meta.relations []))) (vim.inspect task.meta))
        (tasks.delete task)
        (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})))))

(T.case "typing a finished prerequisite again keeps the one relation"
  (fn []
    (let [task (add "Later #2")]
      (tasks.set_meta storage (vim.tbl_extend :force (meta storage) {:state :closed}))
      (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
      (press :<End>)
      (edit (fn [[line]] [(.. line " #2")]))
      (assert (= 1 (length (. (meta task) :relations))) (vim.inspect (meta task)))
      (tasks.set_meta storage (vim.tbl_extend :force (meta storage) {:state :open}))
      (tasks.delete task)
      (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0}))))

(T.case "Q brings back what the plan's windows showed; the plan's options stay with it"
  (fn []
    (press :Q)
    (vim.cmd.only)
    (vim.cmd.edit (vim.fn.fnameescape (.. repository.root :/file.txt)))
    (vim.cmd.vsplit)
    (set vim.wo.wrap true)
    (open)
    (assert (and vim.wo.cursorline (not vim.wo.wrap)))
    (vim.cmd.tabnew)
    (open)
    (assert (= 2 (length (vim.api.nvim_list_tabpages))) "Opening it in another tab closes no window")
    (press :Q)
    (assert (= 2 (length (vim.api.nvim_list_tabpages))))
    (vim.cmd.tabclose)
    (assert (= 2 (length (vim.api.nvim_list_wins))))
    (open)
    (press :Q)
    (assert (= 2 (length (vim.api.nvim_list_wins))))
    (assert (T.has (vim.api.nvim_buf_get_name 0) :file.txt) (vim.api.nvim_buf_get_name 0))
    (assert (and vim.wo.wrap (not vim.wo.cursorline)))
    (vim.cmd.only)
    (open)))

(T.case "tasks changed elsewhere are shown instead of overwritten"
  (fn []
    (fn change [milestone] (tasks.set_meta storage (vim.tbl_extend :force (meta storage) {: milestone})))
    (change :elsewhere)
    (press :V :C)
    (assert (T.has (said) "were changed elsewhere") (said))
    (assert (and (shows? "+elsewhere") (not (shows? "(C)"))) (vim.inspect (T.lines)))
    (press :V :C)
    (assert (and (shows? "(C)") (= :elsewhere (. (meta storage) :milestone))) "Again, it is written")
    (press :V :<Space>)
    ;; While A asks for a line.
    (let [restore (T.stub core :input (fn []
                                        (change :later)
                                        (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
                                        "Lost line"))]
      (press :A)
      (restore))
    (assert (and (T.has (said) "were changed elsewhere") (shows? "+later")) (said))
    (tasks.set_meta storage (doto (meta storage) (tset :milestone nil)))
    (press :Q)
    (open)
    (press :V)
    (tasks.set_meta storage (vim.tbl_extend :force (meta storage) {:labels [:P1]}))
    (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
    (assert (T.has vim.wo.winbar "O order") "Fresh lines leave no question behind")
    (tasks.set_meta storage (doto (meta storage) (tset :labels nil)))
    (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})))

(T.case "a task reopened with U gets its place back"
  (fn []
    (let [before (T.lines)]
      (press :1 :1 :<Home>)
      (T.choose [{:match "Close task" :answer "Close task"}])
      (press :D :<End> :<S-Up> :<S-Up> :U :U :U)
      (assert (vim.deep_equal before (T.lines)) (vim.inspect (T.lines)))
      (press :Q)
      (open)
      (assert (vim.deep_equal before (T.lines)) (vim.inspect (T.lines))))))

(T.case "D closes tasks once confirmed; U opens them again"
  (fn []
    (vim.api.nvim_win_set_cursor 0 [2 0])
    (T.choose [{:match "Close task #1?" :answer :Cancel}])
    (press :D)
    (assert (and (not= :closed (. (meta foundation) :state)) (= "#1 ready" (. (states) 2))))
    (assert (not (T.has (said) "marked")) "Nothing was marked done")
    (T.choose [{:match "Foundation task" :answer "Close task"}])
    (press :D)
    (wait-for "The task must be closed" #(= :closed (. (meta foundation) :state)))
    (assert (= "#1 closed" (. (states) 2)) (vim.inspect (states)))
    (assert (T.has (said) "marked") "wei's message follows a change that stands")
    (assert (= :Comment (colour :Foundation)))
    (assert (= "#5 ready" (. (states) 5)) "A closed prerequisite blocks no longer")
    (press :<Home> :<S-Down>)
    (press :U :U)
    (assert (= :open (. (meta foundation) :state)))
    (vim.api.nvim_win_set_cursor 0 [2 0])
    (T.choose [{:match "Close task" :answer "Close task"} {:match "Close task" :answer :Cancel}
               {:match "Close task" :answer "Close task"}])
    (press :D)
    (wait-for "It must close again" #(= :closed (. (meta foundation) :state)))
    (edit (fn [[line]] [(pick-values 1 (line:gsub "^x [%d%s-]*%(%u%)" "(C)"))]))
    (assert (= :open (. (meta foundation) :state)) (said))
    (press :U)
    (assert (T.has (. (T.lines) 2) "(C)") (vim.inspect (T.lines)))
    (assert (and (= :open (. (meta foundation) :state)) (= "#1 ready" (. (states) 2)))
            "An undo that would close it can be cancelled")
    (press :D :Q)
    (open)
    (assert (not (shows? "Foundation")) "Closed tasks leave the plan")))

(T.case "a line written as done makes a finished task, without asking"
  (fn []
    (edit (fn [[line]] [line "x Done already"]))
    (let [[task] (vim.tbl_filter #(= "Done already" $.title) (tasks.list repo))]
      (assert (= :closed (. (meta task) :state)) (said))
      (tasks.delete task))
    (press :Q)
    (open)))

(T.case "a file opens in the plan's window"
  (fn []
    (let [plan-window (vim.api.nvim_get_current_win)]
      (vim.cmd.new)
      (vim.cmd "close | copen")
      (core.code_window)
      (assert (= plan-window (vim.api.nvim_get_current_win)))
      (vim.cmd.cclose))))

(T.case "the plan waits while its lines are edited"
  (fn []
    (let [buf (vim.api.nvim_get_current_buf)
          before (T.lines)
          back #(vim.api.nvim_exec_autocmds :BufEnter {:buffer buf})]
      (press :E)
      (let [task (create "Written meanwhile")]
        (back)
        (assert (vim.deep_equal before (vim.api.nvim_buf_get_lines buf 0 -1 false)))
        (press :q)
        (T.sleep 50)
        (tasks.delete task))
      (back)
      (assert (vim.deep_equal before (T.lines)) (vim.inspect (T.lines))))))

(T.case "a change that cannot be saved is reported and taken back"
  (fn []
    (let [before (T.lines)
          restore (T.stub tasks :set_meta #(error "disk full" 0))]
      (press :V :C)
      (restore)
      (assert (and (T.has (said) "disk full") (vim.deep_equal before (T.lines))) (vim.inspect (T.lines))))))

(T.case "B toggles prerequisites by line key; M sets or clears milestones; Enter opens the task"
  (fn []
    ;; B: cancel, invalid key, missing line, self-block, cycle refusal, toggle on/off, undo, non-contiguous multi-select.
    (vim.api.nvim_win_set_cursor 0 [2 0]) ; UI task (#3)
    (press :B)
    (assert (T.has vim.wo.winbar "blocked by: press target line") vim.wo.winbar)
    (press :Z)
    (assert (T.has vim.wo.winbar "press a line key or Esc") vim.wo.winbar)
    (press :z)
    (assert (T.has vim.wo.winbar "no line z") vim.wo.winbar)
    (press :1)
    (assert (T.has vim.wo.winbar "cannot block itself") vim.wo.winbar)
    (press :<Esc>)
    (assert (T.has (said) :cancelled))
    ;; Toggle #3 blocked by line 2 (hostile #4), then off, then undo back on, then off.
    (press :B :2)
    (assert (T.has (said) "blocked by #4") (said))
    (assert (vim.tbl_contains (vim.tbl_map #$.number (plan.blockers interface (tasks.list repo nil math.huge))) 4))
    (press :B :2)
    (assert (T.has (said) "unblocked from #4") (said))
    (assert (not (vim.tbl_contains (vim.tbl_map #$.number (plan.blockers interface (tasks.list repo nil math.huge))) 4)))
    (press :U)
    (assert (vim.tbl_contains (vim.tbl_map #$.number (plan.blockers interface (tasks.list repo nil math.huge))) 4))
    (press :U)
    ;; Cycle via B: #3 is blocked by #2, so blocking #2 (line 0) by #3 (line 1) is refused.
    (vim.api.nvim_win_set_cursor 0 [1 0])
    (press :B :1)
    (assert (T.has (said) "would block each other") (said))
    ;; Non-contiguous multi-select: select lines 0 (#2) and 2 (#4), block both by line 3 (#5), then undo.
    (let [before-order (vim.tbl_map #($:sub 1 3) (T.lines))]
      (press :0 :2 :B :3)
      (assert (T.has (said) "blocked by #5") (said))
      (assert (vim.deep_equal before-order (vim.tbl_map #($:sub 1 3) (T.lines))))
      (assert (= "#2 blocked by #5" (. (states) 1)) (vim.inspect (states)))
      (assert (= "#4 blocked by #5" (. (states) 3)) (vim.inspect (states)))
      (press :U)
      (assert (= "#2 ready" (. (states) 1)))
      (press :<Esc>))
    ;; M: pick existing, new, clear, cancel, and changed-elsewhere.
    (vim.api.nvim_win_set_cursor 0 [1 0]) ; Storage task (#2)
    (T.choose [{:match :Milestone :answer "big one"}])
    (press :M)
    (assert (= "big one" (. (meta storage) :milestone)) (said))
    (T.choose [{:match :Milestone :answer "New milestone..."}])
    (let [restore (T.stub core :input #"v0.4")]
      (press :M)
      (restore))
    (assert (= :v0.4 (. (meta storage) :milestone)) (said))
    (T.choose [{:match :Milestone :answer "Clear milestone"}])
    (press :M)
    (assert (= nil (. (meta storage) :milestone)) (said))
    (T.choose [{:match :Milestone :answer nil}])
    (press :M)
    (let [restore (T.stub core :choose (fn []
                                         (tasks.set_meta storage (vim.tbl_extend :force (meta storage) {:milestone :other}))
                                         (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
                                         :v0.3))]
      (press :M)
      (restore))
    (assert (T.has (said) "were changed elsewhere") (said))
    (tasks.set_meta storage (doto (meta storage) (tset :milestone nil)))
    (vim.api.nvim_exec_autocmds :BufEnter {:buffer 0})
    ;; Tab completion for :TaskbayPlan and :TaskbaySync.
    (assert (vim.deep_equal ["big one" :v0.3] (plan.milestones)))
    (assert (vim.deep_equal [:v0.3] (plan.milestones :v)))
    (assert (vim.deep_equal [:v0.3] (vim.fn.getcompletion "TaskbayPlan v" :cmdline)))
    (assert (vim.deep_equal [:open] (vim.fn.getcompletion "TaskbaySync o" :cmdline)))
    ;; L launches ready selected tasks, warns on blocked, opens already-started, reports when none ready.
    (var launched [])
    (let [restore (T.stub ui :launch #(table.insert launched $2.number))]
      (vim.api.nvim_win_set_cursor 0 [2 0]) ; UI task (#3), blocked by #2
      (press :L)
      (assert (and (T.has (said) "Blocked: #3") (= 0 (length launched))) (said))
      (vim.api.nvim_win_set_cursor 0 [1 0]) ; Storage task (#2), ready
      (press :L)
      (assert (vim.deep_equal [2] launched) (vim.inspect launched))
      ;; Multi-select ready (#2) + blocked (#3): warns on #3 and launches #2.
      (set launched [])
      (press :0 :1 :L)
      (assert (and (T.has (said) "Blocked: #3") (vim.deep_equal [2] launched)) (said))
      (press :<Esc>)
      ;; Already-started task: single L opens/shows its workspace; multi-select with only started says none ready.
      (let [workspace (T.await #(core.prepare repo storage :main true))
            shown []
            restore-show (T.stub core :show #(table.insert shown $.number))
            restore-open (T.stub core :open #(table.insert shown $.number))]
        (vim.api.nvim_win_set_cursor 0 [1 0])
        (press :L)
        (assert (vim.deep_equal [2] shown) "Single L opens an existing workspace")
        (T.job workspace)
        (press :L)
        (assert (vim.deep_equal [2 2] shown) "Single L shows a live agent")
        (set launched [])
        (press :0)
        (vim.api.nvim_win_set_cursor 0 [1 0])
        (let [ws4 (T.await #(core.prepare repo hostile :main true))]
          (press :2 :L)
          (assert (T.has (said) "No unstarted ready task selected") (said))
          (tset core.workspaces ws4.id nil))
        (press :<Esc>)
        (tset core.jobs workspace.id nil)
        (tset core.workspaces workspace.id nil)
        (restore-show)
        (restore-open))
      (restore))
    ;; Enter opens the cursor task's text; returning reloads any title edit.
    (vim.api.nvim_win_set_cursor 0 [1 0])
    (press :<CR>)
    (assert (T.has (vim.api.nvim_buf_get_name 0) "002-storage-task.md") (vim.api.nvim_buf_get_name 0))
    (vim.cmd "buffer #")
    (wait-for "Back in the plan" plan?)))

(T.case "keys without a use here explain; ? lists the others; P yanks or calls back"
  (fn []
    (press :T)
    (assert (T.has (said) "A line's id is its task's number"))
    (press :W)
    (assert (T.has (said) "no importance"))
    (press :q)
    (assert (T.has (said) "no line q (Q closes)") (said))
    (press :j)
    (assert (T.has (said) "no line j (Up/Down moves)") (said))
    (press "?")
    (assert (and (shows? "undo last change") (shows? "open the cursor task")
                 (shows? "toggle a prerequisite") (shows? "set or clear milestone")
                 (shows? "A-C") (not (shows? "A-F"))
                 (not (shows? "$VISUAL")) (not (shows? "next free ids")))
            (vim.inspect (T.lines)))
    (vim.cmd.close)
    (press :P)
    (assert (and (T.has (said) "Yanked 4 lines") (not (plan?))) (said))
    (assert (T.has (vim.fn.getreg "\"") "Storage task _2"))
    (var printed nil)
    ((. (require :taskbay) :plan) "big one" #(set printed $))
    (wait-for "A milestone's plan" plan?)
    (assert (= 1 (length (T.lines))) (vim.inspect (T.lines)))
    (assert (not (shows? "_5")) "Ids start hidden")
    (press :C)
    (assert (shows? "_5") "C shows the ids")
    (press :C)
    (assert (not (shows? "_5")) "C hides the ids again")
    (press :P)
    (assert (= "(B) (2) Integration tests +big_one _5" printed) printed)))

(T.case "F searches for what was typed, as it was typed"
  (fn []
    (open)
    (each [query found (pairs {:storage "selected 1 line" "12:30" "no lines match 12:30"})]
      (let [restore (T.stub core :input #query)]
        (press :F)
        (restore)
        (assert (T.has (said) found) (said))))
    (press :Q)))

(T.case "an error while writing is reported and the lines show the tasks again"
  (fn []
    (open)
    (let [restore (T.stub tasks :set_meta #(error "disk full"))]
      (press :V :C)
      (restore))
    (assert (T.has (said) "disk full") (said))
    (assert (not (shows? "(C)")))
    (press :Q)))

(T.case "the panel marks tasks blocked or ready; starting a blocked one only warns"
  (fn []
    (ui.dashboard)
    (fn row [text]
      (accumulate [found nil index line (ipairs (T.lines)) &until found] (when (T.has line text) index)))
    (wait-for "The panel lists tasks" #(row "UI task"))
    (assert (T.has (. (T.lines) (row "UI task")) :blocked) (vim.inspect (T.lines)))
    (assert (T.has (. (T.lines) (row "UI task")) "+v0.3") (vim.inspect (T.lines)))
    (assert (T.has (. (T.lines) (row "Integration tests")) :ready))
    (assert (T.has (. (T.lines) (row "Integration tests")) :P2) (vim.inspect (T.lines)))
    ;; Panel orders pending tasks by plan.rank: Storage (#2, rank 1) precedes UI (#3, rank 3).
    (assert (< (row "Storage task") (row "UI task")) (vim.inspect (T.lines)))
    ;; Panel filter (/): narrows rows, shows empty message on miss, Esc clears filter before closing.
    (let [restore (T.stub core :input #"+big one")]
      (press "/")
      (restore))
    (assert (and (row "Integration tests") (not (row "UI task"))) (vim.inspect (T.lines)))
    (let [restore (T.stub core :input #"no-such-task")]
      (press "/")
      (restore))
    (assert (shows? "No tasks match \"no-such-task\"") (vim.inspect (T.lines)))
    (press :<Esc>)
    (assert (and (= :taskbay vim.bo.filetype) (row "UI task")) "First Esc clears the filter")
    (vim.api.nvim_win_set_cursor 0 [(row "UI task") 0])
    (vim.api.nvim_exec_autocmds :CursorMoved {:buffer 0})
    (assert (T.has (vim.inspect (. (vim.api.nvim_win_get_config 0) :footer)) "Blocked by #2"))
    (each [_ key (ipairs [:<CR> :p])]
      (press key)
      (assert (T.has (said) "is blocked by #2") (said))
      (assert (= :taskbay vim.bo.filetype) "The panel stays open"))
    (assert (= nil (next core.workspaces)) "Nothing starts")
    (press :P)
    (wait-for "P opens the plan" plan?)))

(T.case "a relation names a task by its number, name, identity or the issue it was imported from"
  (fn []
    (press :Q)
    (let [before (meta storage)
          origin "github.com/a/b#9"]
      (tasks.set_meta storage (vim.tbl_extend :force before {: origin}))
      (each [_ target (ipairs [:2 "#2" :repo/2-storage-task :repo/task-2 (tasks.identity storage) origin])]
        (tasks.set_meta interface {:relations [{:kind :blocked_by : target}]})
        (let [items (tasks.list repo nil math.huge)
              [_ _ item] items]
          (assert (vim.deep_equal [2] (vim.tbl_map #$.number (plan.prerequisites item items))) target)))
      (tasks.set_meta interface {:relations [{:kind :blocked_by :target :main/2-storage-task}]})
      (let [[_ _ item &as items] (tasks.list repo nil math.huge)]
        (assert (= 0 (length (plan.prerequisites item items))) "Another repository's task"))
      (tasks.set_meta storage before))))

(T.case "a finished or running task counts as such; unknown and repeated relations do not block"
  (fn []
    (tasks.set_meta interface
                    {:relations [{:kind :blocked_by :target "#2"}
                                 {:kind :blocked_by :target :repo/task-2}
                                 {:kind :blocked_by :target (tasks.identity storage)}
                                 {:kind :blocked_by :target "github.com/a/b#7"}
                                 {:kind :relates :target "#5"}]})
    (let [workspace (T.await #(core.prepare repository storage :main true))]
      (open)
      (assert (vim.tbl_contains (states) "#3 blocked by #2") (vim.inspect (states)))
      (assert (vim.tbl_contains (states) "#2 prepared"))
      (set workspace.finished true)
      (assert (vim.deep_equal [3] (vim.tbl_map #$.number (plan.unblocked workspace))))
      (assert (vim.deep_equal [] (plan.unblocked {:source :github :number 2})))
      (changed)
      (assert (not (vim.tbl_contains (states) "#3 blocked by #2")) (vim.inspect (states)))
      (press :Q)
      ;; Stacked launch: when a task's single blocker is "in review", Enter/p offers to stack on its branch.
      (set workspace.finished nil)
      (set workspace.pr {:number 7 :url "https://github.com/o/r/pull/7" :state :open})
      (ui.dashboard)
      (wait-for "Panel lists UI task" #(T.has (table.concat (T.lines) "\n") "UI task"))
      (let [ui-row (accumulate [found nil index line (ipairs (T.lines)) &until found]
                     (when (T.has line "UI task") index))
            launched []
            restore-launch (T.stub ui :launch (fn [_ item ref] (table.insert launched [item.number ref])))
            restore-choose (T.stub core :choose #(.. "Stack on " workspace.branch))]
        (vim.api.nvim_win_set_cursor 0 [ui-row 0])
        (press :p)
        (wait-for "Stacked launch runs" #(= 1 (length launched)))
        (assert (vim.deep_equal [[3 workspace.branch]] launched) (vim.inspect launched))
        (restore-choose)
        (restore-launch))
      (set workspace.pr nil)
      (set workspace.finished true)
      (open)
      (assert (not (shows? "Storage task")) "Finished tasks leave the plan"))
    (press :Q)))

(T.case "blocks on one task is blocked-by on the other; a prepared task waits too, a stopped one resumes"
  (fn []
    (let [base (create "Base work" {:relations [{:kind :blocks :target "#900"} {:kind :relates :target "#1"}]})
          later (create "Later work" {:milestone :pair})
          relations [{:kind :blocks :target (.. "#" later.number)} {:kind :relates :target "#1"}]]
      (tasks.set_meta base {: relations :milestone :pair})
      (open :pair)
      (assert (vim.tbl_contains (states) (.. "#" later.number " blocked by #" base.number)) (vim.inspect (states)))
      ;; Dropping the reference removes it where it is stored; typed again, it is the task's own.
      (vim.api.nvim_win_set_cursor 0 [2 0])
      (edit (fn [[line]] [(pick-values 1 (line:gsub " #%w+" ""))]))
      (assert (vim.deep_equal [{:kind :relates :target "#1"}] (. (meta base) :relations)) (vim.inspect (meta base)))
      (assert (not (vim.tbl_contains (states) (.. "#" later.number " blocked by #" base.number))))
      (press :U)
      (assert (= :blocked_by (. (meta later) :relations 1 :kind)) (vim.inspect (meta later)))
      (tasks.set_meta later {:milestone :pair})
      (tasks.set_meta base {: relations :milestone :pair})
      (press :Q)
      (let [workspace (T.await #(core.prepare repository later :main))
            started []
            restore (T.stub core :start #(table.insert started $.number))]
        (assert (T.has (plan.context workspace) (.. "#" base.number " Base work (NOT finished): ")))
        (assert (= nil (plan.context {:source :github :number later.number})))
        (assert (= nil (plan.context (vim.tbl_extend :force workspace {:number base.number}))))
        (assert (vim.deep_equal [] (plan.blockers {:source :github :number later.number}
                                                  (tasks.list repo nil math.huge))))
        (open :pair)
        (assert (vim.tbl_contains (states) (.. "#" later.number " blocked by #" base.number)) (vim.inspect (states)))
        (press :Q)
        (fn select []
          (ui.dashboard workspace.id)
          (wait-for "The panel shows the task" #(T.has (vim.api.nvim_get_current_line) "Later work")))
        (select)
        (wait-for "The prepared task shows as blocked" #(T.has (vim.api.nvim_get_current_line) :blocked))
        (assert (T.has (vim.inspect (. (vim.api.nvim_win_get_config 0) :footer)) "Enter open"))
        (press :p)
        (assert (and (T.has (said) (.. "is blocked by #" base.number)) (= 0 (length started))) (said))
        (set workspace.started true)
        (changed)
        (assert (T.has (vim.api.nvim_get_current_line) :stopped) (vim.api.nvim_get_current_line))
        (press :p)
        (wait-for "A stopped task resumes" #(= 1 (length started)))
        (set workspace.started nil)
        (tasks.set_meta base {: relations :state :closed})
        (assert (T.has (plan.context workspace) "(finished)"))
        (select)
        (press :<CR>)
        (wait-for "Enter opens a prepared task" #(= workspace (core.current)))
        (vim.cmd.tabclose)
        (restore)
        (T.await #(core.delete workspace))
        (tasks.delete base)))))

(T.case "U brings back a circle that the tasks already had"
  (fn []
    (let [one (create "Ring one" {:milestone :circle})
          two (create "Ring two" {:milestone :circle :relations [{:kind :blocked_by :target (.. "#" one.number)}]})]
      (tasks.set_meta one {:milestone :circle :relations [{:kind :blocked_by :target (.. "#" two.number)}]})
      (open :circle)
      (let [before (T.lines)]
        (edit (fn [[line]] [(pick-values 1 (line:gsub " #%w+" ""))]))
        (assert (not (vim.deep_equal before (T.lines))))
        (press :U)
        (assert (vim.deep_equal before (T.lines)) (said)))
      (press :Q)
      (tasks.delete one)
      (tasks.delete two))))

(T.case "a circle made by two lines at once is refused"
  (fn []
    (let [one (create "Loop one" {:milestone :loop})
          two (create "Loop two" {:milestone :loop})]
      (vim.cmd.copen)
      (open :loop)
      (assert (= 1 (length (vim.tbl_filter #(= :quickfix (. vim.bo (vim.api.nvim_win_get_buf $) :buftype))
                                           (vim.api.nvim_list_wins))))
              "The plan opens in a window for files")
      (vim.cmd.cclose)
      (press :0 :1)
      (edit (fn [[a b]] [(.. a " #" two.number) (.. b " #" one.number)]))
      (assert (T.has (said) "would block each other") (said))
      (press :Q)
      (tasks.delete one)
      (tasks.delete two))))

(T.case "a circle through a task outside the milestone is refused too"
  (fn []
    (let [(first second) (values (create "Shown one" {:milestone :ring}) (create "Not shown"))]
      (tasks.set_meta second {:relations [{:kind :blocked_by :target (.. "#" first.number)}]})
      (open :ring)
      (edit (fn [[line]] [(.. line " #" second.number)]))
      (assert (T.has (said) "would block each other") (said))
      (press :Q))))

(T.case "files that are no tasks are named; a number wei has no id for is counted"
  (fn []
    (T.write (.. repository.root :/.tasks/900-broken.md) ["# No body"])
    (T.write (.. repository.root :/.tasks/2000-big.md) ["# Big number" "" ""])
    (open)
    (assert (and (T.has (said) "900-broken.md: Keep '# Title'") (not (T.has (said) :store.lua))) (said))
    (assert (and (T.has (said) "1 more open tasks are not shown") (not (shows? "Big number"))) (said))
    (press :Q)
    (each [_ name (ipairs [:900-broken.md :2000-big.md])]
      (vim.fn.delete (.. repository.root :/.tasks/ name)))))

(T.case "a plan holds 36 tasks; ids above 9 differ from the task's number"
  (fn []
    (for [index 1 40] (create (.. "Task " index)))
    (open)
    (assert (= 36 (length (T.lines))))
    (assert (T.has (said) "more open tasks are not shown") (said))
    (assert (vim.tbl_contains (states) "#10 ready") (vim.inspect (states)))
    (let [restore (T.stub core :input #"One more")]
      (press :A)
      (restore))
    (assert (T.has (said) "The plan is full") (said))))

(T.done "taskbay plan: order, priority, estimate, milestone, dependencies and closing")
