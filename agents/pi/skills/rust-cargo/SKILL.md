---
name: rust-cargo
description: Build and test offline zero-dependency Rust Cargo libraries, CLIs, and crates with a Makefile. Use when creating or editing Rust .rs files or Cargo.toml projects.
---

# Rust + Cargo + Makefile Guide

## Minimal `Cargo.toml`

```toml
[package]
name = "app"
version = "0.1.0"
edition = "2021"
```

## Minimal `Makefile` (literal TAB on recipe lines)

```makefile
.PHONY: check test

check:
	cargo test --no-run --offline --quiet

test:
	cargo test --offline --quiet
```

## Idiomatic Offline Rust Rules

- Library code lives in `src/lib.rs` (submodules `mod foo;` in `src/foo.rs`); CLI entry point in `src/main.rs`.
- Integration tests live in `tests/<name>_test.rs` importing `use <crate_name>::*;` (matching `[package] name`, with `-` as `_`).
- Never add external crates to `[dependencies]` when building offline.
- Prefer `Result<T, String>` / `Option<T>` and `?` over `.unwrap()` in library code.
- Accept borrowed slices (`&str`, `&[T]`) in public APIs; add explicit lifetimes (`'a`) when returning references tied to an input.
- Add `#[derive(Debug, Clone, PartialEq, Eq)]` on public data types so `assert_eq!` works cleanly.
- Call standard string and slice methods directly on `&str` and `&[T]` without unnecessary `std::str` imports.
- When matching a `String` or `&String` against `&str` literals, match on `s.as_str()`; remember `split_once` returns `Option<(&str, &str)>` (`if let Some((left, right)) = s.split_once(...)`).
- Keep builds warning-free (no unused imports, variables, or `mut`).
- Verify with `LC_ALL=C make check && make test`.
