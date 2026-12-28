(local T ((require :lib) {:name :git}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))

;; #28: background git status in core.refresh must not take index.lock and race with git add/commit.
(T.issue 28
  (fn []
    (local repository (T.create_repository :repo {:tracked.txt [:initial]}))
    (T.root repository.root)

    (T.case "core.refresh does not lock the index during concurrent git writes"
      (fn []
        (local workspace (T.prepare repository "Status lock race"))
        (local tracked (.. workspace.path "/tracked.txt"))
        (local gitdir (T.git workspace.path :rev-parse "--path-format=absolute" :--git-dir))
        (var lock-seen false)
        (local watcher (assert (vim.uv.new_fs_event)))
        (assert (watcher:start gitdir {}
                               (fn [_ filename]
                                 (when (= :index.lock filename) (set lock-seen true)))))
        ;; Touch mtime without changing contents so git status has a stat-cache update to write if
        ;; locks are allowed.
        (let [now (+ (os.time) 10)]
          (assert (vim.uv.fs_utime tracked now now)))
        (T.await #(core.refresh workspace))
        (watcher:stop)
        (watcher:close)
        (assert (not lock-seen) "core.refresh must not create index.lock")
        ;; Trigger TabEnter-driven background refresh right before synchronous git add/commit.
        (core.setup)
        (for [i 1 5]
          (core.open workspace)
          (T.write tracked [(.. "edit " i)])
          (T.git workspace.path :add :tracked.txt)
          (T.git workspace.path :commit :-q :-m (.. "Edit " i))
          (vim.cmd.tabnew)
          (vim.cmd.tabclose))
        (assert (vim.wait 3000 #(not workspace.refreshing) 10))))))

;; #68: a worktree rename keeps edits typed into one of its files while Git moves it.
(T.issue 68
  (fn []
    (local repository (T.create_repository :repo))
    (T.faults [:git])

    (fn retitle [{: root} task title]
      (tasks.update (vim.tbl_extend :force task {:task_root root}) title ""))

    (T.case "edits made during the move stay in the buffer, unsaved"
      (fn []
        (local task (tasks.create repository "Old title"))
        (local workspace (T.await #(core.prepare repository task :HEAD true)))
        (local buf (T.edit (.. workspace.path "/README.md")))
        (retitle repository task "New title")
        (set vim.env.TASKBAY_SLOW "git worktree move=800ms")
        (var done false)
        (var moving false)
        (local system vim.system)
        (local restore (T.stub vim :system
                               (fn [argv ...]
                                 (when (vim.tbl_contains argv :move) (set moving true))
                                 (system argv ...))))
        (core.task (fn []
                     (core.refresh workspace)
                     (set done true)))
        (assert (vim.wait 10000 #moving 5) "Git must start the move")
        (restore)
        (vim.api.nvim_buf_set_lines buf -1 -1 false ["typed during the move"])
        (assert (vim.wait 10000 #done 20))
        (set vim.env.TASKBAY_SLOW nil)
        (assert (workspace.path:find "1%-new%-title$") (.. "The worktree must move: " workspace.path))
        (assert (= (.. workspace.path "/README.md") (vim.api.nvim_buf_get_name buf))
                "The buffer must follow the move")
        (assert (and (. vim.bo buf :modified)
                     (= "typed during the move" (. (vim.api.nvim_buf_get_lines buf -2 -1 false) 1)))
                "The edit must survive")
        (assert (: (table.concat T.messages "\n") :find "Kept unsaved changes" 1 true)
                "The user must be told")))

    (T.case "a failing buffer update during rename reports a warning and still updates other buffers"
      (fn []
        (local repo2 (T.create_repository :repo2 {:README.md ["# repo2"] :other.txt [:other]}))
        (local (ws task) (T.prepare repo2 "First title"))
        (local readme (T.edit (.. ws.path "/README.md")))
        (local other (T.edit (.. ws.path "/other.txt")))
        ;; Pre-create a buffer already named after the destination of README.md so renaming readme
        ;; raises E95.
        (local expected-path (.. (vim.fs.dirname ws.path) "/1-second-title"))
        (vim.api.nvim_buf_set_name (vim.api.nvim_create_buf false true) (.. expected-path "/README.md"))
        (set T.messages [])
        (retitle repo2 task "Second title")
        (T.await #(core.refresh ws))
        (assert (= expected-path ws.path) (.. "The worktree must move: " ws.path))
        (assert (T.notified (.. "Cannot update the buffer of " expected-path "/README.md"))
                (.. "A failed buffer update must warn: " (table.concat T.messages "\n")))
        (assert (= (.. expected-path "/other.txt") (vim.api.nvim_buf_get_name other))
                "Other buffers must still update to the new worktree path")
        (assert (not= (.. expected-path "/README.md") (vim.api.nvim_buf_get_name readme))
                "The blocked buffer stays on its old name")))))

;; #88: the tabline's branch comes from the HEAD file; Git is asked only when that names none.
(T.issue 88
  (fn []
    (local repo (. (T.create_repository :repo) :root))

    ;; core.branch(dir) and how many processes it started.
    (fn branch [dir]
      (var spawned 0)
      (let [system vim.system]
        (set vim.system (fn [...]
                          (set spawned (+ 1 spawned))
                          (system ...)))
        (let [(ok name) (pcall core.branch dir)]
          (set vim.system system)
          (assert ok name)
          (values name spawned))))

    (T.case "a branch is read without Git and a checkout shows at once"
      (fn []
        (let [(name spawned) (branch repo)]
          (assert (and (= :main name) (= 0 spawned)) name))
        (T.git repo :switch :-q :-c :feature/one)
        (let [(name spawned) (branch repo)]
          (assert (and (= :feature/one name) (= 0 spawned)) name))))

    (T.case "a detached HEAD, a linked worktree and a reftable repository ask Git"
      (fn []
        (T.git repo :checkout :-q :--detach)
        (let [(name spawned) (branch repo)]
          (assert (and (= name (T.git repo :rev-parse :--short :HEAD)) (= 2 spawned)) name))
        (assert (= 0 (select 2 (branch repo))) "Git's answer is kept")
        (let [linked (.. T.temp :/linked)]
          (T.git repo :worktree :add :-q :-b :side linked)
          (assert (= :side (branch linked))))
        (T.git T.temp :init :-q :-b :tables :--ref-format=reftable :reftable)
        (assert (= :tables (branch (.. T.temp :/reftable))))))

    (T.case "outside Git there is no branch" #(assert (= nil (branch T.temp))))))

;; #89: refreshing a task whose worktree already has its name only counts the changed files.
(T.issue 89
  (fn []
    (local repo (T.create_repository :repo))
    (local (workspace task) (T.prepare repo "First title"))

    ;; The Git commands a refresh runs.
    (fn refresh []
      (let [commands []
            run core.run
            restore (T.stub core :run (fn [argv ...]
                                        (table.insert commands (table.concat argv " "))
                                        (run argv ...)))]
        (T.await #(core.refresh workspace))
        (restore)
        commands))

    (T.case "a named worktree is refreshed with git status alone"
      (fn []
        (let [commands (refresh)]
          (assert (and (= 1 (length commands)) (: (. commands 1) :find " status " 1 true))
                  (vim.inspect commands)))))

    (T.case "a new title still renames the worktree and its branch"
      (fn []
        (T.write (.. repo.root :/.tasks/ task.task_file) ["# Second title" "" ""])
        (refresh)
        (assert (= :1-second-title (vim.fs.basename workspace.path)) workspace.path)
        (assert (= :task/1-second-title (T.git workspace.path :branch :--show-current)))
        (assert (= 1 (length (refresh))))))))

;; #92: worktree_setup prepares each new worktree once, before its agent starts.
(T.issue 92
  (fn []
    (local repository (T.create_repository :repo {:.gitignore [:.env :runs]}))
    (core.setup)
    (T.write (.. repository.root :/.env) [:SECRET=1])

    (T.case "a failed setup starts no agent and runs again on the next start"
      (fn []
        (T.configure {:worktree_setup "echo no network; exit 3"})
        (local workspace (T.prepare repository :Setup))
        (fn pending? [] (. (T.saved workspace) :setup_pending))
        (fn start-and-stop [check]
          (let [job (T.start workspace)]
            (check)
            (assert (T.await #(core.stop_wait workspace job)))))
        (assert (pending?))
        (T.fails (fn [] (T.await #(core.start workspace))) "Worktree setup failed (exit code 3)")
        (assert (and (not (. core.jobs workspace.id)) (pending?)))

        (T.configure {:worktree_setup "cp \"$TASKBAY_ROOT/.env\" . && echo run >> runs"})
        (start-and-stop (fn []
                          (assert (= :SECRET=1 (. (vim.fn.readfile (.. workspace.path :/.env)) 1))
                                  "Ignored files reach the worktree")
                          (assert (not (pending?)))))
        (start-and-stop #(assert (= 1 (length (vim.fn.readfile (.. workspace.path :/runs))))
                                 "A resumed agent needs no second setup"))))

    (T.case "a setup that hangs is reported as timed out"
      (fn []
        (let [workspace (T.prepare repository :Hangs)
              long core.long]
          (T.configure {:worktree_setup "exec sleep 20"})
          (set core.long 100)
          (let [(ok err) (pcall T.await #(core.start workspace))]
            (set core.long long)
            (assert (and (not ok) (: (tostring err) :find "timed out" 1 true)) (tostring err))))))))

;; #54: worktrees and branches are named <number>-<slugified title> and follow title changes.
(T.issue 54
  (fn []
    (local repository (T.open_repository))
    (local worktrees (core.real (.. repository.root :-worktrees)))

    (fn prepare [title ?reuse]
      (let [task (tasks.create repository title)]
        (T.await #(core.prepare repository task :main ?reuse))))

    (fn next-number [] (+ (length (tasks.list repository)) 1))
    (fn refresh [workspace] (T.await #(core.refresh workspace)))
    (fn branch-of [path] (vim.trim (T.git path :branch :--show-current)))
    (fn stop [workspace job] (T.await #(core.stop_wait workspace job)))
    (fn session-header [workspace]
      (vim.json.decode (. (vim.fn.readfile workspace.session_file "" 1) 1)))

    (fn update-title [workspace title]
      (tasks.update workspace title (. (tasks.get workspace) :body)))

    (fn retitle [workspace title]
      (update-title workspace title)
      (refresh workspace))

    ;; Where a workspace numbered number and titled with this slug belongs.
    (fn worktree [number slug] (.. worktrees "/" number "-" slug))
    (fn task-branch [number slug] (.. "task/" number "-" slug))

    (T.case "new worktrees start with the task number, then the title"
      (fn []
        (local a (prepare "Add a Farewell function!"))
        (assert (and (= (.. worktrees "/1-add-a-farewell-function") a.path)
                     (= :task/1-add-a-farewell-function a.branch))
                a.path)
        (assert (= a.branch (branch-of a.path)))
        (local long (prepare (string.rep "Very long title " 6)))
        (assert (= :2-very-long-title-very-long-title-very-lon (vim.fs.basename long.path)) long.path)
        (T.configure {:remote_enabled true})
        (local github {:source :github
                       :host :github.com
                       :repo :test/repo
                       :root repository.root
                       :common repository.common})
        (local issue
               (T.await #(core.prepare github {:number 1 :title "Add a farewell function"} :main)))
        (T.configure {:remote_enabled false})
        (assert (and (= (.. worktrees "/1-add-a-farewell-function-2") issue.path)
                     (= :issue/1-add-a-farewell-function-2 issue.branch))
                (.. "A name taken by another task gets a numbered suffix: " issue.path))))

    (T.case "a title change moves the worktree, branch, tab, buffers and agent session"
      (fn []
        (local ws (prepare "Greeting tests"))
        (local old ws.path)
        (core.open ws)
        (T.write (.. old "/notes.txt") [:kept])
        (T.edit (.. old "/notes.txt"))
        (local buf (vim.api.nvim_get_current_buf))
        (local job (T.start ws))
        (retitle ws "Cover greet with pytest")
        (assert (= old ws.path) "A running agent keeps its worktree in place")
        (assert (stop ws job))
        (assert (vim.wait 5000 #(and (not= old ws.path) (not ws.renaming)) 10) (T.said))
        (assert (and (= (worktree ws.number :cover-greet-with-pytest) ws.path)
                     (not (vim.uv.fs_stat old)))
                ws.path)
        (assert (and (= (task-branch ws.number :cover-greet-with-pytest) ws.branch)
                     (= ws.branch (branch-of ws.path))))
        (assert (and (= ws.path (. (T.saved ws) :path)) (= old (. (T.saved ws) :moved_from))))
        (assert (and (= (.. ws.path "/notes.txt") (vim.api.nvim_buf_get_name buf))
                     (not (. vim.bo buf :modified))))
        (vim.api.nvim_buf_call buf #(vim.cmd "silent write")) ; plain :w still works
        (assert (= ws.path (core.real (vim.fn.getcwd -1 0))) "The task tab follows the worktree")
        (assert (= ws.path (. (session-header ws) :cwd))
                "The saved session resumes in the new worktree")
        (local resumed (T.start ws))
        (assert (vim.tbl_contains resumed.argv :--session))
        (assert (vim.wait 3000
                          #(not= nil (: (T.received ws) :find (.. "worktree moved from " old) 1 true))
                          10)
                "The resumed agent is told about the move")
        (assert (vim.wait 1000 #(= nil (. (T.saved ws) :moved_from)) 10))
        (assert (stop ws resumed))
        (vim.cmd :tabonly!)))

    (T.case "unsaved files, another editor and adopted worktrees keep their place"
      (fn []
        (vim.cmd.tabnew)
        (local ws (prepare "Unsaved work"))
        (local old ws.path)
        (T.edit (.. old "/draft.txt"))
        (vim.api.nvim_buf_set_lines 0 0 -1 false [:unsaved])
        (retitle ws "Renamed while unsaved")
        (assert (= old ws.path) "Unsaved changes under the worktree defer the rename")
        (vim.cmd "silent write")
        (T.owner ws :live)
        (refresh ws)
        (assert (= old ws.path) "Another editor's agent defers the rename")
        (vim.fn.delete (.. (core.directory ws) "/owner.json"))
        (refresh ws)
        (assert (= (worktree ws.number :renamed-while-unsaved) ws.path) ws.path)
        (vim.cmd :bwipeout!)

        (local elsewhere (.. T.temp "/elsewhere"))
        (local n (next-number))
        (T.git repository.root :worktree :add :-q :-b (.. "task/" n) elsewhere :main)
        (local adopted (prepare :Adopted true))
        (refresh adopted)
        (assert (and (= (core.real elsewhere) adopted.path) (= (.. "task/" n) adopted.branch))
                "Worktrees outside <repo>-worktrees are left where the user put them")))

    (T.case "a rename keeps what the agent wrote over a stale, unmodified buffer"
      (fn []
        (local ws (prepare "Stale buffer"))
        (fn stale [] (.. ws.path "/stale.txt"))
        (vim.cmd.tabnew)
        (T.write (stale) [:original])
        (T.edit (stale))
        (local buf (vim.api.nvim_get_current_buf))
        (vim.cmd.enew)
        (T.write (stale) ["agent edit"])
        (retitle ws "Fresh buffer")
        (assert (vim.wait 5000
                          #(and (not ws.renaming) (: (vim.fs.basename ws.path) :find :fresh 1 true))
                          10)
                ws.path)
        (assert (= "agent edit" (. (vim.fn.readfile (stale)) 1))
                "The agent's edit must survive the rename")
        (assert (and (= (stale) (vim.api.nvim_buf_get_name buf))
                     (= "agent edit" (. (vim.api.nvim_buf_get_lines buf 0 -1 false) 1))
                     (not (. vim.bo buf :modified)))
                "The stale buffer is reloaded under its new name")))

    (T.case "a rename whose session cannot be updated still saves the new path"
      (fn []
        (local ws (prepare "Session stays"))
        (local job (T.start ws))
        (assert (stop ws job))
        (assert (vim.wait 3000 #(not= nil ws.session_file) 10) "The agent reports its session")
        (local old ws.path)
        (local restore
               (let [write core.write]
                 (T.stub core :write (fn [path ...]
                                       (if (= path ws.session_file)
                                           (error "read-only session" 0)
                                           (write path ...))))))
        (retitle ws "Session moved")
        (assert (vim.wait 5000 #(and (not= old ws.path) (not ws.renaming)) 10) (T.said))
        (restore)
        (assert (= ws.path (. (T.saved ws) :path)) "The saved path follows the moved worktree")
        (assert (: (T.said) :find "agent session was not updated: read-only session" 1 true)
                (T.said))))

    (T.case "worktrees and branches with the old names are migrated"
      (fn []
        (let [n (next-number)
              path (.. repository.root "-worktrees/task-" n)]
          (T.git repository.root :worktree :add :-q :-b (.. "task/" n) path :main)
          (let [old (prepare "Old style" true)]
            (assert (and (= (.. worktrees "/task-" n) old.path) (= (.. "task/" n) old.branch)))
            (refresh old)
            (assert (and (= (worktree n :old-style) old.path)
                         (= (task-branch n :old-style) old.branch)
                         (= old.branch (branch-of old.path))))))
        (let [n (next-number)]
          (T.git repository.root :branch (.. "task/" n))
          (let [task (tasks.create repository "Branch only")]
            (T.fails #(T.await #(core.prepare repository task :main))
                     (.. "Branch already exists: task/" n))
            (let [adopted (T.await #(core.prepare repository task :main true))]
              (assert (and (= (task-branch n :branch-only) adopted.branch)
                           (= (worktree n :branch-only) adopted.path))))))))

    (T.case "a failed move restores the branch name"
      (fn []
        (local ws (prepare "Move fails"))
        (T.faults [:git])
        (set vim.env.TASKBAY_FAIL "git worktree move")
        (retitle ws "Never moved")
        (set vim.env.TASKBAY_FAIL nil)
        (assert (and (= (worktree ws.number :move-fails) ws.path)
                     (= (task-branch ws.number :move-fails) ws.branch)
                     (= ws.branch (branch-of ws.path))))
        (assert (T.notified "Cannot rename") (T.said))
        (refresh ws)
        (assert (= (worktree ws.number :never-moved) ws.path) "The next refresh retries")))

    (T.case "edge cases: exhausted names, stuck renames and foreign sessions"
      (fn []
        (let [n (next-number)]
          (for [i 1 100]
            (vim.fn.mkdir (.. (worktree n :crowded) (if (< 1 i) (.. "-" i) "")) :p))
          (T.fails #(prepare :Crowded) (.. "No free worktree name for " n :-crowded)))

        (local ws (prepare "Foreign session"))
        (set ws.session_file (.. T.temp "/foreign.jsonl"))
        (T.write ws.session_file [(vim.json.encode {:type :session :cwd :/elsewhere})])
        (retitle ws "Moved anyway")
        (assert (= (worktree ws.number :moved-anyway) ws.path) ws.path)
        (assert (= :/elsewhere (. (session-header ws) :cwd))
                "A session started elsewhere is left alone")

        (local restore (T.stub core :sleep #nil))
        (set ws.renaming true)
        (T.fails #(core.start ws) "worktree rename did not finish")
        (set ws.renaming nil)
        (restore)))

    (T.case "a refresh during another refresh's move counts the moved worktree"
      (fn []
        (local ws (prepare "Racing refresh"))
        (T.write (.. ws.path "/changed.txt") [:new])
        (update-title ws :Raced)
        (local restore
               (let [run core.run]
                 (T.stub core :run (fn [argv ...]
                                     (when (= :move (. argv 4)) (core.sleep 200))
                                     (run argv ...)))))
        (core.task #(core.refresh ws))
        (assert (vim.wait 3000 #ws.renaming 5) "The first refresh is moving the worktree")
        (set ws.files nil)
        (refresh ws)
        (restore)
        (assert (and (= (worktree ws.number :raced) ws.path) (= 1 ws.files))
                (vim.inspect [ws.path ws.files]))))))

(T.issue :killed-rename
  (fn []
    (local repository (T.open_repository))

    ;; Rename the worktree of a new task as an editor does that is killed before it saves the names.
    (fn killed [title moved?]
      (let [workspace (T.prepare repository title)
            path (.. (vim.fs.dirname workspace.path) :/ workspace.number :-renamed)]
        (T.git repository.root :branch :-m workspace.branch (.. :task/ workspace.number :-renamed))
        (when moved? (T.git repository.root :worktree :move workspace.path path))
        workspace))

    (T.case "a task whose branch was renamed can be finished"
      (fn []
        (let [workspace (killed "Branch only" false)]
          (T.finish workspace "Commit and merge")
          (assert workspace.finished))))

    (T.case "a task whose worktree was moved is found again, with its conversation"
      (fn []
        (let [workspace (T.prepare repository "Moved too")
              job (T.start workspace)]
          (T.await #(core.stop_wait workspace job))
          (let [old-path workspace.path
                path (.. (vim.fs.dirname old-path) :/ workspace.number :-elsewhere)]
            (T.git repository.root :worktree :move old-path path)
            (T.await #(core.refresh workspace))
            (assert (vim.uv.fs_stat workspace.path) "The worktree must be found")
            (assert (= workspace.path (. (T.saved workspace) :path)))
            (T.await #(core.stop_wait workspace (T.start workspace)))
            (T.await #(core.delete workspace))
            (assert (= nil (vim.uv.fs_stat workspace.path)) "Delete must remove the moved worktree")))))

    (T.case "a moved worktree goes when its task is deleted, and other branches are not taken"
      (fn []
        (let [workspace (killed "Deleted" true)]
          (T.await #(core.delete workspace))
          (assert (not (T.has (T.git repository.root :worktree :list) (.. "/" workspace.number :-renamed)))))
        (let [workspace (T.prepare repository "Other branch")]
          (T.git workspace.path :switch :-qc :mine)
          (T.fails #(T.await #(core.validate workspace)) "Worktree branch changed"))))))

(T.done "regressions: git (#28, #68, #88, #89, #92, #54)")
