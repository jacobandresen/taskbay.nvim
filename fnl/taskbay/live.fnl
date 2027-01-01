;; :TaskbayLive: live sync between a running agent and Neovim.
;; Follows each file edit in the code window with a brief diff flash, runs LSP + Treesitter
;; (and optional live.check_cmd) checks after each edit, stops and informs the agent on errors,
;; and provides F7 / winbar buttons to pause for manual edits and resume.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local uv vim.uv)

(local ns (vim.api.nvim_create_namespace :taskbay_live))
(local states {})
(local severities [:ERROR :WARN :INFO :HINT])

(fn live-settings [] (. (core.settings) :live))

(fn effective-check-cmd []
  (let [settings (core.settings)]
    (or settings.live.check_cmd settings.finish_check)))

(fn state-of [workspace]
  (when (not (. states workspace.id))
    (tset states workspace.id
          {:enabled (. (live-settings) :enabled) :paused false :last_seq 0 :error_repeats 0}))
  (. states workspace.id))

(fn state-dir [workspace]
  (.. (. (core.settings) :state_dir) "/" workspace.id))

(fn safe-statusline [text]
  (pick-values 1 (: (core.clean text) :gsub "%%" "%%%%")))

;; Write live.json so the agent driver can pace edits and hold cleanly while paused.
(fn M.sync_control [workspace]
  (let [state (state-of workspace)
        cfg (live-settings)
        payload {:enabled state.enabled
                 :paused state.paused
                 :delay_ms cfg.delay_ms
                 :check_wait_ms (if (effective-check-cmd) 15000 0)}]
    (pcall core.write (.. (state-dir workspace) :/live.json) (vim.json.encode payload))))

;; Write live-check.json so the agent driver learns whether the latest edit compiled cleanly.
(fn M.write_check [workspace seq ok ?errors]
  (let [payload {: seq : ok :errors ?errors}]
    (pcall core.write (.. (state-dir workspace) :/live-check.json) (vim.json.encode payload))))

(fn M.active [workspace]
  (. (state-of workspace) :enabled))

(fn M.paused [workspace]
  (= true (?. states workspace.id :paused)))

;; Winbar for a task agent terminal, with clickable Live and Pause/Resume buttons.
(fn M.winbar [workspace]
  (let [state (state-of workspace)
        label (safe-statusline (.. (. (core.agent) :title) " " (core.ref workspace true)))
        live-hl (if state.enabled :DiagnosticOk :Comment)
        live-btn (if state.enabled "● Live" "○ Live")
        badge (if (not state.enabled) ""
                  (= true state.last_check) " %#DiagnosticOk#✓"
                  (= false state.last_check) " %#DiagnosticError#✗"
                  "")
        pause-hl (if state.paused :DiagnosticWarn :Special)
        pause-btn (if state.paused "[▶ Resume]" "[⏸ Pause]")]
    (.. " " label "  ·  %#" live-hl "#%@v:lua.require'taskbay.live'.toggle_click@" live-btn "%X"
        badge "%#WinBar#  %#" pause-hl "#%@v:lua.require'taskbay.live'.pause_click@" pause-btn "%X ")))

(fn M.refresh_winbar [workspace]
  (let [job (. core.jobs workspace.id)]
    (when (and job (vim.api.nvim_buf_is_valid job.buf))
      (let [bar (M.winbar workspace)]
        (each [_ win (ipairs (vim.fn.win_findbuf job.buf))]
          (tset (. vim.wo win) :winbar bar))))))

(fn M.toggle_click [_ _ button _]
  (when (and (= :l button) (core.current)) (M.toggle (core.current)))
  nil)

(fn M.pause_click [_ _ button _]
  (when (and (= :l button) (core.current)) (M.pause_toggle (core.current)))
  nil)

(fn stop-timer [state]
  (when (and state.timer (not (state.timer:is_closing)))
    (state.timer:stop)
    (state.timer:close))
  (set state.timer nil))

;; Reset per-run sequence and stale check state when a new agent run starts.
(fn M.reset_run [workspace]
  (let [state (state-of workspace)]
    (stop-timer state)
    (set state.last_seq 0)
    (set state.last_check nil)
    (set state.last_error_hash nil)
    (set state.error_repeats 0)
    (uv.fs_unlink (.. (state-dir workspace) :/live-check.json))
    (M.sync_control workspace)))

(fn M.cleanup [workspace]
  (let [state (. states workspace.id)]
    (when state (stop-timer state))
    (tset states workspace.id nil)))

;; Changed 1-indexed line numbers between before and after (capped so huge files stay fast).
(fn changed-lines [before after]
  (let [rows []]
    (for [i 1 (length after)]
      (when (not= (. before i) (. after i))
        (table.insert rows i)))
    rows))

(fn flash-changes [buf rows]
  (when (and (vim.api.nvim_buf_is_valid buf) (< 0 (length rows)))
    (vim.api.nvim_buf_clear_namespace buf ns 0 -1)
    (each [_ row (ipairs rows)]
      (pcall vim.api.nvim_buf_set_extmark buf ns (- row 1) 0 {:line_hl_group :DiffAdd}))
    (vim.defer_fn #(when (vim.api.nvim_buf_is_valid buf)
                     (vim.api.nvim_buf_clear_namespace buf ns 0 -1))
                  1500)))

(local skip-dirs {:.git true :.build true :.tasks true :lua true :node_modules true
                  :target true :bin true :obj true :dist true})

(fn test-file? [rel]
  (let [base (vim.fs.basename rel)]
    (or (vim.startswith rel :tests/) (vim.startswith rel :test/)
        (vim.startswith rel :Tests/) (vim.startswith rel :__tests__/)
        (not= nil (rel:find "/__tests__/" 1 true))
        (not= nil (base:match "^test_")) (not= nil (base:match "_test%."))
        (not= nil (base:match "%.test%.")) (not= nil (base:match "%.spec%."))
        (not= nil (base:match "Tests?%.")))))

(fn ignored-impl? [rel]
  (or (test-file? rel) (not= nil (. skip-dirs (or (rel:match "^([^/]+)/") "")))))

(fn find-impl [root stem ext]
  (let [clean (-> stem (: :gsub "^test_" "") (: :gsub "_test$" "")
                  (: :gsub "%.test$" "") (: :gsub "%.spec$" "") (: :gsub "Tests?$" ""))
        prefix (.. root "/")]
    (or (accumulate [found nil _ path (ipairs (vim.fs.find (.. clean "." ext) {:path root :type :file :limit 10}))
                     &until found]
          (when (vim.startswith path prefix)
            (let [cand (path:sub (+ 1 (length prefix)))]
              (when (not (ignored-impl? cand)) cand))))
        (when (and (= :rs ext) (uv.fs_stat (.. root :/src/lib.rs))) :src/lib.rs))))

(fn test-names [stem ext]
  [(.. stem "." ext) (.. :test_ stem "." ext) (.. stem :_test. ext)
   (.. stem :.test. ext) (.. stem :.spec. ext) (.. stem :Tests. ext) (.. stem :Test. ext)])

(fn find-test [root rel dir stem ext]
  (let [ext (if (= :h ext) :c ext)
        names (test-names stem ext)
        dirs (if (= "." dir) [:tests :test :Tests]
                 [:tests :test :Tests dir (.. dir :/__tests__)])]
    (or (accumulate [found nil _ d (ipairs dirs) &until found]
          (accumulate [hit nil _ n (ipairs names) &until hit]
            (let [cand (.. d "/" n)]
              (when (and (not= cand rel) (test-file? cand) (uv.fs_stat (.. root "/" cand)))
                cand))))
        (when (= :src/lib.rs rel)
          (let [tdir (.. root :/tests)]
            (when (uv.fs_stat tdir)
              (accumulate [found nil name kind (vim.fs.dir tdir) &until found]
                (when (and (= :file kind) (vim.endswith name :.rs))
                  (.. :tests/ name)))))))))

;; Locate the companion test file for an implementation file, or vice versa, inside root.
(fn M.companion [root rel]
  (let [(stem ext) (: (vim.fs.basename rel) :match "^(.+)%.([^.]+)$")]
    (when (and stem ext)
      (if (test-file? rel)
          (find-impl root stem ext)
          (find-test root rel (vim.fs.dirname rel) stem ext)))))

;; Load/reload full into win without clobbering unsaved manual edits; flashes changed lines.
(fn show-in-window [win full path]
  (let [existing (core.find_buffer full)
        before (if (and (<= 0 existing) (vim.api.nvim_buf_is_loaded existing))
                   (vim.api.nvim_buf_get_lines existing 0 -1 false)
                   [])]
    (if (and (<= 0 existing) (vim.api.nvim_buf_is_loaded existing) (. vim.bo existing :modified))
        (do
          (core.warn (.. "Skipped live reload of " path " (unsaved manual edits)"))
          existing)
        (vim.api.nvim_win_call win
          (fn []
            (if (= existing (vim.api.nvim_win_get_buf win))
                (vim.cmd "silent edit!")
                (core.with_path :edit full))
            (let [buf (vim.api.nvim_win_get_buf win)
                  after (vim.api.nvim_buf_get_lines buf 0 -1 false)
                  rows (changed-lines before after)]
              (when (< 0 (length rows))
                (pcall vim.api.nvim_win_set_cursor win [(. rows 1) 0])
                (flash-changes buf rows))
              buf))))))

(fn find-test-window []
  (: (vim.iter (vim.api.nvim_tabpage_list_wins 0)) :find #(= true (. vim.w $ :taskbay_live_test))))

(fn find-impl-window []
  (let [test-win (find-test-window)]
    (or (: (vim.iter (vim.api.nvim_tabpage_list_wins 0)) :find
           #(and (not= $ test-win) (not (core.floating $))
                 (not (. vim.w $ :taskbay_agent))
                 (not (. vim.b (vim.api.nvim_win_get_buf $) :taskbay_agent))))
        (vim.api.nvim_get_current_win))))

;; Show implementation file, companion test file (in a split), and keep the pi agent visible.
(fn show-edit [workspace full path ?comp-full ?comp-path]
  (let [prev-win (vim.api.nvim_get_current_win)
        prev-mode (vim.fn.mode 1)
        job (core.live_job workspace)]
    (when (and job (= -1 (vim.fn.bufwinid job.buf)))
      (core.show workspace))
    (let [(impl-full impl-path test-full test-path)
          (if (and ?comp-full (test-file? path))
              (values ?comp-full ?comp-path full path)
              (values full path ?comp-full ?comp-path))
          impl-win (find-impl-window)
          impl-buf (show-in-window impl-win impl-full impl-path)]
      (when test-full
        (let [test-win (or (find-test-window)
                           (vim.api.nvim_win_call impl-win
                             (fn []
                               (vim.cmd "belowright split")
                               (let [w (vim.api.nvim_get_current_win)]
                                 (tset (. vim.w w) :taskbay_live_test true)
                                 w))))]
          (show-in-window test-win test-full test-path)))
      (when (vim.api.nvim_win_is_valid prev-win)
        (vim.api.nvim_set_current_win prev-win)
        (when (vim.startswith prev-mode :t) (vim.cmd.startinsert)))
      impl-buf)))

;; Reload a secondary file in an atomic multi-file edit so LSP sees all updated files together.
(fn reload-silent [full path]
  (let [existing (core.find_buffer full)]
    (if (and (<= 0 existing) (vim.api.nvim_buf_is_loaded existing))
        (if (. vim.bo existing :modified)
            (do
              (core.warn (.. "Skipped live reload of " path " (unsaved manual edits)"))
              existing)
            (do
              (vim.api.nvim_buf_call existing #(vim.cmd "silent edit!"))
              existing))
        (let [buf (vim.fn.bufadd full)]
          (vim.fn.bufload buf)
          buf))))
;; Collect LSP ERROR diagnostics on buf.
(fn lsp-errors [buf path]
  (vim.tbl_map (fn [d]
                 (: "%s:%d: [%s] %s" :format path (+ 1 d.lnum)
                    (or (. severities d.severity) :ERROR) (core.clean d.message)))
               (vim.diagnostic.get buf {:severity vim.diagnostic.severity.ERROR})))

;; Fallback Treesitter syntax error check when no LSP ERROR diagnostics are present.
(fn ts-errors [buf path]
  (let [(ok parser) (pcall vim.treesitter.get_parser buf)
        found []]
    (when (and ok parser)
      (let [trees (parser:parse)]
        (when (and trees (. trees 1))
          (let [root (: (. trees 1) :root)]
            (when (root:has_error)
              (fn walk [node]
                (when (< (length found) 5)
                  (if (or (= :ERROR (node:type)) (node:missing))
                      (let [(row) (node:start)]
                        (table.insert found (: "%s:%d: [SYNTAX] syntax error" :format path (+ 1 row))))
                      (each [child (node:iter_children)]
                        (when (child:has_error) (walk child))))))
              (walk root))))))
    found))

(fn M.collect_errors [buf path]
  (let [errs (lsp-errors buf path)]
    (if (< 0 (length errs)) errs (ts-errors buf path))))

(fn inform-when-idle [workspace state seq path text]
  (let [note (.. "Live sync found errors in " path
                 ":\n```\n" text
                 "\n```\nFix these errors immediately with write (for small files) or edit so the file compiles before making any other edits.")
        deadline (+ (uv.now) 60000)]
    (fn try-send []
      (let [job (core.live_job workspace)]
        (if (or (not job) (not= seq state.last_seq) state.paused (not state.enabled)) nil
            (and (= :idle job.activity) (not (core.prompting job)))
            (core.paste workspace note true)
            (< (uv.now) deadline) (vim.defer_fn try-send 100))))
    (try-send)))

(fn handle-errors [workspace state path seq errs]
  (let [text (table.concat errs "\n")
        hash (vim.fn.sha256 text)]
    (set state.last_check false)
    (M.write_check workspace seq false text)
    (if (= hash state.last_error_hash)
        (set state.error_repeats (+ (or state.error_repeats 0) 1))
        (do
          (set state.last_error_hash hash)
          (set state.error_repeats 0)))
    (if (<= 2 state.error_repeats)
        (do
          (set state.paused true)
          (M.sync_control workspace)
          (M.refresh_winbar workspace)
          (core.warn (.. "Live paused on repeated error in " path "; fix manually or resume ("
                         (core.key :pause) ")")))
        (do
          (M.refresh_winbar workspace)
          (core.warn (.. "Live error in " path "; sending diagnostics to agent"))
          (inform-when-idle workspace state seq path text)))))

(fn jump-to-first-error [entries errs]
  (let [line-num (accumulate [found nil line (: (or (. errs 1) "") :gmatch "[^\r\n]+") &until found]
                   (tonumber (or (line:match ":(%d+):") (line:match "%((%d+),%d+%):"))))]
    (when line-num
      (let [first (. entries 1)
            win (and first first.buf (vim.fn.bufwinid first.buf))]
        (when (and win (not= -1 win))
          (pcall vim.api.nvim_win_set_cursor win [line-num 0]))))))

(fn run-checks [workspace state entries seq]
  (core.task (fn []
               (let [errs []
                     names (table.concat (vim.tbl_map #$.path entries) ", ")
                     cmd (effective-check-cmd)]
                 (each [_ {: buf : path} (ipairs entries)]
                   (when (and buf (vim.api.nvim_buf_is_valid buf))
                     (vim.list_extend errs (M.collect_errors buf path))))
                 (when (and (= 0 (length errs)) cmd)
                   (let [res (core.run [:env :-u :MAKELEVEL :LC_ALL=C :sh :-c cmd] workspace.path true)]
                     (when (not= 0 res.code)
                       (let [parts (vim.tbl_filter #(not= "" $)
                                                   [(vim.trim (or res.stdout "")) (vim.trim (or res.stderr ""))])
                             lines (vim.tbl_filter #(not= "" (vim.trim $))
                                                   (vim.tbl_map core.clean
                                                                (vim.split (table.concat parts "\n") "\r?\n")))
                             head (vim.list_slice lines 1 (math.min 15 (length lines)))]
                         (table.insert errs (.. "Check failed:\n" (table.concat head "\n")))))))
                 (if (< 0 (length errs))
                     (do
                       (jump-to-first-error entries errs)
                       (handle-errors workspace state names seq errs))
                     (do
                       (set state.last_check true)
                       (set state.error_repeats 0)
                       (when state.last_error_hash
                         (set state.last_error_hash nil)
                         (core.info (.. "Live: errors fixed in " names)))
                       (M.refresh_winbar workspace)
                       (M.write_check workspace seq true)))))))

(fn schedule-check [workspace state entries seq]
  (stop-timer state)
  (let [debounce (. (live-settings) :check_debounce_ms)
        timer (assert (uv.new_timer))]
    (set state.timer timer)
    (timer:start debounce 0
                 (vim.schedule_wrap (fn []
                                      (stop-timer state)
                                      (when (and state.enabled (not state.paused) (= seq state.last_seq))
                                        (run-checks workspace state entries seq)))))))

;; Called by agent.accept_status when the agent reports a completed file edit/write/atomic_edit.
(fn M.on_edit [workspace path seq ?paths ?feature]
  (let [state (state-of workspace)
        raw (if (and (= :table (type ?paths)) (< 0 (length ?paths))) ?paths
                (= :string (type path)) [path]
                [])]
    (when (and (< 0 (length raw)) (= :number (type seq)) (< state.last_seq seq))
      (set state.last_seq seq)
      (when (and state.enabled (not state.paused))
        (let [prefix (.. workspace.path "/")
              valid (icollect [_ p (ipairs raw)]
                      (when (= :string (type p))
                        (let [full (if (vim.startswith p "/") p (.. prefix p))
                              (ok inside) (pcall core.inside full workspace.path)]
                          (when (and ok inside (uv.fs_stat full))
                            (let [rel (if (vim.startswith full prefix) (full:sub (+ 1 (length prefix))) p)]
                              {:path rel : full})))))]
          (when (< 0 (length valid))
            (when (and (= :string (type ?feature)) (not= "" (vim.trim ?feature)))
              (core.info (.. "Live: " (vim.trim ?feature) " ("
                             (table.concat (vim.tbl_map #$.path valid) ", ") ")")))
            (let [entries []
                  current? (= workspace (core.current))]
              ;; Reload secondary files first so LSP sees every file of an atomic edit at once.
              (for [i (length valid) 2 -1]
                (let [{: full : path} (. valid i)]
                  (table.insert entries 1 {: path :buf (reload-silent full path)})))
              (let [{: full : path} (. valid 1)
                    comp-rel (when current? (M.companion workspace.path path))
                    comp-full (when comp-rel (.. workspace.path "/" comp-rel))
                    buf (if current? (show-edit workspace full path comp-full comp-rel) (core.find_buffer full))]
                (table.insert entries 1 {: path :buf (when (<= 0 buf) buf)}))
              (schedule-check workspace state entries seq))))))))

(fn require-workspace [?workspace]
  (let [workspace (or ?workspace (core.current))]
    (if workspace workspace
        (do
          (core.warn (.. "Switch to a task tab first (Enter in " (core.key :panel) ")"))
          nil))))

(fn find-pair [root]
  (fn scan [dir rel-prefix depth]
    (when (<= depth 4)
      (var found nil)
      (each [name kind (vim.fs.dir dir) &until found]
        (let [rel (if (= "" rel-prefix) name (.. rel-prefix "/" name))]
          (if (and (= :directory kind) (not (. skip-dirs name)))
              (set found (scan (.. dir "/" name) rel (+ depth 1)))
              (and (= :file kind) (not (ignored-impl? rel)))
              (let [comp (M.companion root rel)]
                (when comp (set found [rel comp]))))))
      found))
  (scan root "" 0))

;; Ensure the 3-pane Live split (impl + companion test + pi) is populated when Live is active.
(fn M.ensure_layout [workspace]
  (when (and workspace (M.active workspace))
    (let [impl-win (find-impl-window)
          name (vim.api.nvim_buf_get_name (vim.api.nvim_win_get_buf impl-win))
          prefix (.. workspace.path "/")]
      (if (and (not= "" name) (vim.startswith name prefix)
               (not (vim.startswith (name:sub (+ 1 (length prefix))) :.tasks/)))
          (let [rel (name:sub (+ 1 (length prefix)))
                comp (M.companion workspace.path rel)]
            (when (and comp (not (find-test-window)))
              (show-edit workspace name rel (.. prefix comp) comp)))
          (case (find-pair workspace.path)
            [rel comp] (show-edit workspace (.. prefix rel) rel (.. prefix comp) comp))))))

;; Toggle Live sync on/off for the current task tab.
(fn M.toggle [?workspace]
  (let [workspace (require-workspace ?workspace)]
    (when workspace
      (let [state (state-of workspace)]
        (set state.enabled (not state.enabled))
        (when (not state.enabled)
          (set state.paused false)
          (set state.last_check nil)
          (stop-timer state))
        (M.sync_control workspace)
        (M.refresh_winbar workspace)
        (if state.enabled
            (do
              (when (and (= workspace (core.current)) (not (core.floating (vim.api.nvim_get_current_win))))
                (when (core.live_job workspace) (core.show workspace))
                (M.ensure_layout workspace))
              (core.info (.. "Live sync on for " (tasks.label workspace) " (" (core.key :pause) " pauses)")))
            (core.info (.. "Live sync off for " (tasks.label workspace))))))))

(fn unsaved-worktree-buffer? [workspace]
  (let [prefix (.. workspace.path "/")]
    (: (vim.iter (vim.api.nvim_list_bufs)) :any
       #(and (vim.api.nvim_buf_is_loaded $) (= "" (. vim.bo $ :buftype)) (. vim.bo $ :modified)
             (vim.startswith (vim.api.nvim_buf_get_name $) prefix)))))

;; Pause or resume the current task's agent for manual edits.
(fn M.pause_toggle [?workspace]
  (let [workspace (require-workspace ?workspace)]
    (when workspace
      (let [state (state-of workspace)]
        (if (not state.paused)
            (do
              (set state.paused true)
              (stop-timer state)
              (M.sync_control workspace)
              (M.refresh_winbar workspace)
              (vim.cmd.stopinsert)
              (vim.api.nvim_set_current_win (find-impl-window))
              (pcall vim.cmd "silent! checktime")
              (core.changed)
              (core.task (fn []
                           (let [res (core.run [:git :--no-pager :diff] workspace.path true)]
                             (set state.pause_diff res.stdout))))
              (core.info (.. "Paused " (tasks.label workspace) " for manual edits ("
                             (core.key :pause) " resumes)")))
            (unsaved-worktree-buffer? workspace)
            (core.warn "Save unsaved manual edits (:write) before resuming")
            (do
              (set state.paused false)
              (set state.last_error_hash nil)
              (set state.error_repeats 0)
              (M.sync_control workspace)
              (M.refresh_winbar workspace)
              (core.changed)
              (let [before state.pause_diff]
                (set state.pause_diff nil)
                (when before
                  (core.task (fn []
                               (let [res (core.run [:git :--no-pager :diff] workspace.path true)]
                                 (when (and (not= before res.stdout) (core.live_job workspace)
                                            (not (core.prompting (core.live_job workspace))))
                                   (core.paste workspace
                                               "I made manual edits in this worktree while paused. Inspect git diff and continue from there."
                                               true)))))))
              (core.info (.. "Resumed " (tasks.label workspace)))))))))

M
