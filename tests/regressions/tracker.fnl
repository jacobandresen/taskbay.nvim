(local T ((require :lib) {:name :tracker}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local remote (require :taskbay.remote))
(local editor (require :taskbay.editor))
(local ui (require :taskbay.ui))

;; #19: GitHub issue bodies with CRLF (or stray CR) line endings are read with plain newlines; a CR
;; left in would read back differently from the task file and make every sync see a local edit.
(T.issue 19
  (fn []
    (T.configure {:remote_enabled true})
    (local raw-body "one\r\ntwo\r\r\nthree\rfour\r\n")
    (rawset core :run
            #{:code 0
              :stdout (vim.json.encode {:number 7 :title "CRLF\r" :body raw-body :state :OPEN})})

    (T.case "the body has no carriage returns"
      (fn []
        (let [github (require :taskbay.remotes.github)
              issue (T.await #(github.get {:host :github.com :repo :test/repo :number 7 :path T.temp}))]
          (assert (and (= "one\ntwo\n\nthree\nfour\n" issue.body) (= :CRLF issue.title))
                  (vim.inspect issue))
          (assert (= raw-body issue.raw.body) "The raw issue is kept verbatim"))))))

;; #65: syncing remote issues keeps labels, assignees, milestone and state edited locally in Fields;
;; a field the issue changed too is reported as a conflict, like the title and body.
;; #74: after exporting a task, labels and state set on the tracker reach it on the next sync; the
;; exported task's unset fields count as the issue's defaults, not as local edits.
(T.issue :65-74
  (fn []
    (T.configure {:remote :fake :remote_enabled true})
    (local {: root} (T.create_repository :repo {}))
    (T.root root)
    (var issue {:number 7
                  :title "Tracker issue"
                  :body :Body.
                  :state :open
                  :labels [:triage]
                  :assignees []
                  :raw {:iid 7}})
    (tset package.loaded :taskbay.remotes.fake
          {:title :Fake
           :glyph :F
           :repository (fn [path]
                         (let [repo (tasks.checkout path)]
                           (set repo.repo :team/proj)
                           (set repo.host :fake.example)
                           repo))
           :create (fn [{: host : repo} title body]
                     (set issue {:number 9
                                 : title
                                 : body
                                 :state :open
                                 :labels []
                                 :assignees []
                                 :raw {:iid 9}})
                     {:source :fake : host : repo :number 9 :url "https://x/9" : title})
           :list #[(vim.deepcopy issue)]
           :get #(vim.deepcopy issue)})
    (rawset core :choose #(. $ 2))
    (local target (tasks.local_target {: root :repo :repo} 1))

    ;; Imports and syncs run in their own task: wait for the notification that ends one.
    (fn finish [action text]
      (let [count (length T.messages)]
        (action)
        (assert (vim.wait 5000 #(T.notified text (+ count 1)) 10) (T.said))))

    (fn sync []
      (finish remote.sync_issues "Synced Fake issues")
      (tasks.get_meta target))

    (T.case "local field edits survive a sync; untouched fields follow the issue"
      (fn []
        (finish #(remote.import_task 7) "Imported Fake #7 as local task")
        (let [meta (tasks.get_meta target)]
          ;; edited in Fields
          (set meta.labels [:triage :local-only])
          (set meta.milestone :v1)
          (tasks.set_meta target meta))
        (set issue.assignees [:kim])
        (set issue.state :closed)
        (let [meta (sync)]
          (assert (and (vim.deep_equal meta.labels [:triage :local-only]) (= :v1 meta.milestone))
                  (vim.inspect meta))
          (assert (and (vim.deep_equal meta.assignees [:kim]) (= :closed meta.state))
                  (vim.inspect meta)))
        (assert (not (T.notified "kept local edits"))
                "Fields the issue did not change are no conflict")))

    (T.case "a field changed on both sides keeps the local value and is reported"
      (fn []
        (set issue.labels [:triage :p1])
        (let [{: labels} (sync)]
          (assert (vim.deep_equal labels [:triage :local-only]) (vim.inspect labels)))
        (assert (T.notified "kept local edits in #7") (T.said))))

    (T.case "a field reverted to the synced value follows the issue again"
      (fn []
        (let [meta (tasks.get_meta target)]
          (set meta.labels [:triage])
          (tasks.set_meta target meta))
        (assert (vim.deep_equal (. (sync) :labels) [:triage :p1]))))

    (T.case "tracker triage after an export reaches the task"
      (fn []
        (local other (. (T.create_repository :exported {}) :root))
        (T.root other)
        (set T.messages [])
        (local task (T.await #(tasks.create (tasks.repository other :local) "Local task" :Body.)))
        (finish #(remote.export_task task) :Created)
        (set issue.labels [:bug])
        (set issue.state :closed)
        (finish remote.sync_issues "Synced Fake issues")
        (let [meta (tasks.get_meta task)]
          (assert (and (vim.deep_equal meta.labels [:bug]) (= :closed meta.state)) (vim.inspect meta)))
        (assert (not (T.notified "kept local edits" 1)) "Nothing was edited locally")))))

;; #80: the tracker integration explains itself: exporting a task already linked to an issue warns
;; before creating another, Space a P in a local task says how local tasks are saved and exported,
;; tracker keys in the panel say how to turn the integration on, and a narrow winbar keeps its left.
(T.issue 80
  (fn []
    (T.configure {:remote_enabled true})
    (local repository (T.open_repository))

    (fn buffer-lines [] (vim.api.nvim_buf_get_lines 0 0 -1 false))

    (fn create [title ?meta]
      (let [target (tasks.create repository title)]
        (set target.task_root repository.root)
        (when ?meta
          (tasks.set_meta target (vim.tbl_extend :force (tasks.get_meta target) ?meta)))
        target))

    (T.case "exporting a linked task warns that it creates another issue"
      (fn []
        (let [target (create :Linked {:origin "github:github.com/team/repo#9"})
              original core.repository]
          (var asked nil)
          (set core.repository
               (fn [root kind]
                 (or (and (= :local kind) (original root kind))
                     {:host :github.com :repo :team/repo : root})))
          (rawset core :choose (fn [_ prompt]
                                 (set asked prompt)
                                 :Cancel))
          (T.await #((. (require :taskbay.remote) :export_task) target))
          (vim.wait 500 #(not= nil asked) 10)
          (assert (and asked (asked:find "already linked to github:github.com/team/repo#9" 1 true))
                  (tostring asked)))))

    (T.case "Space a P in a local task explains instead of typing"
      (fn []
        (editor.open (create "Local text"))
        (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10))
        (set T.messages [])
        (vim.api.nvim_feedkeys (vim.keycode (. (core.settings) :keys :publish)) :x false)
        (assert (and (not vim.bo.modified) (T.notified "Local tasks save with :write")) (T.said))))

    (T.case "tracker keys in the panel explain while the integration is off"
      (fn []
        (T.configure {:remote_enabled false})
        (ui.dashboard)
        (set T.messages [])
        (vim.api.nvim_feedkeys :I :x false)
        (assert (T.notified "integration is disabled") (T.said))
        (vim.cmd.close)))

    (T.case "a task copied from an issue names it in the panel, and :TaskbayExport there takes the row"
      (fn []
        (T.configure {:remote_enabled true})
        (let [target (create :Copied {:origin "github.com/team/repo#12" :state :closed})]
          (ui.dashboard)
          (assert (vim.wait 2000 #(not= nil (: (T.text) :find "#12 closed" 1 true)) 10)
                  (T.text))
          (each [i line (ipairs (buffer-lines))]
            (when (line:find :Copied 1 true) (vim.api.nvim_win_set_cursor 0 [i 0])))
          (var exported nil)
          (let [restore (T.stub (require :taskbay.remote) :export_task #(set exported $))]
            (when (= 0 (vim.fn.exists ":TaskbayExport")) (ui.setup))
            (vim.cmd :TaskbayExport)
            (restore))
          (assert (and exported (= target.number exported.number)) (vim.inspect exported)))
        (vim.cmd.close)))

    (T.case "a winbar too long for its window keeps its start"
      (fn []
        (let [buf (vim.api.nvim_create_buf false true)]
          (vim.cmd :vsplit)
          (vim.api.nvim_win_set_buf 0 buf)
          (vim.api.nvim_win_set_width 0 20)
          (core.winbar buf " Start of a long winbar text that cannot fit "))
        (let [shown (. (vim.api.nvim_eval_statusline vim.wo.winbar {:winid 0 :use_winbar true}) :str)]
          (assert (shown:find "^ Start of") shown))
        (vim.cmd.close)))))

;; #83: finishing a task via GitHub PR review and merge: enablement gating, PR creation/update,
;; issue linking, tab closing, PR sync (merged/closed), persistence, and panel rendering.
(T.issue 83
  (fn []
    (core.setup)

    ;; An offline gh_stub.py on PATH and a bare origin remote for real git push.
    (local stub-dir (.. T.temp :/gh))
    (local bin-dir (.. T.temp :/bin))
    (vim.fn.mkdir stub-dir :p)
    (vim.fn.mkdir bin-dir :p)
    (local state-file (.. stub-dir :/issues.json))

    (fn write-gh [state] (vim.fn.writefile [(vim.json.encode state)] state-file))
    (fn read-gh [] (vim.json.decode (table.concat (vim.fn.readfile state-file) "\n")))
    (fn set-pr-state [number state]
      (let [gh (read-gh)]
        (tset gh.prs (tostring number) :state state)
        (write-gh gh)))
    (fn pr-body [number] (. (read-gh) :prs (tostring number) :body))
    (fn pr-count [] (length (vim.tbl_keys (. (read-gh) :prs))))

    (write-gh {:issues {"42" {:number 42
                              :title "Linked issue"
                              :body "Fix it."
                              :state :OPEN
                              :url "https://github.com/octo/project/issues/42"
                              :labels {}
                              :assignees {}
                              :comments {}}}
               :prs {}})
    (vim.fn.writefile ["#!/bin/sh"
                       (.. "exec python3 "
                           (vim.fn.shellescape (.. T.plugin :/tests/fixtures/gh_stub.py)) " \"$@\"")]
                      (.. bin-dir :/gh))
    (vim.uv.fs_chmod (.. bin-dir :/gh) 493)
    (set vim.env.GH_STUB_DIR stub-dir)
    (set vim.env.PATH (.. bin-dir ":" vim.env.PATH))

    (local origin (.. T.temp :/origin.git))
    (T.git T.temp :init :--bare origin)
    (local repository (T.create_repository :repo))
    (local root (core.real repository.root))
    (T.git root :remote :add :origin origin)
    (T.git root :push :-u :origin :main)
    (vim.cmd.cd (vim.fn.fnameescape root))

    (local open-pr "Commit, push and open PR")
    (local tab-valid? vim.api.nvim_tabpage_is_valid)
    (local current-tab vim.api.nvim_get_current_tabpage)

    (fn finish [ws] (T.await #(core.finish ws)))
    (fn finish-pr [ws]
      (T.choose [{:match :Finish :answer open-pr}])
      (finish ws))

    ;; Finish ws, answering its dialog with the choice at index; returns the choices offered.
    (fn finish-choices [ws index]
      (var seen nil)
      (let [restore (T.stub core :choose (fn [choices]
                                           (set seen choices)
                                           (. choices index)))]
        (finish ws)
        (restore)
        seen))

    (fn pushed? [branch]
      (= 0 (. (: (vim.system [:git :--git-dir origin :rev-parse :--verify (.. :refs/heads/ branch)])
                 :wait) :code)))

    (fn set-origin [ws issue]
      (let [meta (tasks.get_meta ws)]
        (set meta.origin issue)
        (tasks.set_meta ws meta)))

    (fn without-gh [f]
      (let [dir vim.env.GH_STUB_DIR]
        (set vim.env.GH_STUB_DIR (.. T.temp :/missing-gh))
        (let [result (f)]
          (set vim.env.GH_STUB_DIR dir)
          result)))

    (T.case "gating: remote_enabled, finish_mode validation, and offline fallback"
      (fn []
        (local ws (T.prepare repository "Gated task"))
        (core.open ws)
        (local task-tab (current-tab))

        ;; 1. remote_enabled = false: only local merge is offered.
        (T.configure {:remote_enabled false :finish_mode :ask})
        (let [seen (finish-choices ws 1)]
          (assert (vim.deep_equal seen [:Cancel "Commit and merge"]) (vim.inspect seen))
          (assert (tab-valid? task-tab)))

        ;; 2. finish_mode = "pr" with remote_enabled = false errors clearly.
        (T.configure {:remote_enabled false :finish_mode :pr})
        (T.fails #(finish ws) "GitHub integration is disabled")

        ;; 3. Invalid finish_mode is rejected.
        (T.configure {:finish_mode :invalid})
        (T.fails core.settings :finish_mode)

        ;; 4. remote_enabled = true but gh fails (e.g. non-GitHub repo): ask mode falls back to local.
        (T.configure {:remote_enabled true :finish_mode :ask})
        (let [seen (without-gh #(finish-choices ws 1))]
          (assert (vim.deep_equal seen [:Cancel "Commit and merge"]) (vim.inspect seen)))))

    (T.case "finish via PR pushes branch, creates PR with linked issue, closes tab, and updates on re-finish"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :ask})
        (local ws (T.prepare repository "PR workflow"))
        (set-origin ws "github.com/octo/project#42")
        (core.open ws)
        (local task-tab (current-tab))
        (T.write (.. ws.path :/feature.txt) [:v1])
        (set T.messages [])
        (finish-pr ws)

        (assert (not ws.finished) "PR creation must not mark task finished before PR is merged")
        (assert (= "in review" (core.status ws))
                (.. "Status must be 'in review', got: " (core.status ws)))
        (assert (and (= :table (type ws.pr)) (= 1 ws.pr.number) (= :open ws.pr.state))
                (vim.inspect ws.pr))
        (assert (= "https://github.com/octo/project/pull/1" ws.pr.url) (vim.inspect ws.pr))
        (assert (not (tab-valid? task-tab)) "Task tab must close after opening PR")
        (assert (not= task-tab (current-tab)))
        (assert (: (pr-body 1) :find "Closes #42" 1 true) (pr-body 1))
        (assert (pushed? ws.branch) "Branch must be pushed to origin")

        (ui.dashboard)
        (T.sleep 100)
        (let [panel (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n")]
          (vim.cmd.close)
          (assert (and (panel:find "in review" 1 true) (panel:find "PR #1" 1 true)) panel))

        ;; Another edit finished with finish_mode = "pr": only the PR choice is offered.
        (T.configure {:finish_mode :pr})
        (core.open ws)
        (local reopened-tab (current-tab))
        (T.write (.. ws.path :/feature.txt) [:v2])
        (let [choices (finish-choices ws 2)]
          (assert (vim.deep_equal choices [:Cancel open-pr "Edit commit message"]) (vim.inspect choices)))
        (assert (not (tab-valid? reopened-tab)) "Reopened tab must close after updating PR")
        (assert (= 1 (pr-count)) "Must update existing PR, not create a second one")))

    (T.case "sync_issues / sync_prs marks merged PRs finished, closes tabs, and handles closed PRs"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :pr})
        (local ws1 (accumulate [found nil _ ws (pairs core.workspaces)]
                     (if (and ws.pr (= 1 ws.pr.number)) ws found)))
        (assert ws1 "PR #1 workspace must exist")
        (core.open ws1)
        (local open-tab (current-tab))
        (set-pr-state 1 :MERGED)

        ;; A second PR that gets closed without merging.
        (local ws2 (T.prepare repository "Closed PR task"))
        (core.open ws2)
        (T.write (.. ws2.path :/closed.txt) [:x])
        (finish-pr ws2)
        (assert (and ws2.pr (= 2 ws2.pr.number)))
        (set-pr-state 2 :CLOSED)

        (T.choose [{:match :Sync :answer "Sync issues"}])
        (set T.messages [])
        (remote.sync_issues)
        (assert (vim.wait 3000 #(T.notified :Synced) 20) (table.concat T.messages "\n"))
        (assert (and ws1.finished (= :merged ws1.pr.state) (= :finished (core.status ws1)))
                (.. "Merged PR must mark workspace finished: " (vim.inspect ws1.pr)))
        (assert (not (tab-valid? open-tab)) "Syncing a merged PR must close its open tab")
        (assert (and (not ws2.finished) (= :closed ws2.pr.state) (= "pr closed" (core.status ws2)))
                (.. "Closed-without-merge PR must show 'pr closed' and stay unfinished: "
                    (vim.inspect ws2.pr)))))

    (T.case "hardening: zero-commit PR refusal, non-fast-forward push, and cross-repo Closes"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :pr})

        ;; 1. Zero commits ahead of main: fails before pushing or creating a PR.
        (local empty (T.prepare repository "Empty PR"))
        (core.open empty)
        (local empty-tab (current-tab))
        (T.fails #(finish-pr empty) "No commits on")
        (assert (tab-valid? empty-tab) "Empty PR refusal must keep tab open")

        ;; The base switched while the dialog was open: nothing is pushed.
        (T.choose [{:match :Finish :before #(T.git root :switch :-qc :elsewhere) :answer open-pr}])
        (T.fails #(finish empty) "PR base branch changed; expected main, found elsewhere")
        (T.git root :switch :-q :main)

        ;; 2. Cross-repo issue origin produces "Closes other/repo#99".
        (local cross (T.prepare repository "Cross repo link"))
        (set-origin cross "github.com/other/repo#99")
        ;; Naming another issue, or this one without closing it, closes nothing.
        (tasks.update cross cross.title "Follows other/repo#991, see other/repo#99")
        (core.open cross)
        (T.write (.. cross.path :/cross.txt) [:cross])
        (finish-pr cross)
        (let [body (pr-body cross.pr.number)]
          (assert (body:find "Closes other/repo#99" 1 true) body))
        (local bare (T.prepare repository "No text"))
        (set-origin bare "github.com/other/repo#98")
        (tasks.update bare bare.title "")
        (core.open bare)
        (T.write (.. bare.path :/bare.txt) [:bare])
        (finish-pr bare)
        (assert (vim.startswith (pr-body bare.pr.number) "Closes other/repo#98") (pr-body bare.pr.number))
        ;; An origin that is no issue's (a hand-edited sidecar) closes nothing.
        (local odd (T.prepare repository "Odd origin"))
        (set-origin odd "github.com/other/re\\%po#99")
        (T.write (.. odd.path :/odd.txt) [:odd])
        (finish-pr odd)
        (assert (not (: (pr-body odd.pr.number) :find :Closes 1 true)) (pr-body odd.pr.number))

        ;; 3. A diverged remote branch (non-fast-forward push) reports an actionable error and keeps
        ;; the tab open. Another clone advances the remote branch.
        (local clone (.. T.temp :/other-clone))
        (T.git T.temp :clone :-b cross.branch origin clone)
        (T.git clone :config :user.email "t@t")
        (T.git clone :config :user.name :t)
        (T.write (.. clone :/remote.txt) [:remote])
        (T.git clone :add :-A)
        (T.git clone :commit :-m "remote commit")
        (T.git clone :push :origin cross.branch)

        (core.open cross)
        (local cross-tab (current-tab))
        (T.write (.. cross.path :/local.txt) [:local])
        (T.fails #(finish-pr cross) "Push failed for")
        (assert (tab-valid? cross-tab) "Failed push must keep tab open")
        (vim.cmd "tabclose!")))

    (T.case "hardening: renamed local branch updates existing PR, and non-origin remote works"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :pr})
        (T.git root :remote :rename :origin :upstream)
        (local ws (T.prepare repository "Original PR branch"))
        (core.open ws)
        (T.write (.. ws.path :/u.txt) [:1])
        (var seen nil)
        (local restore (T.stub core :changed #(set seen (?. ws :pr :state))))
        (finish-pr ws)
        (restore)
        (assert (= :open seen) "The panel shows the task in review")
        (local {: number} ws.pr)
        (local old-branch ws.branch)
        (assert (pushed? old-branch) "Branch must be pushed to upstream")

        ;; The local branch now differs from the PR's headRefName; the update goes to the same PR.
        (set ws.branch (.. old-branch :-renamed))
        (T.git root :branch :-m old-branch ws.branch)
        (core.open ws)
        (T.write (.. ws.path :/u.txt) [:2])
        (let [before (pr-count)]
          (finish-pr ws)
          (assert (= before (pr-count)) (.. "Must update existing PR #" number)))
        (assert (and (= number ws.pr.number) (= :open ws.pr.state)))
        (T.git root :remote :rename :upstream :origin)))

    (T.case "hardening: sync_prs works with 0 GitHub issues and survives transient gh errors"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :pr})
        (local ws (T.prepare repository "Zero issues sync"))
        (core.open ws)
        (T.write (.. ws.path :/z.txt) [:z])
        (finish-pr ws)

        ;; A transient gh error leaves the PR open without crashing.
        (let [result (without-gh (fn []
                                   (T.await #(core.sync_prs {: root
                                                             :host :github.com
                                                             :repo :octo/project}))))]
          (assert (and (= 0 result.merged) (= :open ws.pr.state))))

        ;; Without any issues on GitHub, sync_issues still syncs the merged PR.
        (let [gh (read-gh)]
          (set gh.issues {})
          (tset gh.prs (tostring ws.pr.number) :state :MERGED)
          (write-gh gh))
        (set T.messages [])
        (var told false)
        (let [restore (T.stub core :changed #(set told ws.finished))]
          (remote.sync_issues)
          (assert (vim.wait 3000 #(and told (T.notified :merged)) 20) (T.said))
          (restore))
        (assert (and ws.finished (= :merged ws.pr.state) (= :finished (core.status ws))))))

    (T.case "hardening: fork PRs, other-host issues, PR lookup by branch, and untracked remotes"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :pr})
        ;; No branch tracks a remote and the only remote is not named origin: push goes to that remote.
        (T.git root :remote :rename :origin :upstream)
        (T.git root :config :--unset :branch.main.remote)
        (local (ok err)
          (pcall (fn []
                   (local ws (T.prepare repository "Fork named branch"))
                   (set-origin ws "ghe.example.com/octo/project#7")
                   ;; A fork's open PR from a branch with the same name is not this task's PR.
                   (let [gh (read-gh)]
                     (tset gh.prs :90 {:number 90
                                       :title :Fork
                                       :body ""
                                       :state :OPEN
                                       :headRefName ws.branch
                                       :baseRefName :main
                                       :isCrossRepository true
                                       :url "https://github.com/octo/project/pull/90"})
                     (write-gh gh))
                   (core.open ws)
                   (T.write (.. ws.path :/fork.txt) [:1])
                   (finish-pr ws)
                   (local own ws.pr.number)
                   (assert (not= 90 own) "Must not adopt the fork's PR")
                   (assert (pushed? ws.branch) "Branch must be pushed to the sole remote")
                   ;; An issue on another host cannot be closed from this PR.
                   (assert (not (: (pr-body own) :find :Closes 1 true)) (pr-body own))

                   ;; Without a saved PR number, finishing again finds the task's own PR by branch name.
                   ;; Nothing is tracked and there are two remotes: push goes to origin.
                   (T.git root :remote :rename :upstream :origin)
                   (T.git root :remote :add :backup :/nowhere)
                   (T.git root :branch :--unset-upstream ws.branch)
                   (set ws.pr nil)
                   (core.save ws)
                   (core.open ws)
                   (T.write (.. ws.path :/fork.txt) [:2])
                   (let [before (pr-count)]
                     (finish-pr ws)
                     (assert (and (= own ws.pr.number) (= before (pr-count))) (vim.inspect ws.pr))))))
        (: (vim.system [:git :-C root :remote :rename :upstream :origin]) :wait)
        (: (vim.system [:git :-C root :remote :remove :backup]) :wait)
        (: (vim.system [:git :-C root :branch :--set-upstream-to :origin/main :main]) :wait)
        (assert ok err)))

    (T.case "draft PR creation and PR statusCheckRollup syncing"
      (fn []
        (T.configure {:remote_enabled true :finish_mode :ask})
        (local ws (T.prepare repository "Draft PR task"))
        (core.open ws)
        (T.write (.. ws.path :/draft.txt) [:v1])
        (set T.messages [])
        (T.choose [{:match :Finish :answer "Commit, push and open draft PR"}])
        (finish ws)
        (assert (T.has (table.concat T.messages "\n") "Opened draft PR #") (table.concat T.messages "\n"))
        (local state (read-gh))
        (local pr-entry (. state.prs (tostring ws.pr.number)))
        (assert (= true pr-entry.isDraft) (vim.inspect pr-entry))
        ;; Passing, pending, and failing statusCheckRollup update workspace.pr.checks via sync_prs.
        (local gh-repo (T.await #(core.repository root :github)))
        (each [_ [rollup expected]
               (ipairs [[[{:conclusion :SUCCESS :status :COMPLETED}] :passing]
                        [[{:status :IN_PROGRESS}] :pending]
                        [[{:conclusion :FAILURE :status :COMPLETED}] :failing]])]
          (set pr-entry.statusCheckRollup rollup)
          (write-gh state)
          (T.await #(core.sync_prs gh-repo))
          (assert (= expected ws.pr.checks) (.. expected " expected, got " (tostring ws.pr.checks))))
        (T.await #(core.delete ws))))))

(T.issue :malformed-issues
  (fn []
    (local github (require :taskbay.remotes.github))
    (T.case "unusable names are left out, an issue without a title is refused"
      (fn []
        (let [issue (github.normalise {:number 1 :title :t :labels [false {:name :a} {:name {}} 3] :assignees 7})]
          (assert (vim.deep_equal [:a] issue.labels) (vim.inspect issue))
          (assert (vim.deep_equal [] issue.assignees)))
        (T.stub core :run #{:stdout "{\"number\": 1}"})
        (T.fails #(github.get {:host :github.com :repo :o/r :number 1}) "Unexpected issue data from gh")))))

(T.done "regressions: tracker (#19, #65, #74, #80, #83)")
