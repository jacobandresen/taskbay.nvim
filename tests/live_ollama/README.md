# On-Demand `:TaskbayLive` Ollama Suite

End-to-end Fennel test suite exercising `:TaskbayLive`, `F7` pause/resume, the 3-pane split layout,
unsaved manual edit protection, and real compiler/typecheck error guards against a **local Ollama**
server across four languages:

| Example | Directory | Implementation | Companion Test | Toolchain |
| --- | --- | --- | --- | --- |
| C + SDL2 | `examples/c_sdl2/` | `src/rect_math.c` | `tests/test_rect_math.c` | `gcc`, `pkg-config`, `sdl2` |
| .NET (C#) | `examples/dotnet_csharp/` | `src/Ledger.cs` | `tests/test_Ledger.cs` | `dotnet` SDK |
| TypeScript (web app) | `examples/ts_webapp/` | `src/todo.ts` | `src/todo.test.ts` | `node`, `tsc` |
| Rust | `examples/rust/` | `src/lib.rs` | `tests/lib_test.rs` | `cargo`, `rustc` |

## Running on Demand

This suite is **never** executed by `make test`, `make coverage`, or GitHub Actions CI
(`.github/workflows/test.yml`). It also skips immediately when `CI` or `GITHUB_ACTIONS` is set.

```sh
# All 4 languages against local Ollama (default model: ministral)
make test-live-ollama

# Specific language(s)
make test-live-ollama T="c_sdl2 rust"

# Pick another local Ollama model or timeout
OLLAMA_MODEL=mellum LIVE_TIMEOUT_S=240 make test-live-ollama

# From-scratch C + SDL2 spinning 3D cube with visual PPM verification
RUNS=3 make test-live-cube

# List all 10 from-scratch multi-platform projects & toolchain readiness
make test-live-projects T=--list

# Run all 10 from-scratch projects (or a subset via T=...)
make test-live-projects
make test-live-projects T="c_sdl2_bounce rust_calc dotnet_money ts_clock c_kv_store docs_adr"

# Keep generated worktrees to inspect or run interactively (or KEEP_ON_FAIL=1)
KEEP_TMP=1 make test-live-projects T="rust_calc"
```

### 10 From-Scratch Projects (`projects.fnl`)

| Name | Stack | Verification |
| --- | --- | --- |
| `c_sdl2_bounce` | C + SDL2 | `make check && make test`, `ldd` SDL2, headless PPM motion |
| `c_sdl2_life` | C + SDL2 | `make check && make test`, `ldd` SDL2, headless PPM generation diff |
| `rust_calc` | Rust (Cargo) | `cargo test --no-run --offline` + `cargo test --offline` |
| `rust_md_index` | Rust (Cargo) | `cargo test --no-run --offline` + `cargo test --offline` |
| `dotnet_money` | .NET 11 (C#) | `dotnet build` + `dotnet run` |
| `dotnet_kanban` | .NET 11 (C#) | `dotnet build` + `dotnet run` |
| `ts_clock` | TypeScript Web | `tsc --noEmit` + `node src/clock.test.ts` |
| `ts_splitter` | TypeScript Web | `tsc --noEmit` + `node src/split.test.ts` |
| `c_kv_store` | POSIX C | `gcc -Wall -Wextra -Werror -fsanitize=address,undefined` + `./test_kv` |
| `docs_adr` | Markdown / Python | Non-code link & ADR heading validation |

## Requirements

- Neovim 0.12+, `git`, `fennel`
- `pi` coding agent on `PATH`
- Local `ollama` running on `http://127.0.0.1:11434` (override via `OLLAMA_URL`) with the model pulled
- Optional per-language toolchains above (any missing language toolchain skips only that scenario)

When `~/.pi/agent/` (or `$PI_CODING_AGENT_DIR`) exists, the suite mirrors its `models.json`,
`AGENTS.md`, `skills/`, and `settings.json` into an isolated temporary `PI_CODING_AGENT_DIR` so
your local `pi` configuration is exercised without touching your real session history. Otherwise it
generates a minimal local Ollama config automatically.
