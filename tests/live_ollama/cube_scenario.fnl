;; Headless Neovim driver for the on-demand C + SDL2 spinning 3D cube TaskbayLive test.
;; Invoked by tests/live_ollama/cube_demo.fnl with TASKBAY_CUBE_SPEC pointing to a JSON spec.
(local cfg (vim.json.decode (. (vim.fn.readfile vim.env.TASKBAY_CUBE_SPEC) 1)))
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
                       :check_cmd "if [ -f Makefile ] && [ -f main.c ]; then make; fi"}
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

;; Parse a P6 (binary) or P3 (ASCII) PPM file and return {:w :h :pixels [rgb-string ...]} or nil, err.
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
                        ;; Exactly one whitespace byte separates maxv from binary RGB bytes.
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

;; Analyze two rendered frames to verify non-blank cube geometry AND real rotation between frames.
(fn verify-visual [f1-path f2-path]
  (let [(p1 e1) (read-ppm f1-path)]
    (if (not p1)
        (values false e1)
        (let [(p2 e2) (read-ppm f2-path)]
          (if (not p2)
              (values false e2)
              (if (or (not= p1.w p2.w) (not= p1.h p2.h))
                  (values false "Frame dimensions changed between frame 1 and frame 20")
                  (let [total (* p1.w p1.h)
                        bg (. p1.pixels 1)]
                    (var (fg1 fg2 diff) (values 0 0 0))
                    (for [i 1 total]
                      (let [a (. p1.pixels i)
                            b (. p2.pixels i)]
                        (when (not= a bg) (set fg1 (+ fg1 1)))
                        (when (not= b bg) (set fg2 (+ fg2 1)))
                        (when (not= a b) (set diff (+ diff 1)))))
                    (let [stats {:w p1.w :h p1.h :total total :fg1 fg1 :fg2 fg2 :diff diff}]
                      (if (< fg1 50)
                          (values false (.. "Frame 1 looks blank (fg=" fg1 ")") stats)
                          (< fg2 50)
                          (values false (.. "Frame 20 looks blank (fg=" fg2 ")") stats)
                          (> fg1 (* total 0.95))
                          (values false (.. "Frame 1 is almost solid color (fg=" fg1 "/" total ")") stats)
                          (< diff 50)
                          (values false (.. "Cube is not spinning (only " diff " pixels changed)") stats)
                          (values true "OK" stats))))))))))

(fn verify-cube [src-cwd]
  (let [vdir (vim.fn.tempname)]
    (vim.fn.mkdir vdir :p)
    (let [cp (: (vim.system [:cp (.. src-cwd :/Makefile) (.. src-cwd :/main.c) vdir] {:text true}) :wait 5000)]
      (if (not= 0 cp.code)
          (do (vim.fn.delete vdir :rf) (values false "Failed to snapshot Makefile and main.c"))
          (let [(ok msg stats)
                (let [build (: (vim.system [:env :LC_ALL=C :sh :-c "make clean && make"] {:cwd vdir :text true}) :wait 30000)]
                  (if (not= 0 build.code)
                      (values false (.. "make failed:\n" (or build.stderr "") "\n" (or build.stdout "")))
                      (if (not (vim.uv.fs_stat (.. vdir :/cube)))
                          (values false "make succeeded but ./cube binary was not produced")
                          (let [ldd (: (vim.system [:ldd :./cube] {:cwd vdir :text true}) :wait 10000)]
                            (if (or (not= 0 ldd.code) (not (: (or ldd.stdout "") :find :SDL2 1 true)))
                                (values false (.. "./cube is not linked against libSDL2:\n" (or ldd.stdout "") (or ldd.stderr "")))
                                (let [r1 (: (vim.system [:./cube :--frames :1 :--dump-ppm :frame1.ppm]
                                                        {:cwd vdir :text true :env {:SDL_VIDEODRIVER :dummy}}) :wait 5000)
                                      r2 (: (vim.system [:./cube :--frames :20 :--dump-ppm :frame20.ppm]
                                                        {:cwd vdir :text true :env {:SDL_VIDEODRIVER :dummy}}) :wait 5000)]
                                  (if (or (not= 0 r1.code) (not= 0 r2.code))
                                      (values false (.. "Headless ./cube failed (rc1=" r1.code " rc2=" r2.code "): "
                                                        (or r1.stderr "") " " (or r2.stderr "")))
                                      (verify-visual (.. vdir :/frame1.ppm) (.. vdir :/frame20.ppm)))))))))]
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
                  live-check (.. report.state_path :/live-check.json)
                  passed (do
                           (var idle-since nil)
                           (var done-ok false)
                           (vim.wait (* cfg.timeout_s 1000)
                                     (fn []
                                       (let [st (read-json status-file)]
                                         (when (and st st.last_edit (< 0 (or st.last_edit.seq 0)))
                                           (set report.last_edit st.last_edit))
                                         (when (and (vim.uv.fs_stat (.. workspace.path :/Makefile))
                                                    (vim.uv.fs_stat (.. workspace.path :/main.c)))
                                           (let [(vok vmsg vstats) (verify-cube workspace.path)]
                                             (set report.verify_msg vmsg)
                                             (set report.visual_stats vstats)
                                             (when vok (set done-ok true))))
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
              (set report.live_check (read-json live-check))
              (set report.elapsed_s (/ (math.floor (/ (- (vim.uv.hrtime) t0) 100000000)) 10))
              (when (and job (vim.api.nvim_buf_is_valid job.buf))
                (let [lines (vim.api.nvim_buf_get_lines job.buf 0 -1 false)
                      non-empty (vim.tbl_filter #(not= "" (vim.trim $)) lines)]
                  (set report.term_tail (vim.list_slice non-empty (math.max 1 (- (length non-empty) 15))))))
              (when (vim.uv.fs_stat (.. workspace.path :/Makefile))
                (set report.makefile (table.concat (vim.fn.readfile (.. workspace.path :/Makefile)) "\n")))
              (when (and (not passed) (vim.uv.fs_stat (.. workspace.path :/main.c)))
                (set report.main_c (table.concat (vim.fn.readfile (.. workspace.path :/main.c)) "\n")))
              (assert passed (.. "Spinning cube demo did not pass within " cfg.timeout_s "s: "
                                 (tostring report.verify_msg)))
              (set report.stage :visual_ok)

              ;; Stop the agent cleanly.
              (core.task #(core.stop workspace))
              (vim.wait 5000 #(let [j (. core.jobs workspace.id)] (or (= nil j) (= true j.exited))) 50)
              (set report.ok true)))))]
  (when (not ok)
    (set report.error (tostring err))))

(write-report report)
(vim.cmd :qa!)
