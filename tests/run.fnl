;; The offline taskbay suite, runnable from any directory:
;;   make test
;;   make test T="core regressions/agent-window"
;; runs only the named test files. Every file in tests/regressions/ runs after the main tests.
;; Loaded with the argument "list" it only returns the test names (coverage.fnl uses them).
(local mode ...)
(local dir (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":p:h"))

(fn all-tests []
  (let [tests [:helpers :terminal :tasks :core :editor :fields :copy :delete :remote :layout :focus
               :navigation :health :plan :live :edges :issues :e2e :github]
        regressions (vim.fn.globpath (.. dir :/regressions) :*.lua false true)]
    (table.sort regressions)
    (icollect [_ path (ipairs regressions) &into tests]
      (.. :regressions/ (vim.fn.fnamemodify path ":t:r")))))

(fn fail [message]
  (io.stderr:write (.. message "\n"))
  (vim.cmd "cquit 1"))

(fn run [argv ?env]
  (let [result (: (vim.system argv {:text true :env ?env}) :wait)]
    (io.stdout:write (or result.stdout "") (or result.stderr ""))
    (when (not= 0 result.code) (fail (.. (table.concat argv " ") " failed")))))

(fn run-test [name ?env]
  (run [:timeout :180 :nvim :--headless :-u :NONE :-i :NONE
        :--cmd (.. "lua package.path = " (vim.inspect (.. dir "/?.lua;")) " .. package.path")
        :-l (.. dir "/" name :.lua)] ?env))

(fn run-suite [selected]
  (each [_ test (ipairs selected)]
    (when (not (vim.uv.fs_stat (.. dir "/" test :.lua)))
      (fail (.. "No test file tests/" test :.lua))))
  (let [all? (= 0 (length selected))]
    (each [_ test (ipairs (if all? (all-tests) selected))]
      (run-test test)
      (io.stdout:write "\n"))
    (when all?
      ;; Inside the dotfiles that carry the plugin, the end-to-end flow also runs in their config.
      (when (vim.uv.fs_stat (.. dir :/../../../lua/config/lazy.lua))
        (run-test :e2e {:TASKBAY_E2E_CONFIG :dotfiles})
        (io.stdout:write " (dotfiles config)\n"))
      (run [:timeout :180 :python3 (.. dir :/pi_extension.py)]))
    (vim.cmd :qa!)))

;; nvim -l passes its script arguments in the global arg table.
(if (= :list mode) (all-tests) (run-suite (vim.list_slice (or _G.arg []) 1)))
