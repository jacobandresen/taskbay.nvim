;; The changed-files picker of a task (or of the current repository): a diff preview of
;; each file, scoped to the working changes or everything since the recorded base.
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local picker (require :taskbay.picker))

(local status-highlights {:A :DiagnosticOk :? :DiagnosticOk :D :DiagnosticError})

(local megabyte (* 1024 1024))
(local max-preview-lines 10000)

(fn format-row [item]
  (let [(status tag path) (item.text:match "^(%S+) (%[%S+%]) (.+)$")]
    [[(.. status " ") (or (. status-highlights (status:sub 1 1)) :DiagnosticWarn)]
     [(.. tag " ") :Comment]
     [path]]))

(fn diff-command [item]
  (let [argv [:git :--literal-pathspecs :--no-pager :diff :--no-color :--no-ext-diff :--no-textconv]
        add #(table.insert argv $)]
    (if item.untracked
        (vim.list_extend argv [:--no-index "--" :/dev/null item.file])
        (do
          (when item.staged (add :--cached))
          (when item.base (add item.base))
          (add "--")
          (when item.old (add item.old))
          (add item.file)))
    argv))

(fn diff-lines [stdout]
  (let [lines (vim.split stdout "\n")]
    (if (= "" stdout)
        ["No textual diff (the file may have changed since refresh)."]
        (< max-preview-lines (length lines))
        (let [shown (vim.list_slice lines 1 max-preview-lines)]
          (table.insert shown 1
                        "Preview truncated to 10,000 lines; open the file to inspect all content.")
          shown)
        lines)))

(fn load-diff [item show]
  (let [result (core.run (diff-command item) item.cwd true)]
    (if (or (= 0 result.code) (and item.untracked (= 1 result.code)))
        (show (diff-lines result.stdout) :diff)
        (show ["Diff failed:" (core.clean result.stderr)]))))

(fn preview [item show]
  ;; Git's whole output is held in memory: a huge file (a log an agent wrote) would stall the editor.
  (let [stat (vim.uv.fs_stat (.. item.cwd "/" item.file))]
    (if (and stat (< (* 5 megabyte) stat.size))
        (show [(: "%s is %.1f MB; open it to inspect it." :format (core.clean item.file)
                  (/ stat.size megabyte))])
        (do
          (show ["Loading diff..."])
          (core.task #(load-diff item show))))))

(local scope-names {:working "working changes" :issue "changes since base"})

(fn confirm [item workspace path close]
  (if (and item.status (= :D (item.status:sub 1 1)))
      (core.info "Deleted file; inspect its diff in the preview")
      (do
        (close)
        (when workspace (core.open workspace))
        (core.code_window)
        (core.with_path :edit (.. path "/" item.file)))))

(fn switch-scope [workspace scope]
  (if workspace
      (M.review workspace (if (= :working scope) :issue :working))
      (core.warn "Base comparison requires a task workspace")))

(fn review-note [item workspace]
  (core.task (fn []
               (let [job (core.live_job workspace)]
                 (if (not job)
                     (core.warn (.. "Start the agent first (" (core.key :agent) ")"))
                     (core.prompting job)
                     (do
                       (core.show workspace)
                       (core.warn "The agent is asking a question in its terminal; answer it first"))
                     (let [note (core.input (.. "Comment on " item.file ": "))]
                       (when (and note (not= "" (vim.trim note)))
                         (assert (core.paste workspace
                                             (.. "Review note on " (vim.json.encode item.file)
                                                 ":\n" (vim.trim note)))
                                 "The agent is busy with a question or has stopped; nothing was sent")
                         (core.show workspace)
                         (core.info "Review note pasted into the agent; press Enter there to submit"))))))))

(fn pick [workspace path rows scope]
  (let [keys {:<C-g> #(switch-scope workspace scope)
              :<C-r> #(M.review workspace scope)}]
    (when workspace
      (set keys.m #(core.task #(core.finish workspace)))
      (set keys.t #(core.task #(core.check workspace)))
      (set keys.s #(review-note $ workspace)))
    (picker.open {:title (: " %s (%d)%s " :format (. scope-names scope) (length rows)
                            (if workspace (.. " · " (tasks.label workspace)) ""))
                  :footer " Enter open  / search  q close "
                  :hints (if workspace
                             (.. (if (= :working scope) " C-g all since base" " C-g working")
                                 "  C-r refresh  s comment  t check  m finish ")
                             " C-g working/base  C-r refresh ")
                  :items rows
                  :format format-row
                  : preview
                  :confirm (fn [[item] close] (confirm item workspace path close))
                  : keys})))

;; The changed files of the asked scope. Without one: the working changes, or, when a task has
;; none, everything since its base. Returns the rows and the scope they belong to.
(fn changed-files [workspace path ?scope]
  (let [scope (or ?scope :working)
        rows (core.files (or workspace {: path}) scope)
        base-rows (if (and (= 0 (length rows)) workspace (not ?scope))
                      (core.files workspace :issue)
                      [])]
    (if (< 0 (length base-rows))
        (values base-rows :issue)
        (values rows scope))))

(fn M.review [?workspace ?scope]
  (let [root (if ?workspace ?workspace.path (core.root))]
    (core.task (fn []
                 (when ?workspace (core.validate ?workspace))
                 ;; Git names changes from the top of the repository, which the root (LazyVim's, in a
                 ;; monorepo) can sit below: list, preview and open them all from there.
                 (let [path (if ?workspace root
                                (core.real (vim.trim (core.git root :rev-parse :--show-toplevel))))
                       (rows scope) (changed-files ?workspace path ?scope)]
                   (if (< 0 (length rows))
                       (pick ?workspace path rows scope)
                       (core.info (if (and ?workspace (not ?scope))
                                      (.. "No changes in " (tasks.label ?workspace) " yet")
                                      (.. "No " (. scope-names scope))))))))))

M
