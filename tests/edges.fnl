;; Error paths and small entry points the other tests pass by.
;; Run: make test T=edges
(local T ((require :lib) {:name :edges}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local repository (T.create_repository :repo))

(fn start [workspace] (T.await #(core.start workspace)))

(T.case "a resume that cannot spawn its agent keeps the previous terminal"
  (fn []
    (let [workspace (T.prepare repository "Spawn failure")
          previous (T.start workspace)]
      (assert (T.await #(core.stop_wait workspace previous)))
      ;; Resume as if this were a new conversation.
      (set workspace.started nil)
      (set workspace.session_file nil)
      (let [restore (T.stub vim.fn :jobstart #(error "simulated spawn failure"))]
        (T.fails #(start workspace) "simulated spawn failure")
        (restore))
      (let [job (. core.jobs workspace.id)]
        (assert (and (not= job previous) job.exited (= job.buf previous.buf))
                "The old terminal stays the task's"))
      (assert (vim.api.nvim_buf_is_valid previous.buf))
      (assert (not (vim.uv.fs_stat (.. (core.directory workspace) "/owner.json")))
              "A failed start releases its lock"))))

(T.case "without a file watcher or a timer the start fails instead of running unwatched"
  (fn []
    (let [workspace (T.prepare repository "Watch failure")]
      (var restore-timer nil)
      ;; The timer fails only for the poll that replaces the watcher: vim.system needs timers too.
      (fn no-timer []
        (restore-timer)
        (values nil :EMFILE))
      (fn no-watcher []
        (set restore-timer (T.stub vim.uv :new_timer no-timer))
        (values nil "no watches left"))
      (let [restore-event (T.stub vim.uv :new_fs_event no-watcher)]
        (T.fails #(start workspace) "Cannot watch the agent lifecycle: no watches left")
        (restore-event))
      (assert (and (. core.jobs workspace.id :exited) (= 0 (core.live)))))))

(T.case "require('taskbay').review shows the current task's changes"
  (fn []
    (let [workspace (T.prepare repository "Nothing changed")
          expected (.. "No changes in " (tasks.label workspace) " yet")]
      (core.open workspace)
      ((. (require :taskbay) :review))
      (assert (vim.wait 5000 #(T.notified expected) 10) (vim.inspect T.messages)))))

(T.case "the stop key explains a task without a running agent"
  (fn []
    (let [workspace (T.prepare repository "Never started")]
      (core.open workspace)
      (T.reported #((. (require :taskbay.terminal) :stop))
                  (.. (tasks.label workspace) " has no running agent")))))

(T.case "importing several issues asks once for all of them"
  (fn []
    (let [github (require :taskbay.remotes.github)
          repo {:source :github :host :github.com :repo :test/repo :root repository.root}
          items (icollect [_ number (ipairs [7 8])]
                  {: number
                   :_detail (github.normalise {: number :title (.. "Issue " number) :body ""})})]
      (T.choose [{:match "Import 2 GitHub issues from test/repo into local tasks?"
                  :answer "Import as local task"}])
      ((. (require :taskbay.remote) :import_issues) repo items)
      (assert (vim.wait 5000 #(T.notified "Imported 2 GitHub issues as local tasks") 10)
              (vim.inspect T.messages)))))

(T.case "Fields refuses to render an unknown relation kind"
  (fn []
    (let [task (tasks.create repository :Relations)
          {: render} (require :taskbay.editor)]
      (T.fails #(render task {:relations [{:kind :eats :target :1}] :readonly {}})
               "Unknown relation kind: eats"))))

(T.done "taskbay edges: failed starts, empty reviews and stops, multi-issue imports passed")
