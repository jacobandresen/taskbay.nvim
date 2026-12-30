;; Finishing a task: conflict resolution, finish_check (on finish or on demand), local merge,
;; Pull Request creation/updates, and PR status syncing. Constructed by core with its private helpers.
(local tasks (require :taskbay.store))
(local uv vim.uv)

(fn [core deps]
  (local {: git-ok? : git-long : git-now : run-long : shell : changed-count : current-branch
          : close-tabs : assert-not-external : filled : records}
         deps)

  (fn directory-key [path]
    (let [dir (vim.fs.dirname path)]
      (.. (or (uv.fs_realpath dir) dir) "/" (vim.fs.basename path))))

  ;; Buffers of the main checkout show the files a merge changed: unmodified ones reload, edited ones
  ;; keep their edits, and ones whose file the merge removed say so.
  (fn reload-buffer [buf name]
    (if (not (uv.fs_lstat name))
        (core.warn (.. "The merge removed " name ", which is still open"))
        (. vim.bo buf :modified)
        (core.warn (.. "Kept unsaved changes in " name "; the merge changed it on disk"))
        (vim.api.nvim_buf_call buf #(vim.cmd "silent edit!"))))

  (fn reload-merged [root names]
    (let [merged (collect [name (names:gmatch "[^%z]+")]
                   (values (directory-key (.. root "/" name)) true))]
      (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
        (let [name (vim.api.nvim_buf_get_name buf)]
          (when (and (vim.api.nvim_buf_is_loaded buf) (= "" (. vim.bo buf :buftype))
                     (. merged (directory-key name)))
            (reload-buffer buf name))))))

  ;; Reload the buffers of root's files that differ from the commit before (in the commit to, else on
  ;; disk). The merge is in: a buffer that cannot reload must not fail the finish.
  (fn reload-since [root before ?to]
    (case (pcall #(reload-merged root (core.git root :diff :--name-only :--no-renames :-z before
                                                (or ?to "--"))))
      (false problem) (core.warn (.. "Cannot reload merged files: " (tostring problem)))))

  ;; Files of an unfinished merge in the worktree that are not marked resolved (git add).
  (fn unmerged [workspace]
    (records (core.git workspace.path :diff :--name-only :--diff-filter=U :-z)))

  (fn head-commit [path] (vim.trim (core.git path :rev-parse :HEAD)))

  ;; Hand the task back to its agent: a running one gets the note, a stopped one resumes with it.
  (fn ask-agent [workspace note]
    (if (core.live_job workspace)
        (do
          (assert (core.paste workspace note true)
                  "The agent is busy with a question; answer it in its terminal first")
          (core.show workspace))
        (core.start workspace note)))

  (fn undo-merge [workspace]
    (let [before (head-commit workspace.path)
          changed (core.git workspace.path :diff :--name-only :--no-renames :-z before "--")]
      (git-long workspace.path :merge :--abort)
      (reload-merged workspace.path changed)
      (core.info (.. "Undid the merge in " (tasks.label workspace) "'s worktree"))))

  ;; The destination was merged into the worktree and conflicts there: the main checkout is untouched.
  (fn resolve-conflicts [workspace files]
    (let [names (.. "- " (table.concat (vim.tbl_map core.clean files) "\n- "))
          ask "Ask the agent to resolve them"
          undo "Undo the merge in the worktree"
          choice (core.choose ["Resolve them myself" ask undo]
                              (.. (tasks.label workspace)
                                  " has merge conflicts\n\nIn its worktree (your checkout is unchanged):\n"
                                  names "\nOnce they are resolved and marked with git add, finish again."))]
      (if (= ask choice)
          (ask-agent workspace
                     (.. "Finishing this task merged its destination branch into this worktree, with conflicts in:\n"
                         names
                         "\n\nResolve every conflict, keeping the intent of both sides, and mark each file with git add. "
                         "Run the relevant tests and report the result. Do not commit or abort the merge."))
          (= undo choice) (undo-merge workspace)
          choice (do
                   (core.open workspace)
                   (vim.fn.setqflist (vim.tbl_map #{:filename (.. workspace.path "/" $)
                                                    :lnum 1
                                                    :text "Merge conflict"}
                                                  files))
                   (core.with_path :edit (.. workspace.path "/" (. files 1)))))
      (core.changed)))

  ;; Merge the destination's commit into the task branch, in its worktree, so conflicts never reach the
  ;; main checkout and the check sees what will land. Returns the conflicting files.
  (fn merge-destination [workspace primary commit]
    (let [path workspace.path]
      (if (git-ok? path :merge-base :--is-ancestor commit :HEAD) []
          (let [before (head-commit path)
                message (.. "Merge " primary.branch " into " workspace.branch)
                ;; rerere.autoUpdate would mark conflicts resolved, unseen, and still stop the merge
                (code output) (run-long [:git :merge :--ff :--no-rerere-autoupdate :-m message commit] path)
                files (if (= 0 code) [] (unmerged workspace))]
            (when (and (not= 0 code) (= 0 (length files)))
              ;; nothing to resolve: a hook refused it, say
              (core.run [:git :merge :--abort] path true)
              (error (: "Cannot merge %s into %s: %s" :format primary.branch workspace.branch output) 0))
            (reload-since path before)
            files))))

  (fn check-fix-prompt [reason command output]
    (: (.. "The check that runs before this task is finished failed (%s): %s\n\n%s\n\n"
           "Fix the cause in this worktree, run the check again and report the result. Do not commit.")
       :format reason command output))

  ;; settings.finish_check in the worktree; true when the task may land.
  (fn passes-check? [workspace]
    (case (. (core.settings) :finish_check)
      command (do
                (core.info (.. "Checking " (tasks.label workspace) ": " command))
                (case (shell command workspace)
                  (reason output)
                  (let [ask "Ask the agent to fix it"
                        anyway "Finish anyway"
                        choice (core.choose [:Cancel ask anyway]
                                            (: "The check failed for %s (%s)\n\n%s\n%s" :format
                                               (tasks.label workspace) reason command output))]
                    (when (= ask choice)
                      (ask-agent workspace (check-fix-prompt reason command output)))
                    (= anyway choice))
                  ;; What lands is what was checked: a formatter's changes are reviewed and committed first.
                  _ (assert (git-ok? workspace.path :diff :--quiet :--no-ext-diff :--ignore-submodules=dirty :HEAD)
                            "The check changed files of the task; review them and finish again")))
      _ true))

  ;; Run settings.finish_check on demand without finishing.
  (fn check [workspace]
    (assert (= :local workspace.source) "Only local tasks can be checked this way")
    (assert-not-external workspace :check)
    (core.validate workspace)
    (case (. (core.settings) :finish_check)
      command (do
                (core.info (.. "Checking " (tasks.label workspace) ": " command))
                (case (shell command workspace)
                  (reason output)
                  (let [ask "Ask the agent to fix it"
                        choice (core.choose [:Cancel ask]
                                            (: "The check failed for %s (%s)\n\n%s\n%s" :format
                                               (tasks.label workspace) reason command output))]
                    (when (= ask choice)
                      (ask-agent workspace (check-fix-prompt reason command output))))
                  _ (core.info (.. (tasks.label workspace) " passed: " command))))
      _ (core.warn "No finish_check is configured")))

  (fn count-or-fail [path]
    (let [(count problem) (changed-count path)]
      (assert count (.. "Cannot inspect worktree status: " (tostring problem)))
      count))

  ;; Stop a running agent and commit any uncommitted worktree changes before finishing.
  (fn commit-worktree [workspace ?job ?message]
    (when ?job (core.stop_wait workspace ?job " before finishing"))
    ;; git add -A would mark conflicts as resolved and commit their markers.
    (assert (= 0 (length (unmerged workspace)))
            "The worktree has unresolved merge conflicts; finish again to handle them")
    ;; Count again: files can change while the dialog is open or before the agent has stopped.
    (let [count (count-or-fail workspace.path)
          ;; A merge resolved to the task's own side changes no file but still needs its commit.
          merging (git-ok? workspace.path :rev-parse :--verify :--quiet :MERGE_HEAD)]
      (when (or (< 0 count) merging)
        (git-long workspace.path :add :-A)
        (git-long workspace.path :commit :-m (or ?message (tasks.label workspace)))
        (set workspace.files 0))))

  ;; The primary checkout must still be on the branch the user confirmed. Returns its commit.
  (fn destination [primary what]
    (let [branch (current-branch primary.path)]
      (assert (= primary.branch branch)
              (.. what " branch changed; expected " primary.branch ", found "
                  (if (= "" branch) "detached HEAD" branch) ". Review and finish again"))
      (head-commit primary.path)))

  ;; Whether merging the task may fast-forward. Once the destination was merged into the task branch
  ;; (now or in an earlier finish), a fast-forward would make the task's commits the destination's
  ;; first-parent history: merge with a commit then.
  (fn fast-forward? [workspace primary before]
    (let [commits (core.git primary.path :rev-list :--first-parent :--parents :--end-of-options
                            (.. before ".." workspace.branch) "--")
          oldest (: (vim.trim commits) :match "[^\n]*$")]
      (= before (. (vim.split oldest " ") 2))))

  ;; Merge workspace.branch, which already holds the destination's commit before, into the primary
  ;; checkout's current branch.
  (fn land [workspace primary before]
    (assert (= before (destination primary "Merge destination"))
            (.. primary.branch " got new commits while finishing; finish again to include them"))
    ;; Git itself refuses a merge that would overwrite uncommitted changes in the primary checkout.
    (let [how (if (fast-forward? workspace primary before) :--ff :--no-ff)]
      (case (pcall git-long primary.path :merge how :--no-edit "--" workspace.branch)
        (false err) (error (.. "Merge failed: " (tostring err) "\nResolve in " primary.path
                               " or back out with: git merge --abort")
                           0))))

  (fn unblocked-note [workspace]
    (let [plan (require :taskbay.plan)
          ready (plan.unblocked workspace)]
      (if (< 0 (length ready)) (.. "; now ready: " (plan.numbers ready)) "")))

  ;; Land the task and mark it finished. Two merges at once would leave the checkout half-merged.
  (fn finish-local [workspace primary primary-label before]
    (core.claimed (.. :merge- (vim.fn.sha256 workspace.common)) primary-label
                  #(land workspace primary before))
    (reload-since primary.path before :HEAD)
    (let [verb (if workspace.finished " merged again" " finished")]
      (set workspace.finished true)
      (core.save workspace)
      (close-tabs workspace)
      (core.changed)
      (core.info (.. (tasks.label workspace) verb ": " workspace.branch " -> " primary.branch " in "
                     primary-label (unblocked-note workspace)))))

  (fn tracked-remote [path branch]
    (filled (git-now path :config :--get (.. :branch. branch :.remote))))

  ;; The Git remote name to push workspace.branch to (branch tracking, primary tracking, origin, or sole remote).
  (fn push-remote [workspace primary]
    (or (tracked-remote workspace.path workspace.branch)
        (tracked-remote primary.path primary.branch)
        ;; (pr-target found one)
        (let [names (vim.split (git-now primary.path :remote) "\n")]
          (if (vim.tbl_contains names :origin) :origin (. names 1)))))

  (fn open-pr [workspace remote repo]
    (or (case (pcall #(remote.pr_status repo workspace.pr.number))
          (where (true status) (= :open status.state)) status)
        (and remote.find_pr (remote.find_pr repo workspace.branch))))

  ;; body with the line that closes the issue the task was imported from. Origins are
  ;; "<host>/<owner>/<repo>#<number>" (tasks.identity). GitHub closes "#N" in the PR's own
  ;; repository and "owner/repo#N" elsewhere on the same host; an issue on another host cannot be linked.
  (fn closing-body [workspace repo body]
    (let [origin (case (pcall tasks.get_meta workspace)
                   (true meta) (core.text meta.origin))
          (host issue-repo number) (: (or origin "") :match "^([^/]+)/([%w._-]+/[%w._-]+)#(%d+)$")]
      (if (not= host repo.host) body
          (let [ref (.. (if (= issue-repo repo.repo) "" issue-repo) "#" number)
                closes (vim.regex (.. "\\v\\c<(close[sd]?|fix(e[sd])?|resolve[sd]?):? +\\V" ref "\\v\\d@!"))]
            (if (closes:match_str body) body
                (.. body (if (= "" body) "" "\n\n") "Closes " ref))))))

  (fn create-pr [workspace primary remote repo ?draft]
    (let [task (case (pcall tasks.get workspace) (true task) task _ {})]
      (remote.create_pr repo
                        {:head workspace.branch
                         :base primary.branch
                         :title (or task.title (tasks.label workspace))
                         :body (closing-body workspace repo (or task.body ""))
                         :draft ?draft})))

  ;; Push workspace.branch and open (or update) a Pull Request on GitHub for review and merge.
  (fn finish-pr [workspace primary remote repo ?draft]
    (destination primary "PR base")
    (let [existing (open-pr workspace remote repo)]
      (when (not existing)
        (let [ahead (core.git workspace.path :rev-list :--count :--end-of-options
                              (.. primary.branch ".." workspace.branch) "--")]
          (assert (< 0 (or (tonumber (vim.trim ahead)) 0))
                  (.. "No commits on " workspace.branch " ahead of " primary.branch
                      "; nothing to open a PR for"))))
      (let [remote-name (push-remote workspace primary)
            head (or (and existing (filled existing.head)) workspace.branch)
            push-ref (if (= head workspace.branch) head (.. workspace.branch ":" head))]
        (case (pcall git-long workspace.path :push :-u "--" remote-name push-ref)
          (false err) (error (: "Push failed for %s (%s): %s\nPull or rebase in %s, then finish again"
                                :format workspace.branch remote-name (tostring err) workspace.path)
                             0)))
      (let [pr (or existing (create-pr workspace primary remote repo ?draft))]
        (set workspace.pr {:number pr.number :url pr.url :state (or pr.state :open)})
        (set workspace.finished nil)
        (core.save workspace)
        (close-tabs workspace)
        (core.changed)
        (core.info (: "%s PR #%d for %s: %s" :format (if existing :Updated ?draft "Opened draft" :Opened)
                      pr.number (tasks.label workspace) (or pr.url ""))))))

  ;; The tracker and its repository for a pull request, when settings and checkout allow one.
  (fn pr-target [settings primary]
    (when (not= :local settings.finish_mode)
      (let [remote (core.remote)
            (ok repo) (when (and settings.remote_enabled remote.create_pr
                                 (filled (git-now primary.path :remote)))
                        (pcall remote.repository primary.path))]
        (when (= :pr settings.finish_mode)
          (assert settings.remote_enabled "GitHub integration is disabled; enable it before finishing via PR")
          (assert ok "No GitHub repository available to open a PR"))
        (when ok (values remote repo)))))

  (fn finish-message [workspace primary primary-label running count settings ?repo ?commit-msg]
    (.. "Finish " (tasks.label workspace) "\n\n"
        (if running "The agent is stopped first; worktree changes are kept.\n" "")
        "Worktree: "
        (if (= 0 count) :clean
            (: "%d changed %s will be committed" :format count (if (= 1 count) :file :files)))
        "\n"
        (if ?commit-msg (.. "Commit message: " ?commit-msg "\n") "")
        (if (not= :pr settings.finish_mode)
            (.. "Merges " workspace.branch " into " primary.branch " (at " primary-label ")\n")
            "")
        (if ?repo
            (.. "PR target: " ?repo.repo " (" workspace.branch " -> " primary.branch ")\n")
            "")
        (if settings.finish_check (.. "Check: " settings.finish_check "\n") "")
        (if workspace.finished "Already finished before; the merge is repeated." "")))

  ;; Finish a task: stop the agent if it is still running, commit whatever the agent left
  ;; in its worktree, run the check, and either merge locally or push and open a GitHub PR for review.
  ;; A human decision from the panel (m); agents never merge.
  (fn finish [workspace]
    (assert (= :local workspace.source) "Only local tasks are finished this way")
    (assert-not-external workspace :finish)
    (core.validate workspace)
    (let [job (core.live_job workspace)
          ;; The primary checkout is the main worktree (listed first), never another task's worktree.
          primary (. (core.worktrees workspace.path) 1)
          _ (assert (not= primary.path workspace.path)
                    "The task runs in the main checkout; finish it there by hand")
          _ (assert primary.branch "No checked-out branch in the primary worktree to merge into")
          count (count-or-fail workspace.path)
          conflicts (unmerged workspace)]
      (if (< 0 (length conflicts))
          (resolve-conflicts workspace conflicts)
          (let [settings (core.settings)
                (remote repo) (pr-target settings primary)
                primary-label (core.tilde primary.path)
                merge (if job "Stop the agent, commit and merge" "Commit and merge")
                open-pr (if job "Stop the agent, commit, push and open PR" "Commit, push and open PR")
                draft-pr (if job "Stop the agent, commit, push and open draft PR"
                             "Commit, push and open draft PR")
                edit-msg "Edit commit message"
                choices [:Cancel]]
            (when (not= :pr settings.finish_mode) (table.insert choices merge))
            (when repo
              (table.insert choices open-pr)
              (when (not workspace.pr) (table.insert choices draft-pr)))
            (when (< 0 count) (table.insert choices edit-msg))
            (var commit-msg nil)
            (var chosen nil)
            (while (do
                     (set chosen (core.choose choices
                                              (finish-message workspace primary primary-label job
                                                              count settings repo commit-msg)))
                     (= edit-msg chosen))
              (let [edited (core.input "Commit message: " (or commit-msg (tasks.label workspace)))]
                (when (and edited (not= "" (vim.trim edited)))
                  (set commit-msg (vim.trim edited)))))
            (if (= merge chosen)
                (do
                  (commit-worktree workspace job commit-msg)
                  (let [before (destination primary "Merge destination")
                        conflicts (merge-destination workspace primary before)]
                    (if (< 0 (length conflicts)) (resolve-conflicts workspace conflicts)
                        (passes-check? workspace)
                        (finish-local workspace primary primary-label before))))
                (or (= open-pr chosen) (= draft-pr chosen))
                (do
                  (commit-worktree workspace job commit-msg)
                  (when (passes-check? workspace)
                    (finish-pr workspace primary remote repo (= draft-pr chosen)))))))
      nil))

  ;; Poll open Pull Requests for workspaces in repo and mark merged ones finished.
  (fn sync-prs [repo]
    (let [remote (core.remote)
          counts {:merged 0 :closed 0}]
      (fn sync [workspace known-pr]
        (case (pcall remote.pr_status repo known-pr.number)
          ;; (unless the task got another one, or was deleted, meanwhile)
          (where (true pr) pr (= known-pr workspace.pr) (or (= :merged pr.state) (= :closed pr.state)))
          (do
            (set workspace.pr {:number pr.number :url (or pr.url known-pr.url) :state pr.state})
            (when (= :merged pr.state) (set workspace.finished true))
            (core.save workspace)
            (when (= :merged pr.state) (close-tabs workspace))
            (tset counts pr.state (+ 1 (. counts pr.state))))
          (where (true pr) pr (= known-pr workspace.pr) (= :open pr.state) (not= pr.checks known-pr.checks))
          (do
            (set workspace.pr {:number pr.number :url (or pr.url known-pr.url) :state :open :checks pr.checks})
            (core.save workspace))))
      (when remote.pr_status
        ;; a list: tasks may be started while this waits
        (each [_ workspace (ipairs (vim.tbl_values core.workspaces))]
          (let [(ok in-repo) (pcall core.inside (or workspace.task_root workspace.path) repo.root)
                pr workspace.pr]
            (when (and ok in-repo pr (= :open pr.state))
              (sync workspace pr)))))
      counts))

  {: finish : check :sync_prs sync-prs})
