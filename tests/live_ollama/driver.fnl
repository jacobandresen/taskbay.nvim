;; Unified headless Neovim driver for all from-scratch `make test-live` examples.
;; Supports single-task and multi-task chunked examples, optional headless SDL2 PPM visual checks,
;; and optional :TaskbayLive workflow checks (3-pane layout, F7 pause/resume, compile-error guard).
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
                       :check_debounce_ms 300
                       :check_cmd cfg.check_cmd}
                :pi {:provider :ollama
                     :model cfg.model
                     :args [:-ne :-np :--no-mcp]}})

(fn write-report [report]
  (set report.messages messages)
  (vim.fn.writefile [(vim.json.encode report)] cfg.report_file))

(fn read-json [path]
  (when (vim.uv.fs_stat path)
    (let [(ok data) (pcall vim.json.decode (table.concat (vim.fn.readfile path) "\n"))]
      (when ok data))))

(fn has-message? [needle]
  (accumulate [found false _ m (ipairs messages) &until found]
    (not= nil (m:find needle 1 true))))

(fn tab-buffers []
  (icollect [_ win (ipairs (vim.api.nvim_tabpage_list_wins 0))]
    (let [buf (vim.api.nvim_win_get_buf win)]
      {:win win :buf buf :name (vim.api.nvim_buf_get_name buf)
       :winbar (. vim.wo win :winbar) :agent (= true (. vim.b buf :taskbay_agent))})))

(fn read-ppm [path]
  (let [f (io.open path :rb)]
    (if (not f)
        (values nil (.. "Missing PPM file: " path))
        (let [raw (f:read :*a)]
          (f:close)
          (var pos 1)
          (fn next-tok []
            (while (<= pos (length raw))
              (let [c (raw:sub pos pos)]
                (if (c:match "%s") (set pos (+ pos 1))
                    (= "#" c) (let [nl (raw:find "\n" pos true)]
                                (set pos (if nl (+ nl 1) (+ (length raw) 1))))
                    (lua :break))))
            (when (<= pos (length raw))
              (let [start pos]
                (while (and (<= pos (length raw)) (not (: (raw:sub pos pos) :match "%s")))
                  (set pos (+ pos 1)))
                (raw:sub start (- pos 1)))))
          (let [magic (next-tok)
                w (tonumber (next-tok))
                h (tonumber (next-tok))
                maxv (tonumber (next-tok))]
            (if (or (and (not= :P6 magic) (not= :P3 magic)) (not w) (not h) (not maxv) (< w 64) (< h 64))
                (values nil (.. "Invalid PPM header: " (tostring magic) " " (tostring w) "x" (tostring h)))
                (let [pixels []]
                  (if (= :P6 magic)
                      (do
                        (set pos (+ pos 1))
                        (when (< (- (length raw) pos -1) (* w h 3))
                          (lua "return nil, 'Truncated P6 PPM data'"))
                        (for [i 0 (- (* w h) 1)]
                          (let [o (+ pos (* i 3))]
                            (table.insert pixels (raw:sub o (+ o 2))))))
                      (for [_ 1 (* w h)]
                        (let [r (tonumber (next-tok)) g (tonumber (next-tok)) b (tonumber (next-tok))]
                          (when (or (not r) (not g) (not b))
                            (lua "return nil, 'Truncated P3 PPM data'"))
                          (table.insert pixels (string.char (% r 256) (% g 256) (% b 256))))))
                  {: w : h : pixels})))))))

(fn verify-visual [vdir vis]
  (if (not (vim.uv.fs_stat (.. vdir "/" vis.bin)))
      (values false (.. "Missing binary " vis.bin " (Makefile must build it)"))
      (let [ldd (: (vim.system [:ldd vis.bin] {:cwd vdir :text true}) :wait 10000)]
        (if (or (not= 0 ldd.code) (not (: (or ldd.stdout "") :find vis.ldd 1 true)))
            (values false (.. vis.bin " is not linked against " vis.ldd))
            (let [r1 (: (vim.system (vim.list_extend [vis.bin] vis.args1)
                                    {:cwd vdir :text true :env {:SDL_VIDEODRIVER :dummy}}) :wait 5000)
                  r2 (: (vim.system (vim.list_extend [vis.bin] vis.args2)
                                    {:cwd vdir :text true :env {:SDL_VIDEODRIVER :dummy}}) :wait 5000)]
              (if (or (not= 0 r1.code) (not= 0 r2.code))
                  (values false (.. "Headless " vis.bin " failed (rc1=" r1.code " rc2=" r2.code ")"))
                  (let [(p1 e1) (read-ppm (.. vdir "/" vis.f1))
                        (p2 e2) (read-ppm (.. vdir "/" vis.f2))]
                    (if (not p1) (values false e1)
                        (not p2) (values false e2)
                        (or (not= p1.w p2.w) (not= p1.h p2.h)) (values false "Frame size mismatch")
                        (let [total (* p1.w p1.h) bg (. p1.pixels 1)]
                          (var (fg1 fg2 diff) (values 0 0 0))
                          (for [i 1 total]
                            (let [a (. p1.pixels i) b (. p2.pixels i)]
                              (when (not= a bg) (set fg1 (+ fg1 1)))
                              (when (not= b bg) (set fg2 (+ fg2 1)))
                              (when (not= a b) (set diff (+ diff 1)))))
                          (let [stats {:w p1.w :h p1.h :fg1 fg1 :fg2 fg2 :diff diff}]
                            (if (< fg1 50) (values false (.. "Frame 1 blank (fg=" fg1 ")") stats)
                                (< fg2 50) (values false (.. "Frame 2 blank (fg=" fg2 ")") stats)
                                (> fg1 (* total 0.95)) (values false "Frame 1 almost solid" stats)
                                (< diff 20) (values false (.. "No motion between frames (diff=" diff ")") stats)
                                (values true "OK" stats))))))))))))

(fn missing-files [dir files]
  (icollect [_ rel (ipairs files)]
    (when (not (vim.uv.fs_stat (.. dir "/" rel))) rel)))

(fn verify-step [src-cwd cmd ?visual]
  (let [vdir (vim.fn.tempname)]
    (vim.fn.mkdir vdir :p)
    (let [cp (: (vim.system [:cp :-a (.. src-cwd "/.") vdir] {:text true}) :wait 10000)]
      (if (not= 0 cp.code)
          (do (vim.fn.delete vdir :rf) (values false "Failed to snapshot worktree"))
          (let [(ok msg stats)
                (let [res (: (vim.system [:env :-u :MAKELEVEL :LC_ALL=C :sh :-c cmd] {:cwd vdir :text true}) :wait 60000)]
                  (if (not= 0 res.code)
                      (let [parts (vim.tbl_filter #(not= "" $) [(vim.trim (or res.stdout "")) (vim.trim (or res.stderr ""))])
                            lines (vim.tbl_filter #(not= "" (vim.trim $)) (vim.split (table.concat parts "\n") "\r?\n"))
                            tail (vim.list_slice lines (math.max 1 (- (length lines) 14)))]
                        (values false (.. "verify failed:\n" (table.concat tail "\n"))))
                      (if ?visual (verify-visual vdir ?visual) (values true "OK"))))]
            (vim.fn.delete vdir :rf)
            (values ok msg stats))))))

(fn verify-live-checks [workspace state-path lc last-seq]
  (let [impl-full (.. workspace.path "/" lc.impl_file)
        test-full (.. workspace.path "/" lc.test_file)
        live-ctrl (.. state-path :/live.json)
        live-check (.. state-path :/live-check.json)]
    (core.open workspace)
    (vim.cmd.edit (vim.fn.fnameescape impl-full))
    (core.show workspace)
    (live.toggle workspace)
    (live.toggle workspace)
    (var (has-impl has-test has-agent has-bar) (values false false false false))
    (each [_ p (ipairs (tab-buffers))]
      (when (= p.name impl-full) (set has-impl true))
      (when (= p.name test-full) (set has-test true))
      (when p.agent
        (set has-agent true)
        (when (and (p.winbar:find :Live 1 true) (p.winbar:find :Pause 1 true))
          (set has-bar true))))
    (assert (and has-impl has-test has-agent has-bar) "3-pane Live layout incomplete")
    (live.pause_toggle workspace)
    (assert (= true (?. (read-json live-ctrl) :paused)) "F7 did not set paused=true")
    (let [impl-buf (core.find_buffer impl-full)]
      (assert (<= 0 impl-buf) "Implementation buffer not loaded")
      (vim.api.nvim_buf_set_lines impl-buf -1 -1 false [lc.manual_comment])
      (live.pause_toggle workspace)
      (assert (live.paused workspace) "F7 must refuse to resume with unsaved manual edits")
      (vim.api.nvim_buf_call impl-buf #(vim.cmd "silent write"))
      (live.pause_toggle workspace)
      (assert (not (live.paused workspace)) "F7 did not resume after :write")
      (core.task #(core.stop workspace))
      (vim.wait 5000 #(let [j (. core.jobs workspace.id)] (or (= nil j) (= true j.exited))) 50)
      (let [saved (vim.api.nvim_buf_get_lines impl-buf 0 -1 false)
            next-seq (+ (or last-seq 1) 100)]
        (vim.fn.writefile (vim.list_extend (vim.deepcopy saved) [lc.broken_line]) impl-full)
        (live.on_edit workspace lc.impl_file next-seq)
        (assert (vim.wait 30000 #(let [c (read-json live-check)] (and c (= next-seq c.seq) (= false c.ok))) 200)
                "Live check_cmd did not report ok=false for broken code")
        (vim.fn.writefile saved impl-full)
        (live.on_edit workspace lc.impl_file (+ next-seq 1))
        (assert (vim.wait 30000 #(let [c (read-json live-check)] (and c (= (+ next-seq 1) c.seq) (= true c.ok))) 200)
                "Live check_cmd did not recover to ok=true after fix")
        (assert (has-message? "Live: errors fixed") "Missing 'Live: errors fixed' notification")))))

(fn land-step [workspace step-idx]
  (let [env {:GIT_AUTHOR_NAME "Taskbay Test" :GIT_AUTHOR_EMAIL "test@taskbay.local"
             :GIT_COMMITTER_NAME "Taskbay Test" :GIT_COMMITTER_EMAIL "test@taskbay.local"}]
    (each [_ argv (ipairs [[:git :add :-A]
                           [:git :commit :-q :--allow-empty :-m (.. "Complete step " step-idx)]])]
      (let [res (: (vim.system argv {:cwd workspace.path :text true : env}) :wait 15000)]
        (assert (= 0 res.code) (.. (table.concat argv " ") " failed: " (or res.stderr "")))))
    (let [res (: (vim.system [:git :merge :-q :--ff-only workspace.branch]
                             {:cwd cfg.repo_root :text true : env}) :wait 15000)]
      (assert (= 0 res.code) (.. "git merge failed: " (or res.stderr ""))))))

(local steps
  (if (and (= :table (type cfg.tasks)) (< 0 (length cfg.tasks)))
      cfg.tasks
      [{:title cfg.task_title :body cfg.task_body :required_files cfg.required_files
        :check_cmd cfg.check_cmd :verify_cmd cfg.verify_cmd :visual cfg.visual}]))

(local report {:ok false :stage :init :total_edits 0})

(let [(ok err)
      (pcall
        (fn []
          (let [t0 (vim.uv.hrtime)
                per-step-timeout (math.max 90 cfg.timeout_s)]
            (each [idx step (ipairs steps)]
              (let [tb vim.g.taskbay]
                (set tb.live.check_cmd step.check_cmd)
                (set vim.g.taskbay tb))
              (var (workspace start-err) (values nil nil))
              (core.task
                (fn []
                  (let [(ok-t err-t)
                        (pcall (fn []
                                 (let [repo (core.repository cfg.repo_root :local)
                                       target (store.create repo step.title step.body)]
                                   (set workspace (core.prepare repo target :main))
                                   (core.start workspace))))]
                    (when (not ok-t) (set start-err (tostring err-t))))))
              (assert (vim.wait 30000 #(or (not= nil start-err)
                                           (and (not= nil workspace) (not= nil (. core.jobs workspace.id)))) 50)
                      "Agent did not start in time")
              (assert (= nil start-err) (.. "Start failed: " (tostring start-err)))
              (set report.workspace_path workspace.path)
              (set report.state_path (.. cfg.state_dir "/" workspace.id))
              (set report.stage (.. :step_ idx))
              (core.open workspace)
              (core.show workspace)
              (live.refresh_winbar workspace)
              (let [job (. core.jobs workspace.id)
                    status-file (.. report.state_path "/" job.run :.json)
                    step-ok (do
                              (var (idle-since continues done-ok) (values nil 0 false))
                              (vim.wait (* per-step-timeout 1000)
                                        (fn []
                                          (let [st (read-json status-file)
                                                missing (missing-files workspace.path step.required_files)]
                                            (when (and st st.last_edit (< 0 (or st.last_edit.seq 0)))
                                              (set report.last_edit {:seq (+ report.total_edits st.last_edit.seq)}))
                                            (if (= 0 (length missing))
                                                (let [(vok vmsg vstats) (verify-step workspace.path step.verify_cmd step.visual)]
                                                  (set report.verify_msg vmsg)
                                                  (when vstats (set report.visual_stats vstats))
                                                  (when vok (set done-ok true)))
                                                (set report.verify_msg (.. "missing required files: " (table.concat missing ", "))))
                                            (if done-ok
                                                true
                                                (if (and st (= :idle st.activity)
                                                         (or (= :completed st.outcome) (= :error st.outcome) (= :aborted st.outcome)))
                                                    (do
                                                      (when (not idle-since) (set idle-since (vim.uv.now)))
                                                      (if (and (< continues 4)
                                                               (>= (- (vim.uv.now) idle-since) 3000)
                                                               (= :idle (. (or (core.live_job workspace) {}) :activity)))
                                                          (do
                                                            (set continues (+ continues 1))
                                                            (set idle-since nil)
                                                            (if (= 0 (length missing))
                                                                (core.paste workspace
                                                                            (.. "Verification failed:\n```\n"
                                                                                (tostring (or report.verify_msg ""))
                                                                                "\n```\nFix the first error cleanly with write/edit, then run `LC_ALL=C make check && make test`.")
                                                                            true)
                                                                (pcall core.continue workspace))
                                                            false)
                                                          (>= (- (vim.uv.now) idle-since) 5000)))
                                                    (do (set idle-since nil) false)))))
                                        2000)
                              done-ok)]
                (set report.status_snapshot (read-json status-file))
                (set report.total_edits (or (?. report :last_edit :seq) report.total_edits))
                (set report.elapsed_s (/ (math.floor (/ (- (vim.uv.hrtime) t0) 100000000)) 10))
                (when (and job (vim.api.nvim_buf_is_valid job.buf))
                  (let [lines (vim.api.nvim_buf_get_lines job.buf 0 -1 false)
                        non-empty (vim.tbl_filter #(not= "" (vim.trim $)) lines)]
                    (set report.term_tail (vim.list_slice non-empty (math.max 1 (- (length non-empty) 12))))))
                (when (and step-ok (= idx (length steps)) cfg.live_checks)
                  (set report.stage :live_checks)
                  (verify-live-checks workspace report.state_path cfg.live_checks report.total_edits))
                (core.task #(core.stop workspace))
                (vim.wait 5000 #(let [j (. core.jobs workspace.id)] (or (= nil j) (= true j.exited))) 50)
                (let [raw-msg (tostring (or report.verify_msg "timed out"))
                      msg-lines (vim.split raw-msg "\r?\n")
                      short-msg (table.concat (vim.list_slice msg-lines 1 (math.min 12 (length msg-lines))) "\n")]
                  (assert step-ok (.. "Step " idx "/" (length steps) " did not pass (" report.elapsed_s "s): " short-msg)))
                (when (< idx (length steps))
                  (land-step workspace idx))))
            (set report.stage :verified)
            (set report.ok true))))]
  (when (not ok)
    (set report.error (tostring err))))

(write-report report)
(vim.cmd :qa!)
