;; :checkhealth taskbay
(local M {})
(local health vim.health)

;; Whether files can be created in dir, or in the nearest existing directory it would be made in.
(fn writable? [dir]
  (let [parent (vim.fs.dirname dir)]
    (if (and (not (vim.uv.fs_stat dir)) (not= parent dir))
        (writable? parent)
        (and (= 1 (vim.fn.isdirectory dir)) (= true (vim.uv.fs_access dir :W))))))

(fn check-tracker [settings]
  (if (not settings.remote_enabled)
      (health.info "The issue tracker integration is off (remote_enabled)")
      (not= settings.remote :github)
      (health.info (.. "Issue tracker driver: " (tostring settings.remote)))
      (= 0 (vim.fn.executable :gh))
      (health.error "gh is not installed" "Install it from https://cli.github.com")
      (let [result (: (vim.system [:gh :auth :status] {:text true :timeout 10000}) :wait)]
        (if (= 0 result.code)
            (health.ok "gh is logged in")
            (health.error "gh is not logged in, or GitHub cannot be reached"
                          "Run: gh auth login")))))

(fn check-settings [core settings]
  (health.ok "Options are valid")
  (if (writable? settings.state_dir)
      (health.ok (.. "State directory is writable: " settings.state_dir))
      (health.error (.. "State directory is not writable: " settings.state_dir)))
  (case (pcall #(let [agent (core.agent)] (agent.check)))
    true (health.ok (.. "Agent is available: " (. (core.agent) :title)))
    (_ problem) (health.error (core.plain_error problem)))
  (check-tracker settings))

(fn M.check []
  (let [core (require :taskbay.core)]
    (health.start :taskbay)
    (if (= 1 (vim.fn.has :nvim-0.12))
        (health.ok (.. "Neovim " (tostring (vim.version))))
        (health.error "Neovim 0.12 or newer is required"))
    (if (= 1 (vim.fn.executable :git))
        (health.ok "git is installed")
        (health.error "git is not installed"))
    (case (pcall core.settings)
      (true settings) (check-settings core settings)
      (_ problem) (health.error (.. "Invalid options: " (core.plain_error problem))))))

M
