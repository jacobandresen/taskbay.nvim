;; The task workspaces and their agents: settings, Git, saved state, worktrees, agent runs and
;; finishing. Everything that waits runs in a coroutine (M.task).
(local M {:workspaces {} :jobs {}})
(local tasks (require :taskbay.store))
(local uv vim.uv)
(local token (: (vim.fn.sha256 (.. (tostring (uv.hrtime)) ":" (vim.fn.getpid))) :sub 1 24))
(fn random-id [size] (: (vim.fn.sha256 (.. token (tostring (uv.hrtime)))) :sub 1 size))
(var initialized false)
(var loaded false)
(var opening false)
;; Whether the window focus last left was a float (the panel, a picker, a prompt).
(var left-float false)

(fn floating [win] (not= "" (. (vim.api.nvim_win_get_config win) :relative)))
(set M.floating floating)

;; An Ex command on a path, taken literally (no backtick shell commands, no %, # or $VAR).
(fn M.with_path [cmd path]
  (vim.api.nvim_cmd {: cmd :args [path] :magic {:file false :bar false}} {}))

(fn tcd [path] (M.with_path :tcd path))

(fn M.notify [message ?level]
  (vim.notify message (or ?level vim.log.levels.ERROR) {:title :Taskbay}))

(fn M.info [message] (M.notify message vim.log.levels.INFO))
(fn M.warn [message] (M.notify message vim.log.levels.WARN))

;; An autocommand; its callback's value is dropped, as a true one would delete the autocommand.
(fn M.on [event opts callback]
  (set opts.callback (fn [args]
                       (callback args)
                       nil))
  (vim.api.nvim_create_autocmd event opts))

;; LazyVim caches the root of each buffer: a new task tab or a moved worktree makes it stale.
(fn forget-roots []
  (when (and _G.LazyVim (= :table (type LazyVim.root))) (set LazyVim.root.cache {})))

;; The buffer named path (literally, without bufnr()'s file-pattern matching), or -1.
(fn M.find_buffer [path]
  (or (: (vim.iter (vim.api.nvim_list_bufs)) :find #(= path (vim.api.nvim_buf_get_name $))) -1))

;; Name buf after path (a literal path) without making its old name the alternate file.
(fn M.rename_buffer [buf path]
  (let [existing (M.find_buffer path)]
    (when (and (<= 0 existing) (not= existing buf) (not (vim.api.nvim_buf_is_loaded existing)))
      (vim.api.nvim_buf_delete existing {:force true})))
  (vim.api.nvim_buf_call buf #(vim.cmd (.. "silent keepalt file " (vim.fn.fnameescape path)))))

;; A task's short reference: "repo/3" for a local task, "repo#3" for an issue; short drops the
;; repository's owner ("owner/repo#3" reads "repo#3").
(fn M.ref [workspace ?short]
  (.. (if ?short (vim.fs.basename workspace.repo) workspace.repo)
      (if (= :local workspace.source) "/" "#") workspace.number))

(fn main-tab-current? []
  (= (vim.api.nvim_get_current_tabpage) (M.main_tab)))

;; The main tab never works in a task's worktree.
(fn sync-tab []
  (when (and (not (M.current)) (main-tab-current?))
    (let [cwd (uv.fs_realpath (vim.fn.getcwd))
          home (and cwd (M.home cwd))]
      (when (and home (not= home cwd)) (tcd home)))))

;; Keys taskbay maps (setup) and names in its hints; settings.keys overrides any of them.
(local default-keys {:panel :<leader>aw
                     :new :<leader>an
                     :agent :<leader>ap
                     :toggle :<F6>
                     :quit :<leader>aq
                     :stop :<leader>ax
                     :remote :<leader>aG
                     :task :<leader>av
                     :send :<leader>as
                     :revise :<leader>ae
                     :publish :<leader>aP})

(fn default-settings []
  {:max_agents 3
   ;; the issue tracker driver: taskbay.remotes.<remote>
   :remote :github
   :remote_enabled false
   ;; "local", "pr", or "ask" (PR only when remote_enabled and a GitHub remote exist)
   :finish_mode :ask
   ;; a shell command that must pass in the worktree before a task is merged or pushed
   :finish_check nil
   ;; a shell command run once in each new worktree, before its agent starts
   :worktree_setup nil
   ;; the coding agent driver: taskbay.agents.<agent>
   :agent :pi
   ;; true: at startup in a Git repository, the main tab shows its agent
   :startup_agent false
   :state_dir (.. (vim.fn.stdpath :state) :/taskbay)})

;; value when it is a string: decoded JSON may hold anything, null (vim.NIL) included.
(fn M.text [value] (when (= :string (type value)) value))

(fn filled-string? [value]
  (and (= :string (type value)) (not= "" (vim.trim value))))

(fn check-setting [valid name wanted]
  (assert valid (.. "taskbay." name " must be " wanted)))

(fn M.settings []
  (let [user (if (= nil vim.g.taskbay) {} vim.g.taskbay)]
    (assert (= :table (type user)) "vim.g.taskbay must be a table")
    (let [settings (vim.tbl_extend :force (default-settings) user)]
      (check-setting (or (= nil settings.keys) (= :table (type settings.keys))) :keys "a table")
      (set settings.keys (vim.tbl_extend :force default-keys (or settings.keys {})))
      (each [name (pairs default-keys)]
        (let [key (. settings.keys name)]
          (check-setting (and (= :string (type key)) (not= "" key)) (.. "keys." name)
                         "a non-empty key string")))
      (check-setting (and (= :number (type settings.max_agents)) (<= 1 settings.max_agents)
                          (= 0 (% settings.max_agents 1)))
                     :max_agents "a positive integer")
      (each [_ name (ipairs [:remote_enabled :startup_agent])]
        (check-setting (= :boolean (type (. settings name))) name "a boolean"))
      (check-setting (vim.tbl_contains [:local :pr :ask] settings.finish_mode) :finish_mode
                     "'local', 'pr', or 'ask'")
      (each [_ name (ipairs [:finish_check :worktree_setup])]
        (let [command (. settings name)]
          (check-setting (or (= nil command) (filled-string? command)) name "a shell command")))
      (check-setting (and (filled-string? settings.state_dir)
                          (not= "/" (vim.trim settings.state_dir)))
                     :state_dir "a non-empty directory path")
      settings)))

(fn M.remote [] (tasks.remote (. (M.settings) :remote)))

;; Tracker commands stay available everywhere but explain themselves when the
;; integration is off: one actionable hint instead of a deep assert.
(fn M.require_remote []
  (if (. (M.settings) :remote_enabled) true
      (do
        (M.warn (.. "The " (. (M.remote) :title) " integration is disabled; press "
                    (M.key :remote) " to enable it (or :TaskbayRemote / :TaskbayImport!)"))
        false)))

;; A configured key as hints show it: "<leader>aw" with a Space leader reads "Space a w".
(fn M.key [name]
  (let [mapleader (or vim.g.mapleader "\\")
        leader (if (= " " mapleader) :Space mapleader)
        words []]
    (var lhs (. (M.settings) :keys name))
    (while (not= "" lhs)
      (case (lhs:match "^<([^>]+)>")
        special (do
                  (table.insert words (if (= :leader (special:lower)) leader special))
                  (set lhs (lhs:sub (+ 3 (length special)))))
        _ (let [char (vim.fn.strcharpart lhs 0 1)]
            (table.insert words char)
            (set lhs (lhs:sub (+ 1 (length char)))))))
    (table.concat words " ")))

(fn M.agent []
  (let [name (. (M.settings) :agent)]
    (assert (and (= :string (type name)) (name:match "^[%w_]+$"))
            (.. "Unknown agent: " (tostring name)))
    (let [(ok driver) (pcall require (.. :taskbay.agents. name))]
      (assert (and ok (= :table (type driver))) (.. "Unknown agent: " name))
      driver)))

(fn M.clean [text]
  (pick-values 1 (: (tostring (or text "")) :gsub "[%z\1-\31\127]" " ")))

;; err without the "…/lua/taskbay/x.lua:12: " position assert and error put in front.
(fn M.plain_error [err]
  (pick-values 1 (: (tostring err) :gsub "^[^\n]-/lua/taskbay/[%w_/]+%.lua:%d+: " "")))

;; Resume a task coroutine; errors surface as a notification instead of crashing.
(fn resume [thread ...]
  (case (coroutine.resume thread ...)
    (false err) (M.notify (M.plain_error err))))

(fn M.task [work]
  (let [thread (coroutine.create work)]
    (resume thread)
    thread))

;; Runs work while busy[key] is set; a second call meanwhile raises message instead.
(fn M.serial [busy key message work]
  (assert (not (. busy key)) message)
  (tset busy key true)
  (let [(ok result) (pcall work)]
    (tset busy key nil)
    (when (not ok) (error result 0))
    result))

;; Waits for start to call the function it is given; returns what that was called with.
(fn await [start]
  (let [thread (coroutine.running)]
    ;; Through resume, so an error raised after the wait is shown like any other task error.
    (start (fn [value] (vim.schedule #(resume thread value))))
    (coroutine.yield)))

(fn M.sleep [ms]
  (let [thread (coroutine.running)]
    (vim.defer_fn #(resume thread) ms)
    (coroutine.yield)
    nil))

;; Polls done() every 50 ms, at most tries (default 600) times; true once it holds.
(fn wait-until [done ?tries]
  (or (faccumulate [held false _ 1 (or ?tries 600) &until held]
        (or (done) (do (M.sleep 50) false)))
      (done)))

;; timeout (ms, default 30 s) kills a hung command; commands that change repositories get longer:
;; a pre-commit hook or a large checkout killed half-way leaves locks and partial state behind.
(set M.long 600000)

;; Set in an editor that Git started (for a commit message) or that works on a bare dotfiles
;; repository, these point every Git command, whatever its directory, at that one repository.
(local repository-variables [:GIT_DIR :GIT_WORK_TREE :GIT_INDEX_FILE :GIT_COMMON_DIR :GIT_PREFIX
                             :GIT_OBJECT_DIRECTORY :GIT_NAMESPACE])

;; Runs start, which starts a process, without them.
(fn M.outside_git [start]
  (let [set-here (collect [_ name (ipairs repository-variables)] (values name (. vim.env name)))]
    (each [name (pairs set-here)] (tset vim.env name nil))
    (let [(ok result) (pcall start)]
      (each [name value (pairs set-here)] (tset vim.env name value))
      (if ok result (error result 0)))))

;; Detached from the terminal, and told so: Git and ssh fail rather than ask for a password over
;; Neovim's screen.
(fn M.run [argv cwd ?optional ?stdin ?timeout]
  (assert (coroutine.running) "Taskbay commands must run inside task()")
  (assert (or (not cwd) (uv.fs_stat cwd)) (.. "Directory is missing: " (tostring cwd)))
  (let [opts {: cwd :timeout (or ?timeout 30000) :stdin ?stdin :detach true :env {:GIT_TERMINAL_PROMPT :0}}
        result (await (fn [done] (M.outside_git #(vim.system argv opts done))))]
    (when (and (not= 0 result.code) (not ?optional))
      (error (: "%s failed (%d): %s" :format (. argv 1) result.code
                (vim.trim (or result.stderr result.stdout "")))
             0))
    result))

;; A prompt's first line is the title of the menu; the rest shows above the choices.
(fn M.choose [items prompt]
  (let [[title & details] (vim.split (vim.trim prompt) "\n")
        details (vim.tbl_filter #(not= "" $) details)]
    (await #((. (require :taskbay.picker) :select) title details items $))))

;; Whether the user picks action rather than Cancel.
(fn M.confirm [action prompt] (= action (M.choose [:Cancel action] prompt)))

(fn M.input [prompt ?default]
  (await #(vim.ui.input {: prompt :default ?default} $)))

(fn git-with [?timeout]
  (fn [root ...]
    (. (M.run (vim.list_extend [:git :--no-pager] [...]) root false nil ?timeout) :stdout)))

(local git (git-with))
(local git-long (git-with M.long))
(set M.git git)

(fn git-ok? [root ...]
  (= 0 (. (M.run (vim.list_extend [:git] [...]) root true) :code)))

;; The records of a Git command run with -z.
(fn records [output] (vim.split output "\0" {:plain true :trimempty true}))

;; Runs a shell command from the settings in the task's worktree, with the main checkout in
;; $TASKBAY_ROOT. Returns nil when it passes, else why it failed and the last lines of its output.
;; The output goes to a file: a pipe stays open, and the command unfinished, for as long as a process
;; it left in the background runs.
(fn shell [command workspace]
  (let [root (or (M.checkout_of workspace) "")
        log (vim.fn.tempname)
        result (M.run [:env (.. :TASKBAY_ROOT= root) :sh :-c (.. "exec >\"$0\" 2>&1\n" command) log]
                      workspace.path true nil M.long)
        written (if (uv.fs_stat log) (vim.fn.readfile log "" -200) [])]
    (uv.fs_unlink log)
    (when (not= 0 result.code)
      (let [output (pick-values 1 (: (table.concat written "\n") :gsub "\27%[[%d;?]*%a" ""))
            lines (vim.split (vim.trim output) "\r?\n")
            tail (vim.tbl_map M.clean (vim.list_slice lines (math.max 1 (- (length lines) 14))))]
        (values (if (= 124 result.code) "timed out" (.. "exit code " result.code))
                (table.concat tail "\n"))))))

(fn M.real [path]
  (case (uv.fs_realpath path)
    canonical canonical
    (_ err) (let [parent (vim.fs.dirname path)]
              (assert (not (uv.fs_lstat path))
                      (.. "Cannot resolve path " path ": " (tostring err)))
              (assert (and parent (not= parent path)) (.. "Cannot resolve path: " path))
              (vim.fs.joinpath (M.real parent) (vim.fs.basename path)))))

;; Whether the name (as given, not resolved) is root or below it.
(fn under? [name root]
  (or (= name root) (= (.. root "/") (name:sub 1 (+ 1 (length root))))))

(fn M.inside [path root]
  (under? (M.real path) (M.real root)))

;; The file buffers (buftype "") named under root, loaded or not.
(fn file-buffers [root]
  (vim.tbl_filter #(and (= "" (. vim.bo $ :buftype)) (under? (vim.api.nvim_buf_get_name $) root))
                  (vim.api.nvim_list_bufs)))

;; The task of a tab (default: the current one).
(fn M.current [?tab]
  (. M.workspaces (or (. vim.t (or ?tab 0) :taskbay_workspace) "")))

;; The task whose text or issue draft the current buffer holds.
(fn M.buffer_target []
  (and vim.b.taskbay_task vim.b.taskbay_task.target))

;; The task the user is at: the tab's, else the buffer's.
(fn M.selected [] (or (M.current) (M.buffer_target)))

;; The workspace's agent while it runs.
(fn M.live_job [workspace]
  (let [job (. M.jobs workspace.id)]
    (when (and job (not job.exited)) job)))

;; The workspaces of a task (one per repository it was started in).
(fn M.workspaces_of [target]
  (let [id (tasks.identity target)]
    (vim.tbl_filter #(= id (tasks.identity $)) (vim.tbl_values M.workspaces))))

(fn tabs-of [workspace]
  (vim.tbl_filter #(= workspace.id (. vim.t $ :taskbay_workspace)) (vim.api.nvim_list_tabpages)))

;; The common Git directory of the repository holding path; nil outside Git.
(fn M.common [path]
  (case (. (vim.fs.find :.git {:upward true : path :limit 1}) 1)
    git-path (if (= :file (. (or (uv.fs_stat git-path) {}) :type))
                 ;; a linked worktree's .git points at the main checkout
                 (let [named (-> (or (. (vim.fn.readfile git-path "" 1) 1) "")
                                 (: :gsub "^gitdir:%s*" "")
                                 (: :gsub "%s+$" ""))
                       ;; Relative (worktree.useRelativePaths) from the .git file's own directory.
                       gitdir (if (= "/" (named:sub 1 1)) named
                                  (.. (vim.fs.dirname git-path) "/" named))]
                   (M.real (or (gitdir:match "^(.*)/worktrees/[^/]+") gitdir)))
                 (M.real git-path))))

;; The main checkout of a common Git directory (its primary worktree, where no task runs); nil for a
;; bare repository or outside Git.
(fn M.main_checkout [common]
  (when (and common (= :.git (vim.fs.basename common))) (vim.fs.dirname common)))

;; The main checkout of a task's repository.
(fn M.checkout_of [workspace]
  (or (M.main_checkout workspace.common) workspace.task_root))

;; Where an agent outside task tabs works for root: the main checkout instead of a task's worktree,
;; else root itself (the main checkout, or a worktree of the user's own).
(fn M.home [root]
  (or (accumulate [home nil _ workspace (pairs M.workspaces) &until home]
        (case (pcall M.inside root workspace.path)
          (true true) (or (M.main_checkout workspace.common) root)))
      root))

;; Git's trimmed output in dir, waited for (not long: the editor stands still): for redraws and checks
;; outside task(). nil when it fails; raises when git cannot run at all.
(fn git-now [dir ...]
  (let [argv [:git :-C dir ...]
        result (: (M.outside_git #(vim.system argv {:text true})) :wait 5000)]
    (when (= 0 result.code) (vim.trim result.stdout))))

;; The branch the HEAD file of a main checkout names; nil when only Git can tell.
(fn head-branch [dir]
  (case (io.open (.. dir :/.git/HEAD))
    head (let [name (: (or (head:read :*l) "") :match "^ref: refs/heads/(.+)$")]
           (head:close)
           (when (not= :.invalid name) name))))

;; The branch checked out in dir (its short commit when detached); nil outside Git. The tabline asks
;; often, so the main checkout's HEAD file answers without starting Git. Otherwise (detached, a linked
;; worktree, or a reftable repository, whose HEAD names ".invalid") Git does, kept two seconds.
(local branches {})

(fn M.branch [dir]
  (or (head-branch dir)
      (let [cached (. branches dir)]
        (if (and cached (< (- (uv.now) cached.at) 2000))
            cached.name
            (let [name (or (git-now dir :symbolic-ref :--short :-q :HEAD)
                           (git-now dir :rev-parse :--short :HEAD))]
              (tset branches dir {: name :at (uv.now)})
              name)))))

;; The main tab: the first tab that is no task's. Its agent is the standalone one, in the main checkout.
(fn M.main_tab []
  (: (vim.iter (vim.api.nvim_list_tabpages)) :find #(not (. vim.t $ :taskbay_workspace))))

;; Task tabs never stand alone: with the main tab closed, a new one opens first, in the main checkout
;; of the current task's repository, and the current tab stays current. Not while Neovim exits.
(fn restore-main-tab []
  (when (and (= vim.NIL vim.v.exiting) (not (M.main_tab)))
    (let [workspace (M.current)
          path (or (and workspace (M.checkout_of workspace))
                   (vim.fn.getcwd -1 -1))
          back (vim.api.nvim_get_current_tabpage)]
      (set opening true)
      (vim.cmd :0tabnew)
      (tcd path)
      (vim.api.nvim_set_current_tabpage back)
      (set opening false))))

;; Close every tab of workspace, keeping a main tab so Neovim never closes its last tab.
(fn close-tabs [workspace]
  (let [doomed (tabs-of workspace)]
    (when (< 0 (length doomed))
      (restore-main-tab) ; Neovim cannot close its last tab
      (each [_ tab (ipairs doomed)]
        (when (vim.api.nvim_tabpage_is_valid tab)
          (vim.api.nvim_cmd {:cmd :tabclose
                             :bang true
                             :range [(vim.api.nvim_tabpage_get_number tab)]}
                            {}))))))

;; Where the user works: the task tab's worktree, else LazyVim's root when LazyVim is
;; loaded, else the buffer's Git root, else the working directory (never a task worktree on the main tab).
(fn M.root []
  (case (M.current)
    workspace workspace.path
    _ (let [root (or (and _G.LazyVim (LazyVim.root)) (vim.fs.root 0 :.git) (vim.fn.getcwd))]
        (if (main-tab-current?) (M.home root) root))))

;; What of an overlong word goes on this line: a path breaks after a "/".
(fn word-head [word width]
  (let [head (vim.fn.strcharpart word 0 width)
        slash (head:match ".*()/")]
    (if (and slash (< 1 slash)) (head:sub 1 slash) head)))

;; text hard-wrapped to fit a notification: notifiers may draw them unwrapped and at most 40%
;; of the editor wide, so long lines would be cut off on small screens. Paths too long for a
;; line break after a "/".
(fn M.fit [text]
  (let [width (math.max 20 (- (math.floor (* vim.o.columns 0.4)) 2))
        fits? #(<= (vim.fn.strdisplaywidth $) width)
        out []]
    (each [_ paragraph (ipairs (vim.split text "\n" {:plain true}))]
      (var line "")
      (each [word (paragraph:gmatch "%S+")]
        (var rest word)
        (while (not (fits? rest))
          (when (not= "" line)
            (table.insert out line)
            (set line ""))
          (let [head (word-head rest width)]
            (table.insert out head)
            (set rest (rest:sub (+ 1 (length head))))))
        (if (= "" line) (set line rest)
            (fits? (.. line " " rest)) (set line (.. line " " rest))
            (do
              (table.insert out line)
              (set line rest))))
      (table.insert out line))
    (table.concat out "\n")))

(fn toplevel [dir]
  (case (git-now dir :rev-parse :--show-toplevel)
    top (M.real top)))

(fn M.tilde [path] (vim.fn.fnamemodify path ":~"))

;; Why path, which is in no repository, cannot be worked in, and what to do about it.
(fn no-repository-hint [path]
  (let [here (icollect [name (vim.fs.dir path)]
               (when (uv.fs_stat (vim.fs.joinpath path name :.git)) name))
        where (M.tilde path)]
    (table.sort here)
    (case (length here)
      0 (.. "Taskbay requires an active Git repository.\n" where
            " is not inside one. :cd into a repository (or run git init) and try again.")
      1 (.. "Taskbay requires an active Git repository.\n" where " is not one, but " (. here 1)
            "/ is: :cd " (. here 1) " and try again.")
      count (.. "Taskbay requires exactly one Git repository, but " where " holds " count " ("
                (table.concat (vim.list_slice here 1 4) ", ") (if (< 4 count) ", …" "")
                ").\n:cd into the one to work on."))))

;; Taskbay works in one unambiguous Git repository: the working tree around path (default:
;; M.root()) that is not nested inside another. Returns its root, or nil and a friendly
;; message saying what is missing and what to do about it.
(fn M.scope [?path]
  (let [path (or ?path (case (pcall M.root) (true root) root) (vim.fn.getcwd))]
    (case (pcall toplevel path)
      false (values nil "Taskbay requires Git.\nThe git command was not found on your PATH.")
      (true nil) (values nil (no-repository-hint path))
      (true root)
      ;; Git is only asked when a .git lies above: this runs at every startup.
      (let [above (vim.fs.dirname root)
            outer (and (vim.fs.root above :.git) (toplevel above))]
        (if outer
            (values nil (.. "Taskbay requires exactly one Git repository, but " (M.tilde root)
                            " is nested inside " (M.tilde outer)
                            ".\nOpen Neovim in a repository that is not nested."))
            root)))))

;; A file's bytes, or nil when it cannot be read.
(fn read-bytes [path]
  (case (io.open path :rb)
    file (let [data (file:read :*a)]
           (file:close)
           data)))

;; A text file without its last newline and byte order mark. Not readfile(): that drops the mark's
;; bytes anywhere in the text.
(fn M.read [path]
  (let [data (assert (read-bytes path) (.. "Cannot read " path))
        marked (= "\239\187\191" (data:sub 1 3))]
    (data:sub (if marked 4 1) (if (= "\n" (data:sub -1)) -2 -1))))

;; JSON null reads as nil: vim.NIL is truthy and would pass every "is it set" check.
(fn M.read_json [path]
  (vim.json.decode (M.read path) {:luanil {:object true :array true}}))

;; Create path exclusively (a short-lived lock file) and return its descriptor, or nil and the error.
;; The holders of these locks never yield, so one older than a few seconds was left by a crash
;; and is replaced instead of blocking every later attempt.
(fn M.exclusive [path]
  (let [(fd err name) (uv.fs_open path :wx 384)]
    (if (or fd (not= :EEXIST name))
        (values fd err)
        (let [stat (uv.fs_stat path)]
          (if (or (not stat) (<= (- (os.time) stat.mtime.sec) 10))
              (values nil err)
              (do
                (uv.fs_unlink path)
                (uv.fs_open path :wx 384)))))))

;; Runs work while holding the lock file path; message, before the path, says why it cannot be taken.
(fn M.with_lock [path message work]
  (let [lock (assert (M.exclusive path) (.. message path))
        (ok result) (pcall work)]
    (uv.fs_close lock)
    (let [(unlinked problem) (uv.fs_unlink path)]
      (when (not ok) (error result 0))
      (assert unlinked problem)
      result)))

(fn directory [workspace]
  (.. (. (M.settings) :state_dir) "/" workspace.id))

(set M.directory directory)

;; Writes data to a file opened with flags; a failed or short write removes it and raises.
(fn M.write_whole [path data flags]
  (let [fd (assert (uv.fs_open path flags 384))
        (written problem) (uv.fs_write fd data 0)]
    (uv.fs_close fd)
    (when (not= written (length data))
      (uv.fs_unlink path)
      (error (.. "Cannot write " path ": " (tostring (or problem "incomplete write"))) 0))))

;; Writes data to a temporary file next to path and returns its name.
(fn write-temporary [path data]
  (let [temporary (.. path "." token :.tmp)]
    (M.write_whole temporary data :w)
    temporary))

(fn M.write [path data]
  (vim.fn.mkdir (vim.fs.dirname path) :p :0o700)
  (let [temporary (write-temporary path data)
        (renamed rename-err) (uv.fs_rename temporary path)]
    (when (not renamed)
      (uv.fs_unlink temporary)
      (error rename-err 0))))

;; Optional fields are absent or of their one type; a wrong type would only fail later, mid-action.
(local required-fields {:path :string
                        :common :string
                        :repo :string
                        :host :string
                        :title :string
                        :branch :string
                        :base_ref :string
                        :base_sha :string
                        :session :string})

(local optional-fields {:url :string
                        :session_file :string
                        :task_sha :string
                        :moved_from :string
                        :started :boolean
                        :finished :boolean
                        :restarts :number
                        :pr :table
                        :setup_pending :boolean})

(fn valid-source? [data]
  (or (= nil data.source)
      (and (= :string (type data.source)) (not= :local data.source) (data.source:match "^[%w_]+$"))
      (and (= :local data.source) (= :string (type data.task_root))
           (= :string (type data.task_file)))))

(fn valid-workspace? [name data]
  (and (= :table (type data)) (= 1 data.version) (= name data.id) (tasks.valid_id data.number)
       (accumulate [ok true field kind (pairs required-fields) &until (not ok)]
         (= kind (type (. data field))))
       (accumulate [ok true field kind (pairs optional-fields) &until (not ok)]
         (or (= nil (. data field)) (= kind (type (. data field)))))
       (or (= nil data.pr) (tasks.valid_id data.pr.number))
       (valid-source? data)))

;; A saved record as stored by any version: 0.2.2 and earlier saved the finish time. nil when unreadable.
(fn stored [path]
  (case (pcall M.read_json path)
    (where (true data) (= :table (type data)))
    (do
      (when (= :number (type data.finished)) (set data.finished true))
      data)))

;; What this editor last read from or wrote to each workspace.json. Another editor that ran the agent
;; may have changed the session fields since: a save, or a start, here takes those it did not change.
(local session-fields [:session :session_file :started :restarts :moved_from :task_sha :finished :pr
                       :setup_pending])
(local known {})

(fn merge-disk [workspace]
  (let [disk (stored (.. (directory workspace) :/workspace.json))]
    (when (and disk (valid-workspace? workspace.id disk))
      (let [base (or (. known workspace.id) {})]
        (each [_ field (ipairs session-fields)]
          (when (and (= (. workspace field) (. base field)) (not= (. disk field) (. base field)))
            (tset workspace field (. disk field))))
        (tset known workspace.id disk)))))

(fn M.save [workspace]
  ;; A coroutine still holding a deleted workspace must not bring its state back.
  (when (not workspace.deleted)
    (merge-disk workspace)
    (let [data {:version 1
                :id workspace.id
                :number workspace.number
                :source workspace.source
                :task_root workspace.task_root
                :task_file workspace.task_file}]
      (each [field (pairs (vim.tbl_extend :error required-fields optional-fields))]
        (tset data field (. workspace field)))
      (M.write (.. (directory workspace) :/workspace.json) (vim.json.encode data))
      ;; a fresh table of plain values: nothing else holds it
      (tset known workspace.id (vim.deepcopy data)))))

;; Loads the record at path, if it can be read, as the workspace name.
(fn load-workspace [name path]
  (let [data (stored path)]
    (if (and data (valid-workspace? name data))
        (do
          (tset known name (vim.deepcopy data))
          (set data.title (M.clean data.title)) ; shown as one buffer line
          (tset M.workspaces name data))
        (M.notify (.. "Cannot restore workspace metadata: " path)))))

(fn M.load []
  (when (not loaded)
    (set loaded true)
    (let [root (. (M.settings) :state_dir)]
      (when (uv.fs_stat root)
        (each [name kind (vim.fs.dir root)]
          (let [path (.. root "/" name :/workspace.json)]
            (when (and (= :directory kind) (name:match "^[a-f0-9]+$") (uv.fs_stat path))
              (load-workspace name path))))))))

(fn M.worktrees [root]
  (let [entries []]
    (var current nil)
    (each [_ field (ipairs (vim.split (git root :worktree :list :--porcelain :-z) "\0" {:plain true}))]
      (if (vim.startswith field "worktree ")
          (do
            (set current {:path (M.real (field:sub 10))})
            (table.insert entries current))
          (not current) nil
          (vim.startswith field "branch ")
          (set current.branch (pick-values 1 (: (field:sub 8) :gsub "^refs/heads/" "")))
          (vim.startswith field :locked)
          (set current.locked true)))
    entries))

(set M.repository tasks.repository) ; source defaults to "local"

(fn M.base [repo ref]
  (let [result (M.run [:git :rev-parse :--verify :--end-of-options (.. ref "^{commit}")] repo.root true)]
    (when (= 0 result.code) (vim.trim result.stdout))))

;; True when the current branch has no commits yet (a fresh git init).
(fn M.unborn [repo]
  (and (not (git-ok? repo.root :rev-parse :--verify :--quiet :HEAD))
       (git-ok? repo.root :symbolic-ref :--quiet :HEAD)))

(fn branch-exists? [root branch]
  (git-ok? root :show-ref :--verify :--quiet (.. :refs/heads/ branch)))

;; The first unused "<stem>", "<stem>-2", ... worktree path in parent and its branch. The
;; current path/branch (a rename) and own-branch (a branch being adopted) count as free.
(fn free-name [root parent target common ?current ?own-branch]
  (let [stem (tasks.stem target)
        parent (M.real parent)]
    (fn taken? [path branch]
      (accumulate [taken false _ other (pairs M.workspaces) &until taken]
        (and (= common other.common) (not= other ?current)
             (or (= path other.path) (= branch other.branch)))))
    (fn free? [path branch]
      (and (not (taken? path branch))
           (or (and ?current (= path ?current.path)) (not (uv.fs_lstat path)))
           (or (and ?current (= branch ?current.branch)) (= branch ?own-branch)
               (not (branch-exists? root branch)))))
    (let [name (faccumulate [found nil n 1 100 &until found]
                 (let [name (if (= 1 n) stem (.. stem "-" n))]
                   (when (free? (.. parent "/" name) (tasks.branch target name)) name)))]
      (when (not name) (error (.. "No free worktree name for " stem) 0))
      (values (.. parent "/" name) (tasks.branch target name)))))

;; Unique per conversation: pi reopens an existing session with the same id, and a workspace id
;; comes back when a deleted or finished task's number is used again.
(fn session-name [workspace]
  (.. (if (= :local workspace.source) :task- :issue-) workspace.id "-" (random-id 8)))

;; Number of changed paths in a worktree (a rename counts once), or nil and Git's error.
(fn changed-count [path]
  ;; Never take index.lock on background status refreshes: a concurrent git add/commit would fail.
  (let [argv [:git :--no-optional-locks :status :--porcelain=v1 :-z :--untracked-files=all]
        result (M.run argv path true)]
    (if (not= 0 result.code)
        (values nil (M.clean result.stderr))
        (let [changes (records result.stdout)]
          (var count 0)
          (var i 1)
          (while (<= i (length changes))
            (set count (+ count 1))
            ;; a rename's record is followed by its old name
            (set i (+ i (if (: (: (. changes i) :sub 1 2) :find "[RC]") 2 1))))
          count))))

(fn wipe-buffers [bufs]
  (each [_ buf (ipairs bufs)]
    (when (vim.api.nvim_buf_is_valid buf) (pcall vim.api.nvim_buf_delete buf {:force true}))))

(fn close-watcher [job]
  (when (and job.watcher (not (job.watcher:is_closing)))
    (job.watcher:stop)
    (job.watcher:close)))

(local preparing {})
;; Local task identities being prepared: their task file must not be deleted as a pending task.
(local preparing-tasks {})

;; Drops the registration of a worktree whose directory is gone. Not `git worktree prune`: others may
;; be missing only for now, on a drive that is not mounted.
(fn unregister [root path]
  (M.run [:git :worktree :remove :--force path] root true))

;; The registered worktree that has the task's branch checked out.
(fn attached-worktree [root target]
  (accumulate [attached nil index entry (ipairs (M.worktrees root))]
    (if (and entry.branch (tasks.owns_branch target entry.branch)
             (or (uv.fs_stat entry.path) (not= 0 (. (unregister root entry.path) :code))))
        (do
          ;; The main checkout (listed first) is never a task's worktree: finishing would commit its
          ;; unrelated changes and merge into another task's branch.
          (assert (< 1 index)
                  (.. "The task's branch " entry.branch " is checked out in the main checkout "
                      entry.path "; switch that checkout to another branch first"))
          entry)
        attached)))

;; The task's existing branch, checked out nowhere.
(fn unattached-branch [root target]
  (let [prefix (pick-values 1 (: (tasks.branch target "") :gsub "/$" ""))
        names (git root :for-each-ref "--format=%(refname:short)" (.. :refs/heads/ prefix))]
    (accumulate [owned nil _ name (ipairs (vim.split names "\n" {:trimempty true})) &until owned]
      (when (tasks.owns_branch target name) name))))

(fn assert-unclaimed [repo path branch]
  (each [_ existing (pairs M.workspaces)]
    (assert (or (not= repo.common existing.common)
                (and (not= branch existing.branch) (not= existing.path (M.real path))))
            "This branch/path belongs to a different issue repository; use a separate checkout")))

;; The task's worktree path and branch, made unless one is there already; the third value tells
;; whether it is new.
(fn ensure-worktree [repo target reuse sha]
  (case (attached-worktree repo.root target)
    attached (do
               (assert reuse (.. "Branch is already checked out at " attached.path))
               (assert (not attached.locked) (.. "Worktree is locked: " attached.path))
               (assert-unclaimed repo attached.path attached.branch)
               (values attached.path attached.branch false))
    _ (let [owned (unattached-branch repo.root target)
            _ (assert (or (not owned) reuse) (.. "Branch already exists: " (tostring owned)))
            (path branch) (free-name repo.root (tasks.worktrees_dir repo) target repo.common nil owned)]
        (assert-unclaimed repo path branch)
        (if owned
            (do
              (when (not= owned branch) (git repo.root :branch :-m owned branch))
              (git-long repo.root :worktree :add path branch))
            (git-long repo.root :worktree :add :-b branch path sha))
        (values path branch true))))

(fn create [repo issue ref reuse ?base-sha target id]
  (let [sha (or ?base-sha
                (assert (M.base repo ref) (.. "Base ref does not resolve to a commit: " ref)))]
    (set target.title issue.title)
    (let [(path branch new?) (ensure-worktree repo target reuse sha)
          workspace {: id
                     :common repo.common
                     :repo repo.repo
                     :host repo.host
                     :number issue.number
                     :title (M.clean issue.title)
                     ;; a local task's "url" is its file's path
                     :url (if (not= :local repo.source) issue.url)
                     :source repo.source
                     :task_root target.task_root
                     :task_file target.task_file
                     :path (M.real path)
                     : branch
                     :base_ref ref
                     :base_sha sha
                     :setup_pending (if (and new? (. (M.settings) :worktree_setup)) true)}]
      (set workspace.session (session-name workspace))
      (M.save workspace)
      (tset M.workspaces id workspace)
      workspace)))

;; Whether another editor deleted the task: neither its worktree nor its saved state is left. It is
;; forgotten here then, as a new task may get its number.
(fn deleted-elsewhere? [workspace]
  (let [gone (not (or (uv.fs_stat workspace.path) (uv.fs_stat (directory workspace))
                      (M.live_job workspace)))]
    (when gone
      (set workspace.deleted true)
      (tset M.workspaces workspace.id nil)
      (close-tabs workspace)
      (M.changed))
    gone))

;; The workspace another editor made since this one read the state directory.
(fn started-elsewhere [id]
  (let [path (.. (directory {: id}) :/workspace.json)]
    (when (uv.fs_stat path)
      (load-workspace id path)
      (let [workspace (. M.workspaces id)]
        (when workspace (M.validate workspace))
        workspace))))

(fn M.prepare [repo issue ref ?reuse ?base-sha]
  (M.load)
  (tasks.enabled repo)
  (assert (tasks.valid_id issue.number) "Invalid issue number")
  (let [local? (= :local repo.source)
        target {:source repo.source
                :host repo.host
                :repo repo.repo
                :number issue.number
                :task_root (or repo.task_root (if local? repo.root))
                :task_file issue.task_file}
        issue (if local? (vim.tbl_extend :force issue (tasks.get target)) issue)]
    (when local? (set target.task_file issue.task_file))
    (let [key (if local? (tasks.identity target)
                  (.. repo.host "/" repo.repo "\0" issue.number))
          id (: (vim.fn.sha256 (.. repo.common "\0" key)) :sub 1 24)]
      ;; A second start of the same task while the first still creates its worktree waits for it,
      ;; instead of picking the next free name and leaking a duplicate worktree and branch.
      (wait-until #(not (. preparing id)))
      (assert (not (. preparing id)) (.. (tasks.label target) " is still being prepared; try again"))
      (case (. M.workspaces id)
        (where workspace (not (deleted-elsewhere? workspace)))
        (do
          (M.validate workspace)
          workspace)
        _ (do
            (tset preparing id true)
            (tset preparing-tasks key true)
            (let [start #(or (started-elsewhere id)
                             (do
                               (when local? (tasks.get target)) ; not deleted meanwhile
                               (create repo issue ref ?reuse ?base-sha target id)))
                  (ok result) (pcall M.claimed id (tasks.label target) start)]
              (tset preparing id nil)
              (tset preparing-tasks key nil)
              (when (not ok) (error result 0))
              result))))))

;; The common Git directory as Git reports it (M.common reads it from the files).
(fn M.git_common [path]
  (M.real (vim.trim (git path :rev-parse :--path-format=absolute :--git-common-dir))))

(fn current-branch [path] (vim.trim (git path :branch :--show-current)))

(fn M.validate [workspace]
  (when (not (uv.fs_stat workspace.path)) (M.reattach workspace))
  (assert (uv.fs_stat workspace.path) (.. "Worktree is missing: " workspace.path))
  (assert (= workspace.common (M.git_common workspace.path))
          "Worktree now belongs to another repository")
  (when (not= workspace.branch (current-branch workspace.path)) (M.reattach workspace))
  (let [branch (current-branch workspace.path)]
    (assert (= workspace.branch branch)
            (.. "Worktree branch changed; expected " workspace.branch ", found " branch)))
  (let [entry (: (vim.iter (M.worktrees workspace.path)) :find #(= workspace.path $.path))]
    (assert entry "Path is no longer a registered worktree")
    (assert (not entry.locked) (.. "Worktree is locked: " workspace.path))
    nil))

;; An augroup for buf's own autocommands, removed when buf is wiped out.
(fn M.buffer_group [name buf]
  (let [group (vim.api.nvim_create_augroup (.. name buf) {:clear true})]
    (M.on :BufWipeout {: group :buffer buf :once true} #(vim.api.nvim_del_augroup_by_id group))
    group))

;; Show a buffer-scoped winbar while buf is displayed; restores the window's inherited
;; winbar as soon as another buffer takes over the window.
(fn M.winbar [buf text]
  ;; Plain text: a "%" (say in a repository's directory name) must not start a statusline item.
  ;; Too narrow, it is cut at the end: the left part names the buffer.
  (let [bar (.. (pick-values 1 (text:gsub "%%" "%%%%")) "%<")
        group (M.buffer_group :taskbay_winbar_ buf)]
    (set vim.wo.winbar bar)
    (M.on :BufWinEnter {: group :buffer buf} #(set vim.wo.winbar bar))
    (M.on :BufWinLeave {: group :buffer buf} #(set vim.opt_local.winbar nil))
    nil))

;; A window of tab (default: the current one), other than except, for files: not a float, terminal,
;; quickfix list, explorer sidebar or preview; the task tab's placeholder (taskbay_main) and task/fields
;; buffers (acwrite) count.
(fn codeable? [win]
  (let [buf (vim.api.nvim_win_get_buf win)
        kind (. vim.bo buf :buftype)
        options (. vim.wo win)]
    (and (not (floating win)) (not options.winfixbuf) (not options.previewwindow)
         (or (= "" kind) (= :acwrite kind) (. vim.b buf :taskbay_main)))))

(fn find-window [wins matches?] (: (vim.iter wins) :find matches?))

;; The first lines of a new task tab: what the task is and which keys act on it.
(fn tab-lines [workspace]
  (let [hint (fn [key text] (: "%-12s %s" :format (M.key key) text))
        lines [(.. "# " (M.ref workspace) ": " workspace.title) ""]]
    (when (and workspace.url (not= "" workspace.url))
      (vim.list_extend lines [workspace.url ""]))
    (vim.list_extend lines
                     [(hint :panel :Tasks)
                      (hint :agent (.. "Agent (" (M.key :toggle)
                                       " hides, Ctrl-\\ Ctrl-n leaves its input)"))
                      (hint :task (.. "Task text (" (M.key :revise) " revises)"))
                      (hint :send "Send file / selection")
                      ""
                      (.. "Worktree: " (M.tilde workspace.path))
                      (.. "Branch:   " workspace.branch " (from " workspace.base_ref
                          (if workspace.base_sha (.. " " (workspace.base_sha:sub 1 7)) "") ")")])))

(fn enter-tab [tab]
  (set opening true)
  (vim.api.nvim_set_current_tabpage tab)
  (set opening false)
  ;; The code window last used there, else the first one.
  (let [last (vim.api.nvim_tabpage_get_win tab)
        win (if (codeable? last) last
                (find-window (vim.api.nvim_tabpage_list_wins tab) codeable?))]
    (when win (vim.api.nvim_set_current_win win))))

(fn open-tab [workspace]
  (assert (uv.fs_stat workspace.path) (.. "Worktree is missing: " workspace.path))
  (vim.cmd :$tabnew) ; task tabs keep the order they were opened in
  (set vim.t.taskbay_workspace workspace.id)
  ((. (require :taskbay.ui) :tabs))
  (tcd workspace.path)
  (forget-roots)
  (let [buf (vim.api.nvim_get_current_buf)
        options (. vim.bo buf)]
    (set options.buftype :nofile)
    (set options.bufhidden :wipe)
    (set options.swapfile false)
    (set options.filetype :markdown)
    (tset (. vim.b buf) :taskbay_main true)
    ;; cleaned: a directory's name may hold a line break
    (vim.api.nvim_buf_set_lines buf 0 -1 false (vim.tbl_map M.clean (tab-lines workspace)))
    (set options.modifiable false)
    (set vim.wo.wrap false))) ; beside the agent the window is narrow

(fn M.open [workspace]
  (case (. (tabs-of workspace) 1)
    tab (enter-tab tab)
    _ (open-tab workspace)))

(fn alive? [pid]
  (and (= :number (type pid)) (< 0 pid)
       (let [(result err) (uv.kill pid 0)]
         (or (not= nil result) (not (: (tostring err) :find :ESRCH 1 true))))))

;; Whether the process that path, an owner.json, names runs. After a reboot another program may have
;; its number.
(fn runs? [path pid]
  (and (alive? pid)
       (let [stat (uv.fs_stat path)
             booted (- (os.time) (uv.uptime))]
         (or (not stat) (< booted (+ stat.mtime.sec 60))))))

(fn owner-of [path]
  (case (pcall M.read_json path)
    (where (true owner) (= :table (type owner))) owner))

;; An owner.json nobody can still be using: its editor and agent have exited, or it cannot be read
;; and is older than a few seconds (a live editor writes it in one step, so only a crash leaves it so).
(fn abandoned? [path]
  (case (owner-of path)
    owner (and (= :number (type owner.pid)) (not (runs? path owner.pid))
               (or (not owner.job_pid) (not (runs? path owner.job_pid))))
    _ (case (uv.fs_stat path)
        stat (< 5 (- (os.time) stat.mtime.sec))
        _ false)))

(fn owner-path [workspace] (.. (directory workspace) :/owner.json))

;; The lock appears with its content in one step: written to a temporary file, then linked into
;; place. The link fails when owner.json exists, like an exclusive create.
(fn acquire [path run]
  (let [temporary (write-temporary path (vim.json.encode {: token : run :pid (vim.fn.getpid)}))
        linked (uv.fs_link temporary path)]
    (uv.fs_unlink temporary)
    (not= nil linked)))

(fn recover-lock [path run]
  (M.with_lock (.. path :.recovery) "Another editor is recovering this workspace: "
               (fn []
                 (assert (abandoned? path)
                         "Workspace owner changed during recovery; inspect before retrying")
                 (assert (uv.fs_unlink path))
                 (assert (acquire path run)
                         (.. "Another editor took the workspace during recovery: " path)))))

(fn release [path]
  (let [owner (owner-of path)]
    (when (and owner (= token owner.token)) (assert (uv.fs_unlink path)))
    nil))

;; Runs work, which may wait, while no other task or editor works on the same name.
(fn M.claimed [name what work]
  (let [path (.. (. (M.settings) :state_dir) "/" name :.lock)
        take #(or (acquire path :claim) (and (abandoned? path) (pick-values 1 (pcall recover-lock path :claim))))]
    (vim.fn.mkdir (vim.fs.dirname path) :p :0o700)
    (assert (wait-until take) (.. what " is busy in another task or editor; try again"))
    (let [(ok result) (pcall work)]
      (release path)
      (if ok result (error result 0)))))

(fn M.lock [workspace run]
  (let [path (owner-path workspace)]
    (vim.fn.mkdir (directory workspace) :p :0o700)
    (when (not (acquire path run))
      (assert (abandoned? path)
              (.. "Workspace is owned by another editor (or has an unknown owner): " path))
      (assert (M.confirm "Recover abandoned lock"
                         (.. "The recorded editor and agent have exited, or the lock is unreadable. Recover "
                             (tasks.label workspace) "?"))
              "Ownership recovery cancelled")
      (recover-lock path run))
    nil))

(fn M.unlock [workspace] (release (owner-path workspace)))

(fn M.changed []
  (vim.api.nvim_exec_autocmds :User {:pattern :TaskbayChanged :modeline false})
  (vim.cmd.redrawstatus)
  (vim.cmd.redrawtabline)
  nil)

;; A full disk or a read-only state directory is reported; the agent's lifecycle goes on.
(fn try [workspace work]
  (case (pcall work workspace)
    (false problem) (M.warn (.. (tasks.label workspace) ": " (M.plain_error problem)))))

(local activities [:starting :idle :working :waiting :exited])

;; Whether data is a new, well-formed status snapshot of the workspace's current run.
(fn status-valid? [workspace job data]
  (and (= job (. M.jobs workspace.id)) (not job.exited)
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
  (let [own (or (= workspace.path data.cwd)
                (case (pcall M.real data.cwd)
                  (true path) (= workspace.path path)
                  _ false))]
    (when (and (not own) (not job.foreign_session))
      (M.warn (.. (tasks.label workspace)
                  "'s agent switched to a session outside its worktree; resuming the task "
                  "returns to the task's own conversation")))
    (set job.foreign_session (if own nil true))
    own))

(fn record-session [workspace job data]
  (let [session-file (M.text data.session_file)]
    (set job.session_seen true)
    (when (or (not= workspace.session data.session) (not= workspace.session_file session-file))
      (set workspace.session data.session)
      (set workspace.session_file session-file)
      (try workspace M.save))))

(fn M.accept_status [workspace job data]
  (if (not (status-valid? workspace job data)) false
      (let [own (own-session? workspace job data)
            settled (and (not= :idle job.activity) (= :idle data.activity))
            needs-input (and (not= :waiting job.activity) (= :waiting data.activity)
                             (not= workspace (M.current)))
            outcome (M.text data.outcome)]
        (set job.sequence data.sequence)
        ;; A stop in progress stays "stopping" until the agent exits.
        (set job.activity (if job.stop_requested :stopping data.activity))
        (set job.outcome outcome)
        ;; Snapshots can coalesce; a settle outcome also proves a turn ran.
        (when (or (= :working data.activity) (and outcome (not= :unknown outcome)))
          (set job.worked true))
        (when settled (set job.settled_at (uv.hrtime)))
        (set job.model (if (= :string (type data.model)) (M.clean data.model)))
        (when (and own data.session) (record-session workspace job data))
        (M.changed)
        (when needs-input (M.warn (.. (tasks.label workspace) " is waiting for your input")))
        (when settled (M.task #(M.refresh workspace)))
        true)))

;; Agent terminals (a task's, or the standalone one) carry b:taskbay_agent; a window showing one
;; remembers it in w:taskbay_agent. The guard in setup() keeps them apart from code:
;;   * a file opened over an agent window (any explorer, picker or :edit) moves to a code window;
;;   * an agent shows in one window at a time, and a tab shows at most one agent.
(fn agent-buffer? [buf]
  (and (vim.api.nvim_buf_is_valid buf) (= true (. vim.b buf :taskbay_agent))))

(fn code-window [?tab ?except]
  (find-window (vim.api.nvim_tabpage_list_wins (or ?tab 0)) #(and (not= ?except $) (codeable? $))))

;; Enter a window for code: the current one if codeable, else another, else a new split.
(fn M.code_window []
  (when (not (codeable? 0))
    (case (code-window)
      win (vim.api.nvim_set_current_win win)
      _ (vim.cmd "topleft vnew"))
    (vim.cmd.stopinsert)
    nil))

;; Take an agent out of win: close it, or give the last window of its tab an empty buffer.
(fn M.hide [win]
  (tset (. vim.w win) :taskbay_agent nil)
  (let [wins (vim.api.nvim_tabpage_list_wins (vim.api.nvim_win_get_tabpage win))]
    (if (<= (length (vim.tbl_filter #(not (floating $)) wins)) 1)
        (vim.api.nvim_win_set_buf win (vim.api.nvim_create_buf true false))
        (vim.api.nvim_win_close win false))))

;; Something else landed on the agent in win: put the agent back and show the buffer beside it.
(fn move-off-agent [win buf agent]
  (let [tab (vim.api.nvim_win_get_tabpage win)
        focused (= win (vim.api.nvim_get_current_win))
        previous-win (if focused (vim.fn.win_getid (vim.fn.winnr "#")) 0)
        ;; A window already showing the buffer, else the one focused before the agent, else any
        ;; code window.
        beside (or (find-window (vim.fn.win_findbuf buf)
                                #(and (not= win $) (= tab (vim.api.nvim_win_get_tabpage $))
                                      (not (floating $))))
                   (and (not= 0 previous-win) (not= win previous-win) (codeable? previous-win)
                        previous-win)
                   (code-window tab win))
        ;; A code window that cannot take it (its buffer cannot be abandoned) leaves a new split.
        target (if (and beside (pcall vim.api.nvim_win_set_buf beside buf)) beside
                   (vim.api.nvim_open_win buf false {:split :left : win}))]
    (vim.api.nvim_win_set_buf win agent)
    (tset (. vim.w win) :taskbay_agent agent)
    (when focused
      (vim.api.nvim_set_current_win target)
      (vim.cmd.stopinsert))))

;; The agent buf shows in win: take it, and any other agent of the tab, out of the other windows.
(fn claim-window [win buf]
  (let [tab (vim.api.nvim_win_get_tabpage win)]
    (tset (. vim.w win) :taskbay_agent buf)
    (each [_ other (ipairs (vim.api.nvim_list_wins))]
      (let [shown (vim.api.nvim_win_get_buf other)]
        (when (and (not= win other) (not (floating other)) (agent-buffer? shown)
                   (or (= buf shown) (= tab (vim.api.nvim_win_get_tabpage other))))
          ;; not from the command-line window, say; the next change retries
          (pcall M.hide other))))))

(fn guard [win]
  (when (and (vim.api.nvim_win_is_valid win) (not (floating win)))
    (let [buf (vim.api.nvim_win_get_buf win)
          previous (. vim.w win :taskbay_agent)]
      (if (agent-buffer? buf) (claim-window win buf)
          (do
            (tset (. vim.w win) :taskbay_agent nil)
            (when (and previous (agent-buffer? previous)) (move-off-agent win buf previous)))))))

;; Show an agent's terminal beside the code.
(fn M.split_agent [buf label]
  (vim.cmd "botright vsplit")
  (vim.api.nvim_win_set_buf 0 buf)
  (vim.api.nvim_win_set_width 0 (math.max 30 (math.floor (* vim.o.columns 0.4))))
  (set vim.wo.number false)
  (set vim.wo.relativenumber false)
  (set vim.wo.signcolumn :no)
  (M.winbar buf (.. "  " (. (M.agent) :title) label " ")))

(fn M.show [workspace]
  (let [job (. M.jobs workspace.id)]
    (when (and job (vim.api.nvim_buf_is_valid job.buf))
      (tset (. vim.b job.buf) :taskbay_agent true)
      (M.open workspace)
      (case (vim.fn.bufwinid job.buf)
        ;; Short enough for a narrow agent window; the tabline has the title.
        -1 (M.split_agent job.buf (.. " " (M.ref workspace true)))
        win (vim.api.nvim_set_current_win win))
      ;; Registered here too: called from an autocommand (TabEnter), the window change fires none.
      (let [shown (vim.api.nvim_get_current_win)]
        (tset (. vim.w shown) :taskbay_agent job.buf)
        (vim.schedule #(guard shown)))
      (when (not job.exited) (vim.cmd.startinsert))
      nil)))

;; Identifies the task text an agent was given, to notice later edits.
(fn M.task_hash [task]
  (vim.fn.sha256 (.. (or task.title "") "\0" (or task.body ""))))

(fn unchecked-section [task]
  (let [items (tasks.unchecked task 3)]
    (if (< 0 (length items))
        (.. "\n\nNext unchecked actions:\n" (table.concat items "\n"))
        "")))

(fn update-summary [workspace task]
  (let [body (or task.body "")]
    (if (<= (vim.fn.strchars body) 1500) body
        ;; whole characters: the paste must stay valid UTF-8
        (.. (vim.fn.strcharpart body 0 1500)
            (if (= :local workspace.source)
                (.. "\n\n... (truncated; read " (tasks.file workspace) " if needed)")
                "\n\n... (truncated)")
            (unchecked-section task)))))

(fn send-update [workspace task]
  (let [text (.. "The task description was updated. Updated task:\n\n# " task.title "\n\n"
                 (update-summary workspace task)
                 "\n\nContinue with the updated task in this worktree; keep work that still applies.")]
    ;; Unsent, the old hash stays so the next resume sends the update again.
    (when (M.paste workspace text true)
      (set workspace.task_sha (M.task_hash task))
      (M.save workspace)
      (M.info (.. "Sent the updated task to " (tasks.label workspace))))))

(fn M.live []
  (length (vim.tbl_filter #(not $.exited) (vim.tbl_values M.jobs))))

;; The agent shows a question in its terminal: pi starting (it may be asking whether to trust the
;; worktree) or waiting on a prompt. Text pasted then could answer it (its newlines act as Enter).
(fn M.prompting [?job]
  (and (not= nil ?job) (not ?job.exited)
       (or (= :starting ?job.activity) (= :waiting ?job.activity))))

;; Bracketed paste of text into a task's agent; a truthy submit adds Enter after a
;; short delay so the agent receives the paste first.
;; Returns whether the text was sent. The channel closes before on_exit marks the job exited.
(fn M.paste [workspace text ?submit]
  (let [job (M.live_job workspace)
        send #(pcall vim.api.nvim_chan_send job.channel $)]
    (if (or (not job) (M.prompting job)
            (not (send ((. (require :taskbay.terminal) :bracketed) text))))
        false
        (do
          (when ?submit
            (vim.defer_fn #(when (= job (M.live_job workspace)) (send "\r")) 150))
          true))))

(fn task-prompt [workspace ?issue agent]
  (let [body (or (and ?issue ?issue.body) "")
        resumed (< 0 (or workspace.restarts 0))
        multi-step (or resumed (< 1 (length (tasks.unchecked (or ?issue {}) 2))))
        parts [(: "# %s: %s" :format (tasks.label workspace) workspace.title)]
        add #(table.insert parts $)]
    (assert (<= (length body) 100000) "Task body is too large; provide bounded task context manually")
    (when (and workspace.url (not= "" workspace.url)) (add workspace.url))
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
    (add (.. "## Rules\n- Complete `- [ ]` items one by one (if none exist, list concrete actions first, then complete them)."
             (if multi-step "\n- Focus on one `- [ ]` item per turn; run /compact if context grows large." "")
             "\n- Stay within this task's scope; do not start background processes."
             "\n- Run relevant tests with a timeout and report actual results."
             "\n- Leave changes for human review: do not commit, merge, push, close issues, install dependencies, or remove worktrees."
             (if agent.delegation (.. "\n- " agent.delegation) "")))
    (.. (table.concat parts "\n\n") "\n")))

;; A rename in progress (it yields on git) finishes before the worktree is used.
(fn settle-rename [workspace]
  (when (not (wait-until #(not workspace.renaming)))
    (error (.. (tasks.label workspace) "'s worktree rename did not finish; try again") 0)))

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
                                                    key (and stat
                                                             (table.concat [stat.mtime.sec
                                                                            stat.mtime.nsec
                                                                            stat.ino
                                                                            stat.size]
                                                                           "."))]
                                                (when (and key (not= key seen))
                                                  (set seen key)
                                                  (read))))))
            true)
    (_ err) (values nil err)))

(fn watch-status [workspace job status-file]
  (fn read []
    (case (pcall M.read_json status-file)
      (true ?data) (M.accept_status workspace job ?data)
      _ (M.notify (.. "Cannot read agent status: " status-file))))
  (fn on-event [err filename]
    (if err (M.notify (.. "Agent status watcher: " err))
        (and (= filename (.. job.run :.json)) (not job.exited)) (read)))
  (let [(watcher watcher-error) (uv.new_fs_event)]
    (if (and watcher (watcher:start (directory workspace) {} (vim.schedule_wrap on-event)))
        (do
          (set job.watcher watcher)
          true)
        (do
          (when (and watcher (not (watcher:is_closing))) (watcher:close))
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

;; Entering an agent's window by any route (window keys, a mouse click, a picker closing) lands in
;; its input line rather than in Terminal-Normal mode. Closing a float (the panel, a picker)
;; returns to the mode the agent had. Scheduled, so code that only passes through the window leaves
;; no insert mode behind; a mode change meanwhile (Ctrl-\ Ctrl-n typed ahead) still wins.
(fn M.attach_input [buf is-alive]
  (let [group (M.buffer_group :taskbay_input_ buf)]
    (var changes 0)
    (M.on [:TermEnter :TermLeave] {: group :buffer buf} #(set changes (+ changes 1)))
    (fn on-enter []
      ;; A float opening enters its window while it still shows this buffer: only real windows count.
      (let [win (vim.api.nvim_get_current_win)
            before changes]
        (when (not (or left-float (floating win)))
          (vim.schedule (fn []
                          (when (and (= win (vim.api.nvim_get_current_win))
                                     (= buf (vim.api.nvim_win_get_buf win)) (is-alive)
                                     (= before changes) (= :n (vim.fn.mode)))
                            (vim.cmd.startinsert)))))))
    (M.on :WinEnter {: group :buffer buf} on-enter)
    nil))

;; A hidden buffer for an agent's terminal; is-alive(buf) tells whether its process still runs.
(fn M.agent_buffer [is-alive]
  (let [buf (vim.api.nvim_create_buf false true)]
    (tset (. vim.bo buf) :bufhidden :hide)
    (tset (. vim.b buf) :taskbay_agent true)
    (M.attach_input buf #(is-alive buf))
    buf))

;; A new worktree lacks what Git ignores (dependencies, .env): settings.worktree_setup provides it.
;; One that failed stays pending, so the next start runs it again.
(fn setup-worktree [workspace]
  (let [command (. (M.settings) :worktree_setup)]
    (when command
      (M.info (.. "Setting up " (tasks.label workspace) "'s worktree: " command))
      (case (shell command workspace)
        (reason output)
        (error (: "Worktree setup failed (%s): %s\n%s\nNo agent started; p in %s runs it again"
                  :format reason command output (M.key :panel))
               0)))
    (set workspace.setup_pending nil)
    (M.save workspace)))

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
    (M.info (.. (tasks.label workspace)
                " has no saved conversation (pi saves it with the first message); "
                "starting a new one from the task"))
    (new-conversation workspace)
    (M.save workspace))
  (if workspace.session_file
      (assert (agent.session_matches workspace.session_file workspace)
              "Saved agent session identity or working directory does not match")
      workspace.started
      (error (.. "The previous agent run did not report a saved session. Inspect its terminal; "
                 "no new conversation was started. R in " (M.key :panel) " starts one.")
             0)))

;; The task as it reads now, when it changed since the agent of a started local task got it.
(fn changed-task [workspace]
  (when (and workspace.started (= :local workspace.source))
    ;; The agent edits the task file (its checklist): one it left malformed must not block resuming.
    (case (pcall tasks.get workspace)
      (true task) (when (and workspace.task_sha (not= workspace.task_sha (M.task_hash task))) task)
      (_ err) (do
                (M.warn (.. (tasks.label workspace)
                            "'s task file cannot be read, so no task update is sent: "
                            (M.plain_error err)))
                nil))))

(fn at-limit? [] (<= (. (M.settings) :max_agents) (M.live)))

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
  ;; Taskbay quit, or the task was stopped, while the start waited on Git.
  (assert (not M.quitting) "Taskbay is quitting; no agent starts")
  (if workspace.stop_pending false
      (do
        (M.lock workspace run)
        ;; The lock may have asked to recover an abandoned owner; a stop meanwhile still wins.
        (if (or workspace.stop_pending M.quitting)
            (do
              (M.unlock workspace)
              false)
            (do
              (when (at-limit?)
                (M.unlock workspace)
                (error "Agent limit reached during ownership recovery; workspace kept for later" 0))
              ;; Owned now: earlier runs' files are spent.
              (remove-spent-files workspace run)
              true)))))

(fn agent-exited [workspace job status-file prompted code]
  ;; A last snapshot may not have been read yet (events coalesce, polling lags).
  (case (pcall M.read_json status-file)
    (true data) (M.accept_status workspace job data))
  (set job.exited true)
  (set job.activity (if (or job.stop_requested (= 0 code)) :stopped :error))
  (close-watcher job)
  (when (= job (. M.jobs workspace.id))
    ;; A new conversation whose agent never reported a session (it may have stopped at pi's
    ;; trust question) got no prompt: p sends it again.
    (when (and prompted (not job.session_seen))
      (set workspace.started nil)
      (try workspace M.save))
    (try workspace M.unlock)
    (M.changed)
    (M.task #(M.refresh workspace))
    (when (and (not job.stop_requested) (not= 0 code))
      (M.notify (.. (tasks.label workspace) " exited with code " code "; its terminal shows why")))))

;; Start argv in a terminal in the worktree and make it the workspace's job.
(fn launch [workspace agent spec run argv previous]
  (let [job {: run :activity :starting : argv}
        buf (M.agent_buffer #(not job.exited))
        status-file (.. (directory workspace) "/" run :.json)]
    (fn fail [message]
      (close-watcher job)
      (set job.exited true)
      (set job.activity :error)
      (wipe-buffers [buf])
      ;; The previous run's terminal stays the task's: the next start takes over its windows.
      (when (and previous (not= previous job) (vim.api.nvim_buf_is_valid previous.buf))
        (set job.buf previous.buf))
      (M.unlock workspace)
      (error message 0))
    (set job.buf buf)
    (tset M.jobs workspace.id job)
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
          (started start-error) (pcall vim.api.nvim_buf_call buf #(M.outside_git open-terminal))]
      (when (or (not started) (<= job.channel 0))
        (fail (or start-error (.. "Could not start " agent.title)))))
    (adopt-terminal-windows previous job)
    (let [job-pid (case (pcall vim.fn.jobpid job.channel) (true pid) pid)
          owner (vim.json.encode {: token : run :pid (vim.fn.getpid) :job_pid job-pid})]
      (try workspace #(M.write (owner-path workspace) owner)))
    job))

(fn warn-without-status [workspace job]
  (when (and (= job (M.live_job workspace)) (not job.sequence))
    (set job.activity :unknown)
    (M.notify (.. "Agent lifecycle reporting is unavailable for " (tasks.label workspace)
                  "; inspect its terminal"))
    (M.changed)))

;; Resumed after the task file changed or the worktree moved, or with a note from finishing: tell
;; the conversation once the agent reports it is ready.
(fn brief-when-ready [workspace job ?moved ?note ?update]
  (fn brief []
    (when (and ?moved
               (M.paste workspace
                        (.. "This task's worktree moved from " ?moved " to " workspace.path
                            " (branch " workspace.branch
                            "). Use paths under the new worktree from now on.")
                        (not (or ?update ?note))))
      (set workspace.moved_from nil)
      (M.save workspace))
    (when ?note (M.paste workspace ?note (not ?update)))
    (when ?update (send-update workspace ?update)))
  (let [deadline (+ (uv.now) 300000)] ; the user may first answer pi's trust question
    (fn ready []
      (if (not= job (M.live_job workspace)) nil
          ;; Not while pi shows a question (whether to trust the worktree, a prompt): Enter would answer it.
          (and job.sequence (not (M.prompting job))) (brief)
          (< (uv.now) deadline) (vim.defer_fn ready 100)))
    (when (or ?moved ?note ?update) (ready))))

(fn start-agent [workspace ?issue ?note]
  (when (not= :restart (. (or workspace.busy {}) :name))
    (merge-disk workspace)) ; another editor may have run it
  (assert (not (at-limit?))
          (.. "Agent limit reached; stop a task from " (M.key :panel) " before starting another"))
  (let [agent (M.agent)]
    (agent.check)
    (when workspace.setup_pending (setup-worktree workspace))
    (check-session workspace agent)
    (let [fresh (not workspace.started)
          issue (if (and fresh (or (not ?issue) (= nil ?issue.body))) (tasks.get workspace) ?issue)
          update (changed-task workspace)]
      (when (and fresh (= :local workspace.source))
        (set workspace.title (M.clean issue.title))
        (set workspace.task_sha (M.task_hash issue)))
      (let [run (random-id 24)
            spec {:session workspace.session
                  :session_file workspace.session_file
                  :name (tasks.label workspace)}]
        (when fresh
          (set spec.prompt_file (.. (directory workspace) "/" run :-task.md))
          (M.write spec.prompt_file (task-prompt workspace issue agent)))
        (let [argv (agent.command spec)
              previous (. M.jobs workspace.id)]
          (when (claim-run workspace run)
            (let [job (launch workspace agent spec run argv previous)]
              (set workspace.started true)
              (try workspace M.save)
              (vim.defer_fn #(warn-without-status workspace job) 5000)
              (if (or (not agent.show_on_startup) (agent.show_on_startup))
                  (M.show workspace)
                  (M.open workspace))
              (M.changed)
              (brief-when-ready workspace job workspace.moved_from ?note update)
              nil)))))))

;; note: text the agent gets once it is ready, before any task update.
(fn M.start [workspace ?issue ?note]
  (assert (not M.quitting) "Taskbay is quitting; no agent starts")
  (settle-rename workspace)
  (M.validate workspace)
  (if (M.live_job workspace)
      (M.show workspace)
      (start-agent workspace ?issue ?note)))

;; Stop a running agent and yield until it has exited. Finishing, restarting and
;; deleting all need the agent's terminal down first; worktree changes survive.
;; what-next ends the error's "inspect its terminal".
(fn M.stop_wait [workspace job ?what-next]
  (M.stop workspace)
  (assert (wait-until #job.exited 100)
          (.. "The agent did not stop; inspect its terminal" (or ?what-next ""))))

(fn external? [workspace]
  (and (not (M.live_job workspace)) (owned-elsewhere? workspace)))

(fn assert-not-external [workspace action]
  (settle-rename workspace)
  (assert (not (external? workspace))
          (.. "Another Neovim runs " (tasks.label workspace) "'s agent; " action " it there")))

;; Stop the running agent to restart it; false when the user cancels, or when a second restart
;; confirmed meanwhile already started the new conversation.
(fn stop-to-restart [workspace job]
  (if (not (M.confirm "Restart with the current task"
                      (.. "Restart " (tasks.label workspace)
                          "?\n\nIts conversation stops; worktree changes are kept.")))
      false
      (do
        (M.stop_wait workspace job " before restarting")
        (= job (. M.jobs workspace.id)))))

;; Start a new conversation from the current task, keeping the worktree.
(fn M.restart [workspace]
  (assert-not-external workspace :restart)
  (let [job (M.live_job workspace)]
    (when (or (not job) (stop-to-restart workspace job))
      ;; A restart that cannot start keeps the saved conversation and the finished mark.
      (let [kept (collect [_ field (ipairs session-fields)]
                   (values field (. workspace field)))]
        (set workspace.finished nil)
        (new-conversation workspace)
        (M.save workspace)
        (case (pcall M.start workspace)
          (false err) (do
                        (each [_ field (ipairs session-fields)]
                          (tset workspace field (. kept field)))
                        (M.save workspace)
                        (error err 0)))
        nil))))

;; A path by its resolved directory: the file (or a dangling link) itself may be gone.
(fn directory-key [path]
  (let [dir (vim.fs.dirname path)]
    (.. (or (uv.fs_realpath dir) dir) "/" (vim.fs.basename path))))

;; Buffers of the main checkout show the files a merge changed: unmodified ones reload, edited ones
;; keep their edits, and ones whose file the merge removed say so.
(fn reload-buffer [buf name]
  (if (not (uv.fs_lstat name))
      (M.warn (.. "The merge removed " name ", which is still open"))
      (. vim.bo buf :modified)
      (M.warn (.. "Kept unsaved changes in " name "; the merge changed it on disk"))
      (vim.api.nvim_buf_call buf #(vim.cmd "silent edit!"))))

(fn reload-merged [root names]
  (let [merged (collect [name (names:gmatch "[^%z]+")]
                 (values (directory-key (.. root "/" name)) true))]
    (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
      (let [name (vim.api.nvim_buf_get_name buf)]
        (when (and (vim.api.nvim_buf_is_loaded buf) (= "" (. vim.bo buf :buftype)) (not= "" name)
                   (. merged (directory-key name)))
          (reload-buffer buf name))))))

;; Reload the buffers of root's files that differ from the commit before (in the commit to, else on
;; disk). The merge is in: a buffer that cannot reload must not fail the finish.
(fn reload-since [root before ?to]
  (case (pcall #(reload-merged root (git root :diff :--name-only :--no-renames :-z before
                                         (or ?to "--"))))
    (false problem) (M.warn (.. "Cannot reload merged files: " (tostring problem)))))

;; Files of an unfinished merge in the worktree that are not marked resolved (git add).
(fn unmerged [workspace]
  (records (git workspace.path :diff :--name-only :--diff-filter=U :-z)))

(fn head-commit [path] (vim.trim (git path :rev-parse :HEAD)))

;; Hand the task back to its agent: a running one gets the note, a stopped one resumes with it.
(fn ask-agent [workspace note]
  (if (M.live_job workspace)
      (do
        (assert (M.paste workspace note true)
                "The agent is busy with a question; answer it in its terminal first")
        (M.show workspace))
      (M.start workspace nil note)))

(fn undo-merge [workspace]
  (let [before (head-commit workspace.path)
        changed (git workspace.path :diff :--name-only :--no-renames :-z before "--")]
    (git-long workspace.path :merge :--abort)
    (reload-merged workspace.path changed)
    (M.info (.. "Undid the merge in " (tasks.label workspace) "'s worktree"))))

;; The destination was merged into the worktree and conflicts there: the main checkout is untouched.
(fn resolve-conflicts [workspace files]
  (let [names (.. "- " (table.concat (vim.tbl_map M.clean files) "\n- "))
        ask "Ask the agent to resolve them"
        undo "Undo the merge in the worktree"
        choice (M.choose ["Resolve them myself" ask undo]
                         (.. (tasks.label workspace)
                             " has merge conflicts\n\nIn its worktree (your checkout is unchanged):\n"
                             names "\nOnce they are resolved and marked with git add, finish again."))]
    (if (= ask choice)
        (ask-agent workspace
                   (.. "Finishing this task merged its destination branch into this worktree, with conflicts in:\n"
                       names
                       "\n\nResolve every conflict, keeping the intent of both sides, and mark each file with git add. "
                       "Run the relevant tests and report the result. Do not commit or abort the merge."))
        (= undo choice) (undo-merge workspace)
        choice (M.open workspace))
    (M.changed)))

;; Merge the destination's commit into the task branch, in its worktree, so conflicts never reach the
;; main checkout and the check sees what will land. Returns the conflicting files.
(fn merge-destination [workspace primary commit]
  (let [path workspace.path]
    (if (git-ok? path :merge-base :--is-ancestor commit :HEAD) []
        (let [before (head-commit path)
              message (.. "Merge " primary.branch " into " workspace.branch)
              ;; rerere.autoUpdate would mark conflicts resolved, unseen, and still stop the merge
              result (M.run [:git :merge :--ff :--no-rerere-autoupdate :-m message commit] path true nil
                            M.long)
              files (if (= 0 result.code) [] (unmerged workspace))]
          (when (and (not= 0 result.code) (= 0 (length files)))
            ;; nothing to resolve: a hook refused it, say
            (M.run [:git :merge :--abort] path true)
            (error (: "Cannot merge %s into %s: %s" :format primary.branch workspace.branch
                      (vim.trim (.. result.stderr "\n" result.stdout)))
                   0))
          (reload-since path before)
          files))))

;; settings.finish_check in the worktree; true when the task may land.
(fn passes-check? [workspace]
  (case (. (M.settings) :finish_check)
    command (do
              (M.info (.. "Checking " (tasks.label workspace) ": " command))
              (case (shell command workspace)
                (reason output)
                (let [ask "Ask the agent to fix it"
                      anyway "Finish anyway"
                      choice (M.choose [:Cancel ask anyway]
                                       (: "The check failed for %s (%s)\n\n%s\n%s" :format
                                          (tasks.label workspace) reason command output))]
                  (when (= ask choice)
                    (ask-agent workspace
                               (: (.. "The check that runs before this task is finished failed (%s): %s\n\n%s\n\n"
                                      "Fix the cause in this worktree, run the check again and report the result. Do not commit.")
                                  :format reason command output)))
                  (= anyway choice))
                _ true))
    _ true))

(fn count-or-fail [path]
  (let [(count problem) (changed-count path)]
    (assert count (.. "Cannot inspect worktree status: " (tostring problem)))
    count))

;; Stop a running agent and commit any uncommitted worktree changes before finishing.
(fn commit-worktree [workspace ?job]
  (when ?job (M.stop_wait workspace ?job " before finishing"))
  ;; git add -A would mark conflicts as resolved and commit their markers.
  (assert (= 0 (length (unmerged workspace)))
          "The worktree has unresolved merge conflicts; finish again to handle them")
  ;; Count again: files can change while the dialog is open or before the agent has stopped.
  (let [count (count-or-fail workspace.path)
        ;; A merge resolved to the task's own side changes no file but still needs its commit.
        merging (git-ok? workspace.path :rev-parse :--verify :--quiet :MERGE_HEAD)]
    (when (or (< 0 count) merging)
      (git-long workspace.path :add :-A)
      (git-long workspace.path :commit :-m (tasks.label workspace))
      (set workspace.files 0))))

;; The primary checkout must still be on the branch the user confirmed. Returns its commit.
(fn destination [primary what]
  (let [branch (current-branch primary.path)]
    (assert (= primary.branch branch)
            (.. what " branch changed; expected " primary.branch ", found "
                (if (= "" branch) "detached HEAD" branch) ". Review and finish again"))
    (head-commit primary.path)))

;; Whether merging the task may fast-forward. Once the destination was merged into the task branch
;; (now or in an earlier finish), a fast-forward would make the task's commits the destination's
;; first-parent history: merge with a commit then.
(fn fast-forward? [workspace primary before]
  (let [commits (git primary.path :rev-list :--first-parent :--parents :--end-of-options
                     (.. before ".." workspace.branch) "--")
        oldest (: (vim.trim commits) :match "[^\n]*$")]
    (or (= "" oldest) (= before (. (vim.split oldest " ") 2)))))

;; Merge workspace.branch, which already holds the destination's commit before, into the primary
;; checkout's current branch.
(fn land [workspace primary before]
  (assert (= before (destination primary "Merge destination"))
          (.. primary.branch " got new commits while finishing; finish again to include them"))
  ;; Git itself refuses a merge that would overwrite uncommitted changes in the primary checkout.
  (let [how (if (fast-forward? workspace primary before) :--ff :--no-ff)]
    (case (pcall git-long primary.path :merge how :--no-edit "--" workspace.branch)
      (false err) (error (.. "Merge failed: " (tostring err) "\nResolve in " primary.path
                             " or back out with: git merge --abort")
                         0))))

;; Land the task and mark it finished. Two merges at once would leave the checkout half-merged.
(fn finish-local [workspace primary primary-label before]
  (M.claimed (.. :merge- (vim.fn.sha256 workspace.common)) primary-label #(land workspace primary before))
  (reload-since primary.path before :HEAD)
  (let [verb (if workspace.finished " merged again" " finished")]
    (set workspace.finished true)
    (M.save workspace)
    (close-tabs workspace)
    (M.changed)
    (M.info (.. (tasks.label workspace) verb ": " workspace.branch " -> " primary.branch " in "
                primary-label))))

(fn filled [?text] (when (and ?text (not= "" ?text)) ?text))

(fn tracked-remote [path branch]
  (filled (git-now path :config :--get (.. :branch. branch :.remote))))

;; The Git remote name to push workspace.branch to (branch tracking, primary tracking, origin, or sole remote).
(fn push-remote [workspace primary]
  (or (tracked-remote workspace.path workspace.branch)
      (tracked-remote primary.path primary.branch)
      (let [names (vim.split (or (git-now primary.path :remote) "") "\n"
                             {:plain true :trimempty true})]
        (assert (< 0 (length names)) (.. "No Git remote configured to push " workspace.branch))
        (if (vim.tbl_contains names :origin) :origin (. names 1)))))

(fn open-pr [workspace remote repo]
  (let [recorded (and (= :table (type workspace.pr)) (= :number (type workspace.pr.number))
                      remote.pr_status
                      (case (pcall remote.pr_status repo workspace.pr.number)
                        (where (true status) status (= :open status.state)) status))
        pr (or recorded (and remote.find_pr (remote.find_pr repo workspace.branch)))]
    (when (and pr (= :open pr.state)) pr)))

;; body with the line that closes the issue the task was imported from. Origins are
;; "<host>/<owner>/<repo>#<number>" (tasks.identity). GitHub closes "#N" in the PR's own
;; repository and "owner/repo#N" elsewhere on the same host; an issue on another host cannot be linked.
(fn closing-body [workspace repo body]
  (let [origin (case (pcall tasks.get_meta workspace)
                 (true meta) (M.text meta.origin))
        (host issue-repo number) (: (or origin "") :match "^([^/]+)/([^#]+)#(%d+)$")]
    (if (not= host repo.host) body
        (let [ref (.. (if (= issue-repo repo.repo) "" issue-repo) "#" number)
              closes (vim.regex (.. "\\v\\c<(close[sd]?|fix(e[sd])?|resolve[sd]?):? +\\V" ref "\\v\\d@!"))]
          (if (closes:match_str body) body
              (.. body (if (= "" body) "" "\n\n") "Closes " ref))))))

(fn create-pr [workspace primary remote repo]
  (let [task (case (pcall tasks.get workspace) (true task) task _ {})]
    (remote.create_pr repo
                      {:head workspace.branch
                       :base primary.branch
                       :title (or (filled task.title) (tasks.label workspace))
                       :body (closing-body workspace repo (or task.body ""))})))

;; Push workspace.branch and open (or update) a Pull Request on GitHub for review and merge.
(fn finish-pr [workspace primary remote repo]
  (destination primary "PR base")
  (let [existing (open-pr workspace remote repo)]
    (when (not existing)
      (let [ahead (git workspace.path :rev-list :--count :--end-of-options
                       (.. primary.branch ".." workspace.branch) "--")]
        (assert (< 0 (or (tonumber (vim.trim ahead)) 0))
                (.. "No commits on " workspace.branch " ahead of " primary.branch
                    "; nothing to open a PR for"))))
    (let [remote-name (push-remote workspace primary)
          head (or (and existing (filled existing.head)) workspace.branch)
          push-ref (if (= head workspace.branch) head (.. workspace.branch ":" head))]
      (case (pcall git-long workspace.path :push :-u "--" remote-name push-ref)
        (false err) (error (: "Push failed for %s (%s): %s\nPull or rebase in %s, then finish again"
                              :format workspace.branch remote-name (tostring err) workspace.path)
                           0)))
    (let [pr (or existing (create-pr workspace primary remote repo))]
      (set workspace.pr {:number pr.number :url pr.url :state (or pr.state :open)})
      (set workspace.finished nil)
      (M.save workspace)
      (close-tabs workspace)
      (M.changed)
      (M.info (: "%s PR #%d for %s: %s" :format (if existing :Updated :Opened) pr.number
                 (tasks.label workspace) (or pr.url ""))))))

;; The tracker and its repository for a pull request, when settings and checkout allow one.
(fn pr-target [settings primary]
  (when (not= :local settings.finish_mode)
    (let [remote (M.remote)
          (ok repo) (when (and settings.remote_enabled remote.create_pr
                               (filled (git-now primary.path :remote)))
                      (pcall remote.repository primary.path))
          available (and ok repo repo.repo)]
      (when (= :pr settings.finish_mode)
        (assert settings.remote_enabled "GitHub integration is disabled; enable it before finishing via PR")
        (assert available "No GitHub repository available to open a PR"))
      (when available (values remote repo)))))

(fn finish-message [workspace primary primary-label running count settings ?repo]
  (.. "Finish " (tasks.label workspace) "\n\n"
      (if running "The agent is stopped first; worktree changes are kept.\n" "")
      "Worktree: "
      (if (= 0 count) :clean
          (: "%d changed %s will be committed" :format count (if (= 1 count) :file :files)))
      "\n"
      (if (not= :pr settings.finish_mode)
          (.. "Merges " workspace.branch " into " primary.branch " (at " primary-label ")\n")
          "")
      (if ?repo
          (.. "PR target: " ?repo.repo " (" workspace.branch " -> " primary.branch ")\n")
          "")
      (if settings.finish_check (.. "Check: " settings.finish_check "\n") "")
      (if workspace.finished "Already finished before; the merge is repeated." "")))

;; Finish a task: stop the agent if it is still running, commit whatever the agent left
;; in its worktree, run the check, and either merge locally or push and open a GitHub PR for review.
;; A human decision from the panel (m); agents never merge.
(fn M.finish [workspace]
  (assert-not-external workspace :finish)
  (M.validate workspace)
  (assert (= :local workspace.source) "Only local tasks are finished this way")
  (let [job (M.live_job workspace)
        ;; The primary checkout is the main worktree (listed first), never another task's worktree.
        primary (. (M.worktrees workspace.path) 1)
        _ (assert (and primary (not= primary.path workspace.path))
                  "The task runs in the main checkout; finish it there by hand")
        _ (assert primary.branch "No checked-out branch in the primary worktree to merge into")
        count (count-or-fail workspace.path)
        conflicts (unmerged workspace)]
    (if (< 0 (length conflicts))
        (resolve-conflicts workspace conflicts)
        (let [settings (M.settings)
              (remote repo) (pr-target settings primary)
              primary-label (M.tilde primary.path)
              merge (if job "Stop the agent, commit and merge" "Commit and merge")
              open-pr (if job "Stop the agent, commit, push and open PR" "Commit, push and open PR")
              choices [:Cancel]]
          (when (not= :pr settings.finish_mode) (table.insert choices merge))
          (when repo (table.insert choices open-pr))
          (let [message (finish-message workspace primary primary-label job count settings repo)
                chosen (M.choose choices message)]
            (if (= merge chosen)
                (do
                  (commit-worktree workspace job)
                  (let [before (destination primary "Merge destination")
                        conflicts (merge-destination workspace primary before)]
                    (if (< 0 (length conflicts)) (resolve-conflicts workspace conflicts)
                        (passes-check? workspace)
                        (finish-local workspace primary primary-label before))))
                (= open-pr chosen)
                (do
                  (commit-worktree workspace job)
                  (when (passes-check? workspace) (finish-pr workspace primary remote repo)))))))
    nil))

;; Poll open Pull Requests for workspaces in repo and mark merged ones finished.
(fn M.sync_prs [repo]
  (let [remote (M.remote)
        counts {:merged 0 :closed 0}]
    (fn sync [workspace known-pr]
      (case (pcall remote.pr_status repo known-pr.number)
        ;; (unless the task got another one, or was deleted, meanwhile)
        (where (true pr) pr (= known-pr workspace.pr) (or (= :merged pr.state) (= :closed pr.state)))
        (do
          (set workspace.pr {:number pr.number :url (or pr.url known-pr.url) :state pr.state})
          (when (= :merged pr.state) (set workspace.finished true))
          (M.save workspace)
          (when (= :merged pr.state) (close-tabs workspace))
          (tset counts pr.state (+ 1 (. counts pr.state))))))
    (when remote.pr_status
      ;; a list: tasks may be started while this waits
      (each [_ workspace (ipairs (vim.tbl_values M.workspaces))]
        (let [(ok in-repo) (pcall M.inside (or workspace.task_root workspace.path) repo.root)
              pr workspace.pr]
          (when (and ok in-repo (= :table (type pr)) (= :open pr.state) (= :number (type pr.number)))
            (sync workspace pr)))))
    (when (< 0 (+ counts.merged counts.closed)) (M.changed))
    counts))

(fn starting? [workspace]
  (let [name (. (or workspace.busy {}) :name)]
    (or (= :start name) (= :restart name))))

;; The task has an agent to stop: running, or still starting.
(fn M.stoppable [workspace]
  (or (not= nil (M.live_job workspace)) (starting? workspace)))

;; A stop the user asks for (x in the panel, the stop key, :TaskbayStop): the agent stops and the
;; task's tabs close. The worktree and conversation stay; Enter or p in the panel brings them back.
;; Finishing, restarting, deleting and quitting stop agents through M.stop and handle tabs themselves.
(fn M.stop_task [workspace]
  (if (not (M.stoppable workspace)) false
      (do
        (case (M.live_job workspace)
          job (M.stop_wait workspace job)
          _ (M.stop workspace))
        (close-tabs workspace)
        (M.changed)
        true)))

(fn M.stop [workspace]
  (let [job (M.live_job workspace)]
    (if job
        (do
          (set job.activity :stopping)
          (set job.stop_requested true)
          (vim.fn.jobstop job.channel)
          (M.changed))
        (starting? workspace)
        (do
          (set workspace.stop_pending true)
          (M.info (.. (tasks.label workspace) " is still starting; its agent will not start"))))))

(fn modified? [buf]
  (and (vim.api.nvim_buf_is_loaded buf) (. vim.bo buf :modified)))

;; The buffers showing the task's text or fields; none may have unsaved changes.
(fn collect-task-buffers [target]
  (let [(found task-path) (pcall tasks.file target)
        id (tasks.identity target)]
    (icollect [_ buf (ipairs (vim.api.nvim_list_bufs))]
      (when (or (and found (= task-path (vim.api.nvim_buf_get_name buf)))
                (and (vim.api.nvim_buf_is_loaded buf) (= id (. vim.b buf :taskbay_fields_for))))
        (assert (not (modified? buf))
                (.. "Save or discard modified task buffers before deleting " (tasks.label target)))
        buf))))

(fn M.delete_pending [target]
  ;; A stale "new" row: the task may have been started meanwhile (from another row, key or editor).
  (let [key (tasks.identity target)]
    (assert (not (. preparing-tasks key))
            (.. (tasks.label target) " is being started; delete it once its row shows it"))
    (each [_ workspace (pairs M.workspaces)]
      (assert (or (not= :local workspace.source) (not= key (tasks.identity workspace)))
              (.. (tasks.label target)
                  " has a worktree now; refresh the panel and delete it from its row"))))
  (let [owned (collect-task-buffers target)]
    (tasks.delete target)
    (wipe-buffers owned)
    (M.changed)))

;; Raises when a file of the worktree, or a buffer in the task's tabs, has unsaved changes.
(fn assert-saved [workspace worktree-buffers]
  (let [message (.. "Save or discard modified files before deleting " (tasks.label workspace))]
    (each [_ buf (ipairs worktree-buffers)]
      (assert (not (modified? buf)) message))
    (each [_ tab (ipairs (tabs-of workspace))]
      (each [_ win (ipairs (vim.api.nvim_tabpage_list_wins tab))]
        (let [options (. vim.bo (vim.api.nvim_win_get_buf win))]
          ;; The agent's own terminal goes with the task.
          (assert (or (= :terminal options.buftype) (not options.modified)) message))))))

(fn remove-worktree [workspace root missing]
  (if missing
      (unregister root workspace.path)
      (do
        (M.validate workspace)
        (git-long root :worktree :remove :--force workspace.path)))
  ;; Task numbers are reused, so the branch goes too; the user confirmed losing its work.
  (let [removed (M.run [:git :branch :-D workspace.branch] root true)]
    ;; Optional: the branch may be gone already. One that stays would be adopted, with its commits,
    ;; by a later task with this number: say so.
    (when (and (not= 0 removed.code) (branch-exists? root workspace.branch))
      (M.warn (.. "Kept branch " workspace.branch ": " (vim.trim (or removed.stderr ""))
                  "; delete it by hand before a new task takes number " workspace.number)))))

;; The worktree, branch, task file and saved state.
(fn remove-task [workspace]
  ;; Another editor may have renamed the worktree since. It, or the task file, may also be gone (removed
  ;; externally, or a partially failed delete); tolerate that so a stale row can always be cleaned.
  (when (not (uv.fs_stat workspace.path)) (M.reattach workspace))
  (remove-worktree workspace (assert workspace.task_root "Local task repository is missing")
                   (not (uv.fs_stat workspace.path)))
  (tasks.delete workspace)
  (set workspace.deleted true)
  (let [dir (directory workspace)]
    (assert (or (= 0 (vim.fn.delete dir :rf)) (not (uv.fs_stat dir)))
            (.. "Cannot remove workspace state: " dir))))

(fn M.delete [workspace]
  (assert (= :local workspace.source) "Only local tasks can be deleted")
  (assert (not (deleted-elsewhere? workspace)) "The task was already deleted in another editor")
  (assert-not-external workspace :delete)
  (when (not (uv.fs_stat workspace.path)) (M.reattach workspace))
  (let [job (. M.jobs workspace.id)
        ;; Every check runs before anything changes, so a refused delete leaves the agent running.
        task-buffers (collect-task-buffers workspace)
        worktree-buffers (file-buffers workspace.path)]
    (assert-saved workspace worktree-buffers)
    ;; The caller has already confirmed the deletion; a running agent is stopped first
    ;; (its worktree changes were kept only until this point anyway).
    (when (M.live_job workspace) (M.stop_wait workspace job ", then delete again"))
    (close-tabs workspace)
    (M.claimed workspace.id (tasks.label workspace) #(remove-task workspace))
    (wipe-buffers task-buffers)
    (wipe-buffers worktree-buffers)
    (when job
      (close-watcher job)
      (wipe-buffers [job.buf])) ; the stopped agent's terminal is hidden, not closed with its tabs
    (tset M.jobs workspace.id nil)
    (tset M.workspaces workspace.id nil)
    (M.changed)))

(fn continue-text [workspace]
  (let [task (when (= :local workspace.source)
               (case (pcall tasks.get workspace) (true task) task))]
    (.. (if (= "no changes" (M.status workspace))
            (.. "Your last turn left the worktree unchanged, so the task is not done. Implement it now in this "
                "worktree with your tools, then report what changed.")
            "Continue this task where you left off in this worktree, then report what changed.")
        (if task (unchecked-section task) "")
        (if (and task (<= 3 (. (tasks.actions task) :done)))
            "\n(Run /compact first if your context is getting full.)"
            ""))))

;; Ask a live, settled agent to keep going; Enter is sent after the paste so the agent submits it.
(fn M.continue [workspace]
  (let [job (M.live_job workspace)]
    (assert job "Start the agent first (p)")
    (assert (= :idle job.activity)
            (.. "The agent is " (tostring job.activity) "; continue once it is idle"))
    (assert (M.paste workspace (continue-text workspace) true)
            "The agent exited before it could be asked to continue")
    ;; Until the agent's next snapshot: a second c must not ask again.
    (set job.activity :working)
    (M.changed)
    ;; No turn started (the paste went to one of pi's own selectors, which report nothing): not working.
    (let [sequence job.sequence]
      (vim.defer_fn (fn []
                      (when (and (= job (M.live_job workspace)) (= sequence job.sequence)
                                 (= :working job.activity))
                        (set job.activity :idle)
                        (M.changed)))
                    10000))
    (M.info (.. "Asked " (tasks.label workspace) " to continue"))))

(fn assert-nothing-modified []
  (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
    (let [options (. vim.bo buf)]
      (assert (not (and options.modified (or (= "" options.buftype) (= :acwrite options.buftype))))
              "Save or discard modified files before :TaskbayQuit. Agents are still running."))))

(fn stop-all-agents []
  ;; From here no agent starts: a restart or start still waiting would outlive the quit. The
  ;; agents are listed again, as one may have started while the dialog was open.
  (set M.quitting true)
  (each [id job (pairs M.jobs)]
    (when (and (not job.exited) (. M.workspaces id)) (M.stop (. M.workspaces id))))
  (let [stopped (vim.wait 4000 #(= 0 (M.live)) 20)]
    (set M.quitting false)
    (assert stopped (.. "Agents are still stopping; inspect " (M.key :panel) " before quitting"))))

(fn M.quit []
  (M.task (fn []
            (assert-nothing-modified)
            (let [live (M.live)
                  prompt (: "Stop %d %s and quit?\n\nWorktrees and sessions are kept." :format live
                            (if (= 1 live) :agent :agents))]
              (if (= 0 live) (vim.cmd.qall)
                  (M.confirm "Stop agents and quit" prompt)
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

(fn M.status [workspace]
  (let [job (. M.jobs workspace.id)
        stopped (or (not job) job.exited)]
    (or (and stopped (or (and workspace.finished :finished) (and (external? workspace) :external)
                         (pr-status workspace)))
        (if (not job)
            (if (not (uv.fs_stat workspace.path)) :missing
                workspace.started :stopped
                :prepared)
            (not= :idle job.activity) job.activity
            (= :error job.outcome) :error
            (changed-nothing? workspace job) "no changes"
            :idle))))

;; The rows of one git diff; base compares with a commit, staged the index with HEAD.
(fn diff-rows [workspace ?base staged]
  (let [argv [:git :--no-pager :diff :--no-ext-diff :--no-textconv :--name-status :-z :-M]
        kind (if ?base :issue staged :staged :unstaged)]
    (if ?base (table.insert argv ?base)
        staged (table.insert argv :--cached))
    (table.insert argv "--")
    (let [output (. (M.run argv workspace.path) :stdout)
          fields (records output)
          rows []]
      (var i 1)
      (while (<= i (length fields))
        (let [status (. fields i)
              renamed (status:match "^[RC]")
              old (if renamed (. fields (+ i 1)))
              path (. fields (+ i (if renamed 2 1)))]
          (assert path "Invalid git diff record")
          (set i (+ i (if renamed 3 2)))
          (table.insert rows
                        {:file path
                         : old
                         : status
                         :cwd workspace.path
                         : staged
                         :base ?base
                         :text (: "%s [%s] %s" :format status kind
                                  (M.clean (if old (.. old " -> " path) path)))})))
      rows)))

(fn M.files [workspace ?scope]
  (assert (or (= nil ?scope) (= :working ?scope) (= :issue ?scope))
          (.. "Unknown diff scope: " (tostring ?scope)))
  (let [rows (if (= :issue ?scope)
                 (diff-rows workspace workspace.base_sha false)
                 (vim.list_extend (diff-rows workspace nil false) (diff-rows workspace nil true)))
        untracked (git workspace.path :ls-files :--others :--exclude-standard :-z)]
    (each [_ path (ipairs (records untracked))]
      (table.insert rows {:file path
                          :cwd workspace.path
                          :untracked true
                          :text (.. "? [untracked] " (M.clean path))}))
    rows))

;; Take over the title, file name and checklist progress of the task as it reads now.
(fn M.follow_task [workspace task]
  (set workspace.task_error nil)
  ;; actions_*: progress over the task's action list, shown next to the title in the panel.
  (let [progress (if (= :local workspace.source) (tasks.actions task) {})]
    (var changed false)
    (each [field value (pairs {:title (M.clean task.title)
                               :task_file task.task_file
                               :actions_done progress.done
                               :actions_total progress.total})]
      (when (not= value (. workspace field))
        (tset workspace field value)
        (set changed true)))
    (when changed
      (M.save workspace)
      (M.changed))))

(fn refresh-local [workspace]
  (when (= :local workspace.source)
    (case (pcall tasks.get workspace)
      (true task) (M.follow_task workspace task)
      (_ err) (let [message (tostring err)]
                (when (not= message workspace.task_error)
                  (M.warn (.. "Cannot read " (tasks.label workspace) ": " message)))
                (set workspace.task_error message)))))

;; Point the saved agent session at the moved worktree: pi resumes in its header's cwd.
(fn move-session [workspace old-path]
  (let [file workspace.session_file]
    (when (and file (uv.fs_stat file))
      (let [raw (assert (read-bytes file) (.. "Cannot read " file))
            newline (raw:find "\n" 1 true)
            (ok header) (pcall vim.json.decode (if newline (raw:sub 1 (- newline 1)) raw))]
        (when (and ok (= :table (type header)) (= :session header.type) (= :string (type header.cwd)))
          (case (pcall M.real header.cwd)
            (where (true cwd) (= old-path cwd))
            (do
              (set header.cwd workspace.path)
              (M.write file (.. (vim.json.encode header) (if newline (raw:sub newline) ""))))))))))

;; An editor killed while it renamed the worktree did not save the new name, and another editor's rename
;; is not known here: take the path and branch that Git has for the task.
(fn M.reattach [workspace]
  (let [root (M.checkout_of workspace)
        old-path workspace.path
        ;; (the main checkout, listed first, is never a task's worktree)
        entry (when (and root (uv.fs_stat root) (not workspace.renaming))
                (: (: (vim.iter (M.worktrees root)) :skip 1) :find
                   #(and $.branch (tasks.owns_branch workspace $.branch) (uv.fs_stat $.path))))]
    (when (and entry (or (= old-path entry.path) (not (uv.fs_stat old-path))))
      (set workspace.path entry.path)
      (set workspace.branch entry.branch)
      (when (not= old-path entry.path)
        (set workspace.moved_from (if workspace.started (or workspace.moved_from old-path)))
        (try workspace #(move-session workspace old-path)))
      (M.save workspace))))

;; Name buf after the moved file target and bring it in step with that file.
(fn follow-file [buf target]
  (M.rename_buffer buf target)
  (when (and (vim.api.nvim_buf_is_loaded buf) (uv.fs_stat target))
    ;; Rewriting identical content clears the "not edited" state so plain :w keeps working.
    ;; When the file changed on disk (the agent edited it) the unmodified buffer is stale:
    ;; reload it rather than overwrite the agent's work.
    (let [options (. vim.bo buf)
          lines (vim.api.nvim_buf_get_lines buf 0 -1 false)
          text (.. (table.concat lines "\n") (if (and options.eol (< 0 (length lines))) "\n" ""))]
      (if (and (= text (read-bytes target)) (= :unix options.fileformat))
          (vim.cmd "silent noautocmd write!")
          options.modified
          ;; Edited while Git moved the worktree: keep the edits; the user saves them.
          (M.warn (.. "Kept unsaved changes in " target
                      "; :write! saves them over the moved file"))
          (vim.cmd "silent edit!")))))

;; Tabs and buffers follow the worktree from old-path to its new place.
(fn follow-worktree [workspace old-path]
  (fn moved [path] (.. workspace.path (path:sub (+ 1 (length old-path)))))
  (each [_ tab (ipairs (tabs-of workspace))]
    (vim.api.nvim_win_call (vim.api.nvim_tabpage_get_win tab) #(tcd workspace.path)))
  ;; Each buffer on its own: one that cannot be written must not leave the others on the old path.
  (each [_ buf (ipairs (file-buffers old-path))]
    (let [target (moved (vim.api.nvim_buf_get_name buf))]
      (case (pcall vim.api.nvim_buf_call buf #(follow-file buf target))
        (false problem) (M.warn (.. "Cannot update the buffer of " target ": "
                                    (tostring problem))))))
  (forget-roots)
  (M.info (.. "Moved " (tasks.label workspace) "'s worktree to " workspace.path)))

(fn move-worktree [root old-path path old-branch branch]
  (when (not= branch old-branch) (git root :branch :-m old-branch branch))
  (when (not= path old-path)
    (case (pcall git-long root :worktree :move old-path path)
      (false err) (do
                    (when (not= branch old-branch)
                      (M.run [:git :branch :-m branch old-branch] root true))
                    (error err 0)))))

(fn rename-worktree [workspace busy?]
  (let [old-path workspace.path
        old-branch workspace.branch]
    (when (pcall M.validate workspace)
      (let [root (. (M.worktrees old-path) 1 :path)
            (path branch) (free-name root (vim.fs.dirname old-path) workspace workspace.common
                                     workspace)
            moves (not= path old-path)]
        (when (and (or moves (not= branch old-branch)) (not (busy?)))
          (move-worktree root old-path path old-branch branch)
          (set workspace.path (M.real path))
          (set workspace.branch branch)
          ;; Saved before the session moves: the worktree already moved, so the saved path must follow
          ;; even when updating the session file fails.
          (when moves
            (set workspace.moved_from (if workspace.started (or workspace.moved_from old-path))))
          (M.save workspace)
          (when moves
            (case (pcall move-session workspace old-path)
              (false err) (M.warn (.. "Moved " (tasks.label workspace)
                                      "'s worktree, but its agent session was not updated: "
                                      (tostring err))))
            (follow-worktree workspace old-path)))))))

(var renaming false)

;; Whether the worktree is Taskbay's to rename and no longer carries the task's name. Only Taskbay's
;; own <repo>-worktrees/ entries; adopted worktrees elsewhere keep their place.
(fn misnamed? [workspace]
  (let [parent (vim.fs.basename (vim.fs.dirname workspace.path))]
    (and (parent:find "%-worktrees$") (uv.fs_stat workspace.path)
         (not (M.live_job workspace)) (not (external? workspace))
         ;; Named after the task already: no Git needed. Every panel, tab switch and focus refreshes.
         (let [stem (tasks.stem workspace)]
           (not (and (= stem (vim.fs.basename workspace.path))
                     (= workspace.branch (tasks.branch workspace stem))))))))

;; Keep the worktree directory and branch named after the task ("3-add-a-farewell-function"):
;; after a title change, and for worktrees made before names had titles. Waits while an agent
;; runs, another editor owns the task or a file under the worktree has unsaved changes.
(fn M.rename [workspace]
  (let [old-path workspace.path
        busy? (fn []
                (or workspace.busy workspace.deleted (M.live_job workspace)
                    (accumulate [found false _ buf (ipairs (file-buffers old-path)) &until found]
                      (modified? buf))))]
    (when (and (not renaming) (not workspace.busy) (not workspace.deleted) (misnamed? workspace)
               (not (busy?)))
      ;; Set before any yielding Git call (validate, worktrees) so start/finish/delete wait for it.
      (set renaming true)
      (set workspace.renaming true)
      (let [(ok err) (pcall M.claimed workspace.id (tasks.label workspace) #(rename-worktree workspace busy?))]
        (set renaming false)
        (set workspace.renaming nil)
        (M.changed)
        (when (not ok)
          (M.warn (.. "Cannot rename " (tasks.label workspace) "'s worktree: " (tostring err))))))))

;; A delete removes the worktree meanwhile: refreshing it would only report noise.
(fn gone? [workspace]
  (or workspace.deleted (and workspace.busy (= :delete workspace.busy.name))))

;; Record a refresh's changed-file count, or why there is none.
(fn record-count [workspace ?count ?message]
  (if ?count
      (let [status (M.status workspace)
            files workspace.files
            git-error workspace.git_error]
        (set workspace.files ?count)
        (set workspace.git_error nil)
        (set workspace.refreshed_at (uv.hrtime))
        (when (or (not= files ?count) (not= nil git-error) (not= status (M.status workspace)))
          (M.changed)))
      (do
        (when (not= ?message workspace.git_error)
          (M.notify (.. "Cannot refresh " (tasks.label workspace) ": " ?message)))
        (set workspace.files nil)
        (set workspace.git_error ?message)
        (M.changed))))

(fn count-changes [workspace]
  (set workspace.refreshing true)
  (set workspace.refresh_runs (+ 1 (or workspace.refresh_runs 0)))
  (let [run workspace.refresh_runs
        ;; Git cannot even spawn when the worktree vanished meanwhile; refreshing must still be cleared.
        (spawned count message) (pcall changed-count workspace.path)]
    (set workspace.refreshing false)
    (if (gone? workspace)
        (do
          ;; callers waiting on this run may go on
          (set workspace.refreshed_run run)
          (set workspace.refresh_again false))
        workspace.refresh_again
        (do
          (set workspace.refresh_again false)
          (M.refresh workspace))
        (do
          (set workspace.refreshed_run run)
          (if spawned
              (record-count workspace count message)
              (record-count workspace nil (M.clean count)))))))

;; A refresh requested while one runs (e.g. an agent settling) must not be dropped:
;; the running one may have read the worktree before the agent's last write.
;; The caller still waits for that rerun, so its counts are current when it returns.
(fn await-rerun [workspace]
  (set workspace.refresh_again true)
  (let [wanted (+ 1 workspace.refresh_runs)]
    (wait-until #(or (<= wanted (or workspace.refreshed_run 0)) (not (uv.fs_stat workspace.path))))))

(fn M.refresh [workspace]
  (when (not (or (gone? workspace) (uv.fs_stat workspace.path) (deleted-elsewhere? workspace)))
    (M.reattach workspace))
  (when (and (not (gone? workspace)) (uv.fs_stat workspace.path))
    (refresh-local workspace)
    (M.rename workspace)
    (settle-rename workspace) ; another refresh may be moving it; count the final path
    (when (uv.fs_stat workspace.path)
      (if workspace.refreshing
          (await-rerun workspace)
          (count-changes workspace)))
    nil))

;; Starting, restarting, finishing and deleting use the worktree across yields: a rename
;; (started by any refresh, e.g. when the agent exits) must not move it meanwhile.
;; One of them at a time per workspace: a start while a delete stops the old agent would run in a
;; removed worktree, and a finish would commit and merge under a restarted agent. Nested calls
;; (restart starting the agent) run in the same coroutine and are allowed.
(fn exclusively [name action]
  (fn done [workspace outer ok ...]
    (when outer
      (set workspace.busy nil)
      (set workspace.stop_pending nil))
    (if ok ... (error (pick-values 1 ...) 0)))
  (fn [workspace ...]
    (let [thread (coroutine.running)
          outer (not workspace.busy)]
      (when (and workspace.busy (not= thread workspace.busy.thread))
        (error (.. (tasks.label workspace) " is busy (" workspace.busy.name
                   "); try again once it is done")
               0))
      (when outer (set workspace.busy {: name : thread}))
      (done workspace outer (pcall action workspace ...)))))

(each [_ name (ipairs [:start :restart :finish :delete])]
  (tset M name (exclusively name (. M name))))

;; LazyVim's root detector: the task's worktree in a task tab, the main checkout in the main tab.
(fn detect-root []
  (case (M.current)
    workspace [workspace.path]
    _ (let [root (or (vim.fs.root 0 :.git) (vim.fn.getcwd))
            home (if (main-tab-current?) (M.home root) root)]
        (if (= home root) [] [home]))))

(fn setup-lazyvim []
  (when (and _G.LazyVim (= :table (type LazyVim.root)) LazyVim.root.detectors)
    (set LazyVim.root.detectors.taskbay detect-root)
    (let [spec (or vim.g.root_spec [:lsp [:.git :lua] :cwd])]
      (table.insert spec 1 :taskbay)
      (set vim.g.root_spec spec))))

;; Entering a task tab or returning from the agent re-counts the task's changed files.
(fn on-return [event]
  (let [entered (= :TabEnter event.event)]
    (when entered
      (forget-roots)
      (sync-tab))
    (case (M.current)
      workspace (do
                  (when (and entered (not opening) (M.live_job workspace)) (M.show workspace))
                  (M.task #(M.refresh workspace))))))

;; Scheduled: the command that changed the window (an :edit, a :split) finishes first. An agent
;; entering a window marks it at once, so a file opened over it before then is still caught.
(fn on-window-change [event]
  (let [win (vim.api.nvim_get_current_win)
        buf (vim.api.nvim_get_current_buf)]
    (when (= :BufWinEnter event.event)
      (when (agent-buffer? buf) (set vim.w.taskbay_agent buf)))
    (vim.schedule #(guard win))))

;; Quitting the last window beside agents closes them too: :q and :wq leave as without them (a
;; commit message edited from Git returns to it).
(fn on-quit []
  (let [win (vim.api.nvim_get_current_win)
        agent? #(agent-buffer? (vim.api.nvim_win_get_buf $))
        others (vim.tbl_filter #(and (not= win $) (not (floating $)))
                               (vim.api.nvim_tabpage_list_wins 0))]
    (when (and (not (floating win)) (not (agent? win)) (< 0 (length others))
               (: (vim.iter others) :all agent?))
      (each [_ other (ipairs others)] (M.hide other)))))

(fn on-exit []
  (let [stopping []]
    (each [id job (pairs M.jobs)]
      (when (not job.exited)
        (vim.fn.jobstop job.channel)
        (table.insert stopping id))
      (close-watcher job)
      (when job.exited (pcall M.unlock (. M.workspaces id))))
    ;; Agents stopped here release their locks once they are gone, so the next session does not
    ;; find them owned; one that outlives the wait keeps its lock (start offers recovery).
    (let [channels (vim.tbl_map #(. M.jobs $ :channel) stopping)
          codes (if (< 0 (length channels)) (vim.fn.jobwait channels 2000) [])]
      (each [index code (ipairs codes)]
        (when (not= -1 code) (pcall M.unlock (. M.workspaces (. stopping index))))))))

(fn M.setup []
  (when (not initialized)
    (set initialized true)
    (let [group (vim.api.nvim_create_augroup :taskbay {:clear true})
          on (fn [event callback ?pattern] (M.on event {: group :pattern ?pattern} callback))]
      (setup-lazyvim)
      (sync-tab)
      (on [:TabEnter :TermLeave :FocusGained] on-return)
      (on [:BufWinEnter :WinNew] on-window-change)
      (on :QuitPre on-quit)
      (on :TabClosed #(vim.schedule restore-main-tab))
      (on :WinLeave #(set left-float (floating 0)))
      (on :VimLeavePre on-exit)
      nil)))

M
