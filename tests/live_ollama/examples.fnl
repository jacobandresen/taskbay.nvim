;; Unified catalog of all 19 from-scratch examples for `make test-live`.
;; Every example starts from an empty Git repository (README.md only, zero starter code) and is
;; built solely via Taskbay task prompt(s). Larger examples are split into 2-3 sequential tasks
;; so each runs in a fresh context window and merges into main before the next task starts.
(fn has-bin? [name] (= 1 (vim.fn.executable name)))

(fn has-sdl2? []
  (and (has-bin? :gcc) (has-bin? :pkg-config)
       (= 0 (. (: (vim.system [:pkg-config :--exists :sdl2] {:text true}) :wait 5000) :code))))

(fn check-when-ready [files ?cmd]
  (.. "if " (table.concat (vim.tbl_map #(.. "[ -f " $ " ]") files) " && ")
      "; then " (or ?cmd "make check") "; fi"))

(fn finish-step [step]
  (set step.check_cmd (or step.check_cmd (check-when-ready step.required_files)))
  step)

(fn example [spec]
  (if spec.tasks
      (set spec.tasks (vim.tbl_map finish-step spec.tasks))
      (set spec.check_cmd (or spec.check_cmd (check-when-ready spec.required_files))))
  spec)

(vim.tbl_map example
    [;; 1. C + SDL2 — Bouncing Ball & Collision Physics (3 chunked tasks)
     {:name :c_sdl2_bounce
      :label "C + SDL2 Bouncing Ball"
      :available has-sdl2?
      :skip_reason "gcc, pkg-config, or SDL2 not installed"
      :visual true
      :tasks
      [{:title "Create C ball physics header and implementation"
        :required_files [:include/physics.h :src/physics.c]
        :check_cmd "if [ -s include/physics.h ] && [ -s src/physics.c ]; then gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude -c src/physics.c -o /tmp/phys_chk.o && rm -f /tmp/phys_chk.o; fi"
        :verify_cmd "[ -s include/physics.h ] && [ -s src/physics.c ] && grep -q ball_step include/physics.h && gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude -c src/physics.c -o /tmp/phys_chk.o && rm -f /tmp/phys_chk.o"
        :body (.. "Create the pure C physics module:\n"
                  "1. `include/physics.h` (guard `PHYSICS_H`): `typedef struct { float x, y, vx, vy, r; } Ball;` and `void ball_step(Ball *b, float w, float h);`.\n"
                  "2. `src/physics.c`: implement `ball_step` adding `vx, vy` to `x, y` and bouncing off `[r, w-r]` and `[r, h-r]` by negating velocity and clamping. Compile cleanly with `-std=c11 -Wall -Wextra`.")}
       {:title "Add C unit test and Makefile for ball physics"
        :required_files [:Makefile :tests/test_physics.c]
        :verify_cmd "make clean && make check && make test"
        :body (.. "Add unit tests and Makefile for the existing `include/physics.h` and `src/physics.c`:\n"
                  "1. `tests/test_physics.c`: `#include <assert.h>`, `#include <stdio.h>`, `#include \"physics.h\"`; assert `ball_step` moves a ball and reverses `vx` when hitting the right wall (e.g. start at `x = w - r - 1` with `vx = 5`).\n"
                  "2. `Makefile` (literal TAB on recipes, no recursive make): `check` compiles `./test_physics` with `gcc -std=c11 -Wall -Wextra -Iinclude src/physics.c tests/test_physics.c -o test_physics -lm`; `test` runs `./test_physics`; `clean` removes `test_physics`.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}
       {:title "Add SDL2 bouncing ball renderer with headless PPM dump"
        :required_files [:Makefile :src/main.c]
        :verify_cmd "make clean && make check && make test"
        :visual {:bin :./bounce
                 :ldd :SDL2
                 :args1 [:--frames :1 :--dump-ppm :f1.ppm]
                 :args2 [:--frames :20 :--dump-ppm :f2.ppm]
                 :f1 :f1.ppm
                 :f2 :f2.ppm}
        :body (.. "Add the SDL2 entry point using the existing `include/physics.h` and `src/physics.c`:\n"
                  "1. First update `Makefile` (literal TAB on recipes, no recursive make): `check` builds BOTH `./bounce` (`src/main.c src/physics.c` with `$(shell pkg-config --cflags sdl2)` and `$(shell pkg-config --libs sdl2) -lm`) and `./test_physics`; `test` runs `./test_physics`; `clean` removes `bounce test_physics *.ppm`.\n"
                  "2. Create `src/main.c`: `#include <SDL.h>`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`, `#include \"physics.h\"`, 640x480 `SDL_Window` + `SDL_RENDERER_SOFTWARE`, start a `Ball` at `(100,100)` with `vx=8, vy=6, r=20`, call `ball_step(&ball, 640, 480)` each frame, support `--frames N` and `--dump-ppm <path>` (binary `P6` via `SDL_RenderReadPixels(ren, NULL, SDL_PIXELFORMAT_RGB24, pixels, 640*3)` before `SDL_RenderPresent`). Clear black `(0,0,0)` and draw a filled cyan `(0,255,255)` `SDL_Rect` centered on the ball.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     ;; 2. C + SDL2 — Conway's Game of Life (3 chunked tasks)
     {:name :c_sdl2_life
      :label "C + SDL2 Game of Life"
      :available has-sdl2?
      :skip_reason "gcc, pkg-config, or SDL2 not installed"
      :visual true
      :tasks
      [{:title "Create C Conway's Game of Life grid header and implementation"
        :required_files [:include/grid.h :src/grid.c]
        :check_cmd "if [ -s include/grid.h ] && [ -s src/grid.c ]; then gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude -c src/grid.c -o /tmp/grid_chk.o && rm -f /tmp/grid_chk.o; fi"
        :verify_cmd "[ -s include/grid.h ] && [ -s src/grid.c ] && grep -q grid_step include/grid.h && gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude -c src/grid.c -o /tmp/grid_chk.o && rm -f /tmp/grid_chk.o"
        :body (.. "Create the pure C Game of Life grid module:\n"
                  "1. `include/grid.h` (guard `LIFE_GRID_H`, NOT `GRID_H`): `#define GRID_W 32`, `#define GRID_H 24`, and `void grid_step(const unsigned char cur[GRID_H][GRID_W], unsigned char next[GRID_H][GRID_W]);`.\n"
                  "2. `src/grid.c`: implement `grid_step` with standard B3/S23 rules (for each `(y,x)`, count live 8-neighbors `dy,dx` in `-1..1` skipping `dx==0 && dy==0` and out-of-bounds; set `next[y][x] = (cur[y][x] ? (n==2 || n==3) : (n==3)) ? 1 : 0`). Compile cleanly with `-std=c11 -Wall -Wextra`.")}
       {:title "Add C unit test and Makefile for Game of Life grid"
        :required_files [:Makefile :tests/test_grid.c]
        :verify_cmd "make clean && make check && make test"
        :body (.. "Add unit tests and Makefile for the existing `include/grid.h` and `src/grid.c`:\n"
                  "1. `tests/test_grid.c`: `#include <assert.h>`, `#include <stdio.h>`, `#include \"grid.h\"`; declare `unsigned char cur[GRID_H][GRID_W] = {0}, next[GRID_H][GRID_W] = {0};`, seed a horizontal 3-cell blinker at row 5 cols 4..6, call `grid_step(cur, next)`, and assert it becomes a vertical blinker at rows 4..6 col 5.\n"
                  "2. `Makefile` (literal TAB on recipes, no recursive make): `check` builds `./test_grid` from `src/grid.c tests/test_grid.c` with `-std=c11 -Wall -Wextra -Iinclude`; `test` runs `./test_grid`; `clean` removes `test_grid`.\n"
                  "3. Run `LC_ALL=C make check && make test` and fix any bug in `src/grid.c` if a test fails.")}
       {:title "Add SDL2 Game of Life renderer with headless PPM dump"
        :required_files [:Makefile :src/main.c]
        :verify_cmd "make clean && make check && make test"
        :visual {:bin :./life
                 :ldd :SDL2
                 :args1 [:--frames :1 :--dump-ppm :f1.ppm]
                 :args2 [:--frames :10 :--dump-ppm :f2.ppm]
                 :f1 :f1.ppm
                 :f2 :f2.ppm}
        :body (.. "Add the SDL2 entry point using the existing `include/grid.h` and `src/grid.c` (do not modify `include/grid.h` or `src/grid.c`):\n"
                  "1. First rewrite `Makefile` with `write` (literal TAB on recipes, no recursive make): `check` compiles BOTH `./life` (`$(CC) $(CFLAGS) src/main.c src/grid.c -o life $(LDFLAGS)`) and `./test_grid` (`$(CC) $(CFLAGS) src/grid.c tests/test_grid.c -o test_grid $(LDFLAGS)`) where `CFLAGS := -std=c11 -Wall -Wextra -Iinclude $(shell pkg-config --cflags sdl2)` and `LDFLAGS := $(shell pkg-config --libs sdl2)`; `test` runs `./test_grid`; `clean` removes `life test_grid *.ppm`.\n"
                  "2. Create `src/main.c`: `#include <SDL.h>`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`, `#include \"grid.h\"`, 640x480 `SDL_Window` + `SDL_RENDERER_SOFTWARE`, declare `unsigned char cur[GRID_H][GRID_W] = {0}, next[GRID_H][GRID_W] = {0};`, seed a glider + blinker in `cur`, call `grid_step(cur, next)` and `memcpy(cur, next, sizeof(cur))` each frame, draw live cells as 20x20 bright green `(0,255,0)` `SDL_RenderFillRect` on black `(0,0,0)`. Support `--frames N` and `--dump-ppm <path>` (on the last frame `f == frames - 1`, binary `P6` via `SDL_RenderReadPixels` before `SDL_RenderPresent`).\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     ;; 3. C + SDL2 — Spinning 3D Wireframe Cube (2 chunked tasks: compile -> verify headless PPM motion)
     {:name :c_sdl2_cube
      :label "C + SDL2 Spinning 3D Cube"
      :available has-sdl2?
      :skip_reason "gcc, pkg-config, or SDL2 not installed"
      :visual true
      :tasks
      [{:title "Create C + SDL2 spinning 3D cube main.c and Makefile"
        :required_files [:Makefile :main.c]
        :check_cmd "if [ -s Makefile ] && [ -s main.c ]; then make; fi"
        :verify_cmd "make clean && make"
        :body (.. "Create `Makefile` and `main.c` in the repository root:\n"
                  "1. `Makefile` (literal TAB on recipe lines): default target `cube: main.c` runs `gcc -Wall -Wextra $(shell pkg-config --cflags sdl2) main.c -o cube $(shell pkg-config --libs sdl2) -lm`; `clean:` runs `rm -f cube frame1.ppm frame20.ppm`.\n"
                  "2. `main.c`: `#include <SDL.h>`, `<math.h>`, `<stdio.h>`, `<stdlib.h>`, `<string.h>`. Use `SDL_RENDERER_SOFTWARE` (640x480). Parse `--frames N` (render N frames and exit 0 when N > 0) and `--dump-ppm <path>` (on the last frame `f == frames - 1`, allocate `unsigned char *pixels = malloc(640 * 480 * 3)`, call `SDL_RenderReadPixels(ren, NULL, SDL_PIXELFORMAT_RGB24, pixels, 640 * 3)` before `SDL_RenderPresent`, write binary `P6` header + pixels). Rotate a unit 3D cube (`vertices[8][3]`, `edges[12][2]`) around X and Y (`angle = f * 0.08f`), perspective-project (`scale = 300.0f / (z + 4.0f)`, centered at `(320, 240)`), clear black `(0,0,0)`, set draw color cyan `(0,255,255)`, draw all 12 edges with `SDL_RenderDrawLine`.\n"
                  "3. Run `LC_ALL=C make clean && make`.")}
       {:title "Verify headless SDL2 cube PPM output and motion"
        :required_files [:Makefile :main.c]
        :check_cmd "make"
        :verify_cmd "make clean && make"
        :visual {:bin :./cube
                 :ldd :SDL2
                 :args1 [:--frames :1 :--dump-ppm :frame1.ppm]
                 :args2 [:--frames :20 :--dump-ppm :frame20.ppm]
                 :f1 :frame1.ppm
                 :f2 :frame20.ppm}
        :body (.. "Verify the existing `main.c` and `Makefile` render a visible rotating cyan cube headlessly:\n"
                  "1. Run `LC_ALL=C make clean && make` and `SDL_VIDEODRIVER=dummy ./cube --frames 1 --dump-ppm frame1.ppm && SDL_VIDEODRIVER=dummy ./cube --frames 20 --dump-ppm frame20.ppm`.\n"
                  "2. Ensure both `frame1.ppm` and `frame20.ppm` are valid 640x480 `P6` images, non-blank (cyan lines on black), and differ between frame 1 and frame 20 (`cmp` reports them different). Fix any bug in `main.c` or `Makefile` if needed.")}]}

     ;; 4. Rust — Mini Expression Evaluator
     {:name :rust_calc
      :label "Rust Expression Evaluator"
      :available #(has-bin? :cargo)
      :skip_reason "cargo not installed"
      :tasks
      [{:title "Create zero-dependency Rust calc crate and eval function"
        :required_files [:Makefile :Cargo.toml :src/lib.rs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline Rust library crate:\n"
                  "1. `Cargo.toml`: package `name = \"calc\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no dependencies).\n"
                  "2. `src/lib.rs`: `pub fn eval(input: &str) -> Result<i64, String>` supporting integers, `+`, `-`, `*`, `/` with standard precedence and parentheses, returning `Err` on division by zero or invalid syntax.\n"
                  "3. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                  "4. Run `LC_ALL=C make check`.")}
       {:title "Add integration tests for calc::eval"
        :required_files [:tests/eval_test.rs]
        :verify_cmd "make check && make test"
        :body (.. "Add `tests/eval_test.rs` importing `use calc::eval;` with `#[test]` cases verifying:\n"
                  "- `eval(\"2 + 3 * 4\") == Ok(14)`\n"
                  "- `eval(\"(2 + 3) * 4\") == Ok(20)`\n"
                  "- `eval(\"10 / 0\").is_err()`\n"
                  "Run `LC_ALL=C make check && make test` and fix any bug in `src/lib.rs` if a test fails.")}]}

     ;; 5. Rust — Markdown Task & Tag Indexer
     {:name :rust_md_index
      :label "Rust Markdown Tag Indexer"
      :available #(has-bin? :cargo)
      :skip_reason "cargo not installed"
      :tasks
      [{:title "Create zero-dependency Rust mdindex crate and parser"
        :required_files [:Makefile :Cargo.toml :src/lib.rs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline Rust library crate:\n"
                  "1. `Cargo.toml`: package `name = \"mdindex\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no dependencies).\n"
                  "2. `src/lib.rs`: `#[derive(Debug, Clone, PartialEq, Eq)] pub struct Entry { pub title: String, pub tags: Vec<String> }`, `pub fn parse_entry(md: &str) -> Entry` (extracts first `# Heading` as title and `#word` tags from body lines), and `pub fn filter_by_tag<'a>(entries: &'a [Entry], tag: &str) -> Vec<&'a Entry>`.\n"
                  "3. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                  "4. Run `LC_ALL=C make check`.")}
       {:title "Add integration tests for mdindex"
        :required_files [:tests/indexer_test.rs]
        :verify_cmd "make check && make test"
        :body (.. "Add `tests/indexer_test.rs` importing `use mdindex::*;` with `#[test]` cases parsing two sample Markdown documents and verifying `filter_by_tag` returns only matching entries.\n"
                  "Run `LC_ALL=C make check && make test` and fix any issue if a test fails.")}]}

     ;; 6. .NET (C#) — Unit-Safe Currency & Tax Ledger
     {:name :dotnet_money
      :label ".NET (C#) Currency & Tax Ledger"
      :available #(has-bin? :dotnet)
      :skip_reason "dotnet SDK not installed"
      :required_files [:Makefile :App.csproj :Program.cs :src/Money.cs :tests/MoneyTests.cs]
      :verify_cmd "make check && make test"
      :task_title "Create an offline .NET C# currency and VAT calculator with tests"
      :task_body (.. "Create a zero-dependency offline .NET 11 C# console project from scratch:\n"
                     "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `OutputType` `Exe`, `TargetFramework` `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                     "2. `src/Money.cs` (`namespace App;`): immutable `public readonly record struct Money(long Cents, string Currency)` with `Add(Money other)` (throws `InvalidOperationException` on currency mismatch) and `WithVat(int percent)` returning `new Money(Cents + (Cents * percent + 50) / 100, Currency)`.\n"
                     "3. `tests/MoneyTests.cs` (`namespace App;`): `public static class MoneyTests { public static void Run() ... }` using plain `if (...) throw new Exception(...)` (NO Xunit/NUnit/Assert) asserting addition, 25% VAT (`1000` -> `1250`), and currency mismatch throwing `InvalidOperationException`.\n"
                     "4. `Program.cs`: calls `App.MoneyTests.Run(); Console.WriteLine(\"DOTNET_MONEY_OK\");`.\n"
                     "5. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                     "6. Run `LC_ALL=C make check && make test`.")}

     ;; 7. .NET (C#) — In-Memory Kanban Board Engine
     {:name :dotnet_kanban
      :label ".NET (C#) Kanban Board Engine"
      :available #(has-bin? :dotnet)
      :skip_reason "dotnet SDK not installed"
      :tasks
      [{:title "Create offline .NET Kanban Board project and Board class"
        :required_files [:Makefile :App.csproj :Program.cs :src/Board.cs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline .NET 11 C# console project:\n"
                  "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `OutputType` `Exe`, `TargetFramework` `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                  "2. `src/Board.cs` (`namespace App;`): `public enum Column { Todo, Doing, Done }`, `public record Card(int Id, string Title, Column Column)`, and `public class Board(int wipLimit)` with `Add(string title)` (starts in `Todo`, returns `Card`), `Move(int id, Column to)` (throws `InvalidOperationException` if moving into `Doing` would exceed `wipLimit`), and `Count(Column col)`.\n"
                  "3. `Program.cs`: `Console.WriteLine(\"READY\");`.\n"
                  "4. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                  "5. Run `LC_ALL=C make check`.")}
       {:title "Add Kanban Board tests and wire Program.cs"
        :required_files [:tests/BoardTests.cs :Program.cs]
        :verify_cmd "make check && make test"
        :body (.. "Add self-contained tests (NO Xunit/NUnit/Assert):\n"
                  "1. `tests/BoardTests.cs` (`namespace App;`): `public static class BoardTests { public static void Run() ... }` using plain `if (...) throw new Exception(...)` asserting cards move `Todo -> Doing -> Done` and exceeding `wipLimit` throws `InvalidOperationException`.\n"
                  "2. Update `Program.cs` to call `App.BoardTests.Run(); Console.WriteLine(\"DOTNET_KANBAN_OK\");`.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     ;; 8. TypeScript (Web App) — Analog Clock Geometry & SVG Renderer
     {:name :ts_clock
      :label "TypeScript Web Clock"
      :available #(and (has-bin? :node) (has-bin? :tsc))
      :skip_reason "node or tsc not installed"
      :tasks
      [{:title "Create strict TypeScript clock module, tsconfig, index.html, and Makefile"
        :required_files [:Makefile :tsconfig.json :index.html :src/clock.ts]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency strict TypeScript web clock module:\n"
                  "1. `tsconfig.json`: `compilerOptions` has `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`; top-level `\"include\": [\"src/**/*.ts\"]`.\n"
                  "2. `index.html`: minimal HTML5 shell with `<div id=\"clock\"></div>` and `<script type=\"module\" src=\"./src/clock.ts\"></script>`.\n"
                  "3. `src/clock.ts`: export `handAngles(hours: number, minutes: number): { hourDeg: number; minuteDeg: number }` (`minuteDeg = (minutes % 60) * 6`, `hourDeg = ((hours % 12) + (minutes % 60) / 60) * 30`) and `renderClockSvg(hours: number, minutes: number): string` returning an `<svg>` string containing two `<line>` elements.\n"
                  "4. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/clock.test.ts`.\n"
                  "5. Run `LC_ALL=C make check`.")}
       {:title "Add zero-dependency tests for src/clock.ts"
        :required_files [:src/clock.test.ts]
        :verify_cmd "make check && make test"
        :body (.. "Create `src/clock.test.ts` importing `handAngles` and `renderClockSvg` from `./clock.ts`:\n"
                  "- Write a 3-line `assertEqual<T>(actual: T, expected: T, label: string): void` helper (NO `node:assert`, NO Jest/Mocha globals).\n"
                  "- Assert `handAngles(3, 0)` is `{ hourDeg: 90, minuteDeg: 0 }`, `handAngles(6, 30)` is `{ hourDeg: 195, minuteDeg: 180 }`, and `renderClockSvg(3, 0)` contains `<svg` and `<line`.\n"
                  "- Run `LC_ALL=C make check && make test`.")}]}

     ;; 9. TypeScript (Web App) — Offline Expense Splitter
     {:name :ts_splitter
      :label "TypeScript Expense Splitter"
      :available #(and (has-bin? :node) (has-bin? :tsc))
      :skip_reason "node or tsc not installed"
      :tasks
      [{:title "Create strict TypeScript expense splitter module, tsconfig, index.html, and Makefile"
        :required_files [:Makefile :tsconfig.json :index.html :src/split.ts]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency strict TypeScript expense splitter:\n"
                  "1. `tsconfig.json`: `compilerOptions` has `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`; top-level `\"include\": [\"src/**/*.ts\"]`.\n"
                  "2. `index.html`: minimal HTML5 shell loading `./src/split.ts`.\n"
                  "3. `src/split.ts`: export `interface Expense { payer: string; amount: number }`, `export function balances(people: string[], expenses: Expense[]): Record<string, number>` (initialize every person in `people` to `0`, add their paid amounts, and subtract `total / people.length` from every person), and `export function settle(bal: Record<string, number>): Array<{ from: string; to: string; amount: number }>`.\n"
                  "4. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/split.test.ts`.\n"
                  "5. Run `LC_ALL=C make check`.")}
       {:title "Add zero-dependency tests for src/split.ts"
        :required_files [:src/split.test.ts]
        :verify_cmd "make check && make test"
        :body (.. "Create `src/split.test.ts` importing `balances` and `settle` from `./split.ts`:\n"
                  "- Write a 3-line `assertEqual<T>(actual: T, expected: T, label: string): void` helper (NO `node:assert`, NO Jest/Mocha globals).\n"
                  "- Test `[\"Alice\", \"Bob\", \"Cara\"]` where Alice paid `90` -> Bob and Cara each owe Alice `30`.\n"
                  "- Run `LC_ALL=C make check && make test`.")}]}

     ;; 10. C (POSIX) — Append-Only Key-Value Log Store
     {:name :c_kv_store
      :label "C POSIX Key-Value Log Store"
      :available #(has-bin? :gcc)
      :skip_reason "gcc not installed"
      :tasks
      [{:title "Create C append-only key-value log store header and implementation"
        :required_files [:include/kv.h :src/kv.c]
        :check_cmd "if [ -s include/kv.h ] && [ -s src/kv.c ]; then gcc -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -Wmissing-prototypes -Iinclude -c src/kv.c -o /tmp/kv_chk.o && rm -f /tmp/kv_chk.o; fi"
        :verify_cmd "[ -s include/kv.h ] && [ -s src/kv.c ] && grep -q kv_get include/kv.h && grep -q kv_set src/kv.c && grep -q kv_del src/kv.c && grep -q kv_get src/kv.c && gcc -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -Wmissing-prototypes -Iinclude -c src/kv.c -o /tmp/kv_chk.o && rm -f /tmp/kv_chk.o"
        :body (.. "Create the C key-value log store library:\n"
                  "1. `include/kv.h` (guard `KV_H`, `#include <stddef.h>`): declare `int kv_set(const char *path, const char *key, const char *val);`, `int kv_del(const char *path, const char *key);`, and `int kv_get(const char *path, const char *key, char *out, size_t out_size);`.\n"
                  "2. `src/kv.c`: `kv_set` appends `SET %s %s\\n` via `fopen(path, \"a\")` + `fprintf`, `kv_del` appends `DEL %s\\n` via `fopen(path, \"a\")` + `fprintf`, `kv_get` replays the ENTIRE log to EOF (never `break` early, so later `SET`/`DEL` lines override earlier ones) with `fopen`/`fgets` and `sscanf` (`SET %63s %127s` / `DEL %63s`) and returns 1 (copying latest value into `out` via `snprintf`) if found, else 0. Compile cleanly with `-std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror`.")}
       {:title "Add ASAN tests and Makefile for C key-value store"
        :required_files [:Makefile :tests/test_kv.c]
        :verify_cmd "make clean && make check && make test"
        :body (.. "Add tests and Makefile for the existing `include/kv.h` and `src/kv.c`:\n"
                  "1. `tests/test_kv.c`: `#include <assert.h>`, `#include <stdio.h>`, `#include <string.h>`, `#include \"kv.h\"`; call `remove(\"/tmp/test_kv_store.log\");` (ignoring its return value) to start clean, test `kv_set`, overwrite, `kv_get`, and `kv_del` on `/tmp/test_kv_store.log`, then `remove(\"/tmp/test_kv_store.log\");`.\n"
                  "2. `Makefile` (literal TAB on recipes): `check` compiles with `gcc -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -fsanitize=address,undefined -Iinclude src/kv.c tests/test_kv.c -o test_kv`; `test` runs `./test_kv`; `clean` removes `test_kv`.\n"
                  "3. Run `LC_ALL=C make check && make test` and fix any bug in `src/kv.c` if a test fails.")}]}

     ;; 11. Non-Code / Docs & ADR Repository
     {:name :docs_adr
      :label "Docs & ADR Markdown Repo"
      :available #(has-bin? :python3)
      :skip_reason "python3 not installed"
      :required_files [:Makefile :check_docs.py :docs/architecture.md :docs/adr/001-storage.md]
      :verify_cmd "make check && make test"
      :task_title "Create a non-code Architecture & ADR Markdown repo with link validation Makefile"
      :task_body (.. "Create a non-code documentation repository from scratch:\n"
                     "1. `docs/architecture.md`: has `# Architecture`, `## Overview`, and a valid relative Markdown link `[ADR 001](adr/001-storage.md)`.\n"
                     "2. `docs/adr/001-storage.md`: has `# ADR 001: Storage`, `## Context`, `## Decision`, and `## Consequences`.\n"
                     "3. `check_docs.py`: small Python 3 script that verifies `docs/architecture.md` links to `adr/001-storage.md` (and that every referenced `.md` file exists) and that `docs/adr/001-storage.md` contains `## Context`, `## Decision`, and `## Consequences`.\n"
                     "4. `Makefile` (literal TAB on recipes): `check` runs `python3 check_docs.py`; `test` depends on `check`.\n"
                     "5. Run `LC_ALL=C make check && make test`.")}

     ;; 12. C (C11 + ASAN/UBSAN) — Heap-Allocated Ring Buffer
     {:name :c_ringbuf
      :label "C11 Ring Buffer (ASAN/UBSAN)"
      :available #(has-bin? :gcc)
      :skip_reason "gcc not installed"
      :tasks
      [{:title "Create C11 ring buffer header and implementation"
        :required_files [:include/ringbuf.h :src/ringbuf.c]
        :check_cmd "if [ -s include/ringbuf.h ] && [ -s src/ringbuf.c ]; then gcc -std=c11 -Wall -Wextra -Werror -Wmissing-prototypes -Iinclude -c src/ringbuf.c -o /tmp/rb_chk.o && rm -f /tmp/rb_chk.o; fi"
        :verify_cmd "[ -s include/ringbuf.h ] && [ -s src/ringbuf.c ] && grep -q ringbuf_new include/ringbuf.h && gcc -std=c11 -Wall -Wextra -Werror -Wmissing-prototypes -Iinclude -c src/ringbuf.c -o /tmp/rb_chk.o && rm -f /tmp/rb_chk.o"
        :body (.. "Create a C11 heap-allocated ring buffer library:\n"
                  "1. `include/ringbuf.h` (guard `RINGBUF_H`, `#include <stddef.h>`): `typedef struct { int *data; size_t cap, head, len; } RingBuf;`, `RingBuf *ringbuf_new(size_t cap)`, `void ringbuf_free(RingBuf *rb)`, `int ringbuf_push(RingBuf *rb, int val)`, `int ringbuf_pop(RingBuf *rb, int *out)`.\n"
                  "2. `src/ringbuf.c`: implement all 4 functions cleanly (`ringbuf_new` returns NULL on `cap == 0` or alloc failure; `ringbuf_push` writes at `(head + len) % cap` and returns 1 or 0 if NULL/full; `ringbuf_pop` reads `data[head]`, advances `head = (head + 1) % cap`, and returns 1 or 0 if NULL/empty). Compile cleanly with `-std=c11 -Wall -Wextra -Werror`.")}
       {:title "Add ASAN unit tests and Makefile for C11 ring buffer"
        :required_files [:Makefile :tests/test_ringbuf.c]
        :verify_cmd "make clean && make check && make test"
        :body (.. "Add tests and Makefile for `include/ringbuf.h` and `src/ringbuf.c`:\n"
                  "1. `tests/test_ringbuf.c`: `#include <assert.h>`, `#include <stdio.h>`, `#include \"ringbuf.h\"`; allocate `RingBuf *rb = ringbuf_new(2)`, assert pushing 10 & 20 returns 1, full push returns 0, popping 10 returns 1, pushing 30 (wrap-around) returns 1, popping 20 & 30 returns 1, empty pop returns 0, then `ringbuf_free(rb)`.\n"
                  "2. `Makefile` (literal TAB on recipes): `check` compiles with `gcc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -Iinclude src/ringbuf.c tests/test_ringbuf.c -o test_ringbuf`; `test` runs `./test_ringbuf`; `clean` removes `test_ringbuf`.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     ;; 13. Rust — Key-Value Config Parser
     {:name :rust_kv
      :label "Rust Key-Value Config Parser"
      :available #(has-bin? :cargo)
      :skip_reason "cargo not installed"
      :tasks
      [{:title "Create zero-dependency Rust kvcfg crate and parser"
        :required_files [:Makefile :Cargo.toml :src/lib.rs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline Rust library crate:\n"
                  "1. `Cargo.toml`: package `name = \"kvcfg\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no dependencies).\n"
                  "2. `src/lib.rs`: `pub fn parse_line(line: &str) -> Result<(&str, &str), String>` (splits on first `=`, trims key/val, rejects missing `=` or empty key), `pub fn parse_all(input: &str) -> Result<std::collections::BTreeMap<String, String>, String>` (skips blank and `#` comment lines), and `pub fn get_u16(map: &std::collections::BTreeMap<String, String>, key: &str) -> Result<u16, String>`.\n"
                  "3. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                  "4. Run `LC_ALL=C make check`.")}
       {:title "Add integration tests for kvcfg"
        :required_files [:tests/kv_test.rs]
        :verify_cmd "make check && make test"
        :body (.. "Add `tests/kv_test.rs` importing `use kvcfg::*;` with `#[test]` cases verifying valid `key=value` lines, `#` comments, `get_u16(&cfg, \"port\") == Ok(8080)`, and `Err` on missing or non-numeric values.\n"
                  "Run `LC_ALL=C make check && make test`.")}]}

     ;; 14. .NET (C#) — Stateful Inventory Domain Model
     {:name :dotnet_inventory
      :label ".NET (C#) Inventory Domain"
      :available #(has-bin? :dotnet)
      :skip_reason "dotnet SDK not installed"
      :tasks
      [{:title "Create offline .NET Inventory project and Inventory class"
        :required_files [:Makefile :App.csproj :Program.cs :src/Inventory.cs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline .NET 11 C# console project:\n"
                  "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `OutputType` `Exe`, `TargetFramework` `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                  "2. `src/Inventory.cs` (`namespace App;`): `public sealed class Inventory` with `Add(string sku, int qty)` (validates non-blank sku and `qty > 0`), `Quantity(string sku)` (returns 0 if missing), and `Take(string sku, int qty)` (throws `ArgumentOutOfRangeException` if `qty <= 0` and `InvalidOperationException` if `Quantity(sku) < qty`).\n"
                  "3. `Program.cs`: `Console.WriteLine(\"READY\");`.\n"
                  "4. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                  "5. Run `LC_ALL=C make check`.")}
       {:title "Add Inventory tests in Tests/InventoryTests.cs and wire Program.cs"
        :required_files [:Tests/InventoryTests.cs :Program.cs]
        :verify_cmd "make check && make test"
        :body (.. "Add self-contained tests (NO Xunit/NUnit/Assert):\n"
                  "1. `Tests/InventoryTests.cs` (`namespace App;`): `public static class InventoryTests { public static void Run() ... }` using plain `if (...) throw new Exception(...)` asserting `Add`, `Take`, `Quantity`, and insufficient stock throwing `InvalidOperationException`.\n"
                  "2. Update `Program.cs` to call `App.InventoryTests.Run(); Console.WriteLine(\"DOTNET_INVENTORY_OK\");`.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     ;; 15. TypeScript — Discriminated-Union Port & Integer Parser
     {:name :ts_parser
      :label "TypeScript Union Parser"
      :available #(and (has-bin? :node) (has-bin? :tsc))
      :skip_reason "node or tsc not installed"
      :required_files [:Makefile :tsconfig.json :src/parser.ts :src/__tests__/parser.test.ts]
      :verify_cmd "make check && make test"
      :task_title "Create a strict TypeScript discriminated-union integer and port parser"
      :task_body (.. "Create a zero-dependency strict TypeScript project from scratch:\n"
                     "1. `tsconfig.json`: `compilerOptions` has `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`; top-level `\"include\": [\"src/**/*.ts\"]`.\n"
                     "2. `src/parser.ts`: export `type ParseResult<T> = { ok: true; value: T } | { ok: false; error: string }`, `export function parsePositiveInt(raw: string): ParseResult<number>` (base-10 digits > 0), and `export function parsePort(raw: string): ParseResult<number>` (1..65535).\n"
                     "3. `src/__tests__/parser.test.ts`: import from `../parser.ts`, 3-line `assertEqual` helper (NO `node:assert`, NO Jest/Mocha globals), test `parsePositiveInt(\" 42 \")`, `parsePositiveInt(\"0\")`, `parsePort(\"8080\")`, and `parsePort(\"70000\")`.\n"
                     "4. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/__tests__/parser.test.ts`.\n"
                     "5. Run `LC_ALL=C make check && make test`.")}

     ;; 16-19. :TaskbayLive workflow examples (from scratch + 3-pane layout, F7 pause/resume, error guard)
     {:name :c_sdl2
      :label "Live C + SDL2"
      :available has-sdl2?
      :skip_reason "gcc, pkg-config, or SDL2 not installed"
      :live_checks {:impl_file :src/rect_math.c
                    :test_file :tests/test_rect_math.c
                    :manual_comment "// manual edit verified in C + SDL2"
                    :broken_line "int broken_c_syntax( { return ;"}
      :tasks
      [{:title "Create C + SDL2 rect_contains_point header and implementation"
        :required_files [:include/rect_math.h :src/rect_math.c]
        :check_cmd "if [ -s include/rect_math.h ] && [ -s src/rect_math.c ]; then gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude $(pkg-config --cflags sdl2) -c src/rect_math.c -o /tmp/rm_chk.o && rm -f /tmp/rm_chk.o; fi"
        :verify_cmd "[ -s include/rect_math.h ] && [ -s src/rect_math.c ] && grep -q rect_contains_point include/rect_math.h && gcc -std=c11 -Wall -Wextra -Wmissing-prototypes -Iinclude $(pkg-config --cflags sdl2) -c src/rect_math.c -o /tmp/rm_chk.o && rm -f /tmp/rm_chk.o"
        :body (.. "Create the C + SDL2 rect_math module:\n"
                  "1. `include/rect_math.h` (guard `RECT_MATH_H`, `#include <SDL.h>`): declare `int rect_contains_point(const SDL_Rect *r, const SDL_Point *p);`.\n"
                  "2. `src/rect_math.c`: implement `rect_contains_point` returning 0 if `r` or `p` is NULL, else `SDL_PointInRect(p, r) ? 1 : 0`.")}
       {:title "Add unit tests and Makefile for rect_math"
        :required_files [:Makefile :tests/test_rect_math.c]
        :verify_cmd "make check && make test"
        :body (.. "Add unit tests and Makefile for the existing `include/rect_math.h` and `src/rect_math.c`:\n"
                  "1. `tests/test_rect_math.c`: `#include <assert.h>`, `#include <stdio.h>`, `#include \"rect_math.h\"`; assert a point inside a rect returns 1 and outside returns 0.\n"
                  "2. `Makefile` (literal TAB on recipes, no recursive make): `check` compiles `./test_rect_math` with `gcc -std=c11 -Wall -Wextra -Iinclude $(shell pkg-config --cflags sdl2) src/rect_math.c tests/test_rect_math.c -o test_rect_math $(shell pkg-config --libs sdl2)`; `test` runs `./test_rect_math`.\n"
                  "3. Run `LC_ALL=C make check && make test`.")}]}

     {:name :dotnet_csharp
      :label "Live .NET (C#)"
      :available #(has-bin? :dotnet)
      :skip_reason "dotnet SDK not installed"
      :required_files [:Makefile :App.csproj :Program.cs :src/Ledger.cs :tests/test_Ledger.cs]
      :verify_cmd "make check && make test"
      :live_checks {:impl_file :src/Ledger.cs
                    :test_file :tests/test_Ledger.cs
                    :manual_comment "// manual edit verified in C#"
                    :broken_line "public static class BrokenSyntax { int x = ; }"}
      :task_title "Create offline .NET C# Ledger module and tests from scratch"
      :task_body (.. "Create a zero-dependency offline .NET 11 C# console project from scratch:\n"
                     "1. `App.csproj`: SDK-style `Microsoft.NET.Sdk`, `OutputType` `Exe`, `TargetFramework` `net11.0`, `ImplicitUsings` `enable`, `Nullable` `enable`.\n"
                     "2. `src/Ledger.cs` (`namespace App;`): `public static class Ledger` with `Total(IEnumerable<int> amounts)` and `BalanceAfterFee(IEnumerable<int> amounts, int fee)` returning `Total(amounts) - fee`.\n"
                     "3. `tests/test_Ledger.cs` (`namespace App;`): `public static class LedgerTests { public static void Run() ... }` using plain `if (...) throw new Exception(...)` (NO Xunit/NUnit/Assert) asserting `Ledger.BalanceAfterFee(new[] { 50, 25 }, 10) == 65`.\n"
                     "4. `Program.cs`: calls `App.LedgerTests.Run(); Console.WriteLine(\"OK\");`.\n"
                     "5. `Makefile` (literal TAB on recipes): `check` runs `dotnet build --nologo -v quiet`; `test` runs `dotnet run --nologo`.\n"
                     "6. Run `LC_ALL=C make check && make test`.")}

     {:name :ts_webapp
      :label "Live TypeScript Web"
      :available #(and (has-bin? :node) (has-bin? :tsc))
      :skip_reason "node or tsc not installed"
      :live_checks {:impl_file :src/todo.ts
                    :test_file :src/todo.test.ts
                    :manual_comment "// manual edit verified in TypeScript"
                    :broken_line "export const brokenTs: number = \"not-a-number\";"}
      :tasks
      [{:title "Create strict TypeScript todo module, tsconfig, and Makefile"
        :required_files [:Makefile :tsconfig.json :src/todo.ts]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency strict TypeScript todo module:\n"
                  "1. `tsconfig.json`: `compilerOptions` has `target: ES2022`, `lib: [\"ES2022\", \"DOM\"]`, `module: ESNext`, `moduleResolution: bundler`, `allowImportingTsExtensions: true`, `strict: true`, `noEmit: true`; top-level `\"include\": [\"src/**/*.ts\"]`.\n"
                  "2. `src/todo.ts`: export `interface TodoItem { id: number; title: string; done: boolean }` and `export function toggleTodo(items: TodoItem[], id: number): TodoItem[]` returning a new array with the matching item's `done` flipped.\n"
                  "3. `Makefile` (literal TAB on recipes): `check` runs `tsc --noEmit`; `test` runs `tsc --noEmit && node src/todo.test.ts`.\n"
                  "4. Run `LC_ALL=C make check`.")}
       {:title "Add zero-dependency tests for src/todo.ts"
        :required_files [:src/todo.test.ts]
        :verify_cmd "make check && make test"
        :body (.. "Create `src/todo.test.ts` importing `toggleTodo` from `./todo.ts`:\n"
                  "- Write a plain `function assertEqual<T>(actual: T, expected: T, label: string): void` helper (NO `node:assert`, NO Jest/Mocha globals).\n"
                  "- Assert toggling item 1 sets `done` to `true`.\n"
                  "- Run `LC_ALL=C make check && make test`.")}]}

     {:name :rust
      :label "Live Rust"
      :available #(has-bin? :cargo)
      :skip_reason "cargo not installed"
      :live_checks {:impl_file :src/lib.rs
                    :test_file :tests/lib_test.rs
                    :manual_comment "// manual edit verified in Rust"
                    :broken_line "pub fn broken_rust( -> i32 { }"}
      :tasks
      [{:title "Create zero-dependency Rust lerp crate and lerp_i32 function"
        :required_files [:Makefile :Cargo.toml :src/lib.rs]
        :verify_cmd "make check"
        :body (.. "Create a zero-dependency offline Rust library crate:\n"
                  "1. `Cargo.toml`: package `name = \"lerp\"`, `version = \"0.1.0\"`, `edition = \"2021\"` (no dependencies).\n"
                  "2. `src/lib.rs`: `pub fn lerp_i32(a: i32, b: i32, t_percent: i32) -> i32` clamping `t_percent` with `t_percent.clamp(0, 100)` and returning `a + ((b - a) * t) / 100`.\n"
                  "3. `Makefile` (literal TAB on recipes): `check` runs `cargo test --no-run --offline --quiet`; `test` runs `cargo test --offline --quiet`.\n"
                  "4. Run `LC_ALL=C make check`.")}
       {:title "Add integration tests for lerp::lerp_i32"
        :required_files [:tests/lib_test.rs]
        :verify_cmd "make check && make test"
        :body (.. "Add `tests/lib_test.rs` importing `use lerp::lerp_i32;` with `#[test]` verifying `lerp_i32(0, 100, 50) == 50` and `lerp_i32(0, 100, 150) == 100`.\n"
                  "Run `LC_ALL=C make check && make test`.")}]}])
