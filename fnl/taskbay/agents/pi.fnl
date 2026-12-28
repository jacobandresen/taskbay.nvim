;; pi agent driver (https://github.com/earendil-works/pi).
;;
;; An agent driver is a module taskbay.agents.<name>, written in Fennel or Lua;
;; settings.agent picks it. Core starts the command in a terminal inside the task's worktree
;; and watches the status file the agent writes (JSON: version 1, run, sequence, activity
;; idle/working/waiting/exited, outcome, cwd, session, session_file, model). Here pi reports
;; through the bundled extension (agents/pi/extension.ts).
;;
;;   title                          display name
;;   check()                        assert the agent can start
;;   command(spec) -> argv          spec: session, session_file, name, prompt_file (new
;;                                  conversations only)
;;   env(status_file, run) -> env   process environment for status reporting
;;   session_matches(file, workspace) -> bool
;;                                  a saved session belongs to the workspace
;;   terminal() -> argv             a standalone agent outside any task
;;   show_on_startup() -> bool      optional: whether a start shows the terminal (default: it does)
;;   delegation                     optional: a rule on delegating, added to each task's prompt
(local M {:title :Pi})

(fn core [] (require :taskbay.core))

(set M.dir (.. (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":h:h:h:h")
               :/agents/pi))

;; Taskbay chooses the session, mode and messages of each run: these arguments in settings.pi.args
;; would open another session, keep none (nothing to resume), leave the terminal UI, or turn the
;; extension and prompt arguments that follow into messages.
(local reserved (collect [_ flag (ipairs [:--session :--session-id :--no-session :--continue :-c
                                          :--resume :-r :--fork :--mode :--print :-p :--export
                                          :--help :-h :--version :-v :--list-models :--name :-n
                                          "--"])]
                  (values flag true)))

(fn blank? [s] (= "" (vim.trim s)))

;; settings.pi: cmd (default "pi"), args (extra arguments, e.g. a theme or --thinking), provider, model.
(fn options []
  (let [settings ((. (core) :settings))
        opts (vim.tbl_extend :force {:cmd :pi :args {}} (or settings.pi {}))]
    (assert (and (= :string (type opts.cmd)) (not (blank? opts.cmd)))
            "taskbay pi.cmd must be a command name or path")
    (assert (and (vim.islist opts.args)
                 (: (vim.iter opts.args) :all #(= :string (type $))))
            "taskbay pi.args must be a list of strings, e.g. { \"--thinking\", \"high\" }")
    (each [_ arg (ipairs opts.args)]
      (let [flag (or (arg:match "^([^=]+)=") arg)]
        (assert (not (. reserved flag))
                (.. "taskbay pi.args must not contain " flag
                    ": Taskbay sets each run's session and prompt"))))
    (each [_ key (ipairs [:provider :model])]
      (let [value (. opts key)]
        (assert (or (= nil value)
                    (and (= :string (type value)) (not (blank? value))
                         (not (vim.startswith value "-"))))
                (.. "taskbay pi." key " must be a non-flag string"))))
    (assert (or (not opts.provider) opts.model)
            "taskbay pi.provider needs pi.model (pi only uses --provider with --model)")
    opts))

(fn M.check []
  (assert (= 1 (vim.fn.executable (. (options) :cmd))) "pi is not installed"))

(fn base-command [opts]
  (vim.list_extend [opts.cmd] opts.args))

(fn M.command [spec]
  (let [opts (options)
        argv (base-command opts)]
    (vim.list_extend argv [:--extension (.. M.dir :/extension.ts)])
    (when opts.provider (vim.list_extend argv [:--provider opts.provider]))
    (when opts.model (vim.list_extend argv [:--model opts.model]))
    (vim.list_extend argv
                     (if spec.session_file
                         [:--session spec.session_file]
                         [:--session-id spec.session :--name spec.name]))
    (when spec.prompt_file
      (vim.list_extend argv ["--" (.. "@" spec.prompt_file) "Implement the attached task."]))
    argv))

(fn M.env [status-file run]
  {:NVIM_PI_STATUS status-file :NVIM_PI_RUN run})

(fn M.session_matches [file workspace]
  (case (pcall #(let [header (vim.json.decode (or (. (vim.fn.readfile file "" 1) 1) ""))]
                  (and (= :table (type header)) (= :session header.type)
                       (= :string (type header.cwd))
                       (= workspace.path ((. (core) :real) header.cwd))
                       (= workspace.session header.id))))
    (true matches) matches
    _ false))

(fn M.terminal [] (base-command (options)))

(fn M.show_on_startup [] (= true (. (options) :show_on_startup)))

M
