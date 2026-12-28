;; Returns the open picker or menu (taskbay.picker) as its windows show it, or nil.
(fn chunks [value]
  (if (= :table (type value)) (table.concat (vim.tbl_map #(. $ 1) value)) (or value "")))

(fn lines [win] (vim.api.nvim_buf_get_lines (vim.api.nvim_win_get_buf win) 0 -1 false))

(fn find-window [wanted?]
  (accumulate [found nil _ win (ipairs (vim.api.nvim_list_wins)) &until found]
    (when (wanted? win) win)))

(fn list? [win]
  (let [{: filetype} (. vim.bo (vim.api.nvim_win_get_buf win))]
    (or (= :taskbay_picker filetype) (= :taskbay_menu filetype))))

(fn preview? [win] (= " Preview " (chunks (. (vim.api.nvim_win_get_config win) :title))))

(fn describe [win]
  (let [{: title : footer} (vim.api.nvim_win_get_config win)
        preview (find-window preview?)
        picker {: win
                : preview
                :title (chunks title)
                :footer (chunks footer)
                :hints (if preview (chunks (. (vim.api.nvim_win_get_config preview) :footer)) "")
                :lines (lines win)
                :shown (if preview (table.concat (lines preview) "\n") "")}]
    ;; The last line with this text: a menu's choices come after its details.
    (fn picker.row [text]
      (accumulate [row nil index line (ipairs picker.lines)]
        (if (line:find text 1 true) index row)))
    (fn picker.current []
      (. picker.lines (. (vim.api.nvim_win_get_cursor win) 1)))
    (fn picker.go [text]
      (vim.api.nvim_win_set_cursor win [(assert (picker.row text) (.. "No row " text)) 0])
      (vim.api.nvim_exec_autocmds :CursorMoved {:buffer (vim.api.nvim_win_get_buf win)}))
    (fn picker.press [key]
      (vim.api.nvim_set_current_win win)
      ((. (vim.fn.maparg key :n false true) :callback))
      nil)
    picker))

(fn []
  (case (find-window list?)
    win (describe win)))
