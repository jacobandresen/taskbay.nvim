;; On-demand :TaskbayLive Fennel test runner against a local Ollama server.
;; Not part of `make test`, `make coverage`, or GitHub Actions CI.
;; Run: make test-live-ollama [T="c_sdl2 dotnet_csharp ts_webapp rust"]
(when (or vim.env.CI vim.env.GITHUB_ACTIONS)
  (print "Skipping on-demand Ollama suite in CI environment.")
  (os.exit 0))

(local uv vim.uv)
(local here (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h"))
(local root (vim.fn.fnamemodify (.. here "/../../..") ":p:h"))
(local examples-dir (.. root :/tests/live_ollama/examples))
(local pi-agent-dir (or vim.env.PI_CODING_AGENT_DIR (.. (uv.os_homedir) :/.pi/agent)))
(local ollama-url (or vim.env.OLLAMA_URL "http://127.0.0.1:11434/v1"))
(local ollama-tags (.. (ollama-url:gsub "/v1$" "") :/api/tags))
(local ollama-model (or vim.env.OLLAMA_MODEL :ministral))
(local live-delay-ms (or (tonumber vim.env.LIVE_DELAY_MS) 500))
(local live-timeout-s (or (tonumber vim.env.LIVE_TIMEOUT_S) 180))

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
                    (values false (.. "Model '" ollama-model "' not found in Ollama (have: "
                                      (table.concat names ", ") ")")))))))))

(fn copy-tree [src dst]
  (let [res (sh [:cp :-a (.. src "/.") dst])]
    (assert (= 0 res.code) (.. "cp failed: " (or res.stderr "")))))

(fn init-repo [example-name dst]
  (vim.fn.mkdir dst :p)
  (copy-tree (.. examples-dir "/" example-name) dst)
  (let [env {:GIT_AUTHOR_NAME "Taskbay Test"
             :GIT_AUTHOR_EMAIL "test@taskbay.local"
             :GIT_COMMITTER_NAME "Taskbay Test"
             :GIT_COMMITTER_EMAIL "test@taskbay.local"}]
    (each [_ args (ipairs [[:git :init :-q :-b :main]
                           [:git :add :-A]
                           [:git :commit :-q :-m "Initial commit"]])]
      (let [res (: (vim.system args {:cwd dst :text true : env}) :wait 15000)]
        (assert (= 0 res.code) (.. (table.concat args " ") " failed: " (or res.stderr "")))))))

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
        (vim.fn.writefile [(vim.json.encode {:defaultProvider :ollama :defaultModel ollama-model})]
                          (.. agent-dir :/settings.json))
        (vim.fn.writefile
          [(vim.json.encode
             {:providers {:ollama {:baseUrl ollama-url
                                   :api :openai-completions
                                   :apiKey :ollama
                                   :models [{:id ollama-model
                                             :reasoning (not= nil (ollama-model:find :mellum 1 true))
                                             :input [:text]
                                             :contextWindow 16384
                                             :maxTokens 4096}]}}})]
          (.. agent-dir :/models.json)))))

(fn pkg-config [flag]
  (let [res (sh [:pkg-config flag :sdl2])]
    (when (= 0 res.code) (vim.trim res.stdout))))

(fn scenarios []
  (let [sdl-cflags (pkg-config :--cflags)
        sdl-libs (pkg-config :--libs)]
    [{:name :c_sdl2
      :label "C + SDL2"
      :available #(and (= 1 (vim.fn.executable :gcc)) (= 1 (vim.fn.executable :pkg-config))
                       (not= nil sdl-cflags) (not= nil sdl-libs))
      :skip_reason "gcc, pkg-config, or SDL2 development headers not installed"
      :impl_file :src/rect_math.c
      :test_file :tests/test_rect_math.c
      :task_title "Implement rect_contains_point using SDL_PointInRect"
      :task_body (.. "1. In `src/rect_math.c`, implement `int rect_contains_point(const SDL_Rect *r, const SDL_Point *p)` "
                     "(declared in `include/rect_math.h`): return 0 if `r` or `p` is NULL, otherwise return "
                     "`SDL_PointInRect(p, r) ? 1 : 0`.\n"
                     "2. In `tests/test_rect_math.c`, add assertions testing a point inside `box` (returns 1) "
                     "and a point outside `box` (returns 0).\n"
                     "3. Keep it minimal and verify with `make test`.")
      :check_cmd "make check"
      :verify_cmd "make test"
      :expect_symbol :rect_contains_point
      :manual_comment "// manual edit verified in C + SDL2"
      :broken_line "int broken_c_syntax( { return ;"}

     {:name :dotnet_csharp
      :label ".NET (C#)"
      :available #(= 1 (vim.fn.executable :dotnet))
      :skip_reason "dotnet SDK not installed"
      :impl_file :src/Ledger.cs
      :test_file :tests/test_Ledger.cs
      :task_title "Add Ledger.BalanceAfterFee in C#"
      :task_body (.. "1. In `src/Ledger.cs`, add `public static int BalanceAfterFee(IEnumerable<int> amounts, int fee)` "
                     "which returns `Total(amounts) - fee`.\n"
                     "2. In `tests/test_Ledger.cs`, add a check inside `Run()` asserting "
                     "`Ledger.BalanceAfterFee(new[] { 50, 25 }, 10) == 65` (throw Exception if not).\n"
                     "3. Verify with `make test`.")
      :check_cmd "make check"
      :verify_cmd "make test"
      :expect_symbol :BalanceAfterFee
      :manual_comment "// manual edit verified in C#"
      :broken_line "public static class BrokenSyntax { int x = ; }"}

     {:name :ts_webapp
      :label "TypeScript (web app)"
      :available #(and (= 1 (vim.fn.executable :node)) (= 1 (vim.fn.executable :tsc)))
      :skip_reason "node or tsc not installed"
      :impl_file :src/todo.ts
      :test_file :src/todo.test.ts
      :task_title "Add toggleTodo to TypeScript web app"
      :task_body (.. "1. In `src/todo.ts`, add `export function toggleTodo(items: TodoItem[], id: number): TodoItem[]` "
                     "that returns a new array with the matching item's `done` flipped.\n"
                     "2. In `src/todo.test.ts`, import `toggleTodo` from `./todo.ts` and assert that toggling item 1 "
                     "sets `done` to `true`.\n"
                     "3. Keep TypeScript strict mode clean and verify with `make test`.")
      :check_cmd "make check"
      :verify_cmd "make test"
      :expect_symbol :toggleTodo
      :manual_comment "// manual edit verified in TypeScript"
      :broken_line "export const brokenTs: number = \"not-a-number\";"}

     {:name :rust
      :label :Rust
      :available #(= 1 (vim.fn.executable :cargo))
      :skip_reason "cargo not installed"
      :impl_file :src/lib.rs
      :test_file :tests/lib_test.rs
      :task_title "Add lerp_i32 function in Rust"
      :task_body (.. "1. In `src/lib.rs`, add `pub fn lerp_i32(a: i32, b: i32, t_percent: i32) -> i32` "
                     "which clamps `t_percent` to `0..=100` using `clamp` and returns `a + ((b - a) * t) / 100`.\n"
                     "2. In `tests/lib_test.rs`, add a `#[test]` verifying `lerp_i32(0, 100, 50) == 50` "
                     "and `lerp_i32(0, 100, 150) == 100`.\n"
                     "3. Verify with `make test`.")
      :check_cmd "make check"
      :verify_cmd "make test"
      :expect_symbol :lerp_i32
      :manual_comment "// manual edit verified in Rust"
      :broken_line "pub fn broken_rust( -> i32 { }"}]))

(fn run-scenario [s]
  (let [tmp (vim.fn.tempname)
        repo-root (.. tmp :/repo)
        state-dir (.. tmp :/state)
        agent-dir (.. tmp :/pi-agent)
        spec-file (.. tmp :/spec.json)
        report-file (.. tmp :/report.json)]
    (vim.fn.mkdir tmp :p)
    (init-repo s.name repo-root)
    (configure-pi-dir agent-dir)
    (vim.fn.writefile
      [(vim.json.encode {:plugin_root root
                         :repo_root repo-root
                         :state_dir state-dir
                         :report_file report-file
                         :model ollama-model
                         :delay_ms live-delay-ms
                         :timeout_s live-timeout-s
                         :impl_file s.impl_file
                         :test_file s.test_file
                         :task_title s.task_title
                         :task_body s.task_body
                         :check_cmd s.check_cmd
                         :verify_cmd s.verify_cmd
                         :expect_symbol s.expect_symbol
                         :manual_comment s.manual_comment
                         :broken_line s.broken_line})]
      spec-file)
    (let [res (: (vim.system [:nvim :--headless :-u :NONE :-i :NONE :-l (.. here :/scenario.lua)]
                             {:cwd repo-root
                              :text true
                              :env {:PI_CODING_AGENT_DIR agent-dir
                                    :TASKBAY_LIVE_SPEC spec-file}})
                 :wait (* (+ live-timeout-s 90) 1000))
          report (if (uv.fs_stat report-file)
                     (vim.json.decode (table.concat (vim.fn.readfile report-file) "\n"))
                     {:ok false :stage :driver :error (.. "No report (rc=" res.code "): " (or res.stderr ""))})]
      (vim.fn.delete tmp :rf)
      report)))

;; Main --------------------------------------------------------------------------------------------
(when (= 0 (vim.fn.executable :pi))
  (io.stderr:write "SKIP: pi is not installed\n")
  (os.exit 0))

(let [(ok msg) (check-ollama)]
  (when (not ok)
    (io.stderr:write (.. "SKIP: " msg "\n"))
    (os.exit 0)))

(local selected (if (< 0 (length arg))
                    (collect [_ a (ipairs arg)] (values a true))
                    nil))

(print (.. "TaskbayLive Ollama suite | model=" ollama-model " | delay_ms=" live-delay-ms
           " | timeout=" live-timeout-s "s"))
(var (passed failed skipped) (values 0 0 0))

(each [_ s (ipairs (scenarios))]
  (when (or (= nil selected) (. selected s.name))
    (if (not (s.available))
        (do
          (set skipped (+ skipped 1))
          (print (: "  SKIP %-14s (%s)" :format s.name s.skip_reason)))
        (let [t0 (uv.hrtime)
              report (run-scenario s)
              dt (/ (math.floor (/ (- (uv.hrtime) t0) 100000000)) 10)]
          (if report.ok
              (do
                (set passed (+ passed 1))
                (print (: "  PASS %-14s (%.1fs total, ollama=%.1fs, edits=%d)"
                          :format s.name dt (or report.ollama_elapsed_s 0)
                          (or (?. report :last_edit :seq) 0))))
              (do
                (set failed (+ failed 1))
                (print (: "  FAIL %-14s (%.1fs, stage=%s): %s"
                          :format s.name dt (tostring report.stage) (tostring report.error)))
                (when report.status_snapshot
                  (print (.. "    status: " (vim.json.encode report.status_snapshot))))
                (when (and report.term_tail (< 0 (length report.term_tail)))
                  (print (.. "    term_tail:\n      " (table.concat report.term_tail "\n      "))))
                (when report.verify_output
                  (print (.. "    verify_output: " (vim.trim (report.verify_output:sub 1 400)))))
                (when (and report.messages (< 0 (length report.messages)))
                  (print (.. "    messages: " (table.concat report.messages " | "))))))))))

(print (: "Summary: %d passed, %d failed, %d skipped" :format passed failed skipped))
(os.exit (if (< 0 failed) 1 0))
