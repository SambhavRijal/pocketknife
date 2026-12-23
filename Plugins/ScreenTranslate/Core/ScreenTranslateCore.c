#include "ScreenTranslateCore.h"
#include <stdlib.h>
#include <string.h>

#define INK 24

void lt_luma(const uint8_t *s, int stride, int w, int h, uint8_t *o) {
    for (int y = 0; y < h; y++) {
        const uint8_t *p = s + (size_t)y * stride;
        uint8_t *q = o + (size_t)y * w;
        for (int x = 0; x < w; x++)
            q[x] = (uint8_t)((p[4*x] * 29 + p[4*x+1] * 150 + p[4*x+2] * 77) >> 8);
    }
}

void lt_row_hashes(const uint8_t *l, int w, int h, uint64_t *out) {
    int sw = w / LT_STRIPS;
    for (int y = 0; y < h; y++)
        for (int s = 0; s < LT_STRIPS; s++) {
            const uint8_t *p = l + (size_t)y * w + s * sw;
            uint64_t v, k = 0x9E3779B97F4A7C15ull, diff = 0;
            if (sw < 8) { out[y*LT_STRIPS+s] = 0; continue; }
            /* flat means every byte equals the first byte */
            uint64_t flat = 0x0101010101010101ull * p[0];
            for (int x = 0; x + 8 <= sw; x += 8) {
                memcpy(&v, p + x, 8);
                diff |= v ^ flat;
                k = (k ^ v) * 0xff51afd7ed558ccdull;
                k ^= k >> 32;
            }
            out[y*LT_STRIPS+s] = diff ? (k ? k : 1) : 0;
        }
}

typedef struct { uint64_t k; int32_t ya, yb; } Slot; /* -1 none, -2 repeated */

void lt_strip_shifts(const uint64_t *a, const uint64_t *b, int h, LTShift *out) {
    int cap = 64;
    while (cap < h * 4) cap <<= 1;
    Slot *t = malloc(sizeof(Slot) * cap);
    int32_t *votes = malloc(sizeof(int32_t) * (2 * h + 1));
    memset(out, 0, sizeof(LTShift) * LT_STRIPS * LT_PER_STRIP);
    if (!t || !votes) { free(t); free(votes); return; }
    for (int s = 0; s < LT_STRIPS; s++) {
        memset(t, 0, sizeof(Slot) * cap);
        memset(votes, 0, sizeof(int32_t) * (2 * h + 1));
        for (int pass = 0; pass < 2; pass++) {
            const uint64_t *src = pass ? b : a;
            for (int y = 0; y < h; y++) {
                uint64_t k = src[y*LT_STRIPS+s];
                if (!k) continue;
                int i = (int)((k >> 20) & (uint64_t)(cap - 1));
                while (t[i].k && t[i].k != k) i = (i + 1) & (cap - 1);
                if (!t[i].k) { t[i].k = k; t[i].ya = t[i].yb = -1; }
                int32_t *slot = pass ? &t[i].yb : &t[i].ya;
                *slot = *slot == -1 ? y : -2;
            }
        }
        for (int i = 0; i < cap; i++)
            if (t[i].k && t[i].ya >= 0 && t[i].yb >= 0) votes[t[i].yb - t[i].ya + h]++;
        for (int n = 0; n < LT_PER_STRIP; n++) {
            int best = -1, bv = 2;
            for (int d = 0; d <= 2 * h; d++) if (votes[d] > bv) { bv = votes[d]; best = d; }
            if (best < 0) break;
            out[s*LT_PER_STRIP+n].dy = best - h;
            out[s*LT_PER_STRIP+n].votes = bv;
            votes[best] = 0;
        }
    }
    free(t); free(votes);
}

int lt_local_shifts(const LTShift *strips, int w, int x, int pw, LTShift *out, int maxOut) {
    LTShift all[LT_STRIPS * LT_PER_STRIP];
    int sw = w / LT_STRIPS, n = 0, m = 0;
    if (sw < 1) return 0;
    int s0 = x / sw, s1 = (x + pw - 1) / sw;
    if (s0 < 0) s0 = 0;
    if (s1 >= LT_STRIPS) s1 = LT_STRIPS - 1;
    for (int s = s0; s <= s1; s++) for (int i = 0; i < LT_PER_STRIP; i++) {
        LTShift v = strips[s*LT_PER_STRIP+i];
        int j = 0;
        if (!v.votes) continue;
        while (j < n && all[j].dy != v.dy) j++;
        if (j == n) all[n++] = v; else all[j].votes += v.votes;
    }
    int top = 0;
    for (int i = 0; i < n; i++) if (all[i].votes > top) top = all[i].votes;
    while (m < maxOut) {
        int best = -1;
        for (int i = 0; i < n; i++)
            if (all[i].votes * 10 >= top && all[i].votes > (best < 0 ? 0 : all[best].votes)) best = i;
        if (best < 0) break;
        out[m++] = all[best]; all[best].votes = 0;
    }
    return m;
}

/* The letters themselves have not changed, whatever happened behind them. */
static int strokes_unchanged(const uint8_t *p, int pw, int ph, uint8_t bg, uint8_t fg,
                             const uint8_t *l, int w, int h, int x, int y) {
    int total = 0, same = 0, reach = abs((int)fg - bg) / 3;
    if (x < 0 || y < 0 || x + pw > w || y + ph > h || reach < 12) return 0;
    if (reach > 40) reach = 40;
    int around = 0, filled = 0;
    for (int r = 0; r < ph; r++) for (int c = 0; c < pw; c++) {
        int was = abs((int)p[(size_t)r*pw+c] - fg);
        int is = abs((int)l[(size_t)(y+r)*w+x+c] - fg);
        if (was < reach) { total++; same += is < reach; }
        else if (was > 2 * reach) { around++; filled += is < reach; }
    }
    /* They also have to stand out: a solid area in the text's colour is not text. */
    return total > 20 && same * 100 >= total * 88 && filled * 100 <= around * 15;
}

LTFollow lt_follow(const LTShift *strips, const uint8_t *patch, int pw, int ph, uint8_t bg, uint8_t fg,
                   const uint8_t *luma, int w, int h, int x, int y) {
    LTShift c[4];
    int n = lt_local_shifts(strips, w, x, pw, c, 4), dom = 0, zero = 0;
    for (int i = 0; i < n && !dom; i++) dom = c[i].dy;
    LTFollow f = {dom, 0, 0, 0, 0};
    LTMatch m = lt_match(patch, pw, ph, bg, fg, luma, w, h, x, y + dom);
    /* The column's own scroll is trusted, so a thin visible slice is enough. */
    float need = 0.12f, best = 0;
    if (m.score >= need) { f.visible = 1; f.first = m.first; f.last = m.last; best = m.score; }
    /* Any other position has to show most of the text to count. */
    for (int i = 0; i <= n; i++) {
        int dy = i < n ? c[i].dy : 0;
        if (dy == dom || (i == n && zero)) continue;
        zero |= dy == 0;
        m = lt_match(patch, pw, ph, bg, fg, luma, w, h, x, y + dy);
        if (m.score >= 0.6f && m.score > best + 0.001f) {
            f = (LTFollow){dy, 1, m.first, m.last, 0}; best = m.score;
        }
    }
    if (!f.visible && dom == 0 && strokes_unchanged(patch, pw, ph, bg, fg, luma, w, h, x, y))
        f = (LTFollow){0, 1, 0, ph, 1};
    return f;
}

LTMatch lt_match(const uint8_t *p, int pw, int ph, uint8_t bg, uint8_t fg,
                 const uint8_t *l, int w, int h, int x, int y) {
    LTMatch m = {0, 0, 0};
    int x0 = x < 0 ? -x : 0, x1 = x + pw > w ? w - x : pw;
    int total = 0, run = 0, runInk = 0, bestInk = 0;
    /* Only real strokes count as ink, not noise or a picture behind the text. */
    int stroke = abs((int)fg - bg) / 2;
    if (stroke < 12) stroke = 12;
    if (x1 - x0 < pw / 2 || x1 <= x0) return m;
    for (int r = 0; r < ph; r++) {
        const uint8_t *a = p + (size_t)r * pw;
        int ink = 0, bad = 0, ok = 0;
        for (int c = x0; c < x1; c++) ink += abs((int)a[c] - bg) > stroke;
        total += ink > 0;
        if (y + r >= 0 && y + r < h) {
            const uint8_t *b = l + (size_t)(y + r) * w + x;
            for (int c = x0; c < x1; c++) bad += abs((int)a[c] - (int)b[c]) > INK;
            ok = bad <= 1 + ink / 10;
        }
        if (ok) {
            run++; runInk += ink > 0;
            if (runInk > bestInk || (runInk == bestInk && run > m.last - m.first)) {
                bestInk = runInk; m.first = r + 1 - run; m.last = r + 1;
            }
        } else run = runInk = 0;
    }
    m.score = total ? (float)bestInk / total : 0;
    return m;
}

static int column_flat(const uint8_t *l, int w, int x, int y0, int y1, int ref) {
    for (int y = y0; y < y1; y++) if (abs((int)l[(size_t)y*w+x] - ref) > 10) return 0;
    return 1;
}

void lt_free_space(const uint8_t *l, int w, int h, int x, int y, int rw, int rh,
                   int limit, int *left, int *right) {
    int y0 = y < 0 ? 0 : y, y1 = y + rh > h ? h : y + rh;
    *left = *right = 0;
    if (y0 >= y1 || x < 1 || x + rw >= w) return;
    int refL = l[(size_t)y0*w + x - 1], refR = l[(size_t)y0*w + x + rw];
    while (*left < limit && x - 1 - *left >= 0 && column_flat(l, w, x-1-*left, y0, y1, refL)) ++*left;
    while (*right < limit && x + rw + *right < w && column_flat(l, w, x+rw+*right, y0, y1, refR)) ++*right;
}

static int row_flat(const uint8_t *l, int w, int y, int x0, int x1) {
    const uint8_t *p = l + (size_t)y * w;
    for (int x = x0; x < x1; x++) if (abs((int)p[x] - p[x0]) > 10) return 0;
    return 1;
}

void lt_free_rows(const uint8_t *l, int w, int h, int x, int y, int rw, int rh,
                  int limit, int *above, int *below) {
    int x0 = x < 0 ? 0 : x, x1 = x + rw > w ? w : x + rw;
    *above = *below = 0;
    if (x0 >= x1 || y < 0 || y + rh > h) return;
    while (*above < limit && y - 1 - *above >= 0 && row_flat(l, w, y-1-*above, x0, x1)
           && abs((int)l[(size_t)(y-1-*above)*w+x0] - l[(size_t)y*w+x0]) <= 10) ++*above;
    while (*below < limit && y + rh + *below < h && row_flat(l, w, y+rh+*below, x0, x1)
           && abs((int)l[(size_t)(y+rh+*below)*w+x0] - l[(size_t)(y+rh-1)*w+x0]) <= 10) ++*below;
}

static int cmp8(const void *a, const void *b) { return *(const uint8_t*)a - *(const uint8_t*)b; }

LTColors lt_erase(const uint8_t *s, int stride, int x, int y, int rw, int rh, uint8_t *o) {
    LTColors c = {255,255,255,0,0,0};
    int e = rw < 8 ? 1 : 3;
    /* Each row is rebuilt from the median of its own edge pixels, so vertical
       and horizontal gradients both survive. */
    for (int r = 0; r < rh; r++) {
        const uint8_t *p = s + (size_t)(y + r) * stride + (size_t)x * 4;
        uint8_t L[4], R[4], tmp[3];
        for (int ch = 0; ch < 3; ch++) {
            for (int i = 0; i < e; i++) tmp[i] = p[i*4+ch];
            qsort(tmp, e, 1, cmp8); L[ch] = tmp[e/2];
            for (int i = 0; i < e; i++) tmp[i] = p[(rw-1-i)*4+ch];
            qsort(tmp, e, 1, cmp8); R[ch] = tmp[e/2];
        }
        uint8_t *q = o + (size_t)r * rw * 4;
        for (int i = 0; i < rw; i++) {
            for (int ch = 0; ch < 3; ch++)
                q[i*4+ch] = (uint8_t)((L[ch]*(rw-1-i) + R[ch]*i + (rw-1)/2) / (rw > 1 ? rw-1 : 1));
            q[i*4+3] = 255;
        }
    }
    /* Text colour: average of the pixels furthest from that background. */
    int hist[766] = {0}, total = 0, cut = 765;
    #define DIST(r,i) (abs(s[(size_t)(y+(r))*stride+(size_t)(x+(i))*4]-o[((size_t)(r)*rw+(i))*4]) \
        + abs(s[(size_t)(y+(r))*stride+(size_t)(x+(i))*4+1]-o[((size_t)(r)*rw+(i))*4+1]) \
        + abs(s[(size_t)(y+(r))*stride+(size_t)(x+(i))*4+2]-o[((size_t)(r)*rw+(i))*4+2]))
    for (int r = 0; r < rh; r++) for (int i = 0; i < rw; i++) {
        int d = DIST(r,i); if (d > 60) { hist[d]++; total++; }
    }
    long fg[3] = {0,0,0}, bg[3] = {0,0,0}, n = 0;
    for (int acc = 0; cut > 60; cut--) { acc += hist[cut]; if (acc * 5 >= total) break; }
    for (int r = 0; r < rh; r++) for (int i = 0; i < rw; i++) {
        const uint8_t *q = o + ((size_t)r*rw+i)*4;
        for (int ch = 0; ch < 3; ch++) bg[ch] += q[ch];
        if (total && DIST(r,i) >= cut) {
            const uint8_t *p = s + (size_t)(y+r)*stride + (size_t)(x+i)*4;
            for (int ch = 0; ch < 3; ch++) fg[ch] += p[ch];
            n++;
        }
    }
    long area = (long)rw * rh;
    if (area) { c.bgB = bg[0]/area; c.bgG = bg[1]/area; c.bgR = bg[2]/area; }
    if (n) { c.fgB = fg[0]/n; c.fgG = fg[1]/n; c.fgR = fg[2]/n; }
    return c;
}
