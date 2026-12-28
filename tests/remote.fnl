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
        (vim.api.nvim_set_current_buf draft)
        (set choice "Publish title, body and fields")
        (editor.publish draft)
        (await #nil)
        (assert (and (= 1 (length updates)) (= :ui (. updates 1 :changes :add_labels 1))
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

(T.done "taskbay remote: a second tracker driver serves drafts, fields, publish, import and export")
