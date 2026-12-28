;; End-to-end: write tasks, pick three, run three pi agents at once, using the real
;; LazyVim config and real keystrokes. pi is replaced by a scripted, offline stand-in.
;; Run: make test T=e2e
(local uv vim.uv)
(local H ((require :harness)))
(local {: repo : release : sh : keys : pick : step : agents : boot :wait_for wait-for} H)

;; A task's worktree: <repo>-worktrees/<number>-<slugified title>.
(fn worktree [number]
  (assert (. (vim.fn.glob (.. repo :-worktrees/ number "-*") false true) 1)
          (.. "No worktree for task " number)))

(fn in-worktree? [cwd number]
  (= (vim.fs.basename cwd) (vim.fs.basename (worktree number))))

(fn read [path] (table.concat (vim.fn.readfile path) "\n"))

(fn started []
  (icollect [_ event (ipairs (agents))]
    (when (= :started event.event) event)))

(fn wait-last-message [label text]
  (wait-for label #(not= nil (: (. _G.e2e_messages (length _G.e2e_messages)) :find $1 1 true)) nil
            text))

(fn wait-row [number ?label]
  (wait-for (or ?label (.. "The panel lists task " number))
            #(not= nil (_G.e2e.dashboard_row $1)) nil number))

(fn cursor-to [number]
  (H.lua #(vim.api.nvim_win_set_cursor 0 [(_G.e2e.dashboard_row $1) 0]) number))

(fn select-row [number ?label]
  (wait-row number ?label)
  (cursor-to number))

(fn open-tab [number]
  (H.lua (fn [number] ((. (require :taskbay.core) :open) (_G.e2e.by_number number)) nil) number))

(fn stop [number]
  (H.lua (fn [number] ((. (require :taskbay.core) :stop) (_G.e2e.by_number number)) nil) number))

(fn wait-task-file [label number]
  (wait-for label #(and (not= nil vim.b.taskbay_task) (= $1 vim.b.taskbay_task.target.number)) nil
            number))

;; For wait-for: whether the terminal input of the task's agent holds every text.
(fn pasted? [number ...]
  (let [path (.. ((. (require :taskbay.core) :directory) (_G.e2e.by_number number)) :/paste.txt)
        input (if (vim.uv.fs_stat path) (table.concat (vim.fn.readfile path :b) "\n") "")]
    (accumulate [all true _ text (ipairs [...]) &until (not all)]
      (not= nil (input:find text 1 true)))))

(local tasks [{:title "Add a farewell function" :body "Add farewell() next to greet() in app.py."}
              {:title "Document the greeting API" :body "Describe greet() in README.md."}
              {:title "Add greeting tests" :body "Cover greet() with a unit test."}
              {:title "Fourth queued task" :body "Waits for a free agent slot. [no changes]"}])

(fn scenario []
  (boot)

  (step "an error prompt is reported instead of hanging the harness")
  (keys ":lua error('e2e-prompt')<CR>")
  (var mode nil)
  (assert (vim.wait 30000 (fn []
                            (set mode (H.rpc :nvim_get_mode))
                            (or mode.blocking (= :r mode.mode))) 50)
          "The error must raise a prompt")
  (if mode.blocking
      ;; Neovim 0.12: the prompt defers requests. Only the deferred request gets a short timeout;
      ;; the slow traced editor needs longer for the rest.
      (let [rpc-timeout H.opts.rpc_timeout]
        (set H.opts.rpc_timeout 1000)
        (let [(ok err) (pcall H.lua #1)]
          (set H.opts.rpc_timeout rpc-timeout)
          (assert (and (not ok) (err:find "blocked at a prompt" 1 true)
                       (err:find :e2e-prompt 1 true))
                  err)))
      ;; Neovim 0.13+: the hit-enter prompt processes requests while it waits.
      (do
        (assert (= 1 (H.lua #1)) "The editor answers at a non-blocking prompt")
        (keys :<CR>)))
  (assert (= 2 (H.lua #2)) "The editor answers again once the prompt is dismissed")
  (H.allow :e2e-prompt)

  (step "write three tasks with Space a n")
  (for [index 1 3]
    (let [{: title : body} (. tasks index)]
      (keys "<Esc><Space>an")
      (wait-for "Space a n must open a blank task ready for typing"
                #(and (= :acwrite vim.bo.buftype) (= :i (vim.fn.mode))
                      (= "# " (. (vim.api.nvim_buf_get_lines 0 0 -1 false) 1))))
      (keys (.. title :<CR><CR> body "<Esc>:write<CR>"))
      (wait-for (.. "Writing task " index " must create it")
                (fn [index]
                  (let [info vim.b.taskbay_task]
                    (and (not= nil info) (= index info.target.number) (= "" vim.bo.buftype)
                         (not vim.bo.modified))))
                8000 index)))

  (step "write a fourth task with :TaskbayNew")
  (keys (.. "<Esc>:TaskbayNew " (. tasks 4 :title) :<CR>))
  (wait-task-file ":TaskbayNew <title> must create and open task 4" 4)
  (keys (.. :Go<CR> (. tasks 4 :body) "<Esc>:write<CR>"))
  (wait-for "Saving task 4 must keep the body" #(not vim.bo.modified))
  (let [files (vim.fn.readdir (.. repo :/.tasks))]
    (table.sort files)
    (assert (= 4 (length files)) (vim.inspect files))
    (each [index {: title : body} (ipairs tasks)]
      (let [name (. files index)
            content (read (.. repo :/.tasks/ name))]
        (assert (name:match (.. :^00 index "%-")) name)
        (assert (= 1 (content:find (.. "# " title) 1 true)) content)
        (assert (content:find body 1 true) (.. "Typed body must be saved: " content)))))
  (assert (= 0 (length (agents))) "Writing tasks must not start pi")
  (keys "<Esc><Space>aw")
  (wait-for "Written tasks appear in Space a w before they start"
            (fn []
              (let [lines (or (_G.e2e.float_lines :Tasks) [])
                    text (table.concat lines "\n")
                    header (text:find "0 of 3 agents running  ·  4 tasks" 1 true)]
                (faccumulate [all (not= nil header) number 1 4 &until (not all)]
                  (let [row (_G.e2e.dashboard_row number)]
                    (and (not= nil row) (not= nil (: (. lines row) :find " new " 1 true))))))))
  (keys :x)
  (wait-last-message "Actions that need a running agent explain instead" "Not started yet")
  (keys :q)

  (step "start three tasks from the workspace panel")
  (for [number 1 3]
    (keys "<C-\\><C-n><Esc><Space>aw")
    (select-row number (.. "Workspace panel must list task " number))
    (keys :p)
    (wait-for (.. "Task " number " must start from the workspace panel")
              #(let [job (_G.e2e.job $1)]
                 (and (not= nil job) (not job.exited) (= :working job.activity)))
              15000 number))
  (wait-for "Three pi agents must be working at the same time"
            #(and (faccumulate [all true number 1 3 &until (not all)]
                    (let [job (_G.e2e.job number)]
                      (and (not= nil job) (not job.exited) (= :working job.activity))))
                  (= 3 (_G.e2e.live)))
            15000)
  (H.lua #(assert (not (_G.e2e.prompt_open)) "Starting from the panel shows no prompts"))

  (step "check isolation of the three running agents")
  (let [events (started)
        seen-cwd {}
        seen-pid {}]
    (assert (= 3 (length events)) (vim.inspect events))
    (each [_ {: cwd : pid : prompt : args} (ipairs events)]
      (let [number (tonumber (cwd:match "/(%d+)%-[^/]*$"))
            task (. tasks number)]
        (assert (and number task) (.. "Agent must run in a task worktree: " cwd))
        (assert (and (not (. seen-cwd cwd)) (not (. seen-pid pid)))
                "Each task needs its own process and worktree")
        (tset seen-cwd cwd true)
        (tset seen-pid pid true)
        (assert (and (prompt:find task.title 1 true) (prompt:find task.body 1 true))
                (.. "Agent " number " must receive its own task"))
        (assert (prompt:find (.. repo :/.tasks/00 number "-") 1 true) "Prompt names the task file")
        (each [other {: title} (ipairs tasks)]
          (when (not= other number)
            (assert (not (prompt:find title 1 true)) "Task context leaked")))
        (assert (vim.tbl_contains args "Implement the attached task.")
                "The task is submitted on start")
        (assert (not (vim.tbl_contains args :--model)) "New tasks use pi-agent's default model")
        (assert (= (.. :task/ (vim.fs.basename cwd)) (sh [:git :branch :--show-current] cwd))))))
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 tabs (vim.api.nvim_list_tabpages)
                 owned {}]
             (assert (= 4 (length tabs))
                     (.. "One code tab per task plus the original: " (length tabs)))
             (each [_ tab (ipairs tabs)]
               (case (. vim.t tab :taskbay_workspace)
                 id (let [{: buf} (. core.jobs id)
                          wins (vim.api.nvim_tabpage_list_wins tab)]
                      (tset owned (. core.workspaces id :number) true)
                      (assert (accumulate [terminal false _ win (ipairs wins)]
                                (or terminal (= buf (vim.api.nvim_win_get_buf win))))
                              "Each task tab shows its own pi terminal"))))
             (assert (and (. owned 1) (. owned 2) (. owned 3) (not (. owned 4))))
             (let [{:str tabline} (vim.api.nvim_eval_statusline vim.o.tabline {:use_tabline true})]
               (each [_ {: number : title} (pairs core.workspaces)]
                 (when (<= number 3)
                   (assert (and (tabline:find (.. :project/ number " " (title:sub 1 20)) 1 true)
                                (tabline:find " working" 1 true))
                           tabline)))))))
  (assert (= "?? .tasks/" (sh [:git :status :--porcelain])) "The main checkout must stay untouched")

  (step "dashboard shows three live agents")
  (keys "<C-\\><C-n><Space>aw")
  (wait-for "Space a w must open the dashboard" #(not= nil (_G.e2e.float_lines :Tasks)))
  (H.lua (fn []
           (let [lines (_G.e2e.float_lines :Tasks)
                 text (table.concat lines "\n")]
             (assert (text:find "3 of 3 agents running" 1 true) text)
             (for [number 1 3]
               (assert (: (. lines (_G.e2e.dashboard_row number)) :find :working 1 true) text)))))
  (keys :q)

  (step "Enter and dashboard digits jump to a running task's pi")
  (keys "<Esc><Space>aw")
  (select-row 3)
  (wait-for "The footer follows the selected running task"
            #(let [(_ win) (_G.e2e.float_lines :Tasks)
                   footer (vim.inspect (. (vim.api.nvim_win_get_config win) :footer))]
               (not= nil (footer:find "x stop" 1 true))))
  (keys :<CR>)
  (wait-for "Enter jumps into task 3's pi terminal"
            #(let [core (require :taskbay.core)]
               (and (= (core.current) (_G.e2e.by_number 3)) (= :t (vim.fn.mode))
                    (= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 3) :buf)))))
  (keys "<C-\\><C-n><Space>aw")
  (wait-for "Dashboard numbers its rows"
            #(let [(lines win) (_G.e2e.float_lines :Tasks)
                   row (_G.e2e.dashboard_row 2)]
               (and (not= nil row) (not= nil (: (. lines row) :match "^ 2 "))
                    (= win (vim.api.nvim_get_current_win)))))
  (keys :2)
  (wait-for "2 jumps into task 2's pi terminal"
            #(let [core (require :taskbay.core)]
               (and (= (core.current) (_G.e2e.by_number 2))
                    (= (vim.api.nvim_get_current_buf) (. (_G.e2e.job 2) :buf))
                    (not (_G.e2e.float_lines :Tasks)))))
  (keys "<C-\\><C-n>")

  (step "a fourth task is prepared but must wait for a slot")
  (keys "<C-\\><C-n><Esc><Space>aw")
  (select-row 4)
  (keys :p)
  (wait-for "The fourth task must be prepared without starting"
            #(not= nil (: (table.concat _G.e2e_messages "\n") :find "when a slot is free" 1 true)))
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 workspace (_G.e2e.by_number 4)]
             (assert (and (= 3 (_G.e2e.live)) (not (_G.e2e.job 4)))
                     "Never exceed three live agents")
             (assert (= :prepared (core.status workspace)))
             (assert (= (core.current) workspace) "The prepared task opens its own tab"))))
  (keys "<Esc><Space>ap")
  (wait-last-message "Space a p must refuse a fourth agent" "Agent limit reached")
  (assert (= 3 (length (agents))) "No fourth process may start")

  (step "agents finish their work independently")
  (vim.fn.writefile [] release)
  (wait-for "All three agents must settle"
            #(faccumulate [all true number 1 3 &until (not all)]
               (let [job (_G.e2e.job number)]
                 (and (= :idle job.activity) (= :success job.outcome))))
            10000)
  (for [number 1 3]
    (let [result (read (.. (worktree number) :/AGENT_RESULT.md))]
      (assert (result:find (. tasks number :title) 1 true) result)))
  (assert (not (uv.fs_stat (.. repo :/AGENT_RESULT.md)))
          "Agents must not write to the main checkout")
  (wait-for "Settled agents refresh their file counts"
            #(faccumulate [all true number 1 3 &until (not all)]
               (= 1 (. (_G.e2e.by_number number) :files))))
  (H.lua (fn []
           (let [core (require :taskbay.core)]
             (for [number 1 3]
               (let [workspace (_G.e2e.by_number number)]
                 (assert (= :idle (core.status workspace)))
                 (assert (= :ollama/mellum (. core.jobs workspace.id :model))))))))

  (step "Space a s sends context to the agent of the current tab only")
  (H.lua (fn []
           (let [core (require :taskbay.core)
                 workspace (_G.e2e.by_number 2)]
             (core.open workspace)
             (vim.cmd.edit (.. workspace.path :/app.py))
             (vim.api.nvim_buf_set_lines 0 -1 -1 false ["# context for task two"]))))
  (keys "<Esc><Space>as")
  (wait-for "Context must reach agent 2" pasted? nil 2 "context for task two")
  (H.lua (fn []
           (let [core (require :taskbay.core)]
             (each [_ number (ipairs [1 3])]
               (assert (not (vim.uv.fs_stat (.. (core.directory (_G.e2e.by_number number))
                                                :/paste.txt)))
                       (.. "Context leaked to " number))))))
  (keys "<C-\\><C-n>")

  (step "Space a e in the task file asks the task's own agent to revise it")
  (open-tab 3)
  (keys "<Esc><Space>av")
  (wait-task-file "Space a v opens task 3's file" 3)
  (keys :<Space>ae)
  (wait-for "Space a e must ask for a revision"
            #(_G.e2e.prompt_open))
  (H.lua (fn []
           (let [shown (accumulate [shown false _ win (ipairs (vim.api.nvim_tabpage_list_wins 0))]
                         (let [buf (vim.api.nvim_win_get_buf win)
                               name (vim.api.nvim_buf_get_name buf)]
                           (or shown (and (name:find "/.tasks/003-" 1 true)
                                          (. vim.b buf :taskbay_task)))))]
             (assert (and shown (= vim.t.taskbay_workspace (. (_G.e2e.by_number 3) :id)))
                     "The canonical task file opens in its own tab")
             nil)))
  (keys "Split it into two steps")
  (wait-for "The request is typed into the prompt"
            #(not= nil (: (vim.fn.getcmdline) :find "two steps" 1 true)))
  (keys :<CR>)
  (wait-for "The revision request must reach agent 3" pasted? 15000 3 "Split it into two steps")
  (H.lua (fn []
           (let [directory ((. (require :taskbay.core) :directory) (_G.e2e.by_number 3))
                 text (table.concat (vim.fn.readfile (.. directory :/paste.txt)) "\n")]
             (assert (and (text:find "/.tasks/003-" 1 true)
                          (text:find "Edit only the local task file" 1 true))
                     text))))
  (keys "<C-\\><C-n>")

  (step "edit task 1's description and restart it with R in the panel")
  (open-tab 1)
  (keys "<Esc><Space>av")
  (wait-for "Space a v opens task 1's file in its tab"
            #(let [info vim.b.taskbay_task]
               (and (not= nil info) (= 1 info.target.number)
                    (= vim.t.taskbay_workspace (. (_G.e2e.by_number 1) :id)))))
  (keys "Go<CR>Also add a goodbye() alias.<Esc>:write<CR>")
  (wait-last-message "Saving a started task points to restart"
                     "project/1-add-a-farewell-function: ")
  (vim.fn.writefile ["work from the first conversation"] (.. (worktree 1) :/kept-work.txt))
  (let [old-job (H.lua #(. (_G.e2e.job 1) :channel))]
    (keys :<Space>aw)
    (select-row 1)
    (keys :R)
    (pick "Restart with the current task")
    (wait-for "Task 1 restarts in a new conversation"
              (fn [old-job]
                (let [job (_G.e2e.job 1)]
                  (and (not= nil job) (not= old-job job.channel) (not job.exited)
                       (not= nil job.sequence) (= 3 (_G.e2e.live)))))
              10000 old-job))
  (H.lua (fn []
           (let [{: id} (_G.e2e.by_number 1)]
             (var terms 0)
             (each [_ tab (ipairs (vim.api.nvim_list_tabpages))]
               (when (= id (. vim.t tab :taskbay_workspace))
                 (each [_ win (ipairs (vim.api.nvim_tabpage_list_wins tab))]
                   (when (= :terminal (. vim.bo (vim.api.nvim_win_get_buf win) :buftype))
                     (set terms (+ terms 1))))))
             (assert (= 1 terms)
                     (.. "The restarted agent replaces the old terminal in the task tab: "
                         terms)))))
  (let [events (started)
        {: cwd : resumed : prompt : args &as restarted} (. events (length events))]
    (assert (and (= :started restarted.event) (in-worktree? cwd 1) (not resumed))
            (vim.inspect restarted))
    (assert (prompt:find "Also add a goodbye() alias." 1 true)
            "The restart sends the edited description")
    (assert (prompt:find "A previous run stopped in this worktree" 1 true)
            "The restarted prompt tells pi to pick up the worktree's existing work")
    (assert (: (. args (+ 2 (vim.fn.index args :--session-id))) :match "%-r1$")
            "A fresh session id"))
  (assert (uv.fs_stat (.. (worktree 1) :/kept-work.txt)) "Restarting keeps the worktree's changes")
  (keys "<C-\\><C-n>")

  (step "stop task 2 from the dashboard, then start the queued task 4")
  (keys "<Esc><Space>aw")
  (select-row 2)
  (keys :x)
  (wait-for "Task 2 must stop and release its slot while keeping the panel open"
            (fn []
              (let [core (require :taskbay.core)
                    workspace (_G.e2e.by_number 2)
                    lines (_G.e2e.float_lines :Tasks)
                    row (_G.e2e.dashboard_row 2)]
                (and (. (_G.e2e.job 2) :exited) (= :stopped (core.status workspace))
                     (= 2 (_G.e2e.live))
                     (not (vim.uv.fs_stat (.. (core.directory workspace) :/owner.json)))
                     (not= nil lines) (not= nil row)
                     (not= nil (: (. lines row) :find :stopped 1 true))
                     (not (: (vim.iter (vim.api.nvim_list_tabpages)) :any
                             #(= workspace.id (. vim.t $1 :taskbay_workspace))))))))
  (assert (uv.fs_stat (.. (worktree 2) :/AGENT_RESULT.md)) "Stopping keeps the agent's work")
  (cursor-to 4)
  (keys :p)
  (wait-for "Task 4 must take the free slot"
            #(let [job (_G.e2e.job 4)]
               (and (not= nil job) (not job.exited) (= :success job.outcome) (= 3 (_G.e2e.live))))
            10000)
  (assert (not (uv.fs_stat (.. (worktree 4) :/AGENT_RESULT.md)))
          "The scripted agent was told to change nothing")
  (wait-for "A settled agent that changed nothing is flagged"
            #(let [core (require :taskbay.core)]
               (and (= "no changes" (core.status (_G.e2e.by_number 4)))
                    (= :idle (core.status (_G.e2e.by_number 3))))))
  (keys "<C-\\><C-n><Esc><Space>aw")
  (wait-for "Dashboard flags task 4"
            #(let [row (_G.e2e.dashboard_row 4)]
               (and (not= nil row)
                    (not= nil (: (. (_G.e2e.float_lines :Tasks) row) :find "no changes" 1 true)))))
  (cursor-to 4)
  (keys :c)
  (wait-for "c asks task 4's own agent to continue and submits it" pasted? nil 4
            "left the worktree unchanged" "\27[201~\r")
  (H.lua #(assert (_G.e2e.float_lines :Tasks) "c keeps the dashboard open"))
  (cursor-to 2)
  (keys :c)
  (wait-last-message "c refuses a stopped agent" "Start the agent first (p)")
  (keys :q)

  (step "resume task 2 after another agent stops")
  (stop 1)
  (wait-for "Task 1 stops" #(and (. (_G.e2e.job 1) :exited) (= 2 (_G.e2e.live))))
  (H.lua (fn []
           (let [store (require :taskbay.store)
                 workspace (_G.e2e.by_number 2)
                 task (store.get workspace)]
             (store.update workspace task.title (.. task.body "\n\nAlso document farewell()."))
             nil)))
  (open-tab 2)
  (keys "<Esc><Space>ap")
  (wait-for "Resuming after an edit sends the updated task into the conversation" pasted? nil 2
            "The task description was updated" "Also document farewell()." "\27[201~\r")
  (wait-for "Space a p resumes task 2"
            #(let [job (_G.e2e.job 2)]
               (and (not= nil job) (not job.exited) (not= nil job.sequence) (= 3 (_G.e2e.live)))))
  (let [resumed (accumulate [last nil _ event (ipairs (started))]
                  (if event.resumed event last))]
    (assert (and resumed (in-worktree? resumed.cwd 2) (= "" resumed.prompt))
            "Resume without replaying the task"))

  (step ":TaskbayQuit stops every agent and keeps worktrees")
  (let [pids (icollect [_ {: pid} (ipairs (started))] pid)]
    (keys "<C-\\><C-n><Esc>:TaskbayQuit<CR>")
    (wait-last-message ":TaskbayQuit must refuse while a file has unsaved edits"
                       "Save or discard modified files")
    (assert (= nil (H.exited)) "Unsaved edits must keep the editor open")
    (H.lua (fn []
             (let [buf (vim.fn.bufnr (.. (. (_G.e2e.by_number 2) :path) :/app.py))]
               (assert (. vim.bo buf :modified))
               (vim.api.nvim_buf_call buf #(vim.cmd "silent write"))
               nil)))
    (keys ":TaskbayQuit<CR>")
    (pick "Stop agents and quit")
    (assert (vim.wait 8000 #(not= nil (H.exited)) 25) "TaskbayQuit must exit the editor")
    (each [_ pid (ipairs pids)]
      (assert (vim.wait 2000 #(not (uv.kill pid 0)) 25)
              (.. "pi process " pid " survived :TaskbayQuit"))))
  (for [number 1 3]
    (assert (uv.fs_stat (.. (worktree number) :/AGENT_RESULT.md)) (.. "Worktree " number " kept")))

  (step "a new editor restores every workspace without starting agents")
  (local before-restart (length (agents)))
  (boot)
  (keys :<Space>aw)
  (wait-for "Dashboard lists the four saved workspaces"
            #(let [text (table.concat (or (_G.e2e.float_lines :Tasks) []) "\n")]
               (and (not= nil (text:find "0 of 3 agents running" 1 true))
                    (not= nil (text:find "4 tasks" 1 true)))))
  (H.lua (fn []
           (let [core (require :taskbay.core)]
             (for [number 1 4]
               (assert (= :stopped (core.status (_G.e2e.by_number number)))
                       (.. "Task " number " restored as stopped"))))))
  (vim.wait 300)
  (assert (= before-restart (length (agents))) "Restoring workspaces must not start pi")
  (keys "<C-\\><C-n><Esc><Space>aw")
  (wait-row 1 "Workspace panel must list the restored workspaces")
  (keys :v)
  (wait-task-file "v opens task 1's file from the panel" 1)
  (keys "<Esc><Space>aw")
  (select-row 1)
  (keys :<CR>)
  (wait-for "Enter opens a stopped task's tab without starting pi"
            #(and (= ((. (require :taskbay.core) :current)) (_G.e2e.by_number 1))
                  (. (or (_G.e2e.job 1) {:exited true}) :exited)))
  (assert (= before-restart (length (agents))) "Opening a stopped task must not start pi")
  (keys "<Esc><Space>ap")
  (wait-for "Space a p in the task tab resumes task 1"
            #(let [job (_G.e2e.job 1)]
               (and (not= nil job) (not job.exited) (not= nil job.sequence)
                    (= ((. (require :taskbay.core) :current)) (_G.e2e.by_number 1)))))
  (stop 1)
  (wait-for "Task 1 stops" #(. (_G.e2e.job 1) :exited))
  (keys "<C-\\><C-n><Esc><Space>aw")
  (select-row 3)
  (keys :p)
  (wait-for "p resumes task 3 in the new editor"
            #(let [job (_G.e2e.job 3)]
               (and (not= nil job) (not job.exited) (not= nil job.sequence)
                    (= ((. (require :taskbay.core) :current)) (_G.e2e.by_number 3)))))
  (let [events (agents)
        {: event : resumed : cwd : prompt : args &as last} (. events (length events))]
    (assert (and (= :started event) resumed (in-worktree? cwd 3) (= "" prompt))
            (.. "Resume the saved session after a restart: " (vim.inspect last)))
    (assert (: (. args (+ 2 (vim.fn.index args :--session))) :find :session.jsonl 1 true)))
  (stop 3)
  (wait-for "Task 3 stops" #(. (_G.e2e.job 3) :exited))
  (keys "<Esc><Space>aw")
  (select-row 3)

  (step "m in the panel finishes task 3: stops pi, commits, merges into main, marks finished")
  (keys :m)
  (pick "Commit and merge")
  (wait-for "Task 3 merges and is marked finished"
            #(let [core (require :taskbay.core)
                   workspace (_G.e2e.by_number 3)]
               (and (not= nil workspace.finished) (= :finished (core.status workspace))))
            15000)
  (assert (uv.fs_stat (.. repo :/AGENT_RESULT.md))
          "The finished task's work lands in the main checkout")
  (assert (uv.fs_stat (.. (worktree 3) :/AGENT_RESULT.md)) "Finishing keeps the worktree")
  (keys "<Esc><Space>aw")
  (wait-for "The finished task is flagged in the dashboard, sorted last"
            (fn []
              (let [{:dashboard_row row :float_lines float-lines} _G.e2e
                    row-3 (row 3)
                    finished (and (not= nil row-3)
                                  (: (. (float-lines :Tasks) row-3) :find :finished 1 true))]
                (and (not= nil finished)
                     (> row-3 (math.max (or (row 1) 0) (or (row 2) 0) (or (row 4) 0)))))))
  (keys :q)

  (keys "<Esc>:qa!<CR>")
  (assert (vim.wait 5000 #(not= nil (H.exited)) 25) "Editor must exit"))

(H.run (.. "taskbay e2e: wrote 4 tasks, ran 3 agents at once, queued a 4th, sent context, revised, "
           "stopped, resumed, finished and merged, quit and restored")
       scenario)
