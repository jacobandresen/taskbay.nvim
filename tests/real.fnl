;; Opt-in end-to-end run with the REAL pi binary, the pinned extension and a LOCAL model.
;; Writes three tasks with Space a n, starts each from the workspace panel (Space a w, p),
;; and waits until each agent has implemented its own task in its own worktree.
;; Only a model whose provider baseUrl is on this machine is accepted; the isolated pi
;; config has no credentials, so hosted providers cannot be reached.
;;   nvim --headless -u NONE -i NONE -l tests/real.lua
;;   PI_REAL_MODEL=ollama/<id>, PI_REAL_TIMEOUT=<seconds>, PI_REAL_FOLLOWUPS=<n>
(local uv vim.uv)
(local plugin (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h:h"))
;; The pi settings template and local models (the dotfiles' pi/agent by default).
(local agent (or vim.env.TASKBAY_PI_AGENT_DIR (vim.fs.normalize (.. plugin :/../../../pi/agent))))

(fn fail [message]
  (io.stderr:write (.. "pi real: " message "\n"))
  (vim.cmd "cquit 1"))

(fn read-json [path] (vim.json.decode (table.concat (vim.fn.readfile path) "\n")))

(fn any? [items matches?]
  (accumulate [found false _ item (ipairs items) &until found]
    (matches? item)))

(when (not= 1 (vim.fn.executable :pi)) (fail "pi is not installed"))

;; Resolve and verify the local model before anything starts.
(local settings (read-json (.. agent :/settings.json.template)))
(local models (read-json (.. agent :/models.json)))
(local wanted (or vim.env.PI_REAL_MODEL (.. settings.defaultProvider "/" settings.defaultModel)))
(local (provider-name model-id) (wanted:match "^([^/]+)/(.+)$"))
(local provider (and provider-name (. models.providers provider-name)))
(when (not provider) (fail (.. wanted ": provider is not defined in pi/agent/models.json")))
(local base-url provider.baseUrl)
(let [host (or (base-url:match "^https?://%[?([^/%]]-)%]?:%d+")
               (base-url:match "^https?://([^/:]+)"))]
  (when (not (vim.tbl_contains [:127.0.0.1 :localhost "::1"] host))
    (fail (.. wanted " is not a local model (baseUrl " base-url ")"))))
(when (not (any? provider.models #(= model-id $1.id)))
  (fail (.. wanted " is not listed in pi/agent/models.json")))
(when (= :ollama provider-name)
  (let [url (.. (pick-values 1 (base-url:gsub "/v1/?$" "")) :/api/tags)
        tags (: (vim.system [:curl :-sf :-m :5 url] {:text true}) :wait)]
    (when (not= 0 tags.code) (fail (.. "Ollama is not reachable at " base-url)))
    (when (not (any? (. (vim.json.decode tags.stdout) :models)
                     #(or (= model-id $1.name) (= (.. model-id ":latest") $1.name))))
      (fail (.. wanted " is not pulled in Ollama (ollama pull " model-id ")")))))

;; Isolated pi config: your settings template and local model catalog, no credentials.
(local agent-dir (assert (uv.fs_mkdtemp (.. (uv.os_tmpdir) :/pi-real-agent-XXXXXX))))
(set settings.defaultProvider provider-name)
(set settings.defaultModel model-id)
(when vim.env.PI_REAL_THINKING
  (set settings.defaultThinkingLevel vim.env.PI_REAL_THINKING)
  (set settings.modelThinkingLevels {}))
(set settings.lastChangelogVersion (vim.trim (vim.fn.system [:pi :--version])))
(vim.fn.writefile [(vim.json.encode settings)] (.. agent-dir :/settings.json))
(vim.fn.writefile (vim.fn.readfile (.. agent :/models.json)) (.. agent-dir :/models.json))

(set package.path (.. plugin "/tests/?.lua;" package.path))
(local H ((require :harness) {:stub false
                                                    :name :taskbay-real
                                                    :rpc_timeout 120000
                                                    :cleanup [agent-dir]
                                                    :env {:PI_CODING_AGENT_DIR agent-dir}}))
(local {: repo : sh : keys : wait_for : pick : step} H)
(local timeout (* 1000 (tonumber (or vim.env.PI_REAL_TIMEOUT :1800))))
(local words [:alpha :bravo :charlie])
(local max-followups (tonumber (or vim.env.PI_REAL_FOLLOWUPS :2)))

(fn worktree [number]
  (or (. (vim.fn.glob (.. repo :-worktrees/ number "-*") false true) 1) ""))

;; What the agent of task number wrote to its file; nil without the file.
(fn result [number]
  (let [path (.. (worktree number) :/result- number :.txt)]
    (when (uv.fs_stat path) (vim.trim (table.concat (vim.fn.readfile path) "\n")))))

(fn panel-row [label number]
  (keys "<C-\\><C-n><Esc><Space>aw")
  (wait_for label #(not= nil (_G.e2e.dashboard_row $1)) 30000 number)
  (H.lua #(vim.api.nvim_win_set_cursor 0 [(_G.e2e.dashboard_row $1) 0]) number))

(fn write-tasks []
  (each [number word (ipairs words)]
    (keys :<Esc><Space>an)
    (wait_for "Space a n opens a blank task"
              #(and (= :acwrite vim.bo.buftype) (= :i (vim.fn.mode))))
    (keys (: (.. "Create result-%d.txt<CR><CR>"
                 "Create a file named result-%d.txt in the repository root. "
                 "Its entire content must be the single word %s followed by a newline. "
                 "Do not change or create any other file. Do not run tests.<Esc>:write<CR>")
             :format number number word))
    (wait_for (.. "Task " number " is saved")
              (fn [number]
                (let [info vim.b.taskbay_task]
                  (and (not= nil info) (= number info.target.number) (not vim.bo.modified))))
              8000 number)))

(fn start-agents []
  (for [number 1 3]
    (panel-row (.. "The panel lists task " number) number)
    (keys :p)
    (wait_for (.. "Task " number " starts")
              (fn [number]
                (let [job (_G.e2e.job number)]
                  (and (not= nil job) (not job.exited))))
              30000 number))
  (wait_for "Three real pi processes start and report"
            (fn []
              (faccumulate [ready (= 3 (_G.e2e.live)) number 1 3 &until (not ready)]
                (let [job (_G.e2e.job number)]
                  (and (not= nil job) (not= nil job.sequence)))))
            60000)
  (H.lua (fn [wanted]
           (for [number 1 3]
             (let [job (_G.e2e.job number)]
               (assert (= wanted job.model)
                       (: "Task %d reports model %s" :format number (tostring job.model)))
               (assert (not (vim.tbl_contains job.argv :--model))
                       "The configured default model is used"))))
         wanted))

;; Counts of the three agents by what they do now.
(fn agent-states []
  (H.lua (fn []
           (let [state {:working 0 :live (_G.e2e.live) :done 0 :waiting 0}]
             (fn count [key] (tset state key (+ 1 (. state key))))
             (for [number 1 3]
               (let [{: activity : outcome} (_G.e2e.job number)]
                 (when (= :working activity) (count :working))
                 (when (= :waiting activity) (count :waiting))
                 (when (and (= :idle activity) (not= nil outcome) (not= :unknown outcome))
                   (count :done))))
             state))))

(fn wait-for-agents []
  (let [started-at (uv.now)
        deadline (+ started-at timeout)
        followups [0 0 0]
        nudged-at {}]
    (var peak 0)
    (var last-report 0)
    (var settled? false)

    ;; A small local model sometimes ends its turn after only thinking; like a user would,
    ;; press c on its dashboard row (at most PI_REAL_FOLLOWUPS times per agent, default 2).
    (fn nudge [number]
      (let [settled (H.lua (fn [number]
                             (let [{: activity : outcome : sequence} (_G.e2e.job number)]
                               {:idle (and (= :idle activity) (not= nil outcome)
                                           (not= :unknown outcome))
                                : sequence}))
                           number)]
        (when (and settled.idle (not (result number)) (< (. followups number) max-followups)
                   (< (or (. nudged-at number) -1) settled.sequence))
          (tset followups number (+ 1 (. followups number)))
          (tset nudged-at number (+ 1 settled.sequence))
          (print (: "pi real: task %d settled without its file; follow-up %d" :format number
                    (. followups number)))
          (panel-row :Dashboard number)
          (keys :c)
          (wait_for (.. "Dashboard c continues task " number)
                    #(let [messages _G.e2e_messages
                           last (. messages (length messages))]
                       (not= nil (last:find "to continue" 1 true)))
                    30000)
          (keys :q)
          (vim.wait 1500))))

    (while (not settled?)
      (for [number 1 3] (nudge number))
      (let [state (agent-states)]
        (for [number 1 3]
          (when (and (not (result number)) (< (. followups number) max-followups)
                     (= 3 state.done))
            (set state.done 2)))
        (set peak (math.max peak state.working))
        (assert (= 3 state.live) (.. "An agent exited early\n" (H.messages)))
        (assert (= 0 state.waiting)
                (.. "An agent is waiting for terminal input\n" (H.messages)))
        (let [written (faccumulate [count 0 number 1 3] (if (result number) (+ 1 count) count))]
          (if (= 3 state.done)
              (set settled? true)
              (do
                (assert (< (uv.now) deadline)
                        (.. (: "Timed out: %d/3 settled, %d/3 files written\n" :format state.done
                               written)
                            (H.messages)))
                (when (< 30000 (- (uv.now) last-report))
                  (set last-report (uv.now))
                  (print (: "pi real: %4ds  working %d  settled %d/3  files %d/3" :format
                            (/ (- (uv.now) started-at) 1000) state.working state.done written)))
                (vim.wait 1000)
                (uv.update_time))))))
    (print (: (.. "pi real: all agents settled after %ds; peak concurrently working: %d; "
                  "follow-ups needed: %s")
              :format (/ (- (uv.now) started-at) 1000) peak (table.concat followups "/")))
    (assert (= 3 peak) (.. "All three agents must work at the same time; peak was " peak))))

(fn check-work []
  (each [number word (ipairs words)]
    (let [content (result number)]
      (assert (= word content)
              (.. (: "Task %d: expected result-%d.txt to contain %q, found %s\n" :format number
                     number word (vim.inspect content))
                  (H.messages))))
    (for [other 1 3]
      (when (not= other number)
        (assert (not (uv.fs_stat (.. (worktree number) :/result- other :.txt)))
                (.. "Task " number " did another task's work"))))
    (let [providers {}
          session (H.lua #(. (_G.e2e.by_number $1) :session_file) number)]
      (each [_ line (ipairs (vim.fn.readfile session))]
        (each [name (line:gmatch "\"provider\"%s*:%s*\"([^\"]+)\"")] (tset providers name true)))
      (assert (vim.deep_equal providers {provider-name true})
              (.. "Task " number " session used providers "
                  (vim.inspect (vim.tbl_keys providers))))))
  (assert (= "?? .tasks/" (sh [:git :status :--porcelain]))
          "The main checkout must stay untouched"))

(H.run (.. "taskbay real: three tasks implemented concurrently by local " wanted)
       (fn []
         (print (.. "pi real: using local model " wanted " (timeout " (/ timeout 1000) "s)"))
         (H.boot)
         (step "write three tasks with Space a n")
         (write-tasks)
         (step "start all three from the workspace panel")
         (start-agents)
         (step "wait for all three agents to implement their tasks")
         (wait-for-agents)
         (step "check each agent's work and that only the local model answered")
         (check-work)
         (step ":TaskbayQuit stops the agents")
         (keys "<C-\\><C-n><Esc>:TaskbayQuit<CR>")
         (pick "Stop agents and quit")
         (assert (vim.wait 15000 #(not= nil (H.exited)) 50) "TaskbayQuit must exit the editor")))
