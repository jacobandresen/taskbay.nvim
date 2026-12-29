(local T ((require :lib) {:name :agent-window}))
(local core (require :taskbay.core))
(local terminal (require :taskbay.terminal))

;; #1: choosing a file in an explorer or a picker must not replace the agent terminal: it opens in
;; a code window of its own, whichever window the explorer targets.
(T.issue 1
  (fn []
    (local api vim.api)
    (core.setup)
    (local repository (T.create_repository :repo))
    (local workspace {:id :regression-1
                      :path repository.root
                      :common repository.common
                      :branch :main
                      :base_ref :main
                      :source :local
                      :repo :repo
                      :host :local
                      :number 1
                      :title "Explorer and agent"})
    (tset core.workspaces workspace.id workspace)
    (local readme (.. repository.root :/README.md))

    (fn agent-buf [] (. core.jobs workspace.id :buf))
    (fn agent-win [] (. (vim.fn.win_findbuf (agent-buf)) 1))
    (fn shows-agent? [win] (= (agent-buf) (api.nvim_win_get_buf win)))
    (fn in-readme? [] (= readme (api.nvim_buf_get_name 0)))
    (fn win-count [] (length (api.nvim_tabpage_list_wins 0)))

    ;; An explorer that edits in the window it last saw (netrw, neo-tree, ...) targets the agent.
    (fn edit-over [win]
      (api.nvim_set_current_win win)
      (vim.cmd.edit (vim.fn.fnameescape readme))
      ;; The guard runs once the command that changed the window has finished.
      (T.sleep))

    (fn only-agent []
      (let [agent (agent-win)]
        (api.nvim_set_current_win agent)
        (vim.cmd.only)
        agent))

    (T.case "picked files open in the task window, not over the agent"
      (fn []
        (core.open workspace)
        (T.job workspace)
        (core.show workspace)
        (let [agent (agent-win)]
          (edit-over agent)
          (assert (shows-agent? agent) "The agent terminal must still be shown")
          (assert (and (not= agent (api.nvim_get_current_win)) (in-readme?))
                  "The file must open, focused, in a code window of its own"))))

    (T.case "a file opened over the only window, the agent's, gets a split beside it"
      (fn []
        (let [agent (only-agent)]
          (edit-over agent)
          (assert (shows-agent? agent) "The agent terminal must still be shown")
          (assert (and (in-readme?) (= 2 (win-count)))
                  "The file must open in a new window beside the agent"))))

    (T.case "a code window whose buffer cannot be abandoned keeps it; the file gets a split"
      (fn []
        (let [agent (only-agent)]
          (vim.cmd "leftabove vnew")
          (api.nvim_buf_set_lines 0 0 -1 false [:unsaved])
          (let [unsaved (api.nvim_get_current_buf)]
            (set vim.o.hidden false)
            (edit-over agent)
            (set vim.o.hidden true)
            (assert (and (shows-agent? agent) (= 1 (length (vim.fn.win_findbuf unsaved))))
                    "The agent and the unsaved buffer must both stay shown")
            (assert (and (in-readme?) (= 3 (win-count))) "The file must open in a split of its own")
            (api.nvim_buf_delete unsaved {:force true})))))

    (T.case "a quickfix list or explorer sidebar is not taken for the file"
      (fn []
        (let [agent (only-agent)]
          (vim.cmd "leftabove vnew")
          (set vim.bo.buftype :nofile)
          (set vim.wo.winfixbuf true)
          (let [sidebar (api.nvim_get_current_buf)]
            (vim.fn.setqflist [{:filename readme :lnum 1 :text :x}])
            (vim.cmd "topleft copen")
            (edit-over agent)
            (assert (and (shows-agent? agent)
                         (= 1 (length (vim.fn.win_findbuf sidebar)))
                         (not= 0 (. (vim.fn.getqflist {:winid 0}) :winid))
                         (in-readme?))
                    "The file must get a window of its own")
            (vim.cmd.cclose)
            (api.nvim_buf_delete sidebar {:force true})))))

    (T.case "a new task opens beside a window pinned with winfixbuf"
      (fn []
        (vim.cmd.tabnew)
        (set vim.wo.winfixbuf true)
        (let [pinned (api.nvim_get_current_win)
              {: compose} (require :taskbay.editor)]
          (compose {:root repository.root :repo :repo :source :local})
          (assert (and (not= pinned (api.nvim_get_current_win))
                       (: (api.nvim_buf_get_name 0) :find "^task://new/"))
                  "The draft must open in a window of its own"))
        (vim.cmd :tabclose!)))

    (T.case "a float that also shows the agent leaves its window alone"
      (fn []
        (let [agent (agent-win)
              float (api.nvim_open_win (agent-buf) true {:relative :editor :row 1 :col 1 :width 20 :height 5})]
          (T.sleep)
          (assert (and (api.nvim_win_is_valid agent) (shows-agent? agent)) "The agent's window must stay")
          (assert (and (api.nvim_win_is_valid float) (shows-agent? float)) "The float must stay")
          (api.nvim_win_close float true)
          (T.sleep))))

    (T.case "hiding the agent does not bring it back"
      (fn []
        (core.hide (agent-win))
        (assert (= 0 (length (vim.fn.win_findbuf (agent-buf)))) "A hidden agent stays hidden")))))

;; #12: text containing ESC[201~ is pasted whole: the end-of-paste marker inside it is removed.
(T.issue 12
  (fn []
    (local repository (T.open_repository))

    (T.case "one end-of-paste marker, at the end"
      (fn []
        (let [workspace (T.prepare repository :Paste)
              job (T.start workspace)]
          ;; also a nested marker
          (core.paste workspace "first\27[201~\r\27[20\27[201~1~\rsecond")
          ;; the stand-in reads whole lines
          (vim.api.nvim_chan_send job.channel "\n")
          (assert (vim.wait 3000 #(: (T.received workspace) :find :second 1 true) 10))
          (let [received (T.received workspace)
                (_ markers) (received:gsub "\27%[201~" "")]
            (assert (= 1 markers)
                    (.. "Expected one end-of-paste marker, got " markers ": " (vim.inspect received)))
            (assert (< (received:find :second 1 true) (received:find "\27[201~" 1 true))
                    (vim.inspect received)))
          (assert (T.await #(core.stop_wait workspace job))))))))

(T.issue :pasted-text
  (fn []
    (local repository (T.open_repository))
    (local workspace (T.prepare repository :Paste))
    (T.job workspace)
    (var sent "")
    (fn stub [] (T.stub vim.api :nvim_chan_send (fn [_ text] (set sent (.. sent text)))))

    (T.case "a file with code blocks stays inside its own"
      (fn []
        (core.open workspace)
        (T.write (.. workspace.path :/doc.md) ["```lua" "x = 1" "```" "Outside"])
        (T.edit (.. workspace.path :/doc.md))
        (let [restore (stub)]
          (terminal.send false)
          (restore))
        (vim.cmd.stopinsert)
        (assert (T.has sent "\n````\n```lua\nx = 1\n```\nOutside\n````\n") sent)))

    (T.case "a question that comes up after a paste is not answered with its Enter"
      (fn []
        (each [activity enter (pairs {:idle "\r" :waiting ""})]
          (set sent "")
          (let [restore (stub)]
            (core.paste workspace :text true)
            (set (. core.jobs workspace.id :activity) activity)
            (T.sleep 300)
            (restore)
            (set (. core.jobs workspace.id :activity) :idle))
          (assert (= (.. "\27[200~text\27[201~" enter) sent) (.. activity ": " (vim.inspect sent))))))))

;; #30: hiding the sole non-floating agent window swaps to a blank buffer even when a floating
;; window is open.
(T.issue 30
  (fn []
    (local repository (T.open_repository))

    (T.case "toggle hides the sole agent window while a float is visible"
      (fn []
        (local workspace (T.prepare repository "Toggle with float"))
        (core.open workspace)
        (local job (T.job workspace))
        (core.show workspace)
        (vim.cmd.stopinsert)
        (each [_ win (ipairs (vim.api.nvim_tabpage_list_wins 0))]
          (when (not= job.buf (vim.api.nvim_win_get_buf win))
            (vim.api.nvim_win_close win true)))
        (local float-win (vim.api.nvim_open_win (vim.api.nvim_create_buf false true) false
                                                {:relative :editor :width 12 :height 2 :row 0 :col 0}))
        (terminal.toggle)
        (assert (and (not= job.buf (vim.api.nvim_get_current_buf)) (not job.exited))
                "The sole normal window must swap to a blank buffer while the float stays open")
        (vim.api.nvim_win_close float-win true)))))

(T.issue 38
  (fn []
    (local repository (T.create_repository :repo))
    (core.setup)

    (T.case "returning to a stopped task preserves code focus and hidden terminals"
      (fn []
        (local other (vim.api.nvim_get_current_tabpage))
        (local workspace (T.prepare repository "Stopped agent focus"))
        (core.open workspace)
        (local tab (vim.api.nvim_get_current_tabpage))
        (local code (vim.api.nvim_get_current_win))
        (local job (T.job workspace))

        (fn show-agent []
          (core.show workspace)
          (let [win (vim.api.nvim_get_current_win)]
            (vim.cmd.stopinsert)
            win))

        (fn return-to-task []
          (vim.api.nvim_set_current_win code)
          (vim.api.nvim_set_current_tabpage other)
          (vim.api.nvim_set_current_tabpage tab))

        (fn window-count [] (length (vim.api.nvim_tabpage_list_wins tab)))

        (local live (show-agent))
        (return-to-task)
        (assert (= live (vim.api.nvim_get_current_win)) "A live agent still receives focus on TabEnter")
        (vim.cmd.stopinsert)
        (vim.api.nvim_win_close live false)
        (vim.api.nvim_set_current_tabpage other)
        (core.open workspace)
        (assert (and (= code (vim.api.nvim_get_current_win)) (= 1 (window-count)))
                "core.open keeps code focus and a hidden live terminal closed")
        (local terminal (show-agent))
        (vim.fn.jobstop job.channel)
        (assert (vim.wait 5000 #job.exited 10) "The terminal job must exit")

        (return-to-task)
        (assert (= code (vim.api.nvim_get_current_win))
                "A visible exited terminal must not steal code focus")

        (vim.api.nvim_win_close terminal false)
        (local count (window-count))
        (return-to-task)
        (assert (= code (vim.api.nvim_get_current_win))
                "A hidden exited terminal must not steal code focus")
        (assert (= count (window-count)) "Returning must not reopen an exited terminal")))))

;; #64: an agent shows in one window at a time, and a tab shows at most one agent.
(T.issue 64
  (fn []
    (core.setup)
    (local repository (T.create_repository :repo))

    (fn workspace [number]
      (let [id (.. :regression-64- number)]
        (tset core.workspaces id {: id
                                  :path repository.root
                                  :common repository.common
                                  :branch :main
                                  :base_ref :main
                                  :source :local
                                  :repo :repo
                                  :host :local
                                  : number
                                  :title (.. "Agent " number)})
        (. core.workspaces id)))

    (local first (workspace 1))
    (local second (workspace 2))

    (fn agents-in-tab []
      (length (vim.tbl_filter #(. vim.b (vim.api.nvim_win_get_buf $) :taskbay_agent)
                              (vim.api.nvim_tabpage_list_wins 0))))

    (fn show [ws]
      (core.open ws)
      (core.show ws))

    (T.case "splitting an agent window moves it instead of showing it twice"
      (fn []
        (core.open first)
        (local job (T.job first))
        (core.show first)
        (vim.cmd.split)
        (T.sleep)
        (assert (= 1 (length (vim.fn.win_findbuf job.buf)))
                "The agent must be shown once after :split")
        (vim.cmd "tab split")
        (T.sleep)
        (assert (= 1 (length (vim.fn.win_findbuf job.buf)))
                "The agent must be shown once after :tab split")
        (vim.cmd.tabclose)))

    (T.case "a second agent in a tab replaces the first"
      (fn []
        (show first)
        (T.sleep)
        (local other (T.job second))
        (tset (. vim.b other.buf) :taskbay_agent true)
        (vim.cmd "botright vsplit")
        (vim.api.nvim_win_set_buf 0 other.buf)
        (T.sleep)
        (assert (and (= 1 (agents-in-tab)) (= other.buf (vim.api.nvim_get_current_buf)))
                "Only the agent shown last stays visible in the tab")))

    (T.case "each task tab shows its own agent; switching tabs shows one at a time"
      (fn []
        (show second)
        (show first)
        (T.sleep)
        (assert (= 1 (agents-in-tab)) "The first task's tab shows one agent")
        (core.open second)
        (T.sleep)
        (assert (= 1 (agents-in-tab)) "The second task's tab shows one agent")))

    (T.case "an agent shown on entering its tab is protected like any other"
      (fn []
        (local job (. core.jobs first.id))
        (core.open first)
        (each [_ win (ipairs (vim.fn.win_findbuf job.buf))] (core.hide win))
        (vim.cmd.tabnew)
        (vim.cmd.tabprevious) ; TabEnter shows the live agent again, from inside an autocommand
        (T.sleep)
        (local agent (. (vim.fn.win_findbuf job.buf) 1))
        (assert agent "Entering the task tab must show its agent")
        (vim.api.nvim_set_current_win agent)
        (vim.cmd.enew)
        (T.sleep)
        (assert (= job.buf (vim.api.nvim_win_get_buf agent)) "The agent must keep its window")))

    (T.case "an issue's task tab shows its URL"
      (fn []
        (local issue (vim.tbl_extend :force (workspace 3)
                                     {:id :regression-64-issue
                                      :source :github
                                      :host :github.com
                                      :repo :team/repo
                                      :url "https://github.com/team/repo/issues/3"}))
        (tset core.workspaces issue.id issue)
        (core.open issue)
        (let [lines (vim.api.nvim_buf_get_lines 0 0 -1 false)]
          (assert (and (= "# team/repo#3: Agent 3" (. lines 1)) (= issue.url (. lines 3)))
                  (vim.inspect lines)))))))

;; #72: a new run removes the spent status and prompt files of earlier runs, and a status snapshot
;; arriving while the agent stops does not hide the stop.
(T.issue 72
  (fn []
    (local repository (T.open_repository))

    (T.case "a start shows in the panel at once"
      (fn []
        (let [workspace (T.prepare repository :Announced)]
          (var seen nil)
          (let [restore (T.stub core :changed #(set seen (?. core.jobs workspace.id :activity)))]
            (T.await #(core.start workspace))
            (restore))
          (assert (= :starting seen) (tostring seen))
          (T.await #(core.stop_wait workspace (. core.jobs workspace.id))))))

    (T.case "only the current run's files remain"
      (fn []
        (local workspace (T.prepare repository :Runs))
        (local job (T.start workspace))
        (set job.stop_requested true)
        (assert (core.accept_status workspace job
                                    {:version 1
                                     :run job.run
                                     :sequence (+ job.sequence 1)
                                     :activity :idle
                                     :cwd workspace.path
                                     :session workspace.session})
                "The snapshot must be accepted")
        (assert (= :stopping (core.status workspace))
                (.. "A stop must stay visible: " (core.status workspace)))
        (set job.stop_requested nil)
        (assert (T.await #(core.stop_wait workspace job)))
        (T.await #(core.restart workspace))
        (local second (. core.jobs workspace.id))
        (assert (and (not= job second) (not second.exited)) "The restart must start a new run")
        (assert (not (vim.api.nvim_buf_is_valid job.buf)) "The old run's terminal must go")
        (each [name (vim.fs.dir (core.directory workspace))]
          (assert (or (not (or (name:match "^%x+%.json$") (name:match "%-task%.md$")))
                      (= second.run (name:sub 1 (length second.run))))
                  (.. "A spent run file was left behind: " name)))
        (assert (T.await #(core.stop_wait workspace second)))))))

(T.done "regressions: agent window (#1, #12, #30, #38, #64, #72)")
