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
```

## Requirements

- Neovim 0.12+, `git`, `fennel`
- `pi` coding agent on `PATH`
- Local `ollama` running on `http://127.0.0.1:11434` (override via `OLLAMA_URL`) with the model pulled
- Optional per-language toolchains above (any missing language toolchain skips only that scenario)

When `~/dotfiles/pi/agent/` exists, the suite mirrors its `models.json`, `AGENTS.md`, and
`settings.json.template` into an isolated temporary `PI_CODING_AGENT_DIR` so local configuration
changes can be measured directly without touching your real session history.
