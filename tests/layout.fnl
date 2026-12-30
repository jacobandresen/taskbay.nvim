;; Window geometry, pickers and the panel in an embedded editor (tests/harness.lua).
;; Run: make test T=layout
(local H ((require :harness) {:name :layout}))
(local {: rpc} H)
(local uv vim.uv)

;; Poll the child without nesting vim.wait, so a stuck rpc() fails instead of hanging.
(fn poll [timeout condition]
  (let [deadline (+ (uv.now) timeout)]
    (var met (condition))
    (while (and (not met) (< (uv.now) deadline))
      (vim.wait 10)
      (uv.update_time)
      (set met (condition)))
    met))

;; Wait until condition, which runs in the child with the extra arguments, returns true.
(fn await [condition ?message ?timeout ...]
  (let [args [...]]
    (assert (poll (or ?timeout 3000) #(H.lua condition (unpack args)))
            (or ?message "assertion failed!"))))

(fn mode? [mode] (poll 3000 #(= mode (. (rpc :nvim_get_mode) :mode))))

(fn input [text] (rpc :nvim_input text))
(fn resize [width height] (rpc :nvim_ui_try_resize width height))

;; Conditions and steps for the child.
(fn picker-open? [] (not= nil (_G.e2e.picker)))

(fn picker-title? [text]
  (let [picker (_G.e2e.picker)]
    (and (not= nil picker) (not= nil (picker.title:find text 1 true)))))

(fn preview? [...]
  (let [picker (_G.e2e.picker)]
    (and (not= nil picker)
         (accumulate [all true _ text (ipairs [...]) &until (not all)]
           (not= nil (picker.shown:find text 1 true))))))

(fn press [key] ((. (_G.e2e.picker) :press) key))

(fn hidden? [name] (= 0 (length (vim.fn.win_findbuf (. _G name)))))
(fn focused? [name] (= (vim.api.nvim_get_current_buf) (. _G name)))
(fn import-picker [] ((. (require :taskbay.remote) :import_picker)) nil)

(fn stub-empty-gh []
  (let [core (require :taskbay.core)]
    (set core.run (fn [argv ...]
                    (if (= :gh (. argv 1))
                        {:code 0 :stdout "[]"}
                        (_G.original_run argv ...))))))

(fn restore-core []
  (let [core (require :taskbay.core)]
    (set core.repository _G.original_repository)
    (set core.run _G.original_run)))

;; A committed file with a worktree change, so the diff picker has something to preview.
(vim.fn.writefile [:before] (.. H.repo :/file.txt))
(H.sh [:git :add :file.txt])
(H.sh [:git :commit :-m "Add file.txt"])
(vim.fn.writefile [:after] (.. H.repo :/file.txt))

(fn terminals []
  (H.lua (fn [temp]
           (let [core (require :taskbay.core)]
             (set vim.g.taskbay
                  (vim.tbl_extend :force (or vim.g.taskbay {})
                                  {:state_dir (.. temp :/layout-state) :remote_enabled true}))
             (set _G.LazyVim
                  {:root (setmetatable {:detectors {} :cache {}} {:__call (fn [] temp)})})
             (set _G.workspace {:id :test
                                :path temp
                                :common (.. temp :/.git)
                                :branch :main
                                :repo :test/repo
                                :number 42
                                :host :github.com
                                :title "Readable issue review"
                                :base_ref :main})
             (set core.workspaces.test _G.workspace)
             (core.open _G.workspace)
             nil)) H.repo)
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 buf (vim.api.nvim_create_buf false true)]
             (set _G.pi_terminal_buf buf)
             (tset vim.bo buf :bufhidden :hide)
             (vim.api.nvim_buf_call buf
                                    #(set _G.pi_terminal_job
                                          (vim.fn.jobstart [:sleep :30] {:term true})))
             (set core.jobs.test {: buf :channel _G.pi_terminal_job :activity :idle})
             (core.show _G.workspace)
             nil)))
  (assert (mode? :t))
  (input :<F6>)
  (await hidden? "F6 must hide Pi directly from terminal input" nil :pi_terminal_buf)
  (H.lua #(assert (= -1 (. (vim.fn.jobwait [_G.pi_terminal_job] 0) 1))
                  "Hiding must leave Pi running"))
  (input :<F6>)
  (await focused? "F6 must restore the same Pi terminal" nil :pi_terminal_buf)
  (H.lua (fn []
           (assert (= _G.pi_terminal_job (. vim.bo _G.pi_terminal_buf :channel)))
           (vim.cmd.stopinsert)
           ((. (require :taskbay.terminal) :toggle))
           (vim.fn.jobstop _G.pi_terminal_job)
           (vim.fn.jobwait [_G.pi_terminal_job] 3000)
           (tset (require :taskbay.core) :jobs :test nil)))
  ;; Let the pending stopinsert land before the standalone terminal requests insert mode.
  (assert (mode? :n) "Leaving the issue terminal")
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 executable (.. _G.workspace.path :/.git/pi-test-bin/pi)]
             (core.write executable
                         "#!/bin/sh\ntrap 'exit 0' TERM HUP\nwhile :; do sleep 1; done\n")
             (assert (vim.uv.fs_chmod executable 493))
             (set _G.original_path vim.env.PATH)
             (set vim.env.PATH (.. (vim.fs.dirname executable) ":" _G.original_path))
             (set vim.t.taskbay_workspace nil)
             ((. (require :taskbay.terminal) :toggle))
             (set _G.standalone_pi_buf (vim.api.nvim_get_current_buf))
             (set _G.standalone_pi_job vim.bo.channel)
             (assert (and (= :terminal vim.bo.buftype) (< 0 _G.standalone_pi_job))))))
  (let [terminal? (mode? :t)
        state (H.lua #{:mode (vim.fn.mode)
                       :buf (vim.api.nvim_get_current_buf)
                       :pi _G.standalone_pi_buf
                       :buftype vim.bo.buftype
                       :running (. (vim.fn.jobwait [_G.standalone_pi_job] 0) 1)})]
    (assert terminal? (.. "Standalone pi must open in terminal input: " (vim.inspect state))))
  (input :<F6>)
  (await hidden? "F6 must also hide a standalone Pi session" nil :standalone_pi_buf)
  (H.lua #(assert (= -1 (. (vim.fn.jobwait [_G.standalone_pi_job] 0) 1))
                  "Standalone Pi must keep running"))
  (input :<F6>)
  (await focused? "F6 must restore the same standalone conversation" nil :standalone_pi_buf)
  (H.lua (fn []
           (assert (= _G.standalone_pi_job vim.bo.channel))
           (vim.cmd.stopinsert)
           ((. (require :taskbay.terminal) :toggle))
           (vim.fn.jobstop _G.standalone_pi_job)
           (assert (not= -1 (. (vim.fn.jobwait [_G.standalone_pi_job] 3000) 1)))
           (set vim.env.PATH _G.original_path)
           (set vim.t.taskbay_workspace :test))))

(fn geometry []
  (each [_ width (ipairs [140 80])]
    (resize width 40)
    (H.lua (fn [] ((. (require :taskbay.review) :review) _G.workspace) nil))
    (await preview? (.. "Preview did not render at " width " columns") 5000 :+after)
    (H.lua (fn []
             (let [{: win : preview : title : hints : press} (_G.e2e.picker)
                   {:nvim_win_get_position position :nvim_win_get_width width} vim.api]
               (assert (title:find "working changes (1)" 1 true)
                       (.. "Diff title leads with scope and count: " title))
               (assert (hints:find "C-g all since base" 1 true) (.. "Hints name the keys: " hints))
               (assert (<= (+ (. (position win) 2) (width win)) (. (position preview) 2))
                       "The list overlaps the diff")
               (assert (> (width preview) (width win)) "Preview must be wider")
               (assert (<= (+ (. (position preview) 2) (width preview)) vim.o.columns)
                       "The preview must fit the editor")
               (press :q)))))
  (H.lua (fn []
           ((. (require :taskbay.ui) :dashboard))
           (let [config (vim.api.nvim_win_get_config 0)]
             (assert (and (= :editor config.relative) (<= config.width (- vim.o.columns 4))))
             (assert (and vim.wo.cursorline (= :no vim.wo.signcolumn)))
             (vim.cmd.close))))
  (resize 140 40)
  (H.lua (fn [] ((. (require :taskbay.ui) :dashboard)) nil))
  (resize 80 24)
  (H.lua (fn []
           (let [{: col : width} (vim.api.nvim_win_get_config 0)]
             (assert (<= (+ width 2) vim.o.columns)
                     "Workspace panel is wider than the resized editor")
             (assert (<= (+ col width 2) vim.o.columns)
                     "Workspace panel is off-screen after resize")
             (vim.cmd.close)))))

(fn import-issues []
  (resize 140 40)
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 remote (require :taskbay.remote)
                 store (require :taskbay.store)
                 root _G.workspace.path]
             (set _G.original_repository core.repository)
             (set _G.original_run core.run)
             (set _G.original_import remote.import_issues)
             (set core.repository
                  (fn [root kind]
                    (if (= :local kind)
                        (_G.original_repository root kind)
                        {:source :github
                         :root _G.workspace.path
                         :host :github.com
                         :repo :test/repo
                         :default_branch :main})))
             (fn reply [value] {:code 0 :stdout (vim.json.encode value)})
             (fn view [number]
               (when _G.fail_gh_view (error "view failed"))
               (reply {: number
                       :title "First issue"
                       :body "Issue preview body"
                       :state :CLOSED
                       :author {:login :octo}
                       :labels [{:name :bug}]
                       :assignees [{:login :kate}]
                       :milestone {:title :v1}
                       :comments [{:author {:login :kate} :body :Note}]}))
             (set core.run
                  (fn [argv ...]
                    (let [[command _ verb id] argv]
                      (when (and (= :gh command) (= :list verb))
                        (set _G.last_gh_list_argv argv))
                      (if (not= :gh command) (_G.original_run argv ...)
                          (= :view verb) (view (tonumber id))
                          (reply [{:number 1
                                   :title "First issue"
                                   :labels [{:name :bug}]
                                   :state :closed}
                                  {:number 2 :title "Second issue"}
                                  {:number 3 :title "Third issue"}])))))
             (set _G.dup_task
                  (store.create {: root :source :local :host :local :repo :test/repo}
                                "Already imported"))
             (store.set_meta _G.dup_task {:origin "github.com/test/repo#1"})
             (set remote.import_issues
                  (fn [repo issues] (set _G.selected_issues {:repo repo.repo : issues})))
             ((. (require :taskbay.ui) :dashboard))
             (set _G.issue_dashboard_win (vim.api.nvim_get_current_win)))))
  (H.lua (fn [] (vim.cmd.close) ((. (require :taskbay.remote) :import_picker)) nil))
  (await picker-open?)
  (await preview? "Import picker previews issue body and metadata" nil "Issue preview body"
         "author: @octo")
  (H.lua (fn []
           (let [editor (require :taskbay.editor)
                 open editor.open
                 {: go : press : lines} (_G.e2e.picker)
                 first (. lines 1)]
             (var viewed nil)
             (set editor.open #(set viewed $1))
             ;; Back on an item, its fetched detail is shown again.
             (go "Second issue")
             (go "First issue")
             (assert (: (. (_G.e2e.picker) :shown) :find "Issue preview body" 1 true)
                     "A fetched issue is not loaded again")
             (assert (and (first:find "[bug]" 1 true) (first:find "(closed)" 1 true)
                          (first:find "(imported #1)" 1 true))
                     (.. "Rows show labels, state, and imported badge: " first))
             (press :<C-o>)
             (assert (and viewed (= 1 viewed.number) (= :test/repo viewed.repo)))
             (assert (and (= _G.workspace.path viewed.path) (= :github.com viewed.host)))
             (set editor.open open)
             (set _G.fail_gh_view true)
             ((. (require :taskbay.remote) :import_picker))
             nil)))
  (await preview? "Failed preview surfaces an inline message" nil "Failed to load issue")
  (H.lua (fn []
           (set _G.fail_gh_view nil)
           ((. (_G.e2e.picker) :press) :<C-a>)))
  (await picker-title? "Ctrl-a toggles @me assignee filter" nil "(@me)")
  (H.lua (fn []
           (assert (and (vim.tbl_contains _G.last_gh_list_argv :--assignee)
                        (vim.tbl_contains _G.last_gh_list_argv "@me")))
           (let [{: hints : press} (_G.e2e.picker)]
             (assert (and (hints:find "C-a everyone" 1 true) (hints:find "C-t all" 1 true))
                     (.. "Import hints reflect the next toggle state: " hints))
             (press :<C-t>))))
  (await picker-title? "Ctrl-t toggles all/open state filter" nil "(@me, all)")
  (H.lua (fn []
           (assert (and (vim.tbl_contains _G.last_gh_list_argv :--state)
                        (vim.tbl_contains _G.last_gh_list_argv :all)))
           ((. (require :taskbay.store) :delete) _G.dup_task)
           (let [{: hints : press} (_G.e2e.picker)]
             (assert (hints:find "C-t open" 1 true)
                     (.. "All-state hints offer C-t open: " hints))
             (press :q)
             ((. (require :taskbay.remote) :import_picker))
             nil)))
  (await picker-open?)
  (H.lua press :<C-l>)
  (await picker-open? "Ctrl-l reloads with more issues")
  (H.lua #(assert (not (vim.api.nvim_win_is_valid _G.issue_dashboard_win))
                  "GitHub picker replaces the workspace panel"))
  (input "/Second<CR>")
  (await #(not= nil (: ((. (_G.e2e.picker) :current)) :find "Second issue" 1 true))
         "/ must search the list")
  (input :gg<Tab><Tab><Tab>k<Tab>)
  (await #(= 2 (length (vim.tbl_filter #(vim.startswith $ "●") (. (_G.e2e.picker) :lines))))
         "Tab must mark and unmark issues")
  (input :<CR>)
  (await #(not= nil _G.selected_issues))
  (H.lua (fn []
           (let [{: repo : issues} _G.selected_issues]
             (assert (and (= :test/repo repo) (= 2 (length issues))))
             (assert (not= (. issues 1 :number) (. issues 2 :number))))))
  (H.lua import-picker)
  (await picker-open?)
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 {: press} (_G.e2e.picker)]
             (set core.repository
                  #(error "Server search must retain the selected repository"))
             (set core.input (fn []
                               (set _G.search_thread (coroutine.running))
                               (coroutine.yield)))
             (press :<C-s>))))
  ;; The prompt opens once the picker has closed (scheduled).
  (await #(not= nil _G.search_thread) "The search prompt must open")
  (H.lua (fn [] (assert (coroutine.resume _G.search_thread :needle)) nil))
  (await picker-open? "Server search must keep its original repository across asynchronous input")
  (H.lua (fn []
           (let [{: title} (_G.e2e.picker)]
             (assert (title:find "(search: \"needle\")" 1 true)
                     (.. "Import title shows active search query: " (tostring title)))))))

(fn dashboard-refresh []
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 ui (require :taskbay.ui)
                 store (require :taskbay.store)
                 workspace _G.workspace]
             (fn line [row] (. (vim.api.nvim_buf_get_lines 0 (- row 1) row false) 1))
             (fn cursor-row [] (. (vim.api.nvim_win_get_cursor 0) 1))
             (fn changed [] (core.changed) (vim.wait 10 #false)) ; announced once Neovim gets to it
             (fn footer [] (vim.inspect (. (vim.api.nvim_win_get_config 0) :footer)))
             (fn footer? [text] (: (footer) :find text 1 true))

             (fn set-row [row]
               (vim.api.nvim_win_set_cursor 0 [row 0])
               (vim.api.nvim_exec_autocmds :CursorMoved {:buffer 0}))

             (fn move-to [number]
               (let [row (faccumulate [found nil row 4 (vim.api.nvim_buf_line_count 0) &until found]
                           (when (: (line row) :find (.. "#" number) 1 true) row))]
                 (set-row (assert row (.. "Row not found: #" number)))))

             (fn add [id fields]
               (tset core.workspaces id
                     (vim.tbl_extend :force workspace (vim.tbl_extend :force {: id} fields))))

             ((. (_G.e2e.picker) :press) :q)
             (set core.repository _G.original_repository)
             (set core.run _G.original_run)
             (tset (require :taskbay.remote) :import_issues _G.original_import)
             (add :second {:number 43 :title "Second issue"})
             (set vim.t.taskbay_workspace :second)
             (ui.dashboard)
             (assert (: (line (cursor-row)) :find "#43" 1 true)
                     "Opening the panel from a task tab pre-selects that task")
             (assert (footer? "p start") (.. "Prepared footer must say p start: " (footer)))
             (assert (footer? "I import")
                     (.. "Footer shows I import when remote is enabled: " (footer)))
             ;; Moving the cursor into the panel header clamps back to the first task row.
             (set-row 1)
             (assert (= 4 (cursor-row)) "Cursor must clamp to the first task row")
             (add :missing_ws {:number 44
                               :title "Missing worktree"
                               :path (.. workspace.path :/no-such-dir)})
             (changed)
             (move-to 44)
             (assert (footer? "worktree missing") (.. "Missing footer: " (footer)))
             (set core.workspaces.missing_ws nil)
             (let [status core.status]
               (set core.status #(if (= :second $1.id) :external (status $1)))
               (changed)
               (move-to 43)
               (assert (footer? "running elsewhere") (.. "External footer: " (footer)))
               (set core.status status))
             (set vim.t.taskbay_workspace :test)
             (set-row 5)
             (add :earlier {:number 1 :title "Inserted issue"})
             (changed)
             (let [row (cursor-row)]
               (assert (: (line row) :find "#43" 1 true)
                       "Live refresh must preserve the selected workspace, not its old row")
               ;; The header names agents waiting for an answer only when there are any.
               (set core.jobs.second {:activity :waiting})
               (set core.jobs.other {:activity :idle})
               (changed)
               (let [header (line 1)]
                 (assert (header:find "2 of 3 agents running  ·  1 waiting for you (w)  ·  3 tasks" 1
                                      true)
                         header))
               (set core.jobs.other nil)
               (assert (not (footer? "c continue")) "Busy agent must hide c continue")
               (set core.jobs.second.activity :idle)
               (changed)
               (assert (footer? "c continue") "Idle agent shows c continue")
               ;; Finished tasks go last, but not one whose agent runs again.
               (let [{: second : test} core.workspaces]
                 (set (second.finished test.finished) (values true true))
                 (changed)
                 (assert (and (: (line (- row 1)) :find "#43" 1 true) (: (line row) :find "#42" 1 true))
                         (line row))
                 (set (second.finished test.finished) nil)
                 (changed))
               (let [second core.workspaces.second]
                 (set second.title (string.rep "Long task title " 10))
                 (set second.actions_done 2)
                 (set second.actions_total 5))
               (changed)
               (let [long-line (line row)]
                 (assert (long-line:find "  2/5$" 1)
                         (.. "Checklist progress must not be clipped: " long-line))
                 (assert (<= (vim.fn.strdisplaywidth long-line) (vim.api.nvim_win_get_width 0))
                         (.. "Row with progress must fit window width: " long-line))))
             (set core.jobs.second nil)
             (vim.cmd.close)
             ;; Pressing f on a workspace from outside its tab opens that workspace's tab first.
             (let [task (store.create {:root workspace.path
                                       :source :local
                                       :host :local
                                       :repo :test/repo} "Local field routing")]
               (set core.workspaces.local_f
                    {:id :local_f
                     :source :local
                     :task_root workspace.path
                     :task_file task.task_file
                     :path workspace.path
                     :common workspace.common
                     :branch :main
                     :base_ref :main
                     :repo :test/repo
                     :host :local
                     :number task.number
                     :title task.title})
               (vim.cmd.tabnew)
               ;; Opening the panel from a standalone task buffer pre-selects that task's row.
               ((. (require :taskbay.editor) :open) task)
               (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10))
               (ui.dashboard)
               (assert (: (line (cursor-row)) :find "Local field routing" 1 true)
                       "Panel pre-selects the edited local task buffer")
               (vim.fn.feedkeys :f :xt)
               (assert (vim.wait 3000
                                 #(not= nil (: (vim.api.nvim_buf_get_name 0) :find
                                               "task://fields/" 1 true))
                                 10))
               (assert (= core.workspaces.local_f (core.current))
                       "Pressing f on a workspace switches to its tab")
               ;; Opening the panel from Fields also pre-selects that task.
               (set vim.t.taskbay_workspace nil)
               (ui.dashboard)
               (assert (: (line (cursor-row)) :find "Local field routing" 1 true)
                       "Panel pre-selects the task when opened from its Fields buffer")
               (vim.cmd.close)
               (set vim.t.taskbay_workspace :local_f)
               (vim.cmd :tabclose)
               (vim.cmd :tabclose)
               (set core.workspaces.local_f nil)
               ;; As X does, with its buffers: one left open on the deleted file raises E211 at
               ;; some later point, and that prompt swallows the next key.
               (core.delete_pending task)
               nil)))))

(fn empty-panel []
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 root _G.workspace.path]
             (set core.repository
                  #{: root :task_root root :source :local :host :local :repo :test/empty}))))
  (H.lua stub-empty-gh)
  (H.lua (fn []
           ((. (require :taskbay.ui) :dashboard))
           (set _G.empty_dashboard_win (vim.api.nvim_get_current_win))))
  (H.lua (fn []
           (assert (vim.api.nvim_win_is_valid _G.empty_dashboard_win)
                   "The empty panel must stay open before creating")
           (assert (not= nil (. (vim.fn.maparg :i :n false true) :buffer))
                   "i must stay a panel key")))
  (input "?")
  (await #(accumulate [found false _ win (ipairs (vim.api.nvim_list_wins)) &until found]
            (let [buf (vim.api.nvim_win_get_buf win)
                  text (table.concat (vim.api.nvim_buf_get_lines buf 0 -1 false) "\n")]
              (not= nil (text:find "n  new task" 1 true))))
         "The visible help shortcut must open actionable task help")
  (input "? n")
  (await #(= :acwrite vim.bo.buftype)
         "n must open an editable blank task from an empty workspace panel")
  (H.lua #(assert (not (vim.api.nvim_win_is_valid _G.empty_dashboard_win))
                  "Creating a task closes the empty panel"))
  (H.lua #(assert (= "# " (. (vim.api.nvim_buf_get_lines 0 0 -1 false) 1))))
  (assert (mode? :i) "A blank task must be ready for typing its title")
  (input "My self-written task<CR><CR>My own instructions.<Esc>:write<CR>")
  ;; The panel the task was written from comes back, focused, on the new task.
  (await #(= :taskbay vim.bo.filetype)
         "Saving a task written from the panel brings the panel back")
  (input :q)
  (await #(and (not= nil vim.b.taskbay_task) (= :local vim.b.taskbay_task.target.source))
         "A user must be able to type and save a new task using normal editor keys")
  (H.lua (fn []
           (let [{: title : body} ((. (require :taskbay.store) :get) vim.b.taskbay_task.target)]
             (assert (and (= "My self-written task" title)
                          (body:find "My own instructions." 1 true)))
             (assert (not (body:find "Acceptance criteria" 1 true))
                     "Do not insert a predefined task")
             (assert (and (not vim.bo.modified) (= "" vim.bo.buftype))))))
  (H.lua restore-core))

(fn empty-import []
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 root _G.workspace.path]
             (set core.repository #{: root :host :github.com :repo :test/none}))))
  (H.lua stub-empty-gh)
  (H.lua import-picker)
  (await picker-title? "An empty import says there are no open issues" nil "No open issues")
  (H.lua press :q)
  (H.lua restore-core))

(H.run (.. "taskbay layout: diff geometry, live resizing, multiselection, scoped search and "
           "dashboard refresh passed")
       (fn []
         (H.boot)
         (resize 140 40)
         (terminals)
         (geometry)
         (import-issues)
         (dashboard-refresh)
         (empty-panel)
         (empty-import)))
