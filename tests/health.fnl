;; :checkhealth taskbay. Run: make test T=health
(local T ((require :lib) {:name :health}))
(local health (require :taskbay.health))
(local restores [])
(var report [])
(fn stub [...] (table.insert restores (T.stub ...)))
(each [_ kind (ipairs [:start :ok :info :error])]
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
      (has text "ok: Agent is available: Pi")
      (has text "info: The issue tracker integration is off"))
    (T.configure {:remote_enabled true})
    (has (check) "ok: gh is logged in")
    (T.configure {:remote :gitlab})
    (has (check) "info: Issue tracker driver: gitlab")
    (T.configure {:remote :github})))

(T.case "everything missing is reported at once"
  (fn []
    (set logged-in false)
    (has (check) "error: gh is not logged in")
    (set missing {:git true :gh true})
    (let [{: pi : state_dir} vim.g.taskbay]
      (T.write (.. T.temp "/file") [""])
      (T.configure {:pi {:cmd :no-such-agent} :state_dir (.. T.temp "/file/state")})
      (let [restore (T.stub vim.fn :has #0)
            text (check)]
        (restore)
        (each [_ wanted (ipairs ["error: Neovim 0.12"
                                 "error: git is not"
                                 "error: State directory is not writable"
                                 "error: pi is not installed"
                                 "error: gh is not installed"])]
          (has text wanted)))
      (T.configure {: pi : state_dir :max_agents 0}))
    (has (check) "error: Invalid options: taskbay.max_agents must be a positive integer")))

(each [_ restore (ipairs restores)] (restore))
(T.done "taskbay health: working, missing and misconfigured setups")
