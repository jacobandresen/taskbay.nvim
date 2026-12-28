;; The shared test library and the end-to-end harness check themselves.
;; Run: make test T=helpers
(local T ((require :lib) {:name :helpers}))
(local core (require :taskbay.core))
(local repository (T.create_repository :repo {:a.txt [:a]}))
(local {: root} repository)

(T.case "create_repository commits the files on main"
  (fn []
    (assert (= :main (T.git root :branch :--show-current)))
    (assert (= :a.txt (T.git root :ls-files)))
    (let [other (T.create_repository :other)]
      (assert (and (not= other.root root) (= :README.md (T.git other.root :ls-files)))))))

(T.case "sh fails with the command's error output"
  #(T.fails #(T.git root :no-such-command) :no-such-command))

(T.case "await returns values and raises errors"
  (fn []
    (assert (= 42 (T.await (fn []
                             (core.sleep 1)
                             42))))
    (T.fails #(T.await #(error :inside 0)) :inside)))

(T.case "reported sees errors core.task shows, and misses swallowed ones"
  (fn []
    (T.reported #(error "shown to the user" 0) "shown to the user")
    ;; An error the code catches itself never reaches the user, so reported must fail on it.
    (let [(ok) (pcall T.reported #(pcall error :swallowed 0) :swallowed 500)]
      (assert (not ok) "reported must fail when the error never reaches the user"))))

(T.case "choose runs code while the dialog is open"
  (fn []
    (var seen nil)
    (T.choose [{:match :Proceed :before #(set seen $1) :answer :Yes}])
    (assert (and (= :Yes (T.await #(core.choose [:No :Yes] :Proceed?))) (= :Proceed? seen)))
    (T.choose [])
    (T.fails #(core.choose [:No] :Surprise) "Unexpected dialog: Surprise")
    (T.choose [{:match :Other :answer :No}])
    (T.fails #(core.choose [:No] :Surprise) "does not match")
    (T.choose [])))

(T.case "configure merges settings, root stubs LazyVim.root, and stub restores fields"
  (fn []
    (T.configure {:max_agents 1})
    (let [settings (core.settings)]
      (assert (and (= 1 settings.max_agents) (= (.. T.temp :/state) settings.state_dir))))
    (T.configure {:max_agents 3})
    (T.root root)
    (assert (and (= root (LazyVim.root)) (= :table (type LazyVim.root.detectors))))
    (let [sample {:answer #1}
          restore (T.stub sample :answer #2)]
      (assert (= 2 (sample.answer)))
      (restore)
      (assert (= 1 (sample.answer))))
    (rawset _G :LazyVim nil)))

(T.case "job is stopped by core.stop, start runs the pi stand-in"
  (fn []
    (let [workspace (T.prepare repository "Helper task")
          job (T.job workspace)]
      (assert (= 1 (core.live)))
      (assert (T.await #(core.stop_wait workspace job)) "core.stop must end a T.job")
      (let [started (T.start workspace)]
        (assert (and started.sequence (= true (. (T.saved workspace) :started))))
        (assert (T.await #(core.stop_wait workspace started)))))))

(T.case "owner writes another editor's lock"
  (fn []
    (let [workspace {:id :owned}
          live (T.owner workspace :live)]
      (assert (= 0 (vim.uv.kill live 0)) "a live owner must be running")
      (let [dead (T.owner workspace :dead)
            owner (core.read_json (.. (core.directory workspace) :/owner.json))]
        (assert (not (vim.uv.kill dead 0)) "a dead owner must have exited")
        (assert (= dead owner.pid))))))

(T.case "corrupt damages files"
  (fn []
    (let [path (.. T.temp :/state.json)]
      (each [kind expected (pairs {:empty "" :truncate "{\"a\"" :garbage "{\""})]
        (vim.fn.writefile ["{\"a\":\"b\"}"] path :b) ; 9 bytes, no newline
        (T.corrupt path kind)
        (assert (= expected (T.read_bytes path)) kind)))))

(T.case "write_tasks writes a named layout"
  (fn []
    (let [broken (T.create_repository :broken)]
      (T.write_tasks broken :unpadded)
      (assert (and (vim.uv.fs_stat (.. broken.root :/.tasks/10-b.md))
                   (vim.uv.fs_stat (.. broken.root :/.tasks/009-a.md))))
      (T.fails #(T.write_tasks broken :nonsense) "No task layout nonsense"))))

(T.case "faults fail and delay chosen commands, and pass the rest on"
  (fn []
    (fn commit [message] (T.git root :commit :-q :--allow-empty :-m message))
    (T.faults)
    (set vim.env.TASKBAY_FAIL "git commit@2;git tag")
    (T.fails #(T.git root :tag :v1) "injected failure: git tag v1")
    (T.git root :-c :user.name=X :commit :-q :--allow-empty :-m :first)
    (T.fails #(commit :second) "injected failure")
    (commit :third)
    (assert (= :third (T.git root :log "--format=%s" :-1)))
    (set vim.env.TASKBAY_FAIL nil)
    (set vim.env.TASKBAY_SLOW "git status=300ms")
    (let [start (vim.uv.hrtime)]
      (T.git root :status)
      (assert (<= 300 (/ (- (vim.uv.hrtime) start) 1e6)) "git status must be delayed"))
    (set vim.env.TASKBAY_SLOW nil)
    ;; core.git goes through the wrapper too, so plugin code sees the injected failures.
    (set vim.env.TASKBAY_FAIL "git rev-parse")
    (T.fails (fn [] (T.await #(core.git root :rev-parse :HEAD))) "injected failure")
    (set vim.env.TASKBAY_FAIL nil)))

(T.case "received returns what reached the pi stand-in"
  (fn []
    (let [workspace (T.prepare repository "Input task")
          job (T.start workspace)]
      (vim.api.nvim_chan_send job.channel "hello\n")
      (assert (vim.wait 3000 #(T.has (T.received workspace) :hello) 10)
              (vim.inspect (T.received workspace)))
      (assert (T.await #(core.stop_wait workspace job))))))

;; The harness ------------------------------------------------------------------------------------
(local H ((require :harness) {:lib T}))
(local {:lua in-editor : wait_for} H)

(vim.fn.writefile [:before] (.. H.repo :/file.txt))
(H.sh [:git :add :file.txt])
(H.sh [:git :commit :-q :-m "Add file.txt"])
(vim.fn.writefile [:after] (.. H.repo :/file.txt))

(fn check-boot []
  (let [other (H.create_repository :elsewhere {:x.txt [:x]})]
    (assert (= :x.txt (H.sh [:git :ls-files] other)))
    (H.boot {:cwd other})
    (assert (= other (in-editor #(vim.fn.getcwd))) "boot({ cwd }) starts the editor there")
    (H.boot)
    (H.invariants)))

;; Errors shown to the user break the invariants, unless allowed.
(fn check-errors []
  (in-editor #(vim.notify "E999: injected"))
  (T.fails H.invariants "E999: injected")
  (in-editor #(vim.api.nvim_echo [["E998: echoed"]] true {}))
  (T.fails H.invariants "E998: echoed")
  (H.allow :E997)
  (in-editor #(vim.notify "E997: expected"))
  (H.invariants))

;; A task with a changed file, its agent shown in the task tab.
(fn open-task []
  (in-editor (fn [root]
         (let [core (require :taskbay.core)
               workspace {:id :harness
                          :path root
                          :common (.. root :/.git)
                          :branch :main
                          :base_ref :main
                          :source :github
                          :repo :test/repo
                          :host :github.com
                          :number 42
                          :title "Harness task"}
               buf (do
                     (set core.workspaces.harness workspace)
                     (core.open workspace)
                     (vim.api.nvim_create_buf false true))]
           (vim.api.nvim_buf_call buf
                                  #(set _G.ws_job (vim.fn.jobstart [:sleep :30] {:term true})))
           (set core.jobs.harness {: buf :channel _G.ws_job :activity :idle})
           (core.show workspace)
           (vim.cmd.stopinsert)))
       H.repo)
  (H.invariants)
  (in-editor (fn []
         (let [{: jobs} (require :taskbay.core)]
           (vim.api.nvim_set_current_win (. (vim.fn.win_findbuf jobs.harness.buf) 1))
           (vim.cmd "noautocmd split"))))
  (T.fails H.invariants "agent shown twice")
  (in-editor #(vim.cmd "noautocmd close")))

(fn check-layouts []
  (H.layout :agent_only)
  (assert (= 1 (in-editor (fn []
                            (fn docked? [win]
                              (= "" (. (vim.api.nvim_win_get_config win) :relative)))
                            (length (vim.tbl_filter docked? (vim.api.nvim_tabpage_list_wins 0))))))
          "agent_only leaves one window")
  (in-editor #(vim.cmd.tabnew))
  (in-editor #(vim.cmd.tabprevious))
  (H.layout :single_tab)
  (assert (in-editor (fn []
                 (let [core (require :taskbay.core)]
                   (= (length (vim.api.nvim_list_tabpages)) (if (core.current) 2 1)))))
          "single_tab leaves one tab, and the main tab beside a task tab")
  (T.fails #(H.layout :nonsense) "Unknown layout nonsense")
  (in-editor #(vim.cmd "botright vsplit | enew")))

(fn check-drivers []
  (H.diff 42 :file.txt)
  (wait_for "H.diff opens the picked file"
            #(= :file.txt (: (vim.api.nvim_buf_get_name 0) :sub -8)))
  (H.fields (in-editor (fn [root]
                   (let [core (require :taskbay.core)
                         tasks (require :taskbay.store)
                         task (tasks.create {: root
                                             :common (.. root :/.git)
                                             :source :local
                                             :repo :project
                                             :host :local} "Fields task")]
                     (set core.workspaces.fields
                          (vim.tbl_extend :force task
                                          {:id :fields
                                           :path root
                                           :branch :main
                                           :base_ref :main
                                           :title "Fields task"
                                           :task_root root}))
                     task.number))
                 H.repo))
  (in-editor #(tset (require :taskbay.core) :workspaces :fields nil)))

(fn check-gh []
  (let [stub (H.gh [{:number 7 :title :Seeded :body "one\r\ntwo" :state :OPEN}])
        out (H.sh [(.. H.temp :/bin/gh) :issue :view :7 :--repo :octo/project :--json
                   "title,body"])]
    (assert (and (= "one\r\ntwo" (. (vim.json.decode out) :body))
                 (= :Seeded (. (stub.issue 7) :title))))
    (let [views (stub.calls :view)]
      (assert (and (<= 1 (length views)) (= :7 (. views (length views) 3))
                   (= :issue (. (stub.calls) 1 1)))
              (vim.inspect (stub.calls))))))

(H.run "taskbay test helpers, and the harness: invariants, layouts, repositories, diff and fields drivers, gh stand-in"
       (fn []
         (check-boot)
         (check-errors)
         (open-task)
         (check-layouts)
         (check-drivers)
         (check-gh)
         (in-editor (fn []
                (let [core (require :taskbay.core)]
                  (vim.fn.jobstop _G.ws_job)
                  (set core.jobs.harness nil)
                  (set core.workspaces.harness nil))))))
