# Rust Example

Minimal offline Cargo library crate with an integration test file.

- `Cargo.toml`: zero-dependency crate manifest (`edition = "2021"`)
- `src/lib.rs`: integer clamping utility (`clamp`)
- `tests/lib_test.rs`: companion integration tests

## Build, Link & Test

```sh
make check   # cargo test --no-run --offline --quiet (compile & link)
make test    # cargo test --offline --quiet
```
