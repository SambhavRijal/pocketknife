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
/* Colours are B, G, R. ink: pixels that aren't background. odd: the share of them that is no
   blend of the two colours, which is what sets an emoji apart from a letter.
   solid: the share that is filled in more widely than any letter's stroke. */
typedef struct { uint8_t bg[3], fg[3]; int ink, area; float odd, solid; } LTCell;

/* BGRA -> 8-bit luma, tightly packed (w*h). */
void lt_luma(const uint8_t *bgra, int stride, int w, int h, uint8_t *out);

/* Per-row, per-strip hashes. out: h*LT_STRIPS. Flat rows hash to 0. */
void lt_row_hashes(const uint8_t *luma, int w, int h, uint64_t *out);

/* How each of the 16 vertical strips moved from frame a to b.
   out: LT_STRIPS*LT_PER_STRIP entries; votes == 0 means unused. */
/* Every y where the patch's fullest row of letters is found in a frame, whatever happened to the rest. */
int lt_find_row(const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                const uint8_t *luma, int w, int h, int x, int32_t *out, int maxOut);
/* Whether rows r0..<r1 and columns c0..<c1 of a patch are the very same letters there: not one digit may differ. */
int lt_same(const uint8_t *patch, int pw, uint8_t bg, uint8_t fg, int r0, int r1, int c0, int c1, int cell,
            const uint8_t *luma, int w, int h, int x, int y);
void lt_strip_shifts(const uint64_t *a, const uint64_t *b, int h, LTShift *out);

/* Shifts for the columns under one patch, most-voted first. */
int lt_local_shifts(const LTShift *strips, int w, int x, int pw, LTShift *out, int maxOut);

/* Moves one patch with the content under it. dy is how far it moved, even while
   it is hidden. When visible, rows [first,last) are the ones to draw.
   stale: the letters are still there but what is behind them changed (a video, a
   hover highlight), so the patch should be made again soon. */
LTFollow lt_follow(const LTShift *strips, const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                   const uint8_t *luma, int w, int h, int x, int y);

/* Selected text: the letters are the same, on another background, in one stretch of every row.
   from, to: ph entries, the selected columns of each row (both 0 where nothing is selected).
   bgAt, fgAt: a pixel of the patch each showing the new background and the new letters.
   Returns how many rows are selected, or 0 if anything else happened to the text. */
int lt_selection(const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                 const uint8_t *luma, int w, int h, int x, int y, int32_t *from, int32_t *to, int32_t *bgAt, int32_t *fgAt);

/* Which rows of a remembered patch are really on screen at (x,y)? */
LTMatch lt_match(const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                 const uint8_t *luma, int w, int h, int x, int y);

/* Empty pixels on each side of a rect, up to limit. */
void lt_free_space(const uint8_t *luma, int w, int h, int x, int y, int rw, int rh,
                   int limit, int *left, int *right);

/* Is what starts at column x only a thin line (or the edge of the screen), not text? */
int lt_is_border(const uint8_t *luma, int w, int x, int y0, int y1, int ref);

/* Empty rows above and below a rect, up to limit. */
void lt_free_rows(const uint8_t *luma, int w, int h, int x, int y, int rw, int rh,
                  int limit, int *above, int *below);

/* Background, text colour and "is this a picture?" for a small area. base: the background of the
   line it is in, or NULL. */
LTCell lt_cell(const uint8_t *bgra, int stride, int x, int y, int w, int h, const uint8_t *base, int rows);

/* Is column x within reach of one colour, for rows [y0,y1)? */
int lt_column_is(const uint8_t *bgra, int stride, int x, int y0, int y1, const uint8_t *color, int reach);

/* Percent of row y, in [x0,x1), within reach of one colour. */
int lt_row_share(const uint8_t *bgra, int stride, int y, int x0, int x1, const uint8_t *color, int reach);

/* Tight box (left, top, right, bottom) around everything that isn't bg. 0 when there is nothing. */
int lt_bounds(const uint8_t *bgra, int stride, int x0, int y0, int x1, int y1, const uint8_t *bg, int *out);

/* Marks what has to go inside a patch at (px,py): everything in [x0,x1)x[y0,y1) (patch
   coordinates) that isn't bg, or all of it when bg is NULL. */
void lt_mark(const uint8_t *bgra, int stride, int px, int py, int pw, int ph,
             int x0, int y0, int x1, int y1, const uint8_t *bg, uint8_t *mask);

/* Paints the marked pixels over with what is beside them. Everything else stays transparent,
   so a patch never covers its neighbours. out: premultiplied BGRA, pw*ph. */
void lt_fill(const uint8_t *bgra, int stride, int px, int py, int pw, int ph,
             const uint8_t *mask, const uint8_t *bg, uint8_t *out);

/* How alike two ink maps are (0...1), and how much ink each holds. */
double lt_likeness(const uint8_t *a, const uint8_t *b, int n, double *massA, double *massB);
/// Finds lines drawn under or through text in one area, at least `least` pixels long and at most
/// `thick` high. Paints them over in `out` and `luma` if given. Returns how many there are.
int lt_unline(const uint8_t *s, int stride, int w, int h, int x0, int y0, int x1, int y1, int least, int thick, uint8_t *out, uint8_t *luma);

#endif
