;; #49: Taskbay starts only inside a single Git repository; elsewhere it waits in standby and
;; explains what it needs.
(local T ((require :lib) {:name :regression-49}))
(local core (require :taskbay.core))
(local ui (require :taskbay.ui))
(local {: keys} (core.settings))
(local temp (core.real T.temp))

;; Notifications are wrapped to the screen: compare them with whitespace collapsed.
(fn said [text from]
  (let [want (pick-values 1 (text:gsub "%s+" " "))]
    (accumulate [found false _ message (ipairs (vim.list_slice T.messages from)) &until found]
      (not= nil (: (message:gsub "%s+" " ") :find want 1 true)))))

(fn scope [path]
  (let [restore (T.stub core :root #path)
        (root problem) (core.scope)]
    (restore)
    (values root (or problem ""))))

(fn mapping [key] (vim.fn.maparg key :n false true))
(fn quit-nargs [] (. (vim.api.nvim_get_commands {}) :TaskbayQuit :nargs))

(local repo (. (T.create_repository :repo) :root))
(T.create_repository :other)
(local empty (.. temp "/empty"))
(vim.fn.mkdir empty :p)

(T.case "one repository root, and its linked worktrees, are accepted"
  (fn []
    (assert (= repo (scope repo)))
    (vim.fn.mkdir (.. repo "/sub") :p)
    (assert (= repo (scope (.. repo "/sub"))) "Subdirectories resolve to their repository root")
    (let [worktree (.. temp "/repo-worktrees/task-1")]
      (T.git repo :worktree :add :-q :-b :task/1 worktree)
      (assert (= worktree (scope worktree))))))

(T.case "outside Git the message says what to do"
  (fn []
    (local many (.. temp "/many"))
    (let [(root problem) (scope empty)]
      (assert (and (not root)
                   (problem:find "^Taskbay requires an active Git repository%.\n")
                   (problem:find "git init" 1 true))
              problem))
    (let [(root problem) (scope temp)]
      (assert (and (not root)
                   (problem:find "^Taskbay requires exactly one Git repository, but ")
                   (problem:find "holds 2 (other, repo).\n:cd into the one" 1 true))
              problem))
    (vim.fn.mkdir (.. empty "/only") :p)
    (T.git (.. empty "/only") :init :-q)
    (let [(root problem) (scope empty)]
      (assert (and (not root) (problem:find "only/ is: :cd only" 1 true)) problem))
    (each [_ name (ipairs [:a :b :c :d])] (T.git temp :init :-q (.. "many/" name)))
    (let [(root problem) (scope many)]
      (assert (and (not root)
                   (problem:find "(a, b, c, d)" 1 true)
                   (not (problem:find "…" 1 true)))
              problem))
    (T.git temp :init :-q :many/e)
    (let [(root problem) (scope many)]
      (assert (and (not root) (problem:find "holds 5 (a, b, c, d, …)" 1 true)) problem))
    (vim.fn.delete (.. empty "/only") :rf)))

(T.case "nested repositories are ambiguous"
  (fn []
    (T.git repo :init :-q :inner)
    (let [(root problem) (scope (.. repo "/inner"))]
      (assert (and (not root)
                   (problem:find "^Taskbay requires exactly one Git repository, but ")
                   (problem:find "is nested inside" 1 true))
              problem))
    (vim.fn.delete (.. repo "/inner") :rf)))

(T.case "a missing git binary is named"
  (fn []
    (local path vim.env.PATH)
    (set vim.env.PATH empty)
    (let [(root problem) (scope repo)]
      (set vim.env.PATH path)
      (assert (and (not root) (problem:find "^Taskbay requires Git%.")) problem))))

(T.case "standby explains itself, then starts on :cd into a repository"
  (fn []
    (vim.cmd.cd empty)
    ((. (require :taskbay) :setup) {})
    (assert (= nil (next (mapping keys.toggle))) "Standby maps no task keys")
    (local first (+ (length T.messages) 1))
    (vim.cmd :TaskbayNew)
    ((. (mapping keys.new) :callback))
    (assert (and (said "Taskbay requires an active Git repository." first)
                 (= (+ first 1) (length T.messages)))
            (T.said))
    (vim.cmd.cd repo)
    (assert (said "Taskbay is ready in" first) (T.said))
    (assert (not= nil (next (mapping keys.toggle))) "Taskbay set itself up")
    (assert (< 0 (length (vim.api.nvim_get_autocmds {:group :taskbay})))
            "Setup must install core lifecycle autocmds")
    (vim.cmd.cd empty) ; leaving does not stop a started Taskbay
    (assert (= 2 (vim.fn.exists ":TaskbayQuit")))))

(T.case "standby starts when a buffer of a repository is opened"
  (fn []
    (ui.standby)
    (vim.cmd.enew) ; outside any repository: stays in standby
    (assert (and (= 2 (vim.fn.exists ":TaskbayQuit")) (= "*" (quit-nargs))))
    (local first (+ (length T.messages) 1))
    (T.edit (.. repo "/README.md"))
    (assert (and (said "Taskbay is ready in" first) (= :0 (quit-nargs))) (T.said))))

(T.case "standby starts on :cd even when a file outside Git is open"
  (fn []
    (local outside (.. empty "/notes.txt"))
    (vim.fn.writefile [:note] outside)
    (vim.cmd.cd empty)
    (T.edit outside)
    (ui.standby)
    (local first (+ (length T.messages) 1))
    (vim.cmd.cd repo)
    (assert (and (said "Taskbay is ready in" first) (= :0 (quit-nargs))) (T.said))))

(T.case "standby keys and commands run once inside a repository"
  (fn []
    (fn remote-enabled [] (. (core.settings) :remote_enabled))
    (vim.cmd.cd repo)
    (ui.standby)
    (local remote (remote-enabled))
    (vim.cmd :TaskbayRemote)
    (assert (not= remote (remote-enabled)) "The command replays after setup")
    (ui.standby)
    ((. (mapping keys.remote) :callback))
    (assert (= remote (remote-enabled)) "The key runs its action after setup")))

(T.case "starting in a folder holding two repositories waits until :cd picks one"
  (fn []
    (local two (.. temp "/two"))
    (each [_ name (ipairs [:api :web])] (T.git temp :init :-q (.. "two/" name)))
    (vim.cmd.cd two)
    (vim.cmd.enew)
    (local first (+ (length T.messages) 1))
    ((. (require :taskbay) :setup) {})
    (fn standby? [] (= "*" (quit-nargs)))
    (assert (standby?) "Startup must wait outside a single repository")
    (vim.cmd :Taskbay)
    (assert (and (said "Taskbay requires exactly one Git repository, but " first)
                 (said "holds 2 (api, web).\n:cd into the one to work on." first))
            (T.said))
    (assert (standby?) "A refused :Taskbay must not set Taskbay up")
    (vim.cmd.cd (.. two "/api"))
    (assert (and (not (standby?)) (said "Taskbay is ready in" first)) (T.said))))

(T.case "messages fit narrow screens, breaking long paths after a slash"
  (fn []
    (local columns vim.o.columns)
    (set vim.o.columns 60) ; a 24-cell wide notification
    (local deep (.. temp "/some-long-folder/another-folder"))
    (vim.fn.mkdir deep :p)
    (vim.cmd.cd deep)
    (ui.standby)
    (local first (+ (length T.messages) 1))
    (vim.cmd :TaskbayNew)
    (set vim.o.columns columns)
    (local message (. T.messages first))
    (each [_ line (ipairs (vim.split message "\n"))]
      (assert (<= (vim.fn.strdisplaywidth line) 22) (.. "Line overflows: " line "\n" message)))
    (assert (message:find "\nsome%-long%-folder/" 1) message)
    (assert (said "Taskbay requires an active Git repository." first) message)
    (assert (= (.. (string.rep :x 30) "\n" (string.rep :x 20)) (core.fit (string.rep :x 50)))
            "Words without a slash are cut at the width")))

(T.issue :double-width
  (fn []
    (T.case "double-width characters are cut by the cells they take"
      (fn []
        (assert (= (.. (string.rep :日 15) "\n" (string.rep :日 5)) (core.fit (string.rep :日 20))))
        (let [{: clip} (require :taskbay.picker)]
          (assert (= "日本…" (clip "日本日本" 6)) (clip "日本日本" 6))
          (assert (= " a…" (clip " a bcd" 4)) "The start keeps its space"))))))

(T.issue :init-local-repo
  (fn []
    (T.case "opening task list outside Git offers initializing a local Git repo with an initial commit"
      (fn []
        (local project (.. temp "/fresh-app"))
        (vim.fn.mkdir project :p)
        (vim.fn.writefile ["# Fresh"] (.. project "/README.md"))
        (vim.cmd.cd project)
        (vim.cmd.enew)
        (ui.standby)
        ;; Cancelling leaves the folder untouched and stays in standby.
        (T.choose [{:match "No Git repository" :answer :Cancel}])
        (vim.cmd :Taskbay)
        (assert (vim.wait 2000 #(= nil (vim.uv.fs_stat (.. project "/.git"))) 10))
        (assert (= "*" (quit-nargs)) "Cancelling must stay in standby")
        ;; Confirming initializes a local git repo with an initial commit and opens the panel.
        (local first (+ (length T.messages) 1))
        (T.choose [{:match "No Git repository" :answer "Initialize Git repository"}])
        ((. (mapping keys.panel) :callback))
        (assert (vim.wait 5000 #(= :taskbay vim.bo.filetype) 10) (T.said))
        (assert (= "Initial commit" (T.git project :log :-1 :--pretty=%s)))
        (assert (= "README.md" (T.git project :ls-files)))
        (assert (= "" (T.git project :remote)) "Must stay local with no remote configured")
        (assert (said "Initialized Git repository in" first) (T.said))
        (assert (= :0 (quit-nargs)) "Taskbay must leave standby after initializing the repo")
        (vim.cmd :bwipeout!)))

    (T.case "initializing a local Git repo works in an empty folder"
      (fn []
        (local blank (.. temp "/blank-app"))
        (vim.fn.mkdir blank :p)
        (vim.cmd.cd blank)
        (vim.cmd.enew)
        (ui.standby)
        (T.choose [{:match "No Git repository" :answer "Initialize Git repository"}])
        (vim.cmd :Taskbay)
        (assert (vim.wait 5000 #(= :taskbay vim.bo.filetype) 10) (T.said))
        (assert (= "Initial commit" (T.git blank :log :-1 :--pretty=%s)))
        (vim.cmd :bwipeout!)))))

(T.done "regression #49: Taskbay starts only inside a single Git repository")
