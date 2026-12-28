;; End-to-end GitHub flow with real keystrokes against an offline gh stand-in that accepts
;; only what the real gh CLI accepts: enable the integration, browse and view issues, edit a
;; draft and its fields, publish, import an issue as a local task, edit its fields, export it.
;; Run: make test T=github
(local H ((require :harness) {:name :github}))
(local {: keys : pick : step : sh :wait_for wait-for} H)

(local {: issue : calls}
       (H.gh [{:number 1
               :title "Fix login"
               :body "Login fails."
               :state :OPEN
               :url "https://github.com/octo/project/issues/1"
               :labels [{:name :bug}]
               :assignees [{:login :kate}]
               :milestone {:title :v1}
               :comments [{:author {:login :kate} :body "Seen on mobile"}]
               :createdAt "2026-01-01T00:00:00Z"}
              {:number 2
               :title "Add dark mode"
               :body "Users want it."
               :state :OPEN
               :url "https://github.com/octo/project/issues/2"
               :labels []
               :assignees []
               :comments []}]))

(fn wait-message [label text ?timeout]
  (wait-for label #(not= nil (: (table.concat _G.e2e_messages "\n") :find $1 1 true)) ?timeout
            text))

(fn panel []
  (keys "<Esc><Space>aw")
  (wait-for "Space a w opens the panel" #(not= nil (_G.e2e.float_lines :Tasks))))

(fn panel-on-task-1 [label]
  (panel)
  (wait-for label #(not= nil (_G.e2e.dashboard_row 1)))
  (H.lua #(vim.api.nvim_win_set_cursor 0 [(_G.e2e.dashboard_row 1) 0])))

(fn wait-fields [label]
  (wait-for label #(not= nil (: (vim.api.nvim_buf_get_name 0) :find "task://fields/" 1 true))))

(fn sync [label text]
  (panel)
  (keys :S)
  (pick "Sync issues")
  (wait-message label text 15000))

(fn scenario []
  (H.boot)

  (step "GitHub is off by default")
  (panel)
  (keys :I) ; explains instead of acting
  (wait-message "I explains that GitHub is off" "GitHub integration is disabled")
  (keys "q:TaskbayImport<CR>")
  (wait-message "Import explains that GitHub is off" "GitHub integration is disabled")

  (step "Space a G turns it on; I lists the open issues")
  (keys "<Esc><Space>aG")
  (wait-message "Space a G enables GitHub" "GitHub integration enabled for this session")
  (panel)
  (keys :I)
  (wait-for "I lists the repository's open issues"
            #(let [p (_G.e2e.picker)]
               (and (not= nil p) (= 2 (length p.lines))
                    (not= nil (p.title:find "GitHub issues [2] · octo/project" 1 true))))
            15000)
  (H.lua #(let [text (table.concat (. (_G.e2e.picker) :lines) "\n")]
            (assert (text:find "1 Fix login  [bug]" 1 true) text)))

  (step "Ctrl-o opens an issue as a local draft; :write never touches GitHub")
  (keys "/login<CR>")
  (wait-for "The search finds issue 1"
            #(not= nil (: ((. (_G.e2e.picker) :current)) :find "1 Fix login" 1 true)))
  (keys :<C-o>)
  (wait-for "Ctrl-o opens the GitHub draft"
            #(let [info vim.b.taskbay_task]
               (and (not= nil info) (= 1 info.target.number)
                    (not= nil (vim.wo.winbar:find "GitHub draft" 1 true))))
            15000)
  (H.lua #(let [lines (vim.api.nvim_buf_get_lines 0 0 -1 false)]
            (assert (= "Login fails." (. lines 3)) (vim.inspect lines))))
  (keys "<Esc>Goon every browser<Esc>:write<CR>")
  (wait-for "The draft saves locally" #(not vim.bo.modified))
  (assert (and (= 0 (length (calls :edit))) (= "Login fails." (. (issue 1) :body)))
          "Saving a draft must not publish it")

  (step "Tab opens its Fields; GitHub's OPEN state shows as open and saves")
  (keys :<Tab>)
  (wait-fields "Tab opens the Fields tab")
  (H.lua (fn []
           (let [lines (vim.api.nvim_buf_get_lines 0 0 -1 false)
                 text (table.concat lines "\n")
                 changes {:labels "labels: bug, ui"
                          :milestone "milestone: "
                          :state "state: closed"}]
             (assert (and (text:find "labels: bug" 1 true) (text:find "assignees: kate" 1 true)
                          (text:find "milestone: v1" 1 true) (text:find "state: open" 1 true))
                     text)
             (each [row line (ipairs lines)]
               (case (. changes (line:match "^(%a+):"))
                 change (vim.api.nvim_buf_set_lines 0 (- row 1) row false [change]))))))
  (keys ":write<CR>")
  (wait-message "Fields save locally" "Saved fields for octo/project#1")
  (assert (= 0 (length (calls :edit))) "Saving Fields must not publish them")

  (step "Space a P publishes title, body and field changes with real gh commands")
  (keys :<Tab>)
  (wait-for "Tab returns to the draft" #(not= nil vim.b.taskbay_task))
  (keys :<Space>aP)
  (pick "Publish title, body and fields")
  (wait-message "The draft is published" "Published github.com/octo/project#1" 15000)
  (let [{: body : labels : milestone : state &as published} (issue 1)]
    (assert (body:find "on every browser" 1 true) (vim.inspect published))
    (assert (vim.deep_equal labels [{:name :bug} {:name :ui}]) (vim.inspect labels))
    (assert (or (= vim.NIL milestone) (= nil milestone)) (vim.inspect milestone))
    (assert (and (= :CLOSED state) (= 1 (length (calls :close))))
            "The state change runs gh issue close"))
  (assert (vim.tbl_contains (. (calls :edit) 1) :--remove-milestone) (vim.inspect (calls :edit)))

  (step "I imports an issue as a local task with its full snapshot")
  (panel)
  (keys :I)
  (wait-for "Only the open issue is left"
            #(let [p (_G.e2e.picker)] (and (not= nil p) (= 1 (length p.lines))))
            15000)
  (keys :<CR>)
  (pick "Import as local task")
  (wait-message "The issue is imported" "as local task #" 15000)
  (let [store (.. H.repo :/.tasks/)
        files (vim.fn.readdir store)]
    (table.sort files)
    (assert (vim.deep_equal files [:001-add-dark-mode.md :001.json]) (vim.inspect files))
    (assert (= "Users want it." (. (vim.fn.readfile (.. store :001-add-dark-mode.md)) 3)))
    (let [meta (vim.json.decode (table.concat (vim.fn.readfile (.. store :001.json)) "\n"))]
      (assert (and (= "github.com/octo/project#2" meta.origin) (= :open meta.state)
                   (= 2 meta.issue.number))
              (vim.inspect meta))))

  (step "the imported task's Fields save; e exports it as a new issue")
  (panel-on-task-1 "The imported task is a new row")
  (keys :f)
  (wait-fields "f opens its Fields")
  (keys ":write<CR>")
  (wait-message "Imported task fields save" "Saved fields for project/task-1")
  (panel-on-task-1 "The panel lists the imported task again")
  (keys :e)
  (pick "Create GitHub issue")
  (wait-message "e creates a new issue" "Created octo/project#3" 15000)
  (let [{: title : body &as created} (issue 3)]
    (assert (and (= "Add dark mode" title) (= "Users want it." body)) (vim.inspect created)))

  (step ":TaskbayExport exports the task in the current buffer")
  (panel-on-task-1 "The panel lists task 1")
  (keys :v)
  (wait-for "v opens the task text"
            #(let [info vim.b.taskbay_task] (and (not= nil info) (= 1 info.target.number))))
  (keys ":TaskbayExport<CR>")
  (pick "Create GitHub issue")
  (wait-message "The command creates another issue" "Created octo/project#4" 15000)

  (step "S in the panel syncs ALL GitHub issues (open and closed) without duplicating #2")
  (sync "S syncs all remaining GitHub issues including closed #1"
        "Synced GitHub issues: 3 imported, 0 updated, 1 unchanged")
  (let [files (vim.fn.readdir (.. H.repo :/.tasks))]
    (assert (= 8 (length files))
            (.. "4 issues produce 4 Markdown + 4 JSON files: " (vim.inspect files))))
  (sync "A second sync reports everything already in sync"
        "All 4 GitHub issues are already in sync")

  (step "Space a G turns it off again")
  (keys "<Esc><Space>aG")
  (wait-message "Space a G disables GitHub" "GitHub integration disabled")
  (panel)
  (keys :I) ; explains again instead of importing
  (wait-message "I explains once GitHub is off" "GitHub integration is disabled")
  (assert (= "?? .tasks/" (sh [:git :status :--porcelain]))
          "The main checkout only gains the task store"))

(H.run (.. "taskbay github: enabled, browsed, viewed, edited fields, published, imported, "
           "exported, disabled")
       scenario)
