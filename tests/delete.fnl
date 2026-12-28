;; Run: make test T=delete
(local T ((require :lib) {:name :delete}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local {: root} (T.create_repository :repo {:README [:test]}))
(T.root root)
(local repo (T.await #(core.repository root)))

(fn gone? [path] (not (vim.uv.fs_stat path)))
(fn registered? [path]
  (accumulate [found false _ entry (ipairs (T.await #(core.worktrees repo.root))) &until found]
    (= path entry.path)))
(fn prepare [task] (T.await #(core.prepare repo task :HEAD true)))
(fn delete [workspace] (T.await #(core.delete workspace)))

(T.case "a pending task file"
  (fn []
    (let [pending (tasks.create repo "Pending deletion")
          path (tasks.file pending)]
      (tasks.delete pending)
      (assert (gone? path)))))

(T.case "a prepared worktree with its state"
  (fn []
    (let [prepared (tasks.create repo "Prepared deletion")
          workspace (prepare prepared)
          task-path (tasks.file prepared)
          worktree-path workspace.path
          state-path (core.directory workspace)]
      (delete workspace)
      (assert (gone? task-path) "Task file was not deleted")
      (assert (gone? worktree-path) "Worktree was not deleted")
      (assert (gone? state-path) "Workspace state was not deleted")
      (assert (and (= nil (. core.workspaces workspace.id)) (= nil (. core.jobs workspace.id))))
      (assert (= 0 (length (tasks.list repo))))
      (assert (not (registered? worktree-path))))))

(T.case "a branch Git refuses to delete is reported"
  (fn []
    (let [workspace (prepare (tasks.create repo "Kept branch"))
          lock (.. repo.common "/refs/heads/" workspace.branch ".lock")]
      (vim.fn.writefile [] lock)
      (delete workspace)
      (vim.uv.fs_unlink lock)
      (let [shown (table.concat T.messages "\n")]
        (assert (shown:find (.. "Kept branch " workspace.branch) 1 true) shown))
      (T.git root :branch :-D workspace.branch))))

(T.case "a task being started is not deleted as a pending one"
  (fn []
    (let [pending (tasks.create repo "Starting now")]
      (var workspace nil)
      (core.task #(set workspace (core.prepare repo pending :HEAD true)))
      (T.fails (fn [] (T.await #(core.delete_pending pending))) "is being started")
      (assert (vim.wait 10000 #(not= nil workspace) 10) "The start must finish")
      (T.fails (fn [] (T.await #(core.delete_pending pending))) "has a worktree now")
      (assert (vim.uv.fs_stat (tasks.file pending)) "The started task keeps its file")
      (delete workspace))))

;; A workspace whose worktree and task file were already removed externally
;; (stale dashboard row) must still delete cleanly.
(T.case "a stale workspace"
  (fn []
    (tasks.delete (tasks.create repo "Stale deletion"))
    (let [workspace (prepare (tasks.create repo "Stale deletion 2"))]
      (vim.fn.delete workspace.path :rf) ; remove without git worktree remove
      (vim.uv.fs_unlink (tasks.file workspace))
      (delete workspace)
      (assert (= nil (. core.workspaces workspace.id)))
      (assert (gone? (core.directory workspace)) "Stale workspace state was not deleted")
      (assert (not (registered? workspace.path))))))

(T.case "an already-missing task file"
  (fn []
    (let [missing (tasks.create repo "Already gone")]
      (vim.uv.fs_unlink (tasks.file missing))
      (T.await #(tasks.delete missing)))))

(T.case "pending and started deletes guard unsaved Fields/Task buffers and wipe clean ones"
  (fn []
    (local editor (require :taskbay.editor))
    (local editor (require :taskbay.editor))
    (local valid? vim.api.nvim_buf_is_valid)
    ;; Open target's Task and Fields buffers, leaving an unsaved edit in Fields.
    (fn open-buffers [target line]
      (T.await #(editor.open target))
      (let [task-buf (vim.api.nvim_get_current_buf)]
        (T.await #(editor.open_fields target))
        (let [fields-buf (vim.api.nvim_get_current_buf)]
          (vim.api.nvim_buf_set_lines fields-buf 2 3 false [line])
          (values task-buf fields-buf))))
    (let [pending (tasks.create repo "Pending with buffers")
          path (tasks.file pending)
          (task-buf fields-buf) (open-buffers pending "labels: dirty")]
      (T.fails #(core.delete_pending pending) "Save or discard modified task buffers")
      (assert (not (gone? path)) "Refused pending delete must keep the task file")
      (tset (. vim.bo fields-buf) :modified false)
      (core.delete_pending pending)
      (assert (and (gone? path) (not (valid? task-buf)) (not (valid? fields-buf)))
              "Pending delete removes the file and wipes unmodified Task and Fields buffers"))
    (let [workspace (prepare (tasks.create repo "Started with fields"))
          (task-buf fields-buf) (open-buffers workspace "labels: unsaved")]
      (T.fails #(delete workspace) "Save or discard modified task buffers")
      (tset (. vim.bo fields-buf) :modified false)
      (delete workspace)
      (assert (and (not (valid? task-buf)) (not (valid? fields-buf)))
              "Workspace delete wipes unmodified Task and Fields buffers"))))

(T.done "taskbay delete: pending files, prepared worktrees and persisted sessions passed")
