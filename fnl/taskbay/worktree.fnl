;; Git worktrees for tasks: preparing, validating, counting changes, listing diffs, renaming when
;; a task's title changes, refreshing, and deleting. Constructed by core with its private helpers.
(local tasks (require :taskbay.store))
(local uv vim.uv)

(fn [core deps]
  (local {: git-ok? : git-long : records : file-buffers : tabs-of : close-tabs : forget-roots
          : wipe-buffers : close-watcher : directory : load-workspace : session-name : read-bytes
          : try : tcd : wait-until : owned-elsewhere? : assert-not-external}
         deps)

  (fn worktrees [root]
    (let [entries []]
      (var current nil)
      (each [_ field (ipairs (vim.split (core.git root :worktree :list :--porcelain :-z) "\0" {:plain true}))]
        (if (vim.startswith field "worktree ")
            (do
              (set current {:path (core.real (field:sub 10))})
              (table.insert entries current))
            (vim.startswith field "branch ")
            (set current.branch (pick-values 1 (: (field:sub 8) :gsub "^refs/heads/" "")))
            (vim.startswith field :locked)
            (set current.locked true)))
      entries))

  (fn base [repo ref]
    (let [result (core.run [:git :rev-parse :--verify :--end-of-options (.. ref "^{commit}")] repo.root true)]
      (when (= 0 result.code) (vim.trim result.stdout))))

  ;; True when the current branch has no commits yet (a fresh git init).
  (fn unborn [repo]
    (and (not (git-ok? repo.root :rev-parse :--verify :--quiet :HEAD))
         (git-ok? repo.root :symbolic-ref :--quiet :HEAD)))

  (fn branch-exists? [root branch]
    (git-ok? root :show-ref :--verify :--quiet (.. :refs/heads/ branch)))

  ;; The first unused "<stem>", "<stem>-2", ... worktree path in parent and its branch. The
  ;; current path/branch (a rename) and own-branch (a branch being adopted) count as free.
  (fn free-name [root parent target common ?current ?own-branch]
    (let [stem (tasks.stem target)
          parent (core.real parent)]
      (fn taken? [path branch]
        (accumulate [taken false _ other (pairs core.workspaces) &until taken]
          (and (= common other.common) (not= other ?current)
               (or (= path other.path) (= branch other.branch)))))
      (fn free? [path branch]
        (and (not (taken? path branch))
             (or (and ?current (= path ?current.path)) (not (uv.fs_lstat path)))
             (or (and ?current (= branch ?current.branch)) (= branch ?own-branch)
                 (not (branch-exists? root branch)))))
      (let [name (faccumulate [found nil n 1 100 &until found]
                   (let [name (if (= 1 n) stem (.. stem "-" n))]
                     (when (free? (.. parent "/" name) (tasks.branch target name)) name)))]
        (assert name (.. "No free worktree name for " stem))
        (values (.. parent "/" name) (tasks.branch target name)))))

  ;; Number of changed paths in a worktree (a rename counts once), or nil and Git's error.
  (fn changed-count [path]
    ;; Never take index.lock on background status refreshes: a concurrent git add/commit would fail.
    (let [argv [:git :--no-optional-locks :status :--porcelain=v1 :-z :--untracked-files=all]
          result (core.run argv path true)]
      (if (not= 0 result.code)
          (values nil (core.clean result.stderr))
          (let [changes (records result.stdout)]
            (var count 0)
            (var i 1)
            (while (<= i (length changes))
              (set count (+ count 1))
              ;; a rename's record is followed by its old name
              (set i (+ i (if (: (: (. changes i) :sub 1 2) :find "[RC]") 2 1))))
            count))))

  (local preparing {})
  ;; Local task identities being prepared: their task file must not be deleted as a pending task.
  (local preparing-tasks {})

  ;; Drops the registration of a worktree whose directory is gone. Not `git worktree prune`: others may
  ;; be missing only for now, on a drive that is not mounted.
  (fn unregister [root path]
    (core.run [:git :worktree :remove :--force path] root true))

  ;; The registered worktree that has the task's branch checked out.
  (fn attached-worktree [root target]
    (accumulate [attached nil index entry (ipairs (core.worktrees root))]
      (if (and entry.branch (tasks.owns_branch target entry.branch)
               (or (uv.fs_stat entry.path) (not= 0 (. (unregister root entry.path) :code))))
          (do
            ;; The main checkout (listed first) is never a task's worktree: finishing would commit its
            ;; unrelated changes and merge into another task's branch.
            (assert (< 1 index)
                    (.. "The task's branch " entry.branch " is checked out in the main checkout "
                        entry.path "; switch that checkout to another branch first"))
            entry)
          attached)))

  ;; The task's existing branch, checked out nowhere.
  (fn unattached-branch [root target]
    (let [prefix (pick-values 1 (: (tasks.branch target "") :gsub "/$" ""))
          names (core.git root :for-each-ref "--format=%(refname:short)" (.. :refs/heads/ prefix))]
      (accumulate [owned nil _ name (ipairs (vim.split names "\n" {:trimempty true})) &until owned]
        (when (tasks.owns_branch target name) name))))

  (fn assert-unclaimed [repo path branch]
    (each [_ existing (pairs core.workspaces)]
      (assert (or (not= repo.common existing.common)
                  (and (not= branch existing.branch) (not= existing.path (core.real path))))
              "This branch/path belongs to a different issue repository; use a separate checkout")))

  ;; The task's worktree path and branch, made unless one is there already; the third value tells
  ;; whether it is new.
  (fn ensure-worktree [repo target reuse sha]
    (case (attached-worktree repo.root target)
      attached (do
                 (assert reuse (.. "Branch is already checked out at " attached.path))
                 (assert (not attached.locked) (.. "Worktree is locked: " attached.path))
                 (assert-unclaimed repo attached.path attached.branch)
                 (values attached.path attached.branch))
      _ (let [owned (unattached-branch repo.root target)
              _ (assert (or (not owned) reuse) (.. "Branch already exists: " (tostring owned)))
              (path branch) (free-name repo.root (tasks.worktrees_dir repo) target repo.common nil owned)]
          (assert-unclaimed repo path branch)
          (if owned
              (do
                (when (not= owned branch) (core.git repo.root :branch :-m owned branch))
                (git-long repo.root :worktree :add path branch))
              (git-long repo.root :worktree :add :-b branch path sha))
          (values path branch true))))

  (fn create [repo issue ref reuse ?base-sha target id]
    (let [sha (or ?base-sha
                  (assert (core.base repo ref) (.. "Base ref does not resolve to a commit: " ref)))]
      (set target.title issue.title)
      (let [(path branch new?) (ensure-worktree repo target reuse sha)
            workspace {: id
                       :common repo.common
                       :repo repo.repo
                       :host repo.host
                       :number issue.number
                       :title (core.clean issue.title)
                       ;; a local task's "url" is its file's path
                       :url (if (not= :local repo.source) issue.url)
                       :source repo.source
                       :task_root target.task_root
                       :task_file target.task_file
                       :path (core.real path)
                       : branch
                       :base_ref ref
                       :base_sha sha
                       :setup_pending new?}]
        (set workspace.session (session-name workspace))
        (core.save workspace)
        (tset core.workspaces id workspace)
        workspace)))

  ;; Whether another editor deleted the task: neither its worktree nor its saved state is left. It is
  ;; forgotten here then, as a new task may get its number.
  (fn deleted-elsewhere? [workspace]
    (let [gone (not (or (uv.fs_stat workspace.path) (uv.fs_stat (directory workspace))
                        (core.live_job workspace)))]
      (when gone
        (set workspace.deleted true)
        (tset core.workspaces workspace.id nil)
        (close-tabs workspace)
        (core.changed))
      gone))

  ;; The workspace another editor made since this one read the state directory.
  (fn started-elsewhere [id]
    (let [path (.. (directory {: id}) :/workspace.json)]
      (when (uv.fs_stat path)
        (load-workspace id path)
        (let [workspace (. core.workspaces id)]
          (when workspace (core.validate workspace))
          workspace))))

  (fn prepare [repo issue ref ?reuse ?base-sha]
    (core.load)
    (tasks.enabled repo)
    (let [local? (= :local repo.source)
          target {:source repo.source
                  :host repo.host
                  :repo repo.repo
                  :number issue.number
                  :task_root (or repo.task_root (if local? repo.root))
                  :task_file issue.task_file}
          issue (if local? (vim.tbl_extend :force issue (tasks.get target)) issue)]
      (when local? (set target.task_file issue.task_file))
      (let [key (if local? (tasks.identity target)
                    (.. repo.host "/" repo.repo "\0" issue.number))
            id (: (vim.fn.sha256 (.. repo.common "\0" key)) :sub 1 24)]
        ;; A second start of the same task while the first still creates its worktree waits for it,
        ;; instead of picking the next free name and leaking a duplicate worktree and branch.
        (wait-until #(not (. preparing id)))
        (assert (not (. preparing id)) (.. (tasks.label target) " is still being prepared; try again"))
        (case (. core.workspaces id)
          (where workspace (not (deleted-elsewhere? workspace)))
          (do
            (core.validate workspace)
            workspace)
          _ (do
              (tset preparing id true)
              (tset preparing-tasks key true)
              (let [start #(or (started-elsewhere id)
                               (do
                                 (when local? (tasks.get target)) ; not deleted meanwhile
                                 (create repo issue ref ?reuse ?base-sha target id)))
                    (ok result) (pcall core.claimed id (tasks.label target) start)]
                (tset preparing id nil)
                (tset preparing-tasks key nil)
                (when (not ok) (error result 0))
                result))))))

  ;; The common Git directory as Git reports it (core.common reads it from the files).
  (fn git-common [path]
    (core.real (vim.trim (core.git path :rev-parse :--path-format=absolute :--git-common-dir))))

  (fn current-branch [path] (vim.trim (core.git path :branch :--show-current)))

  (fn validate [workspace]
    (when (not (uv.fs_stat workspace.path)) (core.reattach workspace))
    (assert (uv.fs_stat workspace.path) (.. "Worktree is missing: " workspace.path))
    (assert (= workspace.common (core.git_common workspace.path))
            "Worktree now belongs to another repository")
    (when (not= workspace.branch (current-branch workspace.path)) (core.reattach workspace))
    (let [branch (current-branch workspace.path)]
      (assert (= workspace.branch branch)
              (.. "Worktree branch changed; expected " workspace.branch ", found " branch)))
    (let [entry (: (vim.iter (core.worktrees workspace.path)) :find #(= workspace.path $.path))]
      (assert entry "Path is no longer a registered worktree")
      (assert (not entry.locked) (.. "Worktree is locked: " workspace.path))
      nil))

  (fn modified? [buf]
    (and (vim.api.nvim_buf_is_loaded buf) (. vim.bo buf :modified)))

  ;; The buffers showing the task's text or fields; none may have unsaved changes.
  (fn collect-task-buffers [target]
    (let [(found task-path) (pcall tasks.file target)
          id (tasks.identity target)]
      (icollect [_ buf (ipairs (vim.api.nvim_list_bufs))]
        (when (or (and found (= task-path (vim.api.nvim_buf_get_name buf)))
                  (and (vim.api.nvim_buf_is_loaded buf) (= id (. vim.b buf :taskbay_fields_for))))
          (assert (not (modified? buf))
                  (.. "Save or discard modified task buffers before deleting " (tasks.label target)))
          buf))))

  (fn delete-pending [target]
    ;; A stale "new" row: the task may have been started meanwhile (from another row, key or editor).
    (let [key (tasks.identity target)]
      (assert (not (. preparing-tasks key))
              (.. (tasks.label target) " is being started; delete it once its row shows it"))
      (each [_ workspace (pairs core.workspaces)]
        (assert (or (not= :local workspace.source) (not= key (tasks.identity workspace)))
                (.. (tasks.label target)
                    " has a worktree now; refresh the panel and delete it from its row"))))
    (let [owned (collect-task-buffers target)]
      (tasks.delete target)
      (wipe-buffers owned)
      (core.changed)))

  ;; Raises when a file of the worktree, or a buffer in the task's tabs, has unsaved changes.
  (fn assert-saved [workspace worktree-buffers]
    (let [message (.. "Save or discard modified files before deleting " (tasks.label workspace))]
      (each [_ buf (ipairs worktree-buffers)]
        (assert (not (modified? buf)) message))
      (each [_ tab (ipairs (tabs-of workspace))]
        (each [_ win (ipairs (vim.api.nvim_tabpage_list_wins tab))]
          (assert (not (modified? (vim.api.nvim_win_get_buf win))) message)))))

  (fn remove-worktree [workspace root missing]
    (if missing
        (unregister root workspace.path)
        (do
          (core.validate workspace)
          (git-long root :worktree :remove :--force workspace.path)))
    ;; Task numbers are reused, so the branch goes too; the user confirmed losing its work.
    (let [removed (core.run [:git :branch :-D workspace.branch] root true)]
      ;; Optional: the branch may be gone already. One that stays would be adopted, with its commits,
      ;; by a later task with this number: say so.
      (when (and (not= 0 removed.code) (branch-exists? root workspace.branch))
        (core.warn (.. "Kept branch " workspace.branch ": " (vim.trim removed.stderr)
                       "; delete it by hand before a new task takes number " workspace.number)))))

  ;; The worktree, branch, task file and saved state.
  (fn remove-task [workspace]
    ;; Another editor may have renamed the worktree since. It, or the task file, may also be gone (removed
    ;; externally, or a partially failed delete); tolerate that so a stale row can always be cleaned.
    (when (not (uv.fs_stat workspace.path)) (core.reattach workspace))
    (remove-worktree workspace (assert workspace.task_root "Local task repository is missing")
                     (not (uv.fs_stat workspace.path)))
    (tasks.delete workspace)
    (set workspace.deleted true)
    (let [dir (directory workspace)]
      (assert (or (= 0 (vim.fn.delete dir :rf)) (not (uv.fs_stat dir)))
              (.. "Cannot remove workspace state: " dir))))

  (fn delete [workspace]
    (assert (= :local workspace.source) "Only local tasks can be deleted")
    (assert (not (deleted-elsewhere? workspace)) "The task was already deleted in another editor")
    (assert-not-external workspace :delete)
    (when (not (uv.fs_stat workspace.path)) (core.reattach workspace))
    (let [job (. core.jobs workspace.id)
          ;; Every check runs before anything changes, so a refused delete leaves the agent running.
          task-buffers (collect-task-buffers workspace)
          worktree-buffers (file-buffers workspace.path)]
      (assert-saved workspace worktree-buffers)
      ;; The caller has already confirmed the deletion; a running agent is stopped first
      ;; (its worktree changes were kept only until this point anyway).
      (when (core.live_job workspace) (core.stop_wait workspace job ", then delete again"))
      (close-tabs workspace)
      (core.claimed workspace.id (tasks.label workspace) #(remove-task workspace))
      (wipe-buffers task-buffers)
      (wipe-buffers worktree-buffers)
      (when job
        (close-watcher job)
        (wipe-buffers [job.buf])) ; the stopped agent's terminal is hidden, not closed with its tabs
      ((. (require :taskbay.live) :cleanup) workspace)
      (tset core.jobs workspace.id nil)
      (tset core.workspaces workspace.id nil)
      (core.changed)))

  ;; The rows of one git diff; base compares with a commit, staged the index with HEAD.
  (fn diff-rows [workspace ?base staged]
    (let [argv [:git :--no-pager :diff :--no-ext-diff :--no-textconv :--name-status :-z :-M]
          kind (if ?base :issue staged :staged :unstaged)]
      (if ?base (table.insert argv ?base)
          staged (table.insert argv :--cached))
      (table.insert argv "--")
      (let [output (. (core.run argv workspace.path) :stdout)
            fields (records output)
            rows []]
        (var i 1)
        (while (<= i (length fields))
          (let [status (. fields i)
                renamed (status:match "^[RC]")
                old (if renamed (. fields (+ i 1)))
                path (. fields (+ i (if renamed 2 1)))]
            (assert path "Invalid git diff record")
            (set i (+ i (if renamed 3 2)))
            (table.insert rows
                          {:file path
                           : old
                           : status
                           :cwd workspace.path
                           : staged
                           :base ?base
                           :text (: "%s [%s] %s" :format status kind
                                    (core.clean (if old (.. old " -> " path) path)))})))
        rows)))

  (fn files [workspace ?scope]
    (assert (or (= nil ?scope) (= :working ?scope) (= :issue ?scope))
            (.. "Unknown diff scope: " (tostring ?scope)))
    (let [rows (if (= :issue ?scope)
                   (diff-rows workspace workspace.base_sha false)
                   (vim.list_extend (diff-rows workspace nil false) (diff-rows workspace nil true)))
          untracked (core.git workspace.path :ls-files :--others :--exclude-standard :-z)]
      (each [_ path (ipairs (records untracked))]
        (table.insert rows {:file path
                            :cwd workspace.path
                            :untracked true
                            :text (.. "? [untracked] " (core.clean path))}))
      rows))

  ;; Take over the title, file name and checklist progress of the task as it reads now.
  (fn follow-task [workspace task]
    (set workspace.task_error nil)
    ;; actions_*: progress over the task's action list, shown next to the title in the panel.
    (let [progress (if (= :local workspace.source) (tasks.actions task) {})]
      (var changed false)
      (each [field value (pairs {:title (core.clean task.title)
                                 :task_file task.task_file
                                 :actions_done progress.done
                                 :actions_total progress.total})]
        (when (not= value (. workspace field))
          (tset workspace field value)
          (set changed true)))
      (when changed
        (core.save workspace)
        (core.changed))))

  (fn refresh-local [workspace]
    (when (= :local workspace.source)
      (case (pcall tasks.get workspace)
        (true task) (core.follow_task workspace task)
        (_ err) (let [message (tostring err)]
                  (when (not= message workspace.task_error)
                    (core.warn (.. "Cannot read " (tasks.label workspace) ": " message)))
                  (set workspace.task_error message)))))

  ;; Point the saved agent session at the moved worktree: pi resumes in its header's cwd.
  (fn move-session [workspace old-path]
    (let [file workspace.session_file]
      (when (and file (uv.fs_stat file))
        (let [raw (assert (read-bytes file) (.. "Cannot read " file))
              newline (raw:find "\n" 1 true)
              (_ header) (pcall vim.json.decode (if newline (raw:sub 1 (- newline 1)) raw))]
          (when (and (= :table (type header)) (= :session header.type))
            (case (pcall core.real header.cwd)
              (where (true cwd) (= old-path cwd))
              (do
                (set header.cwd workspace.path)
                (core.write file (.. (vim.json.encode header) (if newline (raw:sub newline) ""))))))))))

  ;; An editor killed while it renamed the worktree did not save the new name, and another editor's rename
  ;; is not known here: take the path and branch that Git has for the task.
  (fn reattach [workspace]
    (let [root (core.checkout_of workspace)
          old-path workspace.path
          ;; (the main checkout, listed first, is never a task's worktree)
          entry (when (and root (uv.fs_stat root) (not workspace.renaming))
                  (: (: (vim.iter (core.worktrees root)) :skip 1) :find
                     #(and $.branch (tasks.owns_branch workspace $.branch) (uv.fs_stat $.path))))]
      (when (and entry (or (= old-path entry.path) (not (uv.fs_stat old-path))))
        (set workspace.path entry.path)
        (set workspace.branch entry.branch)
        (when (not= old-path entry.path)
          (set workspace.moved_from (if workspace.started (or workspace.moved_from old-path)))
          (try workspace #(move-session workspace old-path)))
        (core.save workspace))))

  ;; Name buf after the moved file target and bring it in step with that file.
  (fn follow-file [buf target]
    (core.rename_buffer buf target)
    (when (and (vim.api.nvim_buf_is_loaded buf) (uv.fs_stat target))
      ;; Rewriting identical content clears the "not edited" state so plain :w keeps working.
      ;; When the file changed on disk (the agent edited it) the unmodified buffer is stale:
      ;; reload it rather than overwrite the agent's work.
      (let [options (. vim.bo buf)
            lines (vim.api.nvim_buf_get_lines buf 0 -1 false)
            text (.. (table.concat lines "\n") (if options.eol "\n" ""))]
        (if (and (= text (read-bytes target)) (= :unix options.fileformat))
            (vim.cmd "silent noautocmd write!")
            options.modified
            ;; Edited while Git moved the worktree: keep the edits; the user saves them.
            (core.warn (.. "Kept unsaved changes in " target
                           "; :write! saves them over the moved file"))
            (vim.cmd "silent edit!")))))

  ;; Tabs and buffers follow the worktree from old-path to its new place.
  (fn follow-worktree [workspace old-path]
    (fn moved [path] (.. workspace.path (path:sub (+ 1 (length old-path)))))
    (each [_ tab (ipairs (tabs-of workspace))]
      (vim.api.nvim_win_call (vim.api.nvim_tabpage_get_win tab) #(tcd workspace.path)))
    ;; Each buffer on its own: one that cannot be written must not leave the others on the old path.
    (each [_ buf (ipairs (file-buffers old-path))]
      (let [target (moved (vim.api.nvim_buf_get_name buf))]
        (case (pcall vim.api.nvim_buf_call buf #(follow-file buf target))
          (false problem) (core.warn (.. "Cannot update the buffer of " target ": "
                                         (tostring problem))))))
    (forget-roots)
    (core.info (.. "Moved " (tasks.label workspace) "'s worktree to " workspace.path)))

  (fn move-worktree [root old-path path old-branch branch]
    (core.git root :branch :-m old-branch branch) ; also when only the path changes
    (when (not= path old-path)
      (case (pcall git-long root :worktree :move old-path path)
        (false err) (do
                      (core.run [:git :branch :-m branch old-branch] root true)
                      (error err 0)))))

  (fn rename-worktree [workspace busy?]
    (let [old-path workspace.path
          old-branch workspace.branch]
      (when (pcall core.validate workspace)
        (let [root (. (core.worktrees old-path) 1 :path)
              (path branch) (free-name root (vim.fs.dirname old-path) workspace workspace.common
                                       workspace)
              moves (not= path old-path)]
          (when (and (or moves (not= branch old-branch)) (not (busy?)))
            (move-worktree root old-path path old-branch branch)
            (set workspace.path (core.real path))
            (set workspace.branch branch)
            ;; Saved before the session moves: the worktree already moved, so the saved path must follow
            ;; even when updating the session file fails.
            (when moves
              (set workspace.moved_from (if workspace.started (or workspace.moved_from old-path))))
            (core.save workspace)
            (when moves
              (case (pcall move-session workspace old-path)
                (false err) (core.warn (.. "Moved " (tasks.label workspace)
                                           "'s worktree, but its agent session was not updated: "
                                           (tostring err))))
              (follow-worktree workspace old-path)))))))

  (var renaming false)

  ;; Whether the worktree is Taskbay's to rename and no longer carries the task's name. Only Taskbay's
  ;; own <repo>-worktrees/ entries; adopted worktrees elsewhere keep their place.
  (fn misnamed? [workspace]
    (let [parent (vim.fs.basename (vim.fs.dirname workspace.path))]
      (and (parent:find "%-worktrees$") (uv.fs_stat workspace.path)
           (not (owned-elsewhere? workspace))
           ;; Named after the task already: no Git needed. Every panel, tab switch and focus refreshes.
           (let [stem (tasks.stem workspace)]
             (not (and (= stem (vim.fs.basename workspace.path))
                       (= workspace.branch (tasks.branch workspace stem))))))))

  ;; A rename in progress (it yields on git) finishes before the worktree is used.
  (fn settle-rename [workspace]
    (assert (wait-until #(not workspace.renaming))
            (.. (tasks.label workspace) "'s worktree rename did not finish; try again")))

  ;; Keep the worktree directory and branch named after the task ("3-add-a-farewell-function"):
  ;; after a title change, and for worktrees made before names had titles. Waits while an agent
  ;; runs, another editor owns the task or a file under the worktree has unsaved changes.
  (fn rename [workspace]
    (let [old-path workspace.path
          busy? (fn []
                  (or workspace.busy workspace.deleted (core.live_job workspace)
                      (accumulate [found false _ buf (ipairs (file-buffers old-path)) &until found]
                        (modified? buf))))]
      (when (and (not renaming) (not (busy?)) (misnamed? workspace))
        ;; Set before any yielding Git call (validate, worktrees) so start/finish/delete wait for it.
        (set renaming true)
        (set workspace.renaming true)
        (let [(ok err) (pcall core.claimed workspace.id (tasks.label workspace) #(rename-worktree workspace busy?))]
          (set renaming false)
          (set workspace.renaming nil)
          (when (not ok)
            (core.warn (.. "Cannot rename " (tasks.label workspace) "'s worktree: " (tostring err))))))))

  ;; A delete removes the worktree meanwhile: refreshing it would only report noise.
  (fn gone? [workspace]
    (or workspace.deleted (and workspace.busy (= :delete workspace.busy.name))))

  ;; Record a refresh's changed-file count, or why there is none.
  (fn record-count [workspace ?count ?message]
    (if ?count
        (let [status (core.status workspace)
              files workspace.files
              git-error workspace.git_error]
          (set workspace.files ?count)
          (set workspace.git_error nil)
          (set workspace.refreshed_at (uv.hrtime))
          (when (or (not= files ?count) (not= nil git-error) (not= status (core.status workspace)))
            (core.changed)))
        (do
          (when (not= ?message workspace.git_error)
            (core.notify (.. "Cannot refresh " (tasks.label workspace) ": " ?message)))
          (set workspace.files nil)
          (set workspace.git_error ?message)
          (core.changed))))

  (fn count-changes [workspace]
    (set workspace.refreshing true)
    (set workspace.refresh_runs (+ 1 (or workspace.refresh_runs 0)))
    (let [run workspace.refresh_runs
          ;; Git cannot even spawn when the worktree vanished meanwhile; refreshing must still be cleared.
          (spawned count message) (pcall changed-count workspace.path)]
      (set workspace.refreshing false)
      (if (gone? workspace)
          (do
            ;; callers waiting on this run may go on
            (set workspace.refreshed_run run)
            (set workspace.refresh_again false))
          workspace.refresh_again
          (do
            (set workspace.refresh_again false)
            (core.refresh workspace))
          (do
            (set workspace.refreshed_run run)
            (if spawned
                (record-count workspace count message)
                (record-count workspace nil (core.clean count)))))))

  ;; A refresh requested while one runs (e.g. an agent settling) must not be dropped:
  ;; the running one may have read the worktree before the agent's last write.
  ;; The caller still waits for that rerun, so its counts are current when it returns.
  (fn await-rerun [workspace]
    (set workspace.refresh_again true)
    (let [wanted (+ 1 workspace.refresh_runs)]
      (wait-until #(or (<= wanted (or workspace.refreshed_run 0)) (not (uv.fs_stat workspace.path))))))

  (fn refresh [workspace]
    (when (not (or (gone? workspace) (uv.fs_stat workspace.path) (deleted-elsewhere? workspace)))
      (core.reattach workspace))
    (when (and (not (gone? workspace)) (uv.fs_stat workspace.path))
      (refresh-local workspace)
      (core.rename workspace)
      (settle-rename workspace) ; another refresh may be moving it; count the final path
      (when (uv.fs_stat workspace.path)
        (if workspace.refreshing
            (await-rerun workspace)
            (count-changes workspace)))
      nil))

  {: worktrees
   : base
   : unborn
   : prepare
   :git_common git-common
   : validate
   :delete_pending delete-pending
   : delete
   : files
   :follow_task follow-task
   : reattach
   : rename
   : refresh
   :changed_count changed-count
   :current_branch current-branch
   :settle_rename settle-rename})
