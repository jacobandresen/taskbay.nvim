# ⚓ taskbay.nvim

[![tests](https://github.com/jacobandresen/taskbay.nvim/actions/workflows/test.yml/badge.svg)](https://github.com/jacobandresen/taskbay.nvim/actions/workflows/test.yml)

**A harbour for coding agents in Neovim.** Write Markdown tasks, run each agent
in its own Git worktree, and review and merge its changes.

Taskbay is opinionated: it works in exactly one Git repository. Outside Git,
or in a repository nested inside another, it waits: its keys and commands say
what is missing, and it starts as soon as you `:cd` into a repository or
open one of its files.

![taskbay demo: create tasks, run two agents, inspect a diff, and merge a task](demo/taskbay.gif)

Agents are prompted to stay task-scoped, update checklists, run tests, and ask
before committing, merging, pushing, closing issues, installing dependencies or
removing worktrees. **Worktrees are not sandboxes:** agents run with your permissions.

## ⚓ Install

Neovim 0.12+, Git, [snacks.nvim](https://github.com/folke/snacks.nvim), and an agent:
[pi](https://github.com/earendil-works/pi) by default. For
GitHub issues you also need [gh](https://cli.github.com) (optional).

```lua
{ "jacobandresen/taskbay.nvim", version = "*", lazy = false,
  dependencies = { "folke/snacks.nvim" }, opts = {} }
```

## 🗺️ Workflow

| Key                | Action |
| ------------------ | ------ |
| `Space a n`        | Write a Markdown task; `:write` saves it |
| `Space a w`        | Open the task panel (`?` lists its keys) |
| `Enter`            | Launch from `HEAD` in a separate worktree and tab |
| `d` · `c` · `R`    | Inspect diff · continue · restart with current task |
| `m`                | Commit and merge into your checkout (or push and open a PR; confirmed) |
| `Space a x`        | Stop the current tab's task agent and close its tab; `p` in the panel resumes it |
| `Space a p` / `F6` | Start, show or hide the tab's agent (`Space a p` focuses it); outside task tabs it runs in the main checkout |

Up to `max_agents` agents (3) run at once. Extra tasks are prepared; press `p`
in the panel when a slot is free.
`Space a G` turns on GitHub: import picked issues or sync all (`I` / `S`) as local
tasks without duplicates, and publish tasks as issues (`e`).
Finishing merges your branch into the task's worktree first, so conflicts never reach
your checkout. `:checkhealth taskbay` checks the setup.
Everything else is in `:help taskbay`.

## ⚙️ Options

```lua
opts = {
  max_agents = 3,
  agent = "pi",            -- lua/taskbay/agents/<name>.lua
  remote = "github",       -- lua/taskbay/remotes/<name>.lua
  remote_enabled = false,
  finish_mode = "ask",     -- "local", "pr", or "ask"
  finish_check = nil,      -- e.g. "make test": must pass before a task lands
  worktree_setup = nil,    -- e.g. "npm ci": prepares each new worktree
  startup_agent = false,   -- true shows the main tab's agent at startup
  keys = {},               -- e.g. { panel = "<leader>tw" }; hints follow
  pi = { cmd = "pi", args = {}, provider = nil, model = nil, show_on_startup = false },
}
```

## 🚢 Drivers

Agents and issue trackers are driver modules. Copy
[`agents/pi.lua`](lua/taskbay/agents/pi.lua) for a new agent (Claude Code,
Codex, ...) or [`remotes/github.lua`](lua/taskbay/remotes/github.lua) for a new
tracker (GitLab via `glab`, ...). Each file documents its interface;
`tests/remote.lua` provides a tracker example.

## 🧪 Tests

```sh
nvim --headless -u NONE -i NONE -l tests/run.lua       # offline pi/gh stand-ins
nvim --headless -u NONE -i NONE -l tests/coverage.lua  # requires 100% line coverage
```

`python3 demo/record.py && python3 demo/gif.py` re-records the demo.

## License

[MIT](LICENSE).
