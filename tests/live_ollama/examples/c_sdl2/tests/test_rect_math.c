#include <assert.h>
#include <stdio.h>
#include "rect_math.h"

int main(void) {
    SDL_Rect box = {10, 20, 30, 40};
    assert(rect_area(&box) == 1200);
    assert(SDL_HasIntersection(&box, &box) == SDL_TRUE);
    printf("SDL2_C_TESTS_OK\n");
    return 0;
}
