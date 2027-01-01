;; The task panel, the tabline, and the keys and commands that act on tasks.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local remote (require :taskbay.remote))
(local review (require :taskbay.review))
(local picker (require :taskbay.picker))
(local plan (require :taskbay.plan))
(local live (require :taskbay.live))
(local editor (require :taskbay.editor))
(local terminal (require :taskbay.terminal))
(var dashboard nil)
(var dashboard-rows {})

;; text as a statusline shows it literally.
(fn safe [text]
  (pick-values 1 (: (core.clean text) :gsub "%%" "%%%%")))

;; Nerd Font glyphs for agent states; the plain text always follows.
(local glyphs {:starting ""
               :working ""
               :finishing ""
               :deleting ""
               :waiting ""
               :paused ""
               :unknown ""
               :idle ""
               "no changes" ""
               :stopping ""
               :stopped ""
               :exited ""
               :finished ""
               :error ""
               :missing ""
               :new ""
               :prepared ""
               :external ""
               "in review" ""
               "pr closed" ""})

(fn icon [status] (or (. glyphs status) glyphs.unknown))

;; The main tab names its checkout and branch.
(fn main-label [tab]
  (when (= tab (core.main_tab))
    (let [home (core.home (vim.fs.root (vim.fn.getcwd -1 (vim.api.nvim_tabpage_get_number tab)) :.git))
          branch (and home (core.branch home))]
      (when branch (.. " " (vim.fs.basename home) " " branch)))))

(fn workspace-status [workspace]
  (if (live.paused workspace) :paused (core.status workspace)))

(fn task-label [workspace current budget]
  (let [status (workspace-status workspace)
        title (vim.trim (core.clean workspace.title))]
    (.. (icon status) " " (core.ref workspace true) " "
        (if (= "" title) (.. :task- workspace.number) (picker.clip title budget))
        (if current (.. "  " status) ""))))

(fn file-label [index tab]
  (let [buf (vim.api.nvim_win_get_buf (vim.api.nvim_tabpage_get_win tab))
        name (vim.fn.fnamemodify (vim.api.nvim_buf_get_name buf) ":t")]
    (.. "Tab " index ": " (if (= "" name) "[No Name]" name))))

(fn tab-text [index tab current budget]
  (let [workspace (core.current tab)
        label (if workspace (task-label workspace current budget) (main-label tab))
        group (if current :TabLineSel
                  (and workspace (= :error (core.status workspace))) :TaskbayTabError
                  (and workspace (or (= :waiting (core.status workspace)) (live.paused workspace)))
                  :TaskbayTabWaiting
                  label :TabLine
                  :TaskbayTabOther)
        mark (if label (.. "%#TaskbayTabMark#▎%#" group "#") "")
        select (if workspace "%%%d@v:lua.require'taskbay.ui'.tab_click@" "%%%dT")]
    (: "%%#%s#%s%s %s %s" :format group mark (select:format index)
       (safe (or label (file-label index tab))) (if workspace "%X" "%T"))))

;; Taskbay's tabs (the main tab and task tabs) carry a mark; any other tab is dim and named by its file.
(fn M.tabline []
  (let [current (vim.api.nvim_get_current_tabpage)
        tabs (vim.api.nvim_list_tabpages)
        ;; Titles share the width; only the current tab spells out its status (the icon carries it).
        budget (math.max 12 (- (math.floor (/ vim.o.columns (length tabs))) 18))
        parts (icollect [index tab (ipairs tabs)]
                (.. (tab-text index tab (= tab current) budget)
                    ;; Too long, the line is cut from here on: tabs after the current one go first.
                    (if (= tab current) "%<" "")))]
    (.. (table.concat parts) "%#TabLineFill#%=")))

(fn M.tabs []
  (vim.api.nvim_set_hl 0 :TaskbayTabMark {:link :Special :default true})
  (vim.api.nvim_set_hl 0 :TaskbayTabWaiting {:link :DiagnosticWarn :default true})
  (vim.api.nvim_set_hl 0 :TaskbayTabError {:link :DiagnosticError :default true})
  (vim.api.nvim_set_hl 0 :TaskbayTabOther {:link :Comment :default true})
  (set vim.o.showtabline 2)
  (set vim.o.tabline "%!v:lua.require'taskbay.ui'.tabline()"))

(fn M.statusline []
  (case (core.current)
    workspace (let [job (. core.jobs workspace.id)
                    model (and job job.model)] ; left out until the agent reports it
                (safe (: " %s %s | %s%s" :format (. (core.agent) :title)
                         (tasks.label workspace) (workspace-status workspace)
                         (if model (.. " | " model) ""))))
    _ ""))

;; Jump to a task: its agent terminal while the agent runs, otherwise its code tab.
;; A worktree that no longer validates (branch switched, removed) still has its tab to go to.
(fn focus [workspace]
  (core.task (fn []
               (case (pcall core.validate workspace)
                 true (if (core.live_job workspace) (core.show workspace) (core.open workspace))
                 (_ problem) (do
                               (core.open workspace)
                               (core.warn (tostring problem)))))))

(fn M.tab_click [number _ button _]
  (let [tab (and (= :l button) (. (vim.api.nvim_list_tabpages) number))
        workspace (and tab (core.current tab))]
    (when workspace (focus workspace))
    nil))

;; The repository the panel shows, fixed when it opens: a task tab's own (also when its worktree is
;; gone), else the root's. Whichever tab is current later, its rows stay this repository's.
(var scope {})

(fn scope-here []
  (let [current (core.current)
        root (or (and current (core.checkout_of current)) (core.root))]
    (set scope {:common (if current current.common (core.common root)) : root})))

;; Workspaces of other repositories than the panel's are scoped out (none outside Git).
(fn ordered []
  (let [items (vim.tbl_filter #(or (not scope.common) (= scope.common $.common))
                              (vim.tbl_values core.workspaces))]
    (table.sort items #(if (= $1.repo $2.repo) (< $1.number $2.number) (< $1.repo $2.repo)))
    items))

;; Dashboard row color for each agent status; unknown statuses stay dim.
(local status-groups {:error :DiagnosticError
                      :missing :DiagnosticError
                      :waiting :DiagnosticWarn
                      :paused :DiagnosticWarn
                      "no changes" :DiagnosticWarn
                      :external :DiagnosticWarn
                      :working :DiagnosticInfo
                      :starting :DiagnosticInfo
                      :finishing :DiagnosticInfo
                      :deleting :DiagnosticInfo
                      :idle :DiagnosticOk
                      :new :DiagnosticHint
                      :ready :DiagnosticOk
                      :blocked :DiagnosticWarn
                      :prepared :DiagnosticHint
                      "in review" :DiagnosticInfo
                      "pr closed" :DiagnosticWarn
                      :finished :Comment})

;; Local tasks of the current repository that have no workspace yet ("new" rows).
(var pending {:items []})

(fn entry-id [entry]
  (if entry.pending (.. "new:" entry.pending.number) entry.id))

(fn entries []
  (let [rows (ordered)
        started (collect [_ workspace (ipairs rows)]
                  (when (= :local workspace.source) (values (tasks.identity workspace) true)))
        new (vim.tbl_filter #(not (. started (tasks.identity $))) pending.items)]
    (table.sort new #(let [(a b) (values (plan.rank $1) (plan.rank $2))]
                       (if (= a b) (< $1.number $2.number) (< a b))))
    (each [_ item (ipairs new)] (table.insert rows {:pending item :repo pending.repo}))
    rows))

(var reported-problems nil)

;; Best effort: the panel must open even outside Git or with an unreadable .tasks directory.
;; Malformed task files are skipped and reported, once for each new set of problems.
(fn load-pending []
  (let [(ok result) (pcall (fn []
                             (let [repo (core.repository (or scope.root (core.root)) :local)
                                   (items problems) (tasks.list repo nil math.huge)] ; the panel pages
                               {: repo : items : problems})))
        found (if ok result {:items []})]
    (when (and found.problems (not= found.problems reported-problems)) (core.warn found.problems))
    (set reported-problems found.problems)
    found))

;; The unfinished tasks that a row's task waits for.
(fn blockers [entry] (plan.blockers (or entry.pending entry) pending.items))

;; A task that has not run yet may be blocked, also when its worktree is prepared.
(fn status-of [entry]
  (let [status (if (not entry.pending) (if (live.paused entry) :paused (core.status entry))
                   (< 0 (length (plan.prerequisites entry.pending pending.items))) :ready
                   :new)]
    (if (and (vim.tbl_contains [:new :ready :prepared] status) (< 0 (length (blockers entry)))) :blocked
        status)))

;; When entry has a single unfinished blocker whose PR is open, return that blocker's workspace.
(fn stackable-blocker [entry]
  (when entry.pending
    (let [blocked-by (blockers entry)]
      (when (= 1 (length blocked-by))
        (let [[ws] (core.workspaces_of (. blocked-by 1))]
          (when (and ws ws.branch (= "in review" (core.status ws))) ws))))))

;; Warns when entry is blocked (or offers to stack on an in-review blocker's branch); act runs otherwise.
(fn unless-blocked [entry act]
  (if (and entry (= :blocked (status-of entry)))
      (case (stackable-blocker entry)
        ws (core.task (fn []
                        (let [action (.. "Stack on " ws.branch)
                              prompt (.. (tasks.label entry.pending) " is blocked by "
                                         (tasks.label ws) " (in review).\n\nBranch from "
                                         ws.branch " instead of HEAD?")]
                          (when (= action (core.choose [:Cancel action] prompt))
                            (when (and dashboard (vim.api.nvim_buf_is_valid dashboard))
                              (each [_ win (ipairs (vim.fn.win_findbuf dashboard))]
                                (vim.api.nvim_win_close win false)))
                            (M.launch entry.repo entry.pending ws.branch)))))
        _ (core.warn (.. (tasks.label (or entry.pending entry)) " is blocked by " (plan.numbers (blockers entry))
                         "; finish that first or remove the reference in the plan (P)")))
      (act)))

(fn start-pending [entry] (M.launch entry.repo entry.pending))

;; Dashboard paging, filter and marks: the panel shows one page of matching rows at a time.
(var page 1)
(var page-count 1)
(var visible-rows [])
(var paged false)
(var panel-filter nil)
(var before-filter-id nil)
(var hide-finished false)
(var marked {})

;; When set, the next draw focuses this entry ("new:<number>" for a task that
;; was just written); kept until a draw could actually land on the row.
(var reveal-id nil)

(local static-row-keys {:finished "Enter open  d diff  X delete"
                        :external "Enter open  d diff  (running elsewhere)"
                        :missing "X delete  (worktree missing)"
                        :prepared "Enter open  p start  d diff  X delete"})

;; The footer names only what the row under the cursor can do.
(fn row-keys [entry]
  (if (not entry) ""
      (= :blocked (status-of entry))
      (.. "Blocked by " (plan.numbers (blockers entry)) (if entry.pending "" "  Enter open")
          "  v edit  f fields  X delete")
      entry.pending "Enter start  v edit  f fields  X delete"
      (live.paused entry) "Enter open  p resume  x stop  d diff  m finish  X delete"
      (or (. static-row-keys (core.status entry))
          (case (core.live_job entry)
            job (.. "Enter agent  " (if (= :idle job.activity) "c continue  " "")
                    "x stop  d diff  m finish  X delete")
            _ "Enter open  p resume  R restart  d diff  m finish  X delete"))))

(fn cursor-row [win] (. (vim.api.nvim_win_get_cursor win) 1))

(fn footer-text [keys width]
  (let [general (if (. (core.settings) :remote_enabled) "n new  I import  S sync  ? help"
                    "n new  ? help")
        footer (fn [keys general] (.. " " keys (if (= "" keys) "" "  ·  ") general " "))
        fits? #(<= (vim.fn.strdisplaywidth $) width)
        ;; In a narrow panel X delete goes first, then the general keys (? lists them all).
        short (pick-values 1 (keys:gsub "  X delete" ""))]
    (if (fits? (footer keys general)) (footer keys general)
        (fits? (footer short general)) (footer short general)
        (footer short "? help"))))

(fn set-footer []
  (each [_ win (ipairs (vim.fn.win_findbuf dashboard))]
    (let [mark-count (vim.tbl_count marked)
          keys (if (< 0 mark-count)
                   (: "%d marked: p start  x stop  c continue  X delete  Esc clear" :format mark-count)
                   (row-keys (. dashboard-rows (cursor-row win))))
          footer (footer-text keys (- (vim.api.nvim_win_get_width win) 2))]
      (vim.api.nvim_win_set_config win {: footer :footer_pos :center}))))

(fn help-lines []
  (let [tracker (. (core.remote) :title)
        key core.key]
    ["# Tasks"
     ""
     "Enter / 1-9   go to task (starts new)    p / x   start / stop"
     "c / R         continue / restart         m       finish (commit + merge)"
     "d / t / L     diff / check / live        v / f   task text / fields"
     "X / C         delete / prune finished    n  new task  ·  o  open URL"
     "P / / / w     plan / filter / waiting    Tab  mark  ·  H  hide done"
     "K / r / [ ]   stop all / refresh / page  q / ?  close / help"
     ""
     "## Global"
     (.. (key :agent) " / " (key :toggle) "  agent  ·  " (key :new) "  new  ·  " (key :diff) "  diff")
     (.. (key :task) "  task  ·  " (key :revise) "  revise (in task)  ·  " (key :stop) "  stop")
     (.. (key :send) "  send file/sel  ·  " (key :diagnostics) "  diagnostics")
     (.. (key :live) "  live  ·  " (key :pause) "  pause  ·  " (key :quit) "  quit")
     ""
     "\"finished\" means merged into your checkout."
     (if (. (core.settings) :remote_enabled)
         (.. tracker ": e export, I import, S sync.")
         (.. tracker " is off; " (key :remote) " enables e / I / S."))]))

;; Columns: index, status (padded by display width: glyphs are wider in bytes), files; then the task.
(fn columns [index status files]
  (let [padding (math.max 1 (- 14 (vim.fn.strdisplaywidth status)))]
    (values (: "%2s  " :format index) (.. status (string.rep " " padding)) (: "%5s   " :format files))))

(local check-badges {:passing " ✓" :failing " ✗" :pending " …"})

;; What a row says about its tracker: a task copied from an issue names it, and says when the
;; issue is closed; a task with a pull request names that (and its CI check state when known).
(fn tracker-link [entry]
  (let [meta (or (and entry.pending entry.pending.meta) {})
        issue (when (= :string (type meta.origin)) (meta.origin:match "#(%d+)$"))
        glyph (case (pcall core.remote) (where (true driver) driver.glyph) driver.glyph _ "")
        closed (= :closed (: (tostring meta.state) :lower))]
    (.. (if issue (.. "  " glyph " #" issue (if closed " closed" "")) "")
        (if entry.pr (.. "  PR #" entry.pr.number (or (. check-badges entry.pr.checks) "")) ""))))

(fn task-meta [entry]
  (if entry.pending entry.pending.meta
      (= :local entry.source)
      (let [item (: (vim.iter pending.items) :find #(= entry.number $.number))]
        (or (and item item.meta) {}))
      {}))

(fn matches-filter? [entry query]
  (let [item (or entry.pending entry)
        {: labels : milestone} (editor.editable (task-meta entry))
        haystack (: (table.concat [(.. "#" item.number) (core.clean item.title) (status-of entry)
                                   (if milestone (.. "+" milestone) "") (table.concat labels " ")] " ")
                    :lower)]
    (not= nil (haystack:find (query:lower) 1 true))))

;; A row, as picker.write_rows takes it.
(fn entry-row [index entry width]
  (let [new entry.pending
        status (status-of entry)
        done (if new new.actions.done entry.actions_done)
        total (or (if new new.actions.total entry.actions_total) 0)
        progress (if (< 0 total) (: "  %d/%d" :format done total) "")
        link (tracker-link entry)
        {: labels : milestone} (editor.editable (task-meta entry))
        priority (: (vim.iter [:P1 :P2 :P3]) :find #(vim.tbl_contains labels $))
        pri-text (if priority (.. " " priority) "")
        raw-mile (if (and milestone (not= "" milestone)) (.. "  +" milestone) "")
        live-text (if (and (not new) (not= :finished status) (live.active entry)) "  ● live" "")
        number (.. "#" (. (or new entry) :number))
        fixed (+ 28 (length number) (length pri-text) 1 (length progress)
                 (vim.fn.strdisplaywidth live-text) (vim.fn.strdisplaywidth link))
        ;; In narrow terminals drop the milestone before squeezing the title below 16 columns.
        mile-text (if (< (- width fixed (vim.fn.strdisplaywidth raw-mile)) 16) "" raw-mile)
        title-width (math.max 8 (- width fixed (vim.fn.strdisplaywidth mile-text)))
        title (picker.clip (core.clean (. (or new entry) :title)) title-width)
        files (if new "-"
                  (not= nil entry.files) (tostring entry.files)
                  entry.refreshing "..."
                  "?")
        (index status-text files-text) (columns (if (. marked (entry-id entry)) "●"
                                                    (<= index 9) index
                                                    "")
                                                (.. (icon status) " " status) files)]
    (if (= :finished status)
        [[(.. index status-text files-text number pri-text " " title mile-text progress link) :Comment]]
        [[index :Special]
         [status-text (or (. status-groups status) :Comment)]
         [files-text (if (= 0 (or (tonumber files) 0)) :Comment)]
         [number :Comment]
         [pri-text :DiagnosticWarn]
         [(.. " " title)]
         [mile-text :Directory]
         [progress (if (= done total) :DiagnosticOk :DiagnosticHint)]
         [live-text :DiagnosticOk]
         [link]])))

(fn finished? [entry]
  (and entry.finished (not (core.live_job entry))))

;; Turn to the page that shows rows (a list) around the entry current-id.
(fn turn-page [rows current-id]
  (let [size (math.max 1 (- vim.o.lines 10))] ; the float's border, header and last line
    (set page-count (math.max 1 (math.ceil (/ (length rows) size))))
    ;; The row under the cursor (or revealed) keeps its page in view, unless [ ] just turned the page.
    (when (not paged)
      (each [index entry (ipairs rows)]
        (when (= current-id (entry-id entry)) (set page (math.ceil (/ index size))))))
    (set paged false)
    (set page (math.min (math.max page 1) page-count))
    (set visible-rows (vim.list_slice rows (+ 1 (* (- page 1) size)) (* page size)))))

(fn header-row [count hidden]
  (let [waiting (length (vim.tbl_filter #(and (not $.exited) (= :waiting $.activity))
                                        (vim.tbl_values core.jobs)))
        rows (ordered)
        paused (length (vim.tbl_filter #(live.paused $) rows))
        errored (length (vim.tbl_filter #(= :error (core.status $)) rows))
        parts []]
    (when (< 0 waiting) (table.insert parts (: "%d waiting" :format waiting)))
    (when (< 0 paused) (table.insert parts (: "%d paused" :format paused)))
    (when (< 0 errored) (table.insert parts (: "%d %s" :format errored (if (= 1 errored) :error :errors))))
    (let [attention (if (and (= 1 (length parts)) (< 0 waiting)) (: "%d waiting for you (w)" :format waiting)
                        (< 0 (length parts)) (.. (table.concat parts ", ") " (w)")
                        "")
          hl (if (and (= 0 waiting) (= 0 paused) (< 0 errored)) :DiagnosticError :DiagnosticWarn)]
      [[(: "  %d of %d agents running  ·  " :format (core.live) (. (core.settings) :max_agents)) :Comment]
       [attention hl]
       [(: "%s%d %s%s%s%s" :format (if (not= "" attention) "  ·  " "") count (if (= 1 count) :task :tasks)
           (if (< 0 hidden) (: "  ·  %d finished hidden (H)" :format hidden) "")
           (if panel-filter (.. "  ·  filter: " panel-filter) "")
           (if (< 1 page-count) (: "  ·  page %d/%d  [ ]" :format page page-count) ""))
        :Comment]])))

(fn empty-line []
  (if panel-filter
      (.. "  No tasks match \"" panel-filter "\". Press / to change or Esc to clear.")
      (< 0 (vim.tbl_count core.workspaces))
      "  No tasks in this repository (other repositories have workspaces)."
      (.. "  No tasks yet. Press n to write one"
          (if (. (core.settings) :remote_enabled) ", or I to import an issue." "."))))

(fn draw-panel []
  (let [wins (vim.fn.win_findbuf dashboard)
        cursor-id (accumulate [id nil _ win (ipairs wins)]
                    (let [entry (. dashboard-rows (cursor-row win))]
                      (and entry (entry-id entry))))
        current-id (or reveal-id cursor-id)
        unfiltered (entries)
        hidden (if hide-finished (length (vim.tbl_filter finished? unfiltered)) 0)
        visible-pool (if hide-finished (vim.tbl_filter #(not (finished? $)) unfiltered) unfiltered)
        all (if panel-filter (vim.tbl_filter #(matches-filter? $ panel-filter) visible-pool) visible-pool)
        ;; Unfinished tasks first, each group in list order.
        sorted (vim.list_extend (vim.tbl_filter #(not (finished? $)) all)
                                (vim.tbl_filter finished? all))
        width (if (< 0 (length wins)) (vim.api.nvim_win_get_width (. wins 1)) 100)]
    (var selected nil)
    (var under-cursor nil)
    (turn-page sorted current-id)
    (set dashboard-rows {})
    (let [rows [(header-row (length all) hidden) [[""]]
                [[(.. (table.concat [(columns "" :STATUS :FILES)]) :TASK) :Comment]]]]
      (each [index entry (ipairs visible-rows)]
        (table.insert rows (entry-row index entry width))
        (let [id (entry-id entry)
              row (length rows)]
          (tset dashboard-rows row entry)
          (when (= id current-id) (set selected row))
          (when (= id cursor-id) (set under-cursor row))))
      ;; A reveal before its row loaded (panel closed at write time) survives until it can apply;
      ;; meanwhile the cursor stays on its row, so keys act on the task the user chose.
      (if selected (set reveal-id nil)
          (set selected under-cursor))
      (when (= 0 (length all)) (table.insert rows [[(empty-line)]]))
      (picker.write_rows dashboard rows)
      (each [_ win (ipairs wins)]
        (when (core.floating win)
          (vim.api.nvim_win_set_config win (picker.geometry 112 (math.max 6 (+ 1 (length rows))))))
        (vim.api.nvim_win_set_cursor win [(math.min (or selected 4) (length rows)) 0])))
    (set-footer)))

(fn draw []
  (when (and dashboard (vim.api.nvim_buf_is_valid dashboard)) (draw-panel)))

;; Re-read written tasks and redraw; tasks may have been written since the panel opened.
;; Reloads yield on Git: only the latest one applies, so a slow earlier reload (perhaps for
;; another repository) cannot overwrite newer rows.
(var reloads 0)

(fn reload []
  (set reloads (+ reloads 1))
  (let [generation reloads]
    (core.task (fn []
                 (let [result (load-pending)]
                   (when (= generation reloads)
                     (set pending result)
                     (draw)))))))

(fn panel-open? []
  (and dashboard (vim.api.nvim_buf_is_valid dashboard)
       (< 0 (length (vim.fn.win_findbuf dashboard)))))

;; Start a written task: its worktree branches from ref (default HEAD), and the agent starts when a slot is free.
(fn M.launch [repo issue ?ref]
  (let [ref (or ?ref :HEAD)]
    (core.task (fn []
                 (let [sha (core.base repo ref)]
                   (when (and (not sha) (= :HEAD ref) (core.unborn repo))
                     (error (.. "This repository has no commits yet. Each task runs in a Git worktree branched from a commit, "
                                "so commit your project first (for example: git add -A && git commit -m 'Initial commit'), "
                                "then start the task again.")
                            0))
                   (assert sha (.. ref " does not resolve to a commit"))
                   (let [workspace (core.prepare repo issue ref true sha)]
                     (core.open workspace)
                     ;; Another launch may take the last slot while this one waits on Git: then it
                     ;; stays prepared.
                     (let [(started problem) (if (< (core.live) (. (core.settings) :max_agents))
                                                 (pcall core.start workspace)
                                                 false)]
                       (when (not started)
                         (when (and problem
                                    (not (: (tostring problem) :find "Agent limit reached" 1 true)))
                           (error problem 0))
                         (core.info (.. "Prepared " (tasks.label workspace) "; start it with p in "
                                        (core.key :panel) " when a slot is free"))))
                     (core.changed)))))))

;; A written task becomes selectable in the workspace panel immediately: the
;; panel's pending rows are reloaded and redrawn, focused on the new task.
(fn M.task_created [target]
  (when (panel-open?) ; a panel opened later lands on its own row
    (set reveal-id (.. "new:" target.number))
    (reload)))

;; from-panel reopens the panel on the new task after :write.
(fn new-task [?title ?from-panel]
  (core.task (fn []
               (let [repo (core.repository (core.root) :local)]
                 (if ?title
                     (let [target (tasks.create repo ?title (tasks.template repo))]
                       (editor.open target)
                       (M.task_created target))
                     (editor.compose repo
                                     (if ?from-panel
                                         #(M.dashboard (.. "new:" $.number)))))))))

;; The editor/fields target for a "new" row: a written local task with no workspace yet.
(fn draft-target [entry]
  (tasks.local_target entry.repo entry.pending.number entry.pending.task_file))

(fn selected-entry []
  (. dashboard-rows (cursor-row 0)))

(fn delete-entry [entry]
  (core.task (fn []
               (let [new entry.pending
                     label (tasks.label (or new entry))
                     delete (if new "Delete local task file" "Delete task, worktree and session")
                     prompt (.. "Delete " label
                                (if new "?"
                                    "?\n\nThis removes its task file, worktree, branch and session."))]
                 (when (core.confirm delete prompt)
                   (if new (core.delete_pending new) (core.delete entry))
                   (core.info (.. "Deleted " label)))))))

;; Enter and 1-9 go to a task: a new one starts, a live one shows its agent, others open their tab.
(fn go [entry]
  (when entry
    (fn move []
      (vim.cmd.close)
      (if entry.pending (start-pending entry) (focus entry)))
    (if entry.pending (unless-blocked entry move) (move))))

;; A key that acts on the row under the cursor. on-new: what it does on a "new" row (default:
;; explain that it has not started).
(fn on-row [act ?on-new ?keep-open]
  (fn []
    (let [entry (selected-entry)]
      (if (not entry) nil
          (and entry.pending (= nil ?on-new))
          (core.info "Not started yet; press p (or Enter) to start it")
          (do
            (when (not ?keep-open) (vim.cmd.close))
            (if entry.pending (?on-new entry) (act entry)))))))

;; The same for actions that wait. In a task: a missing worktree is then reported, not raised out of
;; the key mapping.
(fn on-row-task [act ?on-new ?keep-open]
  (on-row (fn [entry] (core.task #(act entry))) ?on-new ?keep-open))

(fn show-page [number]
  (set page number)
  (set paged true)
  (draw))

;; Eight at a time: each runs Git, and there may be hundreds.
(fn refresh-all [workspaces]
  (let [waiting (vim.iter workspaces)]
    (fn work []
      (case (waiting:next)
        workspace (do
                    (case (pcall core.refresh workspace)
                      (false problem) (core.notify (core.plain_error problem)))
                    (work))))
    (for [_ 1 8] (core.task work))))

(fn refresh-panel []
  (refresh-all (ordered))
  (reload)
  (draw))

(fn prune-finished []
  (let [done (vim.tbl_filter finished? (ordered))]
    (if (= 0 (length done))
        (core.info "No finished tasks to prune")
        (core.task (fn []
                     (let [noun (if (= 1 (length done)) :task :tasks)
                           list (table.concat (vim.tbl_map #(.. (tasks.label $) " " (core.clean $.title)) done) "\n")
                           prompt (: "Prune %d finished %s?\n\n%s\n\nThis removes their task files, worktrees, branches and sessions."
                                     :format (length done) noun list)]
                       (when (core.confirm "Prune finished tasks" prompt)
                         (each [_ workspace (ipairs done)] (core.delete workspace))
                         (core.info (: "Pruned %d finished %s" :format (length done) noun)))))))))

(fn next-attention []
  (let [rows (ordered)
        cur (core.current)
        pick (fn [pred]
               (or (: (vim.iter rows) :find #(and (not= cur $) (pred $)))
                   (: (vim.iter rows) :find pred)))]
    (or (pick #(= :waiting (core.status $)))
        (pick #(live.paused $))
        (pick #(= :error (core.status $))))))

(fn jump-waiting [?from-panel]
  (case (next-attention)
    target (do
             (when ?from-panel (vim.cmd.close))
             (focus target))
    _ (core.info "No agent is waiting for you")))

(fn filter-panel []
  (when (not panel-filter)
    (let [entry (selected-entry)]
      (set before-filter-id (and entry (entry-id entry)))))
  (core.task (fn []
               (let [query (core.input "Filter tasks: " (or panel-filter ""))]
                 (when query
                   (set panel-filter (when (not= "" (vim.trim query)) (vim.trim query)))
                   (when (not panel-filter)
                     (set reveal-id before-filter-id)
                     (set before-filter-id nil))
                   (draw))))))

(fn toggle-finished []
  (set hide-finished (not hide-finished))
  (draw))

(fn open-url [entry]
  (let [meta (task-meta entry)
        url (or (?. entry :pr :url) (?. meta :issue :url))]
    (if (and (= :string (type url)) (not= "" url))
        (vim.ui.open url)
        (core.info "This task has no linked PR or issue URL"))))

(fn marked-entries []
  (vim.tbl_filter #(. marked (entry-id $)) (entries)))

(fn delete-entries [list]
  (if (= 1 (length list)) (delete-entry (. list 1))
      (core.task (fn []
                   (let [names (table.concat (vim.tbl_map #(tasks.label (or $.pending $)) list) "\n")
                         prompt (: "Delete %d marked tasks?\n\n%s" :format (length list) names)]
                     (when (core.confirm "Delete marked tasks" prompt)
                       (set marked {})
                       (each [_ entry (ipairs list)]
                         (if entry.pending (core.delete_pending entry.pending) (core.delete entry)))
                       (core.info (: "Deleted %d tasks" :format (length list)))))))))

(fn toggle-mark []
  (let [entry (selected-entry)]
    (when entry
      (let [id (entry-id entry)]
        (tset marked id (if (. marked id) nil true))
        (draw)
        (let [row (cursor-row 0)
              last (vim.api.nvim_buf_line_count dashboard)]
          (when (< row last) (vim.api.nvim_win_set_cursor 0 [(+ row 1) 0])))))))

(fn M.stop_all []
  (let [live (vim.tbl_filter #(core.live_job $) (vim.tbl_values core.workspaces))]
    (if (= 0 (length live))
        (core.info "No running agents to stop")
        (core.task (fn []
                     (let [noun (if (= 1 (length live)) :agent :agents)
                           prompt (: "Stop %d running %s?\n\nWorktrees and sessions are kept."
                                     :format (length live) noun)]
                       (when (core.confirm "Stop all agents" prompt)
                         (each [_ workspace (ipairs live)] (core.stop_task workspace))
                         (core.info (: "Stopped %d %s" :format (length live) noun)))))))))

(fn resume-or-start [workspace]
  (if (live.paused workspace)
      (do
        (core.open workspace)
        (live.pause_toggle workspace))
      (core.start workspace)))

(fn batch-start []
  (let [list (marked-entries)]
    (if (= 0 (length list))
        (unless-blocked (selected-entry) (on-row-task resume-or-start start-pending))
        (do
          (set marked {})
          (vim.cmd.close)
          (each [_ entry (ipairs list)]
            (if (= :blocked (status-of entry))
                (core.warn (.. (tasks.label (or entry.pending entry)) " is blocked"))
                entry.pending (start-pending entry)
                (core.task #(resume-or-start entry))))))))

(fn batch-stop []
  (let [list (marked-entries)]
    (if (= 0 (length list))
        ((on-row-task (fn [workspace]
                        (when (and (core.stop_task workspace) (not (panel-open?)))
                          (M.dashboard workspace.id)))
                      nil true))
        (do
          (set marked {})
          (core.task (fn []
                       (each [_ entry (ipairs list)]
                         (when (not entry.pending) (core.stop_task entry)))))))))

(fn batch-continue []
  (let [list (marked-entries)]
    (if (= 0 (length list))
        ((on-row-task core.continue nil true))
        (do
          (set marked {})
          (core.task (fn []
                       (each [_ entry (ipairs list)]
                         (when (and (not entry.pending) (= :idle (core.status entry)))
                           (core.continue entry)))))))))

(fn batch-delete []
  (let [list (marked-entries)]
    (if (= 0 (length list))
        ((on-row delete-entry delete-entry))
        (do
          (vim.cmd.close)
          (delete-entries list)))))

(fn escape-panel []
  (if (next marked)
      (do
        (set marked {})
        (draw))
      panel-filter
      (do
        (set panel-filter nil)
        (when (not (selected-entry)) (set reveal-id before-filter-id))
        (set before-filter-id nil)
        (draw))
      (vim.cmd.close)))

;; The panel's keys: key = [handler description].
(fn panel-maps [win]
  (let [popup (fn [act]
                (fn []
                  (vim.api.nvim_win_close win false)
                  (act)))
        open-row #(go (selected-entry))
        maps {:<CR> [open-row "Go to Task"]
              :<2-LeftMouse> [open-row "Go to Task"]
              :<Tab> [toggle-mark "Mark / Unmark Task"]
              :p [batch-start "Start / Resume Agent"]
              :R [#(unless-blocked (selected-entry) (on-row-task core.restart)) "Restart in a New Conversation"]
              :m [(on-row-task core.finish) "Finish (Commit + Merge)"]
              ;; Stopping and continuing keep the panel open so the status change shows live.
              ;; The task's tabs close; a panel shown over one of them opens again where the user lands.
              :x [batch-stop "Stop Agent and Close Its Tab"]
              :K [M.stop_all "Stop All Running Agents"]
              :c [batch-continue :Continue]
              :d [(on-row review.review) :Diff]
              :t [(on-row-task core.check) "Run Check"]
              :L [(on-row-task (fn [workspace]
                                 (live.toggle workspace)
                                 (draw))
                               nil true)
                  "Toggle Live Sync"]
              :o [(on-row open-url open-url true) "Open PR / Issue URL"]
              :v [(on-row-task (fn [workspace]
                                 (core.open workspace)
                                 (editor.open workspace))
                               #(editor.open (draft-target $)))
                  "Task Text"]
              :f [(on-row-task (fn [workspace]
                                 (when (not= workspace (core.current)) (core.open workspace))
                                 (editor.open_fields workspace))
                               #(editor.open_fields (draft-target $)))
                  :Fields]
              :X [batch-delete "Delete Task"]
              :C [prune-finished "Prune Finished Tasks"]
              :H [toggle-finished "Hide / Show Finished Tasks"]
              :w [#(jump-waiting true) "Jump to Waiting Agent"]
              :/ [filter-panel "Filter Tasks"]
              :n [(popup #(new-task nil true)) "New Task"]
              :P [(popup plan.open) "Plan Tasks"]
              :r [refresh-panel :Refresh]
              "?" [#(picker.show " Taskbay Keys " (help-lines)) :Help]
              :q [vim.cmd.close :Close]
              :<Esc> [escape-panel :Close]
              "[" [#(show-page (if (< 1 page) (- page 1) page-count))]
              "]" [#(show-page (if (< page page-count) (+ page 1) 1))]}]
    (for [index 1 9]
      (tset maps (tostring index) [#(go (. visible-rows index))]))
    ;; Tracker actions exist only while the integration is on; issues enter through import or sync.
    (when (. (core.settings) :remote_enabled)
      (let [tracker (. (core.remote) :title)]
        (set maps.e [(on-row remote.export_task #(remote.export_task (draft-target $)))
                     (.. "Export to a New " tracker " Issue")])
        (set maps.I [(popup remote.import_task) (.. "Import " tracker " Issues")])
        (set maps.S [(popup remote.sync_issues) (.. "Sync All " tracker " Issues")])))
    maps))

(fn map-panel [win]
  ;; The panel is read-only: keep edit keys from entering insert mode or raising E21.
  (each [_ key (ipairs [:i :a :A :o :O :s])]
    (vim.keymap.set :n key :<Nop> {:buffer dashboard}))
  ;; Tracker keys explain how to turn the integration on (mapped below while it is on).
  (each [_ key (ipairs [:I :S :e])]
    (vim.keymap.set :n key core.require_remote {:buffer dashboard}))
  (each [key [handler desc] (pairs (panel-maps win))]
    (vim.keymap.set :n key handler {:buffer dashboard :nowait true : desc})))

;; The task of the buffer the panel opens from: a task's text or fields.
(fn buffer-task-id []
  (let [target (core.buffer_target)]
    (or (and target (= :local target.source) (tasks.identity target))
        vim.b.taskbay_fields_for)))

;; The row a new panel lands on: the current tab's task, else the one the buffer belongs to.
(fn initial-reveal [workspaces ?origin-id]
  (let [current (core.current)]
    (if current current.id
        ?origin-id
        (or (accumulate [id nil _ workspace (ipairs workspaces) &until id]
              (when (= ?origin-id (tasks.identity workspace)) workspace.id))
            (when (vim.startswith ?origin-id "local:")
              (.. "new:" (?origin-id:match "#(%d+)$")))))))

(fn on-panel-cursor []
  ;; The cursor stays on the rows, below the header.
  (when (< (cursor-row 0) 4)
    (vim.api.nvim_win_set_cursor 0 [(math.min 4 (vim.api.nvim_buf_line_count dashboard)) 0]))
  (set-footer))

(fn open-panel [?reveal]
  ;; A new panel may be for another repository: draw no stale rows before they are reloaded.
  (set pending {:items []})
  (set panel-filter nil)
  (set before-filter-id nil)
  (set marked {})
  (scope-here)
  (set dashboard (vim.api.nvim_create_buf false true))
  (tset (. vim.bo dashboard) :bufhidden :wipe)
  (tset (. vim.bo dashboard) :filetype :taskbay)
  (vim.api.nvim_buf_set_name dashboard (.. "taskbay://panel/" dashboard))
  (let [origin-id (buffer-task-id)
        initial (ordered)
        height (math.max 6 (+ 5 (length initial)))
        ;; draw replaces the footer with only the currently applicable keys.
        win (picker.float dashboard #(picker.geometry 112 height) {:title "  Tasks " :footer ""}
                          draw)]
    (each [option value (pairs {:number false
                                :relativenumber false
                                :wrap false
                                :cursorline true
                                :winblend 0
                                :signcolumn :no})]
      (tset vim.wo option value))
    (map-panel win)
    (core.on :CursorMoved {:buffer dashboard} on-panel-cursor)
    (set reveal-id (or ?reveal (initial-reveal initial origin-id)))
    (refresh-panel)))

;; reveal: the row to land on ("new:<number>" for a task just written); else the current task's.
(fn M.dashboard [?reveal]
  (core.load)
  (let [open (if (panel-open?) (vim.fn.win_findbuf dashboard) [])
        tab (vim.api.nvim_get_current_tabpage)
        here (: (vim.iter open) :find #(= tab (vim.api.nvim_win_get_tabpage $)))
        ;; A command passes its options table: only a string names a row.
        reveal (when (= :string (type ?reveal)) ?reveal)]
    (if here
        (do
          (when reveal (set reveal-id reveal))
          (vim.api.nvim_set_current_win here)
          (reload))
        (do
          (each [_ win (ipairs open)] (vim.api.nvim_win_close win true))
          (open-panel reveal)))))

;; Runtime switch for the issue tracker integration (Space a G / :TaskbayRemote); an open panel
;; reopens with the new keys and footer.
(fn M.toggle_remote []
  (let [on (not (. (core.settings) :remote_enabled))]
    (set vim.g.taskbay (vim.tbl_extend :force (or vim.g.taskbay {}) {:remote_enabled on}))
    (core.info (.. (. (core.remote) :title) " integration "
                   (if on
                       (.. "enabled for this session (remote_enabled = true keeps it); in "
                           (core.key :panel) ": I import, S sync")
                       :disabled))))
  (let [open (if dashboard (vim.fn.win_findbuf dashboard) [])]
    (each [_ win (ipairs open)] (vim.api.nvim_win_close win true))
    (when (< 0 (length open)) (vim.schedule M.dashboard))))

;; Keys that work in standby and once set up.
(fn entry-maps []
  (let [keys (. (core.settings) :keys)]
    [{:lhs keys.panel :rhs M.dashboard :desc :Tasks}
     {:lhs keys.new :rhs #(new-task) :desc "New Task"}
     {:lhs keys.agent
      :rhs #(terminal.toggle true)
      :desc "Agent: Start / Focus / Hide"}
     {:lhs keys.diff :rhs #(review.review (core.current)) :desc :Diff}
     {:lhs keys.remote :rhs M.toggle_remote :desc "Toggle the Issue Tracker"}]))

(fn export-command []
  ;; From the panel: the task under the cursor.
  (let [entry (when (= dashboard (vim.api.nvim_get_current_buf)) (selected-entry))]
    (remote.export_task (if (and entry entry.pending) (draft-target entry)))))

(fn start-current []
  (case (core.current)
    workspace (core.task #(resume-or-start workspace))
    _ (case (core.buffer_target)
        (where target (= :local target.source))
        (core.task #(M.launch (core.repository (or target.task_root (core.root)) :local) target))
        _ (core.warn (.. "Open a task file or task tab first (" (core.key :panel) ")")))))

(fn in-task-tab [act]
  (case (core.current)
    workspace (core.task #(act workspace))
    _ (core.warn (.. "Switch to a task tab first (Enter in " (core.key :panel) ")"))))

;; User commands: name = [handler options]. Task actions live in the panel; these cover the rest.
(fn commands []
  (let [arg #(when (not= "" $.args) $.args)]
    {:Taskbay [M.dashboard {:desc "The task panel"}]
     :TaskbayNew [#(new-task (arg $)) {:nargs "*" :desc "Create a local Markdown task"}]
     :TaskbayStart [start-current {:desc "Start or resume the current task file or task tab"}]
     :TaskbayPlan [#(plan.open (arg $))
                   {:nargs "*"
                    :complete #(plan.milestones $1)
                    :desc "Order, estimate and link the open tasks (of a milestone)"}]
     :TaskbayDiff [#(review.review (core.current))
                   {:desc "Inspect changed files of the current task or repository"}]
     :TaskbayCheck [#(in-task-tab core.check)
                    {:desc "Run finish_check in the current task's worktree"}]
     :TaskbayFinish [#(in-task-tab core.finish)
                     {:desc "Commit and merge (or open PR for) the current task"}]
     :TaskbayContinue [#(in-task-tab core.continue)
                       {:desc "Ask the current task's idle agent to continue"}]
     :TaskbayWaiting [#(do (scope-here) (jump-waiting))
                      {:desc "Jump to the next waiting, paused, or errored task"}]
     :TaskbayDiagnostics [#(terminal.send_diagnostics)
                          {:desc "Send buffer diagnostics or quickfix errors to the agent"}]
     :TaskbayLive [#(live.toggle)
                   {:desc "Toggle live sync (follow edits + LSP/compile guard)"}]
     :TaskbayPause [#(live.pause_toggle)
                    {:desc "Pause or resume the current task's agent for manual edits"}]
     :TaskbayRemote [M.toggle_remote {:desc "Enable / disable the issue tracker integration"}]
     :TaskbayImport [#(remote.import_task (arg $) $.bang)
                     {:nargs "?"
                      :bang true
                      :desc "Copy a remote issue into a local task (! enables integration)"}]
     :TaskbaySync [#(remote.sync_issues nil {:enable $.bang :state (arg $)})
                   {:nargs "?"
                    :bang true
                    :complete (fn [lead] (vim.tbl_filter #(vim.startswith $ lead) [:all :open :closed]))
                    :desc "Sync remote issues into local tasks (! enables integration)"}]
     :TaskbayExport [#(export-command)
                     {:desc "Copy a local task to a new remote issue after confirmation"}]
     :TaskbayReload [#(editor.open (core.buffer_target) true)
                     {:desc "Reload the remote issue after confirming draft replacement"}]
     :TaskbayStop [#(terminal.stop)
                   {:desc "Stop the current task's agent (work and session are kept)"}]
     :TaskbayStopAll [M.stop_all
                      {:desc "Stop all running agents without quitting Neovim"}]
     :TaskbayQuit [core.quit {:desc "Confirm stopping managed agents and quit safely"}]}))

(local initializing-repo {})

(fn offer-init-repo [dir on-ready]
  (core.task
    (fn []
      (when (core.confirm "Initialize Git repository"
                          (.. "No Git repository in " (core.tilde dir)
                              "\nInitialize a local Git repository with an initial commit?"))
        (core.serial initializing-repo dir "Repository initialization is already in progress"
          (fn []
            (core.git dir :init)
            (core.git dir :add :-A)
            (core.git dir :commit :--allow-empty :-m "Initial commit")
            (core.info (.. "Initialized Git repository in " (core.tilde dir)))
            (on-ready)))))))

;; Outside a single Git repository Taskbay waits in standby: its entry points explain what it
;; needs, and it starts on the first use from inside one, or as soon as :cd or a buffer enters one.
(fn M.standby []
  (let [group (vim.api.nvim_create_augroup :taskbay_standby {:clear true})]
    (fn start [quiet ?offer]
      (let [(root problem reason dir) (core.scope)]
        (if root
            (do
              (vim.api.nvim_del_augroup_by_id group)
              (M.setup)
              (when (= :announce quiet)
                (core.info (core.fit (.. "Taskbay is ready in " (core.tilde root)
                                         "; " (core.key :panel) " opens the task panel."))))
              true)
            (do
              (if (and ?offer (= :no_repo reason))
                  (offer-init-repo dir #(when (start true) (M.dashboard)))
                  (when (not quiet) (core.warn (core.fit problem))))
              false))))
    (each [_ {: lhs : rhs : desc} (ipairs (entry-maps))]
      (vim.keymap.set :n lhs #(when (start false (= rhs M.dashboard)) (rhs)) {: desc}))
    ;; Each stand-in replays itself once setup has defined the real command.
    (each [name [run {: nargs : bang}] (pairs (commands))]
      (vim.api.nvim_create_user_command name
                                        (fn [opts]
                                          (when (start false (= run M.dashboard))
                                            (assert (and (or nargs (= "" opts.args))
                                                         (or (not= "?" nargs)
                                                             (<= (length opts.fargs) 1)))
                                                    (.. "Trailing characters: " opts.args))
                                            (run opts)))
                                        {:nargs "*" : bang :desc "Taskbay (needs a Git repository)"}))
    ;; Wake up on :cd into a repository or on opening one of its files; the filesystem check
    ;; spares Git calls for buffers outside any repository.
    (core.on [:DirChanged :BufEnter] {: group}
             #(when (vim.fs.root (if (= :DirChanged $.event) (vim.fn.getcwd) 0) :.git)
                (start :announce)))
    nil))

;; Module-level so a repeated setup() still removes the mappings an earlier one created.
(var switch-timer nil)
(var switch-error nil)
(local owned-maps {})

;; Context-bound keys exist (and are listed by which-key) only while they work:
;; task keys need a task in the current tab or buffer, sending needs a live agent.
(fn context-maps [keys]
  [{:lhs keys.task :rhs editor.open :desc "Task Text" :active? #(not= nil (core.selected)) :mode :n}
   ;; Stopping needs a running (or starting) agent in the current task tab.
   {:lhs keys.stop :rhs terminal.stop :desc "Stop the Task's Agent" :active? terminal.stoppable :mode :n}
   ;; Sending context needs a live agent anywhere (a task's or a standalone terminal).
   {:lhs keys.send
    :rhs #(terminal.send false)
    :desc "Send File to the Agent"
    :active? terminal.available
    :mode :n}
   {:lhs keys.send
    :rhs #(terminal.send true)
    :desc "Send Selection to the Agent"
    :active? terminal.available
    :mode :x}
   {:lhs keys.diagnostics
    :rhs terminal.send_diagnostics
    :desc "Send Diagnostics to the Agent"
    :active? terminal.available
    :mode :n}
   {:lhs keys.live
    :rhs #(live.toggle)
    :desc "Toggle Live Sync"
    :active? #(not= nil (core.current))
    :mode :n}])

(fn update-map [{: lhs : rhs : desc : active? : mode}]
  (let [id (.. mode ":" lhs)
        ;; maparg in dict mode yields an EMPTY table when nothing is mapped.
        mapped (vim.fn.maparg lhs mode false true)
        owned (. owned-maps id)
        active (active?)]
    (if (and active (= nil (next mapped)))
        (do
          (vim.keymap.set mode lhs rhs {: desc})
          (tset owned-maps id rhs))
        (and (not active) owned (= 0 mapped.buffer) (= owned mapped.callback))
        (do
          (vim.keymap.del mode lhs)
          (tset owned-maps id nil)))))

(fn poll-maps [update-maps]
  ;; setup() can run again (a second require("taskbay").setup()); keep a single poll.
  (when switch-timer (switch-timer:close))
  (set switch-timer (assert (vim.uv.new_timer)))
  (switch-timer:start 500 2000
                      (vim.schedule_wrap (fn []
                                           (let [(ok err) (pcall update-maps)
                                                 problem (if (not ok) (tostring err))]
                                             ;; Report a failing poll once, not every two seconds.
                                             (when (and problem (not= problem switch-error))
                                               (core.notify problem))
                                             (set switch-error problem))))))

(fn M.setup []
  (core.setup)
  (core.load)
  (M.tabs) ; the main tab is Taskbay's from the start
  (let [keys (. (core.settings) :keys)
        dynamic (context-maps keys)
        update-maps #(each [_ map (ipairs dynamic)] (update-map map))]
    (update-maps)
    ;; Keys that always work; the panel holds every per-task action.
    (each [_ {: lhs : rhs : desc} (ipairs (entry-maps))]
      (vim.keymap.set :n lhs rhs {: desc}))
    (vim.keymap.set [:n :t] keys.toggle
                    (fn []
                      (vim.cmd.stopinsert)
                      (terminal.toggle))
                    {:desc "Hide / Show the Agent"})
    (vim.keymap.set [:n :t] keys.pause
                    (fn [] (live.pause_toggle))
                    {:desc "Pause / Resume Agent for Manual Edits"})
    (vim.keymap.set :n keys.quit core.quit {:desc "Stop Agents and Quit"})
    ;; Jobs and buffers change outside this module, so a light poll plus BufEnter
    ;; keeps the mappings in sync.
    (poll-maps update-maps)
    (each [name [run opts] (pairs (commands))]
      (vim.api.nvim_create_user_command name run opts))
    (core.on :User {:group (vim.api.nvim_create_augroup :taskbay_ui {:clear true})
                    :pattern :TaskbayChanged}
             (fn []
               (draw)
               (update-maps)))
    (core.on [:BufEnter :TabEnter]
             {:group (vim.api.nvim_create_augroup :taskbay_maps {:clear true})}
             #(vim.schedule update-maps))
    nil))

M
