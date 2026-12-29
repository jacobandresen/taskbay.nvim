(local T ((require :lib) {:name :ownership}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local ui (require :taskbay.ui))

;; #6: a restart that cannot start the agent keeps the saved conversation.
(T.issue 6
  (fn []
    (local repository (T.open_repository))

    (T.case "restart at the agent limit keeps the session"
      (fn []
        (T.configure {:max_agents 1})
        (let [a (T.prepare repository "Task A")
              b (T.prepare repository "Task B")
              job (T.start a)]
          (assert (T.await #(core.stop_wait a job)))
          (set a.finished (os.time))
          (core.save a)
          (let [before (T.saved a)]
            (assert (and before.session_file before.started) "Task A must have a saved session")
            (T.job b)
            (T.fails (fn [] (T.await #(core.restart a))) "Agent limit reached")
            (let [after (T.saved a)]
              (assert (and (= before.session_file after.session_file)
                           (= before.started after.started)
                           (= before.finished after.finished)
                           (= before.restarts after.restarts)
                           (= before.session after.session))
                      (.. "The saved state must be unchanged: " (vim.inspect {: before : after}))))))))))

;; #9: finish, delete and restart refuse a task whose agent runs in another Neovim.
(T.issue 9
  (fn []
    (local repository (T.open_repository))
    (fn lock [workspace] (.. (core.directory workspace) :/owner.json))

    (each [_ action (ipairs [:finish :delete :restart])]
      (T.case (.. action " refuses")
        (fn []
          (let [workspace (T.prepare repository (.. "Owned elsewhere " action))]
            (T.owner workspace :live)
            ;; the refusal comes before any dialog
            (T.choose [])
            (T.fails (fn [] (T.await #((. core action) workspace))) "Another Neovim runs")
            (assert (vim.uv.fs_stat workspace.path) "The worktree must be kept")
            (assert (vim.uv.fs_stat (lock workspace)) "The other editor's lock must be kept")
            ;; an abandoned lock no longer blocks
            (T.owner workspace :dead)
            (when (= :finish action)
              (T.choose [{:answer "Commit and merge"}])
              (T.await #(core.finish workspace))
              (assert workspace.finished))))))

    (T.case "a start leaves the conversation of an agent that has not saved it yet"
      (fn []
        (let [workspace (T.prepare repository "Not saved yet")
              {: session} workspace]
          (T.owner workspace :live)
          (set workspace.session_file (.. T.temp :/not-saved.jsonl))
          (T.fails (fn [] (T.await #(core.start workspace))) "Another Neovim runs")
          (assert (= session workspace.session (. (T.saved workspace) :session))))))

    (T.case "a lock whose editor and agent are gone does not show the task as running elsewhere"
      (fn []
        (let [workspace (T.prepare repository "Owner gone")]
          (T.owner workspace :live)
          (assert (= :external (core.status workspace)) (core.status workspace))
          (T.owner workspace :dead)
          (assert (= :prepared (core.status workspace)) (core.status workspace))
          (T.owner workspace :dead :live)
          (assert (= :external (core.status workspace)) "The agent outlived its editor")
          (T.fails #(T.await #(core.start workspace)) "is owned by another editor")
          ;; A lock that is valid JSON but not an object is not ours to remove, and must not raise.
          (core.write (lock workspace) :null)
          (core.unlock workspace)
          (assert (vim.uv.fs_stat (lock workspace))))))))

;; #18: an empty or corrupt owner.json left by a crash can be recovered; a fresh one is respected.
(T.issue 18
  (fn []
    (local repository (T.open_repository))

    (fn damaged-lock [workspace age]
      (let [path (.. (core.directory workspace) :/owner.json)
            time (- (os.time) age)]
        (T.write path [""])
        (T.corrupt path :empty)
        (assert (vim.uv.fs_utime path time time))
        path))

    (T.case "an old corrupt lock is recovered"
      (fn []
        (let [workspace (T.prepare repository "Old lock")
              path (damaged-lock workspace 60)]
          (T.choose [{:match :Recover :answer "Recover abandoned lock"}])
          (let [job (T.start workspace)]
            (assert (= (vim.fn.getpid) (. (core.read_json path) :pid))
                    "The lock must now belong to this editor")
            (assert (T.await #(core.stop_wait workspace job)))))))

    (T.case "a fresh corrupt lock is left alone"
      (fn []
        (let [workspace (T.prepare repository "Fresh lock")]
          (damaged-lock workspace 0)
          (T.choose [])
          (T.fails (fn [] (T.await #(core.start workspace))) "unknown owner"))))))

;; #70: start, restart, finish and delete run one at a time per task, a takeover by another editor
;; shows as external, and a delete's own agent exit reports no refresh error.
(T.issue 70
  (fn []
    (local repository (T.open_repository))

    (fn stop [workspace job] (T.await #(core.stop_wait workspace job)))

    (T.case "a start while the finish dialog is open is refused"
      (fn []
        (local workspace (T.prepare repository "Finish first"))
        (local job (T.start workspace))
        (assert (stop workspace job))
        (T.choose [{:match :Finish
                    :answer "Commit and merge"
                    :before (fn [] (core.task #(core.start workspace)))}]) ; p pressed meanwhile
        (T.await #(core.finish workspace))
        (assert (and (= job (. core.jobs workspace.id)) workspace.finished)
                "Finish must complete without a new agent")
        (assert (T.notified "is busy (finish)") "The start must say why it was refused")))

    (T.case "a start while a delete stops the agent is refused, and the delete stays quiet"
      (fn []
        (set vim.env.TASKBAY_SLOW "git status=400ms")
        (local workspace (T.prepare repository "Delete first"))
        (T.start workspace)
        (set T.messages [])
        (var done false)
        (core.task (fn []
                     (core.delete workspace)
                     (set done true)))
        (core.task #(core.start workspace))
        (assert (vim.wait 8000 #done 10) "The delete must finish")
        (T.sleep 600)
        (set vim.env.TASKBAY_SLOW nil)
        (assert (and (= 0 (core.live))
                     (not (. core.jobs workspace.id))
                     (not (vim.uv.fs_stat workspace.path)))
                "No agent may outlive the delete")
        (assert (and (T.notified "is busy (delete)") (not (T.notified "Cannot refresh")))
                (table.concat T.messages "\n"))))

    (T.case "a stopped task taken over by another editor shows as external"
      (fn []
        (local workspace (T.prepare repository "Taken over"))
        (assert (= nil workspace.url) "A local task has no URL; its file path is not one")
        (local job (T.start workspace))
        (assert (stop workspace job))
        (T.owner workspace :live)
        (assert (= :external (core.status workspace)) (core.status workspace))))))

;; #77: the agent lifecycle across editors and races: a second editor keeps the session the first
;; recorded, quitting or stopping while a start waits starts no agent, a restart forgets an old
;; worktree move, an agent that never reported gets its prompt again, and a launch that loses the
;; last slot stays prepared.
(T.issue 77
  (fn []
    (local repository (T.open_repository))

    (T.case "a save keeps the session another editor recorded meanwhile, and a start resumes it"
      (fn []
        (let [workspace (T.prepare repository "Two editors")
              record (T.saved workspace)]
          ;; what the other editor saved
          (set record.started true)
          (set record.session_file (.. T.temp :/session.jsonl))
          ;; on disk, so the start keeps it (a missing one starts anew)
          (T.write record.session_file ["{}"])
          (core.write (.. (core.directory workspace) :/workspace.json) (vim.json.encode record))
          (set workspace.title "Retitled here")
          (core.save workspace)
          (let [saved (T.saved workspace)]
            (assert (and (= true saved.started) (= record.session_file saved.session_file)
                         (= "Retitled here" saved.title))
                    (vim.inspect saved)))
          ;; again, with no save here before the start
          (set record.session_file (.. T.temp :/later.jsonl))
          (T.write record.session_file
                   [(vim.json.encode {:type :session :id workspace.session :cwd workspace.path})])
          (core.write (.. (core.directory workspace) :/workspace.json) (vim.json.encode record))
          (T.await #(core.start workspace))
          (assert (T.has (table.concat (. core.jobs workspace.id :argv) " ") record.session_file)
                  "The start must see the session"))))

    (T.case "quitting or stopping while a start waits on Git starts no agent"
      (fn []
        (let [workspace (T.prepare repository "Quit while starting")]
          (var done false)
          (fn start []
            (core.task (fn []
                         (core.start workspace)
                         (set done true))))
          (set T.messages [])
          (start)
          (set core.quitting true)
          (assert (vim.wait 5000 #(T.notified "Taskbay is quitting") 10) (T.said))
          (set core.quitting false)
          (assert (not (. core.jobs workspace.id)) "No agent may start during a quit")
          (start)
          (core.stop workspace)
          (assert (and (vim.wait 5000 #done 10) (not (. core.jobs workspace.id)))
                  "No agent after a stop")
          (assert (T.notified "is still starting; its agent will not start") (T.said)))))

    (T.case "a restart forgets an old worktree move and gives the task as it reads now once"
      (fn []
        (let [workspace (T.prepare repository "Moved before")
              first (+ 1 (length T.messages))]
          (T.start workspace)
          (set workspace.moved_from :/old/path)
          (T.write (tasks.file workspace) ["# Moved before" "" "Edited."])
          (T.choose [{:match :Restart :answer "Restart with the current task"}])
          (T.await #(core.restart workspace))
          (assert (and (= nil workspace.moved_from) (= nil (. (T.saved workspace) :moved_from)))
                  "moved_from must be cleared")
          (assert (not (vim.wait 600 #(T.notified "Sent the updated task" first) 20)) (T.said))
          (T.await #(core.stop_wait workspace (. core.jobs workspace.id))))))

    (T.case "a failed restart keeps the task hash of the conversation it keeps"
      (fn []
        (let [workspace (T.prepare repository "Edited then restarted")
              job (T.start workspace)]
          (assert (T.await #(core.stop_wait workspace job)))
          (let [before workspace.task_sha
                file (tasks.file workspace)]
            (vim.fn.writefile (vim.list_extend (vim.fn.readfile file)
                                               ["An edit the old conversation has not seen."])
                              file)
            (var done false)
            (core.task (fn []
                         (pcall core.restart workspace)
                         (set done true)))
            (set core.quitting true) ; a quit confirmed while the restart waits on Git
            (assert (vim.wait 5000 #done 10))
            (set core.quitting false)
            (assert (and workspace.session_file (= before workspace.task_sha))
                    "The next p must still send the edit")))))

    (T.case "saving a changed task says how its agent gets the new text"
      (fn []
        (let [workspace (T.prepare repository "Told about edits")
              job (T.start workspace)
              path (tasks.file workspace)]
          ((. (require :taskbay.editor) :open) workspace)
          (assert (vim.wait 3000 #(= path (vim.api.nvim_buf_get_name 0)) 10))
          (fn save [lines text]
            (let [first (+ 1 (length T.messages))]
              (vim.api.nvim_buf_set_lines 0 -1 -1 false lines)
              (vim.cmd "silent write")
              (vim.wait 500 #(T.notified text first) 10)))
          (assert (not (save [] "text")) (.. "Nothing changed: " (T.said)))
          (assert (save [:More.] "the agent still has the old text") (T.said))
          (T.await #(core.stop_wait workspace job))
          (assert (save ["Even more."] "resumes with the new text") (T.said)))))

    (T.case "an agent that exits before reporting leaves the task unstarted"
      (fn []
        (let [workspace (T.prepare repository "Exits at once")
              bin (.. T.temp :/exiting)
              cmd (.. bin :/pi)
              pi vim.g.taskbay.pi]
          (vim.fn.mkdir bin :p)
          (vim.fn.writefile ["#!/bin/sh" "exit 3"] cmd)
          (vim.uv.fs_chmod cmd 493)
          (T.configure {:pi {: cmd}})
          (T.await #(core.start workspace))
          (let [job (. core.jobs workspace.id)]
            (assert (vim.wait 5000 #job.exited 10)))
          (T.sleep 100)
          (T.configure {: pi})
          (assert (and (not workspace.started) (not (. (T.saved workspace) :started)))
                  "p must send the prompt again"))))

    (T.case "a launch that loses the last slot while waiting stays prepared"
      (fn []
        (T.configure {:max_agents 1})
        (let [first (tasks.create repository "First launch")
              second (tasks.create repository "Second launch")]
          (set T.messages [])
          (ui.launch repository first)
          (ui.launch repository second))
        (assert (vim.wait 10000 #(T.notified "Prepared ") 10) (T.said))
        (assert (not (T.notified "Agent limit reached")) (T.said))
        (each [_ job (pairs core.jobs)]
          (when (not job.exited) (vim.fn.jobstop job.channel)))
        (T.configure {:max_agents 3})))))

(T.issue :two-editors
  (fn []
    (local repository (T.open_repository))
    ;; Runs each of works in a task of its own and waits for all; returns their errors.
    (fn at-once [works]
      (let [errors []]
        (var left (length works))
        (each [_ work (ipairs works)]
          (core.task (fn []
                       (let [(ok err) (pcall work)]
                         (when (not ok) (table.insert errors (tostring err)))
                         (set left (- left 1))))))
        (assert (vim.wait 20000 #(= 0 left) 10))
        errors))

    (T.case "two editors that start the same task share its worktree"
      (fn []
        (let [task (tasks.create repository :Shared)
              other (T.load_core)
              made []
              prepare (fn [editor] #(table.insert made (editor.prepare repository task :main true)))]
          (assert (vim.deep_equal [] (at-once [(prepare core) (prepare other)])))
          (assert (= (. made 1 :path) (. made 2 :path)))
          (assert (= 2 (length (vim.split (T.git repository.root :worktree :list) "\n")))))))

    (T.case "a task deleted by another editor is forgotten, and its successor kept"
      (fn []
        (let [workspace (T.prepare repository :Old)
              other (T.load_core)]
          (other.load)
          (let [theirs (. other.workspaces workspace.id)]
            (T.await #(core.delete workspace))
            (let [new (tasks.create repository :New)]
              (assert (= new.number theirs.number) "The number is used again")
              (T.fails #(T.await #(other.delete theirs)) "already deleted in another editor")
              (assert (vim.uv.fs_stat (tasks.file new)) "The new task must stay"))
            (assert (= nil (. other.workspaces workspace.id)))
            (other.save theirs)
            (core.save workspace)
            (assert (not (vim.uv.fs_stat (core.directory theirs))) "Its state must not come back")))))

    (T.case "a deleted task's start fails instead of leaving a worktree"
      (fn []
        (let [task (tasks.create repository "Deleted while starting")
              claimed core.claimed]
          (T.stub core :claimed (fn [...]
                                  (tasks.delete task)
                                  (claimed ...)))
          (T.fails #(T.await #(core.prepare repository task :main true)) "does not match its ID")
          (rawset core :claimed claimed)
          (assert (= "" (T.git repository.root :branch :--list :task/*deleted*))))))

    (T.case "tasks finished at the same time land one after the other"
      (fn []
        (T.git repository.root :config :core.hooksPath (.. T.temp :/hooks))
        (T.write (.. T.temp :/hooks/pre-merge-commit) ["#!/bin/sh" "sleep 0.3"])
        (assert (vim.uv.fs_chmod (.. T.temp :/hooks/pre-merge-commit) 493))
        (let [workspaces (icollect [_ title (ipairs [:One :Two :Three])]
                           (let [workspace (T.prepare repository title)]
                             (T.write (.. workspace.path "/" title) [title])
                             workspace))]
          (rawset core :choose (fn [choices] (. choices 2)))
          (for [_ 1 4]
            (each [_ err (ipairs (at-once (icollect [_ workspace (ipairs workspaces)]
                                            (when (not workspace.finished) #(core.finish workspace)))))]
              (assert (T.has err "got new commits while finishing") err)))
          (assert (: (vim.iter workspaces) :all #$.finished))
          (assert (= "" (T.git repository.root :status :--porcelain :--untracked-files=no))))))

    (T.case "without hard links a name still has one owner"
      (fn []
        (let [workspace (T.prepare repository "No hard links")
              other (T.load_core)
              restore (T.stub vim.uv :fs_link #(values nil "EPERM: operation not permitted" :EPERM))]
          (core.lock workspace :run)
          (T.fails #(T.await #(other.lock workspace :run)) "owned by another editor")
          (core.unlock workspace)
          (T.await #(other.lock workspace :run))
          (other.unlock workspace)
          (restore))))

    (T.case "what another editor saved about a pull request is kept"
      (fn []
        (let [workspace (T.prepare repository :Reviewed)
              other (T.load_core)
              pr (fn [state] {:number 7 :url "https://example.com/7" : state})]
          (set workspace.pr (pr :open))
          (core.save workspace)
          (other.load)
          (set (workspace.pr workspace.finished) (values (pr :merged) true))
          (core.save workspace)
          (let [theirs (. other.workspaces workspace.id)]
            (other.save theirs)
            (assert (and theirs.finished (= :merged theirs.pr.state)
                         (= :merged (. (T.saved workspace) :pr :state)))
                    (vim.inspect theirs))
            (let [known theirs.pr]
              (other.save theirs)
              (assert (= known theirs.pr) "Without news it stays the same table: a sync tells by it"))))))

    (T.case "a claim is waited for, taken over from a dead editor and given back after an error"
      (fn []
        (let [path (.. vim.g.taskbay.state_dir :/thing.lock)]
          (T.owner {:id :unused} :dead)
          (assert (vim.uv.fs_rename (.. vim.g.taskbay.state_dir :/unused/owner.json) path))
          (assert (= :done (T.await #(core.claimed :thing :Thing #:done))))
          (T.fails #(T.await #(core.claimed :thing :Thing #(error :failed 0))) :failed)
          (assert (not (vim.uv.fs_stat path)))
          (T.stub core :sleep #nil)
          (T.fails (fn [] (T.await #(core.claimed :thing :Thing #(core.claimed :thing :Thing #nil))))
                   "Thing is busy in another task or editor"))))))

(T.done "regressions: ownership (#6, #9, #18, #70, #77)")
