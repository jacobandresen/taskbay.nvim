;; Run: make test T=core
(local T ((require :lib) {:name :core :settings {:remote_enabled true}}))
(local core (require :taskbay.core))
(local ui (require :taskbay.ui))
(local tasks (require :taskbay.store))
(local terminal (require :taskbay.terminal))
(local review (require :taskbay.review))
(local {: uv : api} vim)
(local {: temp : messages : await : stub : configure} T)
(local expect-error T.fails)
(local root (.. temp "/repo"))
(T.root root)

(fn cmd [args ?cwd] (T.sh args (or ?cwd root)))
(fn git [...] (T.git root ...))
(fn write [path lines] (vim.fn.writefile lines path))
(fn read [path] (table.concat (vim.fn.readfile path) "\n"))
(fn wait [ms condition] (vim.wait ms condition 10))
(fn last? [part] (T.has (tostring (. messages (length messages))) part))
(fn last-soon? [part] (wait 3000 #(last? part)))
(fn shown [] (table.concat messages "\n"))
(fn buffer-lines [buf] (api.nvim_buf_get_lines buf 0 -1 false))
(fn owner-file [workspace] (.. (core.directory workspace) "/owner.json"))

;; Shorthands that run in core.task and wait for the result.
(fn prepare [repo task ?adopt] (await #(core.prepare repo task :main ?adopt)))
(fn start [workspace ?task]
  (let [restore (if ?task (T.stub tasks :get #?task) #nil)]
    (await #(core.start workspace))
    (restore)))
(fn refresh [workspace] (await #(core.refresh workspace)))
(fn delete [workspace] (await #(core.delete workspace)))
(fn fails [f text] (expect-error #(await f) text))

(fn reported? [ms workspace] (wait ms #(not= nil (?. core.jobs workspace.id :sequence))))
(fn exited? [ms job] (wait ms #job.exited))
(T.create_repository :repo {"same name.txt" [:original] :rename.txt ["rename me"]})
(vim.cmd.cd root) ; the main tab's checkout

(local repo {: root :common (.. root "/.git") :repo :test/repo :host :github.com})
(local local-repo {: root :common (.. root "/.git") :source :local :repo :repo :host :local})

(fn issue [number title] {: number : title})
(fn issue-branch [number]
  (tasks.branch {:source repo.source :host repo.host :repo repo.repo : number}))

(fn check-routing []
  (local sha (git :rev-parse :HEAD))
  (write (.. root "/dirty.txt") ["keep main dirty"])
  (local a (prepare repo (issue 11 "First % issue")))
  (local b (prepare repo (issue 12 "Second issue")))
  (assert (and (not= a.id b.id) (not= a.path b.path) (not= a.session b.session))
          "Issue identity must be isolated")
  (assert (and (= sha a.base_sha) (uv.fs_stat (.. root "/dirty.txt")))
          "Preserve dirty main checkout")
  (assert (= a (prepare repo (issue 11 :First) true)))
  (await (fn []
           (core.validate a)
           (core.validate b)))
  (core.setup)
  (core.open a)
  (local tab-a (api.nvim_get_current_tabpage))
  (core.open b)
  (local tab-b (api.nvim_get_current_tabpage))
  (assert (and (= b (core.current)) (= b.path (vim.fn.getcwd))))
  ;; LazyVim's root is the task's worktree first.
  (assert (and (= :taskbay (. vim.g.root_spec 1))
               (= b.path (. (LazyVim.root.detectors.taskbay) 1)))
          (vim.inspect vim.g.root_spec))
  ;; Hints name the configured keys with the configured leader.
  (assert (and (= :F6 (core.key :toggle)) (= "Space a w" (core.key :panel))) (core.key :panel))
  (let [settings vim.g.taskbay]
    (configure {:keys {:panel :<leader>tw}})
    (set vim.g.mapleader ",")
    (assert (and (= ", t w" (core.key :panel)) (= ", a n" (core.key :new))) (core.key :panel))
    (set vim.g.mapleader nil)
    (assert (= "\\ t w" (core.key :panel)) (core.key :panel))
    (set vim.g.taskbay settings)
    (set vim.g.mapleader " "))
  ;; The plugin entry point: setup stores options, the statusline names the task tab's agent.
  ;; Without LazyVim the root outside task tabs is the buffer's Git root.
  (let [lazyvim _G.LazyVim
        tab (api.nvim_get_current_tabpage)]
    (vim.cmd.tabnew (vim.fn.fnameescape (.. root "/README.md")))
    (set _G.LazyVim nil)
    (assert (= root (core.root)) (core.root))
    (set _G.LazyVim lazyvim)
    (vim.cmd.tabclose)
    (api.nvim_set_current_tabpage tab))
  (let [{: statusline} (require :taskbay)]
    (assert (T.has (statusline) "Pi ") (statusline)))
  (core.open a)
  (assert (and (= tab-a (api.nvim_get_current_tabpage)) (= a.path (core.root))))
  (assert (= 3 (length (api.nvim_list_tabpages))) "Duplicate opens must reuse their tab")
  (assert (core.inside (.. a.path "/same name.txt") a.path))
  (assert (not (core.inside (.. b.path "/same name.txt") a.path)))
  (uv.fs_symlink (.. b.path "/same name.txt") (.. a.path "/outside"))
  (assert (not (core.inside (.. a.path "/outside") a.path)) "Resolve symlinks before sending")
  (uv.fs_unlink (.. a.path "/outside"))
  (assert (uv.fs_symlink b.path (.. a.path "/outside-dir")))
  (assert (not (core.inside (.. a.path "/outside-dir/not-saved-yet.txt") a.path))
          "Unsaved files below a symlink must still belong to the correct worktree")
  (uv.fs_unlink (.. a.path "/outside-dir"))
  (values a b tab-a tab-b))

;; A refresh requested while another reads an outdated git status.
(fn check-overlapping-refresh [a]
  (var done-refreshing false)
  (local run core.run)
  (rawset core :run
          (fn [argv cwd ...]
            (if (not (vim.tbl_contains argv :status))
                (run argv cwd ...)
                (do
                  (rawset core :run run)
                  ;; Snapshot the worktree now, but answer later: the agent's write lands in
                  ;; between.
                  (let [stale (: (vim.system argv {: cwd}) :wait)
                        thread (coroutine.running)]
                    (vim.defer_fn #(coroutine.resume thread stale) 200)
                    (coroutine.yield))))))
  (core.task (fn []
               (core.refresh a)
               (set done-refreshing true)))
  (write (.. a.path "/late-agent-write.txt") ["written after the first git status started"])
  (refresh a)
  (assert (wait 5000 #(and done-refreshing (not a.refreshing))))
  (assert (= 4 a.files)
          (.. "A refresh requested during another must still count later writes: "
              (tostring a.files)))
  (assert (uv.fs_unlink (.. a.path "/late-agent-write.txt")))
  (refresh a)
  (assert (= 3 a.files)))

(fn check-diff-scopes [a]
  (write (.. a.path "/same name.txt") [:staged])
  (cmd [:git :add "same name.txt"] a.path)
  (write (.. a.path "/same name.txt") [:unstaged])
  (write (.. a.path "/new\r\nfile.txt") [:untracked])
  (cmd [:git :mv :rename.txt "renamed file.txt"] a.path)
  (let [rows (await #(core.files a :working))
        found {}]
    (assert (= 4 (length rows)) (vim.inspect rows))
    (each [_ row (ipairs rows)]
      (when (= "same name.txt" row.file) (tset found (if row.staged :staged :unstaged) true))
      (when (= "new\r\nfile.txt" row.file) (set found.untracked true))
      (when (= :rename.txt row.old) (set found.renamed true)))
    (assert (and found.staged found.unstaged found.untracked found.renamed)
            "Diff scopes must preserve stages, renames and unusual paths"))
  (refresh a)
  (assert (= 3 a.files) "Count a renamed file once")
  (check-overlapping-refresh a)
  (cmd [:git :commit :-m "Issue change"] a.path)
  (assert (= 3 (length (await #(core.files a :issue)))) "Issue scope includes committed changes")
  (cmd [:git :worktree :lock a.path])
  (fails #(core.validate a) :locked)
  (cmd [:git :worktree :unlock a.path]))

(fn wait-picker [title]
  (assert (wait 5000 #(let [picker (T.picker)] (and (not= nil picker) (T.has picker.title title))))
          (.. "Picker missing: " title "\n" (shown)))
  (T.picker))

;; A prompt's first line titles the menu, the rest shows above the choices.
(fn check-choose []
  (fn choose [prompt answer]
    (var got nil)
    (core.task #(set got [(core.choose [:Cancel :Go] prompt)]))
    (answer (wait-picker (. (vim.split prompt "\n") 1)))
    (assert (wait 3000 #(not= nil got)) "The menu must answer")
    (assert (= nil (T.picker)) "Answering closes the menu")
    (. got 1))
  (assert (= :Cancel (choose "One line" #($.press :<CR>))) "Enter takes the first choice")
  (assert (= nil (choose "One line" #($.press :q))) "q answers nothing")
  (assert (= nil (choose "One line" #($.press :<Esc>))) "Escape answers nothing")
  (assert (= :Go (choose "Title\n\nFirst detail\nSecond detail\n"
                         (fn [menu]
                           (assert (vim.deep_equal ["" "First detail" "Second detail" "" "1. Cancel" "2. Go"]
                                                   menu.lines)
                                   (vim.inspect menu.lines))
                           (menu.go "First detail")
                           (assert (= "1. Cancel" (menu.current)) "The cursor stays on the choices")
                           (menu.go :Go)
                           (menu.press :<CR>))))))

(fn check-ownership [a]
  (local owner (owner-file a))
  (let [issue {:body (string.rep :x 100001)}
        restore-get (T.stub tasks :get #issue)
        restore (stub vim.fn :jobstart #(error "simulated spawn failure"))]
    (fails #(core.start a) "too large")
    (assert (not (uv.fs_stat owner)) "Failed launch must not leak ownership")
    (set issue.body :Test)
    (fails #(core.start a) "simulated spawn failure")
    (restore)
    (restore-get))
  (assert (and (. core.jobs a.id :exited) (not (uv.fs_stat owner)))
          "Spawn errors release ownership")
  (core.write owner (vim.json.encode {:pid 999999999 :token :abandoned}))
  (let [restore (stub core :choose
                      (fn []
                        (core.write owner
                                    (vim.json.encode {:pid (vim.fn.getpid) :token :other-editor}))
                        "Recover abandoned lock"))]
    (fails #(core.lock a :test) "owner changed during recovery")
    (restore))
  (check-choose)
  (assert (= :other-editor (. (vim.json.decode (read owner)) :token))
          "A late recovery confirmation must not unlink a replacement owner")
  (assert (not (uv.fs_stat (.. owner ".recovery"))))
  (assert (uv.fs_unlink owner)))

(fn check-status-events [a b tab-a tab-b]
  (set vim.env.NVIM_PI_TEST_CHILD :1)
  (start a {:body "Test issue. Do not call a model."})
  (set vim.env.NVIM_PI_TEST_CHILD nil)
  (local job (. core.jobs a.id))
  (assert (and (not (vim.tbl_contains job.argv :--provider))
               (not (vim.tbl_contains job.argv :--model)))
          "New issue sessions must inherit pi-agent's configured default")
  (assert (and (< 0 job.channel) (not job.exited)))
  (assert (reported? 5000 a) (shown))
  (assert (and (= :idle job.activity) a.session_file)
          "Consume real filesystem lifecycle notifications")
  (assert (= :ollama/mellum job.model) "Display the model reported by pi-agent")
  (let [first-job job.channel]
    (start a)
    (assert (= first-job (. core.jobs a.id :channel)) "Never start a second writer"))
  (expect-error #(core.lock a :another) :owned)
  (local snapshot {:version 1
                   :run job.run
                   :sequence 10
                   :cwd a.path
                   :session a.session
                   :session_file a.session_file
                   :activity :working
                   :model :github-copilot/gpt-6.1-sol})
  (fn accept? [changes]
    (core.accept_status a job (vim.tbl_extend :force snapshot {:run job.run} changes)))
  (assert (core.accept_status a job snapshot))
  (assert (not (core.accept_status a job snapshot)) "Reject out-of-order events")
  (set snapshot.run :old-run)
  (set snapshot.sequence 11)
  (assert (not (core.accept_status a job snapshot)) "Reject stale process events")
  (core.open b)
  (assert (and (= :working (. core.jobs a.id :activity)) (= b (core.current)))
          "Late updates must not retarget current tab")
  ;; Background waiting alerts the user once when another tab is active.
  (assert (accept? {:sequence 12 :activity :waiting}))
  (assert (last? "is waiting for your input") "Background waiting notifies the user")
  (core.open a)
  (set job.activity :working)
  (table.insert messages "said since")
  (assert (accept? {:sequence 13 :activity :waiting}))
  (assert (last? "said since") "The current tab shows the question itself")
  (core.open b)
  (each [_ bad (ipairs [math.huge 13.5 (^ 2 53)])]
    (assert (not (accept? {:sequence bad}))
            (.. "An infinite, fractional or huge sequence would freeze tracking: " bad)))
  (assert (accept? {:sequence 14 :activity :working :outcome vim.NIL}))
  (assert (and (= nil job.outcome) (= 14 job.sequence)) "A null outcome is no outcome")
  (assert (accept? {:sequence 15 :activity :idle :outcome :error}))
  (assert (last? "said since") "Only a question notifies")
  (assert (= :error (core.status a)) (core.status a))
  (assert (accept? {:sequence 16 :activity :working}))
  ;; An older count says nothing about the turn that ends now.
  (set (a.files a.refreshed_at) (values 0 (uv.hrtime)))
  (assert (accept? {:sequence 17 :activity :idle}))
  (assert (= :idle (core.status a)) (core.status a))
  (set job.worked nil)
  (assert (accept? {:sequence 18 :activity :idle :outcome :unknown}))
  (assert (not job.worked) "Starting up is no turn")
  (var told nil)
  (let [restore (T.stub core :changed #(set told (core.status a)))]
    (assert (accept? {:sequence 19 :activity :working}))
    (restore))
  (assert (= :working told))
  (assert (a.session:find (.. "^%a+%-" a.id "%-%x%x%x%x%x%x%x%x$"))
          (.. "Session ids are unique per conversation, so pi never reopens an old one: "
              a.session))
  (api.nvim_set_current_tabpage tab-b)
  (api.nvim_set_current_tabpage tab-a)
  (assert (= (. core.jobs a.id :buf) (api.nvim_get_current_buf))
          "Entering an active task tab focuses its agent terminal")
  (values job snapshot))

(fn check-sending [a b tab-a job]
  (fn edit-buffer [path line]
    (let [buf (api.nvim_create_buf true false)]
      (api.nvim_win_set_buf 0 buf)
      (api.nvim_buf_set_name buf path)
      (api.nvim_buf_set_lines buf 0 -1 false [line])
      buf))
  (let [code (accumulate [code nil _ win (ipairs (api.nvim_tabpage_list_wins tab-a)) &until code]
               (when (not= job.buf (api.nvim_win_get_buf win)) win))]
    (when code (api.nvim_set_current_win code)))
  (local source (edit-buffer (.. b.path "/same name.txt") "second issue unsaved"))
  (terminal.send false)
  (assert (not (. core.jobs b.id)) "Sending without pi must never create a job")
  (core.open a)
  (api.nvim_win_set_buf 0 source)
  (terminal.send false)
  (assert (last? :outside) "Reject context from another worktree")
  (edit-buffer (.. a.path "/same name.txt") "first issue unsaved")
  (terminal.send false)
  (assert (wait 3000 #(T.has (T.received a) "first issue unsaved"))
          "Bracketed context must reach the correct pi")
  (let [text (T.received a)]
    (assert (T.has text "unsaved buffer snapshot"))
    (assert (not (T.has text "second issue")))))

(fn check-stop-and-resume [a b job snapshot]
  (terminal.toggle)
  (assert (and (not job.exited) (= -1 (. (vim.fn.jobwait [job.channel] 0) 1)))
          "Hiding terminal must not stop pi")
  (core.show a)
  (core.open b)
  (start b {:body "Second issue"})
  (assert (reported? 3000 b))
  (core.stop a)
  (assert (exited? 4000 job))
  (let [pid-file (.. (core.directory a) "/child.pid")
        child-pid (math.floor (assert (tonumber (. (vim.fn.readfile pid-file) 1))))]
    (fn child-running? []
      (case (uv.fs_open (.. :/proc/ child-pid :/stat) :r 0)
        fd (let [stat (uv.fs_read fd 4096 0)]
             (uv.fs_close fd)
             (and stat (not= :Z (stat:match "^%d+ %b() (%a)"))))
        _ false))
    (let [stopped (wait 2000 #(not (child-running?)))]
      (when (not stopped) (uv.kill child-pid 15))
      (assert stopped "Stopping pi must terminate its ordinary child commands")))
  (assert (not (. core.jobs b.id :exited)) "Stopping one issue must leave another running")
  (assert (not (uv.fs_stat (owner-file a))) "Release ownership after process exit")
  (set snapshot.run job.run)
  (set snapshot.sequence 100)
  (assert (not (core.accept_status a job snapshot)) "Exited process is authoritative")
  (start a)
  (let [resumed (. core.jobs a.id)]
    (assert (and (vim.tbl_contains resumed.argv :--session)
                 (not (vim.tbl_contains resumed.argv "Implement the attached task.")))
            "Resume the exact session without replaying the initial task")
    (core.stop a)
    (core.stop b)
    (assert (wait 4000 #(and resumed.exited (. core.jobs b.id :exited))))))

(fn check-agent-cap []
  (local c (prepare repo (issue 21 "Concurrent one")))
  (local d (prepare repo (issue 22 "Concurrent two")))
  (local run core.run)
  (local attempts {})
  (local settings vim.g.taskbay)
  (local reply {:code 0 :stdout "{\"title\":\"Concurrent\",\"body\":\"Concurrent test\"}"})
  (rawset core :run
          (fn [argv ...]
            (if (= :gh (. argv 1))
                (let [thread (coroutine.running)]
                  (vim.defer_fn #(assert (coroutine.resume thread reply)) 30)
                  (coroutine.yield))
                (run argv ...))))
  (configure {:max_agents 1})
  (each [_ workspace (ipairs [c d])]
    (core.task #(let [(started reason) (pcall core.start workspace)]
                  (tset attempts workspace.id {: started : reason}))))
  (assert (wait 5000 #(= 2 (vim.tbl_count attempts))) "Concurrent launches did not finish")
  (rawset core :run run)
  (set vim.g.taskbay settings)
  (assert (not= (. attempts c.id :started) (. attempts d.id :started))
          "Concurrent launches must obey the live agent cap")
  (core.stop c)
  (core.stop d)
  (fn stopped? [{: id}] (or (not (. core.jobs id)) (. core.jobs id :exited)))
  (assert (wait 4000 #(and (stopped? c) (stopped? d)))))

(fn check-restore [a]
  (let [restored (T.load_core)]
    (restored.load)
    (assert (= a.session_file (. restored.workspaces a.id :session_file))
            "Restore exact persisted session")
    (assert (= nil (next restored.jobs)) "Loading saved workspaces must not start agents")))

(fn check-diff-window [a]
  (review.review a)
  (assert (wait 5000 #(let [picker (T.picker)]
                        (and (not= nil picker) (T.has picker.shown "diff --git"))))
          (.. "Diff preview did not render: " (shown)))
  (let [picker (T.picker)
        [_ list-col] (api.nvim_win_get_position picker.win)
        [_ preview-col] (api.nvim_win_get_position picker.preview)
        width api.nvim_win_get_width]
    (assert (<= (+ list-col (width picker.win)) preview-col)
            "The diff must be right of the list without overlap")
    (assert (< (width picker.win) (width picker.preview)))
    (picker.press :<C-d>)
    (api.nvim_win_close picker.preview true)
    (assert (= nil (T.picker)) "Closing the preview closes the picker")))

;; Preview edge cases.
(fn check-previews [a]
  (fn preview [item]
    (set item.cwd a.path)
    (set item.text (.. "M [test] " item.file))
    (let [restore (stub core :files #[item])]
      (review.review a)
      (let [picker (wait-picker "working changes")]
        (assert (wait 5000 #(not (vim.tbl_contains ["" "Loading diff..."] (. (T.picker) :shown)))))
        (let [{: shown} (T.picker)]
          (picker.press :q)
          (restore)
          shown))))
  (assert (T.has (preview {:file "same name.txt" :base :no-such-ref}) "Diff failed:"))
  (write (.. a.path "/big.txt") (vim.fn.repeat [:x] 10001))
  (assert (T.has (preview {:file :big.txt :untracked true}) "truncated to 10,000"))
  (vim.fn.delete (.. a.path "/big.txt"))
  (with-open [huge (assert (io.open (.. a.path "/huge.log") :wb))]
    (huge:write (string.rep :x (* 6 1024 1024))))
  (assert (T.has (preview {:file :huge.log :untracked true}) "huge.log is 6.0 MB; open it")
          "A huge file is not diffed into memory")
  (vim.fn.delete (.. a.path "/huge.log"))
  (assert (T.has (preview {:file :absent.txt}) "No textual diff")))

;; Picker keys: refresh, scope switch, and Enter on deleted and present files.
(fn check-picker-actions [a]
  (review.review a)
  (let [picker (wait-picker "working changes")]
    (assert (T.has picker.title " · test") "The title names the task")
    (picker.press :<C-r>))
  (let [picker (wait-picker "working changes")]
    (picker.press :<Esc>))
  (let [restore (stub core :files #[{:file :gone.txt :status :D :cwd a.path :text "D [test] gone.txt"}
                                    {:file :review.txt :cwd a.path :text "M [test] review.txt"}])]
    (review.review a)
    (let [picker (wait-picker "working changes (2)")]
      (picker.press :<CR>)
      (assert (and (last? "Deleted file") (T.picker)) "Deleted files stay in the picker")
      (picker.go :review.txt)
      (picker.press :<CR>))
    (restore)
    (assert (and (= (.. a.path "/review.txt") (api.nvim_buf_get_name 0)) (= a (core.current)))
            "Enter opens the file"))
  (review.review a)
  (let [picker (wait-picker "working changes")]
    (picker.press :<C-g>))
  (assert (wait 5000 (fn []
                       (let [picker (T.picker)]
                         (or (and (not= nil picker) (T.has picker.title "changes since base"))
                             (last? "No changes since base")))))
          "The scope key switches to the recorded base")
  (case (T.picker) picker (picker.press :q))
  ;; From a root below the repository's top (a monorepo package), changes are still named from
  ;; the top.
  (vim.fn.mkdir (.. root "/pkg") :p)
  (let [restore (stub core :root #(.. root "/pkg"))]
    (review.review nil)
    (restore))
  (let [picker (wait-picker "working changes")]
    (assert (not (T.has (table.concat picker.lines "\n") "../"))
            (.. "The repository-wide picker works from its top: " (vim.inspect picker.lines)))
    (picker.press :<C-g>)
    (assert (last? "requires a task workspace")))
  (let [restore (stub core :files #[])]
    (review.review a)
    (assert (last-soon? (.. "No changes in " (tasks.label a) " yet")))
    (review.review a :issue)
    (assert (last-soon? "No changes since base"))
    (rawset core :files
            #(if (= :issue $2)
                 [{:file :committed.txt :cwd a.path :text "M [issue] committed.txt"}]
                 []))
    (review.review a)
    (let [picker (wait-picker "changes since base (1)")]
      (picker.press :q))
    (restore)))

(fn check-review [a]
  (set vim.o.showtabline 0)
  (check-diff-window a)
  (check-previews a)
  (check-picker-actions a))

(fn check-dashboard [a tab-b]
  (ui.dashboard)
  (local panel (api.nvim_get_current_win))
  (assert (= :editor (. (api.nvim_win_get_config panel) :relative))
          "Dashboard is a compact floating panel")
  (assert (and vim.wo.cursorline (= :no vim.wo.signcolumn)))
  (assert (< 0 (length (api.nvim_buf_get_extmarks 0 -1 0 -1 {})))
          "Dashboard uses restrained semantic highlighting")
  (api.nvim_win_close panel true)
  (assert (: (. (api.nvim_eval_statusline vim.o.tabline {:use_tabline true}) :str) :find "repo#"))
  (assert (and (api.nvim_tabpage_is_valid tab-b) (uv.fs_stat a.path))
          "Closing the panel preserves tabs/worktrees"))

;; Finishing (local task): commit the worktree, merge into the main checkout, mark finished.
(fn check-finish []
  (local task (tasks.create local-repo "Finish me"))
  (local workspace (prepare local-repo task true))
  (fn finish [answer]
    (await #(let [restore (stub core :choose #answer)
                  (ok err) (pcall core.finish workspace)]
              (restore)
              [ok err])))
  (write (.. workspace.path "/finished-work.txt") ["merged from the task worktree"])
  ;; Finish while pi is still running: one prompt stops pi, commits and merges.
  (start workspace)
  (assert (reported? 5000 workspace) "Stub pi did not report ready before finish")
  (let [[ok err] (finish "Stop the agent, commit and merge")]
    (assert ok err))
  (assert (?. core.jobs workspace.id :exited) "Finishing must stop the running pi")
  (assert (and workspace.finished (= :finished (core.status workspace)) (= 0 workspace.files))
          "Finishing must mark the task finished and clear changed-file count")
  (assert (uv.fs_stat (.. root "/finished-work.txt"))
          "Finish must merge the branch into the main checkout")
  ;; Finishing again repeats the merge; nothing is lost, the state stays finished.
  (let [[ok err] (finish "Commit and merge")]
    (assert ok err))
  (assert (and workspace.finished (= :finished (core.status workspace)))
          "A repeated finish stays finished")
  ;; Restarting clears the finished state and replays the task; deleting removes everything.
  (await #(core.restart workspace))
  (assert (wait 8000 #(= nil workspace.finished)) "Restarting clears the finished state")
  (assert (wait 8000 #(let [job (. core.jobs workspace.id)]
                        (and job (not job.exited) (not= nil job.sequence))))
          "A restart relaunches pi")
  (assert (vim.tbl_contains (. core.jobs workspace.id :argv) "Implement the attached task.")
          "A restart replays the task text in a fresh conversation")
  (assert (T.has vim.wo.winbar
                 (.. "Pi " (vim.fs.basename workspace.repo) "/" workspace.number " "))
          (.. "Restarting in place keeps the agent terminal winbar: " (tostring vim.wo.winbar)))
  (let [corrupt-session (.. temp "/corrupt-session.jsonl")
        {: session_matches} (require :taskbay.agents.pi)]
    (write corrupt-session ["{not json"])
    (assert (not (session_matches corrupt-session workspace))
            "Corrupt session files return false instead of raising JSON errors"))
  (delete workspace)
  (assert (wait 8000 #(and (not (. core.jobs workspace.id))
                           (not (. core.workspaces workspace.id))
                           (not (uv.fs_stat workspace.path))
                           (= "" (vim.fn.glob (.. root "/.tasks/" task.number "-*")))))
          "Deleting stops pi and removes worktree, task file and sidecar")
  (assert (= "" (cmd [:git :branch :--list workspace.branch]))
          "Deleting removes the task branch"))

;; Deleting while pi runs: deletion stops pi itself, then removes everything.
(fn check-delete-running []
  (local task (tasks.create local-repo "Delete me running"))
  (local workspace (prepare local-repo task true))
  (start workspace)
  (assert (reported? 5000 workspace) "Stub pi did not report ready before delete")
  (local job (. core.jobs workspace.id))
  (var saves 0)
  (local save core.save)
  (rawset core :save (fn [...]
                       (set saves (+ saves 1))
                       (save ...)))
  (assert (core.accept_status workspace job
                              {:version 1
                               :run job.run
                               :sequence (+ job.sequence 1)
                               :activity :working
                               :cwd workspace.path
                               :session workspace.session
                               :session_file workspace.session_file}))
  (rawset core :save save)
  (assert (= 0 saves)
          "Unchanged session metadata must not rewrite workspace.json on every status event")
  (local buf job.buf)
  (delete workspace)
  (assert (and (not (. core.jobs workspace.id)) (not (api.nvim_buf_is_valid buf)))
          "Deleting must remove the job entry and wipe its terminal buffer")
  (assert (not (uv.fs_stat workspace.path)) "Deleting must remove the worktree")
  (assert (and (= "" (vim.fn.glob (.. root "/.tasks/" task.number "-*")))
               (= "" (vim.fn.glob (.. root "/.tasks/" task.number ".json"))))
          "Deleting must remove the task file and sidecar")
  (expect-error #(tasks.meta_path task) "does not match"))

;; Workspace states without a live job: missing / external / prepared / finished.
(fn check-states []
  (local ghost {:id :ghost-status
                :path (.. temp "/never-created")
                :number 1
                :title :Ghost
                :source :local
                :task_root root
                :repo :repo
                :host :local
                :branch :task/1
                :base_ref :HEAD})
  (assert (= :missing (core.status ghost)) "A removed worktree reports itself missing")
  (set ghost.path root)
  (assert (= :prepared (core.status ghost)) "A workspace without a run is prepared")
  (uv.fs_mkdir (core.directory ghost) 448)
  (core.write (owner-file ghost) (vim.json.encode {:pid (vim.fn.getpid) :token :other}))
  (assert (= :external (core.status ghost))
          "An owned state directory without a job is an external editor")
  (uv.fs_unlink (owner-file ghost))
  (vim.fn.delete (core.directory ghost) :rf)
  (set ghost.finished (os.time))
  (assert (= :finished (core.status ghost)))
  (set ghost.finished nil)
  ghost)

;; continue: refuse when not started, refuse while busy, paste when idle.
(fn check-continue [a b]
  (expect-error #(core.continue b) "Start the agent first (p)")
  (start a) ; resume; the stub settles idle
  (assert (reported? 5000 a))
  (local job (. core.jobs a.id))
  (assert (or (= :idle (core.status a)) (= "no changes" (core.status a))) (core.status a))
  (set job.activity :working)
  (expect-error #(core.continue a) "continue once it is idle")
  ;; An idle turn that changed nothing must get the explicit implement-now message.
  (set job.activity :idle)
  (set job.worked true)
  (set job.settled_at (- (uv.now) 1000))
  (set a.files 0)
  (set a.refreshed_at (uv.now))
  (let [job (. core.jobs a.id)]
    (set job.worked nil)
    (assert (= :idle (core.status a)) "An agent that was not asked anything yet missed nothing")
    (set job.worked true))
  (assert (= "no changes" (core.status a))
          "A settled turn with zero worktree changes reports 'no changes'")
  (var asked false)
  (let [restore (stub tasks :get #(set asked true))]
    (core.continue a)
    (restore))
  (assert (not asked) "An issue is not fetched for it")
  (assert (wait 3000 #(T.has (T.received a) "left the worktree unchanged"))
          "A 'no changes' task is asked to implement now")
  (expect-error #(core.continue a) "continue once it is idle") ; asked once, not twice
  (core.stop a)
  (assert (wait 4000 #(. core.jobs a.id :exited)))
  ;; Diff scope values are a closed set.
  (expect-error #(core.files a :bogus) "Unknown diff scope"))

;; Status/tabline rendering must survive live and absent workspaces alike.
(fn check-status-lines [b ghost]
  (core.open b)
  (assert (not= "" (. (api.nvim_buf_get_lines 0 0 4 false) 3))
          "Omit the URL gap when a task has no URL")
  (let [text (ui.statusline)]
    (assert (and (T.has text "Pi ") (T.has text (tasks.label b)) (not (T.has text :pending)))
            (.. "Stopped/prepared statusline omits pending model: " (vim.inspect text))))
  (tset core.jobs b.id {:activity :starting})
  (assert (not (T.has (ui.statusline) :pending))
          "The statusline leaves the model out until it is known")
  (tset core.jobs b.id :model :ollama/mellum)
  (assert (T.has (ui.statusline) "| ollama/mellum") "Live statusline shows active model")
  (tset core.jobs b.id nil)
  (core.open ghost)
  (let [text (ui.statusline)]
    (assert (and (T.has text :prepared) (not (T.has text :pending)))
            (.. "A prepared workspace renders its status without pending: " (vim.inspect text))))
  (assert (T.has (ui.tabline) "%1T \u{e725} ")
          (.. "The first tab not a task's is the main tab: " (ui.tabline)))
  (vim.cmd :tabclose))

(fn check-launch-failures []
  (fn launch-reports? [repository task text]
    (let [before (length messages)]
      (ui.launch repository task)
      (wait 5000 #(and (< before (length messages)) (last? text)))))
  ;; Launching from a repository without any commit explains the worktree prerequisite.
  (let [bare (.. temp "/bare")]
    (vim.fn.mkdir bare :p)
    (git :init :-b :main bare)
    (assert (launch-reports? {:root bare
                              :common (.. bare "/.git")
                              :source :local
                              :repo :bare
                              :host :local}
                             (issue 1 "No commits") "no commits yet")
            (.. "An unborn repository gets the commit-first explanation: " (shown)))
    (vim.fn.delete bare :rf))
  ;; Non-limit startup failures during ui.launch surface directly instead of claiming no slot is
  ;; free.
  (let [{: pi} vim.g.taskbay
        task (do
               (configure {:pi {:cmd (.. temp "/missing-pi")}})
               (tasks.create local-repo "Missing agent binary"))]
    (assert (launch-reports? local-repo task "pi is not installed")
            (.. "ui.launch must report startup failures: " (shown)))
    (case (. (core.workspaces_of task) 1)
      workspace (delete workspace))
    (configure {: pi})))

;; Toggling the GitHub integration flips the setting and tells the user.
(fn check-toggle-remote []
  (fn enabled? [] (. (core.settings) :remote_enabled))
  (let [before (enabled?)]
    (ui.toggle_remote)
    (assert (= (not before) (enabled?)))
    (assert (last? (if before :disabled :enabled)))
    (ui.toggle_remote)
    (assert (= before (enabled?)))))

(fn check-crash []
  (local {: pi} vim.g.taskbay)
  (configure {:pi {:cmd :false}})
  (let [workspace (prepare local-repo (tasks.create local-repo "Crash notice") true)]
    (start workspace)
    (assert (wait 4000 #(let [job (. core.jobs workspace.id)]
                          (and job job.exited (= :error job.activity))))
            "Unexpected non-zero exit must mark error")
    (assert (last? "exited with code 1") "Unexpected exit notifies the user")
    (delete workspace))
  (configure {: pi}))

(fn check-saved-metadata []
  (fails #(core.run [:false]) "false failed (1)")
  (local id (string.rep :f 24))
  (local bad (.. (. (core.settings) :state_dir) "/" id))
  (fn load-saved [text]
    (write (.. bad "/workspace.json") [text])
    (let [fresh (T.load_core)]
      (fresh.load)
      (. fresh.workspaces id)))
  (fn saved [fields]
    (vim.json.encode (vim.tbl_extend :force
                                     {:version 1
                                      : id
                                      :path :/x
                                      :common :/x/.git
                                      :repo :r
                                      :host :local
                                      :title :T
                                      :branch :b
                                      :base_ref :main
                                      :base_sha :0
                                      :session :s
                                      :number 9}
                                     fields)))
  (vim.fn.mkdir bad :p)
  (load-saved "{}")
  (assert (last-soon? "Cannot restore workspace metadata")
          "Invalid saved metadata is reported, not loaded")
  (let [workspace (load-saved (saved {:session_file 5}))]
    (assert (and (last-soon? "Cannot restore workspace metadata") (not workspace))
            "An optional field of the wrong type rejects the saved workspace"))
  (assert (= "Two lines" (. (load-saved (saved {:title "Two\nlines"})) :title))
          "Restored titles stay on one line")
  (vim.fn.delete bad :rf))

(fn check-branch-reuse []
  ;; A branch checked out elsewhere is reused only on request and never while locked.
  (local elsewhere (.. temp "/elsewhere-77"))
  (git :worktree :add :-b (issue-branch 77) elsewhere :HEAD)
  (fails #(core.prepare repo (issue 77 :Elsewhere) :main) "already checked out")
  ;; The main checkout on a task's branch is never adopted as that task's worktree.
  (let [main-branch (vim.trim (git :branch :--show-current))]
    (git :switch :-q :-c (issue-branch 978))
    (fails #(core.prepare repo (issue 978 "In main") :main true)
           "is checked out in the main checkout")
    (git :switch :-q main-branch))
  (git :worktree :lock elsewhere)
  (fails #(core.prepare repo (issue 77 :Elsewhere) :main true) "Worktree is locked")
  (git :worktree :unlock elsewhere)
  (assert (= (core.real elsewhere) (. (prepare repo (issue 77 :Elsewhere) true) :path))
          "Reuse adopts the existing worktree")
  ;; A branch without a worktree is reused only on request.
  (git :branch (issue-branch 78))
  (fails #(core.prepare repo (issue 78 "Branch only") :main) "Branch already exists")
  (assert (uv.fs_stat (. (prepare repo (issue 78 "Branch only") true) :path))))

(fn check-recovery [a]
  ;; An abandoned lock (editor and agent both gone) is recovered after confirmation.
  (let [dead (vim.fn.jobstart [:true])
        pid (vim.fn.jobpid dead)]
    (vim.fn.jobwait [dead])
    (core.write (owner-file a) (vim.json.encode {: pid :token :gone})))
  (let [restore (stub core :choose #"Recover abandoned lock")]
    (core.lock a :recovered)
    (core.unlock a)
    (restore))
  ;; A started task without a saved session never silently starts a new conversation.
  (let [{: session_file} a]
    (set a.session_file nil)
    (fails #(core.start a) "did not report a saved session")
    (set a.session_file session_file))
  ;; Losing the last slot while recovering ownership keeps the workspace for later.
  (let [{: lock : live} core]
    (rawset core :lock (fn [...]
                         (lock ...)
                         (rawset core :live #(. (core.settings) :max_agents))))
    (fails #(core.start a) "during ownership recovery")
    (rawset core :lock lock)
    (rawset core :live live)))

(fn check-watcher [a]
  (local {:new_fs_event new-fs-event} uv)
  (rawset uv :new_fs_event
          (fn [] {:start #(values nil :boom) :stop #nil :close #nil :is_closing #false}))
  ;; A watcher that cannot start (inotify limits) falls back to polling the status file.
  (start a)
  (let [polled (. core.jobs a.id)]
    (assert (reported? 5000 a) "Polling must still deliver the status")
    (core.stop a)
    (assert (exited? 5000 polled))
    (assert (polled.watcher:is_closing) "Polling ends with the agent"))
  ;; Watcher errors, unreadable status files and a silent pi are reported.
  (var on-event nil)
  (var on-timeout nil)
  (rawset uv :new_fs_event
          (fn []
            (let [watcher (assert (new-fs-event))]
              (setmetatable {:start (fn [_ path flags callback]
                                      (set on-event callback)
                                      (watcher:start path flags callback))}
                            {:__index (fn [_ key]
                                        (let [method (. watcher key)]
                                          (fn [_ ...] (method watcher ...))))}))))
  (local {:defer_fn defer-fn} vim)
  (rawset vim :defer_fn (fn [f ms]
                          (if (= 5000 ms)
                              (set on-timeout f)
                              (defer-fn f ms))))
  (start a)
  (rawset uv :new_fs_event new-fs-event)
  (rawset vim :defer_fn defer-fn)
  (local job (. core.jobs a.id))
  ((assert on-event) :boom)
  (assert (last-soon? "Agent status watcher: boom"))
  ;; The stub writes its own (valid) status first; a slow start must not overwrite the broken
  ;; file below.
  (assert (wait 10000 #(not= nil job.sequence)) "The stub reports its status")
  (write (.. (core.directory a) "/" job.run ".json") ["{"])
  ((assert on-event) nil (.. job.run ".json"))
  (assert (last-soon? "Cannot read agent status"))
  (set job.sequence nil)
  ((assert on-timeout))
  (assert (and (= :unknown job.activity) (last-soon? "lifecycle reporting is unavailable")))
  ;; Cancelling a restart keeps the running conversation.
  (let [restore (stub core :choose #:Cancel)]
    (await #(core.restart a))
    (assert (and (= job (. core.jobs a.id)) (not job.exited))
            "A cancelled restart changes nothing")
    ;; Once quitting, no agent starts.
    (set core.quitting true)
    (expect-error #(start a) "Taskbay is quitting")
    (set core.quitting false)
    (restore))
  ;; Quitting stops live agents and closes their watchers.
  (let [quit #(api.nvim_exec_autocmds :VimLeavePre {:group :taskbay})
        locked? #(uv.fs_stat (.. (core.directory a) :/owner.json))
        restore (stub vim.fn :jobwait #[-1])]
    (quit)
    (restore)
    (assert (locked?) "An agent that outlives the wait keeps its lock")
    (quit)
    (assert (not (locked?)) "One that stopped releases it"))
  (assert (and (exited? 4000 job) (job.watcher:is_closing)) "Quit stops pi and its watcher"))

;; Finish reports a refused merge; delete refuses unsaved task edits.
(fn check-refusals []
  (local {: number : title} (tasks.create local-repo "Conflicting work"))
  (local workspace (prepare local-repo {: number : title}))
  (write (.. workspace.path "/conflict.txt") [:worktree])
  (write (.. root "/conflict.txt") [:main])
  (cmd [:git :add :conflict.txt])
  (cmd [:git :commit :-m :Conflict])
  (let [restore (stub core :choose #"Commit and merge")]
    ;; Uncommitted work in the main checkout that the merge would overwrite: Git refuses.
    (write (.. root "/blocked.txt") [:uncommitted])
    (write (.. workspace.path "/blocked.txt") [:task])
    (vim.fn.delete (.. workspace.path "/conflict.txt"))
    (fails #(core.finish workspace) "Merge failed")
    (vim.fn.delete (.. root "/blocked.txt"))
    (vim.cmd.tabnew) ; away from the pinned agent window
    (vim.cmd.edit (vim.fn.fnameescape (tasks.file workspace)))
    (api.nvim_buf_set_lines 0 -1 -1 false [:unsaved])
    (fails #(core.delete workspace) "Save or discard modified task buffers")
    (set vim.bo.modified false)
    (restore)))

;; Refresh reports Git failures once, skips no-op changed() broadcasts, and clears the file
;; count on failure.
(fn check-refresh [a]
  (refresh a)
  (var changed-calls 0)
  (local {: changed} core)
  (rawset core :changed (fn []
                          (set changed-calls (+ changed-calls 1))
                          (changed)))
  (refresh a)
  (rawset core :changed changed)
  (assert (= 0 changed-calls) "Unchanged refresh must not broadcast redundant TaskbayChanged")
  (vim.fn.mkdir (.. temp "/not-git") :p)
  (let [broken (vim.tbl_extend :force a {:id :broken :path (.. temp "/not-git")})]
    (refresh broken)
    (assert (and (= nil broken.files) broken.git_error (last-soon? "Cannot refresh")))))

(T.case "routing, Git scopes, lifecycle, context, stop/resume and dashboard"
  (fn []
    (let [(a b tab-a tab-b) (check-routing)]
      (check-diff-scopes a)
      (check-ownership a)
      (let [(job snapshot) (check-status-events a b tab-a tab-b)]
        (check-sending a b tab-a job)
        (check-stop-and-resume a b job snapshot))
      (check-agent-cap)
      (check-restore a)
      (check-review a)
      (check-dashboard a tab-b)
      (check-finish)
      (check-delete-running)
      (let [ghost (check-states)]
        (tset core.workspaces ghost.id ghost) ; register so tab routing finds it
        (check-continue a b)
        (check-status-lines b ghost)
        (tset core.workspaces ghost.id nil))
      (check-launch-failures)
      (check-toggle-remote)
      (check-crash)
      (check-saved-metadata)
      (check-branch-reuse)
      (check-recovery a)
      (check-watcher a)
      (check-refusals)
      (check-refresh a))))

(each [id job (pairs core.jobs)]
  (when (not job.exited) (core.stop (. core.workspaces id))))
(wait 3000 #(accumulate [done true _ job (pairs core.jobs) &until (not done)]
              job.exited))

(T.case "concurrent prepares share one worktree; a refresh whose Git cannot spawn recovers"
  (fn []
    (local repository (T.create_repository :hardening))
    (local task (tasks.create repository "Race me"))
    (var first nil)
    (var second nil)
    (core.task #(set first (core.prepare repository task :main true)))
    (core.task #(set second (core.prepare repository task :main true)))
    (assert (wait 10000 #(and (not= nil first) (not= nil second))) (shown))
    (assert (= first second) "Both starts must get the same workspace")
    (let [worktrees (accumulate [count 0 _ (vim.fs.dir (vim.fs.dirname first.path))]
                      (+ count 1))]
      (assert (= 1 worktrees) "A second concurrent prepare must not create another worktree"))
    (let [restore (stub core :run #(error "ENOENT: no such file or directory (cwd)" 0))]
      (refresh first)
      (restore))
    (assert (and (not first.refreshing) (= nil first.files))
            "A failed spawn must not leave the refresh running")
    (write (.. first.path "/new.txt") [:change])
    (refresh first)
    (assert (= 1 first.files) "Later refreshes must count again")))

(T.case "an update for an agent whose channel already closed stays pending"
  (fn []
    (let [workspace {:id :closed-channel :task_sha :old}]
      (tset core.jobs workspace.id {:channel 999999 :buf -1})
      (assert (= false (core.paste workspace :text true))
              "A closed channel is reported, not thrown")
      (tset core.jobs workspace.id nil))))

(T.case "failed writes leave no temporary files; renames work without hard links"
  (fn []
    (let [dir (vim.fn.tempname)
          target (.. dir "/state.json")
          restore (stub uv :fs_write #0)
          (ok err) (pcall core.write target :data)]
      (restore)
      (assert (and (not ok) (T.has (tostring err) "incomplete write")) (tostring err))
      (vim.fn.mkdir (.. target "/occupied") :p)
      (assert (not (pcall core.write target :data)) "Renaming onto a non-empty directory fails")
      (assert (= 0 (accumulate [count 0 name (vim.fs.dir dir)]
                     (if (name:find "%.tmp$") (+ count 1) count)))
              "Failed writes must remove their temporary file"))
    (let [task (tasks.create (T.create_repository :nolink) :Linked)
          path (tasks.file task)]
      (vim.fn.writefile ["# Unlinked" "" :Body] path)
      (let [restore (stub uv :fs_link
                          #(values nil "ENOTSUP: operation not supported" :ENOTSUP))
            name (tasks.rename task)]
        (restore)
        (assert (and (T.has name :unlinked) (not (uv.fs_stat path))) name)))))

(T.case "winbar text is literal, even with statusline items in it"
  (fn []
    (let [buf (api.nvim_create_buf false true)
          text " repo%{1+1}%= 100% "]
      (api.nvim_win_set_buf 0 buf)
      (core.winbar buf text)
      (let [shown (. (api.nvim_eval_statusline vim.wo.winbar {:winid 0 :use_winbar true}) :str)]
        (assert (= text shown) shown))
      (api.nvim_win_set_buf 0 (api.nvim_create_buf true false)))))

(T.done "taskbay core: routing, Git scopes, lifecycle, context, stop/resume and dashboard passed")
