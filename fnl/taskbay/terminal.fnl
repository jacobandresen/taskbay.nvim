;; The agent terminal outside the task panel: show / hide a task's agent, a standalone
;; agent elsewhere, and sending files and selections to it.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))

;; The standalone agent's argv, or nil and why (an invalid agent setting); background checks stay quiet.
(fn command []
  (case (pcall #(let [agent (core.agent)] (agent.terminal)))
    (true argv) argv
    (_ err) (values nil (tostring err))))

;; Whether buf is a terminal whose process still runs (a failed agent's stays).
(fn running-in? [buf]
  (and (vim.api.nvim_buf_is_valid buf) (= :terminal (. vim.bo buf :buftype))
       (= -1 (. (vim.fn.jobwait [(. vim.bo buf :channel)] 0) 1))))

;; Bracketed paste of text. An end-of-paste marker inside the text would end the paste early and
;; type the rest as keys, so it is removed.
(fn M.bracketed [text]
  ;; Repeated: removing a nested marker ("\27[20\27[201~1~") would leave a real one behind.
  (case (text:gsub "\27%[201~" "")
    (clean 0) (.. "\27[200~" clean "\27[201~")
    (rest _) (M.bracketed rest)))

;; Pastes text into an agent terminal; a closed channel (the agent just exited) only explains.
(fn deliver [channel text]
  (or (pcall vim.api.nvim_chan_send channel (M.bracketed text))
      (do
        (core.warn (.. "The agent has exited; start it with " (core.key :agent)))
        false)))

;; The standalone agent's terminal buffer in each directory.
(local terminals {})

;; The standalone agent works in the main checkout (on the main branch), never in a task's worktree.
(fn terminal-directory []
  (or vim.b.taskbay_directory (core.home (core.root))))

;; The standalone agent's buffer while its process runs.
(fn running []
  (let [buf (. terminals (terminal-directory))]
    (when (and buf (running-in? buf)) buf)))

(fn show-standalone [buf]
  (case (vim.fn.bufwinid buf)
    -1 (core.split_agent buf "") ; one shown in another tab moves here (see core's guard)
    win (vim.api.nvim_set_current_win win))
  (vim.cmd.startinsert))

(fn start-standalone [argv]
  (let [cwd (terminal-directory)
        previous (. terminals cwd)
        buf (core.agent_buffer running-in?)
        on-exit (fn [_ code]
                  (vim.schedule #(when (vim.api.nvim_buf_is_valid buf)
                                   (if (= 0 code)
                                       (vim.api.nvim_buf_delete buf {:force true})
                                       (core.warn (.. "The agent exited with code " code
                                                      "; its terminal shows why"))))))]
    (tset terminals cwd buf)
    (tset (. vim.b buf) :taskbay_directory cwd)
    (vim.api.nvim_buf_call buf (fn []
                                 (core.outside_git #(vim.fn.jobstart argv {:term true : cwd :on_exit on-exit}))))
    (show-standalone buf)
    (when (and previous (vim.api.nvim_buf_is_valid previous))
      (vim.api.nvim_buf_delete previous {:force true}))))

(fn toggle-task [workspace resume]
  (let [job (. core.jobs workspace.id)
        current (vim.api.nvim_get_current_win)
        win (if (not job) -1
                (= job.buf (vim.api.nvim_win_get_buf current)) current
                (vim.fn.bufwinid job.buf))
        visible (not= -1 win)]
    (if (and visible resume job.exited) (core.task #(core.start workspace))
        ;; The agent key focuses a visible agent from elsewhere in the tab; it hides it only from
        ;; its own window.
        (and visible resume (not= win current)) (core.show workspace)
        visible (core.hide win)
        (core.live_job workspace) (core.show workspace)
        (core.task (fn []
                     (core.start workspace)
                     (core.show workspace))))))

(fn toggle-standalone [argv resume]
  (let [buf (running)
        win (if buf (vim.fn.bufwinid buf) -1)]
    (if (not buf) (start-standalone argv)
        (or (= -1 win) (and resume (not= win (vim.api.nvim_get_current_win)))) (show-standalone buf)
        (core.hide win))))

;; resume: a stopped task's leftover terminal starts (resumes) the agent in its place instead of hiding.
(fn M.toggle [?resume]
  (case (core.current)
    workspace (toggle-task workspace ?resume)
    _ (case (command)
        (nil problem) (core.warn problem)
        argv (if (not= 1 (vim.fn.executable (. argv 1)))
                 (core.warn (.. (. argv 1) " is not installed"))
                 (toggle-standalone argv ?resume)))))

;; Not in a Neovim opened from a terminal inside Neovim, nor for a file Git hands over (a commit message).
(fn startup-wanted? []
  (let [argv (command)]
    (and (. (core.settings) :startup_agent) (not (core.current)) (not vim.env.NVIM)
         (not (: (vim.api.nvim_buf_get_name 0) :find "/%.git/")) (not (vim.bo.filetype:find "^git"))
         argv (= 1 (vim.fn.executable (. argv 1))))))

;; Ready to type: focus the agent's window (a plugin may have moved focus) in Terminal mode.
(fn focus-startup []
  (let [buf (running)
        win (if buf (vim.fn.bufwinid buf) -1)]
    (when (not= -1 win)
      (vim.api.nvim_set_current_win win)
      ;; In Terminal-Normal mode a :startinsert from here does not take; an "i" does, as if typed.
      (when (= :nt (vim.fn.mode 1)) (vim.api.nvim_feedkeys :i :n false)))))

;; At startup in a Git repository the main tab shows its agent, the cursor in its input line.
(fn M.startup []
  (when (and (startup-wanted?) (not (running)) (core.common (core.root)))
    (M.toggle)
    ;; Scheduled: startup runs from SafeState, after which a :startinsert would wait for the next key.
    (vim.schedule focus-startup)))

;; The current tab's task has an agent to stop.
(fn M.stoppable []
  (case (core.current)
    workspace (core.stoppable workspace)
    _ false))

;; Stop the current tab's task agent without going through the panel; work and session are kept.
(fn M.stop []
  (let [workspace (core.current)]
    (if (not workspace)
        (core.warn (.. "Not in a task tab; stop tasks with x in " (core.key :panel)))
        (not (M.stoppable))
        (core.info (.. (tasks.label workspace) " has no running agent"))
        (do
          (vim.cmd.stopinsert)
          (core.task (fn []
                       (let [job (. core.jobs workspace.id)]
                         (core.stop_task workspace)
                         ;; Else it was still starting: core.stop said the agent will not start.
                         (when (?. job :exited)
                           (core.info (.. "Stopped " (tasks.label workspace)
                                          " and closed its tab; p in " (core.key :panel)
                                          " resumes it (work is kept)"))))))))))

;; True while context can be sent: a managed agent runs or an agent terminal exists.
(fn M.available [] (or (< 0 (core.live)) (not= nil (running))))

;; The whole file, or the precise selection (which may cover part of one line), and how the agent
;; is told which part it is. Only selections read the visual marks: for whole-file sends they may be
;; stale or unset.
(fn context [source visual]
  (if (not visual)
      (values (table.concat (vim.api.nvim_buf_get_lines source 0 -1 false) "\n") "")
      (let [first (vim.fn.line "'<")
            last (vim.fn.line "'>")
            mode (vim.fn.visualmode)
            ;; getregion keeps a multibyte last character whole; '> marks only its first byte.
            region (vim.fn.getregion (vim.fn.getpos "'<") (vim.fn.getpos "'>") {:type mode})]
        (values (table.concat region "\n")
                (if (= :V mode)
                    (: " lines %d-%d" :format first last)
                    (: " %d:%d-%d:%d" :format first (vim.fn.col "'<") last (vim.fn.col "'>")))))))

(fn send-context [workspace ?buf ?job source file root visual]
  (let [path (: (core.real file) :sub (+ 2 (length (core.real root))))
        options (. vim.bo source)
        (content label) (context source visual)
        channel (if ?job ?job.channel (. vim.bo ?buf :channel))
        ;; longer than any in the content
        fence (string.rep "`" (accumulate [size 3 run (content:gmatch "`+")] (math.max size (+ 1 (length run)))))]
    (if (< 100000 (length content))
        (core.warn "Context is larger than 100 KB; send a smaller selection")
        ;; The channel closes just before on_exit marks a job exited.
        (when (deliver channel
                       (: "File: %s%s (%sbuffer snapshot)\n%s%s\n%s\n%s\n" :format
                          (vim.json.encode path) label (if options.modified "unsaved " "") fence
                          options.filetype content fence))
          (if workspace (core.show workspace) (show-standalone ?buf))
          (vim.cmd :startinsert)))))

(fn send-from [workspace source visual]
  (let [buf (when (not workspace) (running))
        job (and workspace (core.live_job workspace))
        file (vim.api.nvim_buf_get_name source)]
    (if (not (or buf job))
        (core.warn (.. "Start the agent first (" (core.key :agent) ")"))
        (core.prompting job)
        (do
          (core.show workspace)
          (core.warn "The agent is asking a question in its terminal; answer it, then send again"))
        (or (= "" file) (not= "" (. vim.bo source :buftype)) (= 1 (vim.fn.isdirectory file)))
        (core.warn "Only file buffers can be sent; switch to a file (or :write a new one)")
        (let [root (if workspace workspace.path (terminal-directory))]
          (case (pcall core.inside file root)
            (true true) (send-context workspace buf job source file root visual)
            _ (core.warn (if workspace
                             "This file is outside the current task's worktree; switch task tabs before sending"
                             "This file is outside the agent's directory")))))))

(local severities [:ERROR :WARN :INFO :HINT])

(fn format-diag [file d]
  (: "%s:%d: [%s] %s" :format (vim.fn.fnamemodify file ":.")
     (+ 1 d.lnum) (or (. severities d.severity) :DIAG) (core.clean d.message)))

(fn workspace-errors [root]
  (icollect [_ d (ipairs (vim.diagnostic.get nil {:severity vim.diagnostic.severity.ERROR}))]
    (let [name (and (vim.api.nvim_buf_is_valid d.bufnr) (vim.api.nvim_buf_get_name d.bufnr))]
      (when (and name (not= "" name) (case (pcall core.inside name root) (true true) true))
        (format-diag name d)))))

(fn format-diagnostics [source root]
  (let [buf-diags (vim.diagnostic.get source)
        file (vim.api.nvim_buf_get_name source)]
    (if (< 0 (length buf-diags))
        (vim.tbl_map #(format-diag file $) buf-diags)
        (let [qf (icollect [_ item (ipairs (vim.fn.getqflist))]
                   (when (not= "" (vim.trim (or item.text "")))
                     (let [name (if (< 0 item.bufnr) (vim.fn.fnamemodify (vim.api.nvim_buf_get_name item.bufnr) ":.") "")]
                       (: "%s%s%s" :format name (if (< 0 item.lnum) (.. ":" item.lnum ": ") ": ")
                          (core.clean item.text)))))]
          (if (< 0 (length qf)) qf (workspace-errors root))))))

(fn M.send_diagnostics []
  (let [workspace (core.current)
        source (vim.api.nvim_get_current_buf)
        buf (when (not workspace) (running))
        job (and workspace (core.live_job workspace))]
    (if (not (or buf job))
        (core.warn (.. "Start the agent first (" (core.key :agent) ")"))
        (core.prompting job)
        (do
          (core.show workspace)
          (core.warn "The agent is asking a question in its terminal; answer it, then send again"))
        (let [root (if workspace workspace.path (terminal-directory))
              lines (format-diagnostics source root)]
          (if (= 0 (length lines))
              (core.info "No diagnostics in this worktree or quickfix list")
              (let [channel (if job job.channel (. vim.bo buf :channel))
                    text (.. "Diagnostics:\n```\n" (table.concat lines "\n") "\n```\n")]
                (when (deliver channel text)
                  (if workspace (core.show workspace) (show-standalone buf))
                  (vim.cmd :startinsert))))))))

(fn M.send [visual]
  (let [workspace (core.current)
        source (vim.api.nvim_get_current_buf)]
    (if (= "\22" (: (vim.fn.mode) :sub 1 1))
        (core.warn "Use a character or line selection, not a rectangular selection")
        (do
          (when visual (vim.cmd "normal! \27"))
          (send-from workspace source visual)))))

M
