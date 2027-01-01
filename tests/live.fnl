;; :TaskbayLive: follow edits, diff flash, LSP/Treesitter/compile guard, and F7 pause/resume.
;; Run: make test T=live
(local T ((require :lib) {:name :live}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local live (require :taskbay.live))
((. (require :taskbay) :setup) {})
(local repository (T.create_repository :repo {:app.lua ["local x = 1" "return x"]}))
(vim.cmd.cd (vim.fn.fnameescape repository.root))
(local repo (T.await #(core.repository repository.root :local)))

(fn said [] (table.concat T.messages "\n"))
(fn state-file [ws name] (.. (. (core.settings) :state_dir) "/" ws.id "/" name))
(fn read-json [path]
  (when (vim.uv.fs_stat path) (core.read_json path)))

(T.case "live settings validation rejects bad values"
  (fn []
    (each [_ [bad expected]
           (ipairs [[{:live :nope} :live]
                    [{:live {:enabled :yes}} :live.enabled]
                    [{:live {:delay_ms -1}} :live.delay_ms]
                    [{:live {:check_debounce_ms -5}} :live.check_debounce_ms]
                    [{:live {:check_cmd "   "}} :live.check_cmd]])]
      (T.configure bad)
      (T.fails core.settings expected))
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled false :delay_ms 100 :check_debounce_ms 30 :check_cmd nil})
      (set vim.g.taskbay cfg))
    (assert (= 30 (. (core.settings) :live :check_debounce_ms)))))

(T.case "commands outside a task tab warn cleanly"
  (fn []
    (set T.messages [])
    (vim.cmd :TaskbayLive)
    (assert (T.has (said) "Switch to a task tab first") (said))
    (set T.messages [])
    (vim.cmd :TaskbayPause)
    (assert (T.has (said) "Switch to a task tab first") (said))))

(T.case "toggle, winbar buttons, prompt rule, follow, flash, unsaved guard, and boundary guard"
  (fn []
    (local task (tasks.create repo "Live sync task" "- [ ] Edit app.lua"))
    (local ws (T.await #(core.prepare repo task :HEAD true)))
    (core.open ws)
    ;; Enable live before starting so task-prompt includes the incremental compile rule.
    (set T.messages [])
    (vim.cmd :TaskbayLive)
    (assert (T.has (said) "Live sync on") (said))
    (assert (= true (live.active ws)))
    (assert (= true (. (read-json (state-file ws :live.json)) :enabled)))
    ;; Right-click on winbar buttons does nothing; left-click toggles.
    (live.toggle_click 1 1 :r "")
    (assert (= true (live.active ws)))
    (live.pause_click 1 1 :r "")
    (assert (= false (. (read-json (state-file ws :live.json)) :paused)))
    ;; Start real stub agent and inspect prompt + winbar.
    (local job (T.start ws))
    (local prompt-path (accumulate [found nil _ arg (ipairs job.argv)]
                         (if (= "@" (arg:sub 1 1)) (arg:sub 2) found)))
    (assert (T.has (core.read prompt-path) "atomic_edit"))
    (core.show ws)
    (local agent-win (vim.api.nvim_get_current_win))
    (assert (T.has (. vim.wo agent-win :winbar) "● Live") (. vim.wo agent-win :winbar))
    (assert (T.has (. vim.wo agent-win :winbar) "[⏸ Pause]") (. vim.wo agent-win :winbar))
    ;; Simulate an edit from pi via accept_status with last_edit.
    (T.write (.. ws.path :/app.lua) ["local x = 1" "local y = 2" "return x + y"])
    (assert (core.accept_status ws job {:version 1
                                        :run job.run
                                        :sequence (+ 1 (or job.sequence 0))
                                        :activity :working
                                        :cwd ws.path
                                        :session ws.session
                                        :last_edit {:path :app.lua :seq 1}}))
    ;; Agent window kept focus while code window opened app.lua and flashed diff extmarks.
    (assert (= agent-win (vim.api.nvim_get_current_win)) "Follow must not steal agent focus")
    (local buf (core.find_buffer (.. ws.path :/app.lua)))
    (assert (<= 0 buf) "Edited file must open in code window")
    (local ns (vim.api.nvim_create_namespace :taskbay_live))
    (assert (< 0 (length (vim.api.nvim_buf_get_extmarks buf ns 0 -1 {}))) "Changed lines flashed")
    ;; Clean edit writes live-check.json {ok: true}.
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 1 c.seq) (= true c.ok)))
                      10))
    ;; Second edit to already-open unmodified buffer reloads it in place.
    (T.write (.. ws.path :/app.lua) ["local x = 1" "local y = 3" "return x + y"])
    (live.on_edit ws :app.lua 2)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 2 c.seq) (= true c.ok)))
                      10))
    (assert (= "local y = 3" (. (vim.api.nvim_buf_get_lines buf 0 -1 false) 2)))
    ;; Stale seq, missing path, and outside-worktree path are ignored.
    (live.on_edit ws :app.lua 1)
    (live.on_edit ws nil 99)
    (live.on_edit ws "../outside.lua" 3)
    (assert (= -1 (core.find_buffer (.. (vim.fs.dirname ws.path) :/outside.lua))))
    ;; Unsaved manual edits in the buffer are NEVER overwritten by live reload.
    (vim.api.nvim_buf_set_lines buf 0 1 false ["-- manual unsaved edit"])
    (assert (. vim.bo buf :modified))
    (set T.messages [])
    (T.write (.. ws.path :/app.lua) ["local x = 99" "return x"])
    (live.on_edit ws :app.lua 4)
    (assert (T.has (said) "Skipped live reload") (said))
    (assert (= "-- manual unsaved edit" (. (vim.api.nvim_buf_get_lines buf 0 1 false) 1)))
    (vim.api.nvim_buf_call buf #(vim.cmd "silent edit!"))
    ;; LSP ERROR diagnostic stops/informs agent; WARN alone passes; repeated error pauses Live.
    (local diag-ns (vim.api.nvim_create_namespace :live_test_diag))
    (vim.diagnostic.set diag-ns buf [{:lnum 0 :col 0 :severity vim.diagnostic.severity.WARN :message "just a warning"}])
    (live.on_edit ws :app.lua 5)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 5 c.seq) (= true c.ok)))
                      10))
    (assert (T.has (. vim.wo agent-win :winbar) "✓") (. vim.wo agent-win :winbar))
    ;; Now inject an ERROR diagnostic and watch live-check.json + winbar ✗ + paste to idle agent.
    (vim.diagnostic.set diag-ns buf [{:lnum 0 :col 0 :severity vim.diagnostic.severity.ERROR :message "undefined var"}])
    (var pasted nil)
    (local restore-paste (T.stub core :paste (fn [_ text] (set pasted text) true)))
    (set job.activity :idle)
    (set T.messages [])
    (live.on_edit ws :app.lua 6)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 6 c.seq) (= false c.ok) (T.has (or c.errors "") "undefined var")))
                      10))
    (assert (T.has (. vim.wo agent-win :winbar) "✗") (. vim.wo agent-win :winbar))
    (assert (vim.wait 1000 #(and pasted (T.has pasted "undefined var")) 10))
    (assert (T.has (said) "Live error in app.lua") (said))
    ;; Identical error on 2nd edit gives one retry; 3rd consecutive identical error pauses Live.
    (set T.messages [])
    (live.on_edit ws :app.lua 7)
    (assert (vim.wait 1000 #(T.has (said) "Live error in app.lua") 10) (said))
    (assert (= false (. (read-json (state-file ws :live.json)) :paused))
            "2nd identical error must allow one retry before pausing")
    (set T.messages [])
    (live.on_edit ws :app.lua 8)
    (assert (vim.wait 1000 #(T.has (said) "Live paused on repeated error") 10) (said))
    (assert (= true (. (read-json (state-file ws :live.json)) :paused)))
    (assert (T.has (. vim.wo agent-win :winbar) "[▶ Resume]") (. vim.wo agent-win :winbar))
    (restore-paste)
    (vim.diagnostic.reset diag-ns buf)
    ;; Resume via pause_click clears paused; Pause/Resume with manual edits notifies agent.
    (live.pause_click 1 1 :l "")
    (assert (= false (. (read-json (state-file ws :live.json)) :paused)))
    (set job.exited nil)
    (set job.activity :idle)
    (set pasted nil)
    (local restore-paste2 (T.stub core :paste (fn [_ text] (set pasted text) true)))
    (var diff-done false)
    (local orig-run core.run)
    (local restore-run (T.stub core :run (fn [argv ...]
                                          (let [r (orig-run argv ...)]
                                            (when (= :diff (. argv 3)) (set diff-done true))
                                            r))))
    (vim.cmd :TaskbayPause)
    (assert (= true (. (read-json (state-file ws :live.json)) :paused)))
    (assert (not= agent-win (vim.api.nvim_get_current_win)) "Pause moves focus to code window")
    (assert (vim.wait 3000 #diff-done 10))
    (restore-run)
    (T.write (.. ws.path :/app.lua) ["-- human edit" "return 42"])
    (vim.cmd :TaskbayPause)
    (assert (= false (. (read-json (state-file ws :live.json)) :paused)))
    (assert (vim.wait 3000 #(and pasted (T.has pasted "manual edits")) 10) (tostring pasted))
    (restore-paste2)
    ;; Treesitter syntax error fallback (broken Lua syntax, zero LSP diagnostics).
    (T.write (.. ws.path :/app.lua) ["function ( broken"])
    (vim.api.nvim_buf_call buf #(vim.cmd "silent edit!"))
    (tset (. vim.bo buf) :filetype :lua)
    (local ts-errs (live.collect_errors buf :app.lua))
    (assert (and (< 0 (length ts-errs)) (T.has (. ts-errs 1) "[SYNTAX]")) (vim.inspect ts-errs))
    ;; Fix syntax and test optional live.check_cmd failure + pass.
    (T.write (.. ws.path :/app.lua) ["return 1"])
    (vim.api.nvim_buf_call buf #(vim.cmd "silent edit!"))
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 100 :check_debounce_ms 30 :check_cmd "echo bad_build >&2; exit 1"})
      (set vim.g.taskbay cfg))
    (local restore-paste3 (T.stub core :paste #true))
    (live.on_edit ws :app.lua 9)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 9 c.seq) (= false c.ok) (T.has (or c.errors "") "bad_build")))
                      10))
    (restore-paste3)
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 100 :check_debounce_ms 30 :check_cmd "true"})
      (set vim.g.taskbay cfg))
    (live.on_edit ws :app.lua 10)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 10 c.seq) (= true c.ok)))
                      10))
    ;; When live.check_cmd is nil, Live reuses finish_check if configured.
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 100 :check_debounce_ms 30})
      (set cfg.finish_check "echo finish_check_err >&2; exit 1")
      (set vim.g.taskbay cfg))
    (live.sync_control ws)
    (assert (< 0 (or (. (read-json (state-file ws :live.json)) :check_wait_ms) 0))
            "live.json must set check_wait_ms when finish_check is reused")
    (local restore-paste-fc (T.stub core :paste #true))
    (live.on_edit ws :app.lua 11)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 11 c.seq) (= false c.ok) (T.has (or c.errors "") "finish_check_err")))
                      10))
    (restore-paste-fc)
    (let [cfg vim.g.taskbay]
      (set cfg.finish_check nil)
      (set cfg.live {:enabled true :delay_ms 100 :check_debounce_ms 30 :check_cmd "true"})
      (set vim.g.taskbay cfg))
    ;; Background tab check still runs without stealing focus.
    (vim.cmd.tabfirst)
    (live.on_edit ws :app.lua 12)
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 12 c.seq) (= true c.ok)))
                      10))
    ;; Multi-file atomic edit reloads both files together and checks LSP across both buffers.
    (core.open ws)
    (T.write (.. ws.path :/helper.lua) ["return 2"])
    (T.write (.. ws.path :/app.lua) ["return 1"])
    (live.on_edit ws :app.lua 13 [:app.lua :helper.lua])
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 13 c.seq) (= true c.ok)))
                      10))
    (local helper-buf (core.find_buffer (.. ws.path :/helper.lua)))
    (assert (<= 0 helper-buf) "Secondary file in atomic edit is loaded for LSP")
    ;; Already-loaded secondary file reloads cleanly, and LSP error on secondary file is caught.
    (T.write (.. ws.path :/helper.lua) ["return 3"])
    (vim.diagnostic.set diag-ns helper-buf [{:lnum 0 :col 0 :severity vim.diagnostic.severity.ERROR :message "helper err"}])
    (local restore-paste4 (T.stub core :paste #true))
    (live.on_edit ws :app.lua 14 [:app.lua :helper.lua])
    (assert (vim.wait 1000 #(let [c (read-json (state-file ws :live-check.json))]
                              (and c (= 14 c.seq) (= false c.ok) (T.has (or c.errors "") "helper err")))
                      10))
    (restore-paste4)
    (vim.diagnostic.reset diag-ns helper-buf)
    ;; Secondary file with unsaved manual edits is skipped rather than overwritten.
    (vim.api.nvim_buf_set_lines helper-buf 0 1 false ["-- unsaved helper"])
    (set T.messages [])
    (live.on_edit ws :app.lua 15 [:app.lua :helper.lua])
    (assert (T.has (said) "Skipped live reload of helper.lua") (said))
    (vim.api.nvim_buf_call helper-buf #(vim.cmd "silent edit!"))
    ;; Toggle off via toggle_click.
    (live.toggle_click 1 1 :l "")
    (assert (= false (live.active ws)))
    (assert (T.has (. vim.wo agent-win :winbar) "○ Live") (. vim.wo agent-win :winbar))
    ;; Cleanup on delete.
    (T.await #(core.delete ws))))

(T.case "live mode keeps implementation file, companion test file, and pi agent all visible in split view"
  (fn []
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled false :delay_ms 100 :check_debounce_ms 30 :check_cmd nil})
      (set vim.g.taskbay cfg))
    (local task (tasks.create repo "TDD split task" "- [ ] Add feature"))
    (local ws (T.await #(core.prepare repo task :HEAD true)))
    (vim.fn.mkdir (.. ws.path :/tests) :p)
    (T.write (.. ws.path :/tests/app.lua) ["-- test for app.lua" "assert(true)"])
    (core.open ws)
    (vim.cmd :TaskbayLive)
    (local job (T.start ws))
    ;; Hide the agent window first to verify live edit ensures the pi window is visible again.
    (local hidden-win (vim.fn.bufwinid job.buf))
    (when (not= -1 hidden-win) (core.hide hidden-win))
    (assert (= -1 (vim.fn.bufwinid job.buf)))
    ;; Companion lookup works in both directions (impl -> test and test -> impl), including nested dirs.
    (assert (= "tests/app.lua" (live.companion ws.path :app.lua))
            (tostring (live.companion ws.path :app.lua)))
    (assert (= "app.lua" (live.companion ws.path "tests/app.lua"))
            (tostring (live.companion ws.path "tests/app.lua")))
    (vim.fn.mkdir (.. ws.path :/src) :p)
    (T.write (.. ws.path :/src/mod.lua) ["return 1"])
    (T.write (.. ws.path :/src/mod.test.lua) ["assert(true)"])
    (assert (= "src/mod.test.lua" (live.companion ws.path "src/mod.lua")))
    (assert (= "src/mod.lua" (live.companion ws.path "src/mod.test.lua")))
    ;; PascalCase *Tests.<ext> companion discovery (C# / Java convention).
    (T.write (.. ws.path :/src/Ledger.cs) ["class Ledger {}"])
    (T.write (.. ws.path :/tests/LedgerTests.cs) ["class LedgerTests {}"])
    (assert (= "tests/LedgerTests.cs" (live.companion ws.path "src/Ledger.cs")))
    (assert (= "src/Ledger.cs" (live.companion ws.path "tests/LedgerTests.cs")))
    ;; Absolute paths from pi normalize to worktree-relative so same-directory companions open cleanly.
    (set T.messages [])
    (live.on_edit ws (.. ws.path :/src/mod.lua) 1 nil "abs path feature")
    (assert (T.has (said) "(src/mod.lua)") (said))
    (assert (not (T.has (said) ws.path)) "Notification must show relative path, not full worktree path")
    (assert (not= -1 (vim.fn.bufwinid (core.find_buffer (.. ws.path :/src/mod.test.lua))))
            "Same-directory companion must open even when pi sends an absolute path")
    ;; sync_control publishes check_wait_ms > 0 when check_cmd is configured.
    (T.configure {:live {:enabled true :delay_ms 50 :check_debounce_ms 30 :check_cmd "true"}})
    (live.sync_control ws)
    (assert (< 0 (or (. (read-json (state-file ws :live.json)) :check_wait_ms) 0))
            "live.json must set check_wait_ms when check_cmd is configured")
    (T.configure {:live {:enabled true :delay_ms 50 :check_debounce_ms 30}})
    ;; Editing the implementation file opens app.lua, splits tests/app.lua, and shows the pi window.
    (T.write (.. ws.path :/app.lua) ["local x = 10" "return x"])
    (live.on_edit ws :app.lua 2)
    (local visible (vim.tbl_map #(vim.api.nvim_buf_get_name (vim.api.nvim_win_get_buf $))
                                (vim.api.nvim_tabpage_list_wins 0)))
    (assert (= 3 (length visible)) (.. "Expected 3 windows (impl, test, pi), got: " (vim.inspect visible)))
    (assert (not= -1 (vim.fn.bufwinid job.buf)) "Pi agent window must be visible")
    (assert (: (vim.iter visible) :any #(T.has $ "/app.lua")) (vim.inspect visible))
    (assert (: (vim.iter visible) :any #(T.has $ "/tests/app.lua")) (vim.inspect visible))
    ;; A second edit to the test file reuses the existing 3 windows (no duplicate splits).
    (T.write (.. ws.path :/tests/app.lua) ["-- updated test" "assert(10 == 10)"])
    (live.on_edit ws "tests/app.lua" 3)
    (assert (= 3 (length (vim.api.nvim_tabpage_list_wins 0))) "Must reuse existing impl/test/pi split")
    ;; UX: feature label from atomic_edit is announced; error jumps code window to error line;
    ;; paused surfaces in live.paused(), panel, and tabline; F7 focuses impl window (not test split).
    (set T.messages [])
    (live.on_edit ws :app.lua 4 [:app.lua :tests/app.lua] "add multiplier")
    (assert (T.has (said) "Live: add multiplier") (said))
    (local app-buf (core.find_buffer (.. ws.path :/app.lua)))
    (local app-win (vim.fn.bufwinid app-buf))
    (local err-ns (vim.api.nvim_create_namespace :live_ux_err))
    (vim.diagnostic.set err-ns app-buf [{:lnum 1 :col 0 :severity vim.diagnostic.severity.ERROR :message "line 2 err"}])
    (local restore-p (T.stub core :paste #true))
    (set job.activity :idle)
    (live.on_edit ws :app.lua 5)
    (assert (vim.wait 1000 #(= 2 (. (vim.api.nvim_win_get_cursor app-win) 1)) 10)
            "Code window must jump to the first error line")
    (restore-p)
    (vim.diagnostic.reset err-ns app-buf)
    ;; UX: fixing the error reports positive confirmation ("Live: errors fixed").
    (set T.messages [])
    (live.on_edit ws :app.lua 6)
    (assert (vim.wait 1000 #(T.has (said) "Live: errors fixed") 10) (said))
    ;; Pause surfaces via live.paused(), tabline highlight, and focuses impl window (even from test split).
    (local test-win (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))))
    (vim.api.nvim_set_current_win test-win)
    (vim.cmd :TaskbayPause)
    (assert (= true (live.paused ws)) "live.paused() must be true while paused")
    (assert (= app-win (vim.api.nvim_get_current_win)) "F7 Pause must focus the implementation window")
    ;; UX: resuming with unsaved manual edits in the worktree refuses and stays paused.
    (vim.api.nvim_buf_set_lines app-buf 0 1 false ["-- unsaved manual edit"])
    (set T.messages [])
    (vim.cmd :TaskbayPause)
    (assert (and (= true (live.paused ws)) (T.has (said) "Save unsaved manual edits")) (said))
    (vim.api.nvim_buf_call app-buf #(vim.cmd "silent edit!"))
    ;; UX: panel shows paused count in header, "p resume" in footer, w jumps to paused, and p resumes it.
    (local ui (require :taskbay.ui))
    (assert (T.has (ui.statusline) "| paused") (ui.statusline))
    (assert (T.has (ui.tabline) "paused") (ui.tabline))
    (vim.cmd.tabfirst)
    (assert (T.has (ui.tabline) "%#TaskbayTabWaiting#") "Paused task tab must highlight in tabline")
    (ui.dashboard ws.id)
    (assert (vim.wait 3000 #(T.has (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n") "1 paused") 10)
            "Panel header must show paused count")
    (assert (T.has (vim.inspect (. (vim.api.nvim_win_get_config 0) :footer)) "p resume")
            "Paused row footer must advertise p resume")
    (vim.fn.feedkeys :w :xt)
    (assert (vim.wait 3000 #(= ws (core.current)) 10) "w in panel must jump to paused task")
    (ui.dashboard ws.id)
    (assert (vim.wait 3000 #(T.has (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n") :paused) 10))
    (assert (T.has (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n") "● live")
            "Panel row must show inline live badge when Live is enabled")
    (vim.fn.feedkeys :p :xt)
    (assert (vim.wait 3000 #(= false (live.paused ws)) 10) "p in panel must resume a paused task")
    ;; L in the panel toggles Live sync on the selected task while keeping the panel open.
    (ui.dashboard ws.id)
    (assert (vim.wait 3000 #(T.has (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n") "● live") 10))
    (vim.fn.feedkeys :L :xt)
    (assert (vim.wait 3000 #(= false (live.active ws)) 10) "L in panel must toggle Live off")
    (vim.fn.feedkeys :L :xt)
    (assert (vim.wait 3000 #(= true (live.active ws)) 10) "L in panel must toggle Live back on")
    (vim.fn.feedkeys :q :xt)
    ;; Turning Live ON while already viewing app.lua opens its companion test split immediately.
    (vim.cmd :TaskbayLive) ; turn off
    (vim.api.nvim_win_close test-win true)
    (vim.api.nvim_set_current_win app-win)
    (vim.cmd :TaskbayLive) ; turn back on -> opens tests/app.lua split right away
    (assert (not= -1 (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))))
            "Turning Live ON while viewing a file with a companion test opens the split immediately")
    ;; Edge: check_cmd multi-line errors preserve newlines (capped at 15 lines) after pause/resume.
    (T.configure {:live {:enabled true :delay_ms 50 :check_debounce_ms 30
                         :check_cmd "printf 'line1\\nline2\\nline3\\n' >&2; exit 1"}})
    (vim.cmd :TaskbayPause)
    (vim.cmd :TaskbayPause)
    (live.on_edit ws :app.lua 20)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 20 chk.seq) (= false chk.ok))) 10)
            "check_cmd failure after pause/resume must write live-check.json")
    (local ml-err (. (read-json (state-file ws :live-check.json)) :errors))
    (assert (T.has ml-err "line1\nline2\nline3") (.. "Multi-line check_cmd output must keep newlines: " (tostring ml-err)))
    ;; Edge: fixing check_cmd recovers live-check.json to ok=true and announces fix.
    (T.configure {:live {:enabled true :delay_ms 50 :check_debounce_ms 30 :check_cmd "true"}})
    (set T.messages [])
    (live.on_edit ws :app.lua 21)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 21 chk.seq) (= true chk.ok))) 10)
            "check_cmd recovery must write ok=true to live-check.json")
    (assert (T.has (said) "Live: errors fixed") (said))
    ;; Edge: external file update right before F7 pause is reloaded by checktime so :write succeeds.
    (T.write (.. ws.path :/app.lua) ["local x = 99" "return x"])
    (vim.cmd :TaskbayPause)
    (vim.api.nvim_buf_set_lines app-buf -1 -1 false ["-- manual addition"])
    (vim.api.nvim_buf_call app-buf #(vim.cmd "silent write"))
    (vim.cmd :TaskbayPause)
    (assert (= false (live.paused ws)) "Resuming after checktime + :write must succeed cleanly")
    ;; Edge: closing the companion test pane and receiving a new edit recreates the 3-pane split.
    (local cur-test-win (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))))
    (vim.api.nvim_win_close cur-test-win true)
    (live.on_edit ws :app.lua 22)
    (assert (not= -1 (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))))
            "New edit after closing test split must recreate companion split")
    ;; Auto-layout: toggling Live ON from a blank [No Name] buffer discovers and opens an impl + test pair.
    (vim.cmd :TaskbayLive) ; turn off
    (vim.api.nvim_win_close (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))) true)
    (vim.api.nvim_set_current_win app-win)
    (vim.cmd :enew) ; blank [No Name] buffer in the code window
    (assert (= "" (vim.api.nvim_buf_get_name 0)))
    (vim.cmd :TaskbayLive) ; turn on -> must auto-discover and open impl + companion test split
    (let [wins (vim.api.nvim_tabpage_list_wins 0)
          names (vim.tbl_map #(vim.api.nvim_buf_get_name (vim.api.nvim_win_get_buf $)) wins)]
      (assert (= 3 (length wins)) (.. "Expected 3 panes from blank tab, got: " (vim.inspect names)))
      (assert (: (vim.iter names) :any #(or (T.has $ "/tests/") (T.has $ ".test.")))
              (.. "Expected a companion test file to open automatically, got: " (vim.inspect names))))
    ;; Auto-layout on core.show when live.enabled=true and code window is blank.
    (vim.api.nvim_win_close (vim.fn.bufwinid (core.find_buffer (.. ws.path :/tests/app.lua))) true)
    (vim.api.nvim_set_current_win app-win)
    (vim.cmd :enew)
    (core.show ws)
    (assert (= 3 (length (vim.api.nvim_tabpage_list_wins 0)))
            "core.show with Live enabled must auto-open impl + companion test split on a blank tab")
    (T.await #(core.delete ws))))

(T.case "live preserves stdout+stderr on check_cmd, resets sequence on restart, and discovers multi-language companions"
  (fn []
    (local task (tasks.create repo "Multi-lang live task" "- [ ] Edit code"))
    (local ws (T.await #(core.prepare repo task :HEAD true)))
    (T.write (.. ws.path :/check.sh)
             ["printf 'src/app.ts(2,1): error TS2322\\n\\nMAKELEVEL=%s\\n' \"${MAKELEVEL:-unset}\""
              "echo 'make: *** [Makefile:4: check] Error 2' >&2"
              "exit 1"])
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 50 :check_debounce_ms 30 :check_cmd "sh check.sh"})
      (set vim.g.taskbay cfg))
    (core.open ws)
    (local job (T.start ws))
    ;; check_wait_ms allows slower toolchains (dotnet/cargo) to finish before extension gives up.
    (assert (<= 15000 (or (. (read-json (state-file ws :live.json)) :check_wait_ms) 0))
            "check_wait_ms should be at least 15000 ms for compiled toolchains")
    ;; check_cmd failure includes BOTH stdout (tsc/dotnet) and stderr (make), unsets MAKELEVEL,
    ;; strips blank lines, and jumps to (line,col): errors.
    (local restore-paste (T.stub core :paste #true))
    (live.on_edit ws :app.lua 5)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 5 chk.seq) (= false chk.ok))) 10))
    (local combined-err (. (read-json (state-file ws :live-check.json)) :errors))
    (assert (T.has combined-err "TS2322") (.. "stdout compiler error must be preserved: " (tostring combined-err)))
    (assert (T.has combined-err "MAKELEVEL=unset") (.. "MAKELEVEL must be unset: " (tostring combined-err)))
    (assert (not (T.has combined-err "\n\n")) (.. "Blank lines must be stripped: " (tostring combined-err)))
    (assert (T.has combined-err "Makefile:4") (.. "stderr make error must be preserved: " (tostring combined-err)))
    (local app-win (vim.fn.bufwinid (core.find_buffer (.. ws.path :/app.lua))))
    (assert (= 2 (. (vim.api.nvim_win_get_cursor app-win) 1))
            "Code window must jump to line from (line,col): diagnostics (tsc/dotnet)")
    (restore-paste)
    ;; When the agent stays working and fixes the error with a new edit (seq+1), inform-when-idle
    ;; cancels without pasting a duplicate error prompt once the agent settles.
    (var dup-pasted nil)
    (local restore-dup (T.stub core :paste (fn [_ text] (set dup-pasted text) true)))
    (set job.activity :working)
    (live.on_edit ws :app.lua 6)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 6 chk.seq) (= false chk.ok))) 10))
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 50 :check_debounce_ms 30 :check_cmd "true"})
      (set vim.g.taskbay cfg))
    (live.on_edit ws :app.lua 7)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 7 chk.seq) (= true chk.ok))) 10))
    (set job.activity :idle)
    (vim.wait 250 #(not= nil dup-pasted) 25)
    (assert (= nil dup-pasted) (.. "inform-when-idle must cancel when superseded by newer edit: " (tostring dup-pasted)))
    (restore-dup)
    ;; Stopping and resuming/restarting resets last_seq and removes stale live-check.json so seq=1 works.
    (let [cfg vim.g.taskbay]
      (set cfg.live {:enabled true :delay_ms 50 :check_debounce_ms 30 :check_cmd "true"})
      (set vim.g.taskbay cfg))
    (T.await #(core.stop_wait ws job))
    (T.start ws)
    (assert (= nil (vim.uv.fs_stat (state-file ws :live-check.json)))
            "New agent run must clear stale live-check.json")
    (live.on_edit ws :app.lua 1)
    (assert (vim.wait 2000 #(let [chk (read-json (state-file ws :live-check.json))]
                              (and chk (= 1 chk.seq) (= true chk.ok))) 10)
            "seq=1 after agent restart/resume must not be dropped as stale")
    ;; Multi-language companion discovery:
    ;; 1. C header -> companion test .c
    (vim.fn.mkdir (.. ws.path :/include) :p)
    (vim.fn.mkdir (.. ws.path :/src) :p)
    (vim.fn.mkdir (.. ws.path :/tests) :p)
    (T.write (.. ws.path :/include/kv.h) ["int kv_get(void);"])
    (T.write (.. ws.path :/src/kv.c) ["#include \"kv.h\""])
    (T.write (.. ws.path :/tests/test_kv.c) ["int main(void) { return 0; }"])
    (assert (= "tests/test_kv.c" (live.companion ws.path "include/kv.h"))
            (tostring (live.companion ws.path "include/kv.h")))
    ;; 2. Rust src/lib.rs <-> single tests/*_test.rs even with different stem
    (T.write (.. ws.path :/src/lib.rs) ["pub fn eval() -> i64 { 0 }"])
    (T.write (.. ws.path :/tests/eval_test.rs) ["#[test] fn t() {}"])
    (assert (= "tests/eval_test.rs" (live.companion ws.path "src/lib.rs"))
            (tostring (live.companion ws.path "src/lib.rs")))
    (assert (= "src/lib.rs" (live.companion ws.path "tests/eval_test.rs"))
            (tostring (live.companion ws.path "tests/eval_test.rs")))
    ;; 3. .NET C# PascalCase Tests/ directory + ignoring obj/ generated files
    (vim.fn.mkdir (.. ws.path :/Tests) :p)
    (vim.fn.mkdir (.. ws.path :/obj) :p)
    (T.write (.. ws.path :/obj/Board.cs) ["// generated"])
    (T.write (.. ws.path :/src/Board.cs) ["namespace App; class Board {}"])
    (T.write (.. ws.path :/Tests/BoardTests.cs) ["namespace App; class BoardTests {}"])
    (assert (= "Tests/BoardTests.cs" (live.companion ws.path "src/Board.cs"))
            (tostring (live.companion ws.path "src/Board.cs")))
    (assert (= "src/Board.cs" (live.companion ws.path "Tests/BoardTests.cs"))
            (tostring (live.companion ws.path "Tests/BoardTests.cs")))
    ;; 4. TypeScript __tests__/ and tests/*.test.ts
    (vim.fn.mkdir (.. ws.path :/src/__tests__) :p)
    (T.write (.. ws.path :/src/clock.ts) ["export const x = 1;"])
    (T.write (.. ws.path :/src/__tests__/clock.test.ts) ["export {};"])
    (assert (= "src/__tests__/clock.test.ts" (live.companion ws.path "src/clock.ts"))
            (tostring (live.companion ws.path "src/clock.ts")))
    (assert (= "src/clock.ts" (live.companion ws.path "src/__tests__/clock.test.ts"))
            (tostring (live.companion ws.path "src/__tests__/clock.test.ts")))
    (T.await #(core.delete ws))))

(T.done "taskbay live: follow, flash, LSP/Treesitter/compile guard, and pause/resume")
