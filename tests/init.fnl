;; The configuration of the end-to-end tests' editor.
(local root (vim.fn.fnamemodify (: (. (debug.getinfo 1 :S) :source) :sub 2) ":h:h"))

;; Taskbay, nothing else.
(fn minimal []
  (set vim.g.mapleader " ")
  (vim.opt.rtp:prepend root)
  ;; One short line, redrawn: a longer message would stop the typed keys at a hit-enter prompt.
  (set vim.notify
       (fn [message]
         (let [line (. (vim.split message "\n") 1)]
           (vim.cmd.redraw)
           (vim.api.nvim_echo [[(vim.fn.strcharpart line 0 (- vim.o.columns 30))]] false {}))))
  ((. (require :taskbay) :setup) {:startup_agent (= :1 vim.env.TASKBAY_STARTUP_AGENT)
                                  :pi {:show_on_startup true}}))

;; The config of the dotfiles that carry the plugin, without its installers.
(fn dotfiles []
  (vim.opt.rtp:prepend (vim.fn.fnamemodify root ":h:h"))
  (require :config.lazy)
  (let [config (require :lazy.core.config)
        plugin (require :lazy.core.plugin)]
    (each [_ name (ipairs [:mason.nvim :mason-lspconfig.nvim :nvim-treesitter])]
      (case (. config.plugins name)
        spec (tset (plugin.values spec :opts false) :ensure_installed {})))))

(if (= :dotfiles vim.env.TASKBAY_E2E_CONFIG) (dotfiles) (minimal))
