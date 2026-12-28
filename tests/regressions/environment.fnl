;; What surrounds Taskbay: the editor's environment, Git configuration, processes that outlive their
;; command, a reboot and a full disk.
(local T ((require :lib) {:name :environment}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local github (require :taskbay.remotes.github))

(T.issue :git-variables
  (fn []
    (local repository (T.open_repository))
    (local other (T.create_repository :other))

    (T.case "an editor started by Git still works on each task's own repository"
      (fn []
        (set vim.env.GIT_DIR other.common)
        (set vim.env.GIT_INDEX_FILE (.. other.common :/index))
        (let [workspace (T.prepare repository "Own repository")]
          (T.write (.. workspace.path :/new.txt) [:new])
          (T.finish workspace "Commit and merge"))
        (assert (= other.common vim.env.GIT_DIR) "The editor keeps its environment")
        (T.fails #(core.outside_git #(error "cannot start" 0)) "cannot start")
        (assert (= other.common vim.env.GIT_DIR) "also when nothing starts")
        (set vim.env.GIT_DIR nil)
        (set vim.env.GIT_INDEX_FILE nil)
        (assert (vim.uv.fs_stat (.. repository.root :/new.txt)))
        (assert (= "" (T.git other.root :status :--porcelain)))
        (assert (= :1 (T.git other.root :rev-list :--count :--all)))))

    (T.case "commands cannot ask for a password over the editor's screen"
      (fn []
        (T.await #(core.run [:sh :-c "test $(ps -o sid= -p $$) -eq $$ && test $GIT_TERMINAL_PROMPT = 0"]
                            repository.root))))))

(T.issue :rerere
  (fn []
    (local repository (T.create_repository :repo {:f [:a]}))
    (T.git repository.root :config :rerere.enabled :true)
    (T.git repository.root :config :rerere.autoUpdate :true)

    (T.case "a conflict that Git has a recorded resolution for is still shown"
      (fn []
        (let [workspace (T.prepare repository :Conflict)
              commit (fn [root text]
                       (T.write (.. root :/f) [text])
                       (T.git root :commit :-qam text))]
          (commit workspace.path :task)
          (commit repository.root :main)
          (assert (not (pcall T.git workspace.path :merge :main)))
          (commit workspace.path :both)
          (T.git workspace.path :reset :-q :--hard :HEAD^)
          (T.choose [{:match :Finish :answer "Commit and merge"}
                     {:match "merge conflicts" :answer "Undo the merge in the worktree"}])
          (T.await #(core.finish workspace)))))))

(T.issue :background-process
  (fn []
    (local repository (T.open_repository))

    (T.case "a check that leaves a process running ends with the check"
      (fn []
        (T.configure {:finish_check "sleep 20 & echo started; exit 3"})
        (let [workspace (T.prepare repository "Leaves a process")
              before (vim.uv.now)]
          (T.choose [{:match :Finish :answer "Commit and merge"} {:match :started :answer :Cancel}])
          (T.await #(core.finish workspace))
          (assert (< (- (vim.uv.now) before) 10000)))))))

(T.issue :missing-worktrees
  (fn []
    (local repository (T.open_repository))
    (local unmounted (.. T.temp :/unmounted))
    (T.git repository.root :worktree :add :-q :-b :own unmounted)
    (vim.fn.delete unmounted :rf)

    (T.case "deleting a task whose worktree is gone keeps other missing worktrees registered"
      (fn []
        (let [workspace (T.prepare repository "Worktree gone")]
          (vim.fn.delete workspace.path :rf)
          (T.await #(core.delete workspace))
          (let [registered (T.git repository.root :worktree :list :--porcelain)]
            (assert (T.has registered unmounted) registered)
            (assert (not (T.has registered workspace.path)) registered)))))

    (T.case "a task whose worktree and state are both gone starts again on its branch"
      (fn []
        (let [(workspace task) (T.prepare repository "State gone")]
          (T.write (.. workspace.path :/kept.txt) [:kept])
          (T.git workspace.path :add :-A)
          (T.git workspace.path :commit :-qm :kept)
          (vim.fn.delete workspace.path :rf)
          (vim.fn.delete (core.directory workspace) :rf)
          (tset core.workspaces workspace.id nil)
          (let [again (T.await #(core.prepare repository task :main true))]
            (assert (= workspace.branch again.branch) again.branch)
            (assert (vim.uv.fs_stat (.. again.path :/kept.txt)))))))))

(T.issue :reused-pid
  (fn []
    (local repository (T.open_repository))

    (T.case "an owner from before a reboot does not run, whatever has its process number now"
      (fn []
        (let [workspace (T.prepare repository :Rebooted)
              path (.. (core.directory workspace) :/owner.json)
              before-boot (math.floor (- (os.time) (vim.uv.uptime) 3600))]
          (T.owner workspace :live)
          (assert (= :external (core.status workspace)))
          (assert (vim.uv.fs_utime path before-boot before-boot))
          (assert (= :prepared (core.status workspace)) (core.status workspace))
          (T.choose [{:match "Recover" :answer "Recover abandoned lock"}])
          (T.await #(core.lock workspace :run))
          (core.unlock workspace))))))

(T.issue :disk-full
  (fn []
    (local repository (T.open_repository))

    (T.case "an agent that exits while nothing can be saved still counts as stopped"
      (fn []
        (let [workspace (T.prepare repository "Disk full")
              job (T.start workspace)
              restore (T.stub core :write #(error "ENOSPC: no space left on device" 0))]
          (set workspace.session_file nil) ; the last snapshot has something to save
          (T.write (.. (core.directory workspace) "/" job.run :.json)
                   [(vim.json.encode {:version 1 :run job.run :sequence 999999 :activity :exited
                                      :cwd workspace.path :session workspace.session
                                      :session_file (.. T.temp :/session.jsonl)})])
          (T.await #(core.stop_wait workspace job))
          (restore)
          (assert (T.notified "ENOSPC") (T.said))
          (assert (= :stopped (core.status workspace)) (core.status workspace))
          (assert (not (vim.uv.fs_stat (.. (core.directory workspace) :/owner.json)))))))))

(T.issue :changes-during-sync
  (fn []
    (local repository (T.open_repository))
    (T.configure {:remote_enabled true})

    (T.case "tasks started and pull requests opened while a sync waits are left alone"
      (fn []
        (let [workspace (T.prepare repository "Has a PR")
              seen []]
          (set workspace.pr {:number 1 :state :open :url :one})
          (T.stub github :pr_status
                  (fn [_ number]
                    (table.insert seen number)
                    (core.sleep 10)
                    (for [index 1 50]
                      (tset core.workspaces (.. :new index)
                            {:id (.. :new index) :path workspace.path :pr {:number 9 :state :open}
                             :repo :repo :source :local :task_root repository.root :number index}))
                    (set workspace.pr {:number 2 :state :open :url :two})
                    {: number :state :merged :url :one}))
          (let [counts (T.await #(core.sync_prs repository))]
            (assert (vim.deep_equal [1] seen) (vim.inspect seen))
            (assert (= 0 counts.merged)))
          (assert (and (= 2 workspace.pr.number) (not workspace.finished))))))

    (T.case "a record with an unusable pull request is not loaded"
      (fn []
        (let [workspace (T.prepare repository "Broken PR")
              path (.. (core.directory workspace) :/workspace.json)
              record (T.saved workspace)]
          (each [field value (pairs {:pr {:number {}} :source "no driver"})]
            (core.write path (vim.json.encode (vim.tbl_extend :force record {field value})))
            (let [again (T.load_core)]
              (set T.messages [])
              (again.load)
              (assert (= nil (. again.workspaces workspace.id)))
              (assert (T.notified "Cannot restore workspace metadata")))))))))

(T.issue :odd-directories
  (fn []
    ;; Characters that mean something to a shell, a statusline, an Ex command, a pattern or pi.
    (each [_ name (ipairs ["sp ace" "per%cent#1" "[x]*?" "quo'te\"" "back\\slash" "new\nline" "-dash" "@at" "<CR>|é"])]
      (T.case (.. "a task runs, moves and lands in a repository named " (vim.inspect name))
        (fn []
          (let [repository (T.create_repository name)
                (workspace task) (T.prepare repository "Before % #")
                job (T.start workspace)]
            (assert (= workspace (core.current)))
            (T.await #(core.stop_wait workspace job))
            (tasks.update task "After" "")
            (T.await #(core.refresh workspace))
            (assert (T.has workspace.path :-after) (T.said))
            (T.write (.. workspace.path :/new.txt) [:new])
            (T.await #(core.stop_wait workspace (T.start workspace)))
            (T.finish workspace "Commit and merge")
            (assert (vim.uv.fs_stat (.. repository.root :/new.txt)))
            (T.await #(core.delete workspace))))))

    (T.case "a command in a directory that is gone says so"
      #(T.fails #(T.await #(core.run [:true] (.. T.temp :/gone))) "Directory is missing"))))

(T.issue :not-compiled
  (fn []
    (local root (.. T.temp :/plugin))
    (local log (.. T.temp :/log))
    (fn makefile [command] (T.write (.. root :/Makefile) [".PHONY: plugin" "plugin:" (.. "\t@" command)]))
    ;; What an editor that loads the plugin says.
    (fn load [?env]
      (let [argv [vim.v.progpath :--headless :-u :NONE :-i :NONE :--cmd "source plugin/taskbay.vim" "+messages" :+qa]
            result (: (vim.system argv {:cwd root :text true :env ?env}) :wait 20000)]
        (.. result.stdout result.stderr)))
    (fn compiled [] (length (vim.fn.readfile log)))
    (fn age [path] (assert (vim.uv.fs_utime (.. root path) 1000 1000)))
    (T.write (.. root :/plugin/taskbay.vim) (vim.fn.readfile (.. T.plugin :/plugin/taskbay.vim)))
    (T.write (.. root :/fnl/taskbay/init.fnl) [""])
    (T.write log [])

    (T.case "a plugin that cannot be compiled says why"
      (fn []
        (makefile "echo no fennel here >&2; exit 1")
        (let [text (load)]
          (assert (and (T.has text "Cannot compile taskbay.nvim") (T.has text "no fennel here")) text))
        (let [text (load {:PATH :/nowhere})]
          (assert (T.has text "make is not installed") text))))

    (T.case "it is compiled at startup once, and again after an update"
      (fn []
        (makefile (.. "mkdir -p lua; echo >> " log "; touch lua/.compiled"))
        (let [text (load)]
          (assert (T.has text "Compiled taskbay.nvim") text))
        (let [text (load)]
          (assert (not (T.has text :taskbay)) text))
        (assert (= 1 (compiled)))
        (age :/lua/.compiled)
        (load)
        (assert (= 2 (compiled)))))))

(T.done "taskbay environment: Git variables, configuration, leftover processes, reboot, full disk")
