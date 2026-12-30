;; Single-scenario headless Neovim driver for the on-demand :TaskbayLive Ollama suite.
;; Invoked by tests/live_ollama/run.fnl with TASKBAY_LIVE_SPEC pointing to a JSON spec file.
(local cfg (vim.json.decode (. (vim.fn.readfile vim.env.TASKBAY_LIVE_SPEC) 1)))
(vim.opt.runtimepath:prepend cfg.plugin_root)
(set vim.opt.swapfile false)

(local messages [])
(set vim.notify #(table.insert messages (tostring $1)))
(vim.cmd.cd (vim.fn.fnameescape cfg.repo_root))

(local taskbay (require :taskbay))
(local core (require :taskbay.core))
(local live (require :taskbay.live))
(local store (require :taskbay.store))

(taskbay.setup {:state_dir cfg.state_dir
                :remote_enabled false
                :live {:enabled true
                       :delay_ms cfg.delay_ms
                       :check_debounce_ms 200
                       :check_cmd cfg.check_cmd}
                :pi {:provider :ollama
                     :model cfg.model
                     :args [:-ne :-ns :-np :--no-mcp]}})

(fn write-report [report]
  (set report.messages messages)
  (vim.fn.writefile [(vim.json.encode report)] cfg.report_file))

(fn tab-buffers []
  (icollect [_ win (ipairs (vim.api.nvim_tabpage_list_wins 0))]
    (let [buf (vim.api.nvim_win_get_buf win)]
      {: win
       : buf
       :name (vim.api.nvim_buf_get_name buf)
       :winbar (. vim.wo win :winbar)
       :agent (= true (. vim.b buf :taskbay_agent))})))

(fn read-json [path]
  (when (vim.uv.fs_stat path)
    (let [(ok data) (pcall vim.json.decode (table.concat (vim.fn.readfile path) "\n"))]
      (when ok data))))

(fn file-contains? [path needle]
  (when (vim.uv.fs_stat path)
    (not= nil (: (table.concat (vim.fn.readfile path) "\n") :find needle 1 true))))

(fn verify-cmd [cwd cmd]
  (let [res (: (vim.system [:sh :-c cmd] {: cwd :text true}) :wait 60000)]
    (values (= 0 res.code) (.. (or res.stdout "") "\n" (or res.stderr "")))))

(fn has-message? [needle]
  (accumulate [found false _ m (ipairs messages) &until found]
    (not= nil (m:find needle 1 true))))

(local report {:ok false :stage :init})

(let [(ok err)
      (pcall
        (fn []
          (let [t0 (vim.uv.hrtime)]
            (var workspace nil)
            (var start-err nil)
            (core.task
              (fn []
                (let [(ok-t err-t)
                      (pcall (fn []
                               (let [repo (core.repository cfg.repo_root :local)
                                     target (store.create repo cfg.task_title cfg.task_body)]
                                 (set workspace (core.prepare repo target :main))
                                 (core.start workspace))))]
                  (when (not ok-t) (set start-err (tostring err-t))))))

            (assert (vim.wait 30000 #(or (not= nil start-err)
                                         (and (not= nil workspace) (not= nil (. core.jobs workspace.id))))
                              50)
                    "Agent did not start in time")
            (assert (= nil start-err) (.. "Start failed: " (tostring start-err)))

            (set report.workspace_path workspace.path)
            (set report.state_path (.. cfg.state_dir "/" workspace.id))
            (set report.stage :started)

            ;; Verify the baseline example compiles and links cleanly before evaluating edits.
            (let [(base-ok base-out) (verify-cmd workspace.path cfg.check_cmd)]
              (assert base-ok (.. "Baseline check_cmd failed:\n" base-out)))

            ;; Open implementation file in the task tab and verify 3-pane Live layout.
            (let [impl-full (.. workspace.path "/" cfg.impl_file)
                  test-full (.. workspace.path "/" cfg.test_file)]
              (core.open workspace)
              (vim.cmd.edit (vim.fn.fnameescape impl-full))
              (core.show workspace)
              (live.refresh_winbar workspace)
              ;; Toggle off/on to exercise immediate 3-pane companion split setup.
              (live.toggle workspace)
              (live.toggle workspace)

              (let [panes (tab-buffers)]
                (var (has-impl has-test has-agent has-live-bar) (values false false false false))
                (each [_ p (ipairs panes)]
                  (when (= p.name impl-full) (set has-impl true))
                  (when (= p.name test-full) (set has-test true))
                  (when p.agent
                    (set has-agent true)
                    (when (and (p.winbar:find :Live 1 true) (p.winbar:find :Pause 1 true))
                      (set has-live-bar true))))
                (set report.layout {: has-impl : has-test : has-agent : has-live-bar})
                (assert (and has-impl has-test has-agent has-live-bar)
                        (.. "3-pane Live layout incomplete: " (vim.json.encode report.layout))))
              (set report.stage :layout_ok)

              ;; Wait for local Ollama + pi to implement the task and pass the real test command.
              (let [job (. core.jobs workspace.id)
                    status-file (.. report.state_path "/" job.run :.json)
                    live-ctrl (.. report.state_path :/live.json)
                    live-check (.. report.state_path :/live-check.json)
                    edited (vim.wait (* cfg.timeout_s 1000)
                                     (fn []
                                       (let [st (read-json status-file)]
                                         (when (and st st.last_edit (< 0 (or st.last_edit.seq 0)))
                                           (set report.last_edit st.last_edit)))
                                       (when (file-contains? impl-full cfg.expect_symbol)
                                         (let [(passed output) (verify-cmd workspace.path cfg.verify_cmd)]
                                           (set report.verify_output output)
                                           passed)))
                                     1000)]
                (set report.status_snapshot (read-json status-file))
                (set report.live_check_after_edit (read-json live-check))
                (let [job (. core.jobs workspace.id)]
                  (when (and job (vim.api.nvim_buf_is_valid job.buf))
                    (let [lines (vim.api.nvim_buf_get_lines job.buf 0 -1 false)
                          non-empty (vim.tbl_filter #(not= "" (vim.trim $)) lines)]
                      (set report.term_tail (vim.list_slice non-empty (math.max 1 (- (length non-empty) 15)))))))
                (set report.ollama_elapsed_s (/ (math.floor (/ (- (vim.uv.hrtime) t0) 100000000)) 10))
                (assert edited (.. "Ollama did not complete a passing implementation within "
                                   cfg.timeout_s "s"))
                (set report.stage :ollama_edit_ok)

                ;; Exercise F7 Pause, unsaved-edits guard, manual edit save, and Resume.
                (live.pause_toggle workspace)
                (let [ctrl-paused (read-json live-ctrl)]
                  (assert (and ctrl-paused (= true ctrl-paused.paused))
                          "F7 did not write paused=true to live.json"))
                (assert (accumulate [found false _ p (ipairs (tab-buffers)) &until found]
                          (and p.agent (not= nil (p.winbar:find :Resume 1 true))))
                        "Winbar did not switch to [▶ Resume] while paused")

                (let [impl-buf (core.find_buffer impl-full)]
                  (assert (<= 0 impl-buf) "Implementation buffer not loaded")
                  (vim.api.nvim_buf_set_lines impl-buf -1 -1 false [cfg.manual_comment])
                  (live.pause_toggle workspace)
                  (assert (live.paused workspace) "F7 must refuse to resume with unsaved manual edits")
                  (assert (has-message? "Save unsaved manual edits")
                          "Missing unsaved-edits warning on F7 resume")
                  (vim.api.nvim_buf_call impl-buf #(vim.cmd "silent write"))
                  (live.pause_toggle workspace)
                  (assert (not (live.paused workspace)) "F7 did not resume after :write")
                  (let [ctrl-resumed (read-json live-ctrl)]
                    (assert (and ctrl-resumed (= false ctrl-resumed.paused))
                            "live.json did not clear paused=false"))
                  (set report.stage :pause_resume_ok)

                  ;; Stop the agent before synthetic error injection so it cannot race with the test write.
                  (core.task #(core.stop workspace))
                  (vim.wait 5000 #(let [j (. core.jobs workspace.id)] (or (= nil j) (= true j.exited))) 50)

                  ;; Exercise compile+link error guard: inject a real compile error and verify recovery.
                  (let [saved-lines (vim.api.nvim_buf_get_lines impl-buf 0 -1 false)
                        broken (vim.list_extend (vim.deepcopy saved-lines) [cfg.broken_line])
                        next-seq (+ (or (?. report :status_snapshot :last_edit :seq)
                                        (?. report :last_edit :seq) 1) 100)]
                    (vim.fn.writefile broken impl-full)
                    (live.on_edit workspace cfg.impl_file next-seq)
                    (let [caught (vim.wait 30000
                                           #(let [chk (read-json live-check)]
                                              (and chk (= next-seq chk.seq) (= false chk.ok)))
                                           200)]
                      (set report.live_check_error (read-json live-check))
                      (assert caught (.. "Live check_cmd did not report ok=false for broken code (got: "
                                         (vim.json.encode (or report.live_check_error {})) ")")))

                    (vim.fn.writefile saved-lines impl-full)
                    (live.on_edit workspace cfg.impl_file (+ next-seq 1))
                    (assert (vim.wait 30000
                                      #(let [chk (read-json live-check)]
                                         (and chk (= (+ next-seq 1) chk.seq) (= true chk.ok)))
                                      200)
                            "Live check_cmd did not recover to ok=true after fix")
                    (set report.live_check_recovered (read-json live-check))
                    (assert (has-message? "Live: errors fixed")
                            "Missing 'Live: errors fixed' confirmation notification")
                    (set report.stage :error_guard_ok))))

              (set report.ok true)))))]
  (when (not ok)
    (set report.error (tostring err))))

(write-report report)
(vim.cmd :qa!)
