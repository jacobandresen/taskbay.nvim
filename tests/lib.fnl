;; Shared helpers for taskbay's tests: (local T ((require :lib) {:name :core})). run.fnl and
;; coverage.fnl put this directory on package.path.
;; opts.name: shown in failures; opts.settings: merged into vim.g.taskbay.
;; TASKBAY_TEST_KEEP=1 keeps the temporary directory of a failed run.
(local uv vim.uv)
(local dir (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h"))
(local plugin (vim.fs.dirname dir))

;; .tasks/ directories that have broken Taskbay: file name -> lines.
(local valid ["# A" "" :Body])
(local task-layouts
       {:unordered {"999-a.md" valid "1000-b.md" ["# B" "" :Body]}
        :unpadded {"009-a.md" valid "10-b.md" ["# B" "" :Body]}
        :orphan_sidecar {"001-a.md" valid "003.json" ["{}"]}
        :no_blank_line {"001-a.md" valid "002-b.md" ["# B" "Body right after the title"]}})

(fn has? [text part] (not= nil (text:find part 1 true)))

(fn read-bytes [path]
  (let [file (assert (io.open path :rb))
        data (file:read :a)]
    (file:close)
    data))

;; An executable shell script that runs command. Renamed into place: a script that is just being started
;; cannot be opened for writing.
(fn write-script [path command]
  (let [new (.. path :.new)]
    (vim.fn.writefile ["#!/bin/sh" command] new)
    (assert (uv.fs_chmod new 493))
    (assert (uv.fs_rename new path))))

;; A new directory, first on the PATH.
(fn path-directory [path]
  (vim.fn.mkdir path :p)
  (set vim.env.PATH (.. path ":" vim.env.PATH))
  path)

(fn [?opts]
  (local opts (or ?opts {}))
  (vim.opt.rtp:prepend plugin)
  (set vim.g.mapleader " ")
  (local T {:name (or opts.name :test) :has has? :read_bytes read-bytes : plugin :messages []})
  ;; Not vim.fn.tempname(): Neovim removes that directory on exit, which defeats TASKBAY_TEST_KEEP.
  (set T.temp (assert (uv.fs_mkdtemp (.. (uv.os_tmpdir) :/taskbay- T.name :-XXXXXX))))
  (local base T.temp)
  (fn configure-defaults []
    (set vim.g.taskbay
         (vim.tbl_extend :force
                         {:state_dir (.. T.temp :/state)
                          :startup_agent false
                          :pi {:cmd (.. plugin :/tests/fixtures/pi_agent.py) :show_on_startup true}}
                         (or opts.settings {}))))
  (configure-defaults)
  (rawset vim :notify (fn [message] (table.insert T.messages (tostring message))))
  (local core (require :taskbay.core))
  (local failures [])
  (local processes [])
  (var script nil)
  (var finished false)
  ;; Neovim that reads input at the end of its stdin exits with 0, whatever failed before.
  (vim.api.nvim_create_autocmd :VimLeavePre
                               {:callback (fn []
                                            (when (not finished)
                                              (io.stderr:write (.. T.name ": ended before T.done\n"))
                                              (os.exit 1)))})

  ;; Shell ---------------------------------------------------------------------------------------

  ;; Run argv; a non-zero exit fails the test with the command's error output. Returns trimmed
  ;; stdout.
  (fn T.sh [argv ?cwd]
    (let [result (: (vim.system argv {:cwd ?cwd :text true}) :wait)]
      (assert (= 0 result.code)
              (.. (table.concat argv " ") " (exit " result.code "): " (or result.stderr "")))
      (vim.trim (or result.stdout ""))))

  (fn T.git [cwd ...] (T.sh (vim.list_extend [:git] [...]) cwd))

  ;; Write lines to path, creating its directories.
  (fn T.write [path lines]
    (vim.fn.mkdir (vim.fs.dirname path) :p)
    (vim.fn.writefile lines path))

  ;; Put a script named name, which runs command, on the PATH of this process and its children.
  (local bin (path-directory (.. T.temp :/bin)))
  (fn T.script [name command] (write-script (.. bin "/" name) command))

  ;; The offline GitHub CLI (tests/fixtures/gh_stub.py) on the PATH, seeded with issues (as gh
  ;; issue view --json returns them). calls(verb?) returns the argv of every gh call, or only of
  ;; "issue <verb>".
  (fn T.gh [?issues]
    (let [here dir
          dir (.. T.temp :/gh)
          issues-file (.. dir :/issues.json)
          log (.. dir :/calls.jsonl)
          seeded (collect [_ issue (ipairs (or ?issues []))] (tostring issue.number) issue)]
      (vim.fn.delete dir :rf)
      (vim.fn.mkdir dir :p)
      (vim.fn.writefile [(vim.json.encode {:issues (if (next seeded) seeded (vim.empty_dict))})]
                        issues-file)
      (T.script :gh (.. "GH_STUB_DIR=" (vim.fn.shellescape dir) " exec python3 "
                        (vim.fn.shellescape (.. here :/fixtures/gh_stub.py)) " \"$@\""))
      {: dir
       ;; Change the issues as someone on GitHub would: f gets them by number (a string).
       :change (fn [f]
                 (let [data (vim.json.decode (read-bytes issues-file))]
                   (f data.issues)
                   (vim.fn.writefile [(vim.json.encode data)] issues-file)))
       :issue (fn [number]
                (let [data (vim.json.decode (table.concat (vim.fn.readfile issues-file) "\n"))]
                  (. data.issues (tostring number))))
       :calls (fn [?verb]
                (icollect [_ line (ipairs (if (= 1 (vim.fn.filereadable log))
                                              (vim.fn.readfile log)
                                              []))]
                  (let [{: argv} (vim.json.decode line)]
                    (when (or (not ?verb) (= ?verb (. argv 2))) argv))))}))

  ;; Repositories --------------------------------------------------------------------------------

  ;; A new Git repository in T.temp/<name>: files (path -> lines) committed as the first commit on
  ;; main by a fixed test author. Returns the repository table core.prepare takes.
  (fn T.create_repository [name ?files]
    (let [root (.. T.temp "/" name)]
      (vim.fn.mkdir root :p)
      (T.git root :init :-q :-b :main)
      (T.git root :config :user.name :Test)
      (T.git root :config :user.email "test@example.invalid")
      (each [path lines (pairs (or ?files {:README.md [(.. "# " name)]}))]
        (T.write (.. root "/" path) lines))
      (T.git root :add :-A)
      (T.git root :commit :-q :--allow-empty :-m :Initial)
      {: root :common (.. root :/.git) :source :local :repo name :host :local}))

  ;; Make command the repository's Git hook called name.
  (fn T.hook [repository name command]
    (write-script (.. repository.common :/hooks/ name) command))

  ;; The repository "repo", as the root the user works in.
  (fn T.open_repository []
    (let [repository (T.create_repository :repo)]
      (T.root repository.root)
      repository))

  ;; Write a local task titled title in repository and prepare its worktree (branched from main;
  ;; an existing branch of the task is adopted). Returns the workspace and the task.
  (fn T.prepare [repository title]
    (let [store (require :taskbay.store)
          task (store.create repository title)]
      (values (T.await #(core.prepare repository task :main true)) task)))

  ;; Write a named layout (see task-layouts) into the repository's .tasks/ directory.
  (fn T.write_tasks [repository layout]
    (let [files (assert (. task-layouts layout) (.. "No task layout " layout))]
      (each [name lines (pairs files)]
        (T.write (.. repository.root :/.tasks/ name) lines))))

  ;; Tasks and errors ----------------------------------------------------------------------------

  ;; Run f in core.task, wait for it, and return its value or raise its error.
  (fn T.await [f ?timeout]
    (var done false)
    (var result nil)
    (var failure nil)
    (core.task (fn []
                 (let [(ok value) (pcall f)]
                   (if ok (set result value) (set failure value))
                   (set done true))))
    (assert (vim.wait (or ?timeout 15000) #done 10)
            (.. "Timed out; messages:\n" (table.concat T.messages "\n")))
    (when (not= nil failure) (error failure 0))
    result)

  ;; f must raise an error containing text.
  (fn T.fails [f text]
    (let [(ok err) (pcall f)]
      (assert (not ok) (.. "Expected an error containing " text))
      (assert (has? (tostring err) text)
              (.. "Expected an error containing " text ", got " (tostring err)))))

  (fn T.notified [text ?from]
    (faccumulate [found false index (or ?from 1) (length T.messages) &until found]
      (has? (. T.messages index) text)))

  ;; Run f through core.task exactly as a key press would (no pcall of our own) and require that
  ;; the user was shown a message containing text.
  (fn T.reported [f text ?timeout]
    (let [first (+ 1 (length T.messages))]
      (var finished false)
      (core.task (fn []
                   (f)
                   (set finished true)))
      (vim.wait (or ?timeout 5000) #(or finished (T.notified text first)) 10)
      (assert (T.notified text first)
              (.. "Expected a message containing " text "; got:\n"
                  (table.concat (vim.list_slice T.messages first) "\n")))))

  ;; Every message shown so far.
  (fn T.said [] (table.concat T.messages "\n"))

  ;; Let scheduled callbacks and timers run for ms (default 50) milliseconds.
  (fn T.sleep [?ms] (vim.wait (or ?ms 50) #false))

  ;; Dialogs -------------------------------------------------------------------------------------

  ;; Replace core.choose with a script of expected dialogs, consumed in order. A step is
  ;; {:match ?text :before (fn [message choices]) :answer choice}; before is optional, runs while
  ;; the dialog is open and may yield.
  (fn T.choose [steps]
    (set script {: steps :next 1})
    (rawset core :choose
            (fn [choices message]
              (let [step (. script.steps script.next)]
                (assert step (.. "Unexpected dialog: " (tostring message)))
                (set script.next (+ 1 script.next))
                (assert (or (not step.match) (has? (tostring message) step.match))
                        (.. "Dialog does not match " (vim.inspect step.match) ": "
                            (tostring message)))
                (when step.before (step.before message choices))
                (assert (vim.tbl_contains choices step.answer)
                        (.. "Dialog has no choice " (vim.inspect step.answer) ": "
                            (vim.inspect choices)))
                step.answer))))

  ;; Finish the workspace's task, choosing answer.
  (fn T.finish [workspace answer]
    (T.choose [{:match :Finish : answer}])
    (T.await #(core.finish workspace)))

  ;; Buffers and keys ----------------------------------------------------------------------------

  ;; Edit path, taken literally; returns its buffer.
  (fn T.edit [path]
    (vim.cmd.edit (vim.fn.fnameescape path))
    (vim.api.nvim_get_current_buf))

  ;; Run the buffer's own mapping for key, as pressing it would.
  (fn T.press [key ?message]
    (let [map (vim.fn.maparg key :n false true)]
      (assert (and (= 1 map.buffer) map.callback) (or ?message (.. "The panel maps no " key)))
      (map.callback)))

  (fn T.text [] (table.concat (vim.api.nvim_buf_get_lines 0 0 -1 false) "\n"))

  ;; Whether a Fields buffer opens within three seconds.
  (fn T.fields_shown []
    (vim.wait 3000 #(has? (vim.api.nvim_buf_get_name 0) "task://fields/") 10))

  ;; Let ui.setup's autocommands add and remove the context-bound keys.
  (fn T.refresh_maps []
    (vim.api.nvim_exec_autocmds :BufEnter {:modeline false})
    (var done false)
    (vim.schedule #(set done true))
    (assert (vim.wait 1000 #done 10) "Mapping refresh did not run"))

  ;; Settings, agents and state ------------------------------------------------------------------

  (fn T.configure [options]
    (set vim.g.taskbay (vim.tbl_extend :force vim.g.taskbay options)))

  ;; Stub LazyVim.root to return target (a path or a function of self), keeping detectors and cache.
  (fn T.root [target]
    (let [resolve (if (= :function (type target)) target #target)]
      (rawset _G :LazyVim {:root (setmetatable {:detectors {} :cache {}} {:__call resolve})})))

  ;; Replace tbl[key] with value for a test stub and return a restore function.
  (fn T.stub [tbl key value]
    (let [previous (. tbl key)]
      (rawset tbl key value)
      #(rawset tbl key previous)))

  ;; A fake running agent: a terminal buffer running sleep, registered as the workspace's job.
  ;; core.stop ends it, and the job is then marked exited like a real one.
  (fn T.job [workspace]
    (let [buf (vim.api.nvim_create_buf false true)
          job {: buf :activity :idle}
          on-exit #(set job.exited true)]
      (tset vim.bo buf :bufhidden :hide)
      (tset vim.b buf :taskbay_agent true)
      (vim.api.nvim_buf_call buf
                             #(set job.channel
                                   (vim.fn.jobstart [:sleep :30] {:term true :on_exit on-exit})))
      (table.insert processes job.channel)
      (tset core.jobs workspace.id job)
      job))

  ;; Start the pi stand-in (tests/fixtures/pi_agent.py) through core.start and wait for its first
  ;; status.
  (fn T.start [workspace]
    (T.await #(core.start workspace))
    (let [job (. core.jobs workspace.id)]
      (assert (and (vim.wait 5000 #(or (not= nil job.sequence) job.exited) 10) (not job.exited))
              (.. "The pi stand-in did not report a status; messages:\n"
                  (table.concat T.messages "\n")))
      job))

  ;; A second instance of core, as after a restart.
  (fn T.load_core []
    (dofile (. (vim.api.nvim_get_runtime_file :lua/taskbay/core.lua false) 1)))

  ;; The workspace record as written to state_dir.
  (fn T.saved [workspace] (core.read_json (.. (core.directory workspace) :/workspace.json)))

  (fn live-pid []
    (let [channel (vim.fn.jobstart [:sleep :30])]
      (table.insert processes channel)
      (vim.fn.jobpid channel)))

  (fn dead-pid []
    (let [channel (vim.fn.jobstart [:true])
          pid (vim.fn.jobpid channel)]
      (vim.fn.jobwait [channel])
      pid))

  ;; Write the workspace's owner.json as if another editor held it: "live" records a running
  ;; process, "dead" one that has exited; so does ?agent for its agent.
  (fn T.owner [workspace kind ?agent]
    (let [pid-of #(if (= :live $) (live-pid) (dead-pid))
          pid (pid-of kind)
          job_pid (when ?agent (pid-of ?agent))]
      (core.write (.. (core.directory workspace) :/owner.json)
                  (vim.json.encode {:token :other-editor :run :other : pid : job_pid}))
      pid))

  ;; Damage a file the way a crash or a full disk would: "empty", "truncate" (first half) or
  ;; "garbage".
  (fn T.corrupt [path kind]
    (let [data (read-bytes path)
          damaged (case kind
                    :empty ""
                    :truncate (data:sub 1 (math.floor (/ (length data) 2)))
                    :garbage "{\"")]
      (assert damaged (.. "Unknown corruption " (tostring kind)))
      (let [file (assert (io.open path :wb))]
        (file:write damaged)
        (file:close))))

  ;; Faults --------------------------------------------------------------------------------------

  ;; Put tests/fixtures/fail.py in front of gh and git on this process's PATH. Then set
  ;; vim.env.TASKBAY_FAIL ("gh issue close", "git commit@2") or vim.env.TASKBAY_SLOW
  ;; ("git status=500ms") to fail or delay matching calls; see fail.py.
  (fn T.faults [?commands]
    (let [wrappers (path-directory (.. T.temp :/faults))]
      (each [_ name (ipairs (or ?commands [:gh :git]))]
        (write-script (.. wrappers "/" name)
                      (.. "exec python3 " (vim.fn.shellescape (.. dir :/fixtures/fail.py)) " "
                          (vim.fn.shellescape wrappers) " " name " \"$@\"")))
      wrappers))

  ;; Put a "pi" that only sleeps first on PATH and configure it as the agent: a standalone agent
  ;; terminal then stays open without doing anything.
  (fn T.idle_agent []
    (T.script :pi "exec sleep 300")
    (T.configure {:pi {:cmd :pi}}))

  ;; Every byte the pi stand-in received on its terminal input for this workspace.
  (fn T.received [workspace]
    (let [path (.. (core.directory workspace) :/paste.txt)]
      (if (uv.fs_stat path) (read-bytes path) "")))

  ;; The open picker or menu, or nil: see tests/fixtures/picker.fnl.
  (set T.picker (require :fixtures.picker))

  ;; Running -------------------------------------------------------------------------------------

  (fn failed [name message]
    (table.insert failures name)
    (io.stderr:write (.. T.name ": " message "\n")))

  ;; Run one named scenario. A failure is printed with the file and scenario names; later cases
  ;; still run. An error in a callback (scheduled, an autocommand) shows only in :messages.
  (fn T.case [name f]
    (vim.cmd "messages clear")
    (let [(ok err) (xpcall f debug.traceback)
          raised (: (vim.fn.execute :messages) :match "[^\n]* callback: .*")]
      (when (or (not ok) raised) (failed name (.. name ": " (tostring (if ok raised err)))))
      (and ok (not raised))))

  (fn stop-jobs []
    (each [id job (pairs core.jobs)]
      (when (and (not job.exited) job.channel) (pcall vim.fn.jobstop job.channel))
      (tset core.jobs id nil))
    (each [_ channel (ipairs processes)] (pcall vim.fn.jobstop channel)))

  (fn check-dialogs []
    (when (and script (<= script.next (length script.steps)))
      (failed :dialogs (: "%d expected dialog(s) never appeared" :format
                          (+ 1 (- (length script.steps) script.next)))))
    (set script nil))

  ;; Run the cases of one fixed bug, f, as if in a test file of their own: with an empty editor and
  ;; T.temp, the default settings and nothing stubbed.
  (local pristine {})
  (local path vim.env.PATH)
  (fn T.issue [number f]
    (check-dialogs)
    (stop-jobs)
    (each [id (pairs core.workspaces)] (tset core.workspaces id nil))
    (each [_ command (ipairs [:stopinsert :$tabnew :tabonly! :%bwipeout! "set lines& columns&"])]
      (vim.cmd (.. "silent! " command)))
    (T.sleep)
    (each [stubbed fields (pairs pristine)]
      (each [key (pairs stubbed)] (when (= nil (. fields key)) (rawset stubbed key nil)))
      (each [key value (pairs fields)] (rawset stubbed key value)))
    (when (= nil (next pristine))
      (let [modules (icollect [name module (pairs package.loaded)]
                      (when (and (name:find "^taskbay%.") (= :table (type module))) module))]
        (each [_ stubbed (ipairs (vim.list_extend modules [vim.fs vim.uv vim.api vim.fn]))]
          (tset pristine stubbed (collect [key value (pairs stubbed)] key value)))))
    (rawset _G :LazyVim nil)
    (each [name value (pairs {:PATH path :TASKBAY_FAIL "" :TASKBAY_SLOW ""})] (tset vim.env name value))
    (set T.name (.. (or opts.name :test) " #" number))
    (set T.temp (.. base "/" number))
    (vim.fn.mkdir T.temp :p)
    (vim.cmd.cd T.temp)
    (configure-defaults)
    (set T.messages [])
    (f))

  ;; Stop what the tests started, remove their files, report and exit the test editor.
  (fn T.done [summary]
    (set finished true)
    (check-dialogs)
    (stop-jobs)
    (if (or (= 0 (length failures)) (not= :1 vim.env.TASKBAY_TEST_KEEP))
        (vim.fn.delete base :rf)
        (io.stderr:write (.. "kept test files in " base "\n")))
    (when (< 0 (length failures))
      (io.stderr:write (: "%s: %d case(s) failed: %s\n" :format T.name (length failures)
                          (table.concat failures ", ")))
      (vim.cmd "cquit 1"))
    (print summary)
    (vim.cmd :qa!))

  T)
