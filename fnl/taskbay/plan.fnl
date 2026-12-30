;; :TaskbayPlan: the open local tasks as wei lines, one per task. wei owns the line format
;; and what the keys do; this module draws the lines, carries out what wei's commands ask for, and
;; writes every change to the tasks:
;;   line order   plan.rank in the task's metadata       +name   milestone
;;   (A)-(C)      labels P1-P3                           #n      blocked_by task n (base 36)
;;   (0)-(9)      plan.estimate in the metadata          x       closed
(local M {})
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local editor (require :taskbay.editor))
(local picker (require :taskbay.picker))
(local states (vim.api.nvim_create_namespace :taskbay_plan))

(local max-lines 36) ; wei has one key per line
(local max-id 1295) ; and ids of two base-36 digits

;; wei -------------------------------------------------------------------------------------------
;; https://github.com/aklt/wei without its terminal: `make` compiles its modules, at the commit the
;; Makefile pins, to lua/taskbay/wei/.

(local wei-directory (.. (vim.fs.dirname (: (. (debug.getinfo 1 :S) :source) :sub 2)) :/wei/))

;; The part of the "date" rock that wei's datetime module uses, for YYYY-MM-DD.
(fn date [text]
  (let [(year month day) (text:match "^(%d+)-(%d+)-(%d+)$")
        time (os.time {: year : month : day :hour 12})]
    {:fmt (fn [_ format] (os.date format time))}))

;; wei's modules, loaded when first used. They require each other by bare names (text, key), which stay
;; out of package.loaded.
(local wei {: date})
(setmetatable wei {:__index (fn [_ name]
                              (let [chunk (assert (loadfile (.. wei-directory name :.lua)))]
                                (setfenv chunk (setmetatable {:require #(. wei $)} {:__index _G}))
                                (tset wei name (chunk))
                                (. wei name)))})

;; Dependencies ----------------------------------------------------------------------------------

(fn done? [item]
  (or (= :closed (. (editor.editable item.meta) :state))
      (: (vim.iter (core.workspaces_of item)) :any #(= true $.finished))))

;; The task a relation written in item names: "2", "#2", "repo/2-title", "repo/task-2", a full
;; identity, or the issue the task was imported from.
(fn find-target [target item items]
  (let [prefix (.. item.repo "/")
        name (if (vim.startswith target prefix) (target:sub (+ 1 (length prefix))) "")
        number (tonumber (or (target:match "^#?(%d+)$") (name:match "^(%d+)%-")
                             (name:match "^task%-(%d+)$")))]
    (accumulate [found nil _ other (ipairs items) &until found]
      (when (if number (= number other.number)
                (or (= target other.meta.origin) (= target (tasks.identity other))))
        other))))

;; Per list of items, by task number: the tasks each waits for. A task names them (blocked_by) or is
;; named by them (blocks).
(local known (setmetatable {} {:__mode :k}))
(fn M.prerequisites [item items]
  (when (not (. known items))
    (let [needs (vim.defaulttable #[])]
      (fn add [task other]
        (when (and task other (not= task.number other.number)
                   (not (vim.tbl_contains (. needs task.number) other)))
          (table.insert (. needs task.number) other)))
      (each [_ source (ipairs items)]
        (each [_ {: kind : target} (ipairs (. (editor.editable source.meta) :relations))]
          (case kind
            :blocked_by (add source (find-target target source items))
            :blocks (add (find-target target source items) source))))
      (tset known items needs)))
  (if (= :local item.source) (. known items item.number) [])) ; an issue may have a task's number

;; Those not finished yet.
(fn M.blockers [item items] (vim.tbl_filter #(not (done? $)) (M.prerequisites item items)))

;; Open local tasks that waited on workspace and now have no unfinished blockers.
(fn M.unblocked [workspace]
  (if (not= :local workspace.source) []
      (let [items (pick-values 1 (tasks.list {:source :local
                                              :root workspace.task_root
                                              :repo workspace.repo}
                                             nil math.huge))]
        (vim.tbl_filter (fn [item]
                          (and (not (done? item))
                               (= 0 (length (core.workspaces_of item)))
                               (: (vim.iter (M.prerequisites item items)) :any #(= workspace.number $.number))
                               (= 0 (length (M.blockers item items)))))
                        items))))

;; What an agent is told about the tasks that its task builds on, or nil.
(fn M.context [workspace]
  (when (= :local workspace.source)
    (let [items (pick-values 1 (tasks.list {:source :local :root workspace.task_root :repo workspace.repo}
                                           nil math.huge))
          lines (vim.tbl_map #(.. "- #" $.number " " (core.clean $.title)
                                  (if (done? $) " (finished): " " (NOT finished): ") $.url)
                             (M.prerequisites workspace items))]
      (when (< 0 (length lines))
        (.. "## Prerequisites\nThis task builds on these tasks:\n" (table.concat lines "\n")
            "\n- Read their files when you need the context; do not edit them."
            "\n- When something they should have delivered is missing here, report it; do not redo it.")))))

;; "#1, #2"
(fn M.numbers [items]
  (table.concat (vim.tbl_map #(.. "#" $.number) items) ", "))

;; Tasks as lines --------------------------------------------------------------------------------

(local priorities {:A :P1 :B :P2 :C :P3})

(fn priority-of [labels]
  (: (vim.iter [:A :B :C]) :find #(vim.tbl_contains labels (. priorities $))))

(fn plan-of [item]
  (if (= :table (type item.meta.plan)) item.meta.plan {}))

(fn estimate-of [item]
  (case (. (plan-of item) :estimate)
    (where estimate (vim.tbl_contains [0 1 2 3 4 5 6 7 8 9] estimate)) estimate))

(fn rank-of [item]
  (case (. (plan-of item) :rank)
    (where rank (= :number (type rank))) rank
    _ math.huge))

(set M.rank rank-of)

;; A milestone is one word in a line.
(fn milestone-word [name] (pick-values 1 (name:gsub "%s+" "_")))
(fn milestone-of [item] (milestone-word (or (. (editor.editable item.meta) :milestone) "")))

;; line with the words in quotes that wei would read as something else than text or a kind in keep.
(fn quote-words [line keep]
  (let [tokens (wei.text.read-line line)
        kept [:tag :context (unpack keep)]]
    (pick-values 1 (line:gsub "%S+" #(case (table.remove tokens 1)
                                       (where [kind] (not (vim.tbl_contains kept kind))) (.. "\"" $ "\""))))))

(fn unquote-words [title]
  (pick-values 1 (title:gsub "%S+" #(case ($:match "^\"(.+)\"$")
                                      (where word (= :table (type (. (wei.text.read-line word) 1)))) word))))

(fn line-of [item items]
  (let [{: labels : milestone} (editor.editable item.meta)
        priority (priority-of labels)
        estimate (estimate-of item)
        tokens [(quote-words item.title []) [:id item.number]]]
    (when estimate (table.insert tokens [:est estimate]))
    (when priority (table.insert tokens [:pri priority]))
    (when milestone (table.insert tokens [:project (milestone-word milestone)]))
    (each [_ {: number} (ipairs (M.blockers item items))]
      (when (<= number max-id) (table.insert tokens [:ref number])))
    (wei.text.stringify-line tokens)))

(local parts {:done :done :pri :priority :est :estimate :project :milestone :id :number})

;; What a line says about its task; twice names a part it has two of. Dates (wei stamps done and added
;; lines) are not kept.
(fn read-line [line]
  (let [said {:needs []}
        words []]
    (each [_ token (ipairs (wei.text.read-line line))]
      (case token
        [:date] nil
        [:ref number] (when (not (vim.tbl_contains said.needs number)) (table.insert said.needs number))
        (where [kind ?value] (. parts kind))
        (let [part (. parts kind)]
          (when (. said part) (set said.twice part))
          (tset said part (or ?value true)))
        _ (table.insert words (wei.text.format-token token))))
    (set said.title (table.concat words " "))
    said))

;; Typed lines: dates, times and key:value words, which wei would drop or move, are part of a new title.
(fn typed [lines]
  (pick-values 1 (lines:gsub "[^\n]+" #(when (not (. (read-line $) :number))
                                         (quote-words $ [:done :pri :est :ref :project])))))

(fn read-lines [plan] (vim.tbl_map read-line (plan.api.lines)))

;; Reading the tasks -----------------------------------------------------------------------------

;; Reads the tasks: plan.items (all), plan.open (the open ones in plan order), plan.problems (skipped
;; files) and plan.left_out (how many have no line). Returns the lines.
(fn read-tasks [plan]
  (let [(items problems) (tasks.list plan.repo nil math.huge)
        open (vim.tbl_filter #(not (done? $)) items)
        planned? #(or (not plan.milestone) (= (milestone-word plan.milestone) (milestone-of $)))]
    (table.sort open #(let [(a b) (values (rank-of $1) (rank-of $2))]
                        (if (= a b) (< $1.number $2.number) (< a b))))
    (let [planned (vim.tbl_filter planned? open)
          shown (vim.list_slice (vim.tbl_filter #(<= $.number max-id) planned) 1 max-lines)]
      (set plan.items items)
      (set plan.open open)
      (set plan.problems problems)
      (set plan.left_out (- (length planned) (length shown)))
      (vim.tbl_map #(line-of $ items) shown))))

(fn item-of [plan number]
  (: (vim.iter plan.items) :find #(= number $.number)))

;; tasks or lines by their number; new lines have none.
(fn by-number [list]
  (collect [_ entry (ipairs list)] (values entry.number entry)))

(fn accept-lines [plan lines]
  (set plan.said (by-number lines))
  (set plan.revision (plan.api.revision)))

;; A new wei buffer for the tasks; its undo history starts empty.
(fn reset [plan lines]
  (set plan.api (wei.api.create lines {:max-lines max-lines}))
  (plan.api.toggle-meta) ; hide base-36 _id tokens by default; C shows them
  (set plan.mode nil)
  (set plan.prompt nil)
  (set plan.undo_selection {})
  (set plan.stored lines)
  (accept-lines plan (read-lines plan)))

;; Shows tasks that changed elsewhere (their text, fields, a sync) since the plan last read or wrote them.
(fn reload [plan]
  (let [lines (read-tasks plan)]
    (when (not (vim.deep_equal lines plan.stored))
      (reset plan lines)
      true)))

;; Drawing ---------------------------------------------------------------------------------------

(local slots [[:done :Comment] [:dates :Comment] [:pri :DiagnosticWarn] [:est :DiagnosticOk]])
(local part-groups {:tag :Special :context :Special :project :Directory :ref :DiagnosticInfo})

(fn slot-widths [rows]
  (collect [_ [name] (ipairs slots)]
    (values name (accumulate [width 0 _ row (ipairs rows)] (math.max width (length (. row.slots name)))))))

(fn draw-row [row widths show-meta]
  (let [group #(if (not= "" row.slots.done) :Comment $)
        cells [[(.. " " (or row.key " ") " ") :Special] [(if row.selected "● " "  ") :Special]]]
    (each [_ [name colour] (ipairs slots)]
      (let [width (. widths name)
            value (. row.slots name)]
        (when (< 0 width)
          (table.insert cells [(.. value (string.rep " " (- (+ width 1) (length value)))) (group colour)]))))
    (each [_ {: kind : text} (ipairs row.text)]
      (table.insert cells [(.. text " ") (group (. part-groups kind))]))
    (when show-meta
      (each [_ {: text} (ipairs row.meta)] (table.insert cells [(.. text " ") :Comment])))
    cells))

;; What Taskbay knows about a line's task: its number, agent's status, what blocks it, or ready.
(fn state-of [plan item]
  (let [blockers (M.blockers item plan.items)
        [workspace] (core.workspaces_of item)
        status (when workspace (core.status workspace))
        (state group) (if (done? item) (values :closed :Comment)
                          (and status (not= :prepared status)) (values status :DiagnosticInfo)
                          (< 0 (length blockers)) (values (.. "blocked by " (M.numbers blockers))
                                                          :DiagnosticWarn)
                          (values (or status :ready) :DiagnosticOk))]
    [[(.. "  #" item.number " " state) group]]))

(local hint "Plan  ·  O order  V value  B block  M milestone  L launch  Enter open  ? keys")

(fn draw [plan]
  (when (< 0 (length (vim.fn.win_findbuf plan.buf)))
    (let [{: rows :show-meta show-meta} (plan.api.view)
          widths (slot-widths rows)]
      (picker.write_rows plan.buf (vim.tbl_map #(draw-row $ widths show-meta) rows))
      (vim.api.nvim_buf_clear_namespace plan.buf states 0 -1)
      (each [index {: number} (ipairs (read-lines plan))]
        (case (item-of plan number)
          item (vim.api.nvim_buf_set_extmark plan.buf states (- index 1) 0
                                             {:virt_text (state-of plan item)})))
      (each [_ win (ipairs (vim.fn.win_findbuf plan.buf))]
        (case (plan.api.cursor-index)
          index (vim.api.nvim_win_set_cursor win [index 0]))
        (vim.api.nvim_win_call win #(core.winbar plan.buf (.. " " (or plan.prompt hint) " ")))))))

;; Writing the tasks -----------------------------------------------------------------------------

(fn blocker-numbers [plan number]
  (vim.tbl_map #$.number (M.blockers (item-of plan number) plan.items)))

;; Whether the task start waits, through others, for the task number. needs-now: the numbers one waits for.
(fn waits-for? [needs-now start number]
  (let [seen {}]
    (fn visit [at]
      (or (= at number)
          (when (not (. seen at))
            (tset seen at true)
            (: (vim.iter (needs-now at)) :any visit))))
    (visit start)))

;; The first problem that check finds in list.
(fn first-problem [list check]
  (: (: (vim.iter list) :map check) :next))

;; Why the lines cannot be written, or nil. Only what changed is checked.
(fn problem-with [plan lines]
  (let [now (by-number lines)
        needs-now #(. (or (. now $) (. plan.said $) {:needs (blocker-numbers plan $)}) :needs)
        seen {}]
    (fn check [{: number : title : priority : needs : twice}]
      (let [before (. plan.said number)
            name (if number (.. "#" number) "The new line")]
        (if (and number (not before)) (.. name " is not a task in this plan; leave out the _id of a new one")
            (and number (. seen number)) (.. name " is there twice")
            (and before (not= title before.title))
            "Edit a task's title in its text (v in the panel), not in the plan"
            (= "" title) (.. name " needs a title")
            twice (.. name " can have one " twice)
            (and priority (not (. priorities priority))) "Priorities are (A), (B) and (C)"
            (do
              (when number (tset seen number true))
              (first-problem needs
                             #(if (and before (vim.tbl_contains before.needs $)) nil
                                  (not (item-of plan $)) (.. name " refers to task #" $ ", which is missing")
                                  (waits-for? needs-now $ number)
                                  (.. name " and #" $ " would block each other")))))))
    (or (first-problem lines check)
        (first-problem (vim.tbl_keys plan.said)
                       #(when (not (. now $)) (.. "#" $ " has no line left; delete tasks in the panel (X)"))))))

(fn confirm-closing [plan lines]
  (let [closing (icollect [_ {: number : done} (ipairs lines)]
                  (let [before (. plan.said number)]
                    (when (and done before (not before.done)) (item-of plan number))))
        answer (if (= 1 (length closing)) "Close task" "Close tasks")]
    (or (= 0 (length closing))
        (core.confirm answer (.. answer " " (M.numbers closing) "?\n\n"
                                 (table.concat (vim.tbl_map #$.title closing) "\n"))))))

(fn set-plan [item key value]
  (let [meta (tasks.get_meta item)
        values* (plan-of {: meta})]
    (tset values* key value)
    (set meta.plan (when (next values*) values*))
    (tasks.set_meta item meta)))

;; The milestone in use that a line's +word means, else the word itself.
(fn milestone-named [plan word]
  (case (: (vim.iter plan.items) :find #(= word (milestone-of $)))
    item item.meta.milestone
    _ word))

;; The relations change only for the prerequisites added and removed: finished ones and targets Taskbay
;; does not know keep theirs.
(fn write-needs [plan item stored before needs]
  (local dropped (vim.tbl_filter #(not (vim.tbl_contains needs $)) before))
  ;; source's relations of a kind without those to the tasks numbered.
  (fn without [relations source kind numbers]
    (fn gone? [{:kind its-kind : target}]
      (and (= kind its-kind) (vim.tbl_contains numbers (?. (find-target target source plan.items) :number))))
    (vim.tbl_filter #(not (gone? $)) relations))
  (set stored.relations (without stored.relations item :blocked_by dropped))
  (each [_ number (ipairs dropped)]
    (let [other (item-of plan number)
          fields (editor.fields other)
          edited (vim.deepcopy fields)]
      (set edited.relations (without fields.relations other :blocks [item.number]))
      (when (< (length edited.relations) (length fields.relations)) (fields.write edited fields))))
  (let [known (vim.tbl_map #$.number (M.prerequisites item plan.items))]
    (each [_ number (ipairs needs)]
      (when (not (vim.tbl_contains known number))
        (table.insert stored.relations
                      {:kind :blocked_by :target (tasks.label (item-of plan number))})))))

(fn write-task [plan item before line]
  (let [stored (editor.fields item)
        edited (vim.deepcopy stored)]
    (when (not= before.priority line.priority)
      (set edited.labels (vim.tbl_filter #(not (vim.tbl_contains [:P1 :P2 :P3] $)) edited.labels))
      (when line.priority (table.insert edited.labels (. priorities line.priority))))
    (when (not= before.milestone line.milestone)
      (set edited.milestone (and line.milestone (milestone-named plan line.milestone))))
    (when (not= before.done line.done)
      (set edited.state (if line.done :closed :open)))
    (write-needs plan item edited before.needs line.needs)
    (when (not (vim.deep_equal stored edited)) (stored.write edited stored))
    (when (not= before.estimate line.estimate) (set-plan item :estimate line.estimate))))

(fn write-new [plan line]
  (let [item (tasks.create plan.repo (unquote-words line.title))]
    (set item.meta {})
    (set line.number item.number)
    (write-task plan item {:needs []} line)))

;; The shown tasks trade places among all open ones; ranks are written once the order changes, which this
;; returns.
(fn write-order [plan lines]
  (let [shown (by-number lines)
        open (by-number plan.open)
        numbers (icollect [_ {: number} (ipairs lines)] (when (. open number) number))
        order (icollect [_ item (ipairs plan.open)]
                (if (. shown item.number) (. open (table.remove numbers 1)) item))]
    (when (not (vim.deep_equal order plan.open))
      (each [rank item (ipairs order)]
        (when (not= rank (rank-of item)) (set-plan item :rank rank)))
      true)))

(local changed-elsewhere "The tasks were changed elsewhere; here they are now, without your last change")

(fn restore-selection [plan]
  (case (. plan.undo_selection (table.concat (plan.api.lines) "\n"))
    saved (do
            (plan.api.select-none)
            (each [_ i (ipairs saved)] (plan.api.toggle i)))))

;; Writes what the lines say. Returns why it did not, "" when the user said no.
(fn write-lines [plan key]
  (let [lines (read-lines plan)
        ;; U goes back to lines that stood, even if tasks already blocked each other in them.
        refused (or (when (not= :U key) (problem-with plan lines)) (when (not (confirm-closing plan lines)) ""))]
    (if refused (do
                  (if (= :U key) (plan.api.redo) (do (plan.api.undo) (restore-selection plan)))
                  (set plan.revision (plan.api.revision))
                  refused)
        (reload plan) changed-elsewhere
        (let [new (vim.tbl_filter #(not $.number) lines)]
          (each [_ line (ipairs lines)]
            (case (. plan.said line.number)
              before (write-task plan (item-of plan line.number) before line)))
          (each [_ line (ipairs new)] (write-new plan line))
          (set plan.stored (read-tasks plan))
          (when (write-order plan lines) (set plan.stored (read-tasks plan)))
          (if (= 0 (length new)) (accept-lines plan lines)
              (reset plan plan.stored)) ; a new line gets its task's id
          nil))))

;; After a key: write a change to the tasks. wei's message follows a change that stands.
(fn save [plan key ?message]
  (fn say [] (when ?message (core.info ?message)))
  (draw plan)
  (if (= plan.revision (plan.api.revision)) (say)
      (do
        (set plan.busy true)
        (core.task (fn []
                     (let [(ok refused) (pcall write-lines plan key)]
                       (set plan.busy false)
                       ;; Part of it may be written: show what the tasks say now.
                       (when (not ok) (reset plan (read-tasks plan)))
                       (core.changed)
                       (if (not ok) (error refused 0)
                           (= nil refused) (say)
                           (not= "" refused) (core.warn refused))))))))

;; Keys ------------------------------------------------------------------------------------------

(local unused {:T "A line's id is its task's number"
               :W "Taskbay keeps no importance, urgency or complexity"})

(local mode-prompts
       {:value "value: A-C priority, 0-9 estimate, Space clears, Esc cancels"
        :sort "sort: p priority, e estimate, f file order, S next, Esc cancels"})

;; Update the tokens of the targeted lines as one wei undo step, keeping line order.
(fn update-targets [plan f]
  (let [targets (plan.api.target-indexes)
        all (plan.api.lines)
        contiguous (= (- (. targets (length targets)) (. targets 1)) (- (length targets) 1))]
    (if contiguous
        (plan.api.replace-selected
          (icollect [_ i (ipairs targets)]
            (wei.text.stringify-line (f (wei.text.read-line (. all i))))))
        (let [selected (plan.api.selected-indexes)
              targeted (collect [_ i (ipairs targets)] (values i true))
              updated (icollect [i line (ipairs all)]
                        (if (. targeted i)
                            (wei.text.stringify-line (f (wei.text.read-line line)))
                            line))]
          (tset plan.undo_selection (table.concat all "\n") selected)
          (each [i (ipairs all)] (when (not (. targeted i)) (plan.api.toggle i)))
          (plan.api.replace-selected updated)))))

(fn known-milestones [items]
  (let [seen {}]
    (each [_ item (ipairs items)]
      (let [name (. (editor.editable item.meta) :milestone)]
        (when (and name (not= "" name)) (tset seen name true))))
    (doto (vim.tbl_keys seen) (table.sort))))

;; Sorted open milestones matching lead, for :TaskbayPlan command completion.
(fn M.milestones [?lead]
  (let [(ok names) (pcall (fn []
                            (let [root (core.root)
                                  home (or (core.main_checkout (core.common root)) (core.home root))
                                  items (pick-values 1 (tasks.list {:source :local
                                                                    :root home
                                                                    :repo (vim.fs.basename home)}
                                                                   nil math.huge))]
                              (known-milestones (vim.tbl_filter #(not (done? $)) items)))))
        lead (or ?lead "")]
    (if ok (vim.tbl_filter #(vim.startswith $ lead) names) [])))

(fn block-mode [plan key]
  (if (= :ESC key)
      (do
        (set plan.mode nil)
        (set plan.prompt nil)
        (draw plan)
        (core.info :cancelled))
      (not (key:match "^[0-9a-z]$"))
      (do
        (set plan.prompt "blocked by: press a line key or Esc")
        (draw plan))
      (let [index (wei.key.to-index key)
            lines (read-lines plan)
            target (. lines index)
            targets (plan.api.target-indexes)]
        (if (not target)
            (do
              (set plan.prompt (.. "blocked by: no line " key))
              (draw plan))
            (vim.tbl_contains targets index)
            (do
              (set plan.prompt "blocked by: a task cannot block itself")
              (draw plan))
            (let [number target.number
                  already (: (vim.iter targets) :all #(vim.tbl_contains (. lines $ :needs) number))]
              (set plan.mode nil)
              (set plan.prompt nil)
              (update-targets plan
                              (fn [tokens]
                                (let [rest (vim.tbl_filter #(not (and (= :table (type $))
                                                                      (= :ref (. $ 1))
                                                                      (= number (. $ 2))))
                                                           tokens)]
                                  (when (not already) (table.insert rest [:ref number]))
                                  rest)))
              (save plan :B (.. (if already "unblocked from #" "blocked by #") number)))))))

(fn choose-milestone [plan]
  (core.task (fn []
               (let [api plan.api
                     targets (plan.api.target-indexes)
                     lines (read-lines plan)
                     has-milestone (: (vim.iter targets) :any #(not= nil (. lines $ :milestone)))
                     choices (known-milestones plan.items)]
                 (table.insert choices "New milestone...")
                 (when has-milestone (table.insert choices "Clear milestone"))
                 (let [picked (core.choose choices "Milestone")
                       chosen (if (= "New milestone..." picked) (core.input "milestone: ") picked)]
                   (if (not= api plan.api) (core.warn changed-elsewhere)
                       (and chosen (not= "" (vim.trim chosen)))
                       (let [clear (= "Clear milestone" chosen)
                             name (when (not clear) (vim.trim chosen))]
                         (update-targets plan
                                         (fn [tokens]
                                           (let [rest (vim.tbl_filter #(not (and (= :table (type $))
                                                                                 (= :project (. $ 1))))
                                                                      tokens)]
                                             (when name (table.insert rest [:project (milestone-word name)]))
                                             rest)))
                         (save plan :M (if clear "cleared milestone" (.. "milestone " name))))))))))

(fn open-cursor [plan]
  (let [index (plan.api.cursor-index)
        number (?. (read-lines plan) index :number)
        item (and number (item-of plan number))]
    (when item (editor.open (tasks.local_target plan.repo item.number item.task_file)))))

(fn launch-targets [plan]
  (let [ui (require :taskbay.ui)
        lines (read-lines plan)
        targets (plan.api.target-indexes)
        items (icollect [_ index (ipairs targets)]
                (let [number (?. lines index :number)]
                  (and number (item-of plan number))))]
    (if (and (= 1 (length items)) (< 0 (length (core.workspaces_of (. items 1)))))
        (let [[workspace] (core.workspaces_of (. items 1))]
          (if (core.live_job workspace) (core.show workspace) (core.open workspace)))
        (let [blocked []
              ready []]
          (each [_ item (ipairs items)]
            (when (and (not (done? item)) (= 0 (length (core.workspaces_of item))))
              (if (< 0 (length (M.blockers item plan.items)))
                  (table.insert blocked item)
                  (table.insert ready item))))
          (when (< 0 (length blocked))
            (core.warn (.. "Blocked: " (M.numbers blocked))))
          (if (< 0 (length ready))
              (each [_ item (ipairs ready)] (ui.launch plan.repo item))
              (= 0 (length blocked))
              (core.info "No unstarted ready task selected"))))))

;; Adapt wei's ? overview to what Taskbay supports and adds.
(fn help-overlay [overlay]
  (let [lines []]
    (each [_ line (ipairs overlay)]
      (when (not (or (line:match "^  [TW] ") (line:match "^  W  ")))
        (let [text (-> line
                       (: :gsub "A%-F" "A-C")
                       (: :gsub ", i, u, c," ",")
                       (: :gsub ", i importance, u urgency, c complexity," "")
                       (: :gsub "in %$VISUAL or %$EDITOR" "in a buffer (:write applies)")
                       (: :gsub "print selected %(or all%) lines and quit" "yank selected (or all) lines and close")
                       (: :gsub "after S, O, V and W:" "after B, O, S and V:"))]
          (table.insert lines text))
        (when (line:match "^  O       ")
          (table.insert lines "  B       toggle a prerequisite (blocked by): then a line key")
          (table.insert lines "  M       set or clear milestone")
          (table.insert lines "  L       launch the ready selected task(s) (or open started)"))
        (when (line:match "^  Space   ")
          (table.insert lines "  Enter   open the cursor task")
          (table.insert lines "  Esc     cancel mode, or clear selection"))
        (when (line:match "^Second key after ")
          (table.insert lines "  B  a line key: toggle that task as a prerequisite (blocked by)"))))
    lines))

;; Deletes a plan's buffer; its windows stay, with what they showed before.
(fn close [buf]
  (each [_ win (ipairs (vim.fn.win_findbuf buf))]
    (vim.api.nvim_win_call win #(when (not (pcall vim.cmd "buffer #")) (vim.cmd.enew))))
  (vim.api.nvim_buf_delete buf {:force true}))

(fn yank [text]
  (vim.fn.setreg "\"" text)
  (core.info (.. "Yanked " (length (vim.split text "\n")) " lines")))

;; wei's {:edit}: the lines in a window of their own, applied by :write.
(fn edit-lines [plan {: text : lines : done} apply]
  (let [buf (vim.api.nvim_create_buf false true)
        options (. vim.bo buf)
        place #(picker.geometry 100 (math.max 3 (+ 1 (length lines))))]
    (var written nil)
    (set options.bufhidden :wipe)
    (set options.buftype :acwrite)
    (vim.api.nvim_buf_set_name buf (.. "taskbay://plan/edit/" buf))
    (vim.api.nvim_buf_set_lines buf 0 -1 false (vim.split (vim.trim text) "\n"))
    (set options.modified false)
    (set plan.busy true)
    (let [win (picker.float buf place {:title " Edit Tasks " :footer " :write apply  q cancel "})
          leave #(picker.close win)]
      (vim.keymap.set :n :q leave {:buffer buf :nowait true})
      (core.on :BufWriteCmd {:buffer buf}
               (fn []
                 (set written (table.concat (vim.api.nvim_buf_get_lines buf 0 -1 false) "\n"))
                 (set options.modified false)
                 (vim.schedule leave)))
      (core.on :WinClosed {:pattern (tostring win) :once true}
               #(vim.schedule (fn []
                                (set plan.busy false)
                                (apply (if written (done (typed written)) {:message :cancelled}))))))))

(local missing-hints {"no line q" "no line q (Q closes)"
                      "no line j" "no line j (Up/Down moves)"
                      "no line k" "no line k (Up/Down moves)"})

;; Carry out what a wei command returned.
(fn perform [plan key ?effect]
  (let [{: message : mode : prompt : edit : spill : overlay : quit : output} (or ?effect {})
        message (or (. missing-hints message) message)
        again #(perform plan key $)]
    (set plan.mode mode)
    (set plan.prompt (and mode (or (. mode-prompts mode) message)))
    (when spill (core.warn (.. "The plan is full (" max-lines " tasks); " (core.key :new) " writes more")))
    (when output (plan.output output))
    (if quit (close plan.buf)
        prompt (core.task (fn []
                            (let [api plan.api
                                  answer (core.input prompt.label)]
                              (if (= api plan.api)
                                  (again (prompt.submit (if (and answer (= :A key)) (typed answer) answer)))
                                  (core.warn changed-elsewhere)))))
        edit (edit-lines plan edit again)
        overlay (picker.show " Plan Keys " (help-overlay overlay))
        (do
          (when (= :U key) (restore-selection plan))
          (save plan key (when (not mode) message))))))

(fn press [plan key]
  (when (not plan.busy)
    (plan.api.cursor-to (. (vim.api.nvim_win_get_cursor 0) 1))
    (if (= :block plan.mode) (block-mode plan key)
        (and (not plan.mode) (= :B key))
        (do
          (set plan.mode :block)
          (set plan.prompt "blocked by: press target line, Esc cancels")
          (draw plan))
        (and (not plan.mode) (= :M key)) (choose-milestone plan)
        (and (not plan.mode) (= :L key)) (launch-targets plan)
        (and (not plan.mode) (= :CR key)) (open-cursor plan)
        (and (not plan.mode) (= :ESC key) (< 0 (length (plan.api.selected-indexes))))
        (do
          (plan.api.select-none)
          (draw plan))
        (and (. unused key) (not plan.mode)) (core.info (. unused key))
        (perform plan key (wei.commands.dispatch plan.api key plan.mode)))))

(local named-keys {:<Up> :UP :<Down> :DOWN :<Home> :HOME :<End> :END :<S-Up> :S-UP :<S-Down> :S-DOWN
                   :<Space> " " :<Esc> :ESC :<CR> :CR :<C-c> "\3" :? :?})

(fn map-keys [plan]
  (fn map [lhs key]
    (vim.keymap.set :n lhs #(press plan key) {:buffer plan.buf :nowait true}))
  (each [lhs key (pairs named-keys)] (map lhs key))
  (each [key (: :0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ :gmatch ".")] (map key key)))

;; Opening ---------------------------------------------------------------------------------------

(fn create-buffer [plan]
  (let [buf (vim.api.nvim_create_buf false true)
        group (vim.api.nvim_create_augroup :taskbay_plan {:clear true})
        old (core.find_buffer "taskbay://plan")]
    (when (not= -1 old) (close old))
    (set plan.buf buf)
    (vim.api.nvim_buf_set_name buf "taskbay://plan")
    (tset (. vim.bo buf) :filetype :taskbay_plan)
    (tset (. vim.bo buf) :bufhidden :hide)
    (tset (. vim.b buf) :taskbay_main true) ; files open here rather than in a new window
    (map-keys plan)
    (core.code_window)
    (vim.api.nvim_win_set_buf 0 buf)
    (let [options (. vim.wo 0 0)] ; of this buffer only
      (set options.cursorline true)
      (set options.wrap false))
    (draw plan)
    (core.on :BufEnter {: group :buffer buf} #(when (not plan.busy)
                                                    (reload plan)
                                                    (draw plan)))
    (core.on :User {: group :pattern :TaskbayChanged} #(when (not plan.busy) (draw plan)))))

;; milestone: only its tasks. on-output: gets the lines wei's P prints (default: yanked).
(fn M.open [?milestone ?on-output]
  (core.task (fn []
               (let [plan {:repo (core.repository (core.root) :local)
                           :milestone ?milestone
                           :output (or ?on-output yank)}
                     lines (read-tasks plan)]
                 (when plan.problems (core.warn plan.problems))
                 (if (= 0 (length lines))
                     (core.info (if ?milestone (.. "No open tasks in milestone " ?milestone)
                                    (.. "No open tasks to plan; " (core.key :new) " writes one")))
                     (do
                       (reset plan lines)
                       (create-buffer plan)
                       (when (< 0 plan.left_out)
                         (core.warn (.. plan.left_out " more open tasks are not shown; "
                                        ":TaskbayPlan <milestone> plans one milestone")))))))))

M
