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
                     :pause :<F7>
                     :live :<leader>al
                     :quit :<leader>aq
                     :stop :<leader>ax
                     :remote :<leader>aG
                     :diff :<leader>ad
                     :task :<leader>av
                     :send :<leader>as
                     :diagnostics :<leader>aD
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
   ;; live sync: follow agent edits in Neovim, pace edits, and guard with LSP/Treesitter/check_cmd
   :live {:enabled false :delay_ms 2000 :check_debounce_ms 400 :check_cmd nil}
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
      (check-setting (or (= nil user.live) (= :table (type user.live))) :live "a table")
      (set settings.live (vim.tbl_extend :force (. (default-settings) :live) (or user.live {})))
      (check-setting (= :boolean (type settings.live.enabled)) :live.enabled "a boolean")
      (each [_ name (ipairs [:delay_ms :check_debounce_ms])]
        (let [val (. settings.live name)]
          (check-setting (and (= :number (type val)) (<= 0 val)) (.. "live." name)
                         "a non-negative number")))
      (check-setting (or (= nil settings.live.check_cmd) (filled-string? settings.live.check_cmd))
                     :live.check_cmd "a shell command")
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

(fn filled [?text] (when (not= "" ?text) ?text))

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

(fn M.sleep [ms] (await #(vim.defer_fn $ ms)))

;; Polls done() every 50 ms, at most tries (default 600) times; true once it holds.
(fn wait-until [done ?tries]
  (or (faccumulate [held false _ 1 (or ?tries 600) &until held]
        (or (done) (do (M.sleep 50) false)))
      (done)))

;; ms that commands which change repositories get (others 30 s): a pre-commit hook or a large checkout
;; killed half-way leaves partial state behind.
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
;; Neovim's screen. Past its timeout a command ends with all it started, politely first: Git then
;; removes its locks.
(fn M.run [argv cwd ?optional ?stdin ?timeout]
  (assert (coroutine.running) "Taskbay commands must run inside task()")
  (assert (or (not cwd) (uv.fs_stat cwd)) (.. "Directory is missing: " (tostring cwd)))
  (let [opts {: cwd :stdin ?stdin :detach true :env {:GIT_TERMINAL_PROMPT :0}}]
    (var (timer signal) nil)
    (fn start [done]
      (let [{: pid} (M.outside_git #(vim.system argv opts done))]
        (set timer (assert (uv.new_timer)))
        (timer:start (or ?timeout 30000) 2000
                     (fn []
                       (set signal (if signal :sigkill :sigterm))
                       (uv.kill (- pid) signal)))))
    (let [result (await start)]
      (timer:close)
      ;; A process that was killed (for its memory, say) has code 0, but did not succeed.
      (set result.code (if signal 124 (not= 0 result.signal) (+ 128 result.signal) result.code))
      (when (and (not= 0 result.code) (not ?optional))
        (error (: "%s failed (%d): %s" :format (. argv 1) result.code
                  (vim.trim (or (filled result.stderr) result.stdout)))
               0))
      result)))

;; A prompt's first line is the title of the menu; the rest shows above the choices.
(fn M.choose [items prompt]
  (let [[title & details] (vim.split (vim.trim prompt) "\n")
        details (vim.tbl_filter #(not= "" $) details)]
    (await #((. (require :taskbay.picker) :select) title details items $))))

;; Whether the user picks action rather than Cancel.
(fn M.confirm [action prompt] (= action (M.choose [:Cancel action] prompt)))

(fn M.input [prompt ?default]
  (await #(vim.ui.input {: prompt :default ?default} $)))

(fn git [root ...]
  (. (M.run (vim.list_extend [:git :--no-pager] [...]) root) :stdout))

(set M.git git)

;; Runs argv for at most M.long; returns its code and the end of its output. That goes to a file: a
;; pipe stays open, and the command unfinished, for as long as a process it left in the background (a
;; hook's daemon) runs.
(fn run-long [argv cwd]
  (let [log (vim.fn.tempname)
        {: code} (M.run (vim.list_extend [:sh :-c "exec >\"$0\" 2>&1; exec \"$@\"" log] argv) cwd true
                        nil M.long)
        written (if (uv.fs_stat log) (vim.fn.readfile log "" -200) [])]
    (uv.fs_unlink log)
    (values code (vim.trim (pick-values 1 (: (table.concat written "\n") :gsub "\27%[[%d;?]*%a" ""))))))

(fn git-long [root ...]
  (case (run-long [:git ...] root)
    (where (code output) (not= 0 code)) (error (: "git failed (%d): %s" :format code output) 0)))

(fn git-ok? [root ...]
  (= 0 (. (M.run (vim.list_extend [:git] [...]) root true) :code)))

;; The records of a Git command run with -z.
(fn records [output] (vim.split output "\0" {:plain true :trimempty true}))

;; Runs a shell command from the settings in the task's worktree, with the main checkout in
;; $TASKBAY_ROOT. Returns nil when it passes, else why it failed and the last lines of its output.
(fn shell [command workspace]
  (let [root (or (M.checkout_of workspace) "")
        (code output) (run-long [:env (.. :TASKBAY_ROOT= root) :sh :-c command] workspace.path)]
    (when (not= 0 code)
      (let [lines (vim.split output "\r?\n")
            tail (vim.tbl_map M.clean (vim.list_slice lines (math.max 1 (- (length lines) 14))))]
        (values (if (= 124 code) "timed out" (.. "exit code " code)) (table.concat tail "\n"))))))

(fn M.real [path]
  (case (uv.fs_realpath path)
    canonical canonical
    (_ err) (let [parent (vim.fs.dirname path)]
              (assert (not (uv.fs_lstat path))
                      (.. "Cannot resolve path " path ": " (tostring err)))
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
  (. M.workspaces (. vim.t (or ?tab 0) :taskbay_workspace)))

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
  (or (case (pcall M.real root)
        (true path) (accumulate [home nil _ workspace (pairs M.workspaces) &until home]
                      (when (under? path workspace.path) ; saved resolved
                        (or (M.main_checkout workspace.common) root))))
      root))

;; Git's trimmed output in dir, waited for (not long: the editor stands still): for redraws and checks
;; outside task(). nil when it fails; raises when git cannot run at all.
(fn git-now [dir ...]
  (let [argv [:git :-C dir ...]
        result (: (M.outside_git #(vim.system argv)) :wait 5000)]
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
  (let [head (vim.fn.printf "%.*S" width word)]
    (head:sub 1 (or (head:match ".+()/") -1))))

;; text hard-wrapped to fit a notification: notifiers may draw them unwrapped and at most 40%
;; of the editor wide, so long lines would be cut off on small screens. Paths too long for a
;; line break after a "/".
(fn M.fit [text]
  (let [width (math.max 20 (- (math.floor (* vim.o.columns 0.4)) 2))
        fits? #(<= (vim.fn.strdisplaywidth $) width)
        out []]
    (each [_ paragraph (ipairs (vim.split text "\n"))]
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
      0 (values (.. "Taskbay requires an active Git repository.\n" where
                    " is not inside one. :cd into a repository (or run git init) and try again.")
                :no_repo)
      1 (.. "Taskbay requires an active Git repository.\n" where " is not one, but " (. here 1)
            "/ is: :cd " (. here 1) " and try again.")
      count (.. "Taskbay requires exactly one Git repository, but " where " holds " count " ("
                (table.concat (vim.list_slice here 1 4) ", ") (if (< 4 count) ", …" "")
                ").\n:cd into the one to work on."))))

;; Taskbay works in one unambiguous Git repository: the working tree around M.root() that is not
;; nested inside another. Returns its root, or nil and a friendly message saying what is missing and
;; what to do about it.
(fn M.scope []
  (let [path (or (case (pcall M.root) (true root) root) (vim.fn.getcwd))]
    (case (pcall toplevel path)
      false (values nil "Taskbay requires Git.\nThe git command was not found on your PATH.")
      (true nil) (let [(hint reason) (no-repository-hint path)]
                   (values nil hint reason path))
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

;; A text file without its last newline, byte order mark and, when its first line has one, Windows
;; line endings. Not readfile(): that drops the mark's bytes anywhere in the text.
(fn M.read [path]
  (let [data (assert (read-bytes path) (.. "Cannot read " path))
        data (if (data:find "^[^\n]*\r\n") (data:gsub "\r\n" "\n") data)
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
    (if (not= :EEXIST name)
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
    (when (valid-workspace? workspace.id disk)
      (let [base (or (. known workspace.id) {})]
        (each [_ field (ipairs session-fields)]
          (when (and (vim.deep_equal (. workspace field) (. base field))
                     (not (vim.deep_equal (. disk field) (. base field)))) ; pr is a table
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
      ;; not copied: a workspace's pr is replaced, never changed
      (tset known workspace.id data))))

;; Loads the record at path, if it can be read, as the workspace name.
(fn load-workspace [name path]
  (let [data (stored path)]
    (if (valid-workspace? name data)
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

(set M.repository tasks.repository) ; source defaults to "local"

;; Unique per conversation: pi reopens an existing session with the same id, and a workspace id
;; comes back when a deleted or finished task's number is used again.
(fn session-name [workspace]
  (.. (if (= :local workspace.source) :task- :issue-) workspace.id "-" (random-id 8)))

(fn wipe-buffers [bufs]
  (each [_ buf (ipairs bufs)]
    (when (vim.api.nvim_buf_is_valid buf) (pcall vim.api.nvim_buf_delete buf {:force true}))))

(fn close-watcher [job]
  (when (and job.watcher (not (job.watcher:is_closing)))
    (job.watcher:close)))

(var worktree-module nil)
(fn settle-rename [workspace] (worktree-module.settle_rename workspace))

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
    (case (filled workspace.url) url (vim.list_extend lines [url ""]))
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
       (not= :ESRCH (select 3 (uv.kill pid 0)))))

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
    _ (let [stat (uv.fs_stat path)] (and stat (< 5 (- (os.time) stat.mtime.sec))))))

(fn owner-path [workspace] (.. (directory workspace) :/owner.json))

;; The lock appears with its content in one step: written to a temporary file, then linked into
;; place. The link fails when owner.json exists, like an exclusive create, which has to do where the
;; filesystem has no hard links.
(fn acquire [path run]
  (let [data (vim.json.encode {: token : run :pid (vim.fn.getpid)})
        temporary (write-temporary path data)
        (linked _ code) (uv.fs_link temporary path)]
    (uv.fs_unlink temporary)
    (or (= true linked) (and (not= :EEXIST code) (= true (pcall M.write_whole path data :wx))))))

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

;; Announced once for all changes until Neovim gets to it: opening the panel refreshes every task.
(var announcing false)
(fn M.changed []
  (when (not announcing)
    (set announcing true)
    (vim.schedule (fn []
                    (set announcing false)
                    (vim.api.nvim_exec_autocmds :User {:pattern :TaskbayChanged :modeline false})
                    (vim.cmd.redrawstatus)
                    (vim.cmd.redrawtabline)))))

;; A full disk or a read-only state directory is reported; the agent's lifecycle goes on.
(fn try [workspace work]
  (case (pcall work workspace)
    (false problem) (M.warn (.. (tasks.label workspace) ": " (M.plain_error problem)))))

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
      (let [shown (vim.api.nvim_get_current_win)
            live (require :taskbay.live)]
        (tset (. vim.w shown) :taskbay_agent job.buf)
        (live.refresh_winbar workspace)
        (live.ensure_layout workspace)
        (vim.schedule #(guard shown)))
      (when (not job.exited) (vim.cmd.startinsert))
      nil)))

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

(local agent-module
       ((require :taskbay.agent) M
        {: token : random-id : filled : shell : directory : owner-path : owner-of : runs?
         : session-name : session-fields : merge-disk : close-tabs : wipe-buffers : close-watcher
         : try : wait-until : settle-rename}))

(each [_ name (ipairs [:accept_status :task_hash :live :prompting :paste :start :stop_wait
                       :restart :stoppable :stop_task :stop :continue :quit :status])]
  (tset M name (. agent-module name)))

(set worktree-module
     ((require :taskbay.worktree) M
      {: git-ok? : git-long : records : file-buffers : tabs-of : close-tabs : forget-roots
       : wipe-buffers : close-watcher : directory : load-workspace : session-name : read-bytes
       : try : tcd : wait-until
       :owned-elsewhere? agent-module.owned_elsewhere
       :assert-not-external agent-module.assert_not_external}))

(each [_ name (ipairs [:worktrees :base :unborn :prepare :git_common :validate :delete_pending
                       :delete :files :follow_task :reattach :rename :refresh])]
  (tset M name (. worktree-module name)))

(local finish-module
       ((require :taskbay.finish) M
        {: git-ok? : git-long : git-now : run-long : shell
         :changed-count worktree-module.changed_count
         :current-branch worktree-module.current_branch
         : close-tabs :assert-not-external agent-module.assert_not_external : filled : records}))

(set M.finish finish-module.finish)
(set M.check finish-module.check)
(set M.sync_prs finish-module.sync_prs)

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
      (close-watcher job))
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
