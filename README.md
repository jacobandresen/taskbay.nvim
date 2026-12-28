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

Neovim 0.12+, Git 2.29+, make, [Fennel](https://fennel-lang.org/setup) 1.6.1 (`fennel` on your `PATH`),
and an agent:
[pi](https://github.com/earendil-works/pi) by default. For
GitHub issues you also need [gh](https://cli.github.com) (optional).
Installing compiles the plugin with `make`, which fetches [wei](https://github.com/aklt/wei) once.
Without `build = "make"`, or when that failed, Taskbay compiles itself at the next start.

```lua
{ "jacobandresen/taskbay.nvim", version = "*", lazy = false,
  build = "make", opts = {} }
```

## 🗺️ Workflow

| Key                | Action |
| ------------------ | ------ |
| `Space a n`        | Write a Markdown task; `:write` saves it |
| `Space a w`        | Open the task panel (`?` lists its keys) |
| `P` in the panel   | Plan: order, estimate, prioritise and link the open tasks |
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

![planning demo: prioritise, estimate, sort and link tasks, then finish one to make the next ready](demo/plan.gif)

`:TaskbayPlan [milestone]` (or `P` in the panel) shows the open tasks as
[wei](https://github.com/aklt/wei) lines and writes every change to the tasks. wei's keys work as in wei:

```text
 0 (A) (3) Foundation task +v0.3 _1            ready
 1 (B) (5) Storage task +v0.3 #1 _2            blocked by #1
```

`O` or `Shift+Up`/`Shift+Down` order, `V` sets priority (`A`-`C`) or estimate (`0`-`9`), `E` edits
milestone (`+v0.3`) and prerequisites (`#1`), `D` closes (confirmed), `A` adds, `U` undoes, `?` lists
the rest. `#1` and `_1` are task numbers in base 36, as in wei: task 10 is `_a`. A change that would
make tasks block each other, or that is based on outdated tasks, is refused with the reason. The panel
marks tasks with prerequisites `blocked` or `ready`; a blocked one does not start. An agent is told which
tasks its own builds on and whether they are finished.
Everything else is in `:help taskbay`.

## ⚙️ Options

```lua
opts = {
  max_agents = 3,
  agent = "pi",            -- the module taskbay.agents.<name>
  remote = "github",       -- the module taskbay.remotes.<name>
  remote_enabled = false,
  finish_mode = "ask",     -- "local", "pr", or "ask"
  finish_check = nil,      -- e.g. "make test": must pass before a task lands
  worktree_setup = nil,    -- e.g. "npm ci": prepares each new worktree
  startup_agent = false,   -- true shows the main tab's agent at startup
  state_dir = nil,         -- saved sessions; default: stdpath("state") .. "/taskbay"
  keys = {},               -- e.g. { panel = "<leader>tw" }; hints follow
  pi = { cmd = "pi", args = {}, provider = nil, model = nil, show_on_startup = false },
}
```

## 🚢 Drivers

Agents and issue trackers are driver modules. Copy
[`agents/pi.fnl`](fnl/taskbay/agents/pi.fnl) for a new agent (Claude Code,
Codex, ...) or [`remotes/github.fnl`](fnl/taskbay/remotes/github.fnl) for a new
tracker (GitLab via `glab`, ...). Each file documents its interface;
`tests/remote.fnl` provides a tracker example. A driver can be written in Fennel or Lua.

## 🔧 Development

Taskbay and its tests are written in [Fennel](https://fennel-lang.org). Edit `fnl/`, never
`lua/`: that is the compiled plugin, which Git ignores. Its line numbers match the Fennel source.
Building needs Fennel 1.6.1:

```sh
make                  # compile the plugin
make test             # the offline suite, with stand-ins for pi and gh
make test T=core      # one test file
make coverage         # requires 100% line coverage
```

For a compiler that is not on your `PATH`, add `FENNEL="luajit path/to/fennel"`.
`make build && python3 demo/record.py` re-records the first demo, `python3 demo/record.py plan` the
planning one.
[AGENTS.md](AGENTS.md) has the conventions for coding agents and contributors.

## License

Copyright (C) 2026 Jacob Andresen. [GPL-2.0-only](LICENSE); releases up to 0.5.0 are MIT.
