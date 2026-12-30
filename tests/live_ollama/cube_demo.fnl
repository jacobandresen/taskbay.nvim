;; On-demand end-to-end test: generate a C + SDL2 + Makefile spinning 3D cube demo
;; using Taskbay + :TaskbayLive + local Ollama small model (ministral), and verify:
;;   1. `make clean && make` compiles and links `./cube` against libSDL2
;;   2. `./cube --frames 1/20 --dump-ppm` renders headlessly under SDL_VIDEODRIVER=dummy
;;   3. Rendered frames are non-blank and frame 1 != frame 20 (cube is actually spinning!)
;;
;; Never runs in `make test`, `make coverage`, or CI.
;; Run: make test-live-cube [RUNS=3] [OLLAMA_MODEL=ministral] [LIVE_TIMEOUT_S=180]
(when (or vim.env.CI vim.env.GITHUB_ACTIONS)
  (print "Skipping on-demand Ollama cube suite in CI environment.")
  (os.exit 0))

(local uv vim.uv)
(local here (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h"))
(local root (vim.fn.fnamemodify (.. here "/../../..") ":p:h"))
(local pi-agent-dir (or vim.env.PI_CODING_AGENT_DIR (.. (uv.os_homedir) :/.pi/agent)))
(local ollama-url (or vim.env.OLLAMA_URL "http://127.0.0.1:11434/v1"))
(local ollama-model (or vim.env.OLLAMA_MODEL :ministral))
(local live-delay-ms (or (tonumber vim.env.LIVE_DELAY_MS) 500))
(local live-timeout-s (or (tonumber vim.env.LIVE_TIMEOUT_S) 180))
(local runs (or (tonumber vim.env.RUNS) 1))
(local keep-tmp (= :1 vim.env.KEEP_TMP))
(local keep-on-fail (= :1 vim.env.KEEP_ON_FAIL))

(fn sh [argv ?cwd]
  (: (vim.system argv {:cwd ?cwd :text true}) :wait 30000))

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

(fn init-empty-repo [dst]
  (vim.fn.mkdir dst :p)
  (vim.fn.writefile ["# SDL2 Spinning Cube Demo"] (.. dst :/README.md))
  (let [env {:GIT_AUTHOR_NAME "Taskbay Test"
             :GIT_AUTHOR_EMAIL "test@taskbay.local"
             :GIT_COMMITTER_NAME "Taskbay Test"
             :GIT_COMMITTER_EMAIL "test@taskbay.local"}]
    (each [_ args (ipairs [[:git :init :-q :-b :main]
                           [:git :add :-A]
                           [:git :commit :-q :-m "Initial commit"]])]
      (let [res (: (vim.system args {:cwd dst :text true : env}) :wait 15000)]
        (assert (= 0 res.code) (.. (table.concat args " ") " failed: " (or res.stderr "")))))))

(local task-title "Create a C + SDL2 spinning 3D cube demo with a Makefile")
(local task-body
  (.. "Create two files in the repository root: `Makefile` and `main.c`.\n\n"
      "1. `Makefile` (target lines start at column 1; ONLY recipe lines start with a single literal TAB):\n"
      "   - First (default) target `cube: main.c` with recipe `gcc -Wall -Wextra $(shell pkg-config --cflags sdl2) main.c -o cube $(shell pkg-config --libs sdl2) -lm`.\n"
      "   - `clean:` target with recipe `rm -f cube frame1.ppm frame20.ppm`.\n\n"
      "2. `main.c`:\n"
      "   - `#include <SDL.h>`, `<math.h>`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`.\n"
      "   - Parse CLI flags: `--frames N` (default 0 = interactive loop until SDL_QUIT/Escape; when N > 0 render N frames and exit 0) and `--dump-ppm <path>` (after the last rendered frame, allocate `unsigned char pixels[640 * 480 * 3]`, call `SDL_RenderReadPixels(renderer, NULL, SDL_PIXELFORMAT_RGB24, pixels, 640 * 3)`, and write a binary `P6\\n640 480\\n255\\n` header followed by `fwrite(pixels, 1, sizeof(pixels), f)`).\n"
      "   - Create a 640x480 `SDL_Window` and `SDL_Renderer` (try `SDL_RENDERER_SOFTWARE` if accelerated fails, or use `SDL_RENDERER_SOFTWARE` so `SDL_VIDEODRIVER=dummy` works reliably).\n"
      "   - Define `const float vertices[8][3]` for a unit 3D cube and `const int edges[12][2]`. On each frame `f`, rotate a copy of the immutable vertices around X and Y axes (`angle = f * 0.08f`), perspective-project into separate `int sx[8], sy[8]` arrays (`scale = 300.0f / (z + 4.0f)`, centered at `(320, 240)`), clear to black `(0,0,0)`, set draw color to bright cyan `(0,255,255)`, draw all 12 edges with `SDL_RenderDrawLine`, and call `SDL_RenderPresent`.\n\n"
      "3. Verify by running `make` and `SDL_VIDEODRIVER=dummy ./cube --frames 5 --dump-ppm /tmp/test_cube.ppm && rm -f /tmp/test_cube.ppm`."))

(print (.. "TaskbayLive C+SDL2 Spinning Cube | model=" ollama-model
           " | runs=" runs " | timeout=" live-timeout-s "s"))

(var (passed failed) (values 0 0))

(for [i 1 runs]
  (let [tmp (vim.fn.tempname)
        repo-root (.. tmp :/repo)
        state-dir (.. tmp :/state)
        agent-dir (.. tmp :/pi-agent)
        spec-file (.. tmp :/spec.json)
        report-file (.. tmp :/report.json)]
    (vim.fn.mkdir tmp :p)
    (init-empty-repo repo-root)
    (configure-pi-dir agent-dir)
    (vim.fn.writefile
      [(vim.json.encode {:plugin_root root
                         :repo_root repo-root
                         :state_dir state-dir
                         :report_file report-file
                         :model ollama-model
                         :delay_ms live-delay-ms
                         :timeout_s live-timeout-s
                         :task_title task-title
                         :task_body task-body})]
      spec-file)
    (let [t0 (uv.hrtime)
          res (: (vim.system [:nvim :--headless :-u :NONE :-i :NONE :-l (.. here :/cube_scenario.lua)]
                             {:cwd repo-root
                              :text true
                              :env {:PI_CODING_AGENT_DIR agent-dir
                                    :TASKBAY_CUBE_SPEC spec-file}})
                 :wait (* (+ live-timeout-s 60) 1000))
          dt (/ (math.floor (/ (- (uv.hrtime) t0) 100000000)) 10)
          report (if (uv.fs_stat report-file)
                     (vim.json.decode (table.concat (vim.fn.readfile report-file) "\n"))
                     {:ok false :stage :driver :error (.. "No report (rc=" res.code "): " (or res.stderr ""))})]
      (if report.ok
          (let [vs (or report.visual_stats {})]
            (set passed (+ passed 1))
            (print (: "  PASS run %d/%d (%.1fs) | %dx%d | fg1=%d fg20=%d diff=%d | edits=%d"
                      :format i runs dt (or vs.w 0) (or vs.h 0)
                      (or vs.fg1 0) (or vs.fg2 0) (or vs.diff 0)
                      (or (?. report :last_edit :seq) 0))))
          (do
            (set failed (+ failed 1))
            (print (: "  FAIL run %d/%d (%.1fs, stage=%s): %s"
                      :format i runs dt (tostring report.stage) (tostring report.error)))
            (when report.status_snapshot
              (print (.. "    status: " (vim.json.encode report.status_snapshot))))
            (when (and report.term_tail (< 0 (length report.term_tail)))
              (print (.. "    term_tail:\n      " (table.concat report.term_tail "\n      "))))
            (when report.makefile
              (print (.. "    Makefile:\n" report.makefile)))
            (when report.main_c
              (print (.. "    main.c:\n" report.main_c)))
            (when (and report.messages (< 0 (length report.messages)))
              (print (.. "    messages: " (table.concat report.messages " | "))))))
      (if (or keep-tmp (and keep-on-fail (not report.ok)))
          (print (.. "    kept: " (or report.workspace_path tmp)))
          (vim.fn.delete tmp :rf)))))

(print (: "Summary: %d/%d passed" :format passed runs))
(os.exit (if (< 0 failed) 1 0))
