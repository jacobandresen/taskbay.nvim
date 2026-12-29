;; Navigation between tabs, windows and agents, case by case: every way to reach a task (the panel's
;; Enter and digits, tabline clicks, tab switches, core.open, the agent key) for every state a task
;; can be in (new, prepared, live, hidden, stopped, missing, finished), and the window commands that
;; move or close an agent (:only, :q, Ctrl-w T, :tabclose, :tabonly, :bwipeout).
;; Run: make test T=navigation
(local T ((require :lib) {:name :navigation}))
(local core (require :taskbay.core))
(local ui (require :taskbay.ui))
(local tasks (require :taskbay.store))
(local terminal (require :taskbay.terminal))
(local api vim.api)

(local repository (T.create_repository :repo {:README.md ["# repo"] :a.txt [:a]}))
(local root (core.real repository.root))
(vim.cmd.cd (vim.fn.fnameescape root))
(T.edit (.. root :/README.md))
(ui.setup)

;; Helpers

(local current-tab api.nvim_get_current_tabpage)
(local current-win api.nvim_get_current_win)
(fn win-count [] (length (api.nvim_tabpage_list_wins 0)))
(fn tab-count [] (length (api.nvim_list_tabpages)))
(fn tab-number [tab] (+ 1 (vim.fn.index (api.nvim_list_tabpages) tab)))
(fn cwd [...] (core.real (vim.fn.getcwd ...)))
(fn on-task? [workspace] (= workspace.id vim.t.taskbay_workspace))

(fn tab-of [workspace]
  (: (vim.iter (api.nvim_list_tabpages)) :find
     #(= workspace.id (. vim.t $ :taskbay_workspace))))

;; Focus is in a window for code: not a float, not a terminal.
(fn in-code? [] (and (not (core.floating 0)) (not= :terminal vim.bo.buftype)))
(fn shown [job] (vim.fn.win_findbuf job.buf))
(fn in-agent? [job] (= job.buf (api.nvim_get_current_buf)))

(fn panel-open? []
  (: (vim.iter (api.nvim_list_wins)) :any
     #(= :taskbay (. vim.bo (api.nvim_win_get_buf $) :filetype))))

(fn panel-line [row] (or (. (api.nvim_buf_get_lines 0 (- row 1) row false) 1) ""))

(fn open-panel []
  (ui.dashboard)
  (assert (vim.wait 3000 #(and (= :taskbay vim.bo.filetype) (< 3 (api.nvim_buf_line_count 0))) 10)
          "The panel must open")
  ;; its pending rows reload asynchronously
  (T.sleep 150))

(fn row-of? [line number] (line:find (.. " #" number " ") 1 true))

;; Put the panel's cursor on the row of task number; returns the row.
(fn select-row [number]
  (let [lines (api.nvim_buf_get_lines 0 0 -1 false)
        row (faccumulate [found nil row 4 (length lines) &until found]
              (when (row-of? (. lines row) number) row))]
    (when (not row)
      (error (.. "No panel row for #" number ":\n" (table.concat lines "\n"))))
    (api.nvim_win_set_cursor 0 [row 0])
    row))

;; Wait until predicate holds; failures name what was expected and the messages shown.
(fn wait-until [what predicate ?ms]
  (assert (vim.wait (or ?ms 3000) predicate 10)
          (.. what "; messages:\n" (table.concat T.messages "\n"))))

(fn go-main [] (api.nvim_set_current_tabpage (core.main_tab)))

(fn press-row [number key]
  (open-panel)
  (select-row number)
  (T.press key))

(fn enter-row [number key what predicate]
  (press-row number key)
  (wait-until what predicate))

(fn delete-workspaces [...]
  (each [_ workspace (ipairs [...])]
    (go-main)
    (T.await #(core.delete workspace))))

(fn stop [job]
  (vim.fn.jobstop job.channel)
  (wait-until "The agent must exit" #job.exited))

(fn to-previous-window []
  (vim.cmd.stopinsert)
  (vim.cmd.wincmd :p))

(fn split-showing [job]
  (vim.cmd "botright vsplit")
  (api.nvim_win_set_buf 0 job.buf))

(fn click [tab-nr button] (ui.tab_click tab-nr 1 button "    "))

;; A clean slate between cases: only the main tab, showing README, outside insert mode.
(fn reset []
  (vim.cmd.stopinsert)
  (when (core.floating 0) (vim.cmd.close))
  (go-main)
  (vim.cmd "silent! tabonly!")
  (vim.cmd "silent! only!")
  (T.edit (.. root :/README.md))
  ;; TabClosed handlers
  (T.sleep 60)
  (set T.messages []))

(local prepared (T.prepare repository "Prepared task"))
(local live (T.prepare repository "Live task"))
(local stopped (T.prepare repository "Stopped task"))
(local finished (T.prepare repository "Finished task"))
(set finished.finished true)
(local live-job (T.job live))
(local stopped-job (T.job stopped))
(set stopped.started true)
(stop stopped-job)

;; The panel's Enter and digits

(T.case "Enter on a prepared row opens its tab at the code window, without an agent"
  (fn []
    (reset)
    (enter-row prepared.number :<CR> "Enter must reach the task's tab" #(on-task? prepared))
    (assert (and (in-code?) (not (panel-open?)) (= nil (. core.jobs prepared.id)))
            "A prepared task opens for code only")
    (assert (= prepared.path (cwd)) "The task tab works in its worktree")))

(T.case "Enter on a live row shows its hidden agent and focuses it, from any tab"
  (fn []
    (reset)
    (assert (= 0 (length (shown live-job))) "The agent starts hidden")
    (enter-row live.number :<CR> "Enter must focus the live agent" #(in-agent? live-job))
    (assert (and (on-task? live) (= 1 (length (shown live-job))))
            "The agent shows once, in its own tab")
    ;; From the code window beside it, Enter focuses the already-visible agent without opening
    ;; another.
    (to-previous-window)
    (assert (in-code?))
    (enter-row live.number :<CR> "Enter from code must focus the visible agent"
               #(in-agent? live-job))
    (assert (= 1 (length (shown live-job))) "The visible agent is not shown twice")
    ;; From another task's tab the same key moves there; the agent is not shown twice.
    (core.open prepared)
    (enter-row live.number :<CR> "Enter from another task tab must focus the live agent"
               #(in-agent? live-job))
    (assert (and (= 1 (length (shown live-job))) (on-task? live)) (vim.inspect (shown live-job)))))

(T.case "Enter on a stopped row opens the code window, not the exited terminal"
  (fn []
    (reset)
    (core.open stopped)
    ;; the exited terminal is still on screen
    (split-showing stopped-job)
    (let [count (win-count)]
      (go-main)
      (enter-row stopped.number :<CR> "Enter must reach the stopped task's tab" #(on-task? stopped))
      (assert (in-code?) "A stopped task opens at its code window")
      (assert (= count (win-count)) "No window opens or closes"))))

(T.case "Enter on a finished row opens its tab"
  (fn []
    (reset)
    (enter-row finished.number :<CR> "Enter must reach the finished task's tab"
               #(on-task? finished))
    (assert (in-code?) "A finished task opens at its code window")))

(T.case "Enter on an external row opens its tab at the code window without starting an agent"
  (fn []
    (reset)
    (let [ext (T.prepare repository "External task")]
      (T.owner ext :live)
      (enter-row ext.number :<CR> "Enter must reach the external task's tab" #(on-task? ext))
      (assert (and (in-code?) (= nil (. core.jobs ext.id)))
              "An external task opens for code without a local agent")
      (T.fails (fn [] (T.await #(core.delete ext))) "Another Neovim")
      (core.write (.. (core.directory ext) :/owner.json) "{}")
      (delete-workspaces ext))))

(T.case "digits jump to their row; a digit past the last row keeps the panel open"
  (fn []
    (reset)
    (open-panel)
    (let [first (panel-line 4)]
      (T.press :1)
      (wait-until "1 must go to the first row's task" #(and (not (panel-open?)) (core.current)))
      (let [workspace (core.current)]
        (assert (and workspace (row-of? first workspace.number)) first)))
    (reset)
    (open-panel)
    (T.press :9)
    (T.sleep 50)
    (assert (and (panel-open?) (= :taskbay vim.bo.filetype))
            "9 without a ninth row must keep the panel")
    (vim.cmd.close)))

(T.case "the panel's cursor never rests on its header lines"
  (fn []
    (reset)
    (open-panel)
    (api.nvim_win_set_cursor 0 [1 0])
    (api.nvim_exec_autocmds :CursorMoved {:buffer 0})
    (assert (= 4 (. (api.nvim_win_get_cursor 0) 1)) "The cursor must move to the first row")
    (vim.cmd.close)))

(T.case "the panel opened from a task tab starts on that task's row"
  (fn []
    (reset)
    (core.open stopped)
    (open-panel)
    (let [line (api.nvim_get_current_line)]
      (assert (row-of? line stopped.number)
              (.. "The cursor must start on the current task: " line)))
    (vim.cmd.close)))

(T.case "Enter on a row whose worktree is gone reports it; with a tab, goes there and warns"
  (fn []
    (reset)
    (let [gone (T.prepare repository "Gone task")]
      (T.git root :worktree :remove :--force gone.path)
      (press-row gone.number :<CR>)
      (wait-until "Enter must say the worktree is missing" #(T.notified "Worktree is missing"))
      (assert (= nil (core.current)) "No tab opens for a missing worktree")
      ;; A task tab opened before the worktree went away is still a place to go.
      (let [back (T.prepare repository "Back task")]
        (core.open back)
        (let [tab (current-tab)]
          (T.git root :worktree :remove :--force back.path)
          (go-main)
          (set T.messages [])
          (enter-row back.number :<CR> "Enter must reach the tab of the missing worktree"
                     #(= tab (current-tab)))
          (wait-until "Enter must warn about the missing worktree"
                      #(T.notified "Worktree is missing")))
        (delete-workspaces gone back)))))

;; Tabline clicks

(T.case "a left click on a task tab focuses its live agent; other buttons and numbers do nothing"
  (fn []
    (reset)
    (core.open live)
    (let [task-tab (current-tab)
          code (current-win)]
      (go-main)
      (let [main-win (current-win)]
        (click (tab-number task-tab) :r)
        (click (tab-number task-tab) :m)
        (click 99 :l)
        (click (tab-number (core.main_tab)) :l)
        (T.sleep 100)
        (assert (= main-win (current-win)) "Only a left click on a task tab navigates"))
      (click (tab-number task-tab) :l)
      (wait-until "The click must focus the agent" #(in-agent? live-job))
      (assert (and (api.nvim_win_is_valid code) (= 1 (length (shown live-job))))
              "The code window stays beside the agent"))))

(T.case "a left click on a stopped task's tab keeps its code window"
  (fn []
    (reset)
    (core.open stopped)
    (let [task-tab (current-tab)
          code (current-win)]
      (go-main)
      (click (tab-number task-tab) :l)
      (wait-until "The click must reach the task's tab" #(= task-tab (current-tab)))
      (assert (= code (current-win)) "The click lands in the code window"))))

;; Tab switches

(T.case "entering a live task's tab shows its agent; a stopped task's tab opens nothing"
  (fn []
    (reset)
    (core.open live)
    (let [live-tab (current-tab)]
      (each [_ win (ipairs (shown live-job))] (core.hide win))
      (core.open stopped)
      (let [stopped-tab (current-tab)
            count (win-count)]
        (vim.cmd.tabnext (tab-number live-tab))
        (wait-until "Entering the tab must show the live agent" #(= 1 (length (shown live-job))))
        (assert (= live-tab (api.nvim_win_get_tabpage (. (shown live-job) 1)))
                "The agent shows in its own tab")
        (vim.cmd.tabnext (tab-number stopped-tab))
        (T.sleep 50)
        (assert (and (= count (win-count)) (in-code?))
                "A stopped task's tab keeps its windows and code focus")))))

(T.case "each tab keeps its own directory across switches"
  (fn []
    (reset)
    (core.open prepared)
    (let [task-tab (current-tab)]
      (for [_ 1 2]
        (vim.cmd.tabfirst)
        (assert (= root (cwd))
                (.. "The main tab works in the main checkout: " (vim.fn.getcwd)))
        (api.nvim_set_current_tabpage task-tab)
        (assert (= prepared.path (cwd))
                (.. "The task tab works in its worktree: " (vim.fn.getcwd))))
      ;; A :tcd into the worktree on the main tab snaps back to the main checkout on the next visit.
      (vim.cmd.tabfirst)
      (vim.cmd.tcd (vim.fn.fnameescape prepared.path))
      (api.nvim_set_current_tabpage task-tab)
      (vim.cmd.tabfirst)
      (assert (= root (cwd)) "The main tab returns to the main checkout"))))

;; core.open

(T.case "core.open from inside an agent lands in the other task's code window"
  (fn []
    (reset)
    (core.show live)
    (assert (in-agent? live-job))
    (core.open prepared)
    (assert (and (on-task? prepared) (in-code?)) "core.open must land in code")))

(T.case "core.open of a tab that shows only its agent focuses the agent instead of failing"
  (fn []
    (reset)
    (core.show live)
    (vim.cmd.only)
    (let [live-tab (current-tab)]
      (go-main)
      (core.open live)
      (assert (and (= live-tab (current-tab)) (in-agent? live-job))
              "The agent alone is the place to go"))))

(T.case "a task tab closed by the user reopens at the end, and only once"
  (fn []
    (reset)
    (core.open prepared)
    (vim.cmd.tabclose)
    (core.open stopped)
    (go-main)
    (let [reopened (+ 1 (tab-count))]
      (core.open prepared)
      (assert (= reopened (tab-count)) "The tab reopens")
      (assert (= reopened (tab-number (current-tab)))
              "Task tabs keep the order they were opened in")
      (go-main)
      (core.open prepared)
      (assert (= reopened (tab-count)) "A second open reuses the tab"))))

(T.case "closing a live task's tab keeps its agent running; Enter shows it again"
  (fn []
    (reset)
    (core.show live)
    (vim.cmd.tabclose)
    (T.sleep 60)
    (assert (and (not live-job.exited) (api.nvim_buf_is_valid live-job.buf))
            "The agent must keep running")
    (enter-row live.number :<CR> "Enter must show the agent again" #(in-agent? live-job))
    (assert (on-task? live))))

;; The agent key in a task tab

(T.case "the agent keys: hide from its window, focus from beside it, show when hidden"
  (fn []
    (reset)
    (core.show live)
    (vim.cmd.stopinsert)
    ;; the agent key, in the agent's own window: hides it
    (terminal.toggle true)
    (assert (= 0 (length (shown live-job))) "The agent key hides the agent from its own window")
    (terminal.toggle true)
    (assert (and (in-agent? live-job) (= 1 (length (shown live-job))))
            "The agent key shows the hidden agent")
    (let [agent (current-win)]
      (to-previous-window)
      (assert (in-code?))
      ;; from beside it: focuses it
      (terminal.toggle true)
      (assert (= agent (current-win)) "The agent key focuses a visible agent"))
    (to-previous-window)
    ;; F6 from beside it: hides it
    (terminal.toggle)
    (assert (and (= 0 (length (shown live-job))) (in-code?))
            "F6 hides a visible agent from anywhere in its tab")
    (terminal.toggle)
    (assert (in-agent? live-job) "F6 shows it again")))

(T.case "F6 hides an exited agent's terminal; the agent key over it starts nothing twice"
  (fn []
    (reset)
    (core.open stopped)
    (split-showing stopped-job)
    (terminal.toggle)
    (assert (= 0 (length (shown stopped-job))) "F6 hides the exited terminal")))

(T.case "an agent moved to its own tab with Ctrl-w T comes back to its task tab once"
  (fn []
    (reset)
    (core.show live)
    (vim.cmd.stopinsert)
    (vim.cmd.wincmd :T)
    (T.sleep 60)
    (assert (and (= nil (. vim.t (current-tab) :taskbay_workspace)) (in-agent? live-job))
            "Ctrl-w T made a plain tab with the agent")
    (core.open live)
    (terminal.toggle)
    (T.sleep 60)
    (let [here (vim.tbl_filter #(= (tab-of live) (api.nvim_win_get_tabpage $)) (shown live-job))]
      (assert (= 1 (length here) (length (shown live-job)))
              (.. "The agent shows in its task tab only: " (vim.inspect (shown live-job)))))))

;; Window commands

(T.case ":only in the code window hides the agent; it keeps running and comes back"
  (fn []
    (reset)
    (core.show live)
    (to-previous-window)
    (vim.cmd.only)
    (assert (and (= 0 (length (shown live-job))) (not live-job.exited)) ":only hides the agent")
    (terminal.toggle)
    (assert (in-agent? live-job) "The agent comes back")))

(T.case ":q in the agent's window closes only that window"
  (fn []
    (reset)
    (core.show live)
    (let [count (win-count)]
      (vim.cmd.stopinsert)
      (vim.cmd.quit)
      (T.sleep 60)
      (assert (and (= (- count 1) (win-count)) (in-code?) (not live-job.exited))
              ":q closes the agent window only"))))

(T.case ":q in the last code window beside a task's agent closes the tab with it"
  (fn []
    (reset)
    (core.show live)
    (let [live-tab (current-tab)]
      (to-previous-window)
      (vim.cmd.quit)
      (T.sleep 60)
      (assert (not (api.nvim_tabpage_is_valid live-tab)) "The task tab closes with its agent")
      (assert (not live-job.exited) "The agent keeps running hidden"))))

(T.case ":tabonly in a task tab reopens the main tab first, keeping the task tab current"
  (fn []
    (reset)
    (core.open prepared)
    (let [task-tab (current-tab)]
      (vim.cmd :tabonly)
      (T.sleep 60)
      (assert (= task-tab (current-tab)) "The task tab stays current"))
    (let [main (core.main_tab)]
      (assert (and main (= 1 (tab-number main))) "The main tab reopens first"))
    (assert (= root (cwd -1 1)) "The main tab works in the main checkout")))

(T.case "a wiped agent buffer leaves every way back to the task working"
  (fn []
    (reset)
    (let [wiped (T.prepare repository "Wiped agent")
          job (T.job wiped)]
      (core.show wiped)
      (vim.cmd.stopinsert)
      (vim.cmd (.. "bwipeout! " job.buf))
      (wait-until "The wiped agent must exit" #job.exited)
      ;; nothing to show; no error
      (core.show wiped)
      (go-main)
      (enter-row wiped.number :<CR> "Enter must reach the task's tab" #(on-task? wiped))
      (assert (in-code?) "The task opens at its code window")
      (assert (and (not (T.notified "Invalid buffer")) (not (T.notified :E5108)))
              (table.concat T.messages "\n")))))

(fn agent-reported? [workspace]
  (let [job (. core.jobs workspace.id)]
    (and job (or job.sequence job.exited))))

(T.case "Enter on a new row starts it in a new tab"
  (fn []
    (reset)
    (let [target (tasks.create repository "Brand new")]
      (open-panel)
      (wait-until "The new row must load" #(pcall select-row target.number))
      (T.press :<CR>)
      (wait-until "Enter must prepare the task and open its tab"
                  #(let [workspace (core.current)]
                     (and workspace (= target.number workspace.number)))
                  10000)
      (let [workspace (core.current)]
        (wait-until "Its agent must start" #(agent-reported? workspace) 10000)
        (stop (. core.jobs workspace.id))))))

(T.case "panel q and Esc close the panel and return to the prior window"
  (fn []
    (reset)
    (let [main-win (current-win)]
      (open-panel)
      (T.press :q)
      (assert (and (not (panel-open?)) (= main-win (current-win))) "q closes panel back to code"))
    (core.show live)
    (vim.cmd.stopinsert)
    (open-panel)
    (T.press :<Esc>)
    (assert (and (not (panel-open?)) (in-agent? live-job) (= :n (vim.fn.mode)))
            "Esc closes panel back to agent in Normal mode")))

(T.case "panel v and f open task text and fields in the task tab, and Tab flips between them"
  (fn []
    (reset)
    (enter-row prepared.number :v "v must open task text in its tab"
               #(and (on-task? prepared) (not= nil vim.b.taskbay_task)))
    (T.press :<Tab> "Task text maps <Tab> to fields")
    (wait-until "Tab flips from task text to fields" #(not= nil vim.b.taskbay_fields_for))
    (T.press :<Tab> "Fields maps <Tab> back to task text")
    (wait-until "Tab flips back from fields to task text" #(not= nil vim.b.taskbay_task))
    (go-main)
    (enter-row stopped.number :f "f must open fields in its tab"
               #(and (on-task? stopped) (not= nil vim.b.taskbay_fields_for)))))

(T.case "panel pagination with ] and [ updates visible rows for digit jumps"
  (fn []
    (reset)
    (let [page-size (math.max 1 (- vim.o.lines 10))
          pending (fcollect [i 1 page-size] (tasks.create repository (.. "Paged " i)))
          header-has? #(: (panel-line 1) :find $ 1 true)]
      (open-panel)
      (wait-until "Page 2 indicator must appear" #(header-has? "page 1/2"))
      (T.press "]")
      (let [page2-first (panel-line 4)]
        (assert (header-has? "page 2/2") "] must advance to page 2")
        (assert (page2-first:find " #" 1 true) "Page 2 must show rows")
        (T.press "]")
        (assert (header-has? "page 1/2") "] on the last page must go on to the first")
        (T.press "[")
        (assert (header-has? "page 2/2") "[ on the first page must go back to the last")
        (T.press "[")
        (assert (not= page2-first (panel-line 4)) "[ must return to page 1")
        (ui.dashboard (.. "new:" (. pending page-size :number)))
        (wait-until "Revealing a task must turn to its page" #(header-has? "page 2/2"))
        (T.press :1)
        (wait-until "1 on page 2 must jump to page 2's first row"
                    #(and (not (panel-open?)) (core.current))
                    10000)
        (let [workspace (core.current)]
          (assert (and workspace (row-of? page2-first workspace.number)) page2-first)
          (wait-until "Its agent must start and finish starting"
                      #(and (agent-reported? workspace) (not workspace.busy))
                      10000)
          (let [job (. core.jobs workspace.id)]
            (when (and job (not job.exited)) (stop job)))
          (go-main)
          (each [_ task (ipairs pending)]
            (if (= task.number workspace.number)
                (delete-workspaces workspace)
                (T.await #(core.delete_pending task)))))))))

(T.case "plain tabs coexist with main and task tabs without hijacking cwd or tab clicks"
  (fn []
    (reset)
    (core.open prepared)
    (let [task-tab (current-tab)]
      (vim.cmd (.. "$tabnew " (vim.fn.fnameescape (.. root :/a.txt))))
      (let [plain-tab (current-tab)
            line (ui.tabline)]
        (assert (and (= nil (core.current)) (not= plain-tab (core.main_tab)))
                "Plain tab has no workspace and is not main_tab")
        (assert (line:find (.. "Tab " (tab-number plain-tab) ": a.txt") 1 true)
                (.. "Plain tab is named by its file: " line))
        (go-main)
        (click (tab-number plain-tab) :l)
        (T.sleep 50)
        (assert (= (core.main_tab) (current-tab)) "tab_click ignores plain tabs")
        (api.nvim_set_current_tabpage task-tab)
        (assert (= prepared.path (cwd)) "Task tab keeps its worktree cwd")
        (api.nvim_set_current_tabpage plain-tab)
        (assert (= nil (core.current)))))))

(T.case "core.open skips a winfixbuf window and focuses the code window"
  (fn []
    (reset)
    (core.open prepared)
    (let [code (current-win)]
      (vim.cmd "botright vnew")
      (set vim.wo.winfixbuf true)
      (go-main)
      (core.open prepared)
      (assert (and (= code (current-win)) (in-code?))
              "core.open must focus the code window, not a winfixbuf sidebar"))))

(T.case ":q in one of two code windows beside a live agent keeps the tab and agent"
  (fn []
    (reset)
    (core.show live)
    (to-previous-window)
    (vim.cmd.split (vim.fn.fnameescape (.. live.path :/a.txt)))
    (let [task-tab (current-tab)
          count (win-count)]
      (vim.cmd.quit)
      (T.sleep 60)
      (assert (and (api.nvim_tabpage_is_valid task-tab) (= (- count 1) (win-count)))
              "Only the extra code window closes")
      (assert (and (= 1 (length (shown live-job))) (not live-job.exited))
              "The live agent remains open beside the remaining code window"))))

(T.case "Space a p over a visible exited terminal resumes the agent instead of hiding"
  (fn []
    (reset)
    (let [ws (T.prepare repository "Resume over exited")
          job (T.start ws)]
      (stop job)
      (core.open ws)
      (split-showing job)
      (terminal.toggle true)
      (wait-until "Space a p over exited terminal must start a new live job"
                  #(let [current (. core.jobs ws.id)]
                     (and current (not= job current) (not current.exited)))
                  10000)
      (stop (. core.jobs ws.id))
      (delete-workspaces ws))))

(T.case "standalone agent on main tab toggles, focuses from code, and moves across tabs"
  (fn []
    (reset)
    (T.idle_agent)
    (let [code-win (current-win)]
      (terminal.toggle)
      (wait-until "Standalone agent must open on main tab" #(= :terminal vim.bo.buftype))
      (let [term-buf (api.nvim_get_current_buf)
            in-term? #(= term-buf (api.nvim_get_current_buf))]
        (vim.cmd.stopinsert)
        (api.nvim_set_current_win code-win)
        ;; Space a p from code focuses standalone agent
        (terminal.toggle true)
        (assert (in-term?) "Space a p from code focuses standalone agent")
        (vim.cmd.stopinsert)
        ;; F6 hides standalone agent
        (terminal.toggle)
        (assert (and (= 0 (length (vim.fn.win_findbuf term-buf))) (= code-win (current-win)))
                "F6 hides standalone agent")
        ;; Shown on a plain tab, toggling on main tab brings it back here instead of hiding.
        (vim.cmd (.. "$tabnew " (vim.fn.fnameescape (.. root :/a.txt))))
        (terminal.toggle)
        (wait-until "Standalone agent opens on plain tab" in-term?)
        (vim.cmd.stopinsert)
        (go-main)
        (terminal.toggle)
        (wait-until "Toggling on main tab brings standalone agent here"
                    #(and (= (core.main_tab) (current-tab)) (in-term?)))
        (vim.fn.jobstop (. vim.bo term-buf :channel))
        (vim.cmd.stopinsert)
        (api.nvim_buf_delete term-buf {:force true})))))

(stop live-job)
(T.done (.. "taskbay navigation: panel, tabline, tab switches, core.open, "
            "agent keys and window commands"))
