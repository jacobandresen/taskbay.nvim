#ifndef RECT_MATH_H
#define RECT_MATH_H

#include <SDL.h>

/* Returns width * height for positive-sized rectangles, or 0 otherwise. */
int rect_area(const SDL_Rect *r);

/* Returns 1 if point p lies inside rectangle r (via SDL_PointInRect), or 0 otherwise. */
int rect_contains_point(const SDL_Rect *r, const SDL_Point *p);

#endif
