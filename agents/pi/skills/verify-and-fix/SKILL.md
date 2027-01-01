---
name: verify-and-fix
description: Methodical build and test error recovery loop: isolate the first root-cause diagnostic, fix one file cleanly, and re-verify before moving on. Use when a build, typecheck, or test fails.
---

# Verify and Fix Workflow

1. **Run the narrowest check**: execute `LC_ALL=C make check` (or `LC_ALL=C make test`) so diagnostics are in English. Before writing tests against existing code, read the header/source file first so signatures and parameter order match.
2. **Focus on the first error**: read only the first 1–2 compiler, typecheck, or assertion errors; later lines are usually cascades. If a test assertion fails, inspect the implementation for the bug rather than weakening the test.
3. **Fix cleanly in one step**:
   - Edit the single root-cause file immediately before touching any other file.
   - Makefile syntax: put each recipe command on its own line starting with a literal TAB (`\t`) after `target:` (never `target:\tcmd` on one line, never spaces on recipe lines, and never a TAB before `target:` or `VAR :=`).
   - For files under 120 lines, rewrite the whole file cleanly with `write` rather than retrying a failing `edit`.
4. **Re-verify**: run `LC_ALL=C make check && make test` and confirm zero warnings and passing tests before reporting done.
