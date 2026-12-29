(local T ((require :lib) {:name :fields}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local ui (require :taskbay.ui))

;; #7: switching away from the Fields tab and back keeps its unsaved edits.
;; #8: saving Fields reads every line, also when the header is gone and labels is line 1.
;; #66: saving a Fields buffer writes only the fields edited in it; metadata changed meanwhile
;; (a sync, another editor) is kept, and the buffer shows the merged result.
(T.issue :7-8-66
  (fn []
    (local api vim.api)
    (local repository (T.open_repository))

    ;; Open the Fields of a new task; returns its target.
    (fn open-fields [title ?meta]
      (let [target (vim.tbl_extend :force (tasks.create repository title)
                                   {:task_root repository.root :path repository.root})]
        (when ?meta (tasks.set_meta target ?meta))
        (editor.open_fields target)
        (assert (T.fields_shown))
        target))

    (fn row-of [field]
      (let [lines (api.nvim_buf_get_lines 0 0 -1 false)
            row (accumulate [found nil index line (ipairs lines) &until found]
                  (when (vim.startswith line (.. field ":")) index))]
        (assert row (.. "Fields must show " field ": " (vim.inspect lines)))))

    (T.case "unsaved Fields edits survive reopening"
      (fn []
        (let [target (open-fields "Unsaved edits")]
          (let [buf (api.nvim_get_current_buf)
                row (row-of :labels)]
            (api.nvim_buf_set_lines buf (- row 1) row false ["labels: bug"])
            (vim.cmd.enew)
            (editor.open_fields target)
            (assert (T.fields_shown))
            (assert (= buf (api.nvim_get_current_buf)))
            (assert (= "labels: bug" (. (api.nvim_buf_get_lines buf (- row 1) row false) 1))
                    "The edit must be kept")
            (assert (. vim.bo buf :modified) "The buffer must still be marked modified")))))

    (T.case "a Fields buffer cut down to one line, unsaved, reopens"
      (fn []
        (let [target (open-fields "Short")]
          (api.nvim_buf_set_lines 0 0 -1 false ["labels: bug"])
          (vim.cmd.enew)
          (set T.messages [])
          (editor.open_fields target)
          (assert (and (T.fields_shown) (= "" (T.said))) (T.said))
          (assert (= "labels: bug" (api.nvim_get_current_line)))
          (set vim.bo.modified false))))

    (T.case "labels on line 1 are saved"
      (fn []
        (let [target (open-fields "First line")]
          (api.nvim_buf_set_lines 0 0 (row-of :labels) false ["labels: bug"])
          (vim.cmd "silent write")
          (assert (vim.wait 3000 #(T.notified "Saved fields") 10) (T.said))
          (let [meta (tasks.get_meta target)]
            (assert (vim.deep_equal meta.labels [:bug]) (vim.inspect meta))))))

    (T.case "a stale Fields buffer does not revert newer metadata"
      (fn []
        (local target (open-fields "Stale save" {:labels [:triage] :custom :kept}))
        (local buf (api.nvim_get_current_buf))
        (let [meta (tasks.get_meta target)]
          (set meta.labels [:triage :p1]) ; written elsewhere while the buffer is open
          (tasks.set_meta target meta))
        (let [row (row-of :state)] (api.nvim_buf_set_lines buf (- row 1) row false ["state: closed"]))
        (vim.cmd "silent write")
        (assert (vim.wait 3000 #(= :closed (. (tasks.get_meta target) :state)) 10)
                (T.said))
        (let [meta (tasks.get_meta target)]
          (assert (and (vim.deep_equal meta.labels [:triage :p1]) (= :kept meta.custom))
                  (vim.inspect meta)))
        (let [text (T.text)]
          (assert (and (text:find "labels: triage, p1" 1 true) (not (. vim.bo buf :modified))) text))))))

;; #16: when publishing changes the text and the state, and only the state change fails, a retry
;; publishes the remaining state change instead of reporting "Issue changed".
(T.issue 16
  (fn []
    (T.configure {:remote_enabled true})
    (local api vim.api)
    (local remote {:number 42
                   :title :Original
                   :body :Body
                   :url "https://github.com/test/repo/issues/42"
                   :state :OPEN
                   :labels []
                   :assignees []
                   :comments []})
    (var fail-close true)

    (rawset core :run
            (fn [argv _ _ ?stdin]
              (assert (= :gh (. argv 1)) (vim.inspect argv))
              (case (. argv 3)
                :view {:code 0 :stdout (vim.json.encode remote)}
                :edit (do
                        (each [index arg (ipairs argv)]
                          (when (= :--title arg) (set remote.title (. argv (+ index 1)))))
                        (set remote.body (or ?stdin remote.body))
                        {:code 0 :stdout ""})
                :close (do
                         (when fail-close (error "gh issue close failed" 0))
                         (set remote.state :CLOSED)
                         {:code 0 :stdout ""})
                _ (error (.. "Unexpected gh call: " (vim.inspect argv))))))

    (local target {:id :draft
                   :source :github
                   :host :github.com
                   :repo :test/repo
                   :number 42
                   :path T.temp})
    (tset core.workspaces target.id target)
    (set vim.t.taskbay_workspace target.id)

    (fn wait-notified [text]
      (assert (vim.wait 3000 #(T.notified text) 10) (table.concat T.messages "\n")))

    (fn publish [draft]
      (T.choose [{:answer "Publish title, body and fields"}])
      (editor.publish draft))

    (T.case "retry after a failed state change"
      (fn []
        (editor.open target)
        (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10) (table.concat T.messages "\n"))
        (let [draft (api.nvim_get_current_buf)]
          (api.nvim_buf_set_lines draft 0 1 false ["# New title"])
          (editor.open_fields target)
          (assert (T.fields_shown))
          (each [index line (ipairs (api.nvim_buf_get_lines 0 0 -1 false))]
            (when (line:match "^state:")
              (api.nvim_buf_set_lines 0 (- index 1) index false ["state: closed"])))
          (vim.cmd "silent write")
          (wait-notified "Saved fields")
          (api.nvim_set_current_buf draft)
          (publish draft)
          (wait-notified "gh issue close failed")
          (assert (and (= "New title" remote.title) (= :OPEN remote.state)))
          (set fail-close false)
          (publish draft)
          (wait-notified :Published)
          (assert (= :CLOSED remote.state) "The retry must close the issue"))))))

;; #29: opening Fields from the panel while the agent window is focused opens it beside the agent.
(T.issue 29
  (fn []
    (local repository (T.open_repository))

    (T.case "Fields opens beside the agent window"
      (fn []
        (local workspace (T.prepare repository "Pinned Fields"))
        (core.open workspace)
        (local job (T.job workspace))
        (core.show workspace)
        (vim.cmd.stopinsert)
        (local agent-win (vim.api.nvim_get_current_win))
        (assert (= job.buf (vim.api.nvim_win_get_buf agent-win)))

        (ui.dashboard)
        (assert (vim.wait 3000 #(< 3 (vim.api.nvim_buf_line_count 0)) 10))
        (vim.api.nvim_win_set_cursor 0 [4 0])
        (vim.fn.feedkeys :f :xt)
        (assert (T.fields_shown)
                (.. "Fields must open from the panel: " (table.concat T.messages "\n")))
        (local fields-win (vim.api.nvim_get_current_win))
        (assert (and (not= fields-win agent-win) (= job.buf (vim.api.nvim_win_get_buf agent-win)))
                "The agent terminal window must keep its buffer")

        ;; Reopening Fields from the agent window focuses the existing Fields window rather than
        ;; opening another split.
        (local wins-before (length (vim.api.nvim_tabpage_list_wins 0)))
        (vim.api.nvim_set_current_win agent-win)
        (editor.open_fields workspace)
        (assert (and (= fields-win (vim.api.nvim_get_current_win))
                     (= wins-before (length (vim.api.nvim_tabpage_list_wins 0))))
                "Reopening Fields must reuse its existing window")

        ;; Returning from Fields when the Task buffer is not loaded opens it cleanly, and when loaded
        ;; focuses it.
        (vim.api.nvim_set_current_win agent-win)
        (editor.close_fields workspace)
        (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10))
        (local task-buf (vim.api.nvim_get_current_buf))
        (vim.api.nvim_set_current_win agent-win)
        (editor.close_fields workspace)
        (assert (= task-buf (vim.api.nvim_win_get_buf 0)))))))

;; #42: the next field edit must compare against published values, not the original snapshot.
(T.issue 42
  (fn []
    (T.configure {:remote_enabled true})
    (local same? vim.deep_equal)
    (local issue {:title :Issue
                  :body :Body
                  :labels [:bug]
                  :assignees [:alice]
                  :milestone :v1
                  :state :open
                  :raw {:labels [{:name :bug}] :comments [{:body "Original comment"}]}})
    (local original (vim.deepcopy issue.raw))
    (local updates [])
    (local target {:source :probe42 :host :test :repo :team/repo :number 42 :path T.temp})

    (fn update-list [list add remove]
      (vim.list_extend list add)
      (vim.tbl_filter #(not (vim.tbl_contains remove $)) list))

    (fn update [_ title body ?changes]
      (set issue.title title)
      (set issue.body body)
      (table.insert updates (vim.deepcopy (or ?changes {})))
      (case ?changes
        changes
        (do
          (set issue.labels (update-list issue.labels changes.add_labels changes.remove_labels))
          (set issue.assignees
               (update-list issue.assignees changes.add_assignees changes.remove_assignees))
          (when changes.milestone
            (set issue.milestone (if (not= "" changes.milestone) changes.milestone)))
          (when changes.state (set issue.state changes.state)))))

    (tset package.loaded :taskbay.remotes.probe42
          {:title :Probe :glyph :P :get #(vim.deepcopy issue) : update})

    (fn save-fields [lines]
      (editor.open_fields target)
      (assert vim.b.taskbay_fields_for (table.concat T.messages "\n"))
      (vim.api.nvim_buf_set_lines 0 0 -1 false lines)
      (vim.cmd "silent write")
      (editor.close_fields target))

    (fn open-values []
      (editor.open_fields target)
      (editor.values (vim.api.nvim_buf_get_lines 0 0 -1 false)))

    (fn publish [action]
      (T.choose [{:answer action}])
      (let [before (length updates)]
        (editor.publish)
        (assert (= (+ before 1) (length updates)) (table.concat T.messages "\n"))))

    (fn baseline []
      (let [(_ path) (editor.paths target)]
        (core.read_json path)))

    (T.case "reopening and removing published fields"
      (fn []
        (editor.open target)
        (save-fields ["labels: bug, ui"
                      "assignees: alice, bob"
                      "milestone: v2"
                      "state: closed"
                      "blocks: team/repo#7"])
        (publish "Publish title, body and fields")
        (assert (and (same? issue.labels [:bug :ui]) (same? issue.assignees [:alice :bob])))
        (assert (and (= :v2 issue.milestone) (= :closed issue.state)))
        (let [reopened (open-values)
              [relation] reopened.relations]
          (assert (and (same? reopened.labels issue.labels)
                       (same? reopened.assignees issue.assignees)))
          (assert (and (= :v2 reopened.milestone) (= :closed reopened.state)) (vim.inspect reopened))
          (assert (and (= :blocks relation.kind) (= "team/repo#7" relation.target))
                  "Local-only relations must survive publication"))
        (save-fields ["labels: bug"
                      "assignees: alice"
                      "milestone:"
                      "state: open"
                      "blocks: team/repo#7"])
        (publish "Publish title, body and fields")
        (let [{: remove_labels : remove_assignees : milestone : state} (. updates 2)]
          (assert (and (= :ui (. remove_labels 1)) (= :bob (. remove_assignees 1))))
          (assert (and (= "" milestone) (= :open state))))
        (assert (and (same? issue.labels [:bug]) (same? issue.assignees [:alice])))
        (assert (and (= nil issue.milestone) (= :open issue.state)))
        (let [base (baseline)]
          (assert (and (= nil base.fields) (same? base.issue.raw original))
                  "Advance editable fields without changing the original raw snapshot"))))

    (T.case "text-only publication retains the current field baseline"
      (fn []
        (vim.api.nvim_buf_set_lines 0 0 1 false ["# Updated title"])
        (publish "Publish title and body")
        (let [current (open-values)
              base (baseline)]
          (assert (and (same? current.labels issue.labels) (same? current.assignees issue.assignees)))
          (assert (and (= nil current.milestone)
                       (= :open current.state)
                       (= 1 (length current.relations))))
          (assert (and (= "Updated title" base.issue.title) (same? base.issue.raw original))))))))

(T.issue :odd-values
  (fn []
    (local repository (T.open_repository))
    (local store (require :taskbay.store))
    (local editor (require :taskbay.editor))
    (local core (require :taskbay.core))
    (local github (require :taskbay.remotes.github))

    (T.case "line breaks and unknown states in a sidecar do not keep Fields from opening"
      (fn []
        (let [task (store.create repository :Odd)]
          (store.set_meta task {:labels ["two\nlines"] :milestone "v\n1" :state "\nnull" :origin "x\ny"})
          (let [lines (editor.render task (editor.fields task))]
            (assert (not (T.has (table.concat lines) "\n")) (vim.inspect lines))
            (assert (= :open (. (editor.values lines) :state)))))))

    (T.case "a comma belongs to its label"
      (fn []
        (let [task (store.create repository :Comma)
              fields {:labels ["a, b" :c "say \"hi\""] :assignees [] :milestone "1, final" :state :open
                      :relations []}]
          (store.set_meta task fields)
          (assert (vim.deep_equal fields (editor.values (editor.render task (editor.fields task))))))
        (var given nil)
        (T.stub core :run (fn [argv]
                            (set given argv)
                            {:stdout ""}))
        (github.update {:host :github.com :repo :o/r :number 1} :t :b
                       {:remove_labels ["a, b"] :add_labels ["say \"hi\"" :c]})
        (each [_ value (ipairs ["\"a, b\"" "\"say \"\"hi\"\"\"" :c])]
          (assert (vim.tbl_contains given value) (vim.inspect given)))))))

(T.issue :null-sidecar
  (fn []
    (local repository (T.open_repository))
    (local store (require :taskbay.store))

    (T.case "a sidecar with nothing but null in it is empty"
      (fn []
        (let [task (store.create repository :Null)]
          (T.write (store.meta_path task) ["{\"labels\": null}"])
          (assert (vim.deep_equal {} (store.get_meta task))))))))

(T.done "regressions: fields (#7, #8, #66, #16, #29, #42)")
