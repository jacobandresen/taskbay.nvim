#include "rect_math.h"

int rect_area(const SDL_Rect *r) {
    if (!r || r->w <= 0 || r->h <= 0) {
        return 0;
    }
    return r->w * r->h;
}
