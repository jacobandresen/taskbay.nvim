;; The issue tracker flows: import issues as local tasks (picker, by number, or the open
;; remote workspace) and export a local task as a new issue. Drivers do the tracker work.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local picker (require :taskbay.picker))

;; The origin a sidecar file records; nil without a readable one.
(fn origin-of [path]
  (case (pcall core.read_json path)
    (where (true meta) (= :table (type meta)) (not (vim.islist meta)) (= :string (type meta.origin))
           (not= "" meta.origin))
    meta.origin))

;; The local task IDs of each imported issue: {origin [id ...]}.
(fn imported-map [root]
  (let [imported {}
        dir (.. root :/.tasks)]
    (when (vim.uv.fs_stat dir)
      (each [name kind (vim.fs.dir dir)]
        (let [id (and (or (= :file kind) (= :link kind)) (tonumber (or (name:match "^(%d+)%.json$") "")))
              origin (and id (tasks.valid_id id) (origin-of (.. dir "/" name)))]
          (when origin
            (when (not (. imported origin)) (tset imported origin []))
            (table.insert (. imported origin) id)))))
    (each [_ ids (pairs imported)] (table.sort ids))
    imported))

(fn tracker-repo [root] (core.repository root (. (core.settings) :remote)))

(fn issue-target [repo number ?path]
  {:source repo.source :host repo.host :repo repo.repo : number :path ?path})

(fn preview-lines [issue]
  (let [lines [(.. "# " (core.clean issue.title)) ""]
        facts []
        add #(table.insert facts $)]
    (when issue.state (add (.. "state: " issue.state)))
    (when issue.author (add (.. "author: @" issue.author)))
    (each [_ key (ipairs [:labels :assignees])]
      (let [values* (or (. issue key) [])]
        (when (< 0 (length values*)) (add (.. key ": " (table.concat values* ", "))))))
    (when issue.milestone (add (.. "milestone: " issue.milestone)))
    (when (and issue.comments (< 0 issue.comments)) (add (.. "comments: " issue.comments)))
    (when (< 0 (length facts))
      (vim.list_extend lines [(.. "> " (table.concat facts "  ·  ")) ""]))
    (vim.list_extend lines
                     (if (and issue.body (not= "" (vim.trim issue.body)))
                         (vim.split issue.body "\n" {:plain true})
                         ["_No description._"]))))

(fn picker-title [repo remote items ?query limit opts]
  (let [query (when (not= "" ?query) ?query)
        filters []]
    (when opts.assignee (table.insert filters opts.assignee))
    (when (= :all opts.state) (table.insert filters :all))
    (when query (table.insert filters (.. "search: \"" (core.clean query) "\"")))
    (let [filtered (< 0 (length filters))
          suffix (if filtered (.. " (" (table.concat filters ", ") ")") "")
          count (length items)]
      (if (= 0 count)
          (.. (if filtered "No matching issues / " "No open issues / ") repo.repo suffix)
          (: "%s issues%s [%s] · %s" :format remote.title suffix
             (if (<= limit count) (.. limit "+") count) repo.repo)))))

;; An issue's row in the picker; duplicates: the local tasks it was imported as before.
(fn issue-text [remote issue ?duplicates]
  (let [labels (or issue.labels [])]
    (.. remote.glyph " " (if ?duplicates "✓ " "") (: "%d %s" :format issue.number (core.clean issue.title))
        (if (< 0 (length labels)) (.. "  [" (table.concat labels ", ") "]") "")
        (if (= :closed issue.state) "  (closed)" "")
        (if ?duplicates (.. "  (imported #" (table.concat ?duplicates ", #") ")") ""))))

;; The issue is fetched once the cursor rests on it.
(fn preview-issue [repo item show current?]
  (fn fetch []
    (case (pcall tasks.get (issue-target repo item.number repo.root))
      (true issue) (do
                     (set item._detail issue)
                     (show (preview-lines issue) :markdown))
      (_ problem) (show ["Failed to load issue:" (core.clean (tostring problem))])))
  (if item._detail (show (preview-lines item._detail) :markdown)
      (do
        (show [(.. "# " (core.clean item.title)) "" "Loading issue..."] :markdown)
        (vim.defer_fn #(when (current?) (core.task fetch)) 120))))

(fn picker-hints [more opts]
  (: " C-o view  C-s search  %s  %s%s " :format
     (if opts.assignee "C-a everyone" "C-a mine") (if (= :all opts.state) "C-t open" "C-t all")
     (if more "  C-l more" ""))) ; only when the list may go on

(fn picker-keys [repo remote ?query limit opts]
  ;; The picker again, with another limit or filter.
  (fn reopen [limit opts] #(M.import_picker repo ?query limit opts))
  (fn search []
    (let [query (core.input (.. remote.title " issue search: ") (or ?query ""))]
      (when query (M.import_picker repo query limit opts))))
  {;; Opens the issue as a draft (Tab there opens Fields); nothing starts.
   :<C-o> #(when $ (editor.open (issue-target repo $.number repo.root)))
   :<C-s> #(core.task search)
   :<C-a> (reopen limit {:assignee (if (not opts.assignee) "@me") :state opts.state})
   :<C-t> (reopen limit {:assignee opts.assignee :state (if (not= :all opts.state) :all)})
   :<C-l> (reopen (+ limit 50) opts)})

(fn show-picker [repo remote items ?query limit opts]
  (picker.open {:title (.. " " (picker-title repo remote items ?query limit opts) " ")
                :footer " Enter import  Tab mark "
                :hints (picker-hints (<= limit (length items)) opts)
                : items
                :multi true
                :format #[[$.text]]
                :preview #(preview-issue repo $...)
                :confirm (fn [chosen close]
                           (close)
                           (M.import_issues repo chosen))
                :keys (picker-keys repo remote ?query limit opts)}))

;; Import remote issues as local tasks without starting agents.
(fn M.import_picker [?repository ?query ?limit ?opts]
  (when (core.require_remote)
    (let [root (if ?repository ?repository.root (core.root))
          limit (or ?limit 50)
          opts (or ?opts {})]
      (core.task (fn []
                   (let [repo (or ?repository (tracker-repo root))
                         remote (tasks.driver repo)
                         items (tasks.list repo ?query limit opts)
                         imported (imported-map repo.root)]
                     (each [_ issue (ipairs items)]
                       (let [origin (tasks.identity (issue-target repo issue.number))]
                         (set issue.text (issue-text remote issue (. imported origin)))))
                     (show-picker repo remote items ?query limit opts)))))))

;; Imports and syncs can enable the integration on demand (:TaskbayImport!, :TaskbaySync!).
(fn enable-remote [?enable]
  (when (and ?enable (not (. (core.settings) :remote_enabled)))
    ((. (require :taskbay.ui) :toggle_remote)))
  (core.require_remote))

(local copying {})

(fn copy-task [work]
  (core.task #(core.serial copying 1 "A task copy is already in progress" work)))

(local synced-fields [:labels :assignees :milestone :state])
;; Unset reads as the field's default: a task never given labels has the same labels as {}.
(local defaults {:labels [] :assignees [] :state :open})

(fn same? [key a b]
  (let [read #(if (= nil $) (. defaults key) $)]
    (vim.deep_equal (read a) (read b))))

;; Copy remote issues into the local .tasks store after confirmation. The tracker's
;; own issue data goes verbatim into the sidecar, so nothing from the original is dropped.
;; synced_fields holds the issue's field values as of the last sync: a field edited locally since
;; then keeps its local value (a conflict when the issue changed it too). Returns meta, conflict.
(fn meta-for-issue [origin issue ?existing]
  (let [meta (vim.deepcopy (or ?existing {}))
        base (when (= :table (type meta.synced_fields)) meta.synced_fields)
        remote {:labels (or issue.labels [])
                :assignees (or issue.assignees [])
                :milestone issue.milestone
                :state issue.state}
        synced {}]
    (var conflict false)
    (each [_ key (ipairs synced-fields)]
      (if (and base (not (same? key (. meta key) (. base key))))
          (do
            (tset synced key (. base key))
            (when (not (same? key (. remote key) (. base key))) (set conflict true)))
          (do
            (tset meta key (. remote key))
            (tset synced key (. remote key)))))
    (set meta.origin origin)
    (set meta.synced_fields synced)
    (set meta.relations (or meta.relations {}))
    (set meta.synced {:title issue.title :body (or issue.body "")})
    (set meta.details (editor.details issue))
    (set meta.issue issue.raw) ; the tracker's verbatim data; the fields above are editable views
    (values meta conflict)))

;; A new local task holding a copy of a remote issue.
(fn import-issue [local-repo origin issue]
  (let [created (tasks.create local-repo issue.title issue.body)]
    (tasks.set_meta created (pick-values 1 (meta-for-issue origin issue)))
    created))

;; Drops repetitions from items and splits them into the ones not imported yet and the ones that are.
(fn unique-items [repo items imported]
  (let [fresh []
        skipped []]
    (each [_ item (ipairs (vim.list.unique items #$.number))]
      (case (. imported (tasks.identity (issue-target repo item.number)))
        ids (table.insert skipped {:number item.number :local_ids ids})
        _ (table.insert fresh item)))
    (values fresh skipped)))

(fn already-imported [local-repo skipped]
  (if (= 1 (length skipped))
      (let [[{: number :local_ids ids}] skipped]
        (editor.open (tasks.local_target local-repo (. ids 1)))
        (core.warn (: "#%d is already imported as local #%s" :format number (table.concat ids ", #"))))
      (core.warn (: "All %d selected issues are already imported" :format (length skipped)))))

(fn import-prompt [repo title fetched skipped local-repo]
  (let [[{: number : issue}] fetched
        notes (icollect [_ entry (ipairs skipped)]
                (: "#%d (local #%s)" :format entry.number (table.concat entry.local_ids ", #")))]
    (.. "Import "
        (if (= 1 (length fetched))
            (: "%s#%d into local tasks?\n\n#%d %s" :format repo.repo number number
               (core.clean issue.title))
            (: "%d %s issues from %s into local tasks?" :format (length fetched) title repo.repo))
        "\n→ " (core.tilde local-repo.root) :/.tasks/
        (if (< 0 (length notes))
            (.. "\n\nSkipping already imported: " (table.concat notes ", "))
            ""))))

(fn import-fresh [repo root local-repo fresh skipped]
  (let [fetched (icollect [_ item (ipairs fresh)]
                  {:number item.number
                   :issue (or item._detail (tasks.get (issue-target repo item.number root)))})
        title (. (tasks.driver repo) :title)]
    (when (core.confirm "Import as local task" (import-prompt repo title fetched skipped local-repo))
      (let [last (accumulate [_last nil _ {: number : issue} (ipairs fetched)]
                   (import-issue local-repo (tasks.identity (issue-target repo number)) issue))]
        (editor.open last)
        (core.changed)
        (core.info (if (= 1 (length fetched))
                       (: "Imported %s #%d as local task #%d" :format title (. fetched 1 :number)
                          last.number)
                       (: "Imported %d %s issues as local tasks" :format (length fetched) title)))))))

(fn import-now [repo items]
  (let [root (or repo.root (and (. items 1) (. items 1 :path)) (core.root))
        local-repo (core.repository root :local)
        (fresh skipped) (unique-items repo items (imported-map local-repo.root))]
    (if (= 0 (length fresh))
        (already-imported local-repo skipped)
        (import-fresh repo root local-repo fresh skipped))))

(fn reload-synced-buffer [old-path target]
  (let [buf (core.find_buffer old-path)]
    (when (and (<= 0 buf) (vim.api.nvim_buf_is_loaded buf))
      (let [new-path (tasks.file target)]
        (assert (editor.quietly buf
                                (fn []
                                  (when (not= new-path old-path) (core.rename_buffer buf new-path))
                                  (vim.cmd "silent edit!"))))
        (editor.retarget buf {:task_file target.task_file :title target.title})
        (editor.decorate buf target)))))

;; The title and body as of the last sync. Sidecars from before v0.2.0 lack them; the issue snapshot
;; taken at import is one. nil without either: the local text is kept then, as it may hold edits.
(fn synced-text [meta]
  (or meta.synced
      (when (= :table (type meta.issue))
        (let [issue ((. (tasks.remote :github) :normalise) meta.issue)]
          (when issue.title issue)))))

(fn take-remote-text [target path title body]
  (tasks.update target title body)
  (set target.title (core.clean title))
  (reload-synced-buffer path target)
  (each [_ workspace (ipairs (core.workspaces_of target))]
    (core.follow_task workspace {: title : body :task_file target.task_file})))

;; Bring an imported task up to date with its issue. Returns whether anything changed, and whether
;; local edits were kept that the issue changed too.
(fn sync-existing [local-repo local-id origin issue]
  (let [target (tasks.local_target local-repo local-id)
        existing (tasks.get target)
        old-meta (or existing.meta {})
        (next-meta fields-conflict) (meta-for-issue origin issue old-meta)
        title issue.title
        body (or issue.body "")]
    (set target.task_file existing.task_file)
    (fn differs? [text] (or (not= title text.title) (not= body (or text.body ""))))
    (var updated false)
    (var conflict fields-conflict)
    (when (differs? existing)
      (let [buf (core.find_buffer existing.url)
            dirty (and (<= 0 buf) (vim.api.nvim_buf_is_loaded buf) (. vim.bo buf :modified))
            synced (synced-text old-meta)
            edited (or (not synced) (not= existing.title synced.title)
                       (not= (or existing.body "") synced.body))]
        (if (or dirty edited)
            (do
              (set next-meta.synced synced)
              (when (or (not synced) (not= title synced.title) (not= body synced.body))
                (set conflict true)))
            (do
              (take-remote-text target existing.url title body)
              (set updated true)))))
    (when (not (vim.deep_equal old-meta next-meta))
      (tasks.set_meta target next-meta)
      (set updated true))
    (values updated conflict)))

(fn sync-without-issues [repo remote]
  (let [prs (core.sync_prs repo)]
    (core.info (if (< 0 prs.merged)
                   (: "Synced %d merged %s PR(s) (no issues in %s)" :format prs.merged remote.title
                      repo.repo)
                   (: "No %s issues in %s" :format remote.title repo.repo)))))

;; Create or update the local task of each issue. Returns the counts, with the issues whose local
;; edits were kept and the ones that failed.
(fn sync-items [repo local-repo items imported]
  (let [result {:created 0 :updated 0 :unchanged 0 :conflicts [] :failures []}
        count (fn [kind] (tset result kind (+ 1 (. result kind))))]
    (fn sync [item]
      (let [issue (if (not= nil item.body) item
                      (tasks.get (issue-target repo item.number repo.root)))
            origin (tasks.identity (issue-target repo item.number))]
        (case (. imported origin)
          [local-id] (let [(updated conflict) (sync-existing local-repo local-id origin issue)]
                       ;; Each issue counts once: one with kept local edits is named, whatever else
                       ;; updated.
                       (if conflict (table.insert result.conflicts (.. "#" item.number))
                           updated (count :updated)
                           (count :unchanged)))
          _ (let [created (import-issue local-repo origin issue)]
              (tset imported origin [created.number])
              (count :created)))))
    (each [_ item (ipairs items)]
      ;; One broken task (a task file deleted outside Taskbay) is reported; the rest still sync.
      (case (pcall sync item)
        (false err) (table.insert result.failures (.. "#" item.number ": " (tostring err)))))
    result))

(fn report-sync [remote result merged]
  (when (< 0 (length result.failures))
    (core.notify (: "Could not sync %d %s issue(s):\n%s" :format (length result.failures) remote.title
                    (table.concat result.failures "\n"))))
  (if (= 0 (+ result.created result.updated (length result.conflicts) merged))
      (core.info (: "All %d %s issues are already in sync" :format result.unchanged remote.title))
      (core.info (: "Synced %s issues: %d imported, %d updated, %d unchanged%s%s" :format
                    remote.title result.created result.updated result.unchanged
                    (if (< 0 (length result.conflicts))
                        (.. "; kept local edits in " (table.concat result.conflicts ", "))
                        "")
                    (if (< 0 merged) (: "; %d PR(s) merged" :format merged) "")))))

(fn sync-listed [repo remote items]
  (table.sort items #(< $1.number $2.number))
  (let [local-repo (core.repository repo.root :local)
        imported (imported-map local-repo.root)
        (fresh existing) (unique-items repo items imported)
        total (length items)
        noun (if (= 1 total) :issue :issues)
        prompt (: "Sync %d %s %s into local tasks?\n\n%d new, %d to check · into %s/.tasks/" :format
                  total remote.title noun (length fresh) (length existing)
                  (core.tilde local-repo.root))]
    (when (core.confirm "Sync issues" prompt)
      (core.info (: "Syncing %d %s %s..." :format total remote.title noun))
      (let [result (sync-items repo local-repo items imported)
            prs (core.sync_prs repo)]
        (core.changed)
        (report-sync remote result prs.merged)))))

;; Sync remote issues (all states by default) into local .tasks/ without duplicating existing ones.
(fn M.sync_issues [?repository ?opts]
  (let [opts (or ?opts {})
        root (if ?repository ?repository.root (core.root))
        state (or opts.state :all)]
    (when (enable-remote opts.enable)
      (copy-task (fn []
                   (assert (or (= :all state) (= :open state) (= :closed state))
                           "Sync state must be all, open or closed")
                   (let [repo (or ?repository (tracker-repo root))
                         remote (tasks.driver repo)
                         items (tasks.list repo nil 1000 {: state :full true})]
                     (if (= 0 (length items))
                         (sync-without-issues repo remote)
                         (sync-listed repo remote items))))))))

(fn M.import_issues [repo items]
  (copy-task #(import-now repo items)))

;; The repository and issue number that spec (a number or an issue URL) names.
(fn resolve-target [spec root]
  (let [text (vim.trim (tostring spec))
        number (text:match "^#?(%d+)$")
        (host slug url-number tail) (text:match "^https?://([^/]+)/([^/]+/[^/]+)/issues/(%d+)(.*)$")]
    (when (not (or number (and host (or (= "" tail) (tail:match "^[/#?]")))))
      (error (.. "Enter a positive issue number or " (. (core.remote) :title) " issue URL") 0))
    (let [id (tonumber (or number url-number))
          _ (assert (tasks.valid_id id) "Enter a positive issue number")
          repo (tracker-repo root)]
      (when host
        (assert (and (= host repo.host) (= slug repo.repo))
                (: "Issue URL belongs to %s/%s, not %s/%s" :format host slug repo.host repo.repo)))
      (values repo id))))

;; Import by number or URL (:TaskbayImport 42, or from an open remote issue workspace); without
;; one, pick from the repository's open issues instead. Pass enable = true (:TaskbayImport!) to
;; enable the integration on demand.
(fn M.import_task [?number ?enable]
  (let [current (core.current)
        root (core.root)]
    (if (not (enable-remote ?enable)) nil
        ?number
        (copy-task (fn []
                     (let [(repo number) (resolve-target ?number root)]
                       (import-now repo [{: number}]))))
        (and current (not= :local current.source))
        (copy-task #(import-now {:source current.source :repo current.repo :host current.host}
                                [current]))
        (M.import_picker))))

(fn link-issue [target task created]
  (let [meta (tasks.get_meta target)]
    ;; A task that already has an origin keeps that link.
    (when (not meta.origin)
      (set meta.origin (tasks.identity created))
      (set meta.synced {:title task.title :body (or task.body "")})
      ;; The new issue has none of the local fields: they are local edits, not to be synced away.
      (set meta.synced_fields {:labels [] :assignees [] :state :open})
      (tasks.set_meta target meta))))

(fn export-prompt [target repo]
  ;; A task imported from (or exported to) an issue already has one: say so before a second.
  (let [origin (. (tasks.get_meta target) :origin)]
    (.. "Publish " (tasks.label target) " as a NEW issue in " repo.host "/" repo.repo "?"
        (if origin
            (.. "\n\nIt is already linked to " origin
                "; S syncs it. This creates ANOTHER issue.")
            ""))))

(fn export-now [?target]
  (assert (and ?target (= :local ?target.source))
          "Open a local task or activate its workspace before exporting")
  (let [target ?target
        repo (tracker-repo (or target.task_root target.root))
        buf (core.find_buffer (tasks.file target))]
    (when (and (<= 0 buf) (vim.api.nvim_buf_is_loaded buf))
      (editor.save buf))
    (let [task (tasks.get target)]
      (when (core.confirm (.. "Create " (. (core.remote) :title) " issue") (export-prompt target repo))
        (let [now (tasks.get target)]
          (assert (and (= now.title task.title) (= now.body task.body)
                       (or (< buf 0) (not (vim.api.nvim_buf_is_valid buf))
                           (not (. vim.bo buf :modified))))
                  "Local task changed during confirmation; review it and export again"))
        ;; Once the issue exists, whatever happened to the task meanwhile, report its URL.
        (let [created (tasks.create repo task.title task.body)
              linked (pcall link-issue target task created)]
          (core.info (.. "Created " repo.repo "#" created.number ": " created.url
                         (if linked "" " (the local task is gone, so it was not linked)"))))))))

(fn M.export_task [?target]
  (when (core.require_remote)
    (let [target (or ?target (core.buffer_target) (core.current))]
      (copy-task #(export-now target)))))

M
