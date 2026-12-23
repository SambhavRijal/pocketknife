#ifndef SCREEN_TRANSLATE_CORE_H
#define SCREEN_TRANSLATE_CORE_H
/* Pixel work for Screen Translate, in C so it keeps up with 60 frames a second.
   Also the target's bridging header. */
#include <stdint.h>

#define LT_STRIPS 16
#define LT_PER_STRIP 3

typedef struct { int32_t dy; int32_t votes; } LTShift;
typedef struct { int32_t first, last; float score; } LTMatch; /* rows [first,last) */
typedef struct { int32_t dy, visible, first, last, stale; } LTFollow;
typedef struct { uint8_t bgR, bgG, bgB, fgR, fgG, fgB; } LTColors;

/* BGRA -> 8-bit luma, tightly packed (w*h). */
void lt_luma(const uint8_t *bgra, int stride, int w, int h, uint8_t *out);

/* Per-row, per-strip hashes. out: h*LT_STRIPS. Flat rows hash to 0. */
void lt_row_hashes(const uint8_t *luma, int w, int h, uint64_t *out);

/* How each of the 16 vertical strips moved from frame a to b.
   out: LT_STRIPS*LT_PER_STRIP entries; votes == 0 means unused. */
void lt_strip_shifts(const uint64_t *a, const uint64_t *b, int h, LTShift *out);

/* Shifts for the columns under one patch, most-voted first. */
int lt_local_shifts(const LTShift *strips, int w, int x, int pw, LTShift *out, int maxOut);

/* Moves one patch with the content under it. dy is how far it moved, even while
   it is hidden. When visible, rows [first,last) are the ones to draw.
   stale: the letters are still there but what is behind them changed (a video, a
   hover highlight), so the patch should be made again soon. */
LTFollow lt_follow(const LTShift *strips, const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                   const uint8_t *luma, int w, int h, int x, int y);

/* Which rows of a remembered patch are really on screen at (x,y)? */
LTMatch lt_match(const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                 const uint8_t *luma, int w, int h, int x, int y);

/* Empty pixels on each side of a rect, up to limit. */
void lt_free_space(const uint8_t *luma, int w, int h, int x, int y, int rw, int rh,
                   int limit, int *left, int *right);

/* Empty rows above and below a rect, up to limit. */
void lt_free_rows(const uint8_t *luma, int w, int h, int x, int y, int rw, int rh,
                  int limit, int *above, int *below);

/* Paints the text out of a rect, keeping its background (solid or gradient).
   out: tightly packed opaque BGRA, rw*rh. */
LTColors lt_erase(const uint8_t *bgra, int stride, int x, int y, int rw, int rh, uint8_t *out);
#endif
