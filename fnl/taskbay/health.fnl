;; :checkhealth taskbay
(local M {})
(local health vim.health)

;; Whether files can be created in dir, or in the nearest existing directory it would be made in.
(fn writable? [dir]
  (if (vim.uv.fs_stat dir)
      (and (= 1 (vim.fn.isdirectory dir)) (= true (vim.uv.fs_access dir :W)))
      (writable? (vim.fs.dirname dir))))

(fn plugin-root []
  (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":h:h:h:h"))

(fn check-compiled []
  (if (= 1 (vim.fn.executable :fennel))
      (health.ok "fennel is installed")
      (health.warn "fennel is not on PATH (needed to compile updates from fnl/)"))
  (let [root (plugin-root)
        compiled (vim.fn.getftime (.. root :/lua/.compiled))
        sources (vim.fn.globpath (.. root :/fnl) "**/*.fnl" false true)
        newest (accumulate [max-time 0 _ path (ipairs sources)]
                 (math.max max-time (vim.fn.getftime path)))]
    (if (and (< 0 compiled) (<= newest compiled))
        (health.ok "Compiled lua/ is up to date")
        (health.warn "Compiled lua/ is older than fnl/; run make"))))

(fn check-tracker [settings]
  (if (not= settings.remote :github)
      (health.info (.. "Issue tracker driver: " (tostring settings.remote)))
      (= 0 (vim.fn.executable :gh))
      (if settings.remote_enabled
          (health.error "gh is not installed" "Install it from https://cli.github.com")
          (health.warn "gh is not installed (needed for GitHub issues and PRs)"
                       "Install it from https://cli.github.com"))
      (not settings.remote_enabled)
      (do
        (health.ok "gh is installed")
        (health.info "The issue tracker integration is off (remote_enabled)"))
      (let [result (: (vim.system [:gh :auth :status] {:text true :timeout 10000}) :wait)]
        (if (= 0 result.code)
            (health.ok "gh is logged in")
            (health.error "gh is not logged in, or GitHub cannot be reached"
                          "Run: gh auth login")))))

(fn check-workspace-state [core]
  (case (core.scope)
    root (health.ok (.. "Repository: " (core.tilde root)))
    (_ problem) (health.info (core.fit problem)))
  (when (pcall core.load)
    (let [missing (length (vim.tbl_filter #(not (vim.uv.fs_stat $.path))
                                          (vim.tbl_values core.workspaces)))]
      (when (< 0 missing)
        (health.warn (: "%d saved %s a missing worktree; open the panel to delete"
                        :format missing (if (= 1 missing) "task has" "tasks have")))))))

(fn check-settings [core settings]
  (health.ok "Options are valid")
  (if (writable? settings.state_dir)
      (health.ok (.. "State directory is writable: " settings.state_dir))
      (health.error (.. "State directory is not writable: " settings.state_dir)))
  (when settings.finish_check (health.info (.. "finish_check: " settings.finish_check)))
  (when settings.worktree_setup (health.info (.. "worktree_setup: " settings.worktree_setup)))
  (when settings.live.check_cmd (health.info (.. "live.check_cmd: " settings.live.check_cmd)))
  (case (pcall #(let [agent (core.agent)] (agent.check)))
    true (health.ok (.. "Agent is available: " (. (core.agent) :title)))
    (_ problem) (health.error (core.plain_error problem)))
  (check-tracker settings)
  (check-workspace-state core))

(fn M.check []
  (let [core (require :taskbay.core)]
    (health.start :taskbay)
    (if (= 1 (vim.fn.has :nvim-0.12))
        (health.ok (.. "Neovim " (tostring (vim.version))))
        (health.error "Neovim 0.12 or newer is required"))
    (if (= 1 (vim.fn.executable :git))
        (health.ok "git is installed")
        (health.error "git is not installed"))
    (check-compiled)
    (case (pcall core.settings)
      (true settings) (check-settings core settings)
      (_ problem) (health.error (.. "Invalid options: " (core.plain_error problem))))))

M
