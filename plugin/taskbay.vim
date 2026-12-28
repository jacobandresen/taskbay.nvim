" Vim script, as it must run when nothing is compiled: require("taskbay") then only says "not found".
" A warning: an error would abort this script, and lazy.nvim would show a stack trace.
if !filereadable(expand('<sfile>:p:h:h') .. '/lua/taskbay/init.lua')
  call v:lua.vim.notify('taskbay.nvim is not compiled: add build = "make" to its plugin spec, or run make in '
        \ .. expand('<sfile>:p:h:h') .. ' (needs fennel), and restart Neovim', 3)
endif
