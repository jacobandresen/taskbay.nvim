;; Task agent lifecycle: status snapshots, prompts, starting, stopping, restarting, continuing,
;; quitting, and status reporting. Constructed by core with its private helpers.
(local tasks (require :taskbay.store))
(local uv vim.uv)

(local activities [:starting :idle :working :waiting :exited])

(fn [core deps]
  (local {: token : random-id : filled : shell : directory : owner-path : owner-of : runs?
          : session-name : session-fields : merge-disk : close-tabs : wipe-buffers : close-watcher
          : try : wait-until : settle-rename}
         deps)

  ;; Whether data is a new, well-formed status snapshot of the workspace's current run.
  (fn status-valid? [workspace job data]
    (and (= job (. core.jobs workspace.id)) (not job.exited)
         (= :table (type data)) (= 1 data.version) (= job.run data.run)
         (= :number (type data.sequence)) (< (or job.sequence 0) data.sequence)
         ;; An infinite or fractional sequence would make every later snapshot look old.
         (= 0 (% data.sequence 1)) (< data.sequence (^ 2 53))
         (vim.tbl_contains activities data.activity)
         (= :string (type data.cwd))
         ;; Only "starting" (pi asking whether to trust the worktree, before any session) comes
         ;; without a session.
         (= (type data.session) (if (= :starting data.activity) :nil :string))))

  ;; In the worktree (also through a symlink): the reported session is the task's. Elsewhere (pi's
  ;; /resume opened another directory's session) only the activity counts; the task keeps its session.
  (fn own-session? [workspace job data]
    (let [(_ cwd) (pcall core.real data.cwd)
          own (= workspace.path cwd)]
      (when (and (not own) (not job.foreign_session))
        (core.warn (.. (tasks.label workspace)
                       "'s agent switched to a session outside its worktree; resuming the task "
                       "returns to the task's own conversation")))
      (set job.foreign_session (if own nil true))
      own))

  (fn record-session [workspace job data]
    (let [session-file (core.text data.session_file)]
      (set job.session_seen true)
      (when (or (not= workspace.session data.session) (not= workspace.session_file session-file))
        (set workspace.session data.session)
        (set workspace.session_file session-file)
        (try workspace core.save))))

  (fn accept-status [workspace job data]
    (if (not (status-valid? workspace job data)) false
        (let [own (own-session? workspace job data)
              settled (and (not= :idle job.activity) (= :idle data.activity))
              needs-input (and (not= :waiting job.activity) (= :waiting data.activity)
                               (not= workspace (core.current)))
              outcome (core.text data.outcome)]
          (set job.sequence data.sequence)
          ;; A stop in progress stays "stopping" until the agent exits.
          (set job.activity (if job.stop_requested :stopping data.activity))
          (set job.outcome outcome)
          ;; Snapshots can coalesce; a settle outcome also proves a turn ran.
          (when (or (= :working data.activity) (and outcome (not= :unknown outcome)))
            (set job.worked true))
          (when settled (set job.settled_at (uv.hrtime)))
          (set job.model (if (= :string (type data.model)) (core.clean data.model)))
          (when (and own data.session) (record-session workspace job data))
          (core.changed)
          (when (= :table (type data.last_edit))
            ((. (require :taskbay.live) :on_edit) workspace data.last_edit.path data.last_edit.seq
                                                  data.last_edit.paths data.last_edit.feature))
          (when needs-input (core.warn (.. (tasks.label workspace) " is waiting for your input")))
          (when settled (core.task #(core.refresh workspace)))
          true)))

  ;; Identifies the task text an agent was given, to notice later edits.
  (fn task-hash [task]
    (vim.fn.sha256 (.. task.title "\0" task.body)))

  (fn unchecked-section [task]
    (let [items (tasks.unchecked task 3)]
      (if (< 0 (length items))
          (.. "\n\nNext unchecked actions:\n" (table.concat items "\n"))
          "")))

  (fn update-summary [workspace task]
    (if (<= (vim.fn.strchars task.body) 1500) task.body
        ;; whole characters: the paste must stay valid UTF-8
        (.. (vim.fn.strcharpart task.body 0 1500)
            "\n\n... (truncated; read " (tasks.file workspace) " if needed)"
            (unchecked-section task))))

  (fn send-update [workspace task]
    (let [text (.. "The task description was updated. Updated task:\n\n# " task.title "\n\n"
                   (update-summary workspace task)
                   "\n\nContinue with the updated task in this worktree; keep work that still applies.")]
      ;; Unsent, the old hash stays so the next resume sends the update again.
      (when (core.paste workspace text true)
        (set workspace.task_sha (core.task_hash task))
        (core.save workspace)
        (core.info (.. "Sent the updated task to " (tasks.label workspace))))))

  (fn live []
    (length (vim.tbl_filter #(not $.exited) (vim.tbl_values core.jobs))))

  ;; The agent shows a question in its terminal: pi starting (it may be asking whether to trust the
  ;; worktree) or waiting on a prompt. Text pasted then could answer it (its newlines act as Enter).
  (fn prompting [?job]
    (and (not= nil ?job) (not ?job.exited)
         (or (= :starting ?job.activity) (= :waiting ?job.activity))))

  ;; Bracketed paste of text into a task's agent; a truthy submit adds Enter after a
  ;; short delay so the agent receives the paste first.
  ;; Returns whether the text was sent. The channel closes before on_exit marks the job exited.
  (fn paste [workspace text ?submit]
    (let [job (core.live_job workspace)
          send #(pcall vim.api.nvim_chan_send job.channel $)]
      (if (or (not job) (core.prompting job)
              (not (send ((. (require :taskbay.terminal) :bracketed) text))))
          false
          (do
            (when ?submit
              ;; A question that came up meanwhile is the user's to answer.
              (vim.defer_fn #(when (not (core.prompting job)) (send "\r")) 150))
            true))))

  (fn task-prompt [workspace issue agent]
    (let [body (or issue.body "")
          resumed (< 0 (or workspace.restarts 0))
          multi-step (or resumed (< 1 (length (tasks.unchecked issue 2))))
          parts [(: "# %s: %s" :format (tasks.label workspace) workspace.title)]
          add #(table.insert parts $)]
      (assert (<= (length body) 100000) "Task body is too large; provide bounded task context manually")
      (case (filled workspace.url) url (add url))
      (when (not= "" body) (add body))
      (add (.. "## Workspace\n- Worktree (repo root): " workspace.path
               "\n- Branch: " workspace.branch
               "\n- Create and edit files only inside this worktree; resolve relative paths from it."))
      (when (= :local workspace.source)
        (add (.. "## Checklist\n- Task file (in main checkout): " (tasks.file workspace)
                 "\n- Edit ONLY its Actions (`- [ ]`) lines: check off finished items and add discovered actions; change nothing else in the main checkout.")))
      (case ((. (require :taskbay.plan) :context) workspace) text (add text))
      (when resumed
        (add (.. "## Resuming\n- A previous run stopped in this worktree."
                 "\n- Run `git status -s` and `git diff --stat` first (inspect diffs only for files you need)."
                 "\n- Keep completed work, state what remains, and continue without redoing finished steps.")))
      (add (.. "## Rules\n- Complete `- [ ]` items one by one (if none exist, implement the requested changes directly)."
               (if multi-step "\n- Focus on one `- [ ]` item per turn; run /compact if context grows large." "")
               (if ((. (require :taskbay.live) :active) workspace)
                   "\n- Live sync is active: keep the worktree compiling at each step (write implementation files before tests; use atomic_edit only when an existing signature changes across files)."
                   "")
               "\n- Stay within this task's scope; do not start background processes."
               "\n- Run relevant tests with a timeout and report actual results."
               "\n- Leave changes for human review: do not commit, merge, push, close issues, install dependencies, or remove worktrees."
               (if agent.delegation (.. "\n- " agent.delegation) "")))
      (.. (table.concat parts "\n\n") "\n")))

  ;; Calls read when the status file changes, polling it: the system's inotify limits can be used up.
  (fn poll-status [job status-file read]
    (case (uv.new_timer)
      timer (do
              (set job.watcher timer)
              (var seen nil)
              (timer:start 250 500
                           (vim.schedule_wrap (fn []
                                                (let [stat (and (not job.exited)
                                                                (uv.fs_stat status-file))
                                                      key (and stat (.. stat.ino "." stat.mtime.sec "."
                                                                        stat.mtime.nsec))]
                                                  (when (and key (not= key seen))
                                                    (set seen key)
                                                    (read))))))
              true)
      (_ err) (values nil err)))

  (fn watch-status [workspace job status-file]
    (fn read []
      (case (pcall core.read_json status-file)
        (true ?data) (core.accept_status workspace job ?data)
        _ (core.notify (.. "Cannot read agent status: " status-file))))
    (fn on-event [err filename]
      (if err (core.notify (.. "Agent status watcher: " err))
          (and (= filename (.. job.run :.json)) (not job.exited)) (read)))
    (let [(watcher watcher-error) (uv.new_fs_event)]
      (if (and watcher (watcher:start (directory workspace) {} (vim.schedule_wrap on-event)))
          (do
            (set job.watcher watcher)
            true)
          (do
            (when watcher (watcher:close))
            ;; No file watcher: poll the status file instead.
            (case (poll-status job status-file read)
              true true
              (_ timer-error) (values nil (tostring (or watcher-error timer-error))))))))

  ;; A new run (resume or restart) takes over the windows of the previous run's terminal.
  (fn adopt-terminal-windows [previous job]
    (when (and previous (not= previous job) (vim.api.nvim_buf_is_valid previous.buf))
      (each [_ win (ipairs (vim.fn.win_findbuf previous.buf))]
        (vim.api.nvim_win_set_buf win job.buf))
      (vim.api.nvim_buf_delete previous.buf {:force true})))

  ;; A new worktree lacks what Git ignores (dependencies, .env): settings.worktree_setup provides it.
  ;; One that failed stays pending, so the next start runs it again.
  (fn setup-worktree [workspace]
    (let [command (. (core.settings) :worktree_setup)]
      (when command
        (core.info (.. "Setting up " (tasks.label workspace) "'s worktree: " command))
        (case (shell command workspace)
          (reason output)
          (error (: "Worktree setup failed (%s): %s\n%s\nNo agent started; p in %s runs it again"
                    :format reason command output (core.key :panel))
                 0)))
      (set workspace.setup_pending nil)
      (core.save workspace)))

  ;; Another editor's live agent owns the workspace: its owner.json names a live process with
  ;; another token.
  (fn owned-elsewhere? [workspace]
    (let [path (owner-path workspace)
          owner (owner-of path)]
      (and (not= nil owner) (not= token owner.token)
           (or (runs? path owner.pid) (runs? path owner.job_pid)))))

  ;; Points the workspace at a new conversation, which starts from the task.
  (fn new-conversation [workspace]
    (set workspace.restarts (+ 1 (or workspace.restarts 0)))
    (set workspace.session (.. (session-name workspace) :-r workspace.restarts))
    (set workspace.session_file nil)
    (set workspace.started nil)
    ;; it never knew the old path
    (set workspace.moved_from nil))

  (fn check-session [workspace agent]
    (when (and workspace.session_file (not (uv.fs_stat workspace.session_file)))
      (assert (not (owned-elsewhere? workspace))
              (.. "Another Neovim runs " (tasks.label workspace) "'s agent; resume it there"))
      ;; pi writes the session file with the first message: stopped (or failed) before that, there is no
      ;; conversation to resume and none to lose. A new one starts from the task, told to check the worktree.
      (core.info (.. (tasks.label workspace)
                     " has no saved conversation (pi saves it with the first message); "
                     "starting a new one from the task"))
      (new-conversation workspace)
      (core.save workspace))
    (if workspace.session_file
        (assert (agent.session_matches workspace.session_file workspace)
                "Saved agent session identity or working directory does not match")
        workspace.started
        (error (.. "The previous agent run did not report a saved session. Inspect its terminal; "
                   "no new conversation was started. R in " (core.key :panel) " starts one.")
               0)))

  ;; The task as it reads now, when it changed since the agent of a started local task got it.
  (fn changed-task [workspace]
    (when (and workspace.started workspace.task_sha) ; local tasks have a hash
      ;; The agent edits the task file (its checklist): one it left malformed must not block resuming.
      (case (pcall tasks.get workspace)
        (true task) (when (not= workspace.task_sha (core.task_hash task)) task)
        (_ err) (do
                  (core.warn (.. (tasks.label workspace)
                                 "'s task file cannot be read, so no task update is sent: "
                                 (core.plain_error err)))
                  nil))))

  (fn at-limit? [] (<= (. (core.settings) :max_agents) (core.live)))

  ;; Remove the status and prompt files of earlier runs.
  (fn remove-spent-files [workspace run]
    (let [dir (directory workspace)]
      (each [name (vim.fs.dir dir)]
        ;; (with the temporary snapshots an agent killed mid-write leaves behind)
        (when (and (or (name:match "^%x+%.json$") (name:match "^%x+%.json%.%d+%.tmp$")
                       (name:match "^%x+%-task%.md$"))
                   (not (vim.startswith name run)))
          (uv.fs_unlink (.. dir "/" name))))))

  ;; Take the workspace's lock for run; false when the start was called off meanwhile.
  (fn claim-run [workspace run]
    (assert (not (at-limit?)) "Agent limit reached while preparing; workspace kept for later")
    (assert (not core.quitting) "Taskbay is quitting; no agent starts")
    (core.lock workspace run)
    ;; A stop wins while the start waits: on Git, or for the lock to recover an abandoned owner.
    (if (or workspace.stop_pending core.quitting)
        (do
          (core.unlock workspace)
          false)
        (do
          (when (at-limit?)
            (core.unlock workspace)
            (error "Agent limit reached during ownership recovery; workspace kept for later" 0))
          ;; Owned now: earlier runs' files are spent.
          (remove-spent-files workspace run)
          true)))

  (fn agent-exited [workspace job status-file prompted code]
    ;; A last snapshot may not have been read yet (events coalesce, polling lags).
    (case (pcall core.read_json status-file)
      (true data) (core.accept_status workspace job data))
    (set job.exited true)
    (set job.activity (if (or job.stop_requested (= 0 code)) :stopped :error))
    (close-watcher job)
    (when (= job (. core.jobs workspace.id))
      ;; A new conversation whose agent never reported a session (it may have stopped at pi's
      ;; trust question) got no prompt: p sends it again.
      (when (and prompted (not job.session_seen))
        (set workspace.started nil)
        (try workspace core.save))
      (try workspace core.unlock)
      (core.changed)
      (core.task #(core.refresh workspace))
      (when (and (not job.stop_requested) (not= 0 code))
        (core.notify (.. (tasks.label workspace) " exited with code " code "; its terminal shows why")))))

  ;; Start argv in a terminal in the worktree and make it the workspace's job.
  (fn launch [workspace agent spec run argv previous]
    (let [job {: run :activity :starting : argv}
          buf (core.agent_buffer #(not job.exited))
          status-file (.. (directory workspace) "/" run :.json)]
      (fn fail [message]
        (close-watcher job)
        (set job.exited true)
        (set job.activity :error)
        (wipe-buffers [buf])
        ;; The previous run's terminal stays the task's: the next start takes over its windows.
        (when (and previous (not= previous job) (vim.api.nvim_buf_is_valid previous.buf))
          (set job.buf previous.buf))
        (core.unlock workspace)
        (error message 0))
      (set job.buf buf)
      (tset core.jobs workspace.id job)
      (let [(watching watch-error) (watch-status workspace job status-file)]
        (when (not watching)
          (fail (.. "Cannot watch the agent lifecycle: " (tostring watch-error)))))
      (let [on-exit (fn [_ code]
                      (vim.schedule #(agent-exited workspace job status-file spec.prompt_file code)))
            open-terminal (fn []
                            (set job.channel
                                 (vim.fn.jobstart argv
                                                  {:term true
                                                   :cwd workspace.path
                                                   :env (agent.env status-file run)
                                                   :on_exit on-exit})))
            (started start-error) (pcall vim.api.nvim_buf_call buf #(core.outside_git open-terminal))]
        (when (or (not started) (<= job.channel 0))
          (fail (or start-error (.. "Could not start " agent.title)))))
      (adopt-terminal-windows previous job)
      (let [job-pid (case (pcall vim.fn.jobpid job.channel) (true pid) pid)
            owner (vim.json.encode {: token : run :pid (vim.fn.getpid) :job_pid job-pid})]
        (try workspace #(core.write (owner-path workspace) owner)))
      job))

  (fn warn-without-status [workspace job]
    (when (and (= job (core.live_job workspace)) (not job.sequence))
      (set job.activity :unknown)
      (core.notify (.. "Agent lifecycle reporting is unavailable for " (tasks.label workspace)
                       "; inspect its terminal"))
      (core.changed)))

  ;; Resumed after the task file changed or the worktree moved, or with a note from finishing: tell
  ;; the conversation once the agent reports it is ready.
  (fn brief-when-ready [workspace job ?moved ?note ?update]
    (fn brief []
      (when (and ?moved
                 (core.paste workspace
                             (.. "This task's worktree moved from " ?moved " to " workspace.path
                                 " (branch " workspace.branch
                                 "). Use paths under the new worktree from now on.")
                             (not (or ?update ?note))))
        (set workspace.moved_from nil)
        (core.save workspace))
      (when ?note (core.paste workspace ?note (not ?update)))
      (when ?update (send-update workspace ?update)))
    (let [deadline (+ (uv.now) 300000)] ; the user may first answer pi's trust question
      (fn ready []
        (if (not= job (core.live_job workspace)) nil
            ;; Not while pi shows a question (whether to trust the worktree, a prompt): Enter would answer it.
            (and job.sequence (not (core.prompting job))) (brief)
            (< (uv.now) deadline) (vim.defer_fn ready 100)))
      (when (or ?moved ?note ?update) (ready))))

  (fn start-agent [workspace ?note]
    (merge-disk workspace) ; another editor may have run it
    (assert (not (at-limit?))
            (.. "Agent limit reached; stop a task from " (core.key :panel) " before starting another"))
    (let [agent (core.agent)]
      (agent.check)
      (when workspace.setup_pending (setup-worktree workspace))
      (check-session workspace agent)
      (let [fresh (not workspace.started)
            issue (when fresh (tasks.get workspace))
            update (changed-task workspace)]
        (when (and fresh (= :local workspace.source))
          (set workspace.title (core.clean issue.title))
          (set workspace.task_sha (core.task_hash issue)))
        (let [run (random-id 24)
              spec {:session workspace.session
                    :session_file workspace.session_file
                    :cwd workspace.path
                    :name (tasks.label workspace)}]
          (when fresh
            (set spec.prompt_file (.. (directory workspace) "/" run :-task.md))
            (core.write spec.prompt_file (task-prompt workspace issue agent)))
          (let [argv (agent.command spec)
                previous (. core.jobs workspace.id)]
            (when (claim-run workspace run)
              ((. (require :taskbay.live) :reset_run) workspace)
              (let [job (launch workspace agent spec run argv previous)]
                (set workspace.started true)
                (try workspace core.save)
                (vim.defer_fn #(warn-without-status workspace job) 5000)
                (if (or (not agent.show_on_startup) (agent.show_on_startup))
                    (core.show workspace)
                    (core.open workspace))
                (core.changed)
                (brief-when-ready workspace job workspace.moved_from ?note update)
                nil)))))))

  ;; note: text the agent gets once it is ready, before any task update.
  (fn start [workspace ?note]
    (assert (not core.quitting) "Taskbay is quitting; no agent starts")
    (settle-rename workspace)
    (core.validate workspace)
    (if (core.live_job workspace)
        (core.show workspace)
        (start-agent workspace ?note)))

  ;; Stop a running agent and yield until it has exited. Finishing, restarting and
  ;; deleting all need the agent's terminal down first; worktree changes survive.
  ;; what-next ends the error's "inspect its terminal".
  (fn stop-wait [workspace job ?what-next]
    (core.stop workspace)
    (assert (wait-until #job.exited 100)
            (.. "The agent did not stop; inspect its terminal" (or ?what-next ""))))

  (fn assert-not-external [workspace action]
    (settle-rename workspace)
    (assert (not (owned-elsewhere? workspace))
            (.. "Another Neovim runs " (tasks.label workspace) "'s agent; " action " it there")))

  ;; Stop the running agent to restart it; false when the user cancels, or when a second restart
  ;; confirmed meanwhile already started the new conversation.
  (fn stop-to-restart [workspace job]
    (if (not (core.confirm "Restart with the current task"
                           (.. "Restart " (tasks.label workspace)
                               "?\n\nIts conversation stops; worktree changes are kept.")))
        false
        (do
          (core.stop_wait workspace job " before restarting")
          (= job (. core.jobs workspace.id)))))

  ;; Start a new conversation from the current task, keeping the worktree.
  (fn restart [workspace]
    (assert-not-external workspace :restart)
    (let [job (core.live_job workspace)]
      (when (or (not job) (stop-to-restart workspace job))
        ;; A restart that cannot start keeps the saved conversation and the finished mark.
        (let [kept (collect [_ field (ipairs session-fields)]
                     (values field (. workspace field)))]
          (set workspace.finished nil)
          (new-conversation workspace)
          (core.save workspace)
          (case (pcall core.start workspace)
            (false err) (do
                          (each [_ field (ipairs session-fields)]
                            (tset workspace field (. kept field)))
                          (core.save workspace)
                          (error err 0)))
          nil))))

  (fn starting? [workspace]
    (let [name (. (or workspace.busy {}) :name)]
      (or (= :start name) (= :restart name))))

  ;; The task has an agent to stop: running, or still starting.
  (fn stoppable [workspace]
    (or (not= nil (core.live_job workspace)) (starting? workspace)))

  ;; A stop the user asks for (x in the panel, the stop key, :TaskbayStop): the agent stops and the
  ;; task's tabs close. The worktree and conversation stay; Enter or p in the panel brings them back.
  ;; Finishing, restarting, deleting and quitting stop agents through core.stop and handle tabs themselves.
  (fn stop-task [workspace]
    (if (not (core.stoppable workspace)) false
        (do
          (case (core.live_job workspace)
            job (core.stop_wait workspace job)
            _ (core.stop workspace))
          (close-tabs workspace)
          true)))

  (fn stop [workspace]
    (let [job (core.live_job workspace)]
      (if job
          (do
            (set job.activity :stopping)
            (set job.stop_requested true)
            (vim.fn.jobstop job.channel)
            (core.changed))
          (starting? workspace)
          (do
            (set workspace.stop_pending true)
            (core.info (.. (tasks.label workspace) " is still starting; its agent will not start"))))))

  (fn continue-text [workspace]
    (let [task (when (= :local workspace.source)
                 (case (pcall tasks.get workspace) (true task) task))]
      (.. (if (= "no changes" (core.status workspace))
              (.. "Your last turn left the worktree unchanged, so the task is not done. Implement it now in this "
                  "worktree with your tools, then report what changed.")
              "Continue this task where you left off in this worktree, then report what changed.")
          (if task (unchecked-section task) "")
          (if (and task (<= 3 (. (tasks.actions task) :done)))
              "\n(Run /compact first if your context is getting full.)"
              ""))))

  ;; Ask a live, settled agent to keep going; Enter is sent after the paste so the agent submits it.
  (fn continue [workspace]
    (let [job (core.live_job workspace)]
      (assert job "Start the agent first (p)")
      (assert (= :idle job.activity)
              (.. "The agent is " (tostring job.activity) "; continue once it is idle"))
      (assert (core.paste workspace (continue-text workspace) true)
              "The agent exited before it could be asked to continue")
      ;; Until the agent's next snapshot: a second c must not ask again.
      (set job.activity :working)
      (core.changed)
      ;; No turn started (the paste went to one of pi's own selectors, which report nothing): not working.
      (let [sequence job.sequence]
        (vim.defer_fn (fn []
                        (when (and (= job (core.live_job workspace)) (= sequence job.sequence)
                                   (= :working job.activity))
                          (set job.activity :idle)
                          (core.changed)))
                      10000))
      (core.info (.. "Asked " (tasks.label workspace) " to continue"))))

  (fn assert-nothing-modified []
    (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
      (let [options (. vim.bo buf)]
        (assert (not (and options.modified (or (= "" options.buftype) (= :acwrite options.buftype))))
                "Save or discard modified files before :TaskbayQuit. Agents are still running."))))

  (fn stop-all-agents []
    ;; From here no agent starts: a restart or start still waiting would outlive the quit. The
    ;; agents are listed again, as one may have started while the dialog was open.
    (set core.quitting true)
    (each [id (pairs core.jobs)]
      (case (. core.workspaces id) workspace (core.stop workspace)))
    (let [stopped (vim.wait 4000 #(= 0 (core.live)) 20)]
      (set core.quitting false)
      (assert stopped (.. "Agents are still stopping; inspect " (core.key :panel) " before quitting"))))

  (fn quit []
    (core.task (fn []
                 (assert-nothing-modified)
                 (let [live (core.live)
                       prompt (: "Stop %d %s and quit?\n\nWorktrees and sessions are kept." :format live
                                 (if (= 1 live) :agent :agents))]
                   (if (= 0 live) (vim.cmd.qall)
                       (core.confirm "Stop agents and quit" prompt)
                       (do
                         (assert-nothing-modified)
                         (stop-all-agents)
                         (vim.cmd.qall)))))))

  (fn pr-status [workspace]
    (case (and workspace.pr workspace.pr.state)
      :open "in review"
      :closed "pr closed"))

  ;; A finished turn that left the worktree clean (counted after it settled) did not do the task.
  (fn changed-nothing? [workspace job]
    (and job.worked (= 0 workspace.files) (< (or job.settled_at 0) (or workspace.refreshed_at 0))))

  (fn status [workspace]
    (let [job (. core.jobs workspace.id)
          stopped (or (not job) job.exited)
          busy (?. workspace :busy :name)]
      (or (when (= :finish busy) :finishing)
          (when (= :delete busy) :deleting)
          (and stopped (or (and workspace.finished :finished) (and (owned-elsewhere? workspace) :external)
                           (pr-status workspace)))
          (if (not job)
              (if (not (uv.fs_stat workspace.path)) :missing
                  workspace.started :stopped
                  :prepared)
              (not= :idle job.activity) job.activity
              (= :error job.outcome) :error
              (changed-nothing? workspace job) "no changes"
              :idle))))

  {:accept_status accept-status
   :task_hash task-hash
   : live
   : prompting
   : paste
   : start
   :stop_wait stop-wait
   : restart
   : stoppable
   :stop_task stop-task
   : stop
   : continue
   : quit
   : status
   :owned_elsewhere owned-elsewhere?
   :assert_not_external assert-not-external})
