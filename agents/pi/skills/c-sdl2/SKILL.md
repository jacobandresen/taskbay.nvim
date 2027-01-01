---
name: c-sdl2
description: Build, link, and headlessly verify C + SDL2 applications with a Makefile. Use when writing or debugging C code that uses SDL2, SDL_Renderer, or PPM framebuffer dumps.
---

# C + SDL2 + Makefile Guide

## Makefile Rules

- Target and variable lines start at column 1 with NO leading whitespace.
- ONLY recipe lines under a target start with a single literal TAB character (never spaces). Never call `make` recursively inside a recipe, and never prefix `$(shell pkg-config --cflags sdl2)` with `-I` (it already outputs `-I...`).
- Minimal working template (app + unit test target):

```makefile
CC ?= gcc
CFLAGS := -Wall -Wextra -Iinclude $(shell pkg-config --cflags sdl2)
LDFLAGS := $(shell pkg-config --libs sdl2) -lm

.PHONY: check test clean

check:
	$(CC) $(CFLAGS) src/main.c src/mod.c -o app $(LDFLAGS)
	$(CC) $(CFLAGS) src/mod.c tests/test_mod.c -o test_mod $(LDFLAGS)

test: check
	./test_mod

clean:
	rm -f app test_mod *.ppm
```

## Exact SDL2 APIs (Avoid Common Mistakes)

- Include `#include <SDL.h>` (not `<SDL2/SDL.h>` when using `pkg-config --cflags sdl2`). `SDL_VIDEODRIVER=dummy` is a shell environment variable, never a C function call.
- Renderer that works both interactively and under `SDL_VIDEODRIVER=dummy`:
  ```c
  SDL_Renderer *ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_SOFTWARE);
  ```
- Fill `SDL_Rect` with standard C `int` coordinates, and always call `SDL_SetRenderDrawColor(ren, r, g, b, 255)` with a visible foreground color after `SDL_RenderClear` and before drawing lines or rectangles:
  ```c
  SDL_Rect rect = { x, y, w, h };
  SDL_RenderFillRect(ren, &rect);
  ```
- Reading RGB24 pixels (5 arguments — call BEFORE `SDL_RenderPresent`, and do NOT allocate `SDL_PixelFormat`):
  ```c
  unsigned char *pixels = malloc(W * H * 3);
  SDL_RenderReadPixels(ren, NULL, SDL_PIXELFORMAT_RGB24, pixels, W * 3);
  FILE *f = fopen(path, "wb");
  fprintf(f, "P6\n%d %d\n255\n", W, H);
  fwrite(pixels, 1, W * H * 3, f);
  fclose(f);
  free(pixels);
  ```

## Verification

Always run builds with English diagnostics and test headless execution with a finite frame count (never `cat` binary `.ppm` files — check headers with `head -n 3` or `ls -l`):

```sh
LC_ALL=C make check && make test
SDL_VIDEODRIVER=dummy ./app --frames 5 --dump-ppm /tmp/check.ppm && rm -f /tmp/check.ppm
```
