(local T ((require :lib) {:name :tabs}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local ui (require :taskbay.ui))
(local terminal (require :taskbay.terminal))

;; #81: switching tabs keeps working directories, code windows and root detection scoped to each
;; tab's checkout; the panel moves to the tab it is opened on, and deleting a task from another
;; tab guards and wipes its hidden buffers.
(T.issue 81
  (fn []
    (local repository (T.create_repository :repo {:README.md ["# repo"]
                                                  :main-only.txt [:main]
                                                  :src/a.lua ["return 1"]}))
    (local root (core.real repository.root))

    (fn tcd [path] (vim.cmd.tcd (vim.fn.fnameescape path)))
    (fn current-tab [] (vim.api.nvim_get_current_tabpage))
    (fn current-win [] (vim.api.nvim_get_current_win))
    (fn go [tab] (vim.api.nvim_set_current_tabpage tab))
    (fn go-main [] (go (core.main_tab)))
    (fn detected-root [] (. (LazyVim.root.detectors.taskbay) 1))

    (vim.cmd.cd (vim.fn.fnameescape root))
    (T.edit (.. root :/README.md))

    ;; Set up LazyVim stub before core.setup() so taskbay registers its root detector.
    (T.root (fn [self]
              (or (. (self.detectors.taskbay) 1) (vim.fs.root 0 :.git) (vim.fn.getcwd))))
    (core.setup)

    (local ws (T.prepare repository "Feature branch"))
    (T.write (.. ws.path :/task-only.txt) ["only on task branch"])

    (T.case "returning to the main tab restores its directory from a task's worktree"
      (fn []
        (set LazyVim.root.cache {1 root})
        (core.open ws)
        (assert (= nil (next LazyVim.root.cache)) "LazyVim finds each buffer's root again")
        (let [task-tab (current-tab)]
          (go-main)
          (assert (= 0 (vim.fn.haslocaldir -1 0)) "The main tab follows :cd")
          (tcd ws.path)
          (go task-tab)
          (go-main)
          (T.sleep 150)
          (assert (= root (core.real (vim.fn.getcwd)))))))

    (T.case "core.code_window and core.open leave a sidebar for the code window"
      (fn []
        (core.open ws)
        (let [task-tab (current-tab)
              code-win (current-win)]
          (vim.cmd "topleft vnew")
          (set vim.bo.buftype :nofile)
          (set vim.wo.winfixbuf true)
          (let [sidebar (current-win)]
            (core.code_window)
            (assert (= code-win (current-win)) "core.code_window must move out of the sidebar")
            ;; Also when the sidebar was focused last in the task's tab.
            (vim.api.nvim_set_current_win sidebar)
            (go-main)
            (core.open ws)
            (assert (and (= task-tab (current-tab)) (= code-win (current-win)))
                    "core.open must focus the code window, not the sidebar")
            (vim.api.nvim_win_close sidebar true)))))

    (T.case "core.root and LazyVim root detector never resolve to a task worktree on the main tab"
      (fn []
        (go-main)
        (T.edit (.. root :/README.md))
        (assert (vim.deep_equal (LazyVim.root.detectors.taskbay) {})
                "Normal main-tab file lets LazyVim detect root")
        (assert (= root (core.real (core.root))))
        (T.edit (.. ws.path :/task-only.txt))
        (assert (= root (core.real (detected-root)))
                "LazyVim detector must map task worktree buffer on main tab back to main checkout")
        (assert (= root (core.real (core.root))) "core.root must stay on main checkout on main tab")
        (core.open ws)
        (assert (= ws.path (core.real (detected-root))) "Task tab detector returns worktree")
        (vim.cmd (.. "tabnew " (vim.fn.fnameescape (.. ws.path :/task-only.txt))))
        (assert (= nil (detected-root)) "In a tab of the user's own LazyVim finds the worktree itself")
        (vim.cmd.tabclose)
        (go-main)
        (T.edit (.. root :/README.md))))

    (T.case "the panel moves to the current tab; deleting a task from another tab cleans its buffers"
      (fn []
        (let [ws-follow (T.prepare repository "Follow file")
              _ (core.open ws-follow)
              task-tab (current-tab)
              ui (require :taskbay.ui)]
          (go-main)
          ;; Opening the panel on another tab moves it there instead of yanking back to the old tab.
          (ui.dashboard)
          (T.sleep 200)
          (let [main-panel-win (current-win)]
            (go task-tab)
            (ui.dashboard)
            (T.sleep 200)
            (assert (and (= task-tab (current-tab)) (not (vim.api.nvim_win_is_valid main-panel-win)))
                    (.. "Opening the panel on a task tab must reopen it there, "
                        "not jump back to the main tab")))
          ;; Calling ui.dashboard(reveal) while open on the same tab keeps it here and honors reveal.
          (ui.dashboard ws-follow.id)
          (T.sleep 200)
          (assert (= task-tab (current-tab)))
          (vim.cmd.close)

          ;; Deleting a task from the main tab keeps the main tab current, guards hidden modified
          ;; buffers, and wipes clean hidden worktree buffers.
          (go task-tab)
          (T.edit (.. ws-follow.path :/README.md))
          (let [hidden-buf (vim.api.nvim_get_current_buf)]
            (vim.api.nvim_buf_set_lines hidden-buf 0 1 false ["unsaved edit"])
            (vim.cmd.enew) ; hide the modified worktree buffer
            (go-main)
            (fn delete [] (T.await #(core.delete ws-follow)))
            (T.fails delete "Save or discard modified files")
            (tset (. vim.bo hidden-buf) :modified false)
            (let [main-tab (core.main_tab)]
              (delete)
              (assert (= main-tab (current-tab))
                      "Deleting another tab's task must keep the main tab current"))
            (assert (not (vim.api.nvim_buf_is_valid hidden-buf))
                    "Unmodified worktree buffer must be wiped on delete")))))))

;; #51: tab headers show the readable task title, not the slugified file name.
(T.issue 51
  (fn []
    (local root (vim.fn.getcwd))

    (fn label [fields]
      (set core.workspaces.titles
           (vim.tbl_extend :force
                           {:id :titles
                            :path root
                            :common (.. root "/.git")
                            :branch :main
                            :base_ref :main
                            :source :github
                            :repo :test/repo
                            :host :github.com
                            :number 42}
                           fields))
      (set vim.t.taskbay_workspace :titles)
      (let [{: str} (vim.api.nvim_eval_statusline (ui.tabline) {:use_tabline true})]
        (set vim.t.taskbay_workspace nil)
        (set core.workspaces.titles nil)
        str))

    (T.case "the title keeps its casing, spaces and punctuation"
      (fn []
        (let [text (label {:title "Fix Login: 100% broken"})]
          (assert (text:find "repo#42 Fix Login: 100% broken  " 1 true) text)
          (assert (not (text:find :fix-login 1 true)) text))))

    (T.case "local tasks keep the / marker"
      (fn []
        (let [text (label {:source :local :title "Local work"})]
          (assert (text:find "repo/42 Local work" 1 true) text))))

    (T.case "long titles are clipped with an ellipsis"
      (fn []
        (local columns vim.o.columns)
        (set vim.o.columns 46)
        (let [text (label {:title "A very long task title that keeps going on and on"})]
          (set vim.o.columns columns)
          (assert (text:find "repo#42 A very long task title that…" 1 true) text)
          (assert (not (text:find "on and on" 1 true)) text))))

    (T.case "a missing title falls back to task-<number>"
      (fn []
        (let [text (label {:title "  "})]
          (assert (text:find "repo#42 task-42" 1 true) text))))))

;; #75: a tab for the main checkout always exists beside task tabs, its agent works in the main
;; checkout, and finishing a task reloads the main checkout's buffers of the merged files.
;; #76: edges of the main tab, the startup agent and finishing: Git's own editor sessions, quitting
;; beside an agent, merges that remove or link files, worktrees of the user's own, relative gitdirs,
;; where a file opened over an agent lands, and finished tasks across restarts.
(T.issue :75-76
  (fn []
    (core.setup)
    (local repository (T.create_repository :repo))
    (local root (core.real repository.root))
    (local main-readme (.. root "/README.md"))
    (vim.cmd.cd (vim.fn.fnameescape root))
    (local workspace (T.prepare repository "Main tab"))

    (fn cd [path] (vim.cmd.cd (vim.fn.fnameescape path)))
    (fn tcd [path] (vim.cmd.tcd (vim.fn.fnameescape path)))
    (fn tab-count [] (length (vim.api.nvim_list_tabpages)))
    (fn lines-of [buf] (vim.api.nvim_buf_get_lines buf 0 -1 false))
    (fn window-count [] (length (vim.api.nvim_tabpage_list_wins 0)))

    (T.case "closing the main tab reopens it first, in the main checkout"
      (fn []
        (core.open workspace)
        (local task-tab (vim.api.nvim_get_current_tabpage))
        (vim.cmd :tabonly!)
        (T.sleep)
        (local tabs (vim.api.nvim_list_tabpages))
        (assert (and (= 2 (length tabs))
                     (= task-tab (. tabs 2))
                     (= task-tab (vim.api.nvim_get_current_tabpage)))
                "The main tab must come back first and the task tab stay current")
        (assert (and (= (. tabs 1) (core.main_tab)) (= root (core.real (vim.fn.getcwd -1 1))))
                "The main tab works in the main checkout")
        (assert (: (ui.tabline) :find "repo main" 1 true)
                "The main tab names the main checkout and its branch")))

    (T.case "in a tab of the user's own a task's file belongs to its worktree, in the main tab not"
      (fn []
        (vim.cmd (.. "$tabnew " (vim.fn.fnameescape (.. workspace.path "/README.md"))))
        (assert (= workspace.path (core.root)) (core.root))
        (tcd workspace.path)
        (vim.cmd.tabprevious)
        (vim.cmd.tabnext)
        (assert (= workspace.path (core.real (vim.fn.getcwd))) "Its directory is the user's")
        (vim.cmd.tabclose)
        (vim.api.nvim_set_current_tabpage (core.main_tab))
        (T.edit (.. workspace.path "/README.md"))
        (assert (= root (core.root)) (core.root))
        (vim.cmd "enew | bwipeout #")
        ;; A bare repository has no main checkout: the task keeps the one it was made in.
        (assert (= :/work (core.checkout_of {:common :/bare.git :task_root :/work})))))

    (T.case "the main tab's agent works in the main checkout, also for a task's file"
      (fn []
        (vim.api.nvim_set_current_tabpage (core.main_tab))
        (T.idle_agent)
        (T.edit (.. workspace.path "/README.md"))
        (terminal.toggle)
        ;; A terminal is named after the directory its process started in: term://directory//pid:command.
        (let [directory (: (vim.api.nvim_buf_get_name 0) :match "^term://(.-)//")]
          (assert (= root (core.real (vim.fn.fnamemodify directory ":p")))
                  (.. "The agent must run in the main checkout: " directory)))
        (vim.fn.jobstop vim.bo.channel)
        (vim.cmd.stopinsert)
        (vim.api.nvim_buf_delete 0 {:force true})))

    (T.case "finishing reloads the main checkout's buffers of merged files"
      (fn []
        (vim.cmd.only)
        (T.edit main-readme)
        (local readme (vim.api.nvim_get_current_buf))
        (vim.cmd.split (vim.fn.fnameescape (.. root "/new.txt")))
        (vim.api.nvim_buf_set_lines 0 0 -1 false ["typed, unsaved"])
        (local typed (vim.api.nvim_get_current_buf))
        ;; Neither an edited file the merge leaves alone nor a plugin's buffer is touched.
        (local [unrelated special]
               (icollect [_ name (ipairs [:/unrelated.txt :/special.txt])]
                 (let [buf (vim.api.nvim_create_buf true false)]
                   (vim.api.nvim_buf_set_name buf (.. root name))
                   (vim.api.nvim_buf_set_lines buf 0 -1 false [:kept])
                   buf)))
        (tset (. vim.bo special) :buftype :nofile)
        (tset (. vim.bo special) :modified false)
        (vim.fn.writefile [:merged] (.. workspace.path "/README.md"))
        (vim.fn.writefile ["from the task"] (.. workspace.path "/new.txt"))
        (vim.fn.writefile ["from the task"] (.. workspace.path "/special.txt"))
        (T.choose [{:match :Finish :answer "Commit and merge"}])
        (set T.messages [])
        (T.await #(core.finish workspace))
        (assert (vim.deep_equal (lines-of readme) [:merged]) "README must show the merge")
        (assert (= "typed, unsaved" (. (lines-of typed) 1)) "Unsaved edits must stay")
        (let [text (table.concat T.messages "\n")]
          (assert (text:find "Kept unsaved changes in" 1 true) text)
          (assert (not (text:find "unrelated.txt" 1 true)) text))
        (assert (vim.deep_equal [:kept] (lines-of special)))
        (each [_ buf (ipairs [unrelated special])] (vim.api.nvim_buf_delete buf {:force true}))
        (tset (. vim.bo typed) :modified false)))

    (T.case "taskbay's tabs are marked; any other tab is dim and named by its file"
      (fn []
        (vim.cmd (.. "$tabnew " (vim.fn.fnameescape main-readme)))
        (let [line (ui.tabline)]
          (assert (and (line:find "%#TaskbayTabMark#" 1 true)
                       (line:find "%#TabLineSel#%2T Tab 2: README.md" 1 true))
                  line))
        (vim.cmd.tabprevious)
        (assert (: (ui.tabline) :find "%#TaskbayTabOther#%2T Tab 2: README.md" 1 true) (ui.tabline))
        (vim.cmd "tabclose 2")))

    (T.case "at startup in a Git repository the main tab shows its agent, focused"
      (fn []
        (set vim.env.NVIM nil) ; run.lua and coverage.lua start the tests from Neovim
        (vim.api.nvim_set_current_tabpage (core.main_tab))
        (vim.cmd.only)
        (T.edit main-readme)
        ;; first setup: startup waits for SafeState
        ((. (require :taskbay) :setup) {:startup_agent false})
        (T.sleep)
        (assert (= 1 (window-count)) "startup_agent = false shows no agent")
        (T.configure {:startup_agent true})
        (vim.cmd.cd (vim.fn.fnameescape T.temp))
        (vim.cmd.enew)
        (terminal.startup)
        (assert (= 1 (window-count)) "Outside a Git repository no agent shows")
        (vim.cmd.cd (vim.fn.fnameescape root))
        (T.edit main-readme)
        (terminal.startup)
        (assert (vim.wait 2000 #(= 2 (window-count)) 10) "The agent must show")
        (local agent (vim.fn.winbufnr (vim.fn.winnr :l)))
        ;; Terminal mode itself needs Neovim's main loop: regression 86 checks it in an embedded editor.
        (assert (vim.wait 2000 #(= agent (vim.api.nvim_get_current_buf)) 10)
                (.. "Startup focuses the agent (buffer " (vim.api.nvim_get_current_buf) ")"))
        (vim.cmd.stopinsert)
        (assert (= root (core.real (. vim.b agent :taskbay_directory)))
                "The agent works in the main checkout")
        (terminal.startup) ; already running: nothing more
        (assert (= 2 (window-count)) "A running agent is not shown twice")
        (vim.fn.jobstop (. vim.bo agent :channel))))

    ;; #76
    (cd root)
    (vim.cmd "silent! tabonly!")
    (vim.cmd "silent! only!")
    (vim.cmd "silent! %bwipeout!")
    (T.idle_agent)
    (T.configure {:startup_agent true})

    (T.case "no startup agent inside a nested Neovim or for a file Git hands over"
      (fn []
        (let [nested vim.env.NVIM]
          (set vim.env.NVIM :/tmp/outer.sock)
          (terminal.startup)
          (set vim.env.NVIM nested))
        (T.edit (.. root :/.git/COMMIT_EDITMSG))
        (terminal.startup)
        (T.sleep)
        (assert (= 1 (length (vim.api.nvim_tabpage_list_wins 0))) "No agent may open")))

    (T.case ":q in the last window beside the agent closes the agent too"
      (fn []
        (T.edit (.. root :/README.md))
        (terminal.toggle)
        (local agent (vim.api.nvim_get_current_buf))
        (vim.cmd.stopinsert)
        (vim.cmd.wincmd :p)
        (vim.cmd :$tabnew) ; so quitting the window closes a tab rather than Neovim
        (vim.cmd.tabprevious)
        (let [tabs (tab-count)]
          (vim.cmd.quit)
          (T.sleep)
          (assert (= (tab-count) (- tabs 1)) "The tab must close with its agent"))
        (vim.fn.jobstop (. vim.bo agent :channel))))

    (T.case
      "a file opened over the agent goes to the window that already shows it, else the previous one"
      (fn []
        (let [workspace (T.prepare repository "Guard target")
              _ (core.open workspace)
              job (T.job workspace)]
          (fn edit-over-agent [name]
            (core.show workspace)
            (vim.cmd.stopinsert)
            (T.edit (.. workspace.path "/" name))
            (T.sleep))
          (T.edit (.. workspace.path :/README.md))
          (vim.cmd (.. "vsplit " (vim.fn.fnameescape (.. workspace.path :/a.txt))))
          (let [a-win (vim.api.nvim_get_current_win)
                _ (vim.cmd "wincmd l")
                readme-win (vim.api.nvim_get_current_win)]
            (edit-over-agent :a.txt)
            (assert (and (= a-win (vim.api.nvim_get_current_win))
                         (not= (vim.api.nvim_win_get_buf readme-win) (vim.fn.bufnr :a.txt)))
                    "a.txt must land in its own window, leaving README alone")
            (vim.api.nvim_set_current_win readme-win)
            (edit-over-agent :b.txt)
            (assert (and (= readme-win (vim.api.nvim_get_current_win))
                         (= :b.txt (: (vim.fn.bufname) :sub -5)))
                    "b.txt must land in the window focused before the agent"))
          (vim.fn.jobstop job.channel)
          (vim.fn.writefile [:x] (.. workspace.path :/a.txt))
          (T.finish workspace "Commit and merge"))))

    (T.case "finishing survives dangling links and says when it removed an open file"
      (fn []
        (let [workspace (T.prepare repository "Remove a file")]
          (vim.uv.fs_symlink (.. root :/nowhere) (.. root :/dangling))
          (vim.cmd.tabfirst)
          (T.edit (.. root :/dangling))
          (vim.cmd.split (vim.fn.fnameescape (.. root :/a.txt)))
          (vim.fn.delete (.. workspace.path :/a.txt))
          (set T.messages [])
          (T.finish workspace "Commit and merge")
          (let [said (table.concat T.messages "\n")]
            (assert (and workspace.finished
                         (said:find (.. "The merge removed " root :/a.txt) 1 true))
                    said))
          (vim.fn.delete (.. root :/dangling))
          (vim.cmd "silent! %bwipeout!"))))

    (T.case "a finished task stays finished after a restart, also when saved by 0.2.2"
      (fn []
        (let [{: id} (T.prepare repository "Finished before")
              {: state_dir} (core.settings)
              default (.. state_dir "/" (: (vim.fn.sha256 id) :sub 1 24) :/workspace.json)
              file (accumulate [found default
                                _ path (ipairs (vim.fn.glob (.. state_dir :/*/workspace.json)
                                                            false true))]
                     (if (= id (. (core.read_json path) :id)) path found))
              data (core.read_json file)]
          (set data.finished (os.time))
          (vim.fn.writefile [(vim.json.encode data)] file)
          (let [restarted (T.load_core)]
            (restarted.load)
            (assert (= true (. restarted.workspaces id :finished)) "Restored as finished")))))

    (T.case "a worktree of the user's own keeps its agent and branch; relative gitdirs resolve"
      (fn []
        (let [own (.. T.temp :/own)]
          (T.sh [:git :worktree :add :-q :-b :feature own] root)
          (vim.cmd.tabfirst)
          (vim.cmd.only)
          (tcd own)
          (assert (and (= own (core.home own)) (: (ui.tabline) :find "own feature" 1 true))
                  (ui.tabline))
          (vim.fn.writefile ["gitdir: ../repo/.git/worktrees/own"] (.. own :/.git))
          (cd "/")
          (assert (= (core.common own) (.. root :/.git)) (tostring (core.common own)))
          (cd root)
          (tcd root))))

    (T.case "closing the main tab of a bare repository's task reopens it in the task repository"
      (fn []
        (let [workspace (T.prepare repository :Bare)]
          (core.open workspace)
          (set workspace.common (.. T.temp :/bare.git)) ; a bare repository has no main checkout
          (vim.cmd :tabonly!)
          (T.sleep)
          (assert (= (core.real (vim.fn.getcwd -1 1)) (core.real workspace.task_root))
                  (vim.fn.getcwd -1 1))
          (set workspace.common repository.common))))

    (T.case "UX: plain error text, a silent cancelled finish, a reopened panel, a quiet unchanged save"
      (fn []
        (set T.messages [])
        (core.task #(tasks.parse {}))
        (assert (= "Keep '# Title', then a blank line and the Markdown body" (. T.messages 1))
                (vim.inspect T.messages))
        (let [workspace (T.prepare repository "Cancel finish")]
          (set T.messages [])
          (T.finish workspace :Cancel)
          (assert (and (= 0 (length T.messages)) (not workspace.finished)) (vim.inspect T.messages)))
        (ui.dashboard)
        (ui.toggle_remote)
        (T.sleep 200)
        (assert (= :taskbay vim.bo.filetype) "The panel reopens with the integration's keys")
        (ui.toggle_remote)
        (T.sleep 200)
        (vim.cmd :close)))))

(T.done "regressions: tabs (#81, #51, #75, #76)")
