;; Cross-module hardening: literal buffer lookup, unloaded buffer E95 collisions, settings and
;; baseline validation, session header binary rewrite, duplicate/uppercase fields, GitHub output
;; guards, standby command replay without Ex injection, gitcommit startup skip, and symlink sends.
(local T ((require :lib) {:name :regression-87}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local remote (require :taskbay.remote))
(local github (require :taskbay.remotes.github))
(local ui (require :taskbay.ui))
(local terminal (require :taskbay.terminal))
(local pi (require :taskbay.agents.pi))

(local repo1 (T.create_repository :repo1))
(local repo-bracket (T.create_repository "repo[1]"))
(core.setup)

(local valid? vim.api.nvim_buf_is_valid)
(local buf-name vim.api.nvim_buf_get_name)

(fn unloaded? [buf] (and (not (vim.api.nvim_buf_is_loaded buf)) (valid? buf)))
(fn set-lines [buf lines] (vim.api.nvim_buf_set_lines buf 0 -1 false lines))

;; A loaded buffer for path.
(fn load [path]
  (let [buf (vim.fn.bufadd path)]
    (vim.fn.bufload buf)
    buf))

;; The buffer of path once its task is attached.
(fn wait-for-task [path]
  (var buf -1)
  (assert (vim.wait 2000 (fn []
                           (set buf (core.find_buffer path))
                           (and (<= 0 buf) (not= nil (. vim.b buf :taskbay_task)))) 10))
  buf)

(T.case "find_buffer avoids bufnr glob collisions and rename_buffer clears unloaded E95 buffers"
  (fn []
    (local task1 (tasks.create repo1 "Same slug"))
    (local task-bracket (tasks.create repo-bracket "Same slug"))
    (local path1 (tasks.file task1))
    (local path-bracket (tasks.file task-bracket))
    (local buf1 (load path1))
    ;; vim.fn.bufnr(path-bracket) treats "[1]" as a file pattern matching "repo1"; find_buffer must
    ;; not.
    (assert (= buf1 (core.find_buffer path1)))
    (assert (= -1 (core.find_buffer path-bracket))
            "Bracketed path must not match sibling directory buffer")

    ;; An unloaded buffer holding the destination path must not cause E95 on rename_buffer.
    (local stale (load path-bracket))
    (vim.cmd (.. "bunload " stale))
    (assert (unloaded? stale))
    (local active (vim.api.nvim_create_buf true false))
    (set-lines active ["# Same slug"])
    (core.rename_buffer active path-bracket)
    (assert (not (valid? stale)) "Unloaded colliding buffer must be deleted")
    (assert (= path-bracket (buf-name active)))

    ;; Unloaded task and worktree buffers are wiped on delete_pending and delete.
    (vim.cmd (.. "bunload! " active))
    (assert (unloaded? active))
    (T.choose [{:match :Delete :answer "Delete task file"}])
    (T.await #(core.delete_pending task-bracket))
    (assert (not (valid? active)) "Unloaded task buffer must be wiped when task is deleted")

    (local ws (T.prepare repo1 "Unloaded worktree buffer"))
    (local file (.. ws.path :/note.txt))
    (T.write file [:hello])
    (local buf (load file))
    (vim.cmd (.. "bunload " buf))
    (assert (unloaded? buf))
    (T.choose [{:match :Delete :answer "Delete workspace"}])
    (T.await #(core.delete ws))
    (assert (not (valid? buf)) "Unloaded worktree buffer must be wiped when workspace is deleted")))

(T.case "compose renames cleanly even if an unloaded buffer already holds the allocated task path"
  (fn []
    (local next-path (.. repo-bracket.root :/.tasks/001-composed-task.md))
    (local ghost (vim.fn.bufadd next-path))
    (tset vim.bo ghost :buflisted true)
    (assert (not (vim.api.nvim_buf_is_loaded ghost)))
    (var created nil)
    (editor.compose repo-bracket (fn [target] (set created target)))
    (local buf (vim.api.nvim_get_current_buf))
    (set-lines buf ["# Composed task" "" :Body])
    (vim.cmd "silent write")
    (assert (vim.wait 2000 #(not= nil created) 10) "compose must finish creating task")
    (assert (and (not (valid? ghost)) (= next-path (buf-name buf))))))

(T.case "follow_rename preserves unsaved edits made before its scheduled write fires"
  (fn []
    (local task (tasks.create repo1 "Before rename"))
    (editor.open task)
    (local buf (wait-for-task (tasks.file task)))
    (set-lines buf ["# After rename" "" "Saved body"])
    (vim.api.nvim_buf_call buf #(vim.cmd "silent write"))
    ;; Wait until follow_rename renames the file on disk, then edit the buffer before vim.schedule
    ;; runs.
    (local new-path (.. repo1.root :/.tasks/ (: "%03d-after-rename.md" :format task.number)))
    (assert (vim.wait 2000 #(not= nil (vim.uv.fs_stat new-path)) 5))
    (vim.api.nvim_buf_set_lines buf 2 3 false ["Unsaved edit after write"])
    (assert (. vim.bo buf :modified))
    (T.sleep 80)
    (assert (= new-path (buf-name buf)) "Buffer must follow the renamed task path")
    (assert (. vim.bo buf :modified) "Unsaved buffer modification must remain marked modified")
    (let [saved (core.read new-path)]
      (assert (and (saved:find "Saved body" 1 true) (not (saved:find "Unsaved edit" 1 true)))
              "Scheduled rename callback must not flush unsaved edits to disk"))
    (tset vim.bo buf :modified false)))

(T.case "settings validation rejects non-table taskbay, invalid keys, and empty or root state_dir"
  (fn []
    (local saved vim.g.taskbay)
    (fn bad [value expected]
      (set vim.g.taskbay value)
      (let [(ok err) (pcall core.settings)]
        (set vim.g.taskbay saved)
        (assert (and (not ok) (: (tostring err) :find expected 1 true))
                (.. "Expected " expected ", got " (tostring err)))))
    (fn bad-option [options expected] (bad (vim.tbl_extend :force saved options) expected))
    (bad :not-a-table "vim.g.taskbay must be a table")
    (bad-option {:max_agents 1.5} "taskbay.max_agents must be a positive integer")
    (T.configure {:agent "../pi"})
    (T.fails core.agent "Unknown agent: ../pi")
    (set vim.g.taskbay saved)
    (bad-option {:keys :bad} "taskbay.keys must be a table")
    (bad-option {:keys {:panel ""}} :taskbay.keys.panel)
    (bad-option {:keys {:panel 42}} :taskbay.keys.panel)
    (bad-option {:state_dir "   "} :taskbay.state_dir)
    (bad-option {:state_dir "/"} :taskbay.state_dir)))

(T.case "home, sync_prs, and move_session tolerate broken symlinks and preserve JSONL payloads"
  (fn []
    (local broken (.. T.temp :/broken-worktree))
    (assert (vim.uv.fs_symlink (.. T.temp :/does-not-exist) broken))
    (tset core.workspaces :broken-ws {:id :broken-ws
                                      :source :local
                                      :host :local
                                      :repo :repo1
                                      :number 99
                                      :path broken
                                      :task_root broken
                                      :common repo1.common
                                      :pr {:number 1 :state :open}})
    (let [restore (T.stub core :remote #{:pr_status #{:number 1 :state :merged}})
          (ok err) (pcall (fn []
                            (assert (= repo1.root (core.home repo1.root)))
                            (let [result (core.sync_prs {:root repo1.root
                                                         :host :github.com
                                                         :repo :o/r})]
                              (assert (= 0 result.merged)))))]
      (restore)
      (tset core.workspaces :broken-ws nil)
      (assert ok err))

    ;; Retitling a workspace moves its worktree and rewrites only line 1 of session_file in binary
    ;; mode.
    (local (ws task) (T.prepare repo1 "Session move original"))
    (local session-path (.. T.temp :/session.jsonl))
    (local tail (.. "{\"type\":\"message\",\"text\":\"line 2\"}\n"
                    "{\"type\":\"raw\",\"keep\":  true }\n"))
    (fn write-session [cwd]
      (core.write session-path
                  (.. (vim.json.encode {:type :session :id ws.session : cwd}) "\n" tail)))
    (fn retitle [title]
      (tasks.update task title :Body)
      (set ws.title title)
      (T.await #(core.refresh ws)))
    (write-session ws.path)
    (set ws.session_file session-path)
    (core.save ws)
    (retitle "Session move retitled")
    (let [rewritten (T.read_bytes session-path)
          newline (assert (rewritten:find "\n" 1 true))
          header (vim.json.decode (rewritten:sub 1 (- newline 1)))]
      (assert (= ws.path header.cwd) "Header cwd must update to moved worktree")
      (assert (= tail (rewritten:sub (+ 1 newline)))
              "Subsequent JSONL lines and trailing newline must stay byte-identical"))

    ;; A broken symlink in session header.cwd is ignored without throwing or warning.
    (write-session broken)
    (let [before (length T.messages)]
      (retitle "Session move third")
      (assert (not (T.notified "Could not" before))
              (.. "Unmatched broken header.cwd must not warn: " (T.said))))))

(T.case "store metadata, imported_map, read_baseline, and fields handle corrupt JSON arrays and casing"
  (fn []
    (local task (tasks.create repo1 "Array meta"))
    (T.write (tasks.meta_path task) ["[1, 2, 3]"])
    (T.fails #(tasks.get_meta task) "Task metadata must be one JSON object")
    (vim.fn.delete (tasks.meta_path task))

    ;; imported_map ignores 000.json and JSON array sidecars during import.
    (local zero-sidecar (.. repo1.root :/.tasks/000.json))
    (local array-sidecar (.. repo1.root :/.tasks/999.json))
    (T.write zero-sidecar ["{\"origin\":\"github.com/o/r#7\"}"])
    (T.write array-sidecar ["[\"not-an-object\"]"])
    (T.configure {:remote_enabled true})
    (local run core.run)
    (local restore
      (T.stub core :run
              (fn [argv ...]
                (if (not= :gh (. argv 1)) (run argv ...)
                    (= :repo (. argv 2))
                    {:code 0
                     :stdout "{\"nameWithOwner\":\"o/r\",\"url\":\"https://github.com/o/r\"}"}
                    {:code 0
                     :stdout (.. "{\"number\":7,\"title\":\"Issue seven\",\"body\":\"Body\","
                                 "\"state\":\"OPEN\"}")}))))
    (local (ok err)
      (pcall (fn []
               (let [before (length T.messages)]
                 (T.choose [{:match "Import o/r#7" :answer :Cancel}])
                 (remote.import_issues {:source :github
                                        :host :github.com
                                        :repo :o/r
                                        :root repo1.root} [{:number 7}])
                 (assert (vim.wait 2000 #(not= nil (vim.uv.fs_stat zero-sidecar)) 10))
                 (T.sleep 80)
                 (assert (= before (length T.messages))
                         "Cancelled import must not warn on 000.json/array sidecars"))

               ;; Remote draft with corrupt baseline is rejected cleanly and recovered by reload.
               (local issue {:source :github
                             :host :github.com
                             :repo :o/r
                             :number 7
                             :path repo1.root})
               (editor.open issue)
               (local (draft-path baseline-path) (editor.paths issue))
               (local draft (wait-for-task draft-path))
               (assert baseline-path)
               (T.write baseline-path ["[]"])
               (T.fails #(editor.read_baseline baseline-path) "Draft baseline is corrupt")
               (T.fails #(editor.fields issue) "Draft baseline is corrupt")
               (let [first (+ 1 (length T.messages))]
                 (editor.publish draft)
                 (assert (vim.wait 2000 #(T.notified "Draft baseline is corrupt" first) 10)
                         (T.said)))

               ;; Reloading replaces the corrupt baseline cleanly.
               (T.choose [{:match "Discard buffer edits" :answer "Replace local draft"}])
               (let [first (+ 1 (length T.messages))]
                 (editor.open issue true)
                 (assert (vim.wait 2000
                                   (fn []
                                     (let [(ok baseline) (pcall editor.read_baseline baseline-path)]
                                       (and ok (= 7 baseline.target.number))))
                                   10)
                         (table.concat (vim.list_slice T.messages first) "\n")))

               ;; A baseline of another issue is refused.
               (let [baseline (editor.read_baseline baseline-path)
                     first (+ 1 (length T.messages))]
                 (set baseline.target.number 8)
                 (T.write baseline-path [(vim.json.encode baseline)])
                 (editor.open issue)
                 (assert (vim.wait 2000 #(T.notified "Task identity does not match" first) 10) (T.said))))))
    (restore)
    (T.configure {:remote_enabled false})
    (vim.fn.delete zero-sidecar)
    (vim.fn.delete array-sidecar)
    (assert ok err)

    ;; editor.values deduplicates comma-separated items and normalises uppercase state.
    (let [{: labels : assignees : state : relations}
          (editor.values ["labels: bug, docs, bug, , docs"
                          "assignees: alice, alice, bob"
                          "state: CLOSED"
                          "blocks: #1, #2, #1"])]
      (assert (vim.deep_equal labels [:bug :docs]) (vim.inspect labels))
      (assert (vim.deep_equal assignees [:alice :bob]) (vim.inspect assignees))
      (assert (= :closed state) state)
      (assert (and (= 2 (length relations)) (= "#1" (. relations 1 :target))
                   (= "#2" (. relations 2 :target)))))))

(T.case "github driver validates JSON shapes, repository fields, issue/PR numbers, and open PR lookup"
  (fn []
    (var seen-state nil)
    (var output :not-json)
    (local run core.run)
    (local restore (T.stub core :run
                           (fn [argv ...]
                             (if (not= :gh (. argv 1))
                                 (run argv ...)
                                 (do
                                   (each [i arg (ipairs argv)]
                                     (when (= :--state arg) (set seen-state (. argv (+ 1 i)))))
                                   {:code 0 :stdout output})))))
    (local repo {:root repo1.root :host :github.com :repo :o/r :source :github})
    (fn repository [] (T.await #(github.repository repo1.root)))
    (local (ok err)
      (pcall (fn []
               (T.fails repository "Unexpected JSON output from gh")
               (set output "{\"nameWithOwner\":\"o/r\",\"url\":\"ssh://github.com/o/r\"}")
               (T.fails repository "Unexpected repository details from gh")
               (set output "[{\"title\":\"Missing number\"}]")
               (T.fails #(github.list repo nil 10) "Unexpected issue data from gh")
               (T.fails #(github.normalise {:number 0}) "Unexpected issue data from gh")
               (set output "{\"number\":0,\"state\":\"OPEN\"}")
               (T.fails #(github.pr_status repo 0) "Unexpected PR data from gh")
               (set output (.. "[{\"number\":12,\"url\":\"https://github.com/o/r/pull/12\","
                               "\"state\":\"OPEN\",\"headRefName\":\"feat\","
                               "\"isCrossRepository\":false}]"))
               (let [pr (github.find_pr repo :feat)]
                 (assert (= :open seen-state)
                         "find_pr must query --state open so closed PRs never shadow active ones")
                 (assert (and pr (= 12 pr.number) (= :open pr.state)))))))
    (restore)
    (assert ok err)))

(T.case "standby command replay rejects trailing args and never executes pipe-separated Ex commands"
  (fn []
    (vim.cmd "silent! tabonly!")
    (set vim.t.taskbay_workspace nil)
    (vim.cmd :enew)
    (vim.cmd.cd repo1.root)
    (ui.standby)
    (T.fails #(vim.cmd "Taskbay unexpected") "Trailing characters")
    (ui.standby)
    (rawset _G :_taskbay_injected nil)
    (vim.cmd "TaskbayNew Pipe title | lua _G._taskbay_injected = true")
    (assert (vim.wait 2000
                      (fn []
                        (accumulate [found false _ item (ipairs (tasks.list repo1)) &until found]
                          (not= nil (item.title:find "Pipe title | lua" 1 true))))
                      10)
            "Literal title with pipe must be created as a single task")
    (assert (= nil (rawget _G :_taskbay_injected))
            "Pipe in :TaskbayNew from standby must not execute Lua/Ex code")))

(T.case "terminal startup skips git filetypes and send handles directories and broken symlinks"
  (fn []
    (var started false)
    (let [restore (T.stub terminal :toggle #(set started true))
          nvim vim.env.NVIM]
      (set vim.env.NVIM nil)
      (T.configure {:startup_agent true :pi {:cmd :sh}})
      (vim.cmd :enew)
      (set vim.bo.filetype :gitcommit)
      (terminal.startup 0)
      (set vim.env.NVIM nvim)
      (T.configure {:startup_agent false :pi {:cmd (.. T.plugin :/tests/fixtures/pi_agent.py)}})
      (restore))
    (assert (not started) "startup must not open an agent for gitcommit buffers")

    (local ws (T.prepare repo1 "Send guards"))
    (core.open ws)
    (T.job ws)
    (fn send-reports [buf text]
      (vim.api.nvim_set_current_buf buf)
      (set T.messages [])
      (terminal.send false)
      (assert (T.notified text) (T.said)))
    (send-reports (vim.fn.bufadd ws.path) "Only file buffers can be sent")
    (let [link (.. ws.path :/dangling.lua)]
      (assert (vim.uv.fs_symlink (.. ws.path :/missing-target.lua) link))
      (let [buf (vim.fn.bufadd link)]
        (tset vim.bo buf :buftype "")
        (send-reports buf "outside the current task's worktree")))))

(T.case "pi driver rejects whitespace cmd, flag-like provider/model, and unreadable or broken sessions"
  (fn []
    (local saved vim.g.taskbay.pi)
    (fn bad [opts expected]
      (T.configure {:pi opts})
      (let [(ok err) (pcall pi.command {:session :s :name :n})]
        (T.configure {:pi saved})
        (assert (and (not ok) (: (tostring err) :find expected 1 true))
                (.. "Expected " expected ", got " (tostring err)))))
    (bad {:cmd "   "} :pi.cmd)
    (bad {:cmd saved.cmd :provider :-p :model :m} :pi.provider)
    (bad {:cmd saved.cmd :provider :p :model :--bad} :pi.model)
    (bad {:cmd saved.cmd :model "   "} :pi.model)

    (local ws {:path repo1.root :session :sess-1})
    (assert (= false (pi.session_matches (.. T.temp :/no-such-session.jsonl) ws)))
    (assert (= false (pi.session_matches T.temp ws)))
    (let [session (.. T.temp :/broken-cwd-session.jsonl)
          dangling (.. T.temp :/dangling-cwd)]
      (assert (vim.uv.fs_symlink (.. T.temp :/nowhere) dangling))
      (core.write session (vim.json.encode {:type :session :id :sess-1 :cwd dangling}))
      (assert (= false (pi.session_matches session ws)))
      (each [id own (pairs {:sess-1 true :sess-2 false})]
        (core.write session (vim.json.encode {:type :session : id :cwd repo1.root}))
        (assert (= own (pi.session_matches session ws)) id)))))

(T.done "regression #87: cross-module hardening")
