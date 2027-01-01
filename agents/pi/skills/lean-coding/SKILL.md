---
name: lean-coding
description: Fast, low-token editing and build-verification workflow for local coding models. Use for any file editing, bug fixing, or compilation task.
---

# Lean Coding Workflow

1. **Read existing files first with relative paths**: before writing tests or calling existing modules, `read` their headers/sources so signatures match; always pass worktree-relative paths (`Makefile`, `src/lib.rs`) — never full directory paths — and call `read(path)` with no `offset`/`limit` on files under 200 lines.
2. **Act immediately**: after reading files, call `write` or `edit` in the very next turn — never stop after `read` to describe a plan.
3. **Choose the safest write tool**:
   - Prefer `write` for new files, syntax-error fixes, or multi-line updates on files under 120 lines (never use `bash` heredocs like `cat << EOF` or `sed -i` to edit source files or Makefiles).
   - When using `edit` to add code, keep the existing `oldText` lines inside `newText`; if `edit` fails to match or reports overlapping edits, immediately use `write` instead of retrying `edit`.
4. **Build in compiling steps**: implement in the source file first, then update tests, then run `LC_ALL=C make check && make test` (never run `--watch`, servers, or interactive GUI apps without a headless exit flag).
