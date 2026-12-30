;; GitHub driver for remote issue trackers, through the gh CLI.
;;
;; A driver is a module taskbay.remotes.<name>, written in Fennel or Lua; the name is the target's
;; source. Everything above the driver (import, drafts, Fields, publish, export) uses only this
;; interface and the normalised issue shape, so another tracker (GitLab: glab) is one file.
;;
;;   title, glyph                       display name and Nerd Font icon
;;   repository(root) -> repo           tasks.checkout(root) plus repo ("owner/name") and host
;;   list(repo, query, limit, opts) -> issues
;;                                      opts: state ("all"), assignee ("@me");
;;                                      rows: { number, title, url, state, labels }
;;   get(target) -> issue               one issue, normalised (below)
;;   update(target, title, body, changes)
;;                                      changes: add_labels, remove_labels, add_assignees,
;;                                      remove_assignees (lists), milestone ("" clears), state
;;   create(repo, title, body) -> target
;;
;; Normalised issue: number, title, body, url, state ("open" / "closed"), labels and
;; assignees (lists of names), milestone (name or nil), author, created_at, updated_at,
;; closed_at, comments (count) and raw: the tracker's own data, kept verbatim.
(local M {:title :GitHub :glyph ""})

(local list-fields "number,title,url,labels,state")
;; No projectItems: it needs the read:project scope, which a default gh login lacks, and gh then
;; refuses the whole request.
(local full-fields (.. "assignees,author,body,closed,closedAt,comments,createdAt,id,labels,milestone,"
                       "number,state,stateReason,title,updatedAt,url"))

(fn core [] (require :taskbay.core))
(fn tasks [] (require :taskbay.store))

(fn valid-id? [id] ((. (tasks) :valid_id) id))

;; Runs gh in cwd and returns its output; long gives it more time than a quick query.
(fn gh [args cwd ?stdin long]
  (let [{: run &as core} (core)
        argv (vim.list_extend [:gh] args)]
    (. (run argv cwd false ?stdin (if long core.long)) :stdout)))

;; gh prints JSON null for missing values; decode those as nil, not vim.NIL.
(fn decode [text]
  (let [(ok data) (pcall vim.json.decode text {:luanil {:object true :array true}})]
    (assert (and ok (= :table (type data))) "Unexpected JSON output from gh")
    data))

(fn slug [target] (.. target.host "/" target.repo))

;; Old sidecars may hold JSON null for any value: core.text reads those as missing.
(fn text [value] ((. (core) :text) value))
(fn field [value key] (when (= :table (type value)) (text (. value key))))
(fn names [entries key]
  (icollect [_ entry (ipairs (if (= :table (type entries)) entries []))] (field entry key)))

;; gh reports OPEN, CLOSED and MERGED.
(fn state-of [raw] (: (or (text raw.state) :open) :lower))

(fn M.normalise [raw]
  (assert (and (= :table (type raw)) (or (= nil raw.number) (valid-id? raw.number)))
          "Unexpected issue data from gh")
  {:number raw.number
   ;; Issues written in a browser can have CRLF line endings; tasks use \n.
   :title (if (text raw.title) (pick-values 1 (raw.title:gsub "\r" "")))
   ;; a lone CR too: task files cannot keep it
   :body (pick-values 1 (: (or (text raw.body) "") :gsub "\r\n?" "\n"))
   :url (text raw.url)
   :state (state-of raw)
   :labels (names raw.labels :name)
   :assignees (names raw.assignees :login)
   :milestone (field raw.milestone :title)
   :author (field raw.author :login)
   :created_at (text raw.createdAt)
   :updated_at (text raw.updatedAt)
   :closed_at (text raw.closedAt)
   :comments (if (= :table (type raw.comments)) (length raw.comments))
   : raw})

;; An issue as gh returned it.
(fn read-issue [raw]
  (let [issue (M.normalise raw)]
    (assert issue.title "Unexpected issue data from gh")
    issue))

(fn M.repository [root]
  (let [repo ((. (tasks) :checkout) root)
        info (decode (gh [:repo :view :--json "nameWithOwner,url"] root))
        host (and (text info.url) (info.url:match "^https?://([^/]+)"))]
    (assert (and (text info.nameWithOwner) host) "Unexpected repository details from gh")
    (set repo.repo info.nameWithOwner)
    (set repo.host host)
    repo))

(fn M.list [repo ?query limit ?opts]
  (let [opts (or ?opts {})
        args [:issue :list :--repo (slug repo) :--limit (tostring limit)
              :--json (if opts.full full-fields list-fields)]]
    (when opts.state (vim.list_extend args [:--state opts.state]))
    (when opts.assignee (vim.list_extend args [:--assignee opts.assignee]))
    (when (and ?query (not= "" ?query)) (vim.list_extend args [:--search ?query]))
    ;; A full listing (sync) fetches up to 1000 issues with bodies: it gets the long timeout.
    (vim.tbl_map (fn [raw]
                   (let [issue (read-issue raw)]
                     (assert issue.number "Unexpected issue data from gh")
                     issue))
                 (decode (gh args repo.root nil opts.full)))))

;; Everything gh exposes about the issue; imports keep it verbatim (raw).
(fn M.get [target]
  (read-issue (decode (gh [:issue :view (tostring target.number) :--repo (slug target) :--json full-fields]
                          (or target.path target.root)))))

;; gh splits the values of these flags as CSV.
(fn csv [value]
  (if (value:find "[,\"]") (.. "\"" (value:gsub "\"" "\"\"") "\"") value))

(local list-flags {:add_labels :--add-label
                   :remove_labels :--remove-label
                   :add_assignees :--add-assignee
                   :remove_assignees :--remove-assignee})

(fn M.update [target title body ?changes]
  (let [changes (or ?changes {})
        cwd (or target.path target.root)
        number (tostring target.number)
        args [:issue :edit number :--repo (slug target) :--title title :--body-file "-"]]
    (each [key flag (pairs list-flags)]
      (each [_ value (ipairs (or (. changes key) []))]
        (vim.list_extend args [flag (csv value)])))
    (when changes.milestone
      (vim.list_extend args (if (= "" changes.milestone)
                                [:--remove-milestone]
                                [:--milestone changes.milestone])))
    (gh args cwd body true)
    ;; gh issue edit has no state flag: state changes are gh issue close / reopen.
    (when changes.state
      (gh [:issue (if (= :closed changes.state) :close :reopen) number :--repo (slug target)]
          cwd nil true))
    nil))

(fn M.create [repo title ?body]
  (let [body (or ?body "")
        args [:issue :create :--repo (slug repo) :--title title :--body-file "-"]
        url (vim.trim (gh args repo.root body true))
        number (tonumber (url:match (.. "^https?://" (vim.pesc (slug repo)) "/issues/(%d+)$")))]
    (assert (valid-id? number) (.. "Unexpected issue URL; inspect GitHub before retrying: " url))
    {:source :github
     :host repo.host
     :repo repo.repo
     : number
     : title
     : body
     : url
     :path repo.root}))

(fn check-state [rollup]
  (when (and (= :table (type rollup)) (< 0 (length rollup)))
    (var pending false)
    (var failing false)
    (each [_ item (ipairs rollup)]
      (when (= :table (type item))
        (let [conclusion (: (or (text item.conclusion) "") :upper)
              state (: (or (text item.state) (text item.status) "") :upper)]
          (if (or (= :FAILURE conclusion) (= :ERROR conclusion) (= :TIMED_OUT conclusion)
                  (= :CANCELLED conclusion) (= :FAILURE state) (= :ERROR state))
              (set failing true)
              (or (= :PENDING state) (= :IN_PROGRESS state) (= :QUEUED state)
                  (and (= "" conclusion) (not= :SUCCESS state) (not= :COMPLETED state)))
              (set pending true)))))
    (if failing :failing pending :pending :passing)))

(fn normalise-pr [raw]
  (assert (and (= :table (type raw)) (valid-id? raw.number)) "Unexpected PR data from gh")
  {:number raw.number
   :url (text raw.url)
   :head (text raw.headRefName)
   :state (state-of raw)
   :checks (check-state raw.statusCheckRollup)})

;; gh matches --head by branch name alone, so a fork's PR from a same-named branch is listed too:
;; skip those, or finishing would adopt someone else's PR and push to a branch it does not use.
(fn M.find_pr [repo head]
  (let [listed (decode (gh [:pr :list :--repo (slug repo) :--head head :--state :open :--limit :20
                            :--json "number,url,state,headRefName,isCrossRepository"]
                           repo.root nil true))]
    (accumulate [found nil _ raw (ipairs listed) &until found]
      (when (not= true raw.isCrossRepository) (normalise-pr raw)))))

(fn M.create_pr [repo opts]
  (let [args [:pr :create :--repo (slug repo) :--head opts.head :--base opts.base
              :--title opts.title :--body-file "-"]]
    (when opts.draft (table.insert args :--draft))
    (let [output (gh args repo.root opts.body true)
          url (output:match (.. "https?://" (vim.pesc (slug repo)) "/pull/%d+"))
          number (and url (tonumber (url:match "/pull/(%d+)$")))]
      (assert (valid-id? number) (.. "Unexpected PR URL; inspect GitHub before retrying: " (vim.trim output)))
      {: number : url :head opts.head :state :open})))

(fn M.pr_status [repo number]
  (normalise-pr (decode (gh [:pr :view (tostring number) :--repo (slug repo)
                             :--json "number,url,state,headRefName,statusCheckRollup"]
                            repo.root nil true))))

M
