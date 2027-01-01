# Changelog

All notable changes to taskbay.nvim. Versions follow [Semantic Versioning](https://semver.org).

## [Unreleased]

## [0.10.0] - 2027-01-01

### Added

- `:TaskbayStart`, `:TaskbayFinish`, `:TaskbayContinue`, and `:TaskbayWaiting` commands act directly without opening the panel; in the task panel, `L` toggles `:TaskbayLive` inline (with a `● live` badge on active rows) and double-click (`<2-LeftMouse>`) opens or starts a task (and opens files in the diff/import pickers).
- Bundled general-purpose language and workflow `pi` skills in `agents/pi/skills/` (`c-lang`, `c-sdl2`, `dotnet-csharp`, `lean-coding`, `rust-cargo`, `task-decompose`, `ts-webapp`, `verify-and-fix`, alongside `taskbay-live`), loaded contextually per task via `--skill` and `--append-system-prompt` so smaller local models receive only the active task's skills directly in the system prompt.
- `pi` extension safety & ergonomics guards in `agents/pi/extension.ts`: block `write`/`edit` paths escaping the task worktree (while normalizing typo'd same-prefix sibling worktree paths in place), block whole-filesystem `find /...` bash scans, and normalize inline `target:\tcmd` Makefile writes onto TAB-indented recipe lines.
- Unified all 19 from-scratch (zero-starter-code) on-demand Ollama examples into a single 3-file harness (`tests/live_ollama/{examples,driver,run}.fnl`) behind one `make test-live` target (`T="--list | live | cube | <name>..."`), including 4 new examples (`c_ringbuf`, `rust_kv`, `dotnet_inventory`, `ts_parser`) and converting the 4 `:TaskbayLive` workflow examples to start from empty repositories.

### Changed

- UX polish: confirmation menus prefix choices with `1.`–`9.` matching their number shortcuts and wrap long detail lines cleanly; diff picker adds `t` to run `finish_check` directly; tabline and statusline show `paused` consistently while a task is paused; `?` help lists the `live` and `pause` keys; the panel header surfaces errored task counts (`1 error (w)`) and `w` jumps to errored tasks after waiting/paused ones; `:TaskbayDiagnostics` falls back to worktree-wide LSP `ERROR` diagnostics when the current buffer and quickfix list are empty; `:checkhealth taskbay` reports `live.check_cmd` when configured.
- `:TaskbayLive` check commands now combine both `stdout` and `stderr` (preserving `tsc` and `dotnet build` diagnostics under `make`), unset `MAKELEVEL` and strip blank lines from the 15-line diagnostic cap, wait up to 15 s (`check_wait_ms`) for compiled toolchains, and jump to `(line,col):` compiler diagnostics in addition to `:line:`.
- `:TaskbayLive` companion test discovery now covers C headers (`include/*.h` -> `tests/test_*.c`), bidirectional Rust `src/lib.rs` <-> `tests/*.rs`, C# `Tests/` directories (ignoring `obj/`/`bin/`/`target/`/`dist/`), and TypeScript `__tests__/` / `tests/*.test.ts`.
- `:TaskbayLive` errors are returned directly to the agent tool loop without aborting the turn, and pending idle notifications cancel automatically when superseded by a newer edit; starting or restarting an agent resets the per-run edit sequence and clears stale `live-check.json`.

## [0.9.2] - 2026-12-30

### Added

- Bundled `taskbay-live` pi skill (`agents/pi/skills/taskbay-live/SKILL.md`), automatically loaded via `--skill` in the `pi` driver.
- `:TaskbayLive` winbar now displays live `✓` / `✗` check badges next to `● Live`.
- On-demand Fennel Ollama suites for greenfield code generation: `make test-live-cube` (C + SDL2 spinning 3D cube with headless PPM visual & motion verification) and `make test-live-projects` (10 from-scratch multi-platform projects with `T=--list`, `KEEP_TMP=1`, `KEEP_ON_FAIL=1`, live progress, and fast-fail on idle agents; never runs in CI).

### Changed

- `:TaskbayLive` now falls back to `finish_check` when `live.check_cmd` is unset, runs check commands under `LC_ALL=C` for English compiler diagnostics, and allows one extra retry before auto-pausing on the 3rd consecutive identical error.
- Removed direct `dotfiles` paths from `tests/live_ollama/` (now reads `$PI_CODING_AGENT_DIR` / `~/.pi/agent` with a self-contained fallback).

## [0.9.1] - 2026-12-30

### Changed

- `:TaskbayLive` (and opening a task tab with `live.enabled = true`) now automatically discovers and opens a source file + companion test file pair when the code window is blank or showing a `.tasks/` file, while leaving non-code files and repositories without companion tests untouched.

## [0.9.0] - 2026-12-30

### Added

- `:TaskbayLive` (`Space a l`) and `:TaskbayPause` (`F7`, plus clickable `● Live` / `[⏸ Pause]` winbar buttons in the agent terminal): keep the edited implementation file, its companion test file (including `test_*`, `*_test.*`, `*.test.*`, `*.spec.*`, and PascalCase `*Tests.*` / `*Test.*`, opened immediately when toggling Live on), and the pi agent terminal all visible in a 3-pane split view with a brief diff flash, normalize absolute agent paths to worktree-relative paths, announce `atomic_edit` feature labels, pace edits steadily (`live.delay_ms = 2000`), wait synchronously for `live.check_cmd` compile checks (`check_wait_ms`), check Neovim LSP ERROR diagnostics (with Treesitter fallback) preserving multi-line compiler output, jump the code window to the first error line and auto-feed errors back to the agent immediately (pausing on repeated identical errors, and confirming when errors are fixed), register a sequential `atomic_edit` tool in the pi driver so multi-file feature changes save together without mid-edit compile errors, focus the implementation window with `checktime` on `F7` pause for manual edits (guarding against resuming with unsaved buffer changes), and surface `paused` status in the panel header, `w` jump, `p` resume action, and tabline.
- Opening the task list (`:Taskbay` / `Space a w`) in a folder without a Git repository now offers to initialize a local Git repository with an initial commit and open the task panel.
- `:checkhealth taskbay` now checks whether `gh` is available even when `remote_enabled` is off, warning if it is missing.
- On-demand Fennel `:TaskbayLive` + local Ollama test suite (`make test-live-ollama`, excluded from `make test`, `make coverage`, and GitHub Actions CI) with minimal `Makefile`-driven compile+link examples in C + SDL2, .NET (C#), TypeScript (web app), and Rust.

## [0.8.0] - 2026-12-30

### Added

- `:TaskbayDiff` and `Space a d` (`keys.diff`) open the diff picker directly from any task tab or the main checkout; inside a task's diff picker, `s` pastes a review note on the selected file into the agent and `m` finishes the task.
- `:TaskbayCheck` and `t` in the panel run `finish_check` on demand without finishing, with the same "Ask the agent to fix it" option on failure.
- `:TaskbayDiagnostics` and `Space a D` (`keys.diagnostics`) send the current buffer's LSP diagnostics (or quickfix errors) to the live agent.
- Finishing a task with uncommitted changes offers `Edit commit message` before committing and merging or pushing; finishing via PR offers opening a draft PR (`--draft`), and `sync_prs` tracks PR CI check status (`✓` passing, `✗` failing, `…` pending) in the panel.
- `.tasks/template.md`, when present in a repository, is used as the initial body for new tasks (`:TaskbayNew` and `Space a n`).
- In the task panel: `Tab` marks rows for batch `p`/`x`/`c`/`X` (with a dynamic marked footer; `Esc` clears marks), `H` hides or shows finished tasks, `K` (and `:TaskbayStopAll`) stops all running agents without quitting Neovim, `/` filters rows by number, title, status, priority or milestone (`Esc` clears the filter and restores the cursor), `w` jumps to a waiting agent (hinted inline as `(w)`), `o` opens the linked PR or issue URL in the browser, `C` prunes all finished tasks after confirmation, and narrow terminals drop milestones before squeezing titles.
- UX polish: confirmation menus accept `1`–`9` to choose and `n` to cancel; both pickers advertise `/ search` (and the diff picker names the alternate scope); `:TaskbayPlan` gives gentle hints when `q`/`j`/`k` miss a line; unstarted task buffers show a start hint instead of `revise`; choosing `Resolve them myself` on merge conflicts populates quickfix and opens the first conflicting file; `finishing`/`deleting` busy states surface live; and the tabline highlights errored task tabs (`TaskbayTabError`, linked to `DiagnosticError`).
- `:checkhealth taskbay` also checks `fennel`, compiled `lua/` freshness against `fnl/`, current repository scope, configured `finish_check`/`worktree_setup`, and saved tasks with missing worktrees.
- Launching a task whose single unfinished blocker is `in review` offers to stack on that blocker's branch instead of `HEAD`; finishing a task reports any dependent tasks that just became ready.
- In `:TaskbayPlan`: `L` launches the ready selected task(s) (or opens an already-started one).

### Changed

- `:TaskbayPlan`: `B` toggles a prerequisite by its line key (no raw edit or base-36 ids needed), `M` sets or clears the milestone from a menu, `Enter` opens the cursor task, `Esc` clears selection outside a mode, `:TaskbayPlan` completes open milestones, base-36 `_id` tokens start hidden (`C` toggles them) while every line shows its `#N` task number, and `?` and mode hints match what Taskbay supports.
- The task panel orders pending tasks by their plan rank and shows priority (`P1`–`P3`) and milestone (`+name`) on rows.
- The tabline highlights non-current task tabs whose agent is `waiting` (`TaskbayTabWaiting`, linked to `DiagnosticWarn`).
- `:TaskbaySync` tab-completes `all`, `open` and `closed`.

## [0.7.0] - 2026-12-29

### Changed

- Opening the panel no longer freezes Neovim when there are many tasks: with 150 worktrees, 0.02 s instead of 2.7 s. It counts changed files with at most eight Git processes at once and redraws once for all.
- A task lands only as `finish_check` saw it: when the check changed the task's files (a formatter, say), finishing stops so that you can review them. Before, the task finished without those changes.

### Fixed

- A `finish_check` or a Git command killed by a signal (out of memory, say) counted as successful: a task could land unchecked, or show as finished while its work was not committed.
- A process that a Git hook leaves in the background no longer keeps the task busy until it ends.
- A command that takes too long ends together with the processes it started.
- Sending a file that contains code blocks keeps it inside its own.
- Enter after a pasted prompt is not sent when the agent asks a question in the meantime.
- Tasks have one owner also on filesystems without hard links. Before, they could not be started there.
- Task files with Windows line endings are read. Before, they were skipped as malformed.
- Fields with unsaved edits open again also when fewer than three lines are left.
- A Git command that explains its failure on standard output is quoted; the message ended at the exit code before.
- Notifications wrap long words of double-width characters (a Japanese title, say) to the screen; they were up to twice too wide.
- A `worktree_setup` configured after a task was prepared runs before its first agent starts. Before, it was skipped.
- What another editor recorded about a task's pull request is no longer overwritten with older data.

## [0.6.1] - 2026-12-28

### Changed

- An update that was not compiled no longer keeps Taskbay from loading, or running its old code: it compiles itself at the next start, or says why it cannot. `build = "make"` still does that while updating instead.

## [0.6.0] - 2026-12-28

### Added

- `:TaskbayPlan [milestone]`, `P` in the panel and `require("taskbay").plan()`: order, prioritise, estimate, link and close the open tasks as [wei](https://github.com/aklt/wei) lines. Every change is written to the tasks ([#36](https://github.com/jacobandresen/taskbay.nvim/issues/36)).
- The panel marks tasks with prerequisites (`blocked-by`, or `blocks` on the other task) as blocked or ready until they have run. Starting a blocked one only warns.
- An agent's first prompt lists its task's prerequisites: title, whether finished, and task file.

### Changed

- The plugin and its tests are written in Fennel. The compiled Lua is not in the repository: **add `build = "make"` to the plugin spec**, or run `make` after each update. This needs the [Fennel](https://fennel-lang.org/setup) compiler (`fennel` 1.6.1 on your `PATH`) and Git 2.29 or newer; wei is fetched once. A plugin that is not compiled says so at startup. Options, keys, commands, task files and saved state are unchanged.
- snacks.nvim is no longer needed; remove it from the plugin's dependencies unless you use it yourself. The diff and import pickers and the confirmations are Taskbay's own windows: `/` searches the list instead of fuzzy filtering, and the preview is on the right. Confirmations no longer go through `vim.ui.select`.
- The licence is GPL-2.0-only instead of MIT. Releases up to 0.5.0 stay MIT.

### Fixed

- Several editors, or several tasks finished at once, no longer collide: merges into one checkout wait for each other instead of leaving it half-merged, editors that start the same task share its worktree instead of making two, and a task deleted in another editor is forgotten instead of having its row delete the next task with its number.
- An editor killed while it renamed a worktree no longer leaves a task that cannot be started, finished or deleted.
- After a reboot, an old lock no longer makes a task look as if it runs in another editor because some other program has its process number.
- An agent that exits while nothing can be saved (a full disk) counts as stopped and gives its lock back.
- `finish_check` and `worktree_setup` end with their command, not with the last process it left in the background.
- In an editor started by Git, `GIT_DIR` and the like no longer point Taskbay's Git commands at another repository.
- Git and ssh cannot ask for a password over Neovim's screen; they fail with their message.
- With `rerere.autoUpdate`, finishing shows a conflict Git has a recorded resolution for instead of failing each time.
- Deleting a task whose worktree is gone leaves other missing worktrees (on an unmounted drive, say) registered. Starting a task whose worktree and saved state are both gone uses its branch again.
- A pull request gets its `Closes #1` when the task mentions `#12`, or `#1` without closing it. A sync no longer overwrites a pull request opened meanwhile.
- Byte order marks inside a task's text are kept, so a sync does not take them for local edits.
- Fields: a label with a comma is one label (in quotes), and line breaks, unknown states and nulls in `.tasks/NNN.json` no longer keep it from opening. Labels with commas or quotes reach GitHub whole.
- Task tabs open in repositories with a line break in their path, and a damaged saved record no longer breaks the panel.

### Removed

- Snacks file explorers are no longer kept on their tab's checkout, moved with a renamed worktree or refreshed after a merge.

## [0.5.0] - 2026-12-22

### Added

- `finish_check`: a shell command that must pass in the worktree before a task is merged or pushed. When it fails, ask the agent to fix it, finish anyway or cancel.
- `worktree_setup`: a shell command that prepares each new worktree (dependencies, `.env`) before its agent starts.
- `:checkhealth taskbay`.

### Changed

- Finishing locally first merges new commits of your branch into the task's worktree, so conflicts stay there and your checkout is never left half-merged. Taskbay offers to have the agent resolve them, and never commits unresolved files.
- Task prompts no longer mention `pi-subagents`, which Taskbay does not install.
- The tabline reads the branch from `.git/HEAD` instead of running Git every two seconds, and shows a checkout at once.
- Refreshing a task whose worktree already has its name runs one Git command instead of five.
- Startup runs one Git command fewer: the nested-repository check asks Git only when a `.git` lies above.

### Removed

- The pi driver's unused `install()` and `review()`.

## [0.4.0] - 2026-12-12

### Changed

- `startup_agent` now defaults to `false`: the main tab's agent stays hidden at startup until F6 or Space a p. Set it to `true` for the old behaviour.

### Fixed

- Tests pass on Neovim 0.13 (non-blocking hit-enter prompt; no duplicate environment keys for child editors).

## [0.3.3] - 2026-12-09

### Fixed

- Fixed GitHub PR regression tests on newer Git versions and covered the Pi driver helpers.

## [0.3.2] - 2026-12-09

### Added

- Added `pi.show_on_startup` to keep task terminals hidden by default; F6 opens the terminal and focuses its input.

## [0.3.1] - 2026-12-07

Hardening pass across buffer management, drafts, GitHub PR lookup, standby replay, terminal guards, and zero-warning editor diagnostics.

### Added

- TypeScript project configuration (`tsconfig.json` and ambient declarations in `agents/pi/env.d.ts`) and LuaCATS annotations so Lua, TypeScript, and Python language servers report zero warnings across the codebase.

### Fixed

- Launching a task when under `max_agents` no longer swallows startup errors: non-limit failures from `core.start` are now reported instead of dropped by Lua's `and` truncation.
- Looking up task, draft, and Fields buffers matches literal paths instead of `bufnr()`'s file-pattern globbing (so repository paths containing `[...]` or wildcards never collide with sibling buffers).
- Renaming or composing a task file removes any unloaded buffer holding the destination path (avoiding `E95: Buffer with this name already exists`), deleting a task or workspace wipes unloaded task and worktree buffers too, and `follow_rename` keeps unsaved edits typed before its scheduled write fires.
- Replaying user commands when waking from standby calls the command handler directly instead of `vim.cmd(...)`, so `|` in `:TaskbayNew` titles stays literal instead of running as an Ex command.
- `core.settings()` validates `vim.g.taskbay`, `keys`, and `state_dir`; `pi` option checks reject whitespace-only `cmd` and flag-like `provider`/`model` values; and `pi.session_matches`, `core.home`, `core.sync_prs`, and `move_session` tolerate broken symlinks while rewriting only the session JSONL header line in binary mode.
- Corrupt or non-object JSON in task metadata sidecars and remote draft baselines is rejected with a clear recovery message (`:TaskbayReload` replaces a damaged baseline), and Fields deduplicates comma-separated values and accepts uppercase `state` values.
- The GitHub driver validates `gh` JSON output, repository URLs, and issue/PR numbers, and `find_pr` queries `--state open` so historical closed or merged PRs on a branch never shadow an active open PR.
- Startup skips spawning the main agent in `git*` filetypes (such as `gitcommit` outside `/.git/`), `send` rejects directory and broken-symlink buffers cleanly, and the `pi` extension clamps persisted status sequence numbers to positive safe integers and unlinks temporary snapshot files on write errors.

## [0.3.0] - 2026-12-07

Harden the pi agent integration, stop a task from its tab (closing the tab), and focus the main agent at startup.

### Added

- `Space a x` (`keys.stop`) and `:TaskbayStop` stop the current tab's task agent without opening the panel.

### Changed

- At startup the main tab's agent gets the focus, in its input line, so you can type to pi right away (before, the cursor stayed in your file).
- Stopping a task yourself (`x` in the panel, `Space a x`, `:TaskbayStop`) also closes its tab; the worktree and conversation are kept and `p` in the panel resumes it.

### Fixed

- While pi asks whether to trust a new task worktree, the task shows "starting" instead of a false "lifecycle reporting is unavailable" error, and a task update or worktree move is pasted only after the question is answered (an Enter meant for the conversation would have trusted the folder).
- A new task stopped while pi asked whether to trust its worktree sends its task prompt again on the next start.
- After `c`, a task no longer stays "working" when no turn starts (the text went to one of pi's own selectors); it is idle again after 10 seconds.
- The status pi wrote just before exiting is read before the exit is handled, a stop pressed while recovering an abandoned lock is honored, a task another Neovim runs is not reset, and a start that fails keeps the previous run's terminal for the next one.
- Resuming a task whose saved conversation pi never wrote (stopped or crashed before the first message) starts a new conversation from the task instead of failing.
- A task file the agent left malformed no longer blocks resuming its agent; the task update check is skipped with a warning.
- Status from a worktree reached through a symlink is accepted; after pi's `/resume` into another directory's session, the task still tracks the agent's activity and keeps its own conversation for the next resume.
- `pi.args` must be a list of strings without the session, mode and message arguments Taskbay sets; `pi.provider` needs `pi.model`. Invalid settings are reported instead of raising errors from the standalone agent's key or at startup.
- Sending a file or selection, or asking for a task revision, is refused while the agent shows a question in its terminal (starting or waiting); the terminal is shown so you can answer first. Task updates sent on resume wait for the question to be answered.
- An agent starts even when no file watcher is available (the system's inotify limits used up): its status file is polled instead.
- The pi extension's status writes are fully best effort, a new session (`/new`, `/resume`, `/fork`) starts with an unknown outcome, and snapshots a killed agent left half-written are cleaned up.

## [0.2.8] - 2026-12-06

Harden finishing tasks via GitHub PRs.

### Fixed

- Finishing via PR pushes to the task branch's tracking remote (else the primary branch's, `origin`, or the only remote) instead of always `origin`, and a failed push (for example non-fast-forward) says how to recover and keeps the task tab open.
- Finishing via PR refuses to open a PR when the task branch has no commits ahead of the base branch, or when the primary checkout is no longer on the base branch.
- A task's PR is found by its saved number first, so a renamed local branch updates the same PR; lookup by branch name ignores PRs from forks.
- PR bodies link the task's issue with `Closes #N` in the same repository, `Closes owner/repo#N` in another repository on the same host, and not at all on another host.
- Syncing issues still syncs merged PRs when the repository has no issues.
- `gh pr create` output with text around the PR URL is accepted.

## [0.2.7] - 2026-12-06

Close task tabs on finish and support finishing tasks via GitHub PR review and merge ([#73](https://github.com/jacobandresen/taskbay.nvim/issues/73)).

### Added

- `M.finish()` (`m`) supports pushing the task branch and opening/updating a Pull Request on GitHub when `remote_enabled = true` and a GitHub remote is present, controlled by `finish_mode` (`"local"`, `"pr"`, or `"ask"`, default `"ask"`).
- `M.sync_prs()` (also run during `remote.sync_issues()`) checks open PRs and marks merged PRs finished, closing any open task tabs.
- Panel and status support for `"in review"` and `"pr closed"` PR states, plus `PR #<number>` links in the task list.

### Changed

- Finishing a task (`M.finish()`) closes its open task tab(s) after a successful local merge or PR open/update.

## [0.2.6] - 2026-12-06

Checklist-driven continuation, truncated live task updates, and `/compact` hints for small models.

### Changed

- `M.continue()` appends up to 3 unchecked `- [ ]` items (`tasks.unchecked`) for local tasks, plus a `/compact` reminder once 3 or more items are done.
- Live task updates (`send_update`) truncate bodies over 1,500 characters (linking to the task file) and surface the next unchecked `- [ ]` items.
- Multi-step and restarted `task_prompt()` runs include a one-item-per-turn and `/compact` rule.

## [0.2.5] - 2026-12-06

Drop subagents and the review action; optimize prompts for small models ([#70](https://github.com/jacobandresen/taskbay.nvim/issues/70)).

### Removed

- Removed `pi-subagents`, `child-policy.ts`, `build.lua`, `:TaskbaySetup`, and the `npm` installation step; `agents/pi/extension.ts` is now a zero-dependency status reporter.
- Removed the `Space a r` (`terminal.review()` / `pi.review()`) subagent review action.

### Changed

- Restructured `task_prompt()` into concise, scannable sections (`## Workspace`, `## Checklist`, `## Resuming`, `## Rules`) and switched restart context to `git status -s` and `git diff --stat` to keep small-model context usage low.

## [0.2.4] - 2026-12-06

Tab-scoped Snacks explorers, root detection, navigation hardening, and exhaustive navigation tests ([#68](https://github.com/jacobandresen/taskbay.nvim/issues/68)).

### Changed

- Reopening the Tasks panel from another tab moves it to the current tab instead of jumping back to the previous tab; dynamic keymaps refresh on `TabEnter`.
- `core.code_window()` and `core.open()` skip `winfixbuf` sidebars and treat `acwrite` task/fields buffers as codeable.

### Fixed

- Snacks file explorers, `:tcd` working directories, and LazyVim root detection stay scoped to each tab's checkout across tab switches, worktree renames, and merges, without duplicating rows when `TabEnter` and `follow_file` overlap.
- Finishing a task refreshes open main-tab explorers; deleting a task wipes clean hidden worktree buffers.

## [0.2.3] - 2026-12-06

A main tab for the main checkout, a startup agent, marked Taskbay tabs, and fixes for data loss and races ([#66](https://github.com/jacobandresen/taskbay.nvim/issues/66)).

### Added

- A main tab for the main checkout always exists beside task tabs; closed, it opens again first. Its agent works in the main checkout (or in your own worktree opened there); its winbar names only the agent.
- At startup in a Git repository the main tab shows its agent beside your file (`startup_agent = false` turns this off); not in a Neovim started from a Neovim terminal, nor for a commit message Git hands over.
- The tabline (now always shown) marks Taskbay's tabs, and the main tab names its checkout and branch; any other tab is dim and named by its file.

### Changed

- Finishing a task reloads the main checkout's buffers of the merged files; unsaved edits are kept, and an open file the merge removed is reported.
- `:q` in the last window beside an agent closes the agent too, so Neovim (or the tab) closes as usual.
- A file opened over an agent goes to the window already showing it, else the window used before the agent.
- The tabline shares its width between tabs and keeps the current one visible; only the current tab spells out its status. New task tabs open at the end.
- The panel is called "Tasks"; its footer lists `X delete` and fits narrow panels; it shows more rows per page and reopens after the tracker is turned on or off. Saving a task written from it returns to it.
- Messages: errors no longer start with the plugin's file and line; cancelling Finish says nothing; saving a started task speaks only when the agent's copy is stale; the diff picker says "changes since base" and "No changes in <task> yet"; the statusline leaves the model out until it is known.
- Tracker: the import and sync confirmations name what they do first ("Import team/repo#2 into local tasks?"); sync names the issues whose local edits it kept and counts each issue once; the import picker marks imported issues before the title and offers `C-l more` only when there may be more; turning the integration on says it lasts for the session and names `I` and `S`; a draft's winbar names its issue; panel rows of tasks copied from an issue show its number and whether it is closed; `:TaskbayExport` in the panel exports the task under the cursor; sync says when it starts. Winbars too long for their window keep their start.
- The agent's winbar is short ("Pi repo/1"); the diff picker's list is wider in narrow terminals; `Space a v` from the agent opens the task in the code window, not a third column.

### Fixed

- A finished task was forgotten after restarting Neovim (also for tasks finished with 0.2.2).
- A second Neovim on the same state directory erased the session the first recorded, so the next start began a new conversation.
- Quitting or stopping while a start waited on Git still started the agent.
- A restart told the new conversation about an old worktree move.
- An agent that exited before reporting blocked `p`; the task now counts as not started.
- A launch that lost the last agent slot while waiting reported an error instead of staying prepared.
- Finishing could fail after its merge on a dangling symlink.
- Worktrees with relative `gitdir` paths, reftable repositories and bare repositories confused the main tab and its agent.
- A new task with an empty title explains what to write.
- The open panel showed the rows of whichever repository's tab was current, and from a tab whose worktree was gone every repository's tasks; it now keeps the repository it was opened for.
- A redraw (a resize, a status change) could move the panel's cursor to another task; a task written while the panel was closed took over the next panel's cursor.
- A restart that failed to start lost the pending task update for the conversation it kept.
- Fields saved while a publish ran were lost; they now stay for the next publish.
- Saving a task whose file was renamed elsewhere (another editor, a sync) made a second file with its number, which blocked creating tasks; it now saves to the current file.
- A task file cut short by a failed write was left behind, holding its number.
- Exporting a task already linked to an issue created a duplicate without a word; it now warns first.
- The import picker's `C-s` search lost the first characters typed.
- `Space a P` in a local task typed "P" into it; it now explains how local tasks are saved and exported.
- `I`, `S` or `e` in the panel with the integration off raised E21; they now say how to turn it on.

## [0.2.2] - 2026-12-06

One window per agent, files opened beside it, and hardening of sync, the panel and per-task actions ([#64](https://github.com/jacobandresen/taskbay.nvim/issues/64)).

### Changed

- A file opened over an agent window (explorer, picker, `:edit`), including the standalone agent's, opens in a code window beside it, never in the quickfix list, an explorer sidebar or a preview window.
- An agent shows in one window, at most one per tab: `:split`, `:tab split` or showing a second agent moves it instead of duplicating it.
- Start, restart, finish and delete run one at a time per task; a second one meanwhile is refused with the reason.
- In another tab, the agent key brings a visible standalone agent there instead of hiding it out of sight.

### Fixed

- Pressing `p` while a delete stopped the task's agent left an untracked agent running in the removed worktree; pressing it during the finish dialog committed and merged under a running agent.
- A worktree rename no longer discards edits typed into one of its files while Git moved it.
- Syncing no longer overwrites labels, assignees, milestone or state edited locally; a field changed on both sides is reported as a kept local edit.
- Saving a Fields buffer that was open during a sync no longer reverts the fields the sync changed.
- After an export, labels and state set on the tracker reach the task on the next sync.
- An issue body with stray carriage returns no longer makes every sync treat the task as edited locally.
- Syncing a large repository's issues no longer times out after 30 seconds.
- JSON `null` in sidecars and old issue snapshots no longer breaks Fields, decoration or saving.
- Text sent to an agent can no longer end the bracketed paste early with a nested end marker and have the rest typed as keys (for example a `!` shell command).
- The panel lists every task (it stopped at 200), and its cursor no longer jumps to the first task on redraws while a reveal waits.
- A task's tab label switches to its tab even when its worktree no longer validates; the problem is shown as a warning.
- A task taken over by another Neovim shows as external, and a stop in progress stays "stopping" when a status update arrives.
- Deleting a task with a running agent no longer reports a spurious "Cannot refresh" error.
- Earlier runs' status and prompt files are removed when a new run starts.
- The error for a missing saved session now names `R`, which starts a new conversation.
- A local task no longer stores its file's path as its URL.
- A new task opens beside a window pinned with `winfixbuf` instead of failing with E1513.

## [0.2.1] - 2026-12-03

Agent focus and hardening against data loss, races and bad input ([#62](https://github.com/jacobandresen/taskbay.nvim/issues/62)).

### Changed

- Entering a running agent's window with window keys or a mouse click lands in its input (Terminal mode); closing the panel or a picker over it keeps the mode it had.
- `Space a p` focuses a visible agent from another window instead of hiding it; it still hides the agent from its own window.
- The task tab's key list names the keys out of the agent: the toggle key hides it, `Ctrl-\ Ctrl-n` leaves its input.

### Fixed

- GitHub import and sync work with a default `gh` login: they no longer request `projectItems`, which needs the `read:project` scope.
- Renaming a worktree no longer overwrites a file the agent changed with an unmodified, stale buffer; the buffer is reloaded instead.
- A rename whose agent session file cannot be updated still saves the moved worktree path, with a warning.
- Quitting releases the locks of agents it stopped, so their tasks no longer show as running elsewhere; a lock whose editor and agent are gone no longer shows a task as external.
- Winbar text is literal: a `%` in a repository's directory name can no longer start a statusline item or expression.
- Hand-edited task sidecars with values of the wrong type (`null`, a string for a list, unknown relation kinds) fall back to defaults instead of half-opening the task editor.
- Sending to or reviewing with an agent whose process just exited explains instead of raising; an exited standalone agent is no longer treated as running.
- Publishing refuses when Fields were saved during its confirmation, instead of publishing them stale and overwriting them.
- A failed buffer reload during issue sync no longer leaves later saves skipping the task rename.
- A new task never reuses a number still held by a workspace, so it cannot inherit an old worktree, and deleting the old row cannot delete the new task's file.
- Every new conversation gets a unique pi session id, so a task number used again never reopens an old conversation.
- The main checkout is never adopted as a task's worktree, and finish always merges into the main checkout.
- Deleting a task warns when Git keeps its branch, which a later task with that number would otherwise adopt.
- A "new" row's task file cannot be deleted while that task is being started or once it has a worktree.
- Agent status snapshots with an infinite or fractional sequence, or a null outcome, are rejected or ignored instead of freezing or skewing tracking.
- Saved workspaces with optional fields of the wrong type are reported instead of failing later; restored titles stay on one line.
- The repository-wide diff picker works from the repository's top, also when the root is a subfolder.
- The diff preview skips files over 5 MB instead of loading them whole.
- Panel keys `v` and `f` on a task whose worktree is missing report it instead of raising an error.
- `build.lua` gives up on a stalled `npm ci` after 10 minutes.
- Sync keeps saved local edits of tasks imported before 0.2.0, using their import snapshot as the baseline, instead of overwriting them.
- A second restart confirmed while the agent stops no longer resets the conversation the first one started; a second `c` no longer asks again before the agent reports.
- Once quitting is confirmed no agent starts, and agents started while its dialog was open are stopped too.
- Exporting reports the new issue's URL even when the local task disappeared meanwhile.
- Sync reports each issue it could not sync and why, instead of stopping at the first error.

## [0.2.0] - 2026-12-03

GitHub issue sync, duplicate-import prevention, UI/UX polish, and code cleanup ([#60](https://github.com/jacobandresen/taskbay.nvim/issues/60)).

### Added

- Sync all GitHub issues (open, closed, or all) into `.tasks/` in a single call with `:TaskbaySync[!] [all|open|closed]` or `S` in the workspace panel: imports missing issues and fast-forwards unmodified linked local tasks while preserving local edits on diverged tasks.
- Prevent importing the same GitHub issue into a second local task: single re-imports open the existing local task with a warning, batch imports skip duplicates, and exporting an unlinked local task links it to the created issue.

### Changed

- Polish the workspace panel: dynamic window height, clamped cursor selection, dimmed finished rows and zero file counts, read-only edit key guards, pre-selected current task, no-flicker redraws, and a concise 72-column help popup.
- Polish task editing and prompts: live checklist progress and title sync on write, Fields opens on the first editable line and omits empty read-only sections, wrapped choice previews capped to terminal height, and welcome scratch buffer reuse.
- Reduce disk and Git overhead: direct `.tasks/*.json` sidecar scans, 120 ms debounced import previews, cached issue detail reuse on import, fewer `fs_realpath` calls, and skipping redundant `workspace.json` writes and no-op refreshes.
- Clean up Lua modules into smaller, focused helpers with consistent formatting.

### Fixed

- Restore `core.setup()` inside `ui.setup()`, guard `LazyVim.root` access, and prevent `TabEnter` from stealing focus or reopening hidden terminals during `core.open()`.
- Check open Task and Fields buffers for unsaved edits before deleting workspaces or pending tasks, and wipe clean task buffers afterward.
- Scope terminal winbars and task autocmds to their buffers with `BufWipeout` cleanup, and preserve winbars across in-place restart and resume.
- Guard empty diff picker filters, non-file buffers in `terminal.send()`, and standby `:cd` wake-ups when an external buffer is open.

## [0.1.11] - 2026-11-30

Hardening against races and error states ([#58](https://github.com/jacobandresen/taskbay.nvim/issues/58)).

### Fixed

- Git commands that change the repository (worktree add/move/remove, commit, merge), GitHub edits and issue creation, and the pi extension install now time out after 10 minutes instead of 30 seconds, so slow hooks and large checkouts aren't cut off halfway.
- Running `:TaskbaySetup` again while an install is already running is refused.
- When panel reloads overlap, an older reload no longer replaces the newer one's rows.
- A coroutine that was still holding a task when the task was deleted can no longer write its state files back.
- Renaming a task file can no longer silently replace another task file that appeared under the new name at the same moment.
- Deleting a task wipes its agent's hidden terminal buffer instead of leaking it.
- If Neovim cannot create the status watcher, starting an agent now fails cleanly instead of crashing and leaving a dead job behind.
- An updated task description or worktree-move notice that could not reach an agent that had just exited is sent again on the next resume instead of being marked as delivered.
- Starting a new task twice in quick succession no longer creates a second worktree and branch (`N-title-2`); the second start waits for the first.
- A refresh whose worktree vanished mid-way (deleted or moved) no longer stalls every later refresh of that task.
- A title rename no longer moves a worktree while it is being started, restarted, finished or deleted.
- State and lock files are written completely or not at all, and failed writes leave no temporary files behind.
- A failed save after a task file rename no longer disables later rename handling; a malformed pi session header reports a mismatch instead of a JSON error; `:TaskbayQuit` tolerates tasks deleted while it waits.
- A task-creation or lock-recovery lock left behind by a crash is replaced after a few seconds instead of blocking forever.
- Calling setup again no longer starts another key-mapping poll or leaves the earlier setup's context keys mapped forever, and a failing poll reports once instead of every two seconds.
- The pi extension still loads with an unreadable status file, and a failed status write no longer disrupts the agent.

## [0.1.10] - 2026-11-30

### Fixed

- A refresh that overlaps another one (for example while it moves a renamed worktree) waits for it, so file counts and paths are current ([#54](https://github.com/jacobandresen/taskbay.nvim/issues/54)).

## [0.1.9] - 2026-11-30

### Changed

- Worktrees and branches are named after the task: `<repo>-worktrees/3-add-a-farewell-function` on `task/3-add-a-farewell-function` (`issue/...` for issues). They follow title changes when it is safe, and old `task-N` worktrees are migrated ([#54](https://github.com/jacobandresen/taskbay.nvim/issues/54)).

## [0.1.8] - 2026-11-30

### Changed

- Tab headers show the readable task title (clipped with an ellipsis) instead of the slugified file name ([#51](https://github.com/jacobandresen/taskbay.nvim/issues/51)).
- Taskbay starts only inside a single Git repository. Outside Git or in a nested repository it waits in standby: its keys and commands explain what is missing (listing repositories found in the directory), and it starts once used from, `:cd` into, or a file opened from a repository ([#49](https://github.com/jacobandresen/taskbay.nvim/issues/49)).

## [0.1.7] - 2026-11-30

### Fixed

- Refuse merges when the confirmed destination changes branches or detaches HEAD ([#43](https://github.com/jacobandresen/taskbay.nvim/issues/43)).
- Keep published fields current for subsequent edits, preserving the original issue snapshot and local relations ([#42](https://github.com/jacobandresen/taskbay.nvim/issues/42)).
- Preserve user and plugin mappings when contextual Taskbay actions are unavailable ([#44](https://github.com/jacobandresen/taskbay.nvim/issues/44)).

### Changed

- Trim repetitive prompts, documentation, comments and test helpers; remove unused locals and tracked Python bytecode.
- Shared task prompts follow the configured agent's delegation policy.

## [0.1.6] - 2026-11-30

### Fixed

- Selecting a running task's tab focuses its agent terminal. Clicking the already-selected task label also focuses the terminal and reveals it when hidden ([#35](https://github.com/jacobandresen/taskbay.nvim/issues/35), [#39](https://github.com/jacobandresen/taskbay.nvim/issues/39)).
- Returning to a stopped task preserves code-window focus and leaves hidden exited terminals closed ([#38](https://github.com/jacobandresen/taskbay.nvim/issues/38)).

### Changed

- Task prompts emphasize autonomous, task-scoped execution using the task description and repository guidance, without interference or background processes.

## [0.1.5] - 2026-11-28

### Fixed

- Background Git status refreshes avoid optional index locks ([#28](https://github.com/jacobandresen/taskbay.nvim/issues/28)).
- Fields open beside pinned agent terminals instead of failing with E1513 ([#29](https://github.com/jacobandresen/taskbay.nvim/issues/29)).
- Hiding the sole agent window works when a floating window is open ([#30](https://github.com/jacobandresen/taskbay.nvim/issues/30)).
- Refreshing tasks reports missing or malformed task files without losing changed-file counts ([#31](https://github.com/jacobandresen/taskbay.nvim/issues/31)).
- Standalone task buffers resolve their own task when opened without a task tab ([#32](https://github.com/jacobandresen/taskbay.nvim/issues/32)).
- The pi subagent guard accepts optional `cwd` and `worktree` fields set to `null` or `"null"` ([#33](https://github.com/jacobandresen/taskbay.nvim/issues/33)).

## [0.1.4] - 2026-11-28

### Fixed

- Saving the Fields tab reads every line. Before, its first line was skipped, so labels on line 1 were dropped ([#8](https://github.com/jacobandresen/taskbay.nvim/issues/8)).
- Sent text containing an end-of-paste sequence (`ESC[201~`) is pasted whole. Before, the paste ended early and the rest was typed into the agent as keys ([#12](https://github.com/jacobandresen/taskbay.nvim/issues/12)).
- A newly opened panel shows only the current repository's new tasks. Before, it briefly showed, and let keys act on, the previous repository's ([#15](https://github.com/jacobandresen/taskbay.nvim/issues/15)).
- When publishing a GitHub draft changes the text and the state and only the state change fails, a retry publishes the state change. Before, every retry was blocked with "Issue changed on GitHub" ([#16](https://github.com/jacobandresen/taskbay.nvim/issues/16)).
- A lock file (`owner.json`) is written in one step, and an empty or corrupt one left by a crash can be recovered. Before, the task could not start until the file was deleted by hand ([#18](https://github.com/jacobandresen/taskbay.nvim/issues/18)).
- GitHub issues with CRLF line endings are read with plain newlines. Before, task files showed `^M` on every body line ([#19](https://github.com/jacobandresen/taskbay.nvim/issues/19)).

## [0.1.3] - 2026-11-28

### Fixed

- The pi extension's subagent guard allows only the fields a single foreground call needs (agent, task, async, model, cwd, worktree). Before, workflow scripts, scheduled runs, management actions and `options` passed it ([#11](https://github.com/jacobandresen/taskbay.nvim/issues/11)).
- New local tasks get the highest existing ID plus one, whatever order the directory lists files in. Before, IDs could repeat and every listing then failed ([#3](https://github.com/jacobandresen/taskbay.nvim/issues/3)).
- The diff picker opens files beside the agent's terminal when it is the only window in the task tab, instead of failing with E1513 ([#4](https://github.com/jacobandresen/taskbay.nvim/issues/4)).
- A restart that cannot start the agent keeps the task's saved conversation and finished mark ([#6](https://github.com/jacobandresen/taskbay.nvim/issues/6)).
- Switching away from the Fields tab and back keeps its unsaved edits ([#7](https://github.com/jacobandresen/taskbay.nvim/issues/7)).
- Finish, delete and restart refuse a task whose agent runs in another Neovim ([#9](https://github.com/jacobandresen/taskbay.nvim/issues/9)).
- A malformed task file is skipped and reported; the panel still lists the other tasks ([#13](https://github.com/jacobandresen/taskbay.nvim/issues/13)).
- Deleting a task works when its tab is the only tab, and a refused delete no longer stops the agent first ([#17](https://github.com/jacobandresen/taskbay.nvim/issues/17)).
- F6 in a standalone agent terminal hides it, also when Neovim's working directory is outside the repository, instead of starting a second agent ([#25](https://github.com/jacobandresen/taskbay.nvim/issues/25), [#14](https://github.com/jacobandresen/taskbay.nvim/issues/14)).

## [0.1.2] - 2026-11-28

### Fixed

- Opening a changed file from the diff picker takes its name literally. Before, backticks in a file name ran a shell command, and `%`, `#` and `$VAR` were expanded, so the wrong file opened ([#2](https://github.com/jacobandresen/taskbay.nvim/issues/2)).
- A task tab opens in its worktree even when the repository's path contains `%` or `#` (such as `c#-project`). Before, opening it failed with E499.
- Errors raised after taskbay waited, for example after stopping an agent, are shown again. Before, deleting, finishing or restarting a task could stop halfway without a message ([#5](https://github.com/jacobandresen/taskbay.nvim/issues/5)).
- Finishing a task commits every change in its worktree, including files written while the finish dialog was open or before its agent stopped. Before, those changes were left out of the merge and the task was still marked finished ([#10](https://github.com/jacobandresen/taskbay.nvim/issues/10)).

## [0.1.1] - 2026-11-28

### Fixed

- Choosing a file in the Snacks explorer or a picker no longer replaces the agent terminal in a task tab ([#1](https://github.com/jacobandresen/taskbay.nvim/issues/1)). Files now open in the task window, and the agent window is pinned to its terminal (`winfixbuf`): `:edit` there fails with E1513 instead of hiding the agent.

## [0.1.0] - 2026-11-26

First release.

[0.9.2]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.6.1...v0.7.0
[0.6.1]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.3.3...v0.4.0
[0.3.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.8...v0.3.0
[0.3.3]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.3.2...v0.3.3
[0.3.2]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.3.1...v0.3.2
[0.2.8]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.7...v0.2.8
[0.2.7]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.6...v0.2.7
[0.2.6]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.5...v0.2.6
[0.2.5]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.4...v0.2.5
[0.2.4]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.3...v0.2.4
[0.2.3]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.11...v0.2.0
[0.1.11]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.10...v0.1.11
[0.1.10]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.9...v0.1.10
[0.1.9]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/jacobandresen/taskbay.nvim/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/jacobandresen/taskbay.nvim/releases/tag/v0.1.0
