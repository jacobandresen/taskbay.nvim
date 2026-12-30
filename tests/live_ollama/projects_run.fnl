;; On-demand runner for the 10 from-scratch example projects via Taskbay + :TaskbayLive + local Ollama.
;; Never runs in `make test`, `make coverage`, or GitHub Actions CI.
;; Run: make test-live-projects [T="c_sdl2_bounce rust_calc ..."] [OLLAMA_MODEL=ministral] [LIVE_TIMEOUT_S=150]
(when (or vim.env.CI vim.env.GITHUB_ACTIONS)
  (print "Skipping on-demand Ollama projects suite in CI environment.")
  (os.exit 0))

(local uv vim.uv)
(local here (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h"))
(local root (vim.fn.fnamemodify (.. here "/../../..") ":p:h"))
(local pi-agent-dir (or vim.env.PI_CODING_AGENT_DIR (.. (uv.os_homedir) :/.pi/agent)))
(local ollama-url (or vim.env.OLLAMA_URL "http://127.0.0.1:11434/v1"))
(local ollama-tags (.. (ollama-url:gsub "/v1$" "") :/api/tags))
(local ollama-model (or vim.env.OLLAMA_MODEL :ministral))
(local live-delay-ms (or (tonumber vim.env.LIVE_DELAY_MS) 500))
(local live-timeout-s (or (tonumber vim.env.LIVE_TIMEOUT_S) 150))
(local keep-tmp (= :1 vim.env.KEEP_TMP))
(local keep-on-fail (= :1 vim.env.KEEP_ON_FAIL))

(local load-projects (assert (loadfile (.. here :/projects.lua))))
(local all-projects ((load-projects)))

(when (vim.tbl_contains arg :--list)
  (print "Available from-scratch TaskbayLive Ollama projects:")
  (each [_ p (ipairs all-projects)]
    (let [avail (if (p.available) :ready (.. "skip: " p.skip_reason))
          vis (if p.visual " [visual]" "")]
      (print (: "  %-15s %-32s (%s)%s" :format p.name p.label avail vis))))
  (os.exit 0))

(fn sh [argv ?cwd]
  (: (vim.system argv {:cwd ?cwd :text true}) :wait 30000))

(fn check-ollama []
  (let [res (sh [:curl :-sf :--max-time :3 ollama-tags])]
    (if (not= 0 res.code)
        (values false (.. "Ollama is not reachable at " ollama-tags))
        (let [(ok data) (pcall vim.json.decode res.stdout)]
          (if (not ok)
              (values false "Invalid JSON from Ollama /api/tags")
              (let [names (icollect [_ m (ipairs (or data.models []))] (or m.name ""))
                    found (accumulate [hit false _ n (ipairs names) &until hit]
                            (or (= n ollama-model) (vim.startswith n (.. ollama-model ":"))))]
                (if found
                    (values true names)
                    (values false (.. "Model '" ollama-model "' not found in Ollama")))))))))

(fn configure-pi-dir [agent-dir]
  (vim.fn.mkdir agent-dir :p)
  (if (uv.fs_stat (.. pi-agent-dir :/models.json))
      (do
        (each [_ name (ipairs [:models.json :AGENTS.md])]
          (let [src (.. pi-agent-dir "/" name)]
            (when (uv.fs_stat src) (sh [:cp :-L src (.. agent-dir "/" name)]))))
        (let [skills-src (.. pi-agent-dir :/skills)]
          (when (uv.fs_stat skills-src) (sh [:cp :-aL skills-src (.. agent-dir :/skills)])))
        (let [src-settings (.. pi-agent-dir :/settings.json)
              settings (if (uv.fs_stat src-settings)
                           (vim.json.decode (table.concat (vim.fn.readfile src-settings) "\n"))
                           {})]
          (set settings.defaultProvider :ollama)
          (set settings.defaultModel ollama-model)
          (vim.fn.writefile [(vim.json.encode settings)] (.. agent-dir :/settings.json))))
      (do
        (vim.fn.writefile [(vim.json.encode {:defaultProvider :ollama :defaultModel ollama-model
                                             :defaultThinkingLevel :off})]
                          (.. agent-dir :/settings.json))
        (vim.fn.writefile
          [(vim.json.encode
             {:providers {:ollama {:baseUrl ollama-url
                                   :api :openai-completions
                                   :apiKey :ollama
                                   :models [{:id ollama-model
                                             :reasoning false
                                             :input [:text]
                                             :contextWindow 16384
                                             :maxTokens 3072}]}}})]
          (.. agent-dir :/models.json)))))

(fn init-empty-repo [dst label]
  (vim.fn.mkdir dst :p)
  (vim.fn.writefile [(.. "# " label)] (.. dst :/README.md))
  (let [env {:GIT_AUTHOR_NAME "Taskbay Test"
             :GIT_AUTHOR_EMAIL "test@taskbay.local"
             :GIT_COMMITTER_NAME "Taskbay Test"
             :GIT_COMMITTER_EMAIL "test@taskbay.local"}]
    (each [_ args (ipairs [[:git :init :-q :-b :main]
                           [:git :add :-A]
                           [:git :commit :-q :-m "Initial commit"]])]
      (let [res (: (vim.system args {:cwd dst :text true : env}) :wait 15000)]
        (assert (= 0 res.code) (.. (table.concat args " ") " failed: " (or res.stderr "")))))))

(fn run-project [p]
  (let [tmp (vim.fn.tempname)
        repo-root (.. tmp :/repo)
        state-dir (.. tmp :/state)
        agent-dir (.. tmp :/pi-agent)
        spec-file (.. tmp :/spec.json)
        report-file (.. tmp :/report.json)]
    (vim.fn.mkdir tmp :p)
    (init-empty-repo repo-root p.label)
    (configure-pi-dir agent-dir)
    (vim.fn.writefile
      [(vim.json.encode {:plugin_root root
                         :repo_root repo-root
                         :state_dir state-dir
                         :report_file report-file
                         :model ollama-model
                         :delay_ms live-delay-ms
                         :timeout_s live-timeout-s
                         :required_files p.required_files
                         :task_title p.task_title
                         :task_body p.task_body
                         :check_cmd p.check_cmd
                         :verify_cmd p.verify_cmd
                         :visual p.visual})]
      spec-file)
    (let [res (: (vim.system [:nvim :--headless :-u :NONE :-i :NONE :-l (.. here :/project_scenario.lua)]
                             {:cwd repo-root
                              :text true
                              :env {:PI_CODING_AGENT_DIR agent-dir
                                    :TASKBAY_PROJECT_SPEC spec-file}})
                 :wait (* (+ live-timeout-s 60) 1000))
          report (if (uv.fs_stat report-file)
                     (vim.json.decode (table.concat (vim.fn.readfile report-file) "\n"))
                     {:ok false :stage :driver :error (.. "No report (rc=" res.code "): " (or res.stderr ""))})]
      (if (or keep-tmp (and keep-on-fail (not report.ok)))
          (set report.kept_dir (or report.workspace_path tmp))
          (vim.fn.delete tmp :rf))
      report)))

;; Main --------------------------------------------------------------------------------------------
(local known (collect [_ p (ipairs all-projects)] (values p.name true)))
(local selected (when (< 0 (length arg))
                  (each [_ a (ipairs arg)]
                    (when (not (. known a))
                      (io.stderr:write (.. "Unknown project: " a "\nValid names: "
                                           (table.concat (vim.tbl_map #$.name all-projects) ", ")
                                           "\n(or pass T=--list)\n"))
                      (os.exit 2)))
                  (collect [_ a (ipairs arg)] (values a true))))

(when (= 0 (vim.fn.executable :pi))
  (io.stderr:write "SKIP: pi is not installed\n")
  (os.exit 0))

(let [(ok msg) (check-ollama)]
  (when (not ok)
    (io.stderr:write (.. "SKIP: " msg "\n"))
    (os.exit 0)))

(local queue (icollect [_ p (ipairs all-projects)]
               (when (or (= nil selected) (. selected p.name)) p)))

(print (.. "TaskbayLive From-Scratch Projects (" (length queue) ") | model=" ollama-model
           " | delay_ms=" live-delay-ms " | timeout=" live-timeout-s "s"))
(io.stdout:flush)
(var (passed failed skipped) (values 0 0 0))

(each [idx p (ipairs queue)]
  (if (not (p.available))
      (do
        (set skipped (+ skipped 1))
        (print (: "  [%d/%d] SKIP %-15s (%s)" :format idx (length queue) p.name p.skip_reason))
        (io.stdout:flush))
      (do
        (io.stdout:write (: "  [%d/%d] RUN  %-15s (%s) ... " :format idx (length queue) p.name p.label))
        (io.stdout:flush)
        (let [t0 (uv.hrtime)
              report (run-project p)
              dt (/ (math.floor (/ (- (uv.hrtime) t0) 100000000)) 10)
              edits (or (?. report :last_edit :seq) 0)
              outcome (or (?. report :status_snapshot :outcome) :unknown)]
          (if report.ok
              (let [vs report.visual_stats
                    vis-str (if vs (: " | %dx%d fg=%d/%d diff=%d" :format vs.w vs.h vs.fg1 vs.fg2 vs.diff) "")]
                (set passed (+ passed 1))
                (print (: "PASS (%.1fs, edits=%d%s)" :format dt edits vis-str)))
              (do
                (set failed (+ failed 1))
                (print (: "FAIL (%.1fs, outcome=%s, edits=%d)" :format dt outcome edits))
                (print (.. "    " (tostring (or report.error ""))))
                (when (and report.term_tail (< 0 (length report.term_tail)))
                  (print (.. "    term_tail:\n      " (table.concat report.term_tail "\n      "))))))
          (when report.kept_dir
            (print (.. "    kept: " report.kept_dir)))
          (io.stdout:flush)))))

(print (: "Summary: %d passed, %d failed, %d skipped" :format passed failed skipped))
(os.exit (if (< 0 failed) 1 0))
