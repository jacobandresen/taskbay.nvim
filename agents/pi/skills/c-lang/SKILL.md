---
name: c-lang
description: Write, compile, and test general C / POSIX C libraries, CLIs, and data structures with gcc, sanitizers, and a Makefile. Use for any C project or .c/.h file.
---

# C + Makefile Guide

## Project Layout & Makefile

- Headers in `include/<mod>.h` with `#ifndef <MOD>_H` / `#define <MOD>_H` / `#endif` include guards.
- Sources in `src/<mod>.c`, tests in `tests/test_<mod>.c`.
- Makefile: targets and variables at column 1 (no leading spaces); ONLY recipe lines indented with a single literal TAB.

```makefile
CC ?= gcc
CFLAGS := -std=c11 -Wall -Wextra -Werror -Iinclude

.PHONY: check test clean

check:
	$(CC) $(CFLAGS) -fsanitize=address,undefined src/mod.c tests/test_mod.c -o test_mod

test: check
	./test_mod

clean:
	rm -f test_mod
```

## Safe, Warning-Free C Rules

- NEVER use `#` for comments in C files (use `//` or `/* */`), and use C casts `(int)x` — never C++ syntax like `static_cast<int>(x)`.
- Check `NULL` after `malloc`, `calloc`, `realloc`, and `fopen`; `free`/`fclose` on every exit path.
- Prefer `snprintf(buf, sizeof(buf), ...)` over `strcpy`/`sprintf`; ensure NUL termination and check buffer sizes.
- Under `-std=c11`, POSIX functions (`strdup`, `strndup`, `strtok_r`, `getline`) are hidden unless `#define _POSIX_C_SOURCE 200809L` appears before all `#include` lines (or stick to ISO C11 `fgets`/`strchr`/`sscanf`).
- Use `size_t` for counts/sizes and cast positive `ssize_t` (e.g. `read()`/`getline()`) to `(size_t)` before comparing with `size_t` so `-Werror=sign-compare` stays clean.
- Both `src/<mod>.c` and `tests/test_<mod>.c` always `#include "<mod>.h"` (NEVER `#include "include/<mod>.h"` or `#include "<mod>.c"`, because `-Iinclude` is passed to `$(CC)`). Tests use standard `<assert.h>` and `<stdio.h>` (no third-party test frameworks, and never `#include <sanitizer/...>` — `-fsanitize=address,undefined` is a compiler/linker flag only); remove any unused `static` functions or variables so `-Werror` passes.
- Match `printf` format specifiers (`%zu`, `%ld`, `%d`), and silence intentional unused parameters with `(void)param;`.
- Never invoke `make` / `$(MAKE)` recursively inside a Makefile recipe — run `$(CC)` and test binaries directly. Never `cat` or `read` compiled binaries.
- Verify with `LC_ALL=C make check && make test`.
