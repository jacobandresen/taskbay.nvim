---
name: taskbay-live
description: Workflow for coding inside a Taskbay worktree with :TaskbayLive active (steady edits, atomic_edit, LSP/compile error feedback, and F7 pause/resume).
---

# Taskbay Live Workflow

1. **One small compiling step at a time**: keep the worktree compiling after every file save.
2. **Multi-file changes**: when a change must update two or more files together (such as a header/source or implementation/test pair) to compile, use `atomic_edit(feature, files)`.
3. **Responding to `[Taskbay Live]` errors**:
   - Read the reported diagnostics carefully and fix the broken file immediately with `write` or `edit` before touching any other file.
   - Do not end your turn describing a fix — call the file tool directly in the same turn.
4. **Manual edits while paused (`F7`)**: when told the user made manual edits, inspect `git diff` and build on top of their changes without reverting them.
5. **Worktree boundaries**: edit only files inside the current worktree; leave committing, merging, and pushing for human review.
