;; The two buffers of a task. Task: its Markdown file, or a draft of a remote issue that is published
;; after confirmation. Fields: labels, assignees, milestone, state and relations, kept in
;; .tasks/NNN.json for a local task and beside the issue snapshot for a draft.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local {: identity :get fetch} tasks)
(local {: read} core)
(local publishing {})
(local ns (vim.api.nvim_create_namespace :taskbay_relations))

;; A file's contents, or nil when it does not exist.
(fn contents [path]
  (when (vim.uv.fs_stat path) (read path)))

(fn M.read_baseline [?path]
  (assert (and ?path (vim.uv.fs_stat ?path))
          "Draft baseline is missing; use :TaskbayReload to reload explicitly")
  (let [(ok data) (pcall core.read_json ?path)]
    (assert (and ok (= :table (type data)) (not (vim.islist data)) (= :table (type data.target)))
            "Draft baseline is corrupt; use :TaskbayReload to reload explicitly")
    data))

;; The file a task is edited in and, for a remote draft, its baseline: the issue as last fetched.
;; Also used by the Fields tab.
(fn M.paths [target]
  (if (= :local target.source)
      (tasks.file target)
      (let [directory (.. (. (core.settings) :state_dir) :/issue-drafts/
                          (vim.fn.sha256 (identity target)))]
        (values (.. directory :/issue.md) (.. directory :/baseline.json)))))

;; Show buf in the current tab (a task's own, even when buf is still shown where it was written), in
;; a code window: from the agent no third column. ?beside: next to what is there.
(fn show-buffer [buf ?beside]
  (core.code_window)
  (let [tab (vim.api.nvim_get_current_tabpage)]
    (case (: (vim.iter (vim.fn.win_findbuf buf)) :find #(= tab (vim.api.nvim_win_get_tabpage $)))
      win (vim.api.nvim_set_current_win win)
      _ (do
          (when (and ?beside (not (and vim.b.taskbay_main (= :nofile vim.bo.buftype))))
            (vim.cmd "botright vsplit"))
          (vim.api.nvim_win_set_buf 0 buf)))))

;; A new buffer that Taskbay writes itself on :write.
(fn acwrite-buffer [name]
  (let [buf (vim.api.nvim_create_buf true false)
        options (. vim.bo buf)]
    (set options.buftype :acwrite)
    (set options.bufhidden :hide)
    (set options.swapfile false)
    (vim.api.nvim_buf_set_name buf name)
    buf))

(fn warn-no-task []
  (core.warn (.. "Choose a task in " (core.key :panel) " first")))

;; Fields ----------------------------------------------------------------------------------------

(local kinds [:relates :blocks :blocked_by :duplicate_of])
(local kind-text {:relates "relates to"
                  :blocks :blocks
                  :blocked_by "blocked by"
                  :duplicate_of "duplicate of"})

;; The 'blocked-by:' line holds blocked_by relations.
(fn line-key [kind] (pick-values 1 (kind:gsub "_" "-")))
(local kind-of (collect [_ kind (ipairs kinds)] (values (line-key kind) kind)))

(local editable-keys [:labels :assignees :milestone :state :relations])
(local readonly-keys [:origin :author :created_at :updated_at :closed_at :comments])

;; A normalised issue's read-only details; imports keep them in the task's metadata.
(fn M.details [issue]
  {:author issue.author
   :created_at issue.created_at
   :updated_at issue.updated_at
   :closed_at issue.closed_at
   :comments issue.comments})

;; Task buffers (Task tab) showing this target.
(fn task-buffers [target]
  (let [id (identity target)]
    (vim.tbl_filter (fn [buf]
                      (let [draft (. vim.b buf :taskbay_task)]
                        (if (and draft draft.target) (= id (identity draft.target)) false)))
                    (vim.api.nvim_list_bufs))))

;; Only the fields edited since the buffer was rendered replace the stored ones: a Fields buffer
;; left open while a sync (or another editor) changed the metadata must not revert those changes.
(fn merge [stored edited ?rendered]
  (each [_ key (ipairs editable-keys)]
    (when (or (not ?rendered) (not (vim.deep_equal (. edited key) (. ?rendered key))))
      (tset stored key (. edited key))))
  stored)

(fn string? [value] (= :string (type value)))

(fn list-of [valid? value]
  (if (= :table (type value)) (vim.tbl_filter valid? value) []))

(fn relation? [value]
  (and (= :table (type value)) (not= nil (. kind-text value.kind)) (string? value.target)))

;; Hand-edited sidecars can hold anything (null, a string for a list, unknown relation kinds):
;; values of the wrong type fall back to their defaults instead of breaking the editor.
(fn M.editable [source]
  {:labels (list-of string? source.labels)
   :assignees (list-of string? source.assignees)
   :milestone (if (string? source.milestone) source.milestone)
   ;; Tasks imported before state was normalised hold OPEN.
   :state (if (= :closed (: (tostring source.state) :lower)) :closed :open)
   :relations (list-of relation? source.relations)})

;; Imports from before the tracker drivers kept only GitHub's raw issue; read details from it.
(fn stored-details [meta]
  (if (= :table (type meta.details)) meta.details
      (= :table (type meta.issue)) ((. (tasks.remote :github) :normalise) meta.issue)
      {}))

(fn with-readonly [fields details origin]
  (set fields.readonly (vim.tbl_extend :force (M.details details) {: origin}))
  fields)

(fn local-fields [target]
  (let [meta (tasks.get_meta target)
        fields (with-readonly (M.editable meta) (stored-details meta) meta.origin)]
    ;; keeps the snapshot and custom keys
    (fn fields.write [edited ?rendered]
      (tasks.set_meta target (merge (tasks.get_meta target) edited ?rendered)))
    fields))

(fn draft-fields [target]
  (let [(_ baseline-path) (M.paths target)
        base (M.read_baseline baseline-path)
        issue (or base.issue {})
        ;; Saved Fields replace the issue's values as a whole (a cleared milestone stays cleared).
        fields (with-readonly (M.editable (or base.fields issue)) issue (identity target))]
    (fn fields.write [edited ?rendered]
      (let [base (M.read_baseline baseline-path)
            stored (M.editable (or base.fields base.issue {}))]
        (set base.fields (merge stored edited ?rendered))
        (core.write baseline-path (vim.json.encode base))))
    fields))

;; Normalised, editable view of a target's issue data. write(values) persists
;; the edited fields; everything outside the editable keys keeps its storage.
(fn M.fields [target]
  (if (= :local target.source) (local-fields target) (draft-fields target)))

;; A value as a line shows it; one with a comma in it in quotes.
(fn field-value [value]
  (let [text (core.clean value)]
    (if (text:find "," 1 true) (.. "\"" text "\"") text)))

;; Editable section (one 'key: values' line per field), then a read-only
;; section. The write handler parses only the editable top part; anything below
;; the read-only marker is decoration.
(fn M.render [target fields]
  (let [lines [(.. "# Fields — " (tasks.label target)) ""]
        by-kind (collect [_ kind (ipairs kinds)] (values kind []))
        readonly (icollect [_ key (ipairs readonly-keys)]
                   (let [value (. fields.readonly key)]
                     (when value (.. key ": " (core.clean value)))))]
    (fn add [key text] (table.insert lines (.. key ": " text)))
    (fn add-list [key values*]
      (add key (table.concat (vim.tbl_map field-value (or values* [])) ", ")))
    (each [_ relation (ipairs (or fields.relations []))]
      (when (not (. kind-text relation.kind))
        (error (.. "Unknown relation kind: " (tostring relation.kind))))
      (table.insert (. by-kind relation.kind) relation.target))
    (add-list :labels fields.labels)
    (add-list :assignees fields.assignees)
    (add :milestone (core.clean fields.milestone))
    (add :state (or fields.state :open))
    (each [_ kind (ipairs kinds)] (add-list (line-key kind) (. by-kind kind)))
    (when (< 0 (length readonly))
      (vim.list_extend lines ["" "---  read only"])
      (vim.list_extend lines readonly))
    lines))

(fn split-values [text]
  (let [;; the commas of a quoted value do not separate
        kept (: (.. "," text) :gsub "(,%s*)\"([^\"]*,[^\"]*)\""
                #(.. $1 (pick-values 1 ($2:gsub "," "\0"))))
        values* (vim.tbl_map #(vim.trim (pick-values 1 ($:gsub "%z" ",")))
                             (vim.split kept "," {:plain true}))]
    (vim.list.unique (vim.tbl_filter #(not= "" $) values*))))

(fn read-state [text]
  (let [state (text:lower)]
    (assert (or (= :open state) (= :closed state) (= "" state)) "state must be open or closed")
    (if (= "" state) :open state)))

;; Parse edited buffer lines back into a values table. Each relation belongs to
;; the 'kind:' line it was written under.
(fn M.values [lines]
  (let [result {:labels [] :assignees [] :state :open :relations []}]
    (each [_ raw (ipairs lines) &until (: (vim.trim raw) :match "^%-%-%-")]
      (let [line (vim.trim raw)]
        (when (and (not= "" line) (not (line:match "^#")))
          (let [(key rest) (line:match "^([%a%-_]+)%s*:%s*(.*)$")]
            (when (not key)
              (error (.. "Fields lines look like 'key: values' — fix or delete: " line)))
            (case key
              (where (or :labels :assignees)) (tset result key (split-values rest))
              :milestone (set result.milestone (if (not= "" rest) rest))
              :state (set result.state (read-state rest))
              (where _ (. kind-of key)) (each [_ target (ipairs (split-values rest))]
                                          (table.insert result.relations
                                                        {:kind (. kind-of key) : target}))
              _ (error (.. "Unknown editable field: " key)))))))
    result))

;; Relations shown as virtual lines under the body in the Task buffer.
(fn M.decorate [buf target]
  (when (vim.api.nvim_buf_is_valid buf)
    (vim.api.nvim_buf_clear_namespace buf ns 0 -1)
    (let [lines (icollect [_ {: kind : target} (ipairs (. (M.fields target) :relations))]
                  [[(.. "↳ " (. kind-text kind) " " target) :Comment]])]
      (when (< 0 (length lines))
        (vim.api.nvim_buf_set_extmark buf ns (- (vim.api.nvim_buf_line_count buf) 1) 0
                                      {:virt_lines lines :strict false})))))

;; The rendered values are what a save compares against: only fields edited since are written.
(fn show-lines [buf lines]
  (vim.api.nvim_buf_set_lines buf 0 -1 false lines)
  (tset (. vim.bo buf) :modified false)
  (tset (. vim.b buf) :taskbay_fields_rendered
        (case (pcall M.values lines) (true rendered) rendered)))

(fn save-fields [buf target fields]
  ;; Re-read storage before saving editable fields; preserve unrelated metadata.
  (fields.write (M.values (vim.api.nvim_buf_get_lines buf 0 -1 false))
                (. vim.b buf :taskbay_fields_rendered))
  ;; the merged result, including changes made elsewhere
  (show-lines buf (M.render target (M.fields target)))
  (core.info (.. "Saved fields for " (tasks.label target)))
  (each [_ task-buffer (ipairs (task-buffers target))] (M.decorate task-buffer target))
  (when (< 0 (length (core.workspaces_of target))) (core.changed)))

(fn create-fields-buffer [name target fields]
  (let [buf (acwrite-buffer name)]
    (tset (. vim.b buf) :taskbay_fields_for (identity target))
    (core.on :BufWriteCmd {:buffer buf} #(core.task #(save-fields buf target fields)))
    buf))

(fn show-fields [target]
  (let [fields (M.fields target)
        lines (M.render target fields)
        name (.. "task://fields/" (vim.fn.sha256 (identity target)))
        existing (core.find_buffer name)
        buf (if (< existing 0) (create-fields-buffer name target fields) existing)]
    ;; Re-render saved fields, but keep unsaved buffer edits.
    (when (or (< existing 0) (not (. vim.bo buf :modified))) (show-lines buf lines))
    (tset (. vim.bo buf) :filetype :text)
    (show-buffer buf)
    (when (and (= 1 (. (vim.api.nvim_win_get_cursor 0) 1)) (<= 3 (length lines)))
      (vim.api.nvim_win_set_cursor 0 [3 0]))
    ;; Tab flips back to the Task tab, matching Tab in the Task tab.
    (core.winbar buf "  Fields  ·  :write save  ·  Tab task ")
    (vim.keymap.set :n :<Tab> #(M.close_fields target) {:buffer buf :nowait true :desc "Task Tab"})))

;; A remote draft's fields live on its baseline, which exists once the issue was opened.
(fn stored? [target]
  (or (= :local target.source)
      (let [(_ baseline) (M.paths target)]
        (vim.uv.fs_stat baseline))))

(fn M.open_fields [?target]
  (case (or ?target (core.selected))
    nil (warn-no-task)
    (where target (stored? target)) (core.task #(show-fields target))
    _ (core.info "Open the issue first (Ctrl-o in the import picker); press Tab there for Fields")))

;; Return from Fields to the task's own buffer (opening it through the editor's
;; normal flow when it is not already loaded).
(fn M.close_fields [?target]
  (let [target (assert (or ?target (core.current))
                       "Return to a task with the Task/Fields tabs open")]
    (when (and vim.b.taskbay_fields_for vim.bo.modified)
      (core.info "Unsaved field edits kept; run :write in Fields to save"))
    (case (. (task-buffers target) 1)
      buf (show-buffer buf)
      _ (M.open target))))

;; The Task tab -----------------------------------------------------------------------------------

(fn refresh [target task]
  (each [_ workspace (ipairs (core.workspaces_of target))]
    (core.follow_task workspace task)
    (core.task #(core.refresh workspace))) ; renames the worktree after the title
  (core.changed))

(fn task-info [buf] (. vim.b buf :taskbay_task))
(fn set-task-info [buf info] (tset (. vim.b buf) :taskbay_task info))

;; Point a task buffer's draft info at the renamed or retitled target.
(fn M.retarget [buf values*]
  (let [info (task-info buf)]
    (when info
      (set info.target (vim.tbl_extend :force info.target values*))
      (set-task-info buf info))))

;; Runs work in buf with the BufWritePost rename and refresh suspended; returns pcall's results.
;; A failure must not leave the flag set: later saves would skip rename and refresh.
(fn M.quietly [buf work]
  (tset (. vim.b buf) :taskbay_renaming true)
  (let [(ok err) (pcall vim.api.nvim_buf_call buf work)]
    (tset (. vim.b buf) :taskbay_renaming false)
    (values ok err)))

(fn command-in [buf command]
  (vim.api.nvim_buf_call buf #(vim.cmd command)))

;; Pick up on-disk changes, then write pending buffer edits.
(fn M.save [buf]
  (vim.api.nvim_buf_call buf (fn []
                               (vim.cmd :checktime)
                               (vim.cmd "silent update"))))

(fn draft [buf]
  (assert (vim.api.nvim_buf_is_valid buf) "Task buffer was closed")
  (assert (task-info buf) (.. "Open a task with " (core.key :task) " first")))

(fn rename-saved-buffer [buf path]
  (when (vim.api.nvim_buf_is_valid buf)
    (let [(ok err) (M.quietly buf
                              (fn []
                                (core.rename_buffer buf path)
                                ;; clears "not edited" unless edited meanwhile
                                (when (not (. vim.bo buf :modified)) (vim.cmd "silent write!"))))]
      (when (not ok)
        (core.notify (.. "Cannot save renamed task file: " (tostring err)))))))

;; After a save that changed the title: rename the file, then point the buffer and its draft info
;; at the new name. The buffer keeps its undo history.
(fn follow-rename [buf target]
  (case (tasks.rename target)
    (name _old) (do
                  (set target.task_file name)
                  (M.retarget buf {:task_file name})
                  (let [path (tasks.file target)]
                    (vim.schedule #(rename-saved-buffer buf path)))
                  (core.info (.. "Renamed task file to " name)))))

;; Renamed elsewhere meanwhile (another editor, a sync): write to the task's current file rather
;; than make a second file with its number, which would block creating tasks.
(fn before-write [buf target]
  (let [name (vim.api.nvim_buf_get_name buf)
        (ok path) (pcall tasks.file target)]
    (when (and ok (not= path name) (not (vim.uv.fs_lstat name)))
      (set target.task_file (vim.fs.basename path))
      (M.retarget buf {:task_file target.task_file})
      (core.rename_buffer buf path)
      (core.warn (.. "The task file was renamed to " target.task_file " meanwhile; saved there")))))

(fn after-write [buf target]
  (follow-rename buf target)
  (let [current (fetch target)]
    (set target.title (core.clean current.title))
    (M.retarget buf {:title target.title})
    (refresh target current)
    (M.decorate buf target)
    (each [_ workspace (ipairs (core.workspaces_of target))]
      ;; Only when the agent's copy is stale: a save without changes says nothing.
      (when (and workspace.started (not= workspace.task_sha (core.task_hash current)))
        (let [panel (core.key :panel)]
          (core.info (.. (tasks.label workspace) ": "
                         (if (core.live_job workspace)
                             (.. "the agent still has the old text; R in " panel " restarts with it")
                             (.. "p in " panel " resumes with the new text")))))))))

(fn attach-local-autosave [buf target]
  (let [group (core.buffer_group :taskbay_task_ buf)]
    (core.on :BufWritePre {: group :buffer buf} #(before-write buf target))
    (core.on :BufWritePost {: group :buffer buf}
             #(when (not (. vim.b buf :taskbay_renaming))
                (core.task #(after-write buf target))))))

;; Fetch a remote issue into its draft files. Fails when the draft (buf at changedtick tick, or
;; previous on disk) was edited meanwhile.
(fn fetch-draft [target path baseline buf tick previous]
  (let [issue (fetch target)]
    (assert (or (< buf 0) (= tick (vim.api.nvim_buf_get_changedtick buf)))
            "Draft changed while fetching; no local edits were replaced")
    (assert (= previous (contents path))
            "Draft changed on disk while fetching; no local edits were replaced")
    (core.write path (tasks.text issue.title issue.body))
    ;; The full issue snapshot (labels, assignees, milestone, comments, ...)
    ;; stays in the local baseline: editing or publishing the draft never
    ;; drops information from the original issue.
    (core.write baseline
                (vim.json.encode {: target
                                  :title issue.title
                                  :body (or issue.body "")
                                  :url issue.url
                                  : issue}))))

(fn load-buffer [path info]
  (let [buf (vim.fn.bufadd path)
        options (. vim.bo buf)]
    (vim.fn.bufload buf)
    (set-task-info buf info)
    (set options.buflisted true)
    (set options.filetype :markdown)
    (set options.autoread true)
    (command-in buf :checktime)
    buf))

;; Two tabs: Task (this buffer: title, body, relations) and Fields.
(fn task-winbar [target]
  (let [{: key} core
        driver (tasks.driver target)]
    (if (= :local target.source)
        (.. "  Task  ·  :write save  ·  Tab fields  ·  " (key :revise) " revise  ·  "
            (key :panel) " panel ")
        (.. " " driver.glyph " " driver.title " draft #" target.number
            "  ·  :write save  ·  Tab fields  ·  " (key :publish) " publish  ·  " (key :revise)
            " revise "))))

(fn map-task-keys [buf target]
  (let [keys (. (core.settings) :keys)
        map (fn [lhs rhs opts]
              (vim.keymap.set :n lhs rhs (vim.tbl_extend :force {:buffer buf} opts)))]
    (if (= :local target.source)
        (map keys.publish
             #(core.info (.. "Local tasks save with :write; e in " (core.key :panel)
                             " exports one as a new issue"))
             {:desc "Publish (Drafts Only)"})
        (map keys.publish #(M.publish buf) {:desc "Publish Issue Draft (Confirm)"}))
    ;; Tab flips to the Fields tab; Tab there flips back.
    (map :<Tab> #(M.open_fields target) {:nowait true :desc "Fields Tab"})
    (map keys.revise #(M.agent buf) {:desc "Ask the Agent to Edit Task"})))

(fn confirm-reload [target]
  (core.confirm "Replace local draft"
                (.. "Discard buffer edits and reload " (identity target) " from "
                    (if (= :local target.source) :disk (. (tasks.driver target) :title)) "?")))

(fn open-task [target ?reload]
  (let [(path baseline) (M.paths target)
        local-task (= :local target.source)
        previous (contents path)
        existing (core.find_buffer path)
        tick (and (<= 0 existing) (vim.api.nvim_buf_get_changedtick existing))]
    (when (or (not ?reload) (confirm-reload target))
      (let [fetched (and (not local-task) (or ?reload (not (vim.uv.fs_stat path))))]
        (if local-task (fetch target) ; fails early on a missing or unreadable task file
            fetched (fetch-draft target path baseline existing tick previous))
        (when (and (or ?reload fetched) (<= 0 existing) (vim.api.nvim_buf_is_loaded existing))
          (command-in existing "silent edit!")))
      (let [info (if local-task {: target} (M.read_baseline baseline))]
        (assert (= (identity info.target) (identity target)) "Task identity does not match")
        (set info.target target)
        (let [buf (load-buffer path info)]
          (show-buffer buf true)
          (core.winbar buf (task-winbar target))
          (when local-task (attach-local-autosave buf target))
          (map-task-keys buf target)
          ;; Last: the buffer is fully wired even if its metadata cannot be shown.
          (M.decorate buf target))))))

(fn M.open [?target ?reload]
  (case (or ?target (core.selected))
    target (core.task #(open-task target ?reload))
    _ (warn-no-task)))

;; Field changes made in the Fields tab of a remote draft, compared against the
;; normalised issue snapshot, as the driver's update() changes; nil when the Fields
;; tab has not touched anything. A milestone of "" clears it.
(fn M.field_diffs [?overlay ?issue]
  (when ?overlay
    (let [overlay ?overlay
          issue (or ?issue {})
          ;; The values of list a missing from list b.
          missing (fn [a b]
                    (vim.tbl_filter #(not (vim.tbl_contains (or b []) $)) (or a [])))
          changed (fn [key default]
                    (let [value (or (. overlay key) default)]
                      (when (not= value (or (. issue key) default)) value)))
          diffs {:add_labels (missing overlay.labels issue.labels)
                 :remove_labels (missing issue.labels overlay.labels)
                 :add_assignees (missing overlay.assignees issue.assignees)
                 :remove_assignees (missing issue.assignees overlay.assignees)
                 :milestone (changed :milestone "")
                 :state (if (changed :state :open) overlay.state)}
          listed (+ (length diffs.add_labels) (length diffs.remove_labels)
                    (length diffs.add_assignees) (length diffs.remove_assignees))]
      (when (or (< 0 listed) diffs.milestone diffs.state) diffs))))

;; Human summary of a field diff for the publish confirmation.
(fn M.field_changes [diffs]
  (let [changes []]
    (each [_ [key prefix] (ipairs [[:add_labels "+label "]
                                   [:remove_labels "-label "]
                                   [:add_assignees "+assignee "]
                                   [:remove_assignees "-assignee "]])]
      (each [_ value (ipairs (or (. diffs key) []))]
        (table.insert changes (.. prefix value))))
    (when diffs.milestone
      (table.insert changes (.. "milestone " (if (= "" diffs.milestone) "(none)" diffs.milestone))))
    (when diffs.state (table.insert changes (.. "state " diffs.state)))
    changes))

(fn publish-prompt [target ?diffs]
  (.. "Publish this draft to " (identity target) "?"
      (if ?diffs (.. "\nFields: " (table.concat (M.field_changes ?diffs) ", ")) "")))

;; Send title, body and field changes to the tracker and record them in the baseline.
;; fields-saved: the baseline as confirmed.
(fn send-draft [buf info baseline fields-saved title body ?diffs]
  (fn record []
    (set info.title title)
    (set info.body body)
    ;; Fields saved while the update ran are newer than the ones sent: they stay for the next publish.
    (when (not= fields-saved (contents baseline))
      (set info.fields (. (M.read_baseline baseline) :fields)))
    (core.write baseline (vim.json.encode info))
    (when (vim.api.nvim_buf_is_valid buf) (set-task-info buf info)))
  (case (pcall tasks.update info.target title body ?diffs)
    (false err) (let [now (fetch info.target)]
                  ;; Part of the update may have arrived (gh edits the text and changes the state in
                  ;; separate calls). Record what did, keeping the fields, so a retry sends the rest.
                  (when (and (= title now.title) (= body (or now.body ""))) (record))
                  (error err 0)))
  (set info.issue (vim.tbl_extend :force (or info.issue {}) {: title : body}))
  (when info.fields
    (each [_ key (ipairs [:labels :assignees :milestone :state :relations])]
      (tset info.issue key (. info.fields key))))
  (set info.fields nil) ; pushed; the next Fields edit starts from the current issue
  (record))

(fn publish-draft [buf]
  (let [info (draft buf)
        {: target} info]
    (assert (not= :local target.source) "Local tasks save with :write; there is nothing to publish")
    (let [(path baseline) (M.paths target)]
      ;; Fields edited after this buffer was opened live in the baseline; pick
      ;; them (and the current snapshot reference) up before diffing.
      (when (vim.uv.fs_stat baseline)
        (let [fresh (M.read_baseline baseline)]
          (set info.issue (or fresh.issue info.issue))
          (set info.fields fresh.fields)))
      (M.save buf)
      (let [{: title : body} (tasks.parse (vim.api.nvim_buf_get_lines buf 0 -1 false))
            diffs (M.field_diffs info.fields info.issue)
            publish (if diffs "Publish title, body and fields" "Publish title and body")
            saved (read path)
            ;; Fields saved during the confirmation live in the baseline; they must not be published
            ;; stale or overwritten below.
            fields-saved (contents baseline)]
        (when (core.confirm publish (publish-prompt target diffs))
          (let [current (fetch target)]
            (assert (and (= info.title current.title) (= info.body (or current.body "")))
                    (.. "Issue changed on " (. (tasks.driver target) :title)
                        "; publishing was blocked. Review it and use :TaskbayReload before retrying")))
          (assert (and (vim.api.nvim_buf_is_valid buf) (not (. vim.bo buf :modified))
                       (= saved (read path)) (= fields-saved (contents baseline)))
                  "Draft changed during confirmation; review it and publish again")
          (send-draft buf info baseline fields-saved title body diffs)
          (refresh target {: title : body})
          (core.info (.. "Published " (identity target))))))))

(fn M.publish [?buf]
  (let [buf (or ?buf (vim.api.nvim_get_current_buf))]
    (core.task #(core.serial publishing buf "Issue draft is already being published"
                             #(publish-draft buf)))))

(fn revision-prompt [target request]
  (.. (if (= :local target.source) "Edit only the local task file at "
          "Edit only the local issue draft at ")
      (vim.json.encode (pick-values 1 (M.paths target))) " for " (identity target)
      ". The first line is a '# Title' heading, followed by a blank line "
      "and the Markdown task body. Read the existing file first. Do not publish the issue, "
      "run issue tracker commands (gh, glab, ...), change other repository files, or delegate this task. "
      "Leave the revised draft for human review in Neovim.\nRequested revision:\n" request))

(fn ask-revision [buf]
  (let [{: target} (draft buf)
        workspace (core.current)]
    (when (not (and workspace (= (identity workspace) (identity target))))
      (error (if (< 0 (length (core.workspaces_of target)))
                 (.. "Switch to this task's tab first (Enter in " (core.key :panel) ")")
                 (.. "Start this task from " (core.key :panel) " first"))
             0))
    (let [job (core.live_job workspace)]
      (assert job (.. "Start the agent first (" (core.key :agent) ")"))
      (when (core.prompting job)
        (core.show workspace)
        (error "The agent is asking a question in its terminal; answer it first" 0))
      (let [request (core.input "How should the agent revise this task? " "")]
        (if (or (not request) (= "" (vim.trim request)))
            (core.warn "No revision request entered; nothing was sent to the agent")
            (do
              (draft buf)
              (assert (= job (core.live_job workspace))
                      "The task's agent stopped; no request was sent")
              (M.save buf)
              (assert (core.paste workspace (revision-prompt target request))
                      "The agent is busy with a question or has stopped; nothing was sent")
              (core.show workspace)
              (core.info "Draft revision pasted into the agent; press Enter there to submit")))))))

(fn M.agent [?buf]
  (let [buf (or ?buf (vim.api.nvim_get_current_buf))]
    (core.task #(ask-revision buf))))

(fn M.compose [repo ?on-created]
  (let [name (string.format "task://new/%d" (vim.uv.hrtime))
        buf (acwrite-buffer name)
        options (. vim.bo buf)]
    (set options.filetype :markdown)
    ;; New tasks start with an Actions checklist: the agent works through and keeps it current.
    (vim.api.nvim_buf_set_lines buf 0 -1 false ["# " "" "## Actions" "" "- [ ] "])
    (core.code_window)
    (vim.api.nvim_win_set_buf 0 buf)
    (core.winbar buf (.. "  New task  ·  :write creates  ·  " (core.key :panel) " starts "))
    (var write nil)
    (fn create [event]
      (when (not= name event.match)
        (vim.api.nvim_buf_set_name buf name)
        (error "Use :write without a filename; the task filename is allocated automatically"))
      (let [task (tasks.parse (vim.api.nvim_buf_get_lines buf 0 -1 false))
            target (tasks.create repo task.title task.body)]
        (vim.api.nvim_del_autocmd write)
        (set options.buftype "")
        (core.rename_buffer buf (tasks.file target))
        (command-in buf "silent edit!")
        (M.open target)
        (core.info (.. "Created " (tasks.label target)))
        ((. (require :taskbay.ui) :task_created) target)
        ;; After the write: Neovim puts back the window BufWriteCmd started in once it returns.
        (when ?on-created (vim.schedule #(?on-created target)))))
    (set write (core.on :BufWriteCmd {:buffer buf} (fn [event] (core.task #(create event)))))
    (vim.api.nvim_win_set_cursor 0 [1 2])
    (vim.schedule #(when (= buf (vim.api.nvim_get_current_buf)) (vim.cmd :startinsert!)))))

M
