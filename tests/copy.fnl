;; Run: make test T=copy
(local T ((require :lib) {:name :copy}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local ui (require :taskbay.ui))
(local remote (require :taskbay.remote))
(local api vim.api)
(local {: messages : temp} T)
(T.root (.. temp :/repo))

(local gh-calls [])
(local creations [])
(var choice :Cancel)
(var last-prompt nil)
(var on-confirm nil)
(var fail-create false)
(var create-url nil)
(var list-override nil)

(rawset core :choose (fn [_ prompt]
                       (set last-prompt prompt)
                       (when on-confirm (on-confirm))
                       choice))

(fn issue [number title body state ?labels]
  {: number
   : title
   : body
   : state
   :url (.. "https://github.com/test/repo/issues/" number)
   :labels (icollect [_ name (ipairs (or ?labels []))] {: name})
   :assignees []
   :comments []})

(local original (issue 42 "Remote \"task\""
                       "## Description\n\n- [ ] First step\n- [x] Existing progress"
                       :open [:bug :cli]))
(set original.assignees [{:login :jacob}])
(set original.milestone {:title :v1})
(set original.comments [{:author {:login :jacob} :body "Original comment"}])
(local gh-issues {42 original
                  43 (issue 43 "Second issue" "Second body" :OPEN [:docs])
                  44 (issue 44 "Third issue" "Third body" :OPEN)
                  45 (issue 45 "Closed issue" "Already done" :CLOSED [:done])})

(fn reply [value] {:code 0 :stdout (vim.json.encode value)})

(fn list-issues [argv]
  (let [state (accumulate [state :open i arg (ipairs argv)]
                (if (= :--state arg) (. argv (+ i 1)) state))]
    (icollect [_ found (pairs gh-issues)]
      (when (or (= :all state) (= state (found.state:lower))) found))))

(fn create-issue [argv body]
  (let [[_ _ verb repo-flag repo title-flag title body-flag body-file] argv]
    (assert (and (= :create verb) (= :--repo repo-flag) (= :github.com/test/repo repo)))
    (assert (and (= :--title title-flag) (= :--body-file body-flag) (= "-" body-file)))
    (when fail-create (error "GitHub creation failed"))
    (table.insert creations {: title : body})
    (let [number (+ 98 (length creations))
          created (issue number title body :OPEN)]
      (when (not create-url) (tset gh-issues number created))
      {:code 0 :stdout (or create-url (.. created.url "\n"))})))

(local original-run core.run)

(fn run-gh [argv ?stdin]
  (assert (. (core.settings) :remote_enabled) "Disabled integration must not invoke gh")
  (table.insert gh-calls argv)
  (case argv
    [_ :repo] (reply {:nameWithOwner :test/repo
                      :url "https://github.com/test/repo"
                      :defaultBranchRef {:name :main}})
    [_ _ :list] (reply (or list-override (list-issues argv)))
    [_ _ :view number] (reply (or (. gh-issues (tonumber number)) original))
    _ (create-issue argv ?stdin)))

(rawset core :run (fn [argv ?cwd ?optional ?stdin]
                    (if (= :gh (. argv 1))
                        (run-gh argv ?stdin)
                        (original-run argv ?cwd ?optional ?stdin))))

(fn action [start]
  (let [thread (start)]
    (assert (vim.wait 5000 #(= :dead (coroutine.status thread)) 10) (table.concat messages "\n"))))

(fn import [?issue] (action #(remote.import_task ?issue)))
(fn export [?task] (action #(remote.export_task ?task)))
(fn sync [?repo ?opts] (action #(remote.sync_issues ?repo ?opts)))
(fn enabled [value] (T.configure {:remote_enabled value}))
(fn last-message [] (. messages (length messages)))
(fn said? [text] (T.has (last-message) text))
(fn target [] vim.b.taskbay_task.target)

(T.create_repository :repo {:code.txt [:Original]})
(T.case "disabled integration, confirmed import/export, preserved Markdown and originals"
  (fn []
    (local repo (T.await #(core.repository (.. temp :/repo))))
    (fn task-count [] (length (tasks.list repo)))
    ;; Disabled integration: import refuses early with an actionable message (no coroutine).
    (remote.import_task :42)
    (assert (and (= 0 (length gh-calls)) (said? :disabled)))
    (T.reported remote.import_picker "integration is disabled; press")
    (T.reported remote.export_task "integration is disabled; press")
    (assert (= 0 (length gh-calls)))
    ;; :TaskbayImport! enables the integration on demand and runs the import.
    (ui.setup)
    (vim.cmd "TaskbayImport! 42")
    (assert (and (vim.wait 5000 #(not= nil last-prompt) 10) (. (core.settings) :remote_enabled)))
    (assert (and (= 0 (task-count)) (= 0 (length creations)))
            "Cancelling import must not create a task")
    (set choice "Import as local task")
    (import "https://github.com/test/repo/issues/42")
    (local imported (target))
    (assert (and (= :local imported.source) (= 1 imported.number)))
    (let [copied (tasks.get imported)]
      (assert (and (= original.title copied.title) (= original.body copied.body))
              "Import must preserve title and Markdown"))
    (let [path (.. temp :/repo/.tasks/001.json)
          sidecar (vim.json.decode (table.concat (vim.fn.readfile path) "\n"))]
      (assert (and (= :bug (. sidecar.labels 1))
                   (= :jacob (. sidecar.assignees 1))
                   (= :v1 sidecar.milestone)
                   (= :v1 sidecar.issue.milestone.title)
                   (= "Original comment" (. sidecar.issue.comments 1 :body))
                   (= "github.com/test/repo#42" sidecar.origin))
              "Import must store the full issue snapshot and normalized fields in the sidecar"))
    (assert (and (= nil (next core.workspaces)) (= nil (next core.jobs)))
            "Import must not move or start workspaces")
    (assert (= 0 (length creations)) "Import must not create or modify GitHub issues")
    (local buf (api.nvim_get_current_buf))
    (api.nvim_buf_set_lines buf 0 -1 false ["# Local revision" "" "Updated acceptance criteria."])
    (enabled false)
    ;; Disabled integration: export refuses early with an actionable message (no coroutine).
    (let [calls (length gh-calls)]
      (remote.export_task)
      (assert (and (= calls (length gh-calls)) (= 0 (length creations)) (said? :disabled))))
    (enabled true)
    (set choice :Cancel)
    (export)
    (assert (and (= 0 (length creations)) (= "Local revision" (. (tasks.get imported) :title)))
            "Cancelled export may save locally but must not publish")
    (set choice "Create GitHub issue")
    (set on-confirm #(api.nvim_buf_set_lines buf 2 -1 false ["Changed while confirming"]))
    (export)
    (assert (and (= 0 (length creations)) (said? "changed during confirmation")))
    (set on-confirm nil)
    (set fail-create true)
    (export)
    (assert (and (= 0 (length creations)) (said? "GitHub creation failed")))
    (set fail-create false)
    (export)
    (assert (and (= 1 (length creations))
                 (= "Local revision" (. creations 1 :title))
                 (= "Changed while confirming" (. creations 1 :body)))
            "Export must publish saved title/body via stdin")
    (assert (and (vim.uv.fs_stat (tasks.file imported))
                 (= "Local revision" (. (tasks.get imported) :title))))
    (assert (and (= :local (. (target) :source)) (= nil (next core.jobs)))
            "Export must not switch task identity or launch an agent")
    (assert (and (= "Remote \"task\"" original.title) (T.has original.body "Existing progress"))
            "Copying must not alter the source GitHub issue")
    (set on-confirm (fn []
                      (set on-confirm nil)
                      (export)
                      (assert (said? "already in progress"))))
    (export)
    (assert (= 2 (length creations)) "Concurrent export requests must not create duplicate issues")
    (each [_ url (ipairs ["https://github.com/other/repo/issues/42"
                          "https://other.example/test/repo/issues/42"
                          "https://github.com/test/repo/issues/9007199254740992"])]
      (set create-url url)
      (export)
      (assert (said? "Unexpected issue URL; inspect GitHub before retrying")
              "Do not report success for an unexpected issue destination or ID"))
    (set create-url nil)
    (set vim.t.taskbay_workspace :active-github)
    (set core.workspaces.active-github
         {:id :active-github :source :github :host :github.com :repo :test/repo :number 42 :path repo.root})
    (set choice "Import as local task")
    (set last-prompt nil)
    (vim.cmd.new)
    (import)
    (assert (and (= nil last-prompt)
                 (= 1 (task-count))
                 (said? "#42 is already imported as local #1"))
            (.. "Re-importing an already-imported issue must be refused: "
                (tostring (last-message))))
    (assert (and vim.b.taskbay_task (= 1 (. (target) :number)))
            "Refused duplicate import opens the existing local task")
    (set core.workspaces.active-github.number 43)
    (import)
    (assert (and (= 2 (. (target) :number)) (= 2 (task-count)))
            "Import without an argument uses the active GitHub issue")
    (import "https://github.com/other/repo/issues/42")
    (assert (said? "belongs to github.com/other/repo") (tostring (last-message)))
    (import "https://github.com/test/repo/issues/42abc")
    (assert (said? "positive issue number or GitHub issue URL"))
    (set choice :Cancel)
    (set last-prompt nil)
    (import "https://github.com/test/repo/issues/44#issuecomment-1")
    (assert (and last-prompt (T.has last-prompt "test/repo#44 into local tasks"))
            "Issue URLs with fragments are accepted")
    (import :not-an-issue)
    (assert (said? "positive issue number or GitHub issue URL"))
    (set choice "Import as local task")
    (local gh-repo {:source :github :host :github.com :repo :test/repo :root repo.root})
    ;; Mixed picker selection skips already-imported issues and deduplicates within the selection.
    (action #(remote.import_issues gh-repo [{:number 42} {:number 44} {:number 44}]))
    (assert (and last-prompt (T.has last-prompt "Skipping already imported: #42 (local #1)"))
            (tostring last-prompt))
    (assert (= 3 (task-count)) "Only fresh unique picker selections are imported")
    ;; Multi-select where every issue is already imported refuses without prompting.
    (set last-prompt nil)
    (action #(remote.import_issues gh-repo [{:number 42} {:number 43}]))
    (assert (and (= nil last-prompt)
                 (= 3 (task-count))
                 (said? "All 2 selected issues are already imported"))
            (tostring (last-message)))
    (set vim.t.taskbay_workspace nil)
    (set core.workspaces.active-github nil)
    (var opened false)
    (let [restore-picker (T.stub remote :import_picker #(set opened true))]
      (remote.import_task)
      (restore-picker))
    (assert opened "Import without a number or active issue opens the picker")

    ;; Exporting a brand-new local task links its origin so later sync does not duplicate it.
    (local standalone (tasks.create repo "Fresh local task" "Written locally."))
    (set choice "Create GitHub issue")
    (export standalone)
    (let [{: origin} (tasks.get_meta standalone)]
      (assert (= origin (.. "github.com/test/repo#" (+ 98 (length creations))))
              (.. "Exporting an unlinked local task records its remote origin: "
                  (tostring origin))))

    ;; Sync: disabled refuses, :TaskbaySync! enables on demand, syncs all states without duplicates.
    (enabled false)
    (remote.sync_issues)
    (assert (said? :disabled))
    (set choice :Cancel)
    (vim.cmd :TaskbaySync!)
    (assert (vim.wait 5000
                      #(and (. (core.settings) :remote_enabled)
                            (= :string (type last-prompt))
                            (T.has last-prompt "Sync "))
                      10))
    (assert (= 4 (task-count)) "Cancelling sync makes no changes")
    ;; Empty remote list reports cleanly; invalid state fails loudly.
    (set list-override [])
    (sync)
    (assert (said? "No GitHub issues in test/repo") (tostring (last-message)))
    (set list-override nil)
    (sync nil {:state :bogus})
    (assert (said? "Sync state must be all, open or closed"))
    ;; Sync all issues: imports closed #45 and #99/#100, keeps #42/#43/#44/#101 deduplicated.
    (set choice "Sync issues")
    (sync)
    (assert (said? "Synced GitHub issues: 3 imported") (tostring (last-message)))
    (assert (= 7 (task-count))
            (.. "All 7 GitHub issues map 1-to-1 to 7 local tasks, got " (task-count)))
    ;; Running sync again with no remote changes reports everything already in sync.
    (sync)
    (assert (said? "already in sync") (tostring (last-message)))
    (assert (= 7 (task-count)) "Repeated sync must never duplicate tasks")
    ;; Fast-forward update on unmodified #43 (with open clean buffer and workspace) vs conflict on
    ;; locally-edited #42.
    (local task2 (. (tasks.list repo) 2))
    ((. (require :taskbay.editor) :open) task2)
    (assert (vim.wait 3000 #(and vim.b.taskbay_task (= 2 (. (target) :number))) 10))
    (local buf2 (api.nvim_get_current_buf))
    (set core.workspaces.sync-ws {:id :sync-ws
                                  :source :local
                                  :task_root repo.root
                                  :task_file task2.task_file
                                  :repo repo.repo
                                  :host :local
                                  :number 2
                                  :title task2.title
                                  :path repo.root
                                  :common repo.common
                                  :branch :task/2
                                  :base_ref :main
                                  :base_sha :0
                                  :session :s})
    (let [second (. gh-issues 43)]
      (set second.title "Second issue renamed")
      (set second.body "Updated body\n\n- [x] Done")
      (set second.state :CLOSED))
    (set original.body "Remote edit conflicting with local revision")
    (sync)
    (assert (and (said? "0 imported, 1 updated") (said? "kept local edits in #"))
            (tostring (last-message)))
    (assert (and (= "Second issue renamed" (. (tasks.get task2) :title))
                 (: (api.nvim_buf_get_name buf2) :find "002%-second%-issue%-renamed%.md$")
                 (= "Second issue renamed" core.workspaces.sync-ws.title)
                 (= 1 core.workspaces.sync-ws.actions_done))
            "Fast-forward sync updates file, open buffer and workspace")
    (let [{: title : body} (tasks.get imported)]
      (assert (and (= "Local revision" title) (= "Changed while confirming" body))
              "Sync must preserve diverged local Markdown edits"))
    (set core.workspaces.sync-ws nil)
    ;; A sidecar from before v0.2.0 has no synced baseline: its import snapshot stands in, so saved
    ;; local edits are kept rather than replaced by the issue's text.
    (local legacy (accumulate [legacy nil _ task (ipairs (tasks.list repo))]
                    (let [{: origin} (tasks.get_meta task)]
                      (if (: (tostring origin) :match "#44$") task legacy))))
    (let [meta (tasks.get_meta legacy)]
      (set meta.synced nil)
      (tasks.set_meta legacy meta))
    (tasks.update legacy "Edited before syncing" "Local body")
    (tset gh-issues 44 :body "Remote change after the old import")
    (sync)
    (assert (and (= "Edited before syncing" (. (tasks.get legacy) :title))
                 (said? "kept local edits in #"))
            (.. "Old sidecars keep saved local edits: " (tostring (last-message))))
    ;; A task file deleted outside Taskbay is reported; sync reports it instead of stopping with a
    ;; raw error.
    (let [orphan (.. repo.root :/.tasks/098.json)]
      (vim.fn.writefile [(vim.json.encode {:origin "github.com/test/repo#999"})] orphan)
      (tset gh-issues 43 :title "Synced despite a broken task")
      (sync)
      (vim.fn.delete orphan))
    (let [text (table.concat messages "\n")]
      (assert (and (T.has text "Could not sync") (T.has text :098.json)) text))))

(T.done (.. "taskbay copy: disabled integration, confirmed import/export, "
            "preserved Markdown and originals passed"))
