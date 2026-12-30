# AGENTS.md

taskbay.nvim: Markdown tasks, each run by a coding agent in its own Git worktree, reviewed and
merged from Neovim. Users read README.md and `:help taskbay`; this file is for working on the code.

## Build and test

Sources are Fennel 1.6.1. `make` needs `fennel` on the PATH (or `FENNEL="luajit path/to/fennel"`)
and fetches wei to `.build/` once.

- `make`: compile. There is no hand-written Lua here, so never edit or add any: the plugin
  compiles to `lua/`, which Neovim loads, the tests to `.build/`. Git ignores both; never commit Lua.
  `plugin/taskbay.vim` runs it at startup when the sources are newer than `lua/.compiled`.
- `make test T="core regressions/task-click"`: the tests named; without `T`, all of them.
- `make coverage`: must stay at 100% of lines.

CI runs both on Neovim 0.12, stable and nightly.

## Where things are

| File (`fnl/taskbay/`) | Holds |
| --- | --- |
| `init` | `setup()` and the public functions |
| `core` | settings, Git/shell runners, locks, saved state, tabs and window guards |
| `agent` | agent runs, status snapshots, prompts, start/stop/restart/continue/quit |
| `worktree` | Git worktrees, branches, diffs, renames, refreshes and deletion |
| `finish` | conflict resolution, `finish_check`, local merges, PRs and `sync_prs` |
| `store` | tasks: `.tasks/NNN-title.md` with an optional `NNN.json` beside it |
| `ui` | panel, tabline, keys and commands |
| `editor` | the task text and fields buffers |
| `terminal` | the agent window and sending code to it |
| `live` | `:TaskbayLive`: live edit following, diff flash, LSP/Treesitter/compile guard, F7 pause/resume |
| `review` | the diff picker |
| `picker` | floating windows: the list with a preview, and the menu for questions |
| `plan` | `:TaskbayPlan`: wei lines to and from the tasks, blocked and ready; loads wei's modules |
| `remote` | importing, syncing and exporting issues |
| `agents/<name>`, `remotes/<name>` | drivers; the header of `pi` and `github` is the interface |

Agent- or tracker-specific code belongs in a driver, nowhere else.

## Rules

- Keep it concise: no speculative options or wrappers, no comment that repeats the code. Comments say why.
- Anything that waits (Git, prompts) runs in `core.task`; use `core.run`, not `vim.system():wait()`.
  State can change across a wait: check it again afterwards. Another editor may work on the same tasks:
  what it must not do at the same time runs in `core.claimed`.
- Create autocommands with `core.on`. A callback that returns true would delete its autocommand.
- Call exported functions through their module (`M.x`, `core.x`): tests replace them there.
- Exported names and table fields are snake_case, locals kebab-case; `?x` may be nil.
- Saved files (`workspace.json`, `.tasks/`) from older versions must keep loading.
- Standing rule (TDD): write the test first, run it to see it fail (Red), then implement the feature to make it pass (Green).
- Every fixed bug gets a `T.issue` (its number, or a name when it has none; a clean editor and its cases) in the file of
  `tests/regressions/` on its subject; most bugs need no new file.
- Helpers that two tests need go in `tests/lib.fnl`; `tests/harness.fnl` adds the child editor.
- Tests wait for a condition rather than a fixed time.
- Code for the child editor is a function given to `H.lua` or `H.wait_for`. It is sent as bytecode,
  so it cannot use outer locals: pass arguments.
- User-visible changes go in CHANGELOG.md, and in README.md and doc/taskbay.txt when they document it.

## Boundary with wei

[wei](https://github.com/aklt/wei) owns its line format, selection, ordering and planning keys.
Taskbay owns tasks, worktrees, agents and trackers. Do not copy or reimplement wei here:

- The Makefile pins a commit of wei and compiles its modules without a terminal. `plan.fnl` is the
  only file that loads them.
- `plan.fnl` uses `create` (line state), `dispatch` (key to effect) and `text` (tokens), and carries out
  the effects. It decides only what a line means for a task.
- After changing `WEI_COMMIT`, run `make test T=plan`.

Both are GPL-2.0-only.
