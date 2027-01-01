# On-Demand `:TaskbayLive` Ollama Examples

19 from-scratch examples in [examples.fnl](examples.fnl) exercised via `taskbay.nvim`,
`:TaskbayLive`, and a **local Ollama** server. Every example starts from an empty Git repository
(`README.md` only, zero starter code) and is built solely by prompting via Taskbay tasks.

This suite is **never** executed by `make test`, `make coverage`, or GitHub Actions CI
(`.github/workflows/test.yml`), and skips automatically when `CI` or `GITHUB_ACTIONS` is set.

## Usage

```sh
make test-live T=--list                        # list all 19 examples and toolchain readiness
make test-live                                 # run all 19 from-scratch examples
make test-live T="rust_calc dotnet_money"      # run specific example(s)
make test-live T=live                          # run the 4 :TaskbayLive workflow examples
make test-live T=cube                          # run the C + SDL2 spinning 3D cube visual test
KEEP_TMP=1 make test-live T="rust_calc"        # keep generated worktree (or KEEP_ON_FAIL=1)
OLLAMA_MODEL=mellum LIVE_TIMEOUT_S=240 make test-live T="ts_parser"
```

## Layout

| File | Purpose |
| --- | --- |
| `examples.fnl` | Declarative catalog of all 19 from-scratch examples (single- or multi-task) |
| `driver.fnl` | Headless Neovim driver (task loop, optional SDL2 PPM visual checks & `:TaskbayLive` checks) |
| `run.fnl` | CLI runner invoked by `make test-live` |

## Requirements

- Neovim 0.12+, `git`, `fennel`, `pi`, and local `ollama` (`http://127.0.0.1:11434`, override via `OLLAMA_URL`)
- Optional per-language toolchains (`gcc`/`pkg-config`/`sdl2`, `cargo`, `dotnet`, `node`/`tsc`, `python3`); missing toolchains skip only the examples that need them
- Bundled language and workflow skills in `agents/pi/skills/` are loaded automatically by the `pi` driver via `--skill`
