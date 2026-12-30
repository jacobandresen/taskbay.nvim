# C + SDL2 Example

Minimal geometry helper using `SDL_Rect` and `SDL_Point` from SDL2.

- `include/rect_math.h`: public declarations (`rect_area`, `rect_contains_point`)
- `src/rect_math.c`: implementation
- `tests/test_rect_math.c`: assertion-based test runner

## Build, Link & Test

```sh
make check   # compiles and links src/rect_math.c + tests/test_rect_math.c with -lSDL2
make test    # builds, links, and runs ./test_rect_math
```
