;; Run: make test T=tasks
(local T ((require :lib) {:name :tasks}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local {: temp : messages : await : fails} T)
(T.root (.. temp "/repo"))
(local run core.run)
(set core.run (fn [argv ...]
                (assert (not= :gh (. argv 1)) "Local tasks must never invoke gh")
                (run argv ...)))

(fn exists? [path] (not= nil (vim.uv.fs_stat path)))
(fn read [path] (table.concat (vim.fn.readfile path) "\n"))
(fn log [] (table.concat messages "\n"))
(fn last-message [] (. messages (length messages)))
(fn feed [keys] (vim.fn.feedkeys keys :xt))
(fn set-lines [buf first lines] (vim.api.nvim_buf_set_lines buf first -1 false lines))
(fn buffer-target [] (?. vim.b.taskbay_task :target))
(fn buffer-number [] (?. (buffer-target) :number))

;; The task prompt passed to the agent as @file.
(fn prompt-of [argv]
  (let [path (accumulate [found nil _ arg (ipairs argv)]
               (if (= "@" (arg:sub 1 1)) (arg:sub 2) found))]
    (when path (read path))))

(T.create_repository :repo {:code.txt [:Original]})
(T.case "offline providers, safe files, editing, new-task launch and session resume"
  (fn []
    (local repo (await #(core.repository (.. temp "/repo"))))
    (fn task-path [name] (.. repo.root "/.tasks/" name))
    (fn count [] (length (tasks.list repo)))
    (assert (and (= :local repo.source) (= (.. temp "/repo") repo.task_root)))
    (each [_ source (ipairs [:other false])]
      (fails #(tasks.repository repo.root source) "Unknown task source"))
    (fn identity [number] (tasks.identity {:source :local :task_root repo.root : number}))
    (each [_ number (ipairs [0 -1 1.5 9007199254740992 math.huge])]
      (fails #(identity number) "positive safe integer"))
    (assert (not= (identity 1000000000000001) (identity 1000000000000002))
            "Large valid task IDs must not collide through scientific notation")
    (each [_ lines (ipairs [[] [:Title "" :Body] ["# Title" :Body]])]
      (fails #(tasks.parse lines) "Keep '# Title'"))
    (fails #(tasks.parse ["# " "" :Body]) "Write the task's title after '# '")
    (local progress
           (tasks.actions {:body (.. "Intro\n- [ ] first\n- [x] second\n* [X] third\n- [ ]\n"
                                     "- plain line")}))
    (assert (and (= 2 progress.done) (= 4 progress.total)) (vim.inspect progress))
    (assert (vim.deep_equal (tasks.unchecked {:body (.. "Intro\n  - [ ] first\n- [x] second\n"
                                                        "* [ ] third\n- [ ] fourth")}
                                             2)
                            ["- [ ] first" "* [ ] third"])
            "unchecked returns up to limit trimmed unchecked items")
    (each [_ task (ipairs [{:body "no checklist"} {}])]
      (assert (= 0 (. (tasks.actions task) :total)) "Tasks may have no action list"))
    (let [remote-repo {:host :github.com :repo :test/repo :root repo.root}
          issue {:host :github.com :repo :test/repo :number 1 :path repo.root}]
      (each [_ call (ipairs [#(tasks.repository repo.root :github)
                             #(tasks.list remote-repo)
                             #(tasks.get issue)
                             #(tasks.update issue :Title :Body)
                             #(tasks.create remote-repo :Title :Body)])]
        (fails call "issue tracker integration is disabled")))
    (local a (tasks.create repo "Improve search"))
    (local b (tasks.create repo "Fix login"))
    (assert (and (= 1 a.number) (= 2 b.number) (= :001-improve-search.md a.task_file)))
    (assert (= "" (. (tasks.get a) :body)) "New tasks must not insert boilerplate")
    (local body "Status: active\n\n## Acceptance criteria\n\n- [ ] Resume reliably.")
    (tasks.update a "Resumable search" body)
    (assert (and (= "Resumable search" (. (tasks.get a) :title)) (= body (. (tasks.get a) :body))))
    (local matches (tasks.list repo :RESUME 50))
    (assert (and (= 1 (length matches)) (= a.number (. matches 1 :number)))
            "Search titles and bodies locally")
    (assert (= 1 (length (tasks.list repo "" 1))))
    (fails #(tasks.create repo "Title\nwith newline") :single-line)
    (fails #(tasks.update a "Title\nwith newline" :Invalid) :single-line)
    (assert (= body (. (tasks.get a) :body)) "Invalid updates must leave task files intact")
    (local duplicate (task-path :001-duplicate.md))
    (core.write duplicate "# Duplicate\n\nBody\n")
    (fails #(tasks.create repo :Another) "Duplicate local task ID")
    (assert (not (exists? (task-path :.create.lock))) "Creation failures release their lock")
    (assert (vim.uv.fs_unlink duplicate))
    ;; A lock left by a crash must not block creation forever; a fresh one is respected.
    (local lock (task-path :.probe.lock))
    (core.write lock "")
    (assert (not (core.exclusive lock)) "A fresh lock is respected")
    (assert (vim.uv.fs_utime lock (- (os.time) 60) (- (os.time) 60)))
    (vim.uv.fs_close (pick-values 1 (assert (core.exclusive lock) "A stale lock is replaced")))
    (assert (vim.uv.fs_unlink lock))
    ;; Metadata sidecar: '.tasks/NNN.json' keeps the Markdown file minimal while
    ;; storing the imported snapshot, editable fields and relations.
    (local c (tasks.create repo "Imported issue" "Snapshot below."))
    (tasks.set_meta c {:labels [:bug :cli]
                       :assignees [:jacob]
                       :milestone :v1
                       :state :open
                       :relations [{:kind :relates :target "github.com/test/repo#42"}]
                       :origin "github.com/test/repo#42"
                       :issue {:body :snapshot
                               :comments [{:body :C}]
                               :labels [{:name :bug}]
                               :title "Imported issue"
                               :url "https://github.com/test/repo/issues/42"}})
    (let [meta (tasks.get_meta c)]
      (assert (and (= :cli (. meta.labels 2)) (= :C (. meta.issue.comments 1 :body)))
              "The sidecar round-trips its snapshot and fields"))
    (assert (= :cli (. (tasks.get c) :meta :labels 2)) "get() exposes the sidecar as .meta")
    (tasks.update c "Renamed import" "Edited body")
    (let [meta (tasks.get_meta c)]
      (assert (and (= "Renamed import" (. (tasks.get c) :title))
                   (= "Edited body" (. (tasks.get c) :body))))
      (assert (and (= :jacob (. meta.assignees 1)) (= "Imported issue" meta.issue.title))
              "Local edits must keep the stored issue snapshot and metadata intact")
      (assert (= "github.com/test/repo#42" (. meta.relations 1 :target)) "Relations round-trip"))
    (tasks.set_meta c {})
    (assert (not (exists? (tasks.meta_path c))) "Empty metadata must remove the sidecar")
    (core.write (tasks.meta_path c) "{ not json }")
    (fails #(tasks.get_meta c) "one JSON object")
    (assert (vim.uv.fs_unlink (tasks.meta_path c)))
    (core.write (task-path :999.json) "{}")
    ;; Listing skips and reports a malformed entry; creating a task still refuses it.
    (let [(listed problems) (tasks.list repo)]
      (assert (and (= 3 (length listed)) (T.has problems "metadata 999.json has no"))
              (vim.inspect problems)))
    (fails #(tasks.create repo :Blocked) "metadata 999.json has no")
    (assert (vim.uv.fs_unlink (task-path :999.json)))
    (assert (= nil (next (. (tasks.get a) :meta)))
            "Tasks without a sidecar read as empty metadata")
    (tasks.delete c)
    (assert (and (= 2 (count)) (exists? (task-path :002-fix-login.md))))
    (assert (not (exists? (task-path :003.json))) "Deleting a task removes its metadata")
    ;; A deleted task must not resolve again from its remembered filename.
    (fails #(tasks.get c) "does not match")
    (fails #(tasks.meta_path c) "does not match")
    ;; A forgotten filename (renamed on disk elsewhere) is re-scanned by ID.
    (fn get-as [overrides] (tasks.get (vim.tbl_extend :force a overrides)))
    (assert (= "Resumable search" (. (get-as {:task_file :001-improve-search.md}) :title))
            "A stale remembered filename must be re-scanned by its ID")
    (local invalid (task-path :9007199254740992-too-large.md))
    (core.write invalid "# Invalid\n\nBody\n")
    (let [(_ problems) (tasks.list repo)]
      (assert (T.has problems "Invalid task ID") (vim.inspect problems)))
    (fails #(tasks.create repo :Blocked) "Invalid task ID")
    (assert (vim.uv.fs_unlink invalid))
    (core.write (.. temp "/outside.md") "# Outside\n\nDo not edit\n")
    (local escape (task-path :999-escape.md))
    (assert (vim.uv.fs_symlink (.. temp "/outside.md") escape))
    (fails #(get-as {:number 999 :task_file :999-escape.md}) "stay inside .tasks")
    (assert (vim.uv.fs_unlink escape))
    (fails #(get-as {:task_file "../001-improve-search.md"}) "does not match")

    (local workspace (await #(core.prepare repo a :HEAD true)))
    (assert (and (= :task/1-resumable-search workspace.branch)
                 (workspace.path:match "%-worktrees/1%-resumable%-search$"))
            (.. workspace.branch " " workspace.path))
    (assert (and (= :local workspace.source) (= repo.root workspace.task_root)))
    (assert (and (= a.task_file workspace.task_file)
                 (= (tasks.identity a) (tasks.identity workspace))))
    (local github {:source :github
                   :host :github.com
                   :repo :test/repo
                   :root repo.root
                   :common repo.common})
    (fn prepare-issue [] (core.prepare github {:number 1 :title "GitHub issue"} :HEAD true))
    (fails prepare-issue :disabled)
    (T.configure {:remote_enabled true})
    (local github-workspace (await prepare-issue))
    (T.configure {:remote_enabled false})
    (assert (and (not= workspace.id github-workspace.id)
                 (not= workspace.path github-workspace.path))
            "A local task and GitHub issue with the same number must have distinct worktrees")
    (assert (not (exists? (.. workspace.path "/.tasks")))
            "Untracked task files are not copied into worktrees")
    (local from-worktree (await #(core.repository workspace.path)))
    (assert (and (= repo.root from-worktree.root)
                 (= "Resumable search" (. (tasks.list from-worktree) 1 :title))))
    (core.setup)
    (core.open workspace)
    (fn start [target]
      (await #(core.start target))
      (. core.jobs target.id))
    (fn stop [target job]
      (core.stop target)
      (vim.wait 4000 #job.exited 10))
    (fn passed? [job arg] (vim.tbl_contains job.argv arg))
    (local job (start workspace))
    (assert (vim.wait 5000 #(not= nil job.sequence) 10) (log))
    (assert (= :ollama/mellum job.model))
    (local first-prompt (prompt-of job.argv))
    (assert (and first-prompt (T.has first-prompt "Resume reliably."))
            "Load local task context when starting pi")
    (assert (T.has first-prompt "Actions (`- [ ]`)")
            "The task prompt explains the action list workflow")
    (assert (not (passed? job :--model)) "Local tasks inherit pi-agent model settings")
    (assert (passed? job "Implement the attached task."))
    (editor.open)
    (local buf (vim.api.nvim_get_current_buf))
    (assert (= (tasks.file a) (vim.api.nvim_buf_get_name buf))
            "Edit the canonical task, not a stale worktree copy")
    (set-lines buf 0 ["# Search checkpoint" "" "Status: active" "" "- [ ] Next step"])
    (vim.cmd "silent write")
    (assert (vim.wait 3000
                      #(and (vim.api.nvim_buf_is_valid buf)
                            (not= nil (: (vim.api.nvim_buf_get_name buf) :find
                                         "001%-search%-checkpoint%.md$")))
                      10)
            "Task title rename did not settle")
    (assert (and (= "Search checkpoint" (. (tasks.get a) :title))
                 (= "Search checkpoint" workspace.title)))
    (assert (= "Search checkpoint" (. vim.b buf :taskbay_task :target :title))
            "Local task save updates the buffer target title for Fields")
    (var sent nil)
    (local restore-send (T.stub vim.api :nvim_chan_send
                                (fn [channel text]
                                  (assert (= job.channel channel))
                                  (set sent text))))
    (set core.input #"Break the remaining work into smaller steps.")
    (editor.agent buf)
    (restore-send)
    (assert (and sent (T.has sent "Edit only the local task file") (T.has sent (tasks.file a))))
    (tasks.update a "External checkpoint" body)
    (await #(core.refresh workspace))
    (assert (= "External checkpoint" workspace.title)
            "Refresh local titles after pi edits the source file")
    (editor.publish buf)
    (assert (T.has (last-message) "nothing to publish"))
    (assert (stop workspace job))
    (local resumed (start workspace))
    (assert (and (passed? resumed :--session)
                 (not (passed? resumed "Implement the attached task."))))
    (assert (stop workspace resumed))
    ;; A restart opens a new conversation; its prompt must tell pi to pick up where the previous
    ;; left off.
    (await #(core.restart workspace))
    (local restarted (. core.jobs workspace.id))
    (local restart-prompt (prompt-of restarted.argv))
    (assert (and restart-prompt
                 (T.has restart-prompt "A previous run stopped in this worktree")
                 (T.has restart-prompt "Focus on one") (not (T.has first-prompt "Focus on one")))
            "A restarted task instructs pi to pick up the existing worktree work")
    (assert (stop workspace restarted))
    (local restored
           (T.load_core))
    (restored.load)
    (local restored-workspace (. restored.workspaces workspace.id))
    (assert (= a.task_file restored-workspace.task_file))
    (assert (= "External checkpoint" (. (tasks.get restored-workspace) :title)))
    (assert (= nil (next restored.jobs)) "Restoring local task metadata must not start agents")

    (local ui (require :taskbay.ui))
    (ui.setup)
    (ui.setup) ; a second setup replaces the key-mapping poll instead of adding one
    (let [{: notify} vim]
      (var reports 0)
      (local restore-notify
             (T.stub vim :notify
                     (fn [message ...]
                       (if (T.has (tostring message) "poll probe")
                           (set reports (+ reports 1))
                           (notify message ...)))))
      (local restore-maparg (T.stub vim.fn :maparg #(error "poll probe" 0)))
      ;; the poll runs every two seconds: at least two failing polls
      (vim.wait 2700)
      (restore-maparg)
      (restore-notify)
      (vim.cmd "messages clear") ; also TaskbayChanged asks for the mappings
      (assert (= 1 reports) (.. "A failing key-mapping poll reports once, got " reports)))
    ;; GitHub keys exist (and appear in which-key) only while the integration is on.
    (fn panel-buf []
      (accumulate [found nil _ candidate (ipairs (vim.api.nvim_list_bufs)) &until found]
        (when (: (vim.api.nvim_buf_get_name candidate) :find "^taskbay://panel/") candidate)))
    (fn panel-wins [] (vim.fn.win_findbuf (or (panel-buf) -1)))
    (fn panel-shown? [] (< 0 (length (panel-wins))))
    (fn focus-panel [] (vim.api.nvim_set_current_win (. (panel-wins) 1)))
    (fn panel-row [text]
      (when (panel-shown?)
        (accumulate [row nil
                     index line (ipairs (vim.api.nvim_buf_get_lines (panel-buf) 0 -1 false))
                     &until row]
          (when (T.has line text) index))))
    (fn key-desc [key]
      (focus-panel)
      (let [mapping (vim.fn.maparg key :n false true)]
        (or (and (= :table (type mapping)) mapping.desc) :missing)))
    (fn unmapped? [key] (= :missing (key-desc key)))
    (fn panel-footer []
      (let [footer (or (. (vim.api.nvim_win_get_config (. (panel-wins) 1)) :footer) "")]
        (if (= :table (type footer))
            (table.concat (icollect [_ chunk (ipairs footer)]
                            (or (and (= :table (type chunk)) (. chunk 1)) (tostring chunk))))
            footer)))
    (assert (= false (. (core.settings) :remote_enabled))
            "Tests run with the GitHub integration off")
    (ui.dashboard)
    (assert (and (unmapped? :e) (unmapped? :I) (unmapped? :S) (unmapped? :g))
            "The dashboard must not map GitHub actions while the integration is off")
    (assert (and (not (T.has (panel-footer) :export)) (T.has (panel-footer) "? help"))
            (: "The footer must not list GitHub actions while the integration is off (footer=%s)"
               :format (panel-footer)))
    ;; The footer lists only what the selected row can do: here a stopped workspace.
    (assert (and (T.has (panel-footer) "R restart") (T.has (panel-footer) "m finish")
                 (not (T.has (panel-footer) "x stop")))
            (: "The footer must follow the selected row (footer=%s)" :format (panel-footer)))
    (assert (and (= "Finish (Commit + Merge)" (key-desc :m)) (= :Diff (key-desc :d))
                 (= "Start / Resume Agent" (key-desc :p)))
            "Dashboard keys carry descriptions")
    (each [_ key (ipairs [:a :D :E :Q :i :g])]
      (assert (unmapped? key) (.. "Duplicate or hint key must not be mapped: " key)))
    (local panel-win (vim.api.nvim_get_current_win))
    (feed "?")
    (local help-lines (vim.api.nvim_buf_get_lines 0 0 -1 false))
    (local help-text (table.concat help-lines "\n"))
    (assert (and (T.has help-text "n  new task") (T.has help-text "GitHub is off"))
            "The help lists creation and says how to enable GitHub")
    (each [_ line (ipairs help-lines)]
      (assert (<= (vim.fn.strdisplaywidth line) 72)
              (.. "Help line overflows 72-col popup: " line)))
    (feed :q)
    (assert (= panel-win (vim.api.nvim_get_current_win)) "Closing the help returns to the panel")
    ;; Space a s appears only while pi runs, Space a v only while a task is
    ;; selected; actions owned by the panel are never mapped globally.
    (local live? (< 0 (core.live)))
    (local selected? (or (not= nil (core.current)) (not= nil (buffer-target))))
    (fn maps-follow? [task?]
      (accumulate [ok true
                   _ [lhs mapped?] (ipairs [[:<leader>as live?] [:<leader>av task?]
                                            [:<leader>aa false] [:<leader>ag false]
                                            [:<leader>ae false] [:<leader>af false]
                                            [:<leader>aR false] [:<leader>am false]])
                   &until (not ok)]
        (= mapped? (not= "" (vim.fn.maparg lhs :n)))))
    (assert (vim.wait 4000 #(maps-follow? selected?) 20)
            "The pi key mappings must follow the running-agent and task-selection state")
    ;; In a tab with no current task the task keys must disappear.
    (vim.cmd.tabnew)
    (vim.cmd.enew)
    (local unselected-ok (vim.wait 4000 #(maps-follow? false) 20))
    (vim.cmd.tabclose)
    (assert unselected-ok "Task command mappings must be absent when no task is selected")
    (ui.toggle_remote)
    (assert (and (. (core.settings) :remote_enabled)
                 (not (vim.api.nvim_buf_is_valid (or (panel-buf) -1))))
            "Toggling must close a stale dashboard so its keys rebuild")
    (assert (vim.wait 3000 panel-shown? 10) "and open it again")
    (assert (and (= "Export to a New GitHub Issue" (key-desc :e))
                 (= "Import GitHub Issues" (key-desc :I))
                 (= "Sync All GitHub Issues" (key-desc :S)))
            (: (.. "The dashboard maps GitHub actions with descriptions while the integration "
                   "is on (e=%s I=%s S=%s)")
               :format (key-desc :e) (key-desc :I) (key-desc :S)))
    (assert (and (unmapped? :g) (unmapped? :i))
            "The dashboard must not offer a task or GitHub issue picker (panel-only selection)")
    (ui.toggle_remote) ; restore the off state for the rest of the suite
    (assert (= false (. (core.settings) :remote_enabled)))
    (ui.dashboard)
    (assert (vim.wait 5000
                      #(and (panel-shown?) (< 4 (vim.api.nvim_buf_line_count (panel-buf))))
                      10)
            (log))
    ;; Tasks are selected from the workspace panel rows only; v views the row's task.
    (feed :v)
    (assert (vim.wait 3000 #(= :local (?. (buffer-target) :source)) 10))
    (vim.cmd "TaskbayNew Review the remaining tests")
    (assert (vim.wait 5000 #(= 3 (buffer-number)) 10) (log))
    (assert (and (= 3 (count)) (. core.jobs workspace.id :exited))
            "Creating a task opens its Markdown without starting an agent")
    (local restore-input
           (T.stub core :input
                   #(error (.. "New tasks must open directly, without asking for a predefined "
                               "title"))))
    (vim.cmd :TaskbayNew)
    (assert (vim.wait 5000 #(= :acwrite vim.bo.buftype) 10))
    (local draft (vim.api.nvim_get_current_buf))
    (assert (and (= 3 (count)) (= "# " (. (vim.api.nvim_buf_get_lines draft 0 -1 false) 1)))
            "An empty task must not create an invalid file")
    (assert (T.has vim.wo.winbar ":write creates"))
    (vim.cmd "silent write")
    (assert (and vim.bo.modified (= 3 (count))
                 (T.has (last-message) "Write the task's title after '# '"))
            "A missing title must leave the draft editable and create no task")
    (set-lines draft 0 ["# My own task" "" "My description." "" "- [ ] My next step"])
    (vim.api.nvim_cmd {:cmd :write :args [(.. temp "/elsewhere.md")]} {})
    (assert (and (not (exists? (.. temp "/elsewhere.md"))) (= 3 (count))
                 (T.has (last-message) "without a filename"))
            "Do not silently ignore a requested destination")
    (vim.cmd "silent write")
    (assert (vim.wait 5000 #(= 4 (buffer-number)) 10) (log))
    (local own (buffer-target))
    (assert (and (= "" vim.bo.buftype) (not vim.bo.modified)
                 (= :004-my-own-task.md own.task_file)))
    (assert (= "My description.\n\n- [ ] My next step" (. (tasks.get own) :body))
            "Keep the user's own Markdown")
    (set-lines draft 2 ["A second edit."])
    (vim.cmd "silent write")
    (assert (and (= 4 (count)) (= "A second edit." (. (tasks.get own) :body)))
            "Later saves update the task instead of creating another one")
    (ui.dashboard)
    (var row nil)
    (assert (vim.wait 5000
                      (fn []
                        (set row (panel-row "#4 My own task"))
                        (not= nil row))
                      10)
            (.. "The written task must be selectable in the workspace panel: " (log)))
    (vim.api.nvim_win_set_cursor (. (panel-wins) 1) [row 0])
    (feed :p)
    (assert (vim.wait 10000
                      (fn []
                        (let [active (core.current)
                              running (and active (. core.jobs active.id))]
                          (and active (= own.number active.number) (= :local active.source)
                               running (not= nil running.sequence) (not running.exited))))
                      10)
            (log))
    (local active (core.current))
    (var running (. core.jobs active.id))
    (assert (and (active.branch:match "^task/4%-")
                 (= -1 (. (vim.fn.jobwait [running.channel] 0) 1))))
    (local context (prompt-of running.argv))
    (assert (and context (T.has context "My own task") (T.has context "A second edit.")
                 (T.has context (tasks.file own)))
            "A newly written task must reach its running pi agent")
    (assert (and (T.has context (.. "Worktree (repo root): " active.path))
                 (T.has context (.. "Branch: " active.branch))
                 (T.has context "Create and edit files only inside this worktree"))
            (.. "The prompt must name the worktree as the task's repository root, not the main "
                "checkout"))
    (assert (passed? running "Implement the attached task."))
    (assert (stop active running))
    (restore-input)
    ;; Visual selection transfer: the exact charwise range reaches the agent's input.
    (set running (start active))
    (assert (vim.wait 5000 #(and (not= nil running.sequence) (not running.exited)) 10) (log))
    (local notes-path (.. active.path "/notes.txt"))
    (vim.fn.writefile ["alpha beta gamma" :delta] notes-path)
    (core.open active) ; the agent's window is pinned to its terminal
    (vim.cmd (.. "edit " (vim.fn.fnameescape notes-path)))
    (local notes (vim.api.nvim_get_current_buf))
    (vim.fn.setpos "." [notes 1 7 0])
    (feed "v\27") ; the last visual mode must be charwise
    (vim.fn.setpos "'<" [notes 1 7 0])
    (vim.fn.setpos "'>" [notes 1 10 0])
    ((. (require :taskbay.terminal) :send) true)
    (var pasted nil)
    (assert (vim.wait 5000
                      (fn []
                        (case (. (vim.fs.find :paste.txt {:path temp :limit 50}) 1)
                          found (with-open [handle (assert (io.open found :rb))]
                                  (set pasted (handle:read :a))
                                  (and pasted (T.has pasted :beta)))
                          _ false))
                      10)
            (.. (log) "\npaste: " (tostring pasted)))
    (assert (and (T.has pasted "File: \"notes.txt\" 1:7-1:10 (buffer snapshot)")
                 (T.has pasted "\nbeta\n```"))
            (.. "The exact selection must reach pi: " (tostring pasted)))
    (assert (not (T.has pasted :alpha)) "A charwise selection must not transfer whole lines")
    (vim.cmd.stopinsert)
    ;; Panel X deletes only after confirmation: a new row loses its task file, a
    ;; workspace row also its worktree and session. Long titles are clipped.
    (fn panel-select [text]
      (ui.dashboard)
      (var index nil)
      (assert (vim.wait 5000
                        (fn []
                          (set index (panel-row text))
                          (when (and (not index) (panel-shown?))
                            (focus-panel)
                            (feed "]")) ; the row may be on another page
                          (not= nil index))
                        50)
              (.. "Panel row missing: " text))
      (focus-panel)
      (vim.api.nvim_win_set_cursor 0 [index 0])
      (vim.api.nvim_get_current_line))
    (fn panel-key [text key]
      (panel-select text)
      (feed key))
    (fn on-line? [text] (T.has (vim.api.nvim_get_current_line) text))
    (local {: choose} core)
    ;; Re-opening an open panel focuses it; v / f / e act on the selected row.
    (local draft-row (tasks.create repo "Draft row"))
    (for [i 1 5] (tasks.create repo (.. "Filler " i)))
    (panel-select "Draft row")
    (feed "[")
    (feed "]")
    (panel-select "Draft row")
    (ui.dashboard)
    (assert (= (panel-buf) (vim.api.nvim_get_current_buf)) "Re-opening focuses the open panel")
    (assert (vim.wait 3000 #(on-line? "Draft row") 10)
            "Re-opening reloads the rows and keeps the selection")
    (local revealed (tasks.create repo :Revealed))
    (ui.task_created revealed)
    (assert (vim.wait 3000 #(on-line? (.. "#" revealed.number " Revealed")) 10)
            "A task written while the panel is open appears there, selected (on its page)")
    (let [height (vim.api.nvim_win_get_height 0)]
      (assert (or (<= (vim.api.nvim_buf_line_count 0) height) (= (- vim.o.lines 6) height))
              "The panel grows with its rows"))
    (var seen nil)
    (local restore-fields (T.stub (require :taskbay.editor) :open_fields #(set seen $1)))
    (panel-key "Draft row" :f)
    (assert (and seen (= draft-row.number seen.number)) "f opens a new row's fields")
    (panel-key "Draft row" :v)
    (assert (vim.wait 3000 #(= draft-row.number (buffer-number)) 10)
            "v opens a new row's task text")
    (ui.toggle_remote)
    (local restore-export (T.stub (require :taskbay.remote) :export_task #(set seen $1)))
    (set seen nil)
    (panel-key "Draft row" :e)
    (assert (vim.wait 3000 #(= draft-row.number (?. seen :number)) 10) "e exports a new row")
    (set seen nil)
    (panel-key "#4 My own task" :e)
    (assert (vim.wait 3000 #(= active.id (?. seen :id)) 10) "e exports a workspace row")
    (ui.toggle_remote)
    (restore-fields)
    (restore-export)
    (each [_ item (ipairs (pick-values 1 (tasks.list repo)))]
      (when (or (= "Draft row" item.title) (= :Revealed item.title) (item.title:find :^Filler))
        (tasks.delete item)))
    ;; :TaskbayReload reloads the draft's issue.
    (var reloaded nil)
    (local restore-open
           (T.stub editor :open (fn [target reload] (set reloaded {: target : reload}))))
    (set vim.b.taskbay_task {:target {:number 5}})
    (vim.cmd :TaskbayReload)
    (restore-open)
    (set vim.b.taskbay_task nil)
    (assert (and reloaded reloaded.reload (= 5 reloaded.target.number))
            ":TaskbayReload reloads the draft's issue")
    ;; A new row already shows its checklist progress.
    (local checklist (tasks.create repo "Checklist row" "- [x] a\n- [ ] b"))
    (assert (T.has (panel-select "Checklist row") "Checklist row  1/2")
            "New rows show checklist progress")
    (vim.cmd.close)
    (tasks.delete checklist)
    (local long (tasks.file (tasks.create repo (.. "Long " (string.rep :x 200)))))
    (local own-file (tasks.file own))
    (assert (T.has (panel-select "Long xxx") "x…") "Long titles are clipped with an ellipsis")
    (set core.choose #:Cancel)
    (feed :X)
    (assert (vim.wait 2000 #(not (panel-shown?)) 10))
    (assert (exists? long) "Cancel keeps the task")
    (panel-select "Long xxx")
    (set core.choose #"Delete local task file")
    (feed :X)
    (assert (vim.wait 3000 #(not (exists? long)) 10) "X deletes a new task's file")
    (panel-select "#4 My own task")
    (set core.choose #"Delete task, worktree and session")
    (feed :X)
    (assert (vim.wait 8000
                      #(and (not (. core.workspaces active.id)) (not (exists? active.path))
                            (not (exists? own-file)))
                      10)
            (.. "X deletes a workspace with its worktree and task file: " (log)))
    (assert (vim.wait 3000 #(T.has (last-message) "Deleted repo/4-my-own-task") 10) (last-message))
    (set core.choose choose)
    (local fresh (.. temp "/fresh"))
    (vim.fn.mkdir fresh :p)
    (await #(core.git fresh :init :-b :main))
    (local fresh-repo (await #(core.repository fresh)))
    (ui.launch fresh-repo (pick-values 1 (tasks.create fresh-repo "Plan the demo")))
    (assert (vim.wait 5000 #(T.has (last-message) "no commits yet") 10)
            (.. "A repository without commits must explain how to start: " (last-message)))
    (assert (not (exists? (.. temp "/fresh-worktrees")))
            "No worktree is created without a base commit")
    (local before (length messages))
    (vim.cmd :TaskbayImport)
    (assert (and (< before (length messages))
                 (T.has (last-message) "GitHub integration is disabled")))))

(T.case "task prompts follow the configured agent without implying automatic delegation"
  (fn []
    (local delegation "Delegate only when requested, using the configured agent's tools.")
    (tset package.loaded :taskbay.agents.test_agent
          (vim.tbl_extend :force (require :taskbay.agents.pi) {:title "Test Agent" : delegation}))
    (T.configure {:agent :test_agent})
    (local repo (T.create_repository :agent-driver))
    (local task (tasks.create repo "Driver-neutral task" "- [ ] Keep this task's context"))
    (local workspace (await #(core.prepare repo task :HEAD true)))
    (local job (T.start workspace))
    (local prompt (prompt-of job.argv))
    (assert (and prompt (T.has prompt task.title) (T.has prompt (tasks.file task))))
    (assert (and (T.has prompt delegation) (not (T.has prompt "The pi subagent")))
            (.. "Shared prompts must use the configured driver's delegation policy, not assume "
                "a pi subagent"))
    (assert (and (T.has prompt "Create and edit files only inside this worktree")
                 (T.has prompt "Run relevant tests with a timeout")
                 (T.has prompt "Leave changes for human review"))
            "Trimming must retain worktree, testing and approval rules")
    ;; Multi-step checklist tasks include the /compact hint and checklist-driven continue / update
    ;; prompts.
    (fn received? [...]
      (let [pasted (T.received workspace)]
        (accumulate [ok true _ needle (ipairs [...]) &until (not ok)] (T.has pasted needle))))
    (set job.activity :idle)
    (core.continue workspace)
    (assert (vim.wait 3000 #(received? "Continue this task where you left off") 10))
    (assert (not (received? :/compact)) "Too early to compact")
    (tasks.update task task.title
                  (.. "- [x] one\n- [x] two\n- [x] three\n- [ ] four\n" (string.rep :x 1600)))
    (set job.activity :idle)
    (core.continue workspace)
    (assert (vim.wait 3000 #(received? "Next unchecked actions:\n- [ ] four" :/compact) 10)
            (.. "continue must include next unchecked items and /compact hint after 3 completed "
                "steps"))
    (assert (not (received? "left the worktree unchanged")) "It did not say so")
    (assert (await #(core.stop_wait workspace job)))
    (tasks.update task task.title (.. "- [x] one\n- [ ] two\n" (string.rep :y 1600)))
    (await #(core.start workspace)) ; resumes and sends truncated live task update
    (assert (vim.wait 4000
                      #(received? (.. "... (truncated; read " (tasks.file task))
                                  "Next unchecked actions:\n- [ ] two")
                      10)
            "Long live task updates must truncate body and surface next unchecked items")
    (assert (await #(core.stop_wait workspace (. core.jobs workspace.id))))
    (T.configure {:agent :pi})))

(each [id job (pairs core.jobs)]
  (when (not job.exited) (core.stop (. core.workspaces id))))
(vim.wait 4000 #(accumulate [done true _ job (pairs core.jobs) &until (not done)] job.exited) 10)
(T.done (.. "taskbay tasks: offline providers, safe files, editing, new-task launch and session "
            "resume passed"))
