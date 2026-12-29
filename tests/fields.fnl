;; Run: make test T=fields
(local T ((require :lib) {:name :fields :settings {:remote_enabled true}}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local {: temp : messages : await} T)
(T.root (.. temp "/repo"))
(var choice :Cancel)
(set core.choose #choice)

(local remote {:title "Tracked issue"
               :body "Upstream body"
               :url "https://github.com/test/repo/issues/42"
               :state :OPEN ; gh reports state in capitals
               :milestone {:title :v1}
               :labels [{:name :bug} {:name :cli}]
               :assignees [{:login :jacob}]
               :comments [{:author {:login :kate} :body "Original comment"}]
               :createdAt "2025-01-01T00:00:00Z"
               :updatedAt "2025-01-02T00:00:00Z"
               :projectItems {:id :PVT_1}})
(local original-run core.run)
(var edits [])
(set core.run
     (fn [argv cwd optional stdin]
       (if (not= :gh (. argv 1))
           (original-run argv cwd optional stdin)
           (= :repo (. argv 2))
           {:code 0
            :stdout (vim.json.encode {:nameWithOwner :test/repo
                                      :url "https://github.com/test/repo"
                                      :defaultBranchRef {:name :main}})}
           (= :view (. argv 3))
           {:code 0 :stdout (vim.json.encode remote)}
           (do
             (assert (vim.tbl_contains [:edit :close :reopen] (. argv 3)) (vim.inspect argv))
             (table.insert edits {: argv :body stdin})
             {:code 0 :stdout :updated}))))

(fn last-message? [text] (T.has (. messages (length messages)) text))
(fn set-lines [lines] (vim.api.nvim_buf_set_lines 0 0 -1 false lines))
(fn settle [] (await #nil))

(fn press-tab []
  (vim.api.nvim_feedkeys (vim.api.nvim_replace_termcodes :<Tab> true false true) :x false))

(fn baseline []
  (vim.json.decode (table.concat (vim.fn.readfile (.. temp "/state/issue-drafts/"
                                                      (vim.fn.sha256 "github.com/test/repo#42")
                                                      "/baseline.json"))
                                 "\n")))

(T.create_repository :repo {:code.txt [:Original]})
(T.case "minimal task view, sidecar edits, snapshot intact, publish diffs"
  (fn []
    (local repo (await #(core.repository (.. temp "/repo"))))

    ;; A local task whose sidecar carries an imported-style snapshot and a custom key.
    (local task (tasks.create repo "Minimal task" "Markdown body only."))
    (tasks.set_meta task {:labels [:bug]
                          :assignees [:jacob]
                          :milestone :v1
                          :state :open
                          :relations []
                          :origin "github.com/test/repo#42"
                          :details {:author :jacob
                                    :created_at remote.createdAt
                                    :updated_at remote.updatedAt
                                    :comments 1}
                          :issue {:url remote.url
                                  :author {:login :jacob}
                                  :labels [{:name :bug}]
                                  :comments [{:body "Original comment"}]
                                  :createdAt remote.createdAt
                                  :updatedAt remote.updatedAt}
                          :custom_note "keep me"})
    (fn render [values*] (table.concat (editor.render task values*) "\n"))
    (fn fields-shown? [] (= (tasks.identity task) vim.b.taskbay_fields_for))

    ;; Render: editable keys up top, read-only metadata below, no snapshot dump.
    (let [text (render (editor.fields task))]
      (each [_ needle (ipairs ["# Fields — repo/1" "labels: bug" "assignees: jacob"
                               "milestone: v1" "state: open" "blocked-by:"
                               "origin: github.com/test/repo#42" "author: jacob"
                               "created_at: 2025-01-01"])]
        (assert (T.has text needle) (.. "Fields render missing '" needle "':\n" text)))
      (assert (not (T.has text "Original comment"))
              "The fields tab shows counts, not comment bodies"))
    (assert (not (T.has (render {:labels [] :assignees [] :state :open :relations [] :readonly {}})
                        "read only"))
            "Omit empty read-only section when no metadata exists")
    ;; A sidecar imported before the tracker drivers has only GitHub's raw issue.
    (let [legacy (tasks.get_meta task)]
      (set legacy.details nil)
      (tasks.set_meta task legacy))
    (let [text (render (editor.fields task))]
      (assert (and (T.has text "author: jacob") (T.has text "created_at: 2025-01-01")) text))
    ;; A hand-edited sidecar with values of the wrong type falls back to defaults.
    (let [path (tasks.meta_path task)
          saved (vim.fn.readfile path)]
      (vim.fn.writefile [(vim.json.encode {:labels :bug
                                           :assignees vim.NIL
                                           :milestone 5
                                           :state vim.NIL
                                           :relations [{:kind :relates_to :target "#2"}
                                                       {:kind :blocks}
                                                       :x
                                                       {:kind :blocks :target "#3"}]})]
                        path)
      (let [odd (editor.fields task)]
        (assert (and (= 0 (length odd.labels)) (= 0 (length odd.assignees)) (= nil odd.milestone)
                     (= :open odd.state) (= 1 (length odd.relations))
                     (= "#3" (. odd.relations 1 :target)))
                (vim.inspect odd)))
      (editor.decorate (vim.api.nvim_create_buf false true) task)
      (vim.fn.writefile saved path))

    ;; Parsing: keys map to kinds; unknown shapes fail loudly.
    (local parsed (editor.values ["labels: ui, bug" "assignees: kate" "milestone:" "state: closed"
                                  "relates: repo/2-other"
                                  "blocks: github.com/test/repo#9, local:/x#3" "blocked-by:"
                                  "duplicate-of: #7" "---  read only"
                                  "origin: github.com/test/repo#42"]))
    (assert (and (= :ui (. parsed.labels 1)) (= :bug (. parsed.labels 2))
                 (= 1 (length parsed.assignees)) (= nil parsed.milestone) (= :closed parsed.state))
            "Edited values must round-trip")
    (local [first second third fourth] parsed.relations)
    (assert (= 4 (length parsed.relations)) (vim.inspect parsed.relations))
    (assert (and (= :relates first.kind) (= :repo/2-other first.target)))
    (assert (and (= :blocks second.kind) (= :blocks third.kind) (= "local:/x#3" third.target)))
    (assert (and (= :duplicate_of fourth.kind) (= "#7" fourth.target)))
    (fn parse-error [line]
      (let [(_ err) (pcall editor.values [line])] (tostring err)))
    (let [err (parse-error :wat)] (assert (T.has err "key: values") err))
    (let [err (parse-error "state: Archived")] (assert (T.has err "open or closed") err))
    (let [err (parse-error "mood: fine")] (assert (T.has err "Unknown editable field") err))

    ;; The Fields tab: open, edit, :write. Sidecar gets the edits; snapshot,
    ;; custom keys and Markdown stay put; the Task buffer shows relations.
    (editor.open task)
    (local task-buf (vim.api.nvim_get_current_buf))
    (fn task-shown? [] (= task-buf (vim.api.nvim_get_current_buf)))
    (await #(editor.open_fields task))
    (assert (fields-shown?) "The fields buffer records its task")
    (assert (= 3 (. (vim.api.nvim_win_get_cursor 0) 1))
            "Fields opens with cursor on the first editable field")
    ;; Tab flips between Task and Fields from both sides; leaving to a plain buffer clears the
    ;; Taskbay winbar.
    (press-tab)
    (assert (and (task-shown?) (T.has vim.wo.winbar :Task))
            "Tab in Fields returns to the Task tab with its winbar")
    (local plain (vim.api.nvim_create_buf true false))
    (vim.api.nvim_set_current_buf plain)
    (assert (= "" vim.wo.winbar) "Switching to a regular buffer must not keep Taskbay's winbar")
    (vim.api.nvim_set_current_buf task-buf)
    (assert (T.has vim.wo.winbar :Task) "Returning to the Task buffer restores its winbar")
    (vim.api.nvim_buf_delete plain {:force true})
    (press-tab)
    (assert (vim.wait 2000 fields-shown? 10) "Tab in the Task tab opens Fields")
    (vim.api.nvim_buf_set_lines 0 2 3 false ["labels: bug, draft"])
    (local before-close (length messages))
    (press-tab)
    (assert (and (task-shown?) (< before-close (length messages))
                 (last-message? "Unsaved field edits kept"))
            "Leaving modified Fields warns that edits are unsaved")
    (press-tab)
    (assert (vim.wait 2000 fields-shown? 10))
    (set-lines [(.. "# Fields — " (tasks.label task)) ""
                "labels: bug, ui" "assignees: kate" "milestone: v1" "state: open"
                "relates: repo/2-fix-kitty-clip" "blocked-by: github.com/test/repo#9"
                "---  read only" "origin: github.com/test/repo#42" "author: jacob" "comments: 1"])
    (vim.cmd "silent write")
    (await (fn []
             (let [saved (tasks.get_meta task)]
               (assert (and (= :ui (. saved.labels 2)) (= :kate (. saved.assignees 1)))
                       (vim.inspect saved))
               (assert (and (= "keep me" saved.custom_note)
                            (= "Original comment" (. saved.issue.comments 1 :body)))
                       "Fields edits must not drop the snapshot or custom keys")
               (assert (and (= :relates (. saved.relations 1 :kind))
                            (= :blocked_by (. saved.relations 2 :kind)))
                       (vim.inspect saved.relations)))))
    (await #(editor.open_fields task))
    (assert (T.has (T.text) "labels: bug, ui") "Reopening renders the saved fields")
    (local decoration
           (vim.api.nvim_buf_get_extmarks task-buf
                                          (vim.api.nvim_create_namespace :taskbay_relations)
                                          0 -1 {:details true}))
    (assert (= 1 (length decoration)) "The Task buffer must show one relation block")
    (local shown (icollect [_ line (ipairs (. decoration 1 4 :virt_lines))]
                   (table.concat (icollect [_ segment (ipairs line)] (or (. segment 1) "")))))
    (assert (= 2 (length shown)) (vim.inspect shown))
    (assert (and (T.has (. shown 1) "relates to repo/2-fix-kitty-clip")
                 (T.has (. shown 2) "blocked by github.com/test/repo#9"))
            (.. "Relations must render with their kind text, in saved order: "
                (vim.inspect shown)))
    (vim.api.nvim_buf_call task-buf (fn []
                                      (vim.fn.append "$" "One more line")
                                      (vim.cmd "silent write")))
    (assert (vim.wait 3000
                      #(let [ns (vim.api.nvim_create_namespace :taskbay_relations)
                             [[_ row]] (vim.api.nvim_buf_get_extmarks task-buf ns 0 -1 {})]
                         (= row (- (vim.api.nvim_buf_line_count task-buf) 1))) 10)
            "Relations stay under the last line")

    ;; GitHub draft: Fields edits overlay the baseline; publish pushes only diffs.
    (local target {:source :github :host :github.com :repo :test/repo :number 42 :path temp})
    (fn draft-shown? [] (= 42 (?. vim.b.taskbay_task :target :number)))
    (editor.open target)
    (settle)
    (await #(editor.open_fields target))
    (assert (T.has (T.text) "labels: bug, cli")
            "The draft's Fields tab shows the issue's current labels")
    (set-lines [(.. "# Fields — " (tasks.label target)) ""
                "labels: bug, ui" "assignees: jacob, kate" "milestone: v1" "state: closed"
                "relates:" "blocks: repo/3-third" "blocked-by:" "duplicate-of:"
                "---  read only" "origin: github.com/test/repo#42" "comments: 1"])
    (vim.cmd "silent write")
    (await (fn []
             (let [base (baseline)
                   labels base.issue.raw.labels]
               (assert (and (= :ui (. base.fields.labels 2)) (= :closed base.fields.state))
                       (vim.inspect base.fields))
               (assert (and (= :bug (. labels 1 :name)) (= :cli (. labels 2 :name)))
                       "The overlay must never rewrite or drop the issue snapshot")
               (assert (= 0 (length edits)) "Saving Fields locally must not touch GitHub"))))
    (assert (= nil (editor.field_diffs nil remote)) "No overlay means no field diffs")
    (local diffs (let [base (baseline)] (editor.field_diffs base.fields base.issue)))
    (assert (and diffs (= :ui (. diffs.add_labels 1)) (= :cli (. diffs.remove_labels 1))
                 (= :kate (. diffs.add_assignees 1)) (= 0 (length diffs.remove_assignees))
                 (= :closed diffs.state) (= nil diffs.milestone))
            (.. "Only real changes become gh flags: " (vim.inspect diffs)))
    (local summary (table.concat (or (editor.field_changes diffs) []) ", "))
    (assert (T.has summary "+label ui") (.. "Unexpected field-change summary: " summary))

    ;; Publish pushes title, body and the field diffs, then clears the overlay.
    (await (fn []
             ;; back to the Task tab; publish acts on the task buffer
             (editor.close_fields target)
             (assert (draft-shown?) "Tab returns to the Task tab")
             (let [name (vim.api.nvim_buf_get_name 0)]
               (assert (or (not (T.has name "%.md$")) (= 1 (vim.fn.filereadable name)))
                       "The task buffer exists"))))
    (set choice "Publish title, body and fields")
    (editor.publish (vim.api.nvim_get_current_buf))
    (settle)
    ;; gh issue edit has no state flag: the state change is a separate gh issue close.
    (assert (and (= 2 (length edits)) (= :close (. edits 2 :argv 3)) (= :42 (. edits 2 :argv 4)))
            (vim.inspect edits))
    (local edit (. edits 1 :argv))
    (fn passed? [flag] (vim.tbl_contains (. edits 1 :argv) flag))
    (assert (and (passed? :--title) (= "Upstream body" (. edits 1 :body))) (vim.inspect edit))
    (assert (and (passed? :--add-label) (passed? :ui)) (vim.inspect edit))
    (assert (and (passed? :--remove-label) (passed? :cli)) (vim.inspect edit))
    (assert (and (passed? :--add-assignee) (passed? :kate)) (vim.inspect edit))
    (assert (not (passed? :--state)) (vim.inspect edit))
    (assert (and (not (passed? :--remove-assignee)) (not (passed? :--milestone)))
            "Unchanged fields must not be pushed")
    (let [base (baseline)]
      (assert (= nil base.fields) "A successful publish clears the fields overlay")
      (assert (and (= :bug (. base.issue.raw.labels 1 :name))
                   (= "Original comment" (. base.issue.raw.comments 1 :body)))
              "Publish must keep the original snapshot intact"))

    ;; Edge cases: no task, no baseline yet, untouched fields, removed assignees,
    ;; reloading a loaded draft and returning to a draft that is not loaded.
    (vim.cmd.tabnew)
    (editor.open)
    (assert (last-message? "Choose a task in Space a w first"))
    (editor.open_fields (vim.tbl_extend :force target {:number 99}))
    (assert (last-message? "Open the issue first") "GitHub fields need the draft's baseline")
    (assert (= nil (editor.field_diffs {} {})) "Untouched fields produce no gh flags")
    (set edits [])
    (assert (= "milestone (none)" (. (editor.field_changes {:milestone ""}) 1))
            "A cleared milestone reads as none")
    (await #(tasks.update target :T :B {:milestone "" :state :open}))
    (assert (and (passed? :--remove-milestone) (not (passed? :--milestone))
                 (= :reopen (. edits 2 :argv 3)))
            (.. "A cleared milestone and a reopened state use gh's own commands: "
                (vim.inspect edits)))
    (set edits [])
    (await #(tasks.update target :T :B {:remove_assignees [:jacob]}))
    (assert (passed? :--remove-assignee) (vim.inspect edits))
    (editor.open target)
    (settle)
    (set choice "Replace local draft")
    (editor.open target true)
    (settle)
    (assert (draft-shown?) "Reload keeps the draft open")
    (vim.cmd "silent! %bwipeout!")
    (editor.close_fields target)
    (settle)
    (assert (draft-shown?) "Closing Fields reopens an unloaded draft")
    ;; Saving a task's fields refreshes its workspace row.
    (var refreshed false)
    (local restore-changed (T.stub core :changed #(set refreshed true)))
    (set core.workspaces.probe (vim.deepcopy task))
    (await #(editor.open_fields task))
    (vim.cmd "silent write")
    (assert (vim.wait 3000 #refreshed 10) "Saving fields refreshes the task's workspace")
    (set core.workspaces.probe nil)
    (restore-changed)))

(T.done (.. "taskbay fields: minimal task view, sidecar edits, snapshot intact, publish diffs "
            "passed"))
