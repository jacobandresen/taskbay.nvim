;; Line coverage of the taskbay modules across its test suite, child editors included.
;; Run: make coverage
;; LuaJIT's line hook can miss a function's first line (e.g. 'return function()'); such
;; misses are listed but do not mean the line never ran.
(local self-path (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p"))
(local dir (vim.fs.dirname self-path))

;; Tracer: record "module:line" for the taskbay modules and append them on exit.
(fn trace [out]
  (jit.off)
  (let [hits {}]
    (debug.sethook (fn [_ line]
                     (let [{: source} (debug.getinfo 2 :S)
                           name (source:match "lua/taskbay/([%w_/]+)%.lua$")]
                       (when name (tset hits (.. name ":" line) true))))
                   :l)
    (vim.api.nvim_create_autocmd :VimLeave
                                 {:callback (fn []
                                              (let [file (assert (io.open out :a))]
                                                (each [key (pairs hits)] (file:write key "\n"))
                                                (file:close)
                                                nil))})))

(fn child-environment [?env out]
  (let [env (or ?env (icollect [key value (pairs (vim.fn.environ))] (.. key "=" value)))]
    ;; Replace, not repeat: Neovim 0.13 rejects an environment with a duplicate key (E685).
    (vim.list_extend (vim.tbl_filter #(not ($1:match "^TASKBAY_COVERAGE_[%u]+=")) env)
                     [:TASKBAY_COVERAGE_CHILD=1 (.. :TASKBAY_COVERAGE_OUT= out)])))

;; Child editors trace too.
(fn trace-children [out]
  (let [{: spawn} vim.uv]
    (set vim.uv.spawn
         (fn [cmd opts ...]
           (when (and (= :nvim cmd) opts opts.args)
             (table.insert opts.args 1 :--cmd)
             (table.insert opts.args 2 (.. "lua dofile(" (vim.inspect self-path) ")"))
             (set opts.env (child-environment opts.env out)))
           (spawn cmd opts ...)))))

;; The lines LuaJIT emits code for in f and the functions inside it.
(fn code-lines [f ?lines]
  (let [ju (require :jit.util)
        lines (or ?lines {})]
    (faccumulate [info (ju.funcinfo f 0) pc 1 math.huge &until (not info.currentline)]
      (do
        (tset lines info.currentline true)
        (ju.funcinfo f pc)))
    (faccumulate [constant (ju.funck f -1) k -2 (- math.huge) -1 &until (= nil constant)]
      (do
        (when (= :proto (type constant)) (code-lines constant lines))
        (ju.funck f k)))
    lines))

;; Block ends and declaration lines carry no statement of their own.
(local no-statement ["^$" "^end[,)]*$" "^else$" "^[})][,)]*$" "^%-%-" "^local function "
                     "^function " "= function%(" "^return function%("])

(fn statement? [text]
  (accumulate [statement true _ pattern (ipairs no-statement) &until (not statement)]
    (not (text:match pattern))))

;; Trace every test into out; returns the failures.
(fn run-tests [out]
  (icollect [_ test (ipairs ((loadfile (.. dir :/run.lua)) :list))]
    (let [result (: (vim.system [:nvim :--headless :-u :NONE :-i :NONE :-l self-path]
                                {:env {:TASKBAY_COVERAGE_TEST (.. dir "/" test :.lua)
                                       :TASKBAY_COVERAGE_OUT out
                                       ;; The editors run slower under the hook.
                                       :TASKBAY_RPC_TIMEOUT :60000}})
                    :wait)]
      (when (not= 0 result.code)
        (.. test ": " (: (vim.trim (or result.stderr "")) :sub -300))))))

;; Every module but wei's own.
(fn modules []
  (let [root (.. (vim.fs.dirname dir) :/lua/taskbay/)
        names (icollect [_ path (ipairs (vim.fn.globpath root :**/*.lua false true))]
                (let [name (path:sub (+ 1 (length root)) -5)]
                  (when (not (vim.startswith name :wei/)) name)))]
    (table.sort names)
    names))

;; Report per module against the lines LuaJIT emits code for.
(fn report []
  (let [out (vim.fn.tempname)
        failed (run-tests out)
        hits (collect [_ key (ipairs (vim.fn.readfile out))] key true)]
    (var total 0)
    (var covered 0)
    (each [_ name (ipairs (modules))]
      (let [path (.. (vim.fs.dirname dir) :/lua/taskbay/ name :.lua)
            source (vim.fn.readfile path)
            missed []]
        (each [line (pairs (code-lines (assert (loadfile path))))]
          (when (statement? (vim.trim (or (. source line) "")))
            (set total (+ 1 total))
            (if (. hits (.. name ":" line))
                (set covered (+ 1 covered))
                (table.insert missed line))))
        (table.sort missed)
        (print (: "%-16s %s" :format name
                  (if (= 0 (length missed)) "100%"
                      (.. "missed lines " (table.concat missed ", ")))))))
    (print (: "total %d/%d lines (%.1f%%)" :format covered total (/ (* 100 covered) total)))
    (when (< 0 (length failed))
      (print (.. "failed under tracing:\n" (table.concat failed "\n"))))
    (vim.fn.delete out)
    (vim.cmd (if (or (< 0 (length failed)) (< covered total)) "cquit 1" :qa!))))

(let [out vim.env.TASKBAY_COVERAGE_OUT
      test vim.env.TASKBAY_COVERAGE_TEST]
  (if vim.env.TASKBAY_COVERAGE_CHILD (trace out) ; an editor spawned by a test
      test (do ; one traced test process
             (trace out)
             (trace-children out)
             (set package.path (.. dir "/?.lua;" package.path))
             (dofile test))
      (report)))
