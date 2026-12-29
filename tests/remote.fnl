;; A second issue tracker through the driver interface alone: an in-memory driver named
;; "fake" serves import, drafts, fields, publish and export, so nothing above the driver
;; may assume GitHub. Run: make test T=remote
(local T ((require :lib) {:name :remote :settings {:remote :fake :remote_enabled true}}))
(local {: root} (T.create_repository :repo {}))
(T.root root)
(local {: messages : await} T)

(local issues {7 {:number 7
                  :title "Tracker issue"
                  :body "From the tracker."
                  :url "https://fake.example/team/proj/7"
                  :state :open
                  :labels [:triage]
                  :assignees []
                  :author :kim
                  :comments 2
                  :raw {:iid 7 :extra :kept}}})
(local updates [])
(local driver {:title :Fake :glyph :F})
(tset package.loaded :taskbay.remotes.fake driver)

(fn driver.repository [dir]
  (let [repo ((. (require :taskbay.store) :checkout) dir)]
    (set repo.repo :team/proj)
    (set repo.host :fake.example)
    repo))
(fn driver.list [] [(. issues 7)])
(fn driver.get [{: number}]
  (vim.deepcopy (assert (. issues number) (.. "no issue " number))))
(fn driver.update [{: number} title body changes]
  (table.insert updates {: number : title : body : changes})
  (let [issue (. issues number)]
    (set issue.title title)
    (set issue.body body)))
(fn driver.create [{: host : repo} title body]
  (tset issues 8 {:number 8 : title : body :state :open :labels [] :assignees []})
  {:source :fake : host : repo :number 8 : title :url "https://fake.example/8"})

(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local remote (require :taskbay.remote))
(var choice nil)
(rawset core :choose #(or choice (. $1 2)))

(fn last? [text] (not= nil (: (. messages (length messages)) :find text 1 true)))
(fn shown [] (table.concat messages "\n"))

(T.case "drafts, fields, publish, import and export through a second driver"
  (fn []
    (assert (= :Fake (. (core.remote) :title)) "remote picks the configured driver")

    ;; A draft of a tracker issue: Fields show the normalised issue, publish sends driver changes.
    (let [target {:source :fake :host :fake.example :repo :team/proj :number 7 :path root}]
      (editor.open target)
      (await #nil)
      (assert (vim.wo.winbar:find "F Fake draft" 1 true) vim.wo.winbar)
      (let [draft (vim.api.nvim_get_current_buf)]
        (await #(editor.open_fields target))
        (let [text (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n")]
          (assert (and (text:find "labels: triage" 1 true) (text:find "author: kim" 1 true)
                       (text:find "comments: 2" 1 true))
                  text))
        (vim.api.nvim_buf_set_lines 0 2 3 false ["labels: triage, ui"])
        (vim.cmd "silent write")
        (await #nil)
        (vim.api.nvim_buf_set_lines 0 3 4 false ["assignees: kim"])
        (vim.cmd "silent write")
        (await #nil)
        (assert (vim.deep_equal [[:triage :ui] [:kim]]
                                (let [{: labels : assignees} (editor.fields target)] [labels assignees]))
                "Fields show what was saved in them")
        (vim.api.nvim_set_current_buf draft)
        (set choice "Publish title, body and fields")
        (editor.publish draft)
        (await #nil)
        (assert (and (= 1 (length updates)) (= :ui (. updates 1 :changes :add_labels 1))
                     (= :kim (. updates 1 :changes :add_assignees 1))
                     (last? "Published fake.example/team/proj#7"))
                (.. (vim.inspect updates) (shown)))))

    ;; Import copies the issue into a local task; its sidecar keeps the driver's raw data.
    (set choice "Import as local task")
    (await #(remote.import_issues (core.repository root :fake) [{:number 7}]))
    (assert (vim.wait 5000 #(last? "Imported Fake #7 as local task #") 10) (shown))
    (let [imported (await #(. (tasks.list (core.repository root)) 1))
          meta (tasks.get_meta imported)]
      (assert (and (= "fake.example/team/proj#7" meta.origin) (= :kept meta.issue.extra)
                   (= :kim meta.details.author) (= :triage (. meta.labels 1)))
              (vim.inspect meta))

      ;; Export publishes a local task as a new tracker issue.
      (set choice "Create Fake issue")
      (await #(remote.export_task imported))
      (assert (vim.wait 5000 #(last? "Created team/proj#8") 10) (shown))
      (assert (= imported.title (. issues 8 :title)) (vim.inspect (. issues 8))))

    ;; Sync through the custom driver fetches full details when list() omits body.
    (tset issues 9 {:number 9
                    :title "Synced fake"
                    :body "Synced body"
                    :url "https://fake.example/9"
                    :state :open
                    :labels []
                    :assignees []})
    (set driver.list #(icollect [_ number (ipairs [7 9])]
                        {: number :title (. issues number :title)}))
    (set choice "Sync issues")
    (await #(remote.sync_issues))
    (assert (vim.wait 5000 #(last? "Synced Fake issues: 1 imported") 10) (shown))))

(T.case "a sync asks for the state it was given, and leaves a task with unsaved edits alone"
  (fn []
    (var asked nil)
    (let [list driver.list]
      (set driver.list (fn [_repo _query _limit opts]
                         (set asked opts.state)
                         (list))))
    (let [task (. (await #(tasks.list (core.repository root) "Synced fake")) 1)]
      (editor.open task)
      (assert (vim.wait 3000 #(= task.number (?. vim.b.taskbay_task :target :number)) 10))
      (vim.api.nvim_buf_set_lines 0 2 3 false ["Typed, not saved"])
      (set (. issues 9 :body) "Changed on the tracker")
      (await #(remote.sync_issues nil {:state :closed}))
      (assert (vim.wait 5000 #(last? "kept local edits in #9") 10) (shown))
      (assert (= :closed asked))
      (assert (and vim.bo.modified (= "Typed, not saved" (vim.fn.getline 3))))
      (assert (= "Synced body" (. (tasks.get task) :body)))
      (vim.cmd "silent edit!"))))

(T.case "the import picker says what it is filtered by and what its keys do next"
  (fn []
    (local asked [])
    (set vim.o.columns 160)
    (set driver.list (fn [_repo _query limit opts]
                       (table.insert asked {: limit :assignee opts.assignee :state opts.state})
                       [{:number 7 :title "Tracker issue"}]))
    (fn open [f]
      (let [count (length asked)]
        (f)
        (assert (vim.wait 3000 #(and (< count (length asked)) (T.picker)) 10) (shown))
        (T.picker)))
    (let [{: title : hints : press} (open #(remote.import_picker nil nil 1 {:assignee "@me" :state :all}))]
      (assert (= " Fake issues (@me, all) [1+] · team/proj " title) title)
      (assert (= " C-o view  C-s search  C-a everyone  C-t open  C-l more " hints) hints)
      (let [{: press} (open #(press :<C-a>))
            {: press} (open #(press :<C-t>))
            {: press : hints} (open #(press :<C-l>))]
        (assert (= " C-o view  C-s search  C-a mine  C-t all " hints) hints)
        (assert (vim.deep_equal [{:limit 1 :assignee "@me" :state :all} {:limit 1 :state :all} {:limit 1} {:limit 51}]
                                asked)
                (vim.inspect asked))
        (press :q)))))

(T.case "the import picker's preview shows the issue's facts"
  (fn []
    (set (. issues 7 :milestone) "1.0")
    (remote.import_picker)
    (assert (vim.wait 3000 #(?. (T.picker) :shown) 10) (shown))
    (let [{: press} (T.picker)
          facts "> state: open  ·  author: @kim  ·  labels: triage  ·  milestone: 1.0  ·  comments: 2"]
      (assert (vim.wait 3000 #(T.has (. (T.picker) :shown) facts) 10) (. (T.picker) :shown))
      (press :q))
    (let [{: body : comments} (. issues 7)]
      (set (. issues 7 :body) " \n")
      (set (. issues 7 :comments) 0)
      (remote.import_picker)
      (assert (vim.wait 3000 #(T.has (or (?. (T.picker) :shown) "") "_No description._") 10))
      (assert (not (T.has (. (T.picker) :shown) :comments)) "None are not counted")
      ((. (T.picker) :press) :q)
      (set (. issues 7 :body) body)
      (set (. issues 7 :comments) comments))))

(T.case "the fields a task had before it was exported are kept by a sync"
  (fn []
    (let [task (await #(tasks.create (core.repository root) "Has fields"))]
      (tasks.set_meta task {:labels [:local]})
      (set choice "Create Fake issue")
      (await #(remote.export_task task))
      (assert (vim.wait 3000 #(= "fake.example/team/proj#8" (. (tasks.get_meta task) :origin)) 10) (shown))
      (set driver.list #[(. issues 8)])
      (set choice "Sync issues")
      (await #(remote.sync_issues))
      (assert (vim.wait 3000 #(T.has (. messages (length messages)) "Synced Fake") 10) (shown))
      (assert (vim.deep_equal [:local] (. (tasks.get_meta task) :labels))))))

(T.case "a sync asks for the state of open pull requests only"
  (fn []
    (let [asked []
          workspace #{:id $1 :source :local :task_root root :path root :pr {:number $2 :state $3}}]
      (each [number state (ipairs [:open :merged :closed])]
        (tset core.workspaces state (workspace state number state)))
      (set driver.pr_status (fn [_ number]
                              (table.insert asked number)
                              {: number :state :open}))
      (let [counts (await #(core.sync_prs {: root}))]
        (assert (vim.deep_equal [[1] {:merged 0 :closed 0}] [asked counts]) (vim.inspect [asked counts])))
      (set driver.pr_status nil)
      (each [_ state (ipairs [:open :merged :closed])] (tset core.workspaces state nil)))))

(T.case "in a local task's tab a bare import picks an issue; only local tasks are exported"
  (fn []
    (var picked 0)
    (set core.workspaces.here {:id :here :source :local :path root :number 1})
    (set vim.t.taskbay_workspace :here)
    (let [restore (T.stub remote :import_picker #(set picked (+ picked 1)))]
      (remote.import_task)
      (restore))
    (set vim.t.taskbay_workspace nil)
    (set core.workspaces.here nil)
    (assert (= 1 picked))
    (remote.export_task {:source :fake :host :fake.example :repo :team/proj :number 7})
    (assert (vim.wait 3000 #(last? "Open a local task") 10) (shown))))

(T.done "taskbay remote: a second tracker driver serves drafts, fields, publish, import and export")
