CC ?= gcc
CFLAGS := -Wall -Wextra -Werror -Iinclude $(shell pkg-config --cflags sdl2)
LDFLAGS := $(shell pkg-config --libs sdl2)

.PHONY: check test clean

check:
	$(CC) $(CFLAGS) src/rect_math.c tests/test_rect_math.c -o test_rect_math $(LDFLAGS)

test: check
	./test_rect_math

clean:
	rm -f test_rect_math
