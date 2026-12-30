;; Catalog of 10 from-scratch example projects exercised via Taskbay + :TaskbayLive + local Ollama.
;; Each project starts from an empty Git repository (just README.md) and is built end-to-end by
;; the coding agent from a Taskbay task.
(fn has-bin? [name] (= 1 (vim.fn.executable name)))

(fn has-sdl2? []
  (and (has-bin? :gcc) (has-bin? :pkg-config)
       (= 0 (. (: (vim.system [:pkg-config :--exists :sdl2] {:text true}) :wait 5000) :code))))

(fn []
  [;; 1. C + SDL2 — Bouncing Ball & Collision Physics
   {:name :c_sdl2_bounce
    :label "C + SDL2 Bouncing Ball"
    :available has-sdl2?
    :skip_reason "gcc, pkg-config, or SDL2 not installed"
    :required_files [:Makefile :include/physics.h :src/physics.c :src/main.c :tests/test_physics.c]
    :check_cmd "if [ -f Makefile ] && [ -f src/physics.c ] && [ -f src/main.c ] && [ -f tests/test_physics.c ]; then make check; fi"
    :verify_cmd "make clean && make check && make test"
    :visual {:bin :./bounce
             :ldd :SDL2
             :args1 [:--frames :1 :--dump-ppm :f1.ppm]
             :args2 [:--frames :20 :--dump-ppm :f2.ppm]
             :f1 :f1.ppm
             :f2 :f2.ppm}
    :task_title "Create a C + SDL2 bouncing ball physics demo with tests and Makefile"
    :task_body (.. "Create a C + SDL2 bouncing ball project from scratch:\n"
                   "1. `include/physics.h` and `src/physics.c`: `typedef struct { float x, y, vx, vy, r; } Ball;` and `void ball_step(Ball *b, float w, float h);` that adds `vx, vy` to `x, y` and bounces off `[r, w-r]` and `[r, h-r]` by negating velocity and clamping.\n"
                   "2. `tests/test_physics.c`: assert `ball_step` moves a ball and reverses `vx` when hitting the right wall.\n"
                   "3. `src/main.c`: 640x480 `SDL_Window` + `SDL_RENDERER_SOFTWARE`, starts a ball at `(100,100)` with `vx=8, vy=6, r=20`, supports `--frames N` and `--dump-ppm <path>` (binary `P6` via `SDL_RenderReadPixels(ren, NULL, SDL_PIXELFORMAT_RGB24, pixels, 640*3)` before `SDL_RenderPresent`). Clear black `(0,0,0)` and draw a filled cyan `(0,255,255)` `SDL_Rect` centered on the ball.\n"
                   "4. `Makefile` (literal TAB on recipes): `check` builds `./bounce` (`-Iinclude $(shell pkg-config --cflags sdl2)` + `$(shell pkg-config --libs sdl2) -lm`) and `./test_physics`; `test` runs `./test_physics`; `clean` removes binaries and `*.ppm`.\n"
                   "5. Verify with `LC_ALL=C make check && make test`.")}

   ;; 2. C + SDL2 — Conway's Game of Life
   {:name :c_sdl2_life
    :label "C + SDL2 Game of Life"
    :available has-sdl2?
    :skip_reason "gcc, pkg-config, or SDL2 not installed"
    :required_files [:Makefile :include/grid.h :src/grid.c :src/main.c :tests/test_grid.c]
    :check_cmd "if [ -f Makefile ] && [ -f src/grid.c ] && [ -f src/main.c ] && [ -f tests/test_grid.c ]; then make check; fi"
    :verify_cmd "make clean && make check && make test"
    :visual {:bin :./life
             :ldd :SDL2
             :args1 [:--frames :1 :--dump-ppm :f1.ppm]
             :args2 [:--frames :10 :--dump-ppm :f2.ppm]
             :f1 :f1.ppm
             :f2 :f2.ppm}
    :task_title "Create a C + SDL2 Conway's Game of Life with tests and Makefile"
    :task_body (.. "Create a C + SDL2 Conway's Game of Life project from scratch:\n"
                   "1. `include/grid.h` and `src/grid.c`: 32x24 grid (`GRID_W 32`, `GRID_H 24`), `void grid_step(const unsigned char cur[GRID_H][GRID_W], unsigned char next[GRID_H][GRID_W]);` implementing standard B3/S23 rules.\n"
                   "2. `tests/test_grid.c`: seed a horizontal 3-cell blinker at row 5 cols 4..6, call `grid_step`, and assert it turns into a vertical blinker at rows 4..6 col 5.\n"
                   "3. `src/main.c`: 640x480 `SDL_Window` + `SDL_RENDERER_SOFTWARE`, seed a glider + blinker, draw live cells as 20x20 bright green `(0,255,0)` `SDL_RenderFillRect` on black `(0,0,0)`. Support `--frames N` and `--dump-ppm <path>` (binary `P6` via `SDL_RenderReadPixels`).\n"
                   "4. `Makefile` (literal TAB on recipes): `check` builds `./life` and `./test_grid`; `test` runs `./test_grid`; `clean` removes binaries and `*.ppm`.\n"
                   "5. Verify with `LC_ALL=C make check && make test`.")}

   ;; 3. Rust — Mini Expression Evaluator
   {:name :rust_calc
    :label "Rust Expression Evaluator"
    :available #(has-bin? :cargo)
    :skip_reason "cargo not installed"
    :required_files [:Makefile :Cargo.toml :src/lib.rs :tests/eval_test.rs]
    :check_cmd "if [ -f Makefile ] && [ -f Cargo.toml ] && [ -f src/lib.rs ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create a zero-dependency Rust arithmetic expression evaluator crate"
    :task_body (.. "Create a zero-dependency offline Rust crate from scratch:\n"
                   "1. `Cargo.toml`: package `name = \"calc\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no external dependencies).\n"
                   "2. `src/lib.rs`: `pub fn eval(input: &str) -> Result<i64, String>` supporting integers, `+`, `-`, `*`, `/` with standard precedence and parentheses, returning `Err` on division by zero or invalid syntax.\n"
                   "3. `tests/eval_test.rs`: `#[test]` cases verifying `eval(\"2 + 3 * 4\") == Ok(14)`, `eval(\"(2 + 3) * 4\") == Ok(20)`, and `eval(\"10 / 0\").is_err()`.\n"
                   "4. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                   "5. Verify with `LC_ALL=C make check && make test`.")}

   ;; 4. Rust — Markdown Task & Tag Indexer
   {:name :rust_md_index
    :label "Rust Markdown Tag Indexer"
    :available #(has-bin? :cargo)
    :skip_reason "cargo not installed"
    :required_files [:Makefile :Cargo.toml :src/lib.rs :tests/indexer_test.rs]
    :check_cmd "if [ -f Makefile ] && [ -f Cargo.toml ] && [ -f src/lib.rs ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create a zero-dependency Rust Markdown tag indexer crate"
    :task_body (.. "Create a zero-dependency offline Rust crate from scratch:\n"
                   "1. `Cargo.toml`: package `name = \"mdindex\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no external dependencies).\n"
                   "2. `src/lib.rs`: `pub struct Entry { pub title: String, pub tags: Vec<String> }`, `pub fn parse_entry(md: &str) -> Entry` (extracts first `# Heading` as title and `#word` tags from body lines), and `pub fn filter_by_tag<'a>(entries: &'a [Entry], tag: &str) -> Vec<&'a Entry>`.\n"
                   "3. `tests/indexer_test.rs`: `#[test]` cases parsing two sample Markdown documents and verifying `filter_by_tag` returns only matching entries.\n"
                   "4. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                   "5. Verify with `LC_ALL=C make check && make test`.")}

   ;; 5. .NET (C#) — Unit-Safe Currency & Tax Ledger
   {:name :dotnet_money
    :label ".NET (C#) Currency & Tax Ledger"
    :available #(has-bin? :dotnet)
    :skip_reason "dotnet SDK not installed"
    :required_files [:Makefile :App.csproj :Program.cs :src/Money.cs :tests/MoneyTests.cs]
    :check_cmd "if [ -f Makefile ] && [ -f App.csproj ] && [ -f src/Money.cs ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create an offline .NET C# currency and VAT calculator with tests"
    :task_body (.. "Create a zero-dependency offline .NET 11 C# console project from scratch:\n"
                   "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `OutputType` `Exe`, `TargetFramework` `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                   "2. `src/Money.cs` (`namespace App;`): immutable `public readonly record struct Money(long Cents, string Currency)` with `Add(Money other)` (throws `InvalidOperationException` on currency mismatch) and `WithVat(int percent)` returning `new Money(Cents + (Cents * percent + 50) / 100, Currency)`.\n"
                   "3. `tests/MoneyTests.cs` (`namespace App;`): `public static class MoneyTests { public static void Run() ... }` asserting addition, 25% VAT calculation (`1000` -> `1250`), and currency mismatch throwing `InvalidOperationException`.\n"
                   "4. `Program.cs`: calls `App.MoneyTests.Run(); Console.WriteLine(\"DOTNET_MONEY_OK\");`.\n"
                   "5. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                   "6. Verify with `LC_ALL=C make check && make test`.")}

   ;; 6. .NET (C#) — In-Memory Kanban Board Engine
   {:name :dotnet_kanban
    :label ".NET (C#) Kanban Board Engine"
    :available #(has-bin? :dotnet)
    :skip_reason "dotnet SDK not installed"
    :required_files [:Makefile :App.csproj :Program.cs :src/Board.cs :tests/BoardTests.cs]
    :check_cmd "if [ -f Makefile ] && [ -f App.csproj ] && [ -f src/Board.cs ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create an offline .NET C# Kanban board engine with WIP limits"
    :task_body (.. "Create a zero-dependency offline .NET 11 C# project from scratch:\n"
                   "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `Exe`, `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                   "2. `src/Board.cs` (`namespace App;`): `public enum Column { Todo, Doing, Done }`, `public record Card(int Id, string Title, Column Column)`, and `public class Board(int wipLimit)` with `Add(string title)` (starts in `Todo`), `Move(int id, Column to)` (throws `InvalidOperationException` if moving into `Doing` would exceed `wipLimit`), and `Count(Column col)`.\n"
                   "3. `tests/BoardTests.cs`: `BoardTests.Run()` asserting cards move `Todo -> Doing -> Done` and exceeding `wipLimit` throws `InvalidOperationException`.\n"
                   "4. `Program.cs`: calls `App.BoardTests.Run(); Console.WriteLine(\"DOTNET_KANBAN_OK\");`.\n"
                   "5. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                   "6. Verify with `LC_ALL=C make check && make test`.")}

   ;; 7. TypeScript (Web App) — Analog Clock Geometry & SVG Renderer
   {:name :ts_clock
    :label "TypeScript Web Clock"
    :available #(and (has-bin? :node) (has-bin? :tsc))
    :skip_reason "node or tsc not installed"
    :required_files [:Makefile :tsconfig.json :index.html :src/clock.ts :src/clock.test.ts]
    :check_cmd "if [ -f Makefile ] && [ -f tsconfig.json ] && [ -f src/clock.ts ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create a strict TypeScript web clock module with SVG rendering and tests"
    :task_body (.. "Create a zero-dependency strict TypeScript web app from scratch:\n"
                   "1. `tsconfig.json`: `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`, `include: [\"src/**/*.ts\"]`.\n"
                   "2. `index.html`: minimal HTML5 shell with `<div id=\"clock\"></div>` and `<script type=\"module\" src=\"./src/clock.ts\"></script>`.\n"
                   "3. `src/clock.ts`: export `handAngles(hours: number, minutes: number): { hourDeg: number; minuteDeg: number }` (`minuteDeg = (minutes % 60) * 6`, `hourDeg = ((hours % 12) + (minutes % 60) / 60) * 30`) and `renderClockSvg(hours: number, minutes: number): string` returning an `<svg>` string containing two `<line>` elements.\n"
                   "4. `src/clock.test.ts`: zero-dependency `assertEqual` helper (no `node:assert`), test `handAngles(3, 0)` (`90`, `0`), `handAngles(6, 30)` (`195`, `180`), and `renderClockSvg(3, 0)` contains `<svg` and `<line`.\n"
                   "5. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/clock.test.ts`.\n"
                   "6. Verify with `LC_ALL=C make check && make test`.")}

   ;; 8. TypeScript (Web App) — Offline Expense Splitter
   {:name :ts_splitter
    :label "TypeScript Expense Splitter"
    :available #(and (has-bin? :node) (has-bin? :tsc))
    :skip_reason "node or tsc not installed"
    :required_files [:Makefile :tsconfig.json :index.html :src/split.ts :src/split.test.ts]
    :check_cmd "if [ -f Makefile ] && [ -f tsconfig.json ] && [ -f src/split.ts ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create a strict TypeScript offline expense splitter with tests"
    :task_body (.. "Create a zero-dependency strict TypeScript web app from scratch:\n"
                   "1. `tsconfig.json`: `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`, `include: [\"src/**/*.ts\"]`.\n"
                   "2. `index.html`: minimal HTML5 shell loading `./src/split.ts`.\n"
                   "3. `src/split.ts`: export `interface Expense { payer: string; amount: number }` and `export function balances(people: string[], expenses: Expense[]): Record<string, number>` computing net balance per person (`paid - total / people.length`), plus `export function settle(bal: Record<string, number>): Array<{ from: string; to: string; amount: number }>`.\n"
                   "4. `src/split.test.ts`: zero-dependency `assertEqual` helper (no `node:assert`), test 3 people `[\"Alice\", \"Bob\", \"Cara\"]` where Alice paid `90` -> Bob and Cara each owe Alice `30`.\n"
                   "5. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/split.test.ts`.\n"
                   "6. Verify with `LC_ALL=C make check && make test`.")}

   ;; 9. C (POSIX) — Append-Only Key-Value Log Store (with ASAN/UBSAN)
   {:name :c_kv_store
    :label "C POSIX Key-Value Log Store"
    :available #(has-bin? :gcc)
    :skip_reason "gcc not installed"
    :required_files [:Makefile :include/kv.h :src/kv.c :tests/test_kv.c]
    :check_cmd "if [ -f Makefile ] && [ -f src/kv.c ] && [ -f tests/test_kv.c ]; then make check; fi"
    :verify_cmd "make clean && make check && make test"
    :task_title "Create a C append-only key-value log store with ASAN tests and Makefile"
    :task_body (.. "Create a minimal POSIX C key-value log store from scratch:\n"
                   "1. `include/kv.h` and `src/kv.c`: `int kv_set(const char *path, const char *key, const char *val);` (appends `SET key val\\n`), `int kv_del(const char *path, const char *key);` (appends `DEL key\\n`), and `int kv_get(const char *path, const char *key, char *out, size_t out_size);` (replays log, returns 1 if found and copies latest value to `out`, else 0).\n"
                   "2. `tests/test_kv.c`: tests `kv_set`, overwrite, `kv_get`, and `kv_del` on a temp file `/tmp/test_kv_store.log` and removes it afterwards.\n"
                   "3. `Makefile` (literal TAB on recipes): `check` compiles with `gcc -Wall -Wextra -Werror -fsanitize=address,undefined -Iinclude src/kv.c tests/test_kv.c -o test_kv`; `test` runs `./test_kv`; `clean` removes `test_kv`.\n"
                   "4. Verify with `LC_ALL=C make check && make test`.")}

   ;; 10. Non-Code / Docs & ADR Repository (Markdown + Link/Lint Check)
   {:name :docs_adr
    :label "Docs & ADR Markdown Repo"
    :available #(has-bin? :python3)
    :skip_reason "python3 not installed"
    :required_files [:Makefile :docs/architecture.md :docs/adr/001-storage.md]
    :check_cmd "if [ -f Makefile ] && [ -f docs/architecture.md ]; then make check; fi"
    :verify_cmd "make check && make test"
    :task_title "Create a non-code Architecture & ADR Markdown repo with link validation Makefile"
    :task_body (.. "Create a non-code documentation repository from scratch:\n"
                   "1. `docs/architecture.md`: has `# Architecture`, `## Overview`, and a valid relative Markdown link `[ADR 001](adr/001-storage.md)`.\n"
                   "2. `docs/adr/001-storage.md`: has `# ADR 001: Storage`, `## Context`, `## Decision`, and `## Consequences`.\n"
                   "3. `Makefile` (literal TAB on recipes): `check` runs a short inline `python3 -c` script that verifies every relative `[text](path.md)` link in `docs/**/*.md` points to an existing file and that `docs/adr/001-storage.md` contains `## Context`, `## Decision`, and `## Consequences`; `test` depends on `check`.\n"
                   "4. Verify with `LC_ALL=C make check && make test`.")}])
