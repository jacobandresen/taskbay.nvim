---
name: task-decompose
description: Break multi-file features or greenfield projects into small, independent, compiling chunks to stay well inside small context windows. Use for any multi-file task or project.
---

# Task Decomposition Workflow

Work in small, compiling chunks — never try to design and write an entire multi-file project in one giant turn:

1. **Chunk 1 — Build & Interface Skeleton**: Create the minimal build configuration (`Makefile`, manifest, or header/types) first.
2. **Chunk 2 — Core Logic**: Implement pure domain logic in `src/` and verify it compiles cleanly (`LC_ALL=C make check`).
3. **Chunk 3 — Tests**: Write focused assertions covering both happy paths and edge cases, then run `LC_ALL=C make test`.
4. **Chunk 4 — Entry Point / Wiring**: Connect CLI/app entry points if required, then run final `LC_ALL=C make check && make test`.

## Context Hygiene

- Write one clean file per `write` call; keep functions small and idiomatic.
- Focus on one `- [ ]` checklist item at a time and check it off as it passes.
- If context exceeds ~50%, run `/compact` before starting the next chunk.
