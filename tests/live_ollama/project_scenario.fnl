;; Headless Neovim driver for a single from-scratch project in the on-demand Ollama suite.
;; Invoked by tests/live_ollama/projects_run.fnl with TASKBAY_PROJECT_SPEC pointing to a JSON spec.
(local cfg (vim.json.decode (. (vim.fn.readfile vim.env.TASKBAY_PROJECT_SPEC) 1)))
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
                        (let [need (* w h 3)]
                          (when (< (- (length raw) pos -1) need)
                            (lua "return nil, 'Truncated P6 PPM data'"))
                          (for [i 0 (- (* w h) 1)]
                            (let [o (+ pos (* i 3))]
                              (table.insert pixels (raw:sub o (+ o 2)))))))
                      (for [_ 1 (* w h)]
                        (let [r (tonumber (next-tok))
                              g (tonumber (next-tok))
                              b (tonumber (next-tok))]
                          (when (or (not r) (not g) (not b))
                            (lua "return nil, 'Truncated P3 PPM data'"))
                          (table.insert pixels (string.char (% r 256) (% g 256) (% b 256))))))
                  {: w : h : pixels})))))))

(fn verify-visual [vdir vis]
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
                    (let [total (* p1.w p1.h)
                          bg (. p1.pixels 1)]
                      (var (fg1 fg2 diff) (values 0 0 0))
                      (for [i 1 total]
                        (let [a (. p1.pixels i)
                              b (. p2.pixels i)]
                          (when (not= a bg) (set fg1 (+ fg1 1)))
                          (when (not= b bg) (set fg2 (+ fg2 1)))
                          (when (not= a b) (set diff (+ diff 1)))))
                      (let [stats {:w p1.w :h p1.h :fg1 fg1 :fg2 fg2 :diff diff}]
                        (if (< fg1 50) (values false (.. "Frame 1 blank (fg=" fg1 ")") stats)
                            (< fg2 50) (values false (.. "Frame 2 blank (fg=" fg2 ")") stats)
                            (> fg1 (* total 0.95)) (values false "Frame 1 almost solid" stats)
                            (< diff 20) (values false (.. "No motion between frames (diff=" diff ")") stats)
                            (values true "OK" stats)))))))))))

(fn missing-files [dir files]
  (icollect [_ rel (ipairs files)]
    (when (not (vim.uv.fs_stat (.. dir "/" rel))) rel)))

(fn verify-project [src-cwd]
  (let [vdir (vim.fn.tempname)]
    (vim.fn.mkdir vdir :p)
    (let [cp (: (vim.system [:cp :-a (.. src-cwd "/.") vdir] {:text true}) :wait 10000)]
      (if (not= 0 cp.code)
          (do (vim.fn.delete vdir :rf) (values false "Failed to snapshot worktree"))
          (let [(ok msg stats)
                (let [res (: (vim.system [:env :LC_ALL=C :sh :-c cfg.verify_cmd] {:cwd vdir :text true}) :wait 60000)]
                  (if (not= 0 res.code)
                      (values false (.. "verify failed:\n" (or res.stderr "") "\n" (or res.stdout "")))
                      (if cfg.visual
                          (verify-visual vdir cfg.visual)
                          (values true "OK"))))]
            (vim.fn.delete vdir :rf)
            (values ok msg stats))))))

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

            (core.open workspace)
            (core.show workspace)
            (live.refresh_winbar workspace)

            (let [job (. core.jobs workspace.id)
                  status-file (.. report.state_path "/" job.run :.json)
                  final-ok (do
                             (var idle-since nil)
                             (var done-ok false)
                             (vim.wait (* cfg.timeout_s 1000)
                                       (fn []
                                         (let [st (read-json status-file)
                                               missing (missing-files workspace.path cfg.required_files)]
                                           (when (and st st.last_edit (< 0 (or st.last_edit.seq 0)))
                                             (set report.last_edit st.last_edit))
                                           (if (= 0 (length missing))
                                               (let [(vok vmsg vstats) (verify-project workspace.path)]
                                                 (set report.verify_msg vmsg)
                                                 (set report.visual_stats vstats)
                                                 (when vok (set done-ok true)))
                                               (set report.verify_msg
                                                    (.. "missing required files: " (table.concat missing ", "))))
                                           (if done-ok
                                               true
                                               (if (and st (= :idle st.activity)
                                                        (or (= :completed st.outcome) (= :error st.outcome)
                                                            (= :aborted st.outcome)))
                                                   (do
                                                     (when (not idle-since) (set idle-since (vim.uv.now)))
                                                     (>= (- (vim.uv.now) idle-since) 4000))
                                                   (do
                                                     (set idle-since nil)
                                                     false)))))
                                       2000)
                             done-ok)]
              (set report.status_snapshot (read-json status-file))
              (set report.elapsed_s (/ (math.floor (/ (- (vim.uv.hrtime) t0) 100000000)) 10))
              (when (and job (vim.api.nvim_buf_is_valid job.buf))
                (let [lines (vim.api.nvim_buf_get_lines job.buf 0 -1 false)
                      non-empty (vim.tbl_filter #(not= "" (vim.trim $)) lines)]
                  (set report.term_tail (vim.list_slice non-empty (math.max 1 (- (length non-empty) 12))))))
              (let [raw-msg (tostring (or report.verify_msg "timed out"))
                    msg-lines (vim.split raw-msg "\r?\n")
                    short-msg (table.concat (vim.list_slice msg-lines 1 (math.min 12 (length msg-lines))) "\n")]
                (assert final-ok (.. "Project did not pass (" report.elapsed_s "s): " short-msg)))
              (set report.stage :verified)
              (core.task #(core.stop workspace))
              (vim.wait 5000 #(let [j (. core.jobs workspace.id)] (or (= nil j) (= true j.exited))) 50)
              (set report.ok true)))))]
  (when (not ok)
    (set report.error (tostring err))))

(write-report report)
(vim.cmd :qa!)
