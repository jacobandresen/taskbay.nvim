;; taskbay: task workspaces for coding agents. Write tasks as Markdown in .tasks/, run each
;; in its own Git worktree with its own agent, review the diff and merge it back; optionally
;; import and publish issues from a tracker. See the README for options and keys.
(local M {})

(var started false)

;; opts become vim.g.taskbay (later changes to vim.g.taskbay apply at once). Inside a single
;; Git repository the keys, commands and autocommands are set up; elsewhere Taskbay waits in
;; standby until it is used from (or :cd enters) one.
(fn M.setup [?opts]
  (set vim.g.taskbay (vim.tbl_extend :force (or vim.g.taskbay {}) (or ?opts {})))
  (let [ui (require :taskbay.ui)
        core (require :taskbay.core)]
    (if (not (core.scope))
        (ui.standby)
        (do
          (ui.setup)
          ;; The first setup is Neovim's startup (also when a plugin manager loads Taskbay
          ;; after VimEnter).
          (when (not started)
            (set started true)
            ;; Once Neovim first waits for input: after VimEnter, and at once when loaded after it.
            (vim.api.nvim_create_autocmd :SafeState
                                         {:once true
                                          :callback (fn []
                                                      (let [terminal (require :taskbay.terminal)]
                                                        (terminal.startup))
                                                      nil)})
            nil)))))

;; For a statusline: the current task tab's agent, task and status.
(fn M.statusline []
  (let [ui (require :taskbay.ui)]
    (ui.statusline)))

;; The changed-files picker of the current task (or of the current repository).
(fn M.review []
  (let [core (require :taskbay.core)
        review (require :taskbay.review)]
    (review.review (core.current))))

;; :TaskbayPlan. milestone: only its tasks; on-output gets the lines its P key prints.
(fn M.plan [?milestone ?on-output]
  (let [plan (require :taskbay.plan)]
    (plan.open ?milestone ?on-output)))

M
