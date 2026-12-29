(local T ((require :lib) {:name :task-files}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))

;; #3: a new local task gets the numeric maximum ID plus one, whatever the directory order.
(T.issue 3
  (fn []
    ;; List directories in ascending name order, like many file systems do: "1000-b.md" comes before
    ;; "999-a.md", so the last entry is not the highest ID.
    (local dir vim.fs.dir)
    (rawset vim.fs :dir
            (fn [path ?opts]
              (let [entries (icollect [name kind (dir path ?opts)] [name kind])]
                (table.sort entries #(< (. $1 1) (. $2 1)))
                (var index 0)
                (fn []
                  (set index (+ index 1))
                  (case (. entries index)
                    [name kind] (values name kind))))))

    (each [_ [layout expected] (ipairs [[:unpadded 11] [:unordered 1001]])]
      (T.case (.. layout " IDs")
        (fn []
          (let [repository (T.create_repository layout)]
            (T.write_tasks repository layout)
            (let [created (tasks.create repository :New)
                  (listed problems) (tasks.list repository)]
              (assert (= expected created.number)
                      (.. "Expected ID " expected ", got " created.number))
              (assert (and (= 3 (length listed)) (= nil problems))
                      (vim.inspect problems))
              (assert (= created.number (. listed 3 :number)) "Tasks are listed by number"))))))

    (T.case "numbers held by a workspace are not reused"
      (fn []
        (let [{: workspaces} (require :taskbay.core)
              repository (T.create_repository :held)
              {: root} repository]
          (set workspaces.held {:source :local :task_root root :number 7})
          (set workspaces.other {:source :local :task_root (.. root :-elsewhere) :number 40})
          (set workspaces.issue {:source :github :number 90})
          (let [created (tasks.create repository "After a deleted file")]
            (each [_ id (ipairs [:held :other :issue])] (tset workspaces id nil))
            (assert (= 8 created.number)
                    (.. "Expected ID 8 after the held number 7, got " created.number))))))))

;; #31: core.refresh tolerates a missing or malformed local task file without uncaught errors.
(T.issue 31
  (fn []
    (local repository (T.open_repository))

    (T.case "core.refresh reports missing task files once and still counts worktree changes"
      (fn []
        (local (workspace task) (T.prepare repository "Vanishing task"))
        (fn refresh [] (T.await #(core.refresh workspace)))
        (T.write (.. workspace.path "/change.txt") ["worktree change"])
        (local path (tasks.file task))
        (assert (vim.uv.fs_unlink path))

        (local count (length T.messages))
        (refresh)
        (assert (and (= (+ count 1) (length T.messages))
                     (: (. T.messages (length T.messages)) :find "Cannot read" 1 true))
                (.. "Missing task file is reported once: " (table.concat T.messages "\n")))
        (assert (and (= 1 workspace.files) (not= nil workspace.task_error))
                "Worktree file count must still refresh despite missing task file")

        ;; A repeated refresh with the same problem does not spam notifications.
        (refresh)
        (assert (= (+ count 1) (length T.messages))
                "Repeated refresh must not repeat the same task error")

        ;; Restoring a valid task file clears task_error and resumes syncing title/actions.
        (T.write path ["# Restored task" "" "- [x] done"])
        (refresh)
        (assert (and (= nil workspace.task_error)
                     (= "Restored task" workspace.title)
                     (= 1 workspace.actions_done))
                "Restoring the task file resumes metadata refresh")))))

;; #32: editor.open and editor.open_fields resolve vim.b.taskbay_task when outside a task tab.
(T.issue 32
  (fn []
    (local repository (T.create_repository :repo))

    (T.case "editor.open and editor.open_fields use vim.b.taskbay_task outside a task tab"
      (fn []
        (local target (vim.tbl_extend :force (tasks.create repository "Standalone task")
                                      {:task_root repository.root :path repository.root}))
        (T.await #(editor.open target))
        (local task-buf (vim.api.nvim_get_current_buf))
        (assert (and (not= nil (. vim.b task-buf :taskbay_task)) (= nil (core.current))))

        (local count (length T.messages))
        (editor.open)
        (assert (and (= task-buf (vim.api.nvim_get_current_buf)) (= count (length T.messages)))
                (.. "editor.open() must resolve vim.b.taskbay_task instead of warning: "
                    (table.concat T.messages "\n")))

        (editor.open_fields)
        (assert (T.fields_shown)
                (.. "editor.open_fields() must resolve vim.b.taskbay_task outside a task tab: "
                    (table.concat T.messages "\n")))))))

;; #67: JSON null in a task's metadata (hand edits, sidecars of old GitHub imports) reads as a
;; missing value instead of breaking Fields and the task buffer.
(T.issue 67
  (fn []
    (local repository (T.create_repository :repo))

    (fn readonly-of [json]
      (let [target (vim.tbl_extend :force (tasks.create repository :Imported)
                                   {:task_root repository.root})]
        (vim.fn.writefile [json] (tasks.meta_path target))
        (. (editor.fields target) :readonly)))

    (T.case "null details fall back to the issue snapshot"
      (fn []
        (let [readonly (readonly-of (.. "{\"origin\":\"github.com/o/r#5\",\"details\":null,"
                                        "\"issue\":{\"author\":{\"login\":\"kim\"}}}"))]
          (assert (and (= :kim readonly.author) (= "github.com/o/r#5" readonly.origin))
                  (vim.inspect readonly)))))

    (T.case "null values in an old GitHub snapshot are missing values"
      (fn []
        (let [readonly (readonly-of (.. "{\"issue\":{\"title\":null,\"body\":null,\"state\":null,"
                                        "\"milestone\":null,\"author\":null,\"labels\":null,"
                                        "\"assignees\":null,\"comments\":null,\"createdAt\":null}}"))]
          (assert (and (= nil readonly.author) (= nil readonly.comments) (= nil readonly.created_at))
                  (vim.inspect readonly)))
        (let [raw (vim.json.decode "{\"milestone\":null,\"labels\":null,\"state\":null}")
              issue ((. (tasks.remote :github) :normalise) raw)]
          (assert (and (= nil issue.milestone) (= 0 (length issue.labels)) (= :open issue.state))
                  (vim.inspect issue)))))))

;; #79: task files under concurrent changes: Fields saved while a publish runs stay for the next
;; publish; a buffer whose task file was renamed elsewhere saves to the current file instead of
;; making a second file with its number; a task file cut short by a failed write leaves nothing.
(T.issue 79
  (fn []
    (T.configure {:remote_enabled true})
    (local repository (T.open_repository))

    ;; Returns the task's buffer.
    (fn open-task [target]
      (editor.open target)
      (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10))
      (vim.api.nvim_get_current_buf))

    (fn save-labels [target]
      (let [buf (vim.fn.bufnr (.. "task://fields/" (vim.fn.sha256 (tasks.identity target))))]
        (vim.api.nvim_buf_call buf
          (fn []
            (each [i line (ipairs (vim.api.nvim_buf_get_lines buf 0 -1 false))]
              (when (line:match "^labels:")
                (vim.api.nvim_buf_set_lines buf (- i 1) i false ["labels: saved-during-publish"])))
            (vim.cmd "silent write")))))

    (T.case "Fields saved while a publish runs are kept for the next publish"
      (fn []
        (let [gh (tasks.remote :github)
              {: get : update} gh
              remote {:number 7 :title :Issue :body :Body :state :open
                      :labels {} :assignees {} :raw {:number 7}}
              target {:source :github :host :github.com :repo :o/r :number 7 :path repository.root}]
          (set gh.get #(vim.deepcopy remote))
          (set gh.update (fn [target title body]
                           ;; the user saves Fields while gh issue edit runs
                           (vim.defer_fn #(save-labels target) 50)
                           (core.sleep 400)
                           (set remote.title title)
                           (set remote.body body)))
          (let [buf (open-task target)]
            (editor.open_fields target)
            (T.sleep 200)
            (vim.api.nvim_buf_set_lines buf 0 1 false ["# Issue retitled"])
            (T.choose [{:match :Publish :answer "Publish title and body"}])
            (editor.publish buf))
          (assert (vim.wait 3000 #(T.notified :Published) 10) (T.said))
          (let [(_ baseline) (editor.paths target)
                saved (. (core.read_json baseline) :fields)]
            (assert (and saved saved.labels (= :saved-during-publish (. saved.labels 1)))
                    (vim.inspect saved)))
          (set gh.get get)
          (set gh.update update)
          (vim.cmd "silent! %bwipeout!"))))

    (T.case "a task renamed elsewhere is saved to its current file, not a second one"
      (fn []
        (let [target (tasks.create repository "Old title")
              directory (.. repository.root :/.tasks)]
          (set target.task_root repository.root)
          (let [buf (open-task target)]
            (vim.fn.writefile ["# New title" "" "Their body"] (.. directory :/001-old-title.md))
            (tasks.rename (vim.deepcopy target)) ; another editor retitled and saved
            (vim.api.nvim_buf_set_lines buf 2 -1 false ["My body"]))
          (set T.messages [])
          (vim.cmd :write)
          (T.sleep 300)
          (let [(items problems) (tasks.list repository nil 50)]
            (assert (and (= 1 (length items)) (= nil problems)
                         (= 1 (length (vim.fn.readdir directory))))
                    (vim.inspect problems)))
          (assert (T.notified "renamed to 001-new-title.md meanwhile") (T.said))
          (assert (pcall tasks.create repository "Another task") "New tasks must still be created"))))

    (T.case "a rename never replaces a file that has the new name already"
      (fn []
        (let [target (tasks.create repository "Name wanted twice")
              path (tasks.file target)
              other (path:gsub "name%-wanted%-twice" :taken)]
          (T.write path ["# Taken" "" :mine])
          (T.write other ["# Taken" "" :theirs])
          (each [_ stub (ipairs [vim.uv.fs_link #(values nil "EPERM: operation not permitted" :EPERM)])]
            (let [restore (T.stub vim.uv :fs_link stub)]
              (T.fails #(tasks.rename target) "already exists")
              (restore)))
          (assert (and (T.has (T.read_bytes path) :mine) (T.has (T.read_bytes other) :theirs)))
          (each [_ name (ipairs [path other])] (vim.fn.delete name)))))

    (T.case "a buffer that cannot follow its renamed file says so"
      (fn []
        (let [target (tasks.create repository "Cannot follow")
              restore (T.stub core :rename_buffer #(error "no such luck"))]
          (open-task target)
          (vim.api.nvim_buf_set_lines 0 0 1 false ["# Cannot follow it"])
          (vim.cmd "silent write")
          (assert (vim.wait 3000 #(T.notified "Cannot save renamed task file") 10) (T.said))
          (restore)
          (vim.cmd "silent! %bwipeout!")
          (tasks.delete target))))

    (T.case "a task whose file was deleted is saved to a new one"
      (fn []
        (let [target (tasks.create repository "Deleted meanwhile")
              path (tasks.file target)]
          (set target.task_root repository.root)
          (open-task target)
          (vim.fn.delete path)
          (vim.api.nvim_buf_set_lines 0 2 -1 false [:Back])
          (vim.cmd "silent write")
          (assert (= path (vim.api.nvim_buf_get_name 0)))
          (assert (= :Back (. (tasks.get target) :body))))))

    (T.case "a task file cut short by a failed write leaves nothing behind"
      (fn []
        (let [write vim.uv.fs_write
              ;; disk full
              restore (T.stub vim.uv :fs_write (fn [fd data offset] (write fd (data:sub 1 4) offset)))
              ok (pcall tasks.create repository "Cut short")
              _ (restore)
              (_ problems) (tasks.list repository nil 50)]
          (assert (and (not ok) (= nil problems)) (vim.inspect problems)))))))

(T.issue :byte-order-marks
  (fn []
    (local repository (T.open_repository))
    (local store (require :taskbay.store))
    (local mark "\239\187\191")

    (T.case "a task's text is read back byte for byte"
      (fn []
        (each [_ [title body] (ipairs [[(.. "Mark " mark "inside") (.. "a" mark "b\n\nc\n")] [:Null "a\0b\r"]])]
          (let [task (store.get (store.create repository title body))]
            (assert (= title task.title) (vim.inspect task.title))
            (assert (= body task.body) (vim.inspect task.body))))))

    (T.case "a file that starts with a byte order mark is a task"
      (fn []
        (T.write (.. repository.root :/.tasks/090-marked.md) [(.. mark "# Marked") "" :Body])
        (let [task (store.get (store.local_target repository 90))]
          (assert (and (= :Marked task.title) (= :Body task.body)) (vim.inspect task)))))))

(T.issue :line-endings
  (fn []
    (local repository (T.open_repository))

    (T.case "a task file written on Windows is read, and keeps its line endings when edited"
      (fn []
        (let [path (.. repository.root :/.tasks/001-from-windows.md)]
          (T.write path ["# From Windows\r" "\r" "- [x] one\r" "- [ ] two\r"])
          (let [[task &as listed] (T.await #(tasks.list repository))]
            (assert (= 1 (length listed)) (T.said))
            (assert (= "- [x] one\n- [ ] two" (. (tasks.get task) :body)))
            (assert (vim.deep_equal {:done 1 :total 2} (tasks.actions (tasks.get task))))
            (editor.open task)
            (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10) (T.said))
            (vim.api.nvim_buf_set_lines 0 0 1 false ["# Renamed"])
            (vim.cmd "silent write")
            (let [renamed (.. repository.root :/.tasks/001-renamed.md)]
              (assert (vim.wait 3000 #(= renamed (vim.api.nvim_buf_get_name 0)) 10) (T.said))
              (assert (= "# Renamed\r\n\r\n- [x] one\r\n- [ ] two\r\n" (vim.fn.readblob renamed))))))))))

(T.case "a title with a line break inside is no title"
  #(T.fails #(tasks.parse ["# One\rtwo" "" ""]) "Keep '# Title'"))

(T.done "regressions: task files (#3, #31, #32, #67, #79)")
