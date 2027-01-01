---
name: taskbay-live
description: Workflow for coding inside a Taskbay worktree with :TaskbayLive active (steady edits, atomic_edit, LSP/compile error feedback, and F7 pause/resume).
---

# Taskbay Live Workflow

1. **One small compiling step at a time**: add or update the implementation file first (so it compiles on its own), then update its companion test file.
2. **Multi-file breaking changes**: use `atomic_edit(feature, files)` only when changing an existing signature across multiple files simultaneously (prefer full `content` per file over nested `edits`).
3. **Responding to `[Taskbay Live]` errors**:
   - Read the reported diagnostics and fix the broken file immediately in the same turn before touching any other file.
   - On files under 120 lines, rewrite the whole file cleanly with `write` if `edit` fails to match.
4. **Manual edits while paused (`F7`)**: when told the user made manual edits, inspect `git diff` and build on top of their changes without reverting them.
5. **Worktree boundaries**: edit only files inside the current worktree; leave committing, merging, and pushing for human review.
