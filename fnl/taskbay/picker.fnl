;; Taskbay's floating windows: a list of items with a preview beside it, and a menu for questions.
(local M {})
(local core (require :taskbay.core))
(local accents (vim.api.nvim_create_namespace :taskbay_picker))

;; A centered place in the editor, at most this large.
(fn M.geometry [max-width desired-height]
  (let [width (math.max 1 (math.min max-width (- vim.o.columns 6)))
        height (math.max 1 (math.min desired-height (- vim.o.lines 6)))]
    {:relative :editor
     : width
     : height
     :row (math.max 0 (- (math.floor (/ (- vim.o.lines height) 2)) 1))
     :col (math.max 0 (math.floor (/ (- vim.o.columns width) 2)))}))

;; A floating window for buf where place() says, asked again on VimResized.
(fn M.float [buf place extra ?redraw ?unfocused]
  (let [look {:style :minimal :border :rounded}
        centered (if extra.title {:title_pos :center :footer_pos :center} {})
        config (vim.tbl_extend :force look centered extra (place))
        win (vim.api.nvim_open_win buf (not ?unfocused) config)
        on-resize #(when (vim.api.nvim_win_is_valid win)
                     (vim.api.nvim_win_set_config win (place))
                     (when ?redraw (?redraw)))
        resize (core.on :VimResized {} on-resize)]
    (core.on :WinClosed {:pattern (tostring win) :once true} #(vim.api.nvim_del_autocmd resize))
    win))

(fn scratch []
  (let [buf (vim.api.nvim_create_buf false true)]
    (tset (. vim.bo buf) :bufhidden :wipe)
    buf))

(fn write [buf lines]
  (tset (. vim.bo buf) :modifiable true)
  (vim.api.nvim_buf_set_lines buf 0 -1 false lines)
  (tset (. vim.bo buf) :modifiable false))

(fn close [win]
  (when (vim.api.nvim_win_is_valid win) (vim.api.nvim_win_close win true)))

(set M.close close)

;; rows: lists of [text ?highlight].
(fn M.write_rows [buf rows]
  (vim.api.nvim_buf_clear_namespace buf accents 0 -1)
  (write buf (vim.tbl_map (fn [row] (table.concat (vim.tbl_map #(. $ 1) row))) rows))
  (each [index row (ipairs rows)]
    (accumulate [col 0 _ [text ?group] (ipairs row)]
      (let [end (+ col (length text))]
        (when ?group
          (vim.api.nvim_buf_set_extmark buf accents (- index 1) col {:end_col end :hl_group ?group}))
        end))))

;; text cut at its end to fit width.
(fn M.clip [text width]
  (if (<= (vim.fn.strdisplaywidth text) width) text
      (.. (pick-values 1 (: (vim.fn.printf "%.*S" (- width 1) text) :gsub "%s+$" "")) "…")))

;; The list takes the left 40% of the editor, the preview the rest.
(fn pane [side title footer]
  (let [place (M.geometry vim.o.columns vim.o.lines)
        both (- place.width 2) ; the border between them
        list (math.max 1 (math.floor (* both 0.4)))]
    (if (= :list side)
        (set place.width list)
        (do
          (set place.width (math.max 1 (- both list)))
          (set place.col (+ place.col list 2))))
    ;; Neovim cuts a long title at its start, where these say the most.
    (vim.tbl_extend :error place {:title (M.clip title place.width)
                                  :title_pos :center
                                  :footer (M.clip footer place.width)
                                  :footer_pos :center})))

;; Choose from opts.items:
;;   title, footer, hints          hints: more keys, below the preview
;;   format(item) -> row            a list of [text ?highlight]
;;   preview(item, show, current?)  show(lines, ?syntax) does nothing once another item is current
;;   confirm(items, close)          Enter: the items marked with Tab (opts.multi), else the current one
;;   keys                           {key handler}: closes the picker and calls handler(item)
;; The list is a plain buffer, so / searches it.
(fn M.open [opts]
  (let [{: items} opts
        list (scratch)
        preview (scratch)
        win (M.float list #(pane :list opts.title opts.footer) {})
        side (M.float preview #(pane :preview " Preview " opts.hints) {} nil true)
        marked {}
        current #(. items (. (vim.api.nvim_win_get_cursor win) 1))
        map #(vim.keymap.set :n $1 $2 {:buffer list :nowait true})]
    (var shown nil)
    (fn draw []
      (M.write_rows list (vim.tbl_map #(vim.list_extend [[(if (. marked $) "● " "  ") :Special]]
                                                      (opts.format $))
                                    items)))
    (fn on-move []
      (let [item (current)
            current? #(and (vim.api.nvim_win_is_valid win) (= item (current)))]
        (when (and item (not= item shown))
          (set shown item)
          (opts.preview item
                        (fn [lines ?syntax]
                          (when (current?)
                            (write preview lines)
                            (tset (. vim.bo preview) :syntax (or ?syntax ""))
                            (vim.api.nvim_win_set_cursor side [1 0])))
                        current?))))
    (fn mark []
      (let [item (current)]
        (when item
          (tset marked item (not (. marked item)))
          (draw)
          (vim.cmd "normal! j"))))
    (fn accept []
      (let [chosen (vim.tbl_filter #(. marked $) items)
            chosen (if (< 0 (length chosen)) chosen [(current)])]
        (when (< 0 (length chosen)) (opts.confirm chosen #(close win)))))
    (vim.cmd.stopinsert)
    (tset (. vim.bo list) :filetype :taskbay_picker)
    (tset (. vim.wo win) :cursorline true)
    (tset (. vim.wo win) :wrap false)
    (draw)
    (core.on :WinClosed {:pattern (tostring win) :once true} #(close side))
    (core.on :WinClosed {:pattern (tostring side) :once true} #(close win))
    (core.on :CursorMoved {:buffer list} on-move)
    (map :<CR> accept)
    (map :<2-LeftMouse> accept)
    (map :q #(close win))
    (map :<Esc> #(close win))
    (when opts.multi (map :<Tab> mark))
    (each [_ key (ipairs [:<C-d> :<C-u>])]
      (map key #(vim.api.nvim_win_call side #(vim.cmd (.. "normal! " (vim.keycode key))))))
    (each [key handler (pairs opts.keys)]
      (map key #(let [item (current)]
                  (close win)
                  (handler item))))
    (on-move)))

;; Lines to read, closed with q, ? or Escape.
(fn M.show [title lines]
  (let [buf (scratch)
        back (vim.api.nvim_get_current_win)
        widest (accumulate [widest 72 _ line (ipairs lines)]
                 (math.max widest (vim.fn.strdisplaywidth line)))]
    (write buf lines)
    (tset (. vim.bo buf) :filetype :markdown)
    (let [win (M.float buf #(M.geometry widest (length lines)) {: title :footer " q / ? close "})
          leave (fn []
                  (close win)
                  (when (vim.api.nvim_win_is_valid back) (vim.api.nvim_set_current_win back)))]
      (tset (. vim.wo win) :wrap true)
      (tset (. vim.wo win) :linebreak true)
      (each [_ key (ipairs [:q :<Esc> "?"])]
        (vim.keymap.set :n key leave {:buffer buf :nowait true})))))

;; Ask for one of choices below the details; done gets it, or nil when the menu is closed.
(fn M.select [title details choices done]
  (let [buf (scratch)
        numbered (<= (length choices) 9)
        shown (if numbered (icollect [i c (ipairs choices)] (: "%d. %s" :format i c)) choices)
        lines (vim.list_extend (if (< 0 (length details)) (vim.list_extend [""] details) []) [""])
        above (length lines)
        lines (vim.list_extend lines shown)
        widest (accumulate [widest (math.max 28 (+ 4 (vim.fn.strdisplaywidth title))) ; the footer fits
                             _ line (ipairs lines)]
                 (math.max widest (+ 2 (vim.fn.strdisplaywidth line))))
        {: width} (M.geometry (math.min widest 100) 1)
        height (accumulate [height 1 _ line (ipairs lines)]
                 (+ height (math.max 1 (math.ceil (/ (vim.fn.strdisplaywidth line) width)))))
        footer (if numbered
                   (: " 1-%d / Enter choose  q cancel " :format (length choices))
                   " Enter choose  q cancel ")
        win (M.float buf #(M.geometry width height)
                     {:title (.. " " title " ") : footer})
        row #(. (vim.api.nvim_win_get_cursor win) 1)
        map #(vim.keymap.set :n $1 $2 {:buffer buf :nowait true})]
    (var answer nil)
    (vim.cmd.stopinsert) ; a question can come up while the user types elsewhere
    (write buf lines)
    (tset (. vim.bo buf) :filetype :taskbay_menu)
    (tset (. vim.wo win) :cursorline true)
    (tset (. vim.wo win) :wrap true)
    (tset (. vim.wo win) :linebreak true)
    (vim.api.nvim_win_set_cursor win [(+ above 1) 0])
    ;; The cursor stays on the choices.
    (core.on :CursorMoved {:buffer buf}
             #(when (<= (row) above) (vim.api.nvim_win_set_cursor win [(+ above 1) 0])))
    (core.on :WinClosed {:pattern (tostring win) :once true} #(done answer))
    (map :<CR> (fn []
                 (set answer (. choices (- (row) above)))
                 (close win)))
    (for [i 1 (math.min 9 (length choices))]
      (map (tostring i) (fn []
                          (set answer (. choices i))
                          (close win))))
    (map :n #(close win))
    (map :q #(close win))
    (map :<Esc> #(close win))))

M
