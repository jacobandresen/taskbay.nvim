;; pi driver hardening: option validation, resuming a conversation pi never saved, and status from
;; a symlinked worktree or another directory's session.
(local T ((require :lib) {:name :regression-85}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local pi (require :taskbay.agents.pi))
(local repository (T.create_repository :repo))
(core.setup)
(local stub vim.g.taskbay.pi)

(fn with-pi [opts f]
  (T.configure {:pi opts})
  (let [(ok err) (pcall f)]
    (T.configure {:pi stub})
    (assert ok err)))

(fn stop [ws job]
  (core.stop ws)
  (assert (= :stopping job.activity) job.activity)
  (assert (vim.wait 5000 #job.exited 10)))

(T.case "pi options are validated with clear errors"
  (fn []
    (local spec {:session :s :name :n})
    (fn rejects [opts text]
      (with-pi opts (fn [] (T.fails #(pi.command spec) text))))
    (rejects {:cmd stub.cmd :args "--thinking high"} "pi.args must be a list of strings")
    (each [_ arg (ipairs [:--no-session :--session=x :-c "--" :--mode])]
      (rejects {:cmd stub.cmd :args [arg]} "must not contain"))
    (rejects {:cmd stub.cmd :provider :ollama} "pi.provider needs pi.model")
    (with-pi {:cmd ""} (fn [] (T.fails #(pi.check) :pi.cmd)))
    (with-pi {:cmd stub.cmd :args [:--thinking :high] :provider :p :model :m}
      (fn []
        (let [argv (pi.command spec)]
          (assert (and (vim.tbl_contains argv :--thinking) (vim.tbl_contains argv :--provider)
                       (vim.tbl_contains argv :--skill)
                       (vim.tbl_contains argv (.. pi.dir :/skills)))
                  (vim.inspect argv)))
        ;; Contextual skill loading: Rust prompt loads core + rust-cargo only (omits unrelated language skills).
        (let [pfile (.. T.temp :/rust-prompt.md)
              _ (vim.fn.writefile ["# Add Rust parser" "" "Edit src/lib.rs and Cargo.toml."] pfile)
              argv (pi.command {:session :s :name :n :prompt_file pfile :cwd repository.root})]
          (assert (vim.tbl_contains argv (.. pi.dir :/skills/taskbay-live)) (vim.inspect argv))
          (assert (vim.tbl_contains argv (.. pi.dir :/skills/task-decompose)) (vim.inspect argv))
          (assert (vim.tbl_contains argv (.. pi.dir :/skills/rust-cargo)) (vim.inspect argv))
          (assert (vim.tbl_contains argv :--append-system-prompt) (vim.inspect argv))
          (assert (vim.tbl_contains argv (.. pi.dir :/skills/lean-coding/SKILL.md)) (vim.inspect argv))
          (assert (vim.tbl_contains argv (.. pi.dir :/skills/rust-cargo/SKILL.md)) (vim.inspect argv))
          (assert (not (vim.tbl_contains argv (.. pi.dir :/skills/dotnet-csharp))) (vim.inspect argv))
          (assert (not (vim.tbl_contains argv (.. pi.dir :/skills/c-sdl2))) (vim.inspect argv))
          (assert (not (vim.tbl_contains argv (.. pi.dir :/skills/c-sdl2/SKILL.md))) (vim.inspect argv)))))))

(local task (tasks.create repository "Pi hardening"))
(local workspace (T.await #(core.prepare repository task :main true)))
(core.open workspace)

(T.case "status from a symlinked cwd counts; another directory's session keeps the task's"
  (fn []
    (local job (T.start workspace))
    (local {: session :session_file session-file} workspace)
    (local link (.. T.temp :/link))
    (assert (vim.uv.fs_symlink workspace.path link))
    (fn report [cwd activity ?id]
      (core.accept_status workspace job {:version 1
                                         :run job.run
                                         :sequence (+ 1 job.sequence)
                                         : activity
                                         : cwd
                                         :session (or ?id session)
                                         :session_file session-file}))
    (assert (report link :working) "A symlink to the worktree is the worktree")
    (assert (= :working job.activity))
    (assert (report :/elsewhere :idle :other-session)
            "Another directory's session still reports activity")
    (assert (and (= :idle job.activity) (= session workspace.session)
                 (= session-file workspace.session_file))
            "The task keeps its own session")
    (assert (: (. T.messages (length T.messages)) :find "outside its worktree" 1 true) (T.said))
    (stop workspace job)))

(T.case "a pre-session starting snapshot (pi asking for trust) is accepted without touching the session"
  (fn []
    (local job (T.start workspace))
    (local {: session} workspace)
    (fn report [fields]
      (core.accept_status workspace job
                          (vim.tbl_extend :force {:version 1
                                                  :run job.run
                                                  :sequence (+ 1 job.sequence)
                                                  :cwd workspace.path} fields)))
    (assert (report {:activity :starting}) "starting needs no session")
    (assert (and (= :starting job.activity) (= session workspace.session)))
    (assert (not (report {:activity :starting :session :x})) "starting carries no session")
    (assert (not (report {:activity :idle})) "Other activities need a session")
    (assert (not (report {:activity :idle : session :sequence (+ 1.5 job.sequence)}))
            "A fraction would make later snapshots look old")
    (assert (report {:activity :idle : session :session_file workspace.session_file :model 5}))
    (assert (= nil job.model) "A model is a name")
    (stop workspace job)))

(T.case "a task file the agent left malformed does not block resuming"
  (fn []
    (stop workspace (T.start workspace))
    (local path (tasks.file workspace))
    (local original (vim.fn.readfile path))
    (vim.fn.writefile ["no title heading" "- [x] mangled"] path)
    (set T.messages [])
    (local resumed (T.start workspace))
    (vim.fn.writefile original path)
    (assert (and (not resumed.exited) (vim.tbl_contains resumed.argv :--session))
            "The saved conversation resumes")
    (assert (: (T.said) :find "task file cannot be read" 1 true) (T.said))
    (stop workspace resumed)))

(T.case "a long task update is cut at a character boundary"
  (fn []
    (stop workspace (T.start workspace))
    (local path (tasks.file workspace))
    (local original (vim.fn.readfile path))
    ;; A byte cut would split a character.
    (vim.fn.writefile [(. original 1) "" (.. :x (: "æ" :rep 1600))] path)
    (local resumed (T.start workspace))
    (assert (vim.wait 5000 #(not= nil (: (T.received workspace) :find :truncated 1 true)) 20)
            (.. "The update reaches the agent: " (: (T.received workspace) :sub -200)))
    (let [pasted (T.received workspace)
          lead (select 2 (pasted:gsub "\195" ""))
          trail (select 2 (pasted:gsub "\166" ""))]
      (assert (and (= lead trail) (<= 1499 lead))
              (: "Whole characters only: %d lead and %d continuation bytes" :format lead trail)))
    (vim.fn.writefile original path)
    (stop workspace resumed)))

(T.case "a conversation pi never saved starts again from the task instead of failing"
  (fn []
    (local old-session workspace.session)
    (set workspace.session_file (.. T.temp :/never-written.jsonl))
    (core.save workspace)
    (local job (T.start workspace))
    (assert (and (vim.tbl_contains job.argv :--session-id)
                 (not (vim.tbl_contains job.argv :--session)))
            (.. "A new conversation starts: " (vim.inspect job.argv)))
    (let [prompt (. job.argv (- (length job.argv) 1))]
      (assert (and (vim.startswith prompt "@")
                   (: (core.read (prompt:sub 2)) :find "## Resuming" 1 true))
              "The new conversation is told a previous run stopped in this worktree"))
    (assert (and (not= old-session workspace.session) (= 1 workspace.restarts))
            "It gets a new session id")
    (assert (: (T.said) :find "no saved conversation" 1 true))
    (stop workspace job)))

(T.case "a new task stopped at pi's trust question sends its prompt again on the next start"
  (fn []
    (local script (.. T.temp :/trust-pi))
    (T.write script
             ["#!/usr/bin/env python3"
              "import json, os, signal, sys, time"
              "signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))"
              "status = os.environ['NVIM_PI_STATUS']"
              "open(status + '.tmp', 'w').write(json.dumps({'version': 1, 'run': os.environ['NVIM_PI_RUN'], 'sequence': 1,"
              "  'outcome': 'unknown', 'activity': 'starting', 'cwd': os.getcwd()}))"
              "os.replace(status + '.tmp', status)"
              "while True: time.sleep(1)"])
    (assert (vim.uv.fs_chmod script 493))
    (local other (T.prepare repository "Trust stop"))
    (core.open other)
    (with-pi {:cmd script}
      (fn []
        (T.await #(core.start other))
        (let [job (. core.jobs other.id)]
          (assert (vim.wait 5000 #(and (= :starting job.activity) (not= nil job.sequence)) 10)
                  "starting reported")
          (stop other job))))
    (assert (not (or other.started (. (T.saved other) :started)))
            "No session was reported: the next start is a new conversation with the prompt")))

(T.case "an agent that ends by itself has stopped; one that fails says so"
  (fn []
    (each [code activity (pairs {0 :stopped 3 :error})]
      (let [other (T.prepare repository (.. "Ends with " code))
            first (+ 1 (length T.messages))
            script (.. T.temp :/ends- code)]
        (T.write script ["#!/bin/sh" "sleep 0.2" (.. "exit " code)])
        (assert (vim.uv.fs_chmod script 493))
        (with-pi {:cmd script} (fn [] (T.await #(core.start other))))
        (let [job (. core.jobs other.id)]
          (assert (vim.wait 5000 #job.exited 10))
          (assert (= activity job.activity) job.activity)
          (assert (= (not= 0 code) (not (not (T.notified "exited with code" first)))) (T.said)))))))

(T.case "a continue that starts no turn does not leave the task working"
  (fn []
    (local job (T.start workspace))
    (assert (vim.wait 5000 #(= :idle job.activity) 10))
    (var (later told) nil)
    (let [defer vim.defer_fn
          tell (T.stub core :changed #(set told job.activity))
          restore (T.stub vim :defer_fn (fn [f ms]
                                          (if (= 10000 ms) (set later f) (defer f ms))))]
      (T.await #(core.continue workspace))
      (restore)
      (assert (and (= :working job.activity told) later) "Working until the agent reports")
      (later)
      (assert (= :idle job.activity told) "No snapshot followed: idle again, so c works")
      (set job.activity :working)
      (set job.sequence (+ 1 job.sequence))
      (later)
      (assert (= :working job.activity) "A turn that did start goes on")
      (stop workspace job)
      (tell))
    (assert (= :stopped told) "The panel shows that it stopped")))

(T.case "a stop pressed while the lock asks to recover an owner starts no agent"
  (fn []
    (local before (. core.jobs workspace.id))
    (let [lock core.lock
          restore (T.stub core :lock (fn [ws run]
                                       (lock ws run)
                                       ;; What a stop during the recovery dialog leaves behind.
                                       (set ws.stop_pending true)))
          (ok err) (pcall T.await #(core.start workspace))]
      (restore)
      (set workspace.stop_pending nil)
      (assert ok err))
    (assert (= before (. core.jobs workspace.id)) "No agent started")
    (assert (not (vim.uv.fs_stat (.. (core.directory workspace) :/owner.json)))
            "The lock is released")))

(T.case "an invalid pi setting is reported by the standalone agent key"
  (fn []
    (vim.cmd.tabnew)
    (set T.messages [])
    (with-pi {:cmd ""} #((. (require :taskbay.terminal) :toggle)))
    (assert (: (T.said) :find :pi.cmd 1 true) (T.said))
    (vim.cmd.tabclose)))

(T.done "regression #85: pi options, unsaved conversations and status cwd")
