;; GitHub when it goes wrong, against the offline gh stand-in: refused and half-finished requests,
;; answers that are no issues, and changes made on both sides. github.fnl has the flow that works.
;; Run: make test T=issues
(local T ((require :lib) {:name :issues :settings {:remote_enabled true}}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local remote (require :taskbay.remote))
(local github (require :taskbay.remotes.github))
(T.faults [:gh])

(local import-one "Import as local task")
(var opened 0)

(fn issue [number title ?fields]
  (vim.tbl_extend :force {: number : title :body :Body. :state :OPEN :labels [] :assignees [] :comments []
                          :url (.. "https://github.com/octo/project/issues/" number)}
                  (or ?fields {})))

;; A new repository to work in and a GitHub with these issues. Returns the root and GitHub.
(fn open [...]
  (set opened (+ 1 opened))
  (let [{: root} (T.create_repository (.. :repo opened))]
    (vim.cmd "silent! %bwipeout!")
    (vim.fn.delete (.. T.temp :/state) :rf) ; drafts of the issue from an earlier case
    (vim.cmd.cd (vim.fn.fnameescape root))
    (T.root root)
    (set vim.env.TASKBAY_FAIL "")
    (set T.messages [])
    (values root (T.gh [...]))))

;; Run action, which works in a task of its own, until it shows text.
(fn says [action text]
  (let [from (+ 1 (length T.messages))]
    (action)
    (assert (vim.wait 8000 #(T.notified text from) 10) (.. "Expected " text "; got:\n" (T.said)))))

(fn local-tasks [root] (T.await #(tasks.list (tasks.repository root :local) nil 100)))

(fn import [number]
  (T.choose [{:match :Import :answer import-one}])
  (says #(remote.import_task number) :Imported))

(fn sync [text]
  (T.choose [{:match "Sync " :answer "Sync issues"}])
  (says remote.sync_issues text))

(fn edit-file [root task f]
  (let [path (.. root :/.tasks/ task.task_file)]
    (vim.fn.writefile (vim.split (f (T.read_bytes path)) "\n") path :b)))

;; What the driver asks of gh ----------------------------------------------------------------------

;; Answer every gh call with reply while f runs in a task; returns the calls.
(fn answered [reply f]
  (let [calls []
        {: run} core
        restore (T.stub core :run
                        (fn [argv cwd ?optional stdin timeout]
                          (if (not= :gh (. argv 1)) (run argv cwd ?optional stdin timeout)
                              (do
                                (table.insert calls {: argv : cwd : stdin : timeout})
                                {:code 0 :stdout (if (= :table (type reply)) (vim.json.encode reply) reply)}))))
        (ok problem) (pcall T.await f)]
    (restore)
    (assert ok problem)
    calls))

(local enterprise {:source :github :host :git.corp.example :repo :team/app :root T.temp})

(T.case "every request names the host, so GitHub Enterprise is never mixed up with github.com"
  (fn []
    (let [target (vim.tbl_extend :force enterprise {:number 5 :path T.temp})
          calls (answered (issue 5 :Five)
                          (fn []
                            (github.get target)
                            (github.update target :T :B {:state :closed})))]
      (vim.list_extend calls (answered "https://git.corp.example/team/app/issues/12\n"
                                       #(assert (= 12 (. (github.create enterprise :T :B) :number)))))
      (assert (= 4 (length calls)) "get, edit, close and create")
      (each [_ {: argv : cwd} (ipairs calls)]
        (let [at (vim.fn.index argv :--repo)]
          (assert (= "git.corp.example/team/app" (. argv (+ 2 at))) (vim.inspect argv))
          (assert (= T.temp cwd)))))))

(T.case "text goes to gh through stdin, and names with commas or quotes stay whole"
  (fn []
    (let [body "--flag \"x\" $(id) `id`\n"
          target (vim.tbl_extend :force enterprise {:number 5})
          labels ["a, b" "say \"hi\"" :plain]
          [{: argv : stdin}] (answered "" #(github.update target "--title" body {:add_labels labels}))]
      (assert (= body stdin))
      (each [_ label (ipairs ["\"a, b\"" "\"say \"\"hi\"\"\"" :plain])]
        (assert (vim.tbl_contains argv label) (vim.inspect argv))))))

(T.case "a list passes its filters on, and only a full one gets more time"
  (fn []
    (let [filters {:state :all :assignee "@me" :full true}
          [plain full] (answered [] (fn []
                                      (github.list enterprise "" 50)
                                      (github.list enterprise "is:open crash" 50 filters)))
          text (table.concat full.argv " ")]
      (assert (not (vim.tbl_contains plain.argv :--search)) (vim.inspect plain))
      (assert (= nil plain.timeout))
      (assert (T.has text "--state all --assignee @me --search is:open crash") text)
      (assert (= core.long full.timeout)))))

(T.case "an answer that is no issue is an error, never an empty or broken task"
  (fn []
    (local (root) (open))
    (local target (vim.tbl_extend :force enterprise {:number 1}))
    (each [_ reply (ipairs ["" "null" "<html>502</html>" "[{\"number\": 1" "{\"message\": \"Bad gateway\"}"
                            "[{\"title\": \"no number\"}]" "[{\"number\": -1, \"title\": \"t\"}]"])]
      (each [what ask (pairs {:list #(github.list enterprise nil 50)
                              :get #(github.get target)
                              :pr_status #(github.pr_status enterprise 1)
                              :repository #(github.repository root)})]
        (answered reply #(let [(ok problem) (pcall ask)]
                           (assert (and (not ok) (T.has (tostring problem) :Unexpected))
                                   (.. what " " reply ": " (vim.inspect problem)))))))))

(T.case "a created issue or pull request whose URL is not understood says to look before retrying"
  (fn []
    (each [_ reply (ipairs ["" "done" "https://github.com/team/app/issues/3" "https://git.corp.example/team/app/issues/3x"])]
      (answered reply (fn []
                        (T.fails #(github.create enterprise :T :B) "inspect GitHub before retrying")
                        (T.fails #(github.create_pr enterprise {:head :h :base :main :title :T})
                                 "inspect GitHub before retrying"))))))

;; Importing ---------------------------------------------------------------------------------------

(T.case "an import that gh refuses shows gh's reason and creates nothing"
  (fn []
    (let [(root) (open (issue 1 :One) (issue 2 :Two))]
      (each [_ failing (ipairs ["gh repo view" "gh issue view"])]
        (set vim.env.TASKBAY_FAIL failing)
        (says #(remote.import_task 1) "injected failure"))
      ;; the second of two issues fails: not even the first is imported
      (set vim.env.TASKBAY_FAIL "gh issue view@2")
      (let [repo (T.await #(github.repository root))]
        (says #(remote.import_issues repo [{:number 1} {:number 2}]) "injected failure"))
      (assert (= nil (vim.uv.fs_stat (.. root :/.tasks)))))))

(T.case "without gh, or with an issue that does not exist, an import says so"
  (fn []
    (let [(root) (open (issue 1 :One))]
      (says #(remote.import_task 99) "issue not found")
      (let [path vim.env.PATH
            only-git (.. T.temp :/only-git)]
        (vim.fn.mkdir only-git)
        (vim.uv.fs_symlink (vim.fn.exepath :git) (.. only-git :/git))
        (set vim.env.PATH only-git)
        (let [(ok problem) (pcall says #(remote.import_task 1) "'gh'")]
          (set vim.env.PATH path)
          (assert ok problem)))
      (assert (= 0 (length (local-tasks root)))))))

(T.case "only an issue of this repository can be named"
  (fn []
    (let [(root) (open (issue 1 :One))]
      (each [_ [spec problem] (ipairs [["https://github.com/other/project/issues/1" "belongs to github.com/other/project"]
                                       ["https://git.corp.example/octo/project/issues/1" "belongs to git.corp.example"]
                                       ["https://github.com/octo/project/pull/1" "positive issue number"]
                                       [:abc "positive issue number"] [:0 "positive issue number"]
                                       ["1; id" "positive issue number"]])]
        (says #(remote.import_task spec) problem))
      (T.choose [{:match "octo/project#1" :answer :Cancel}])
      (remote.import_task "https://github.com/octo/project/issues/1#issuecomment-5")
      (T.sleep 1500)
      (assert (= 0 (length (local-tasks root))) "Cancel imports nothing")
      (import "https://github.com/octo/project/issues/1#issuecomment-5")
      (assert (= 1 (length (local-tasks root))))
      (says #(remote.import_task "#1") "#1 is already imported as local #1"))))

;; Syncing -----------------------------------------------------------------------------------------

(T.case "a sync follows what changed on GitHub and keeps what changed here"
  (fn []
    (let [(root gh) (open (issue 1 "Follows") (issue 2 "Edited here") (issue 3 "Edited on both sides")
                          (issue 4 "Deleted on GitHub") (issue 5 "Edited here, renamed there"))]
      (sync "5 imported")
      (let [[_ two three _ five] (local-tasks root)]
        (each [_ task (ipairs [two three five])] (edit-file root task #($:gsub "Body%." "Mine."))))
      (gh.change (fn [issues]
                   (set issues.1.title "Follows, renamed 😀")
                   (set issues.1.state :CLOSED)
                   (set issues.3.body :Theirs.)
                   (set issues.5.title "Renamed there")
                   (tset issues :4 nil)))
      (sync "kept local edits in #3, #5")
      (let [[one two three four five] (local-tasks root)]
        (assert (and (= "Follows, renamed 😀" one.title) (= :closed one.meta.state)) (vim.inspect one))
        (each [_ task (ipairs [two three five])]
          (assert (T.has (T.read_bytes (.. root :/.tasks/ task.task_file)) :Mine.) task.title))
        (assert (= "Deleted on GitHub" four.title)))
      (assert (= 0 (length (gh.calls :edit))) "A sync never writes to GitHub"))))

(T.case "a task imported before syncs were recorded follows its issue"
  (fn []
    (let [(root gh) (open (issue 1 "Old import"))]
      (import 1)
      (let [[task] (local-tasks root)
            meta (tasks.get_meta task)]
        (set (meta.synced meta.synced_fields) nil)
        (tasks.set_meta task meta))
      (gh.change #(set $.1.title "Renamed there"))
      (sync "1 updated")
      (assert (= "Renamed there" (. (local-tasks root) 1 :title))))))

(T.case "copies of one issue are named in order"
  (fn []
    (let [(root) (open (issue 1 "Often copied"))
          repo (T.await #(tasks.repository root :local))]
      (import 1)
      (let [meta (tasks.get_meta (. (local-tasks root) 1))]
        (each [_ number (ipairs [1000 999])]
          (T.write (.. root :/.tasks/ number :-copy.md) ["# Copy" "" ""])
          (tasks.set_meta {:source :local : root :repo repo.repo : number} meta)))
      (says #(remote.import_task "#1") "as local #1, #999, #1000"))))

(T.case "a sync that fails changes nothing, and works when repeated"
  (fn []
    (let [(root gh) (open (issue 1 :One))]
      (import 1)
      (gh.change #(set $.1.title :Changed))
      (set vim.env.TASKBAY_FAIL "gh issue list")
      (says remote.sync_issues "injected failure")
      (assert (= :One (. (local-tasks root) 1 :title)))
      (set vim.env.TASKBAY_FAIL "")
      (sync "1 updated")
      (assert (= :Changed (. (local-tasks root) 1 :title))))))

(T.case "a second sync while one runs is refused, and a cancelled one does nothing"
  (fn []
    (let [(root) (open (issue 1 :One))]
      (T.choose [{:match "Sync 1 GitHub issue " :answer :Cancel
                  :before #(says remote.sync_issues "already in progress")}])
      (remote.sync_issues)
      (assert (vim.wait 8000 #(T.notified "already in progress") 10))
      (T.sleep 200)
      (assert (= 0 (length (local-tasks root)))))))

;; Publishing a draft ------------------------------------------------------------------------------

;; Open issue 1 as a draft with an added line, and set its fields. Returns the buffer and target.
(fn draft [root fields]
  (let [target {:source :github :host :github.com :repo :octo/project :number 1 :path root}]
    (editor.open target)
    (assert (vim.wait 8000 #(not= nil vim.b.taskbay_task) 10) (T.said))
    (let [buf (vim.api.nvim_get_current_buf)]
      (vim.api.nvim_buf_set_lines buf -1 -1 false ["More."])
      (vim.cmd "silent write")
      (T.await #(editor.open_fields target))
      (assert (T.fields_shown))
      (each [row line (ipairs (vim.api.nvim_buf_get_lines 0 0 -1 false))]
        (case (. fields (line:match "^(%a+):"))
          value (vim.api.nvim_buf_set_lines 0 (- row 1) row false [(.. (line:match "^%a+") ": " value)])))
      (says #(vim.cmd "silent write") "Saved fields")
      (vim.api.nvim_set_current_buf buf)
      (values buf target))))

(fn publish [buf text ?before]
  (T.choose [{:match "\nFields: " :answer "Publish title, body and fields" :before ?before}])
  (says #(editor.publish buf) text))

(T.case "a label GitHub does not know stops the publish; the draft can be published once it exists"
  (fn []
    (let [(root gh) (open (issue 1 :One))
          buf (draft root {:labels "\"needs, care\", new"})
          state (.. gh.dir :/issues.json)
          labels (fn [missing]
                   (let [data (vim.json.decode (T.read_bytes state))]
                     (set data.missing_labels missing)
                     (vim.fn.writefile [(vim.json.encode data)] state)))]
      (labels [:new])
      (publish buf "'new' not found")
      (assert (= :Body. (. (gh.issue 1) :body)))
      (labels [])
      (publish buf "Published github.com/octo/project#1")
      (let [published (gh.issue 1)]
        (assert (T.has published.body :More.) published.body)
        (assert (vim.deep_equal [{:name "needs, care"} {:name :new}] published.labels) (vim.inspect published))))))

(T.case "when only closing the issue fails, publishing again does the rest"
  (fn []
    (let [(root gh) (open (issue 1 :One))
          buf (draft root {:state :closed})]
      (set vim.env.TASKBAY_FAIL "gh issue close")
      (publish buf "injected failure")
      (assert (and (T.has (. (gh.issue 1) :body) :More.) (= :OPEN (. (gh.issue 1) :state))))
      (set vim.env.TASKBAY_FAIL "")
      (publish buf "Published github.com/octo/project#1")
      (assert (= :CLOSED (. (gh.issue 1) :state))))))

(T.case "an issue changed on GitHub meanwhile is not overwritten"
  (fn []
    (let [(root gh) (open (issue 1 :One))
          buf (draft root {:labels :bug})]
      (publish buf "Issue changed on GitHub; publishing was blocked"
               #(gh.change #(set $.1.body "Edited in the browser.")))
      (assert (= "Edited in the browser." (. (gh.issue 1) :body)))
      (assert (= 0 (length (gh.calls :edit))))
      (assert (T.has (table.concat (vim.api.nvim_buf_get_lines buf 0 -1 false) "\n") :More.)
              "The draft is kept"))))

;; Exporting ---------------------------------------------------------------------------------------

(T.case "an export that gh refuses leaves the task unlinked; the next one creates one issue"
  (fn []
    (let [(root gh) (open)
          task (T.await #(tasks.create (tasks.repository root :local) "Mine 😀" "Line\n\n- [ ] step"))
          export (fn [text]
                   (T.choose [{:match "as a NEW issue in github.com/octo/project" :answer "Create GitHub issue"}])
                   (says #(remote.export_task task) text))]
      (set vim.env.TASKBAY_FAIL "gh issue create")
      (export "injected failure")
      (assert (= nil (. (tasks.get_meta task) :origin)))
      (set vim.env.TASKBAY_FAIL "")
      (export "Created octo/project#1")
      (assert (= "github.com/octo/project#1" (. (tasks.get_meta task) :origin)))
      (let [created (gh.issue 1)]
        (assert (and (= "Mine 😀" created.title) (T.has created.body "- [ ] step")) (vim.inspect created)))
      (sync "0 imported, 1 updated")
      (assert (= 1 (length (local-tasks root))) "The exported task is not imported again"))))

(T.case "a task edited while the export asks is not exported"
  (fn []
    (let [(root gh) (open)
          task (T.await #(tasks.create (tasks.repository root :local) :Mine :Old.))]
      (T.choose [{:match "NEW issue" :answer "Create GitHub issue"
                  :before #(edit-file root task #($:gsub "Old" "New"))}])
      (says #(remote.export_task task) "Local task changed during confirmation")
      (assert (= 0 (length (gh.calls :create)))))))

(T.done "taskbay issues: refused, half-finished and conflicting GitHub requests, unusable answers")
