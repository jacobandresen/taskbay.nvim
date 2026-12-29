(local T ((require :lib) {:name :panel}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local ui (require :taskbay.ui))
(local editor (require :taskbay.editor))

;; #13: one malformed task file is reported and skipped; the other tasks stay listed.
(T.issue 13
  (fn []
    (each [_ layout (ipairs [:no_blank_line :orphan_sidecar])]
      (T.case layout
        (fn []
          (let [repository (T.create_repository layout)]
            (T.write_tasks repository layout)
            (let [(listed problems) (tasks.list repository)]
              (assert (and (= 1 (length listed)) (= :A (. listed 1 :title))) (vim.inspect listed))
              (assert (= 1 (select 2 (problems:gsub "\n" ""))) (vim.inspect problems)))))))

    (T.case "the panel shows the valid task and reports the broken one"
      (fn []
        (let [repository (T.create_repository :panel)]
          (T.write_tasks repository :no_blank_line)
          (T.root repository.root)
          (vim.cmd.edit (vim.fn.fnameescape (.. repository.root :/README.md)))
          ((. (require :taskbay.ui) :dashboard))
          (assert (vim.wait 3000 #(T.notified "Skipped malformed task files") 10)
                  (table.concat T.messages "\n"))
          (assert (T.notified :002-b.md) "The message must name the broken file")
          (assert (vim.wait 3000 #(: (T.text) :find "#1 A" 1 true) 10)
                  (.. "The panel must list the valid task: " (T.text)))
          (let [said (length T.messages)]
            (T.write (.. repository.root :/.tasks/002-b.md) ["# B" "" ""])
            (T.press :r)
            (assert (vim.wait 3000 #(T.has (T.text) "#2 B") 10) (T.text))
            (assert (= said (length T.messages)) (T.said)))
          (vim.cmd.close))))))

;; #15: a newly opened panel never shows the new tasks of the repository it was last opened in.
(T.issue 15
  (fn []
    (local a (T.create_repository :alpha))
    (local b (T.create_repository :beta))
    (var root a.root)
    (T.root #root)

    (fn alpha-shown? [] (: (T.text) :find "Alpha only" 1 true))

    (fn open-panel [repository]
      (set root repository.root)
      (vim.cmd.edit (vim.fn.fnameescape (.. root :/README.md)))
      (ui.dashboard))

    (T.case "switching repositories"
      (fn []
        (tasks.create a "Alpha only")
        (open-panel a)
        (assert (vim.wait 3000 alpha-shown? 10) (T.text))
        (vim.cmd.close)
        (open-panel b)
        (assert (not (alpha-shown?))
                (.. "The first draw shows the other repository's task:\n" (T.text)))
        (vim.wait 500)
        (assert (not (alpha-shown?))
                (.. "The reloaded panel shows the other repository's task:\n" (T.text)))
        (vim.cmd.close)))))

;; #69: the panel lists every local task; it used to stop at 200 and hide the newest.
(T.issue 69
  (fn []
    (local repository (T.open_repository))

    (fn first-line [] (or (. (vim.api.nvim_buf_get_lines 0 0 1 false) 1) ""))

    (T.case "201 tasks show as 201"
      (fn []
        (for [i 1 201] (tasks.create repository (.. "Task " i)))
        (ui.setup)
        (ui.dashboard)
        (assert (vim.wait 5000 #(not= nil (: (first-line) :find "201 tasks" 1 true)) 20)
                (.. "The panel must count all 201 tasks: " (first-line)))))))

;; #71: a panel reveal that cannot apply leaves the cursor where the user put it, and a task's tab
;; label switches to it even when its worktree no longer validates.
(T.issue 71
  (fn []
    (local repo (T.create_repository :alpha))
    (T.root repo.root)
    (ui.setup)

    (T.case "redraws keep the cursor while a reveal waits for its row"
      (fn []
        (tasks.create repo :One)
        (tasks.create repo :Two)
        (editor.open (tasks.create repo :Three))
        (vim.api.nvim_buf_set_lines 0 1 2 false ["not blank"]) ; a malformed header hides the task
        (vim.cmd "silent write")
        (ui.dashboard)
        (assert (vim.wait 3000 #(<= 5 (vim.api.nvim_buf_line_count 0)) 10))
        (vim.api.nvim_win_set_cursor 0 [5 0])
        (core.changed) ; any agent status update redraws
        (T.sleep 20)
        (assert (= 5 (. (vim.api.nvim_win_get_cursor 0) 1)) "The cursor must stay on the chosen row")
        (vim.cmd.close)))

    (T.case "a tab label click switches tabs despite a changed branch"
      (fn []
        (local {: number : task_file} (tasks.create repo "Tab click"))
        (local workspace
               (T.await #(core.prepare repo {: number :title "Tab click" : task_file} :HEAD true)))
        (local first (vim.api.nvim_get_current_tabpage))
        (core.open workspace)
        (local task-tab (vim.api.nvim_get_current_tabpage))
        (vim.api.nvim_set_current_tabpage first)
        (T.git workspace.path :checkout :-q :-b :experiment)
        (ui.tab_click (+ (vim.fn.index (vim.api.nvim_list_tabpages) task-tab) 1) 1 :l "    ")
        (assert (vim.wait 1500 #(= task-tab (vim.api.nvim_get_current_tabpage)) 10)
                (.. "The click must reach the task's tab: " (table.concat T.messages " | ")))))))

;; #78: the panel keeps the repository it was opened for, also from a task tab whose worktree is
;; gone; a reveal that could not apply does not outlive the panel; a redraw keeps the row under the
;; cursor on its page.
(T.issue 78
  (fn []
    (core.setup)
    (ui.setup)

    (fn settle [?ms] (T.sleep (or ?ms 200)))
    (fn row [] (vim.api.nvim_get_current_line))

    (fn panel []
      (: (vim.iter (vim.api.nvim_list_bufs)) :find #(= :taskbay (. vim.bo $ :filetype))))

    (fn panel-text [] (table.concat (vim.api.nvim_buf_get_lines (panel) 0 -1 false) "\n"))

    (fn open-panel []
      (ui.dashboard)
      (settle 500))

    (local alpha (T.create_repository :alpha))
    (local beta (T.create_repository :beta))
    (local alpha-work (T.prepare alpha "Alpha work"))
    (local beta-work (T.prepare beta "Beta work"))
    (tasks.create alpha "Alpha pending")
    (vim.cmd.cd (vim.fn.fnameescape (core.real alpha.root)))

    (T.case "the open panel keeps its repository when another repository's tab becomes current"
      (fn []
        (open-panel)
        (core.open beta-work)
        (core.changed)
        (settle)
        (let [shown (panel-text)]
          (assert (and (T.has shown "Alpha work") (T.has shown "Alpha pending") (not (T.has shown :Beta)))
                  shown))
        (vim.cmd.tabfirst)
        (vim.api.nvim_set_current_win (. (vim.fn.win_findbuf (panel)) 1))
        (vim.cmd.close)))

    (T.case "from a task tab whose worktree is gone the panel still shows only its repository"
      (fn []
        (core.open alpha-work)
        (T.sh [:git :worktree :remove :--force alpha-work.path] alpha.root)
        (open-panel)
        (let [shown (panel-text)]
          (assert (and (T.has shown "Alpha pending") (not (T.has shown :Beta))) shown))
        (vim.cmd.close)))

    (T.case "a task written while the panel is closed does not take over the next panel's cursor"
      (fn []
        (vim.cmd.tabfirst)
        (ui.task_created (pick-values 1 (tasks.create alpha "Written elsewhere")))
        (core.open beta-work) ; from beta's tab, the panel lands on beta's task
        (open-panel)
        (assert (T.has (row) "Beta work") (row))
        (vim.cmd.close)))

    (T.case "a resize keeps the row under the cursor in view"
      (fn []
        (vim.cmd.tabfirst)
        (for [i 1 14] (tasks.create alpha (.. "Many " i)))
        (let [lines vim.o.lines]
          (set vim.o.lines 40)
          (open-panel)
          (vim.fn.search "Many 12")
          (let [chosen (row)]
            (set vim.o.lines 16)
            (vim.api.nvim_exec_autocmds :VimResized {})
            (settle)
            (assert (or (= chosen (row)) (T.has (row) "Many 12")) (.. "Still on Many 12: " (row))))
          (T.press "]")
          (set vim.o.lines lines))
        (vim.cmd.close)))))

(T.issue :many-tasks
  (fn []
    (local repository (T.open_repository))
    (ui.setup)

    (T.case "opening the panel counts every task's files, a few at a time and without a redraw for each"
      (fn []
        (for [i 1 20] (T.prepare repository (.. "Task " i)))
        (T.sleep)
        (let [run core.run
              clear vim.api.nvim_buf_clear_namespace
              refresh core.refresh]
          (var (running most redraws) (values 0 0 0))
          (T.stub core :run (fn [...]
                              (set running (+ running 1))
                              (set most (math.max most running))
                              (let [(ok result) (pcall run ...)]
                                (set running (- running 1))
                                (if ok result (error result 0)))))
          (T.stub vim.api :nvim_buf_clear_namespace (fn [...]
                                                      (set redraws (+ redraws 1))
                                                      (clear ...)))
          (T.stub core :refresh #(if (= 3 $.number) (error "one task is broken" 0) (refresh $)))
          (ui.dashboard)
          (assert (< redraws 5) (.. "Redraws while opening: " redraws))
          (assert (vim.wait 5000 #(: (vim.iter (vim.tbl_values core.workspaces)) :all
                                     #(or $.files (= 3 $.number))) 5) "Every task but the broken one is counted")
          (assert (T.notified "one task is broken"))
          (assert (<= most 9) (.. "Git processes at once: " most))) ; the panel reads the tasks meanwhile
        (vim.cmd.close)))))

(T.issue :last-task
  (fn []
    (local repository (T.open_repository))
    (ui.setup)

    (T.case "a key on the empty panel does not act on the task that was there"
      (fn []
        (let [task (tasks.create repository "The only one")
              shows (fn [text] (assert (vim.wait 3000 #(T.has (T.text) text) 10) (T.text)))]
          (ui.dashboard)
          (shows "The only one")
          (core.delete_pending task)
          (T.press :r)
          (shows "No tasks yet")
          (assert (not (T.has (T.text) "page")) (T.text))
          (T.press :v)
          (T.sleep)
          (assert (= :taskbay vim.bo.filetype) (.. "Opened " (vim.api.nvim_buf_get_name 0)))
          (T.press :q))))))

(T.done "regressions: panel (#13, #15, #69, #71, #78)")
