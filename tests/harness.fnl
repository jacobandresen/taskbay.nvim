;; Shared harness for end-to-end taskbay tests: an embedded Neovim driven through RPC with real
;; keystrokes. It boots tests/init.fnl: taskbay alone, or with
;; TASKBAY_E2E_CONFIG=dotfiles (or opts.config :dotfiles) the config of the dotfiles that carry the
;; plugin.
;; opts.name, and T.case, T.done and TASKBAY_TEST_KEEP=1: see lib.fnl, which this builds on.
;; opts.lib: the test's own instance of lib.fnl, when it has one.
;; opts.stub: replace pi with the scripted offline agent (default true).
;; opts.env: extra environment for the editor and the pi processes it starts.
;; opts.faults: put tests/fixtures/fail.py in front of gh and git; the editor's TASKBAY_FAIL and
;; TASKBAY_SLOW, set with (H.lua #(set vim.env.TASKBAY_FAIL ...)), then fail or delay
;; matching calls.
(local uv vim.uv)
(local quote-arg vim.fn.shellescape)

;; Functions for the editor ----------------------------------------------------------------------
;; They are sent as bytecode, so they must not use locals from outside themselves.

;; What the user and the agents see now, for failure messages.
(fn editor-state []
  (let [core (require :taskbay.core)
        lines (vim.deepcopy (or _G.e2e_messages []))]
    (fn add [line] (table.insert lines line))
    (when (not= vim.notify _G.e2e_notify)
      (add "-- vim.notify was replaced; capture incomplete"))
    (add (: "-- mode=%s ft=%s buftype=%s tabs=%d" :format (vim.fn.mode) vim.bo.filetype
            vim.bo.buftype (length (vim.api.nvim_list_tabpages))))
    (each [id workspace (pairs core.workspaces)]
      (let [job (. core.jobs id)]
        (add (: "-- task %d %s activity=%s seq=%s model=%s" :format workspace.number
                (core.status workspace) (or (and job job.activity) "-")
                (or (and job (tostring job.sequence)) "-") (or (and job (tostring job.model)) "-")))
        (when (and job (vim.api.nvim_buf_is_valid job.buf))
          (let [screen (vim.tbl_filter #(not= "" (vim.trim $1))
                                       (vim.api.nvim_buf_get_lines job.buf 0 -1 false))]
            (each [_ line (ipairs (vim.list_slice screen (math.max 1 (- (length screen) 11))))]
              (add (.. "   | " line)))))))
    (each [_ win (ipairs (vim.api.nvim_list_wins))]
      (let [config (vim.api.nvim_win_get_config win)]
        (when (not= "" config.relative) (add (.. "-- float " (vim.inspect config.title))))))
    (each [_ line (ipairs (vim.split (vim.fn.execute :messages) "\n"))]
      (add (.. ":messages " line)))
    lines))

;; Defines _G.e2e, which inspects editor state for the tests.
(fn install-helpers [picker-file]
  ;; Record every notification, even after a plugin installs its own vim.notify.
  (set _G.e2e_messages [])
  (var notify (rawget vim :notify))
  (fn capture [message ...]
    (table.insert _G.e2e_messages (tostring message))
    (notify message ...))
  (rawset vim :notify nil)
  (let [meta (getmetatable vim)
        {: __index : __newindex} meta]
    (set meta.__index
         (fn [t key]
           (if (= :notify key) capture
               (or (and (= :function (type __index)) (__index t key)) (. __index key)))))
    (set meta.__newindex
         (fn [t key value]
           (if (= :notify key) (set notify value)
               __newindex (__newindex t key value)
               (rawset t key value)))))
  (local core (require :taskbay.core))
  (local e2e {:live #(core.live)
              :prompt_open #(= :c (vim.fn.mode))
              :picker (dofile picker-file)})
  (set _G.e2e e2e)
  (fn e2e.by_number [number]
    (accumulate [found nil _ workspace (pairs core.workspaces) &until found]
      (when (= number workspace.number) workspace)))
  (fn e2e.job [number]
    (let [workspace (e2e.by_number number)]
      (and workspace (. core.jobs workspace.id))))
  ;; Returns the lines and the window of the float with this title.
  (fn e2e.float_lines [title]
    (let [win (accumulate [found nil _ win (ipairs (vim.api.nvim_list_wins)) &until found]
                (let [config (vim.api.nvim_win_get_config win)]
                  (when (and (not= "" config.relative)
                             (: (vim.inspect config.title) :find title 1 true))
                    win)))]
      (when win
        (values (vim.api.nvim_buf_get_lines (vim.api.nvim_win_get_buf win) 0 -1 false) win))))
  (fn e2e.dashboard_row [number]
    (accumulate [found nil row line (ipairs (or (e2e.float_lines :Tasks) [])) &until found]
      (when (line:find (.. " #" number " ") 1 true) row)))
  nil)

;; The broken invariants since the last check (see check-invariants).
(fn find-problems [allowed]
  (let [core (require :taskbay.core)
        problems []]
    (fn check [text]
      (when (and (or (text:find "E%d+:") (text:find "stack traceback" 1 true))
                 (not (accumulate [ok nil _ pattern (ipairs allowed) &until ok]
                        (text:find pattern 1 true))))
        (table.insert problems text)))
    (each [_ job (pairs core.jobs)]
      (when (and job.buf (< 1 (length (vim.fn.win_findbuf job.buf))))
        (table.insert problems "agent shown twice")))
    (each [_ tab (ipairs (vim.api.nvim_list_tabpages))]
      (let [agents (vim.tbl_filter #(. vim.b (vim.api.nvim_win_get_buf $1) :taskbay_agent)
                                   (vim.api.nvim_tabpage_list_wins tab))]
        (when (< 1 (length agents)) (table.insert problems "two agents in one tab"))))
    (for [index (+ 1 (or _G.e2e_checked 0)) (length _G.e2e_messages)]
      (check (. _G.e2e_messages index)))
    (set _G.e2e_checked (length _G.e2e_messages))
    ;; :messages holds only what was displayed; errors caught with pcall never appear there.
    (let [history (. (vim.api.nvim_exec2 :messages {:output true}) :output)
          seen (or _G.e2e_history "")
          new (if (vim.startswith history seen) (history:sub (+ 1 (length seen))) history)]
      (set _G.e2e_history history)
      ;; One check for the whole new text: an error and its stack traceback span several lines.
      (when (not= "" new) (check new)))
    problems))

(fn arrange-windows [kind]
  (let [core (require :taskbay.core)
        workspace (core.current)]
    (assert workspace "H.layout needs a task tab")
    (if (= :single_tab kind)
        (vim.cmd :tabonly!)
        (do
          (assert (= :agent_only kind) (.. "Unknown layout " (tostring kind)))
          (let [job (. core.jobs workspace.id)]
            (assert job "H.layout agent_only needs the task's agent")
            (each [_ win (ipairs (vim.api.nvim_tabpage_list_wins 0))]
              ;; Floating windows (notifications, pickers) are not part of the tab's layout.
              (when (and (= "" (. (vim.api.nvim_win_get_config win) :relative))
                         (not= job.buf (vim.api.nvim_win_get_buf win)))
                (vim.api.nvim_win_close win true))))))))

(fn started? []
  (and (= 1 vim.v.vim_did_enter) (not= nil (. package.loaded :taskbay.ui))
       (= 2 (vim.fn.exists ":Taskbay"))
       (or (not package.loaded.lazy)
           (not (. (require :lazy.core.config) :plugins :noice.nvim))
           (not= nil package.loaded.noice))))

;; Harness ---------------------------------------------------------------------------------------

(fn [?opts]
  (local opts (or ?opts {}))
  (local T (or opts.lib ((require :lib) {:name (or opts.name :e2e)})))
  (local {: temp : plugin} T)
  (local fixtures (.. plugin :/tests/fixtures/))
  ;; Another Git repository next to H.repo: files (path -> lines) committed on main. Returns its
  ;; directory.
  (fn create-repository [name ?files] (. (T.create_repository name ?files) :root))
  (local repo (create-repository :project
                                 {:README.md ["# Project" "" "Fixture for taskbay tests."]
                                  :app.py ["def greet():" "    return 'hi'"]}))
  (fn sh [argv ?cwd] (T.sh argv (or ?cwd repo)))
  (local log-file (.. temp :/agents.jsonl))
  (local release (.. temp :/release))
  (local verbose? (= :1 vim.env.TASKBAY_E2E_VERBOSE))
  (vim.fn.mkdir (.. temp :/data/nvim) :p)
  (assert (uv.fs_symlink (.. (vim.fn.stdpath :data) :/lazy) (.. temp :/data/nvim/lazy)))
  ;; The editor keeps its default "pi" command; PATH resolves it to the scripted agent.
  (when (not= false opts.stub)
    (T.script :pi (.. "exec python3 " (quote-arg (.. fixtures :pi_agent.py)) " \"$@\"")))
  (when opts.faults (T.faults))
  (vim.fn.writefile [(.. "dofile(" (vim.inspect (.. plugin :/tests/init.lua)) ")")]
                    (.. temp :/init.lua))

  (local env (vim.tbl_extend :force (vim.fn.environ)
                             {:TASKBAY_E2E_CONFIG (or opts.config vim.env.TASKBAY_E2E_CONFIG)
                              :XDG_DATA_HOME (.. temp :/data)
                              :XDG_STATE_HOME (.. temp :/state)
                              :XDG_CACHE_HOME (.. temp :/cache)
                              :NVIM_LOG_FILE (.. temp :/nvim.log)
                              :PI_E2E_LOG log-file
                              :PI_E2E_RELEASE release}))
  (local env-list (icollect [key value (pairs (vim.tbl_extend :force env (or opts.env {})))]
                    (.. key "=" value)))

  ;; RPC -----------------------------------------------------------------------------------------

  (var (input output errors process) nil)
  (var replies {})
  (var stderr [])
  (var exited nil)
  (var sequence 0)

  (fn close-editor []
    (when (and process (= nil exited))
      ;; :qa! runs VimLeavePre, which stops the editor's pi jobs; SIGKILL would orphan them.
      (pcall #(input:write (vim.mpack.encode [2 :nvim_command [:qa!]])))
      (vim.wait 5000 #(not= nil exited) 25)
      (when (= nil exited) (process:kill :sigkill))
      (vim.wait 500))
    (each [_ handle (ipairs [input output errors process])]
      (when (and handle (not (handle:is_closing))) (handle:close))))

  (fn start-editor [?cwd]
    (close-editor)
    (set input (assert (uv.new_pipe false)))
    (set output (assert (uv.new_pipe false)))
    (set errors (assert (uv.new_pipe false)))
    (set replies {})
    (set stderr [])
    (set exited nil)
    (set process (assert (uv.spawn :nvim
                                   {:args [:--embed :-i :NONE :-u (.. temp :/init.lua) :README.md]
                                    :cwd (or ?cwd repo)
                                    :env env-list
                                    :stdio [input output errors]}
                                   #(set exited $1))))
    (let [unpacker (vim.mpack.Unpacker)]
      (output:read_start
        (fn [err data]
          (assert (not err) err)
          (when data
            (var position 1)
            (while (<= position (length data))
              (let [(message next-position) (unpacker data position)]
                (set position next-position)
                (when (and message (= 1 (. message 1)))
                  (tset replies (. message 2) message))))))))
    (errors:read_start (fn [_ data] (when data (table.insert stderr data)))))

  (fn request [method args timeout]
    (set sequence (+ 1 sequence))
    (let [id sequence]
      (input:write (vim.mpack.encode [0 id method args]))
      (vim.wait timeout #(or (not= nil (. replies id)) (not= nil exited)) 5)
      (. replies id)))

  ;; A blocking prompt (hit-enter after an error) defers non-fast requests; fast
  ;; nvim_get_mode and nvim_input still answer, so name the prompt and dismiss it.
  (fn timeout-message [method]
    (let [mode (. (or (request :nvim_get_mode [] 10000) []) 4)]
      (if (and (= :table (type mode)) mode.blocking)
          (do
            (request :nvim_input [:<CR>] 10000)
            (let [seen (. (or (request :nvim_exec2 [:messages {:output true}] 10000) []) 4)]
              (: "%s blocked at a prompt (mode %s)\n:messages\n%s" :format method mode.mode
                 (if (= :table (type seen)) seen.output "(unavailable)"))))
          (.. method " timed out: " (table.concat stderr)))))

  (fn rpc [method ...]
    (let [reply (request method [...] (or opts.rpc_timeout (tonumber (or vim.env.TASKBAY_RPC_TIMEOUT 10000))))]
      (when (and (not reply) (= nil exited)) (error (timeout-message method) 2))
      (assert reply (.. "Editor exited during " method))
      (when (not= vim.NIL (. reply 3)) (error (.. method ": " (vim.inspect (. reply 3))) 2))
      (. reply 4)))

  ;; Runs a function in the editor. It is sent as bytecode, so it must not use locals from outside
  ;; itself: pass values as arguments.
  (fn in-editor [work ...]
    (assert (= 0 (. (debug.getinfo work :u) :nups))
            "A function for the editor cannot use outer locals; pass arguments")
    (rpc :nvim_exec_lua "return loadstring((...))(select(2, ...))" [(string.dump work) ...]))

  (fn keys [text]
    (rpc :nvim_input text)
    nil)

  (fn messages []
    (let [(ok state) (pcall in-editor editor-state)]
      (if ok (table.concat state "\n")
          (.. "(editor state unavailable: " (tostring state) ")"))))

  ;; Waits until code (as for lua) returns true.
  (fn wait-for [label code ?timeout ...]
    (when (= :1 vim.env.TASKBAY_E2E_TRACE) (print (.. "  wait: " label)))
    (let [args [...]
          deadline (+ (uv.now) (or ?timeout 8000))]
      ;; Poll without nesting vim.wait: rpc must be able to time out on its own.
      (while (not= true (in-editor code (unpack args)))
        (assert (< (uv.now) deadline) (.. label "\nMessages:\n" (messages)))
        (vim.wait 25)
        (uv.update_time))))

  ;; Steps ---------------------------------------------------------------------------------------

  (fn agents []
    (if (uv.fs_stat log-file)
        (icollect [_ line (ipairs (vim.fn.readfile log-file))] (vim.json.decode line))
        []))

  ;; Choose the row with this text in the picker or menu that opens.
  (fn pick [text]
    (wait-for (.. "A picker must offer " text)
              #(let [picker (_G.e2e.picker)] (and (not= nil picker) (not= nil (picker.row $))))
              15000 text)
    (keys (.. (in-editor #((. (_G.e2e.picker) :row) $) text) :G))
    (wait-for (.. "The cursor must reach " text)
              #(let [picker (_G.e2e.picker)]
                 (and (not= nil picker) (not= nil (: (picker.current) :find $ 1 true))))
              5000 text)
    (keys :<CR>))

  ;; Checks between steps: an agent's terminal shows in at most one window and a tab shows one
  ;; agent, and no Neovim error (E123:) or Lua stack trace was shown since the last check, as a
  ;; notification or in :messages. H.allow(text) accepts errors containing text, for steps that
  ;; cause them on purpose.
  (local allowed [])
  (fn allow [text] (table.insert allowed text))
  (fn check-invariants []
    (let [problems (in-editor find-problems allowed)]
      (assert (= 0 (length problems)) (.. "Invariant broken:\n" (table.concat problems "\n")))))

  (fn step [name]
    (when (and process (= nil exited)) (check-invariants))
    (when verbose? (print (.. "e2e: " name))))

  ;; Arrange the windows into a known awkward state: "agent_only" closes every window in the task
  ;; tab except the agent's, "single_tab" closes every tab except the task tab.
  (fn layout [kind]
    (in-editor arrange-windows kind)
    nil)

  ;; Open the panel and put the cursor on task number's row.
  (fn panel-row [number]
    (keys :<Esc><Space>aw)
    (wait-for (.. "The panel must list task " number) #(not= nil (_G.e2e.dashboard_row $1)) 8000
              number)
    (in-editor #(vim.api.nvim_win_set_cursor 0 [(_G.e2e.dashboard_row $1) 0]) number))

  ;; Open task number's diff picker and pick file.
  (fn diff [number file]
    (panel-row number)
    (keys :d)
    (pick file))

  ;; Open task number's Fields tab.
  (fn fields [number]
    (panel-row number)
    (keys :f)
    (wait-for "The Fields tab must open"
              #(not= nil (: (vim.api.nvim_buf_get_name 0) :find "task://fields/" 1 true))))

  ;; The offline GitHub CLI (tests/fixtures/gh_stub.py) for the editor, seeded with issues (as gh
  ;; issue view --json returns them). calls(verb?) returns the argv of every gh call, or only of
  ;; "issue <verb>".
  (fn gh [?issues]
    (let [dir (.. temp :/gh)
          issues-file (.. dir :/issues.json)
          log (.. dir :/calls.jsonl)
          seeded (collect [_ issue (ipairs (or ?issues []))] (tostring issue.number) issue)]
      (vim.fn.mkdir dir :p)
      (vim.fn.writefile [(vim.json.encode {:issues (if (next seeded) seeded (vim.empty_dict))})]
                        issues-file)
      (T.script :gh (.. "GH_STUB_DIR=" (quote-arg dir) " exec python3 "
                        (quote-arg (.. fixtures :gh_stub.py)) " \"$@\""))
      {: dir
       :issue (fn [number]
                (let [data (vim.json.decode (table.concat (vim.fn.readfile issues-file) "\n"))]
                  (. data.issues (tostring number))))
       :calls (fn [?verb]
                (icollect [_ line (ipairs (if (= 1 (vim.fn.filereadable log))
                                              (vim.fn.readfile log)
                                              []))]
                  (let [{: argv} (vim.json.decode line)]
                    (when (or (not ?verb) (= ?verb (. argv 2))) argv))))}))

  ;; boot-opts.cwd: start the editor in another directory than H.repo.
  (fn boot [?boot-opts]
    (start-editor (. (or ?boot-opts {}) :cwd))
    (rpc :nvim_ui_attach 160 45 {:rgb true :ext_linegrid true})
    (wait-for "Editor did not finish starting" started? 20000)
    (vim.wait 300)
    (in-editor install-helpers (.. fixtures :picker.lua))
    (in-editor #(set _G.e2e_notify vim.notify))
    (in-editor #(assert (= " " vim.g.mapleader) "Tests assume the Space leader")))

  ;; Run the scenario, clean up, report and exit the host editor.
  (fn run [summary scenario]
    (T.case summary scenario)
    (close-editor)
    (each [_ path (ipairs (or opts.cleanup []))] (vim.fn.delete path :rf))
    (T.done summary))

  {: opts : temp : repo : release : sh : rpc : keys : pick : step : agents : messages : boot : allow
   : layout : diff : fields : gh : run :lua in-editor
   :wait_for wait-for :close close-editor :invariants check-invariants
   :create_repository create-repository :exited #exited})
