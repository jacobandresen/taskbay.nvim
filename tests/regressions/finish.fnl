(local T ((require :lib) {:name :finish}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))

;; #5: errors raised in a task after it has waited (core.sleep, stop_wait) must reach the user.
(T.issue 5
  (fn []
    (local repository (T.open_repository))

    (T.case "an error after core.sleep is shown"
      (fn []
        (T.reported (fn []
                      (core.sleep 10)
                      (error "raised after sleeping" 0))
                    "raised after sleeping")))

    (T.case "deleting a task with unsaved edits while its agent runs says why it stopped"
      (fn []
        (let [workspace (T.prepare repository "Unsaved edits")]
          (T.job workspace)
          (vim.cmd.edit (vim.fn.fnameescape (tasks.file workspace)))
          (vim.api.nvim_buf_set_lines 0 -1 -1 false [:unsaved])
          (T.reported #(core.delete workspace) "Save or discard modified task buffers")
          (assert (vim.uv.fs_stat workspace.path) "The refused delete must keep the worktree")
          (set vim.bo.modified false))))))

;; #10: finishing a task commits every change in its worktree, including files written while the
;; finish dialog was open or before its agent stopped.
(T.issue 10
  (fn []
    (local repository (T.open_repository))

    (fn finish-with-late-write [title with-agent?]
      (let [workspace (T.prepare repository title)]
        (when with-agent? (T.job workspace))
        (T.choose [{:match "Worktree: clean"
                    :before (fn [message]
                              (assert (not (T.has message "Already finished")) message)
                              (T.write (.. workspace.path :/late.txt) [title]))
                    :answer (if with-agent? "Stop the agent, commit and merge" "Commit and merge")}])
        (T.await #(core.finish workspace))
        (assert workspace.finished "The task must be finished")
        (assert (vim.uv.fs_stat (.. repository.root :/late.txt)) "late.txt must be merged into main")
        (assert (= "" (T.git workspace.path :status :--porcelain)) "Nothing may be left uncommitted")
        (assert (= (T.git repository.root :rev-parse :HEAD) (T.git workspace.path :rev-parse :HEAD))
                "main has no commits of its own: it is fast-forwarded")
        (T.git repository.root :rm :-q :late.txt)
        (T.git repository.root :commit :-q :-m "Remove late.txt")))

    (T.case "a file written while the dialog is open is committed"
      #(finish-with-late-write "Late write" false))

    (T.case "a file written before the running agent stopped is committed"
      #(finish-with-late-write "Late agent write" true))))

;; #17: deleting works when the task tab is the only tab, and a refused delete leaves the agent
;; running.
(T.issue 17
  (fn []
    (local repository (T.open_repository))

    (T.case "delete from the only tab"
      (fn []
        (let [workspace (T.prepare repository "Only tab")]
          (core.open workspace)
          (vim.cmd :tabonly!)
          (T.job workspace)
          (core.show workspace)
          (vim.cmd.stopinsert)
          (T.await #(core.delete workspace))
          (assert (not (vim.uv.fs_stat workspace.path)) "The worktree must be deleted")
          (assert (and (= 1 (length (vim.api.nvim_list_tabpages))) (= nil vim.t.taskbay_workspace))
                  "One empty tab must remain"))))

    (T.case "a refused delete keeps the agent running"
      (fn []
        (let [workspace (T.prepare repository "Modified file")]
          (core.open workspace)
          (let [job (T.job workspace)]
            (vim.cmd.edit (vim.fn.fnameescape (.. workspace.path :/README.md)))
            (vim.api.nvim_buf_set_lines 0 -1 -1 false [:unsaved])
            (T.reported #(core.delete workspace) "Save or discard modified files")
            (assert (not job.exited) "The agent must keep running")
            (set vim.bo.modified false)))))))

;; #43: finishing must not merge into a branch changed after the destination was confirmed.
(T.issue 43
  (fn []
    (fn changed-destination [name change ?with-agent]
      (local repo (T.create_repository name))
      (local task (tasks.create repo "Destination check"))
      (local workspace (T.await #(core.prepare repo task :HEAD true)))
      (local result (.. repo.root "/result.txt"))
      (fn revision [ref] (T.git repo.root :rev-parse ref))
      (local original (revision :main))
      (T.write (.. workspace.path "/result.txt") [name])
      (local job (if ?with-agent (T.job workspace)))
      (T.choose [{:match "into main"
                  :before #(when (not ?with-agent) (change repo))
                  :answer (if ?with-agent "Stop the agent, commit and merge" "Commit and merge")}])
      (local stop-wait core.stop_wait)
      (when ?with-agent
        (rawset core :stop_wait (fn [...]
                                  (let [stopped (stop-wait ...)]
                                    (change repo)
                                    stopped))))
      (local (ok err) (pcall T.await #(core.finish workspace)))
      (rawset core :stop_wait stop-wait)
      (assert (and (not ok) (: (tostring err) :find "Merge destination branch changed" 1 true))
              (tostring err))
      (assert (and (not workspace.finished) (not (. (T.saved workspace) :finished)))
              "A refused merge must not mark the task finished")
      (assert (= original (revision :main)) "The approved branch must remain unchanged")
      (assert (= original (revision :HEAD)) "The unapproved destination must remain unchanged")
      (assert (not (vim.uv.fs_stat result)) "No task files may reach the unapproved checkout")
      (assert (= "" (T.git workspace.path :status :--porcelain))
              "Task work must survive in its own commit")
      (when job
        (assert job.exited "The agent must have stopped before checking the destination"))
      (T.git repo.root :checkout :-q :main)
      (T.choose [{:answer "Commit and merge"}])
      (T.await #(core.finish workspace))
      (assert (and workspace.finished (vim.uv.fs_stat result))
              "Retry on the approved branch must work"))

    (fn switch-branch [repo] (T.git repo.root :checkout :-q :-b :unintended))

    (T.case "branch switches while confirming" #(changed-destination :confirm switch-branch))

    (T.case "HEAD detaches while confirming"
      #(changed-destination :detached (fn [repo] (T.git repo.root :checkout :-q :--detach))))

    (T.case "branch switches while stopping the agent"
      #(changed-destination :stopping switch-branch true))))

;; #82: finishing (merging) a task closes its tab(s), while a cancelled or failed finish keeps
;; them open.
(T.issue 82
  (fn []
    (core.setup)
    (local repository (T.create_repository :repo))
    (local root (core.real repository.root))
    (vim.cmd.cd (vim.fn.fnameescape root))

    (fn current-tab [] (vim.api.nvim_get_current_tabpage))
    (fn valid? [tab] (vim.api.nvim_tabpage_is_valid tab))

    (T.case "finishing a task closes its tab whether invoked from the task tab or main tab"
      (fn []
        (let [ws (T.prepare repository "Finish from task tab")
              _ (core.open ws)
              task-tab (current-tab)]
          (assert (= ws.id (. vim.t task-tab :taskbay_workspace)))
          (T.write (.. ws.path :/one.txt) [:one])
          (var announced nil)
          (let [restore (T.stub core :changed #(set announced ws.finished))]
            (T.finish ws "Commit and merge")
            (restore))
          (assert (and ws.finished announced) "Task must be marked finished, and the panel told")
          (assert (not (valid? task-tab)) "Task tab must be closed after merge")
          (assert (= (core.main_tab) (current-tab)) "Current tab must fall back to the main tab"))
        (let [ws (T.prepare repository "Finish from main tab")
              _ (core.open ws)
              task-tab (current-tab)]
          (vim.api.nvim_set_current_tabpage (core.main_tab))
          (T.write (.. ws.path :/two.txt) [:two])
          (T.finish ws "Commit and merge")
          (assert ws.finished "Second task must be marked finished")
          (assert (not (valid? task-tab)) "Background task tab must be closed after merge")
          (assert (= (core.main_tab) (current-tab)) "Main tab must stay current"))))

    (T.case "cancelled or failed finish leaves the task tab open"
      (fn []
        (let [ws (T.prepare repository "Keep tab on cancel or conflict")
              _ (core.open ws)
              task-tab (current-tab)]
          (T.fails #(T.await #(core.finish {:source :github})) "Only local tasks")
          (T.finish ws :Cancel)
          (assert (and (not ws.finished) (valid? task-tab)) "Cancel must keep the task tab open")

          ;; Create a merge conflict on README.md between main and the task branch.
          (T.write (.. root :/README.md) ["main change"])
          (let [commit (vim.system [:git :-C root :commit :-am "main change"])]
            (assert (= 0 (. (commit:wait) :code))))
          (T.write (.. ws.path :/README.md) ["task change"])
          (assert (not (pcall T.finish ws "Commit and merge")) "Conflicting merge must fail")
          (assert (valid? task-tab) "Failed merge must keep the task tab open")
          (: (vim.system [:git :-C root :merge :--abort]) :wait))))))

;; #90: finishing merges the destination into the task's worktree first, so conflicts stay there.
;; #91: finish_check must pass in the worktree before a task lands.
(T.issue :90-91
  (fn []
    (local repository (T.create_repository :repo))
    (local root (core.real repository.root))
    (core.setup)
    (vim.cmd.cd (vim.fn.fnameescape root))

    (fn commit [file lines]
      (T.write (.. root "/" file) lines)
      (T.git root :add file)
      (T.git root :commit :-q :-m (.. "Change " file))
      (T.git root :rev-parse :HEAD))

    (fn finish [workspace steps]
      (T.choose steps)
      (T.await #(core.finish workspace)))

    (fn merging? [workspace]
      (= 0 (. (: (vim.system [:git :-C workspace.path :rev-parse :-q :--verify :MERGE_HEAD]) :wait)
              :code)))

    (fn first-line [path] (. (vim.fn.readfile path) 1))

    (fn check-clean [head]
      (assert (and (= "" (T.git root :status :--porcelain :-uno))
                   (= head (T.git root :rev-parse :HEAD)))
              "The main checkout must stay untouched"))

    (local merge {:match :Finish :answer "Commit and merge"})
    (local checked {:match "Check: " :answer "Commit and merge"})

    (T.case "a branch behind its destination merges without conflicts and keeps first-parent history"
      (fn []
        (let [workspace (T.prepare repository :Behind)]
          (T.write (.. workspace.path :/task.txt) [:task])
          (let [head (commit :main.txt [:main])]
            (finish workspace [merge])
            (assert (and workspace.finished (= head (T.git root :rev-parse "HEAD^1")))
                    "The destination stays the first parent")
            (assert (and (vim.uv.fs_stat (.. root :/task.txt)) (vim.uv.fs_stat (.. root :/main.txt))))))))

    (var workspace nil)
    (var head nil)

    (T.case "a conflict stays in the worktree and can be undone"
      (fn []
        (set workspace (T.prepare repository :Conflict))
        (T.write (.. workspace.path :/README.md) [:task])
        (set head (commit :README.md [:main]))
        (local buf (T.edit (.. workspace.path :/README.md)))
        (fn conflict []
          (assert (vim.startswith (. (vim.api.nvim_buf_get_lines buf 0 1 false) 1) "<<<<<<<") "The buffer shows the conflict"))
        (finish workspace [merge {:match :README.md :before conflict :answer "Undo the merge in the worktree"}])
        (assert (vim.deep_equal [:task] (vim.api.nvim_buf_get_lines buf 0 -1 false)) "Its buffer too")
        (assert (and (not (merging? workspace)) (not workspace.finished)))
        (assert (= :task (first-line (.. workspace.path :/README.md))) "The task's work is back")
        (check-clean head)))

    (T.case "unresolved conflicts are never committed"
      (fn []
        (finish workspace [merge {:match "merge conflicts" :answer "Resolve them myself"}])
        (assert (and (= workspace (core.current)) (merging? workspace))
                "The task's tab opens on the conflict")
        ;; Finishing again asks about the conflicts instead of committing their markers.
        (let [before (T.git workspace.path :rev-parse :HEAD)]
          (finish workspace [{:match :README.md :answer "Resolve them myself"}])
          (assert (and (= before (T.git workspace.path :rev-parse :HEAD)) (merging? workspace))))
        (check-clean head)))

    (T.case "the agent is asked to resolve them, stopped or running"
      (fn []
        (local ask {:match "merge conflicts" :answer "Ask the agent to resolve them"})
        (fn asked [] (select 2 (: (T.received workspace) :gsub "Resolve every conflict" "")))
        (finish workspace [ask])
        (let [job (. core.jobs workspace.id)]
          (assert (vim.wait 5000 #(= 1 (asked)) 10) "A started agent gets the conflicts")
          (finish workspace [ask])
          (assert (and (vim.wait 5000 #(= 2 (asked)) 10) (= job (. core.jobs workspace.id)))
                  "A running agent gets them in the same conversation"))
        (check-clean head)))

    (T.case "a resolution finishes, also one that keeps the task's side"
      (fn []
        (T.write (.. workspace.path :/README.md) [:task])
        (T.git workspace.path :add :README.md)
        (assert (and (= "" (T.git workspace.path :status :--porcelain)) (merging? workspace))
                "Nothing changed but the merge")
        (finish workspace [{:match :Finish :answer "Stop the agent, commit and merge"}])
        (assert (and workspace.finished (not (merging? workspace))))
        (assert (= head (T.git root :rev-parse "HEAD^1"))
                "The destination stays the first parent after a retry too")
        (assert (and (= :task (first-line (.. root :/README.md)))
                     (= "" (T.git root :status :--porcelain :-uno))))))

    (T.case "a merge refused without conflicts is reported and leaves no merge behind"
      (fn []
        (local refused (T.prepare repository :Refused))
        (T.write (.. refused.path :/refused.txt) [:task])
        (set head (commit :other.txt [:main]))
        (local hook (.. root :/.git/hooks/pre-merge-commit))
        (T.write hook ["#!/bin/sh" "echo no merges today >&2" "exit 1"])
        (assert (vim.uv.fs_chmod hook 493))
        (T.fails #(finish refused [merge]) "no merges today")
        (vim.uv.fs_unlink hook)
        (assert (and (not (merging? refused)) (not refused.finished)))
        (check-clean head)))

    (T.case "finish_check and worktree_setup must be commands"
      (fn []
        (each [_ name (ipairs [:finish_check :worktree_setup])]
          (each [_ value (ipairs [" " 1])]
            (T.configure {name value})
            (T.fails core.settings (.. :taskbay. name " must be a shell command")))
          (let [settings vim.g.taskbay]
            (tset settings name nil)
            (set vim.g.taskbay settings)))))

    (set workspace (T.prepare repository :Checked))
    (T.write (.. workspace.path :/result.txt) [:wrong])
    (T.configure {:finish_check (.. "printf '\\033[31mchecking %s\\033[0m\\n' \"$TASKBAY_ROOT\" >&2; "
                                    "grep -q right result.txt")})

    (T.case "a failing check shows its output and lands nothing when cancelled"
      (fn []
        (finish workspace [checked {:match "exit code 1"
                           :before (fn [message]
                                     (assert (message:find (.. "\nchecking " root) 1 true)
                                             (.. "Plain output with the main checkout: " message)))
                           :answer :Cancel}])
        (assert (and (not workspace.finished) (not (vim.uv.fs_stat (.. root :/result.txt)))))))

    (T.case "the agent can be asked to fix it"
      (fn []
        (finish workspace [checked {:match "check failed" :answer "Ask the agent to fix it"}])
        (assert (vim.wait 5000 #(not= nil (: (T.received workspace) :find "Fix the cause" 1 true)) 10))
        (assert (not workspace.finished))
        (let [job (. core.jobs workspace.id)]
          (assert (T.await #(core.stop_wait workspace job))))))

    (T.case "a passing check lands the task"
      (fn []
        (T.write (.. workspace.path :/result.txt) [:right])
        (finish workspace [checked])
        (assert (and workspace.finished (vim.uv.fs_stat (.. root :/result.txt))))))

    (T.case "a check that changes the task's files lands nothing until they are reviewed"
      (fn []
        (let [other (T.prepare repository :Formatted)
              file (.. other.path :/result.txt)]
          (T.write file [:ugly])
          (T.configure {:finish_check "echo pretty > result.txt; echo report > report.txt"})
          (T.fails #(finish other [checked]) "The check changed files of the task")
          (assert (and (not other.finished) (= :pretty (first-line file))))
          (vim.uv.fs_unlink (.. other.path :/report.txt))
          (finish other [checked])
          (assert (and other.finished (= :pretty (first-line (.. root :/result.txt))))
                  "New files that the check leaves do not count"))))

    (T.case "what a check builds in a submodule does not count"
      (fn []
        (let [library (. (T.create_repository :library) :root)]
          (T.git root :-c :protocol.file.allow=always :submodule :add :-q library :library)
          (T.git root :commit :-q :-m "Add library"))
        (let [other (T.prepare repository :Submodule)]
          (T.git other.path :-c :protocol.file.allow=always :submodule :update :--init :-q)
          (T.write (.. other.path :/used.txt) [:used])
          (T.configure {:finish_check "echo built > library/built.o; echo built >> library/README.md"})
          (finish other [checked])
          (assert other.finished))))

    (T.configure {:finish_check "grep -q right result.txt"})
    (T.case "a failing check can be overruled"
      (fn []
        (let [other (T.prepare repository :Overruled)]
          (T.write (.. other.path :/result.txt) [:wrong])
          (finish other [checked {:match "check failed" :answer "Finish anyway"}])
          (assert other.finished))))

    (T.case "a destination that moved during the check is not merged into unseen"
      (fn []
        (let [other (T.prepare repository :Moved)]
          (T.write (.. other.path :/moved.txt) [:task])
          (T.configure {:finish_check "git -C \"$TASKBAY_ROOT\" commit -q --allow-empty -m moved"})
          (T.fails #(finish other [checked]) "got new commits while finishing")
          (assert (and (not other.finished) (not (vim.uv.fs_stat (.. root :/moved.txt))))))))))

(T.done "regressions: finish (#5, #10, #17, #43, #82, #90, #91)")
