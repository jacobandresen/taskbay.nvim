;; Tasks: local ones are Markdown files in .tasks/, remote ones belong to a tracker driver.
(local M {})
(local providers {})

(fn core [] (require :taskbay.core))

;; A target's source is "local" (the .tasks store) or the name of a remote driver
;; (taskbay.remotes.<name>). Workspaces saved before sources existed were GitHub issues.
(fn source [target]
  (let [kind (if (= nil target.source) :github target.source)]
    (assert (and (= :string (type kind)) (kind:match "^[%w_]+$"))
            (.. "Unknown task source: " (tostring kind)))
    kind))

(fn local? [target] (= :local (source target)))

(fn valid-id [id]
  (and (= :number (type id)) (< 0 id) (< id (^ 2 53)) (= 0 (% id 1))))

(set M.valid_id valid-id)

;; A task file: '# Title', a blank line, the Markdown body.
(fn M.text [title ?body]
  (.. "# " title "\n\n" (or ?body "") "\n"))

(fn check-title [title]
  (assert (and (= :string (type title)) (not= "" (vim.trim title)) (not (title:find "[\r\n]")))
          "Enter a single-line task title"))

(fn slug [title]
  (let [value (-> (title:lower)
                  (: :gsub "[^a-z0-9]+" "-")
                  (: :gsub "^%-+" "")
                  (: :gsub "%-+$" "")
                  (: :sub 1 60))]
    (if (= "" value) :task value)))

(fn id-text [target]
  (assert (valid-id target.number) "Task ID must be a positive safe integer")
  (: "%.0f" :format target.number))

;; The title's slug cut to width; nil without a title.
(fn titled [target width]
  (let [title (vim.trim (or target.title ""))]
    (when (not= "" title)
      (pick-values 1 (: (: (slug title) :sub 1 width) :gsub "%-+$" "")))))

;; A remote driver has these functions (see remotes/github.fnl); repo and task are tables:
;;   repository(root) -> repo
;;   list(repo, query?, limit?, opts?) -> tasks, problems?
;;   get(target) -> task
;;   create(repo, title, body?) -> task
;;   update(target, title, body, extra?)
;; and optionally title, glyph, normalise(raw) -> task, find_pr(repo, head) -> pr?,
;; create_pr(repo, opts) -> pr and pr_status(repo, number) -> pr.
(fn M.remote [name]
  (when (not (. providers name))
    (let [(ok driver) (pcall require (.. :taskbay.remotes. name))]
      (assert (and ok (= :table (type driver))) (.. "Unknown task source: " name))
      (tset providers name driver)))
  (. providers name))

;; The driver behind a target (local store or remote tracker).
(fn M.driver [target] (M.remote (source target)))

(fn local-root [target]
  (assert (or target.task_root target.root) "Local task repository is missing"))

(fn M.identity [target]
  (if (local? target)
      (.. "local:" (local-root target) "#" (id-text target))
      (.. target.host "/" target.repo "#" (id-text target))))

;; Short display name derived from the title ("2-fix-kitty-clip"); without a title or a valid
;; ID the number alone (invalid IDs keep failing loudly in id-text).
(fn M.label [target]
  (let [here? (local? target)
        title (and (valid-id target.number) (titled target 24))]
    (if title
        (.. target.repo (if here? "/" "#") (tostring target.number) "-" title)
        (.. target.repo (if here? "/task-" "#") (id-text target)))))

;; Worktree directory and branch name: the ID, then the slugified title ("3-add-a-farewell-function").
(fn M.stem [target]
  (case (titled target 40)
    title (.. (id-text target) "-" title)
    _ (id-text target)))

(fn branch-prefix [target]
  (if (local? target) :task/ :issue/))

(fn M.branch [target ?name]
  (.. (branch-prefix target) (or ?name (M.stem target))))

;; Whether a branch is this task's: task/3 (before titles were added) or task/3-<anything>.
(fn M.owns_branch [target branch]
  (let [prefix (branch-prefix target)
        number (id-text target)
        rest (branch:sub (+ 1 (length prefix)))]
    (and (vim.startswith branch prefix)
         (or (= rest number) (vim.startswith rest (.. number "-"))))))

(fn M.worktrees_dir [repo]
  (.. (vim.fs.dirname repo.root) "/" (vim.fs.basename repo.root) :-worktrees))

;; The Git side of a repository: its primary checkout and common Git directory.
(fn M.checkout [root]
  (let [{: git_common : worktrees} (core)
        common (git_common root)
        primary (. (worktrees root) 1)]
    (assert (and primary primary.path) "No primary Git worktree")
    {:root primary.path : common}))

(fn inside? [path directory] ((. (core) :inside) path directory))

(fn task-directory [target]
  (let [root (local-root target)
        directory (.. root :/.tasks)]
    (assert (inside? directory root) "Local task directory must stay inside its repository")
    directory))

;; The task number a file name starts with; nil when it is not a task file.
(fn file-number [name]
  (case (name:match "^(%d+)[%w_.-]*%.md$")
    digits (let [value (tonumber digits)]
             (assert (valid-id value) (.. "Invalid task ID in " name))
             value)))

;; problems: when given, malformed entries are recorded there and skipped instead of raising.
(fn task-files [target ?problems]
  (let [directory (task-directory target)
        files []
        seen {}
        sidecars {}]
    (fn check [condition message]
      (if condition true
          ?problems (do (table.insert ?problems message) false)
          (error message 0)))
    (when (vim.uv.fs_stat directory)
      (each [name kind (vim.fs.dir directory)]
        (let [(parsed task-id) (pcall file-number name)
              sidecar (name:match "^(%d+)%.json$")]
          (if (not parsed)
              (check false (tostring task-id))
              (and task-id (or (= :file kind) (= :link kind)))
              (when (check (and (< 0 task-id) (not (. seen task-id)))
                           (.. "Invalid or duplicate local task ID: " name))
                (tset seen task-id true)
                (table.insert files {:number task-id :task_file name}))
              sidecar
              (tset sidecars (tonumber sidecar) name))))
      ;; A metadata sidecar without its Markdown file means the task was mangled.
      (each [task-id name (pairs sidecars)]
        (check (. seen task-id) (.. "Task metadata " name " has no 'NNN-...' Markdown file")))
      (table.sort files #(< $1.number $2.number)))
    files))

;; A local task's target in repo (a local repository) without reading its file.
(fn M.local_target [repo task-number ?task-file]
  {:source :local
   :task_root repo.root
   :repo repo.repo
   :host :local
   :number task-number
   :path repo.root
   :task_file ?task-file})

(fn find-task-file [target]
  (. (or (: (vim.iter (task-files target)) :find #(= target.number $.number)) {}) :task_file))

(fn M.file [target]
  (assert (local? target) "Only local tasks have a source file")
  (id-text target)
  (let [directory (task-directory target)
        known target.task_file
        ;; A remembered filename goes stale when the title (and so the file) is renamed.
        stale (and known (not (known:find "/" 1 true)) (= target.number (file-number known))
                   (not (vim.uv.fs_lstat (.. directory "/" known))))
        name (if (or (not known) stale) (find-task-file target) known)]
    (assert (and (= :string (type name)) (= target.number (file-number name)))
            "Local task file does not match its ID")
    (let [path (.. directory "/" name)]
      (assert (inside? path directory) "Local task files must stay inside .tasks")
      path)))

(fn local-repository [root]
  (let [repo (M.checkout root)]
    (set repo.source :local)
    (set repo.task_root repo.root)
    (set repo.host :local)
    (set repo.repo (vim.fs.basename repo.root))
    repo))

(fn parse-file [path]
  (M.parse (vim.split ((. (core) :read) path) "\n" {:plain true})))

(fn local-get [target]
  (let [path (M.file target)
        task (parse-file path)]
    (set task.url path)
    (set task.task_file (vim.fs.basename path))
    (set task.meta (M.get_meta target path))
    task))

(fn matches-query? [task ?query]
  (or (not ?query) (= "" ?query)
      (: (: (.. task.title "\n" task.body) :lower) :find (?query:lower) 1 true)))

;; Returns the readable tasks, and what is wrong with the files that were skipped, or nil.
(fn local-list [repo ?query limit]
  (let [items []
        problems []]
    (each [_ {: number : task_file} (ipairs (task-files repo problems)) &until (<= limit (length items))]
      (let [item (M.local_target repo number task_file)]
        (case (pcall local-get item)
          (true task) (do
                        (set item.title task.title)
                        (set item.url task.url)
                        (set item.meta task.meta)
                        (set item.actions (M.actions task))
                        (when (matches-query? task ?query) (table.insert items item)))
          (_ problem) (table.insert problems (.. task_file ": " ((. (core) :plain_error) problem))))))
    (values items (when (< 0 (length problems))
                    (.. "Skipped malformed task files in .tasks/:\n" (table.concat problems "\n"))))))

(fn local-update [target title body]
  ((. (core) :write) (M.file target) (M.text title body))
  (set target.task_file (M.rename target)))

(fn next-id [repo]
  (let [{: real : workspaces} (core)
        root (real repo.root)
        ;; The numeric maximum: directory order is not numeric order (1000-b.md sorts before 999-a.md).
        after-files (accumulate [next 1 _ file (ipairs (task-files repo))]
                      (math.max next (+ 1 file.number)))]
    ;; A number still held by a workspace (its task file deleted or moved away outside Taskbay) is
    ;; never reused: the new task would inherit that worktree, and deleting the old row its file.
    (accumulate [next after-files _ workspace (pairs workspaces)]
      (if (and (= :local workspace.source) workspace.task_root (= root (real workspace.task_root)))
          (math.max next (+ 1 workspace.number))
          next))))

(fn create-file [repo directory title ?body]
  (let [number (next-id repo)
        task (M.local_target repo number (: "%03d-%s.md" :format number (slug title)))
        path (.. directory "/" task.task_file)]
    (set task.title title)
    (assert (inside? path directory) "Local task files must stay inside .tasks")
    ((. (core) :write_whole) path (M.text title ?body) :wx)
    task))

(fn local-create [repo title ?body]
  (let [directory (task-directory repo)]
    (vim.fn.mkdir directory :p)
    ((. (core) :with_lock) (.. directory :/.create.lock) "Task creation is locked; retry or inspect "
                           #(create-file repo directory title ?body))))

(set providers.local {:repository local-repository
                      :get local-get
                      :list local-list
                      :update local-update
                      :create local-create})

;; Keep the filename in step with the title: same number prefix, new slug.
;; Returns the (possibly new) filename and the old one when it changed.
(fn M.rename [target]
  (let [path (M.file target)
        old (vim.fs.basename path)
        task (parse-file path)
        name (.. (old:match "^(%d+)") "-" (slug task.title) :.md)
        destination (.. (vim.fs.dirname path) "/" name)
        taken (.. "Cannot rename task: " destination " already exists")]
    (if (= name old) old
        ;; link fails atomically when the name is taken; rename would silently replace another task.
        (let [(linked _ code) (vim.uv.fs_link path destination)]
          (assert (not= :EEXIST code) taken)
          (if linked
              (assert (vim.uv.fs_unlink path))
              (do
                ;; Filesystems without hard links fall back to check-then-rename.
                (assert (not (vim.uv.fs_lstat destination)) taken)
                (assert (vim.uv.fs_rename path destination))))
          (values name old)))))

(fn M.parse [lines]
  (let [first (or (. lines 1) "")
        title (first:match "^# (.+)$")]
    (assert (not (first:match "^#%s*$")) "Write the task's title after '# ' on the first line")
    (assert (and title (not= "" (vim.trim title)) (not (title:find "[\r\n]")) (= "" (. lines 2)))
            "Keep '# Title', then a blank line and the Markdown body")
    {: title :body (table.concat lines "\n" 3)}))

(fn body-lines [task]
  (vim.gsplit (or task.body "") "\n" {:plain true}))

;; Action list progress: counts '- [ ]' / '- [x]' checklist lines in the body.
;; Tasks should carry actionable items; the agent keeps the list current.
(fn M.actions [task]
  (let [counts {:done 0 :total 0}]
    (each [line (body-lines task)]
      (case (line:match "^%s*[-*] %[(.)%]")
        box (do
              (set counts.total (+ 1 counts.total))
              (when (= :x (box:lower)) (set counts.done (+ 1 counts.done))))))
    counts))

;; Up to limit unchecked '- [ ]' lines from task.body (trimmed), for focused continuation prompts.
(fn M.unchecked [task ?limit]
  (let [items []]
    (each [line (body-lines task) &until (and ?limit (<= ?limit (length items)))]
      (when (line:match "^%s*[-*] %[ %]") (table.insert items (vim.trim line))))
    items))

;; Task metadata: a '.tasks/NNN.json' sidecar next to the Markdown file. The
;; Markdown stays minimal (title, body, nothing else); the sidecar holds the
;; full snapshot of imported remote issues verbatim plus editable fields and
;; relations, and is itself a plain editable JSON file.
(fn sidecar-path [target]
  (id-text target)
  (let [directory (task-directory target)
        path (.. directory (: "/%03d.json" :format target.number))]
    (assert (inside? path directory) "Task metadata must stay inside .tasks")
    path))

;; Without task-path the Markdown file must still exist.
(fn M.meta_path [target ?task-path]
  (assert (local? target) "Only local tasks have a metadata sidecar")
  (when (not ?task-path) (M.file target))
  (sidecar-path target))

(fn M.get_meta [target ?task-path]
  (let [path (M.meta_path target ?task-path)]
    (if (not (vim.uv.fs_stat path)) {}
        (let [(ok data) (pcall (. (core) :read_json) path)]
          (assert (and ok (= :table (type data)) (or (= nil (next data)) (not (vim.islist data)))) ; {"labels":null} reads as empty
                  (.. "Task metadata must be one JSON object: " path))
          data))))

(fn remove-existing [path]
  (when (vim.uv.fs_stat path) (assert (vim.uv.fs_unlink path))))

;; Written fields replace their previous values; every other key (an imported
;; snapshot, custom keys) is preserved untouched.
(fn M.set_meta [target meta]
  (assert (= :table (type meta)) "Task metadata must be a JSON object")
  (let [path (M.meta_path target)]
    (if (= nil (next meta))
        (remove-existing path)
        ((. (core) :write) path (.. (vim.json.encode meta) "\n")))
    nil))

(fn M.enabled [target]
  (assert (or (local? target) (. ((. (core) :settings)) :remote_enabled))
          "The issue tracker integration is disabled; set vim.g.taskbay.remote_enabled = true to enable it"))

(fn M.repository [root ?kind]
  (let [target {:source (if (= nil ?kind) :local ?kind)}
        driver (M.driver target)]
    (M.enabled target)
    (let [repo (driver.repository root)]
      (set repo.source target.source)
      repo)))

(fn M.list [repo ?query ?limit ?opts]
  (M.enabled repo)
  (let [driver (M.driver repo)]
    (driver.list repo ?query (or ?limit 50) ?opts)))

(fn M.get [target]
  (M.enabled target)
  (let [driver (M.driver target)]
    (driver.get target)))

(fn M.update [target title body ?extra]
  (M.enabled target)
  (check-title title)
  (assert (= :string (type body)) "Task body must be Markdown text")
  (let [driver (M.driver target)]
    (driver.update target title body ?extra)))

;; Delete tolerates an already-missing Markdown file (stale dashboard row):
;; resolve the sidecar from the ID, the Markdown only when it still exists.
(fn M.delete [target]
  (assert (local? target) "Only local tasks can be deleted")
  (let [meta (sidecar-path target)]
    (case (pcall M.file target)
      (true path) (remove-existing path))
    (remove-existing meta)))

(fn M.create [repo title ?body]
  (M.enabled repo)
  (check-title title)
  (assert (or (= nil ?body) (= :string (type ?body))) "Task body must be Markdown text")
  (let [driver (M.driver repo)]
    (driver.create repo title ?body)))

M
