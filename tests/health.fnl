;; :checkhealth taskbay. Run: make test T=health
(local T ((require :lib) {:name :health}))
(local health (require :taskbay.health))
(local restores [])
(var report [])
(fn stub [...] (table.insert restores (T.stub ...)))
(each [_ kind (ipairs [:start :ok :info :warn :error])]
  (stub vim.health kind #(table.insert report (.. kind ": " $1))))

(fn check []
  (set report [])
  (health.check)
  (table.concat report "\n"))
(fn has [text wanted]
  (assert (text:find wanted 1 true) (.. "Expected " wanted " in:\n" text)))

(var missing {})
(var logged-in true)
(local {: executable} vim.fn)
(local {: system} vim)
(stub vim.fn :executable #(if (. missing $1) 0 (= :gh $1) 1 (executable $1)))
(stub vim :system
      (fn [argv ...]
        (if (= :gh (. argv 1))
            {:wait (fn [] {:code (if logged-in 0 1)})}
            (system argv ...))))

(T.case "a working setup reports no errors"
  (fn []
    (let [text (check)]
      (assert (not (text:find "error:" 1 true)) text)
      (has text "ok: fennel is installed")
      (has text "ok: Compiled lua/ is up to date")
      (has text "ok: Agent is available: Pi")
      (has text "ok: gh is installed")
      (has text "info: The issue tracker integration is off"))
    ;; Missing gh is discovered even when remote_enabled is off.
    (set missing {:gh true})
    (has (check) "warn: gh is not installed")
    (set missing {})
    (T.configure {:remote_enabled true :finish_check "make test" :worktree_setup "npm ci"
                  :live {:check_cmd "make check"}})
    (let [text (check)]
      (has text "ok: gh is logged in")
      (has text "info: finish_check: make test")
      (has text "info: worktree_setup: npm ci")
      (has text "info: live.check_cmd: make check"))
    (T.configure {:remote :gitlab :finish_check nil :worktree_setup nil :live {:check_cmd nil}})
    (has (check) "info: Issue tracker driver: gitlab")
    (T.configure {:remote :github})
    ;; Repository scope (inside vs outside) and missing worktrees.
    (let [core (require :taskbay.core)
          repo (T.create_repository :health-repo)
          restore-root (T.stub core :root #repo.root)]
      (has (check) "ok: Repository:")
      (tset core.workspaces :ghost {:id :ghost :path (.. T.temp :/no-such-worktree)})
      (has (check) "warn: 1 saved task has a missing worktree")
      (tset core.workspaces :ghost nil)
      (restore-root))
    (let [core (require :taskbay.core)
          restore-scope (T.stub core :scope #(values nil "Outside Git"))]
      (has (check) "info: Outside Git")
      (restore-scope))))

(T.case "everything missing is reported at once"
  (fn []
    (set logged-in false)
    (has (check) "error: gh is not logged in")
    (set missing {:git true :gh true :fennel true})
    (let [{: pi : state_dir} vim.g.taskbay]
      (T.write (.. T.temp "/file") [""])
      (T.configure {:pi {:cmd :no-such-agent} :state_dir (.. T.temp "/file/state")})
      (let [restore-has (T.stub vim.fn :has #0)
            restore-ftime (T.stub vim.fn :getftime #0)
            text (check)]
        (restore-has)
        (restore-ftime)
        (each [_ wanted (ipairs ["error: Neovim 0.12"
                                 "error: git is not"
                                 "warn: fennel is not on PATH"
                                 "warn: Compiled lua/ is older than fnl/"
                                 "error: State directory is not writable"
                                 "error: pi is not installed"
                                 "error: gh is not installed"])]
          (has text wanted)))
      (T.configure {: pi : state_dir :max_agents 0}))
    (has (check) "error: Invalid options: taskbay.max_agents must be a positive integer")))

(each [_ restore (ipairs restores)] (restore))
(T.done "taskbay health: working, missing and misconfigured setups")
