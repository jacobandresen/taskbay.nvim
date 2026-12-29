;; Error paths and small entry points the other tests pass by.
;; Run: make test T=edges
(local T ((require :lib) {:name :edges}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local repository (T.create_repository :repo))

(fn start [workspace] (T.await #(core.start workspace)))

(T.case "a resume that cannot spawn its agent keeps the previous terminal"
  (fn []
    (let [workspace (T.prepare repository "Spawn failure")
          previous (T.start workspace)]
      (assert (T.await #(core.stop_wait workspace previous)))
      ;; Resume as if this were a new conversation.
      (set workspace.started nil)
      (set workspace.session_file nil)
      (let [restore (T.stub vim.fn :jobstart #(error "simulated spawn failure"))]
        (T.fails #(start workspace) "simulated spawn failure")
        (restore))
      (let [job (. core.jobs workspace.id)]
        (assert (and (not= job previous) job.exited (= job.buf previous.buf))
                "The old terminal stays the task's"))
      (assert (vim.api.nvim_buf_is_valid previous.buf))
      (assert (not (vim.uv.fs_stat (.. (core.directory workspace) "/owner.json")))
              "A failed start releases its lock"))))

(T.case "without a file watcher or a timer the start fails instead of running unwatched"
  (fn []
    (let [workspace (T.prepare repository "Watch failure")]
      (var restore-timer nil)
      ;; The timer fails only for the poll that replaces the watcher: vim.system needs timers too.
      (fn no-timer []
        (restore-timer)
        (values nil :EMFILE))
      (fn no-watcher []
        (set restore-timer (T.stub vim.uv :new_timer no-timer))
        (values nil "no watches left"))
      (let [restore-event (T.stub vim.uv :new_fs_event no-watcher)]
        (T.fails #(start workspace) "Cannot watch the agent lifecycle: no watches left")
        (restore-event))
      (assert (and (. core.jobs workspace.id :exited) (= 0 (core.live)))))))

(T.case "require('taskbay').review shows the current task's changes"
  (fn []
    (let [workspace (T.prepare repository "Nothing changed")
          expected (.. "No changes in " (tasks.label workspace) " yet")]
      (core.open workspace)
      ((. (require :taskbay) :review))
      (assert (vim.wait 5000 #(T.notified expected) 10) (vim.inspect T.messages)))))

(T.case "the stop key explains a task without a running agent"
  (fn []
    (let [workspace (T.prepare repository "Never started")]
      (core.open workspace)
      (T.reported #((. (require :taskbay.terminal) :stop))
                  (.. (tasks.label workspace) " has no running agent")))))

(T.case "importing several issues asks once for all of them"
  (fn []
    (let [github (require :taskbay.remotes.github)
          repo {:source :github :host :github.com :repo :test/repo :root repository.root}
          items (icollect [_ number (ipairs [7 8])]
                  {: number
                   :_detail (github.normalise {: number :title (.. "Issue " number) :body ""})})]
      (T.choose [{:match "Import 2 GitHub issues from test/repo into local tasks?"
                  :answer "Import as local task"}])
      ((. (require :taskbay.remote) :import_issues) repo items)
      (assert (vim.wait 5000 #(T.notified "Imported 2 GitHub issues as local tasks") 10)
              (vim.inspect T.messages)))))

(T.case "Fields refuses to render an unknown relation kind"
  (fn []
    (let [task (tasks.create repository :Relations)
          {: render} (require :taskbay.editor)]
      (T.fails #(render task {:relations [{:kind :eats :target :1}] :readonly {}})
               "Unknown relation kind: eats"))))

(T.case "a task's source, number and branch are checked before they name a module, a file or a branch"
  (fn []
    (each [_ source (ipairs ["../store" "a.b" "" 1])]
      (T.fails #(tasks.get {: source :number 1}) "Unknown task source"))
    (each [_ number (ipairs [0 -1 1.5 math.huge (^ 2 53) :1])]
      (T.fails #(tasks.file {:source :local :task_root repository.root : number}) "positive safe integer")
      (T.fails #(tasks.label {:source :local :repo :repo :title "Titled" : number}) "positive safe integer"))
    (let [zero (.. repository.root :/.tasks/000-zero.md)]
      (T.write zero ["# Zero" "" ""])
      (assert (T.has (select 2 (tasks.list repository)) "Invalid task ID in 000-zero.md"))
      (vim.fn.delete zero))
    (T.fails #(tasks.file {:source :local :task_root repository.root :number 1 :task_file "../001-x.md"})
             "does not match its ID")
    (T.fails #(tasks.file {:source :github :task_root repository.root :number 1}) "Only local tasks have a source file")
    (each [branch own (pairs {:task/3 true :task/3-x true :task/30 false :task/ false :main/3 false})]
      (assert (= own (tasks.owns_branch {:source :local :number 3} branch)) branch))))

(T.case "a publication lists every field that it changes"
  (fn []
    (let [{: field_changes : field_diffs} (require :taskbay.editor)
          changes (field_changes (field_diffs {:labels [:a] :assignees [:kim] :state :closed}
                                              {:labels [:b] :assignees [:lee] :milestone :v1}))]
      (assert (= "+label a, -label b, +assignee kim, -assignee lee, milestone (none), state closed"
                 (table.concat changes ", "))
              (vim.inspect changes)))))

(T.case "quitting stops no agent when a file was changed while it asked"
  (fn []
    (let [job (T.job (T.prepare repository "Quit"))
          change (fn []
                   (vim.cmd.new)
                   (vim.api.nvim_buf_set_lines 0 0 -1 false [:unsaved]))]
      (T.choose [{:match "Stop 1 agent and quit?" :before change :answer "Stop agents and quit"}])
      (T.reported core.quit "Save or discard modified files")
      (set vim.bo.buftype :acwrite) ; a Fields tab, say
      (T.reported core.quit "Save or discard modified files")
      (assert (not (or job.exited job.stop_requested core.quitting)))
      (vim.cmd :bwipeout!))))

(T.case "a quit that an agent holds up says so, and agents can start again"
  (fn []
    (let [{: wait} vim
          restores [(T.stub core :stop #nil)
                    (T.stub vim :wait (fn [ms ...] (wait (if (= 4000 ms) 50 ms) ...)))]]
      (T.choose [{:match "and quit?" :answer "Stop agents and quit"}])
      (T.reported core.quit "Agents are still stopping")
      (each [_ restore (ipairs restores)] (restore))
      (assert (not core.quitting)))))

(T.case "a start removes the status files of earlier runs, also half-written ones"
  (fn []
    (let [workspace (T.prepare repository "Spent files")
          spent (vim.tbl_map #(.. (core.directory workspace) "/" $) [:0af.json :0af.json.12.tmp :0af-task.md])
          kept (.. (core.directory workspace) :/notes.md)]
      (each [_ path (ipairs [kept (unpack spent)])] (T.write path [""]))
      (T.start workspace)
      (each [_ path (ipairs spent)] (assert (not (vim.uv.fs_stat path)) path))
      (assert (vim.uv.fs_stat kept)))))

(T.case "a task renamed twice keeps its buffer, and Fields show what changed elsewhere"
  (fn []
    (let [task (tasks.create repository "Name one")
          editor (require :taskbay.editor)
          shows #(T.has (vim.api.nvim_buf_get_name 0) $)]
      (vim.cmd.only)
      (editor.open task)
      (vim.cmd.only)
      (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10))
      (each [_ name (ipairs [:two :three])]
        (vim.api.nvim_buf_set_lines 0 0 1 false [(.. "# Name " name)])
        (vim.cmd "silent write")
        (assert (vim.wait 3000 #(shows (.. "-name-" name :.md)) 10) (T.said))
        (assert (shows vim.b.taskbay_task.target.task_file)))
      (each [_ label (ipairs [:first :second])]
        (tasks.set_meta task {:labels [label]})
        (T.await #(editor.open_fields task))
        (assert (= 1 (length (vim.api.nvim_tabpage_list_wins 0))) "Fields take the place of the text")
        (assert (T.has (T.text) (.. "labels: " label)) (T.text))
        (assert (= 3 (. (vim.api.nvim_win_get_cursor 0) 1)) "The cursor starts below the header")
        (assert (T.has vim.wo.winbar "Tab task"))
        (editor.close_fields task)
        (assert (T.has vim.wo.winbar "Tab fields") "Its own winbar returns with the text"))
      (vim.cmd :bwipeout!))))

(T.case "a task's text opens beside a file, and alone in the task's empty tab"
  (fn []
    (let [editor (require :taskbay.editor)
          workspace (T.prepare repository "Beside")
          open (fn []
                 (editor.open workspace)
                 (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10) (T.said))
                 (length (vim.api.nvim_tabpage_list_wins 0)))]
      (vim.cmd.tabnew (.. repository.root :/README.md))
      (assert (= 2 (open)))
      (assert (= (.. repository.root :/README.md)
                 (vim.api.nvim_buf_get_name (vim.fn.winbufnr 1))))
      (vim.cmd.tabclose)
      (core.open workspace)
      (assert (= 1 (open)))
      (vim.cmd.tabclose))))

(T.case "the panel opens on the task whose text it is opened from"
  (fn []
    (let [ui (require :taskbay.ui)]
      (each [_ title (ipairs ["Row one" "Row two" "Row three"])] (tasks.create repository title))
      (each [_ [task title] (ipairs [[(. (tasks.list repository "Row two") 1) "Row two"]
                                     [(T.prepare repository "Row four") "Row four"]])]
        (vim.cmd.tabnew)
        ((. (require :taskbay.editor) :open) task)
        (assert (vim.wait 3000 #(not= nil vim.b.taskbay_task) 10) (T.said))
        (ui.dashboard)
        (assert (vim.wait 3000 #(T.has (vim.api.nvim_get_current_line) title) 10) (T.text))
        (T.press :q)
        (vim.cmd.tabclose))
      ;; An issue is not the local task with its number.
      (vim.cmd.tabnew)
      (set vim.b.taskbay_fields_for (.. "github.com/a/b#" (. (tasks.list repository "Row three") 1 :number)))
      (ui.dashboard)
      (assert (vim.wait 3000 #(T.has (T.text) "Row one") 10) (T.text))
      (assert (and (T.has (T.text) "page 1/2") (= 4 (vim.fn.line "."))) (T.text))
      (T.press :q)
      (vim.cmd.tabclose))))

(T.case "a start shows the agent only when asked to"
  (fn []
    (let [settings vim.g.taskbay
          workspace (T.prepare repository "Quiet start")]
      (set vim.g.taskbay (vim.tbl_deep_extend :force settings {:pi {:show_on_startup false}}))
      (fn shown? [] (< 0 (length (vim.fn.win_findbuf (. core.jobs workspace.id :buf)))))
      (let [job (T.start workspace)]
        (assert (= workspace.id vim.t.taskbay_workspace))
        (assert (not (shown?)))
        (T.await #(core.stop_wait workspace job))
        ((. (require :taskbay.terminal) :toggle))
        (assert (vim.wait 5000 #(and (not= job (. core.jobs workspace.id)) (shown?)) 10) "The agent key asks to")
        (T.await #(core.stop_wait workspace (. core.jobs workspace.id))))
      (set vim.g.taskbay settings))))

(T.case "the main tab works in the main checkout, also from a task's file"
  (fn []
    (vim.cmd.tabfirst)
    (T.edit (.. (. (T.prepare repository "Rooted") :path) :/README.md))
    (assert (= repository.root (core.root)) (core.root))))

(T.case "setup maps every key that always works"
  (fn []
    ((. (require :taskbay.ui) :setup))
    (let [{: keys} (core.settings)]
      (each [_ [mode name] (ipairs [[:n :panel] [:n :new] [:n :agent] [:n :remote] [:n :quit] [:n :toggle] [:t :toggle]])]
        (assert (not= "" (vim.fn.maparg (. keys name) mode)) name)))))

(T.case "in a deleted directory no path resolves and the main tab still opens"
  (fn []
    (let [back (vim.uv.cwd)
          gone (.. T.temp :/gone)]
      (vim.fn.mkdir gone)
      (vim.cmd.tabfirst)
      (vim.uv.chdir gone)
      (vim.uv.fs_rmdir gone)
      (set vim.v.errmsg "")
      (vim.api.nvim_exec_autocmds :TabEnter {})
      (assert (= "" vim.v.errmsg) vim.v.errmsg)
      (let [(ok problem) (pcall core.real :file)]
        (vim.uv.chdir back)
        (assert (and (not ok) (T.has problem "Cannot resolve path .: ENOENT")) problem)))))

(T.case "a row says whether its changed files are counted, being counted or unknown"
  (fn []
    (let [workspace (T.prepare repository "Counted")
          row #(vim.iter (vim.split (T.text) "\n"))
          shows (fn [files]
                  (core.changed)
                  (vim.wait 3000 #(: (row) :any #(and (T.has $ "Counted") (T.has $ (.. " " files " ")))) 10))
          restore (T.stub core :refresh #nil)]
      ((. (require :taskbay.ui) :dashboard) workspace.id)
      (set workspace.files 3)
      (assert (shows "3") (T.text))
      (set workspace.files nil)
      (assert (shows "?") (T.text))
      (set workspace.refreshing true)
      (assert (shows "...") (T.text))
      (set workspace.refreshing false)
      (restore)
      (T.press :q))))

(T.case "an open panel moves to the task it is asked for"
  (fn []
    (let [{: dashboard} (require :taskbay.ui)]
      (each [_ id (ipairs (vim.list_slice (vim.tbl_keys core.workspaces) 1 2))]
        (dashboard id)
        (let [number (.. "#" (. core.workspaces id :number) " ")]
          (assert (vim.wait 3000 #(T.has (vim.api.nvim_get_current_line) number) 10) (T.text))))
      (T.press :q))))

(T.case "pi gets the configured provider and model"
  (fn []
    (let [settings vim.g.taskbay]
      (T.configure {:pi {:provider :local :model :tiny}})
      (let [argv ((. (require :taskbay.agents.pi) :command) {:session :s :name :n})]
        (assert (T.has (table.concat argv " ") "--provider local --model tiny") (vim.inspect argv)))
      (set vim.g.taskbay settings))))

;; Pickers -----------------------------------------------------------------------------------------

(local picker (require :taskbay.picker))

(fn open-picker [items ?opts]
  (picker.open (vim.tbl_extend :force
                               {:title " T " :footer " F " :hints " H " : items :multi true :keys {}
                                :format #[[$]]
                                :preview (fn [item show] (show (vim.split (string.rep (.. item "\n") 200) "\n")))
                                :confirm #(error "nothing to confirm")}
                               (or ?opts {})))
  (T.picker))

(T.case "a picker without items accepts nothing, follows the editor's size and leaves no buffers"
  (fn []
    (let [buffers (length (vim.api.nvim_list_bufs))
          {: preview : press} (open-picker [])
          wide (vim.api.nvim_win_get_width preview)]
      (set vim.v.errmsg "")
      (press :<Tab>)
      (press :<CR>)
      (set vim.o.columns 60)
      (vim.api.nvim_exec_autocmds :VimResized {})
      (assert (< (vim.api.nvim_win_get_width preview) wide))
      (vim.cmd "set columns&")
      (press :q)
      (assert (= "" vim.v.errmsg) vim.v.errmsg)
      (assert (and (not (T.picker)) (= buffers (length (vim.api.nvim_list_bufs))))))))

(T.case "a notification breaks a long name after a directory, never after a leading slash alone"
  (fn []
    (let [name (string.rep :x 200)]
      (assert (not (vim.startswith (core.fit (.. "/" name)) "/\n")))
      (assert (vim.startswith (core.fit (.. "/a/" name)) "/a/\n")))))

(T.case "without an agent there is no question in the way"
  #(assert (not (core.prompting nil))))

(T.case "a command outside a task is refused before it runs"
  #(T.fails #(core.run [:touch (.. T.temp :/ran)]) "must run inside task"))

(T.case "work that must not run twice at once refuses the second call, and is free again after an error"
  (fn []
    (let [busy {}
          serial #(core.serial busy :key "Already busy" $)]
      (serial #(T.fails #(serial #nil) "Already busy"))
      (T.fails #(serial #(error :failed 0)) :failed)
      (assert (= :done (serial #:done))))))

(T.case "a question's window is as high as its wrapped text, with one line to spare"
  (fn []
    (set vim.o.columns 60)
    (var answer :none)
    (picker.select :Title ["" (string.rep :x 120) "short"] [:Yes :No] #(set answer $))
    (let [{: press : win} (T.picker)]
      (assert (. vim.wo win :cursorline) "The choice under the cursor stands out")
      (assert (= (vim.api.nvim_win_get_height win) (+ 1 (. (vim.api.nvim_win_text_height win {}) :all))))
      (press :q))
    (vim.cmd "set columns&")
    (assert (= nil answer) "A closed menu answers nothing")))

(T.case "Tab marks nothing in a picker for one item"
  (fn []
    (var chosen nil)
    (let [{: go : press : win} (open-picker [:one :two]
                                            {:multi false
                                             :confirm (fn [items close] (set chosen items) (close))})]
      (vim.api.nvim_feedkeys (vim.keycode :<Tab>) :xt false)
      (assert (= win (vim.api.nvim_get_current_win)))
      (go :two)
      (press :<CR>)
      (assert (vim.deep_equal [:two] chosen) (vim.inspect chosen)))))

(T.case "each item's preview starts at its top"
  (fn []
    (let [{: preview : go : press} (open-picker [:one :two])]
      (vim.api.nvim_win_set_cursor preview [150 0])
      (go :two)
      (assert (= 1 (. (vim.api.nvim_win_get_cursor preview) 1)))
      (assert (vim.startswith (. (T.picker) :shown) :two))
      (press :<Esc>))))

(T.case "moving within a row does not load its preview again"
  (fn []
    (var loads 0)
    (let [{: press} (open-picker [:one] {:preview #(set loads (+ loads 1))})]
      (vim.api.nvim_exec_autocmds :CursorMoved {:buffer 0})
      (assert (= 1 loads) loads)
      (press :q))))

(T.case "a picker's list and preview fit the editor, side by side"
  (fn []
    (each [_ [columns lines] (ipairs [[80 24] [200 60] [40 12]])]
      (set vim.o.columns columns)
      (set vim.o.lines lines)
      (let [{: win : preview : press} (open-picker [:one])
            [left right] (vim.tbl_map vim.api.nvim_win_get_config [win preview])]
        (assert (= right.col (+ left.col left.width 2)) (vim.inspect [left.col left.width right.col]))
        (assert (>= columns (+ right.col right.width 2)))
        (assert (>= lines (+ left.row left.height 2)))
        (press :q)))
    (vim.cmd "set columns& lines&")))

(T.case "help closes also when the window it was opened from is gone"
  (fn []
    (vim.cmd.split)
    (let [from (vim.api.nvim_get_current_win)]
      (picker.show " Help " [:line])
      (vim.api.nvim_win_close from true)
      (T.press :q)
      (assert (= "" (. (vim.api.nvim_win_get_config 0) :relative))))))

(T.case "the diff picker opens a file without a task, and names the scope of a task's"
  (fn []
    (let [review (require :taskbay.review)
          workspace (T.prepare repository "Reviewed")]
      (T.root repository.root)
      (vim.cmd.tabnew)
      (T.write (.. repository.root :/new.txt) [:new])
      (T.await #(review.review))
      (assert (vim.wait 5000 #(T.picker) 10) (T.said))
      (let [{: title : press} (T.picker)]
        (assert (T.has title " working changes (") title)
        (press :<C-g>)
        (assert (T.notified "requires a task workspace"))
        (review.review)
        (assert (vim.wait 5000 #(T.picker) 10))
        (let [{: go : press} (T.picker)]
          (go :new.txt)
          (press :<CR>)))
      (assert (= (.. repository.root :/new.txt) (vim.api.nvim_buf_get_name 0)))
      (T.git repository.root :add :new.txt)
      (review.review)
      (assert (vim.wait 5000 #(T.picker) 10))
      (let [{: go : press} (T.picker)]
        (go "[staged] new.txt")
        (assert (vim.wait 5000 #(T.has (. (T.picker) :shown) "\n+new") 10) (. (T.picker) :shown))
        (assert (not (T.has (. (T.picker) :shown) "Preview truncated")))
        (press :q))
      (T.git repository.root :rm :-qf :new.txt)
      (vim.fn.delete workspace.path :rf)
      (review.review workspace)
      (assert (vim.wait 5000 #(T.notified "Worktree is missing") 10) (T.said))
      (assert (not (T.picker))))))

(T.case "quitting without agents asks nothing"
  (fn []
    (vim.cmd "silent! %bwipeout!")
    (var quit false)
    (let [restores [(T.stub core :live #0) (T.stub vim.cmd :qall #(set quit true))]]
      (core.quit)
      (each [_ restore (ipairs restores)] (restore)))
    (assert quit (T.said))))

(T.done "taskbay edges: failed starts, empty reviews and stops, multi-issue imports passed")
