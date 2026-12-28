" Compiles the plugin when that was not done since its last update: without build = "make" in the
" plugin spec it would not load, or run the old code. Vim script, as it runs when nothing is compiled.
let s:root = expand('<sfile>:p:h:h')
let s:sources = [s:root .. '/Makefile'] + globpath(s:root .. '/fnl', '**/*.fnl', 0, 1)
if max(map(s:sources, 'getftime(v:val)')) <= getftime(s:root .. '/lua/.compiled')
  finish
endif

let s:output = []
let s:Collect = {_, lines, __ -> extend(s:output, lines)}
let s:code = -1
echo 'Compiling taskbay.nvim...'
redraw
if executable('make')
  let s:job = jobstart(['make', '-C', s:root], {'on_stderr': s:Collect})
  let s:code = jobwait([s:job], 60000)[0] " fetching wei can hang
  call jobstop(s:job)
else
  let s:output = ['make is not installed']
endif
if s:code == 0
  call v:lua.vim.loader.reset() " it remembers that there was no lua/
  call v:lua.vim.notify('Compiled taskbay.nvim. If it did not load, restart Neovim', 2)
else
  " A warning: an error would abort this script, and lazy.nvim would show a stack trace.
  call v:lua.vim.notify("Cannot compile taskbay.nvim; run make in " .. s:root .. "\n"
        \ .. trim(join(s:output, "\n")), 3)
endif
