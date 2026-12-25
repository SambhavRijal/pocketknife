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

int lt_selection(const uint8_t *p, int pw, int ph, uint8_t bg, uint8_t fg,
                 const uint8_t *l, int w, int h, int x, int y, int32_t *from, int32_t *to, int32_t *bgAt, int32_t *fgAt) {
    enum { CHANGED = 4, EDGE = 40 };
    int stroke = abs((int)fg - bg) / 2, hist[256] = {0}, plain = 0;
    if (x < 0 || y < 0 || x + pw > w || y + ph > h || stroke < 16) return 0;
    /* What most of the changed background became. */
    for (int r = 0; r < ph; r++) {
        const uint8_t *a = p + (size_t)r * pw, *b = l + (size_t)(y + r) * w + x;
        for (int c = 0; c < pw; c++) if (abs((int)a[c] - bg) <= 6 && abs((int)a[c] - b[c]) > CHANGED) { hist[b[c]]++; plain++; }
    }
    if (plain < 40) return 0;
    int now = 0, most = 0;
    for (int v = 1; v < 255; v++) { int n = hist[v - 1] + hist[v] + hist[v + 1]; if (n > most) { most = n; now = v; } }
    if (most * 100 < plain * 85) return 0;

    int rows = 0, odd = 0, ink = 0, kept = 0, best = 0;
    *bgAt = *fgAt = -1;
    for (int r = 0; r < ph; r++) {
        const uint8_t *a = p + (size_t)r * pw, *b = l + (size_t)(y + r) * w + x;
        int c0 = 0, c1 = pw, other = 0;
        while (c0 < pw && !(abs((int)b[c0] - now) <= 3 && abs((int)a[c0] - b[c0]) > CHANGED)) c0++;
        while (c1 > c0 && !(abs((int)b[c1 - 1] - now) <= 3 && abs((int)a[c1 - 1] - b[c1 - 1]) > CHANGED)) c1--;
        /* A selection can end in the middle of a letter, whose own pixels then change as well. */
        for (int c = 0; c < c0 - EDGE; c++) other += abs((int)a[c] - b[c]) > INK;
        for (int c = c1 + EDGE; c < pw; c++) other += abs((int)a[c] - b[c]) > INK;
        int wrong = 0, around = 0;
        for (int c = c0; c < c1; c++) {
            if (abs((int)a[c] - bg) <= 6) { around++; wrong += abs((int)b[c] - now) > 6; }
            else if (abs((int)a[c] - fg) <= stroke / 2) {
                int apart = abs((int)b[c] - now);
                ink++; kept += apart > stroke / 2;
                if (apart > best) { best = apart; *fgAt = r * pw + c; }
            }
            if (*bgAt < 0 && abs((int)b[c] - now) <= 1 && abs((int)a[c] - bg) <= 2) *bgAt = r * pw + c;
        }
        /* A cursor or a pixel at the rounded end of it is fine, another text is not. */
        odd += other > 6 || wrong * 100 > around * 8 + 200;
        from[r] = to[r] = 0;
        if (c1 - c0 >= 3) { from[r] = c0; to[r] = c1; rows++; }
    }
    if (odd * 100 > ph * 6 || kept * 100 < ink * 90 || *bgAt < 0) return 0;
    /* A row that begins or ends with a long stroke, like the bar of テ, shows no ground there. The
       rows near it do: what most of them say counts, which also keeps two lines apart. */
    for (int side = 0; side < 2; side++) {
        int32_t *v = side ? to : from, last[8];
        for (int r = 0; r < ph; r++) {
            int32_t near[15], own = v[r];
            int n = 0;
            for (int q = r - 7; q <= r + 7; q++) {
                if (q < 0 || q >= ph) continue;
                int32_t e = q < r ? last[q & 7] : v[q];
                if (!(side ? e : to[q])) continue;
                int i = n++;
                while (i > 0 && near[i - 1] > e) { near[i] = near[i - 1]; i--; }
                near[i] = e;
            }
            last[r & 7] = own;
            if (n && to[r] > 0) v[r] = near[n / 2];
        }
    }
    for (int r = 0; r < ph; r++) if (to[r] <= from[r]) from[r] = to[r] = 0;
    return rows;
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

int lt_same(const uint8_t *p, int pw, uint8_t bg, uint8_t fg, int r0, int r1, int c0, int c1, int cell,
            const uint8_t *l, int w, int h, int x, int y) {
    /* What is behind them may be a little lighter or darker now. */
    int far = abs((int)fg - bg) / 4, half = cell / 2 < 4 ? 4 : cell / 2, most = 2 + half * half / 64;
    if (far < 10) far = 10;
    if (far > INK) far = INK;
    if (c0 < 0) c0 = 0;
    if (c1 > pw) c1 = pw;
    if (x + c0 < 0 || x + c1 > w || y + r0 < 0 || y + r1 > h || r0 >= r1 || c0 >= c1) return 0;
    /* One line of letters after the other, in overlapping pieces half a letter wide. What differs is
       counted by column first, so nothing is looked at twice and many of them go at the same time. */
    int n = c1 - c0;
    uint16_t bad[n];
    const uint8_t limit = (uint8_t)far;
    for (int top = r0; top < r1; top += cell) {
        int b = top + cell < r1 ? top + cell : r1;
        memset(bad, 0, sizeof bad);
        for (int r = top; r < b; r++) {
            const uint8_t *a = p + (size_t)r * pw + c0, *o = l + (size_t)(y + r) * w + x + c0;
            for (int i = 0; i < n; i++) {
                uint8_t d = a[i] > o[i] ? (uint8_t)(a[i] - o[i]) : (uint8_t)(o[i] - a[i]);
                bad[i] = (uint16_t)(bad[i] + (d > limit));
            }
        }
        for (int c = 0; c < n; c += half / 2) {
            int sum = 0, e = c + half < n ? c + half : n;
            for (int i = c; i < e; i++) sum += bad[i];
            if (sum > most) return 0;
        }
    }
    return 1;
}

int lt_find_row(const uint8_t *p, int pw, int ph, uint8_t bg, uint8_t fg,
                const uint8_t *l, int w, int h, int x, int32_t *out, int maxOut) {
    int stroke = abs((int)fg - bg) / 2, x0 = x < 0 ? -x : 0, x1 = x + pw > w ? w - x : pw, row = -1, most = 0, n = 0;
    if (stroke < 12) stroke = 12;
    if (x1 - x0 < pw / 2 || x1 <= x0) return 0;
    for (int r = 0; r < ph; r++) {
        int ink = 0;
        for (int c = x0; c < x1; c++) ink += abs((int)p[(size_t)r*pw+c] - bg) > stroke;
        if (ink > most) { most = ink; row = r; }
    }
    if (most < 12) return 0;
    const uint8_t *a = p + (size_t)row * pw;
    for (int y = 0; y < h && n < maxOut; y++) {
        const uint8_t *b = l + (size_t)y * w + x;
        int bad = 0, most_bad = 1 + most / 10;
        for (int c = x0; c < x1 && bad <= most_bad; c++) bad += abs((int)a[c] - (int)b[c]) > INK;
        if (bad <= most_bad) out[n++] = y - row;
    }
    return n;
}

static int column_flat(const uint8_t *l, int w, int x, int y0, int y1, int ref) {
    for (int y = y0; y < y1; y++) if (abs((int)l[(size_t)y*w+x] - ref) > 10) return 0;
    return 1;
}

/* Two shades that hardly differ, like a white card on a pale page, still have an edge. */
static int column_is(const uint8_t *l, int w, int x, int y0, int y1, int ref) {
    if (!column_flat(l, w, x, y0, y1, ref)) return 0;
    int sum = 0;
    for (int y = y0; y < y1; y++) sum += l[(size_t)y*w + x];
    return abs(sum - ref * (y1 - y0)) <= 4 * (y1 - y0);
}

void lt_free_space(const uint8_t *l, int w, int h, int x, int y, int rw, int rh,
                   int limit, int *left, int *right) {
    int y0 = y < 0 ? 0 : y, y1 = y + rh > h ? h : y + rh;
    *left = *right = 0;
    if (y0 >= y1 || x < 1 || x + rw >= w) return;
    int refL = l[(size_t)y0*w + x - 1], refR = l[(size_t)y0*w + x + rw];
    while (*left < limit && x - 1 - *left >= 0 && column_is(l, w, x-1-*left, y0, y1, refL)) ++*left;
    while (*right < limit && x + rw + *right < w && column_is(l, w, x+rw+*right, y0, y1, refR)) ++*right;
}

int lt_is_border(const uint8_t *l, int w, int x, int y0, int y1, int ref) {
    for (int i = 0; i < 5; i++) {
        if (x + i < 0 || x + i >= w) return 1;
        if (column_flat(l, w, x + i, y0, y1, ref)) return i > 0;
        if (!column_flat(l, w, x + i, y0, y1, l[(size_t)y0*w + x + i])) return 0;
    }
    return 0;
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

/* ---- Colours of small areas ---- */

static int dist3(const uint8_t *p, const uint8_t *q) {
    return abs(p[0]-q[0]) + abs(p[1]-q[1]) + abs(p[2]-q[2]);
}

LTCell lt_cell(const uint8_t *s, int stride, int x, int y, int w, int h, const uint8_t *base, int rows) {
    LTCell c; memset(&c, 0, sizeof c);
    if (w < 1 || h < 1) return c;
    c.area = w * h;
    uint16_t hist[4096]; memset(hist, 0, sizeof hist);
    #define AT(r,i) (s + (size_t)(y+(r))*stride + (size_t)(x+(i))*4)
    #define BIN(p) (((p)[0]>>4)<<8 | ((p)[1]>>4)<<4 | (p)[2]>>4)
    int top = 0;
    for (int r = 0; r < h; r++) for (int i = 0; i < w; i++) {
        int b = BIN(AT(r,i));
        if (hist[b] < 65535 && ++hist[b] > hist[top]) top = b;
    }
    long sum[3] = {0,0,0}, n = 0;
    for (int r = 0; r < h; r++) for (int i = 0; i < w; i++) {
        const uint8_t *p = AT(r,i);
        if (BIN(p) == top) { for (int k = 0; k < 3; k++) sum[k] += p[k]; n++; }
    }
    for (int k = 0; k < 3; k++) c.bg[k] = (uint8_t)((sum[k] + n/2) / n);
    /* Heavy letters can fill most of their cell, and look like a highlight. But a highlight also
       has a row of nothing but its colour that runs on beside the cell, and letters never do. */
    if (base && dist3(c.bg, base) > 20) {
        int plain = 0, more = w/2, wide = stride/4;
        /* Its letters can fill all of the line's rows, so also look just above and below. */
        for (int r = y >= h/3 ? -(h/3) : 0; r < h + h/3 && y + r < rows && !plain; r++) {
            int from = 0, to = w;
            for (int i = 0; i < w; i++) if (dist3(AT(r,i), c.bg) > 24) { from = 1; break; }
            if (from) continue;
            while (from > -more && x + from > 0 && dist3(AT(r,from-1), c.bg) <= 24) from--;
            while (to < w + more && x + to < wide && dist3(AT(r,to), c.bg) <= 24) to++;
            plain = (from <= -2 && to >= w + 2 && to - from >= w + more) || from <= -more || to >= w + more;
        }
        if (!plain) memcpy(c.bg, base, 3);
    }
    /* The other way round: bold letters on a small tag can cover more of it than is left. Its own
       colour still shows as whole rows above and below them. */
    else if (base) {
        uint8_t found[2][3]; int has[2] = {0, 0};
        for (int side = 0; side < 2; side++) for (int k = 0; k <= h/3 + h/8 && !has[side]; k++) {
            int r = side ? h + h/3 - k : k - h/3, to = 0, from = 0, wide = stride/4;
            if (y + r < 0 || y + r >= rows) continue;
            const uint8_t *q = AT(r, w/2);
            if (dist3(q, base) <= 40) continue;
            while (to < w && dist3(AT(r,to), q) <= 24) to++;
            if (to < w) continue;
            while (to < w + w/2 && x + to < wide && dist3(AT(r,to), q) <= 24) to++;
            while (from > -(w/2) && x + from > 0 && dist3(AT(r,from-1), q) <= 24) from--;
            if (to - from < w + w/2) continue;
            memcpy(found[side], q, 3); has[side] = 1;
        }
        if (has[0] && has[1] && dist3(found[0], found[1]) <= 24) memcpy(c.bg, found[0], 3);
    }
    int far[766] = {0}, cut = 765, acc = 0;
    for (int r = 0; r < h; r++) for (int i = 0; i < w; i++) {
        int d = dist3(AT(r,i), c.bg);
        if (d > 60) { far[d]++; c.ink++; }
    }
    memcpy(c.fg, c.bg, 3);
    if (!c.ink) return c;
    /* The strongest twentieth: thin strokes are blended with the background everywhere else. */
    int want = c.ink / 20 < 3 ? 3 : c.ink / 20;
    for (; cut > 60; cut--) { acc += far[cut]; if (acc >= want) break; }
    sum[0] = sum[1] = sum[2] = n = 0;
    for (int r = 0; r < h; r++) for (int i = 0; i < w; i++) {
        const uint8_t *p = AT(r,i);
        if (dist3(p, c.bg) >= cut) { for (int k = 0; k < 3; k++) sum[k] += p[k]; n++; }
    }
    if (n) for (int k = 0; k < 3; k++) c.fg[k] = (uint8_t)((sum[k] + n/2) / n);
    /* Letters only hold blends of two colours. Anything else is a picture. */
    float v[3], vv = 0; int odd = 0;
    for (int k = 0; k < 3; k++) { v[k] = (float)c.fg[k] - c.bg[k]; vv += v[k]*v[k]; }
    for (int r = 0; r < h && vv > 0; r++) for (int i = 0; i < w; i++) {
        const uint8_t *p = AT(r,i);
        if (dist3(p, c.bg) <= 60) continue;
        float t = 0, off = 0;
        for (int k = 0; k < 3; k++) t += ((float)p[k] - c.bg[k]) * v[k];
        t /= vv; if (t < 0) t = 0; if (t > 1) t = 1;
        for (int k = 0; k < 3; k++) { float e = (float)p[k] - c.bg[k] - t*v[k]; off += e < 0 ? -e : e; }
        odd += off > 60;
    }
    c.odd = (float)odd / c.ink;
    /* How much of it is solid far beyond the width of a letter's stroke. */
    int side = h * 32 / 100 < 6 ? 6 : h * 32 / 100, solid = 0, half = dist3(c.fg, c.bg) * 55 / 100;
    int *deep = calloc((size_t)w, sizeof(int));
    if (deep) for (int r = 0; r < h; r++) {
        int across = 0;
        for (int i = 0; i < w; i++) {
            across = dist3(AT(r,i), c.bg) > half ? across + 1 : 0;
            deep[i] = across >= side ? deep[i] + 1 : 0;
            solid += deep[i] >= side;
        }
    }
    free(deep);
    c.solid = (float)solid / c.area;
    #undef AT
    #undef BIN
    return c;
}

int lt_column_is(const uint8_t *s, int stride, int x, int y0, int y1, const uint8_t *color, int reach) {
    for (int y = y0; y < y1; y++)
        if (dist3(s + (size_t)y*stride + (size_t)x*4, color) > reach) return 0;
    return 1;
}

int lt_row_share(const uint8_t *s, int stride, int y, int x0, int x1, const uint8_t *color, int reach) {
    int n = 0;
    for (int x = x0; x < x1; x++) n += dist3(s + (size_t)y*stride + (size_t)x*4, color) <= reach;
    return x1 > x0 ? n * 100 / (x1 - x0) : 0;
}

int lt_bounds(const uint8_t *s, int stride, int x0, int y0, int x1, int y1, const uint8_t *bg, int *out) {
    int l = x1, r = -1, t = y1, b = -1;
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++)
        if (dist3(s + (size_t)y*stride + (size_t)x*4, bg) > 24) {
            if (x < l) l = x;
            if (x > r) r = x;
            if (y < t) t = y;
            if (y > b) b = y;
        }
    out[0] = l; out[1] = t; out[2] = r + 1; out[3] = b + 1;
    return r >= 0;
}

/* ---- Taking text out ---- */

void lt_mark(const uint8_t *s, int stride, int px, int py, int pw, int ph,
             int x0, int y0, int x1, int y1, const uint8_t *bg, uint8_t *mask) {
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > pw) x1 = pw;
    if (y1 > ph) y1 = ph;
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) {
        if (bg && dist3(s + (size_t)(py+y)*stride + (size_t)(px+x)*4, bg) <= 24) continue;
        for (int dy = -1; dy <= 1; dy++) for (int dx = -2; dx <= 2; dx++) {
            int nx = x + dx, ny = y + dy;
            if (nx >= 0 && ny >= 0 && nx < pw && ny < ph) mask[(size_t)ny*pw+nx] = 1;
        }
    }
}

void lt_fill(const uint8_t *s, int stride, int px, int py, int pw, int ph,
             const uint8_t *mask, const uint8_t *bg, uint8_t *o) {
    memset(o, 0, (size_t)pw * ph * 4);
    for (int y = 0; y < ph; y++) {
        const uint8_t *row = s + (size_t)(py+y)*stride + (size_t)px*4, *m = mask + (size_t)y*pw;
        uint8_t *q = o + (size_t)y*pw*4;
        for (int x = 0; x < pw; ) {
            if (!m[x]) { x++; continue; }
            int a = x;
            while (x < pw && m[x]) x++;
            const uint8_t *L = a > 0 ? row + (a-1)*4 : 0, *R = x < pw ? row + x*4 : 0;
            if (!L) L = R ? R : bg;
            if (!R) R = L;
            /* On a plain background both ends are that background; keep it exact. */
            if (dist3(L, bg) <= 24 && dist3(R, bg) > 24) R = L;
            else if (dist3(R, bg) <= 24 && dist3(L, bg) > 24) L = R;
            int n = x - a + 1;
            for (int i = a; i < x; i++) {
                int t = i - a + 1;
                for (int k = 0; k < 3; k++) q[i*4+k] = (uint8_t)((L[k]*(n-t) + R[k]*t + n/2) / n);
                q[i*4+3] = 255;
            }
        }
    }
}

double lt_likeness(const uint8_t *a, const uint8_t *b, int n, double *massA, double *massB) {
    double dot = 0, aa = 0, bb = 0, sa = 0, sb = 0;
    for (int i = 0; i < n; i++) {
        double p = a[i], q = b[i];
        dot += p*q; aa += p*p; bb += q*q; sa += p; sb += q;
    }
    *massA = sa; *massB = sb;
    return aa > 0 && bb > 0 ? dot * dot / (aa * bb) : 0;
}

int lt_unline(const uint8_t *s, int stride, int w, int h, int x0, int y0, int x1, int y1,
              int least, int thick, uint8_t *out, uint8_t *luma) {
    if (x0 < 0) x0 = 0;
    if (x1 > w) x1 = w;
    if (y0 < 2) y0 = 2;
    if (y1 > h - 2) y1 = h - 2;
    int found = 0;
    #define PX(x, y) (s + (size_t)(y)*stride + (size_t)(x)*4)
    for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; ) {
            const uint8_t *c = PX(x, y);
            int e = x + 1;
            while (e < x1 && dist3(PX(e, y), c) <= 24) e++;
            int a = x;
            x = e;
            if (e - a < least) continue;
            /* The row above is something else, or this is the background or the inside of a box. */
            int other = 0;
            for (int i = a; i < e; i++) other += dist3(PX(i, y-1), c) > 40;
            if (other * 100 < (e - a) * 55) continue;
            int end = y + 1;
            for (; end < h - 1 && end - y <= thick; end++) {
                int same = 0;
                for (int i = a; i < e; i++) same += dist3(PX(i, end), c) <= 40;
                if (same * 100 < (e - a) * 80) break;
            }
            if (end - y > thick) continue;
            other = 0;
            for (int i = a; i < e; i++) other += dist3(PX(i, end), c) > 40;
            if (other * 100 < (e - a) * 55) continue;
            found++;
            if (!out) continue;
            /* A blended row on either side belongs to it as well. */
            int top = y, foot = end;
            #define EVEN(row, next) ({ int n_ = 0; const uint8_t *m_ = PX((a + e) / 2, row); \
                for (int i = a; i < e; i++) n_ += dist3(PX(i, row), m_) <= 24 && dist3(PX(i, row), PX(i, next)) > 24; n_ * 100 > (e - a) * 70; })
            if (top > 2 && EVEN(top-1, top-2)) top--;
            if (foot < h - 2 && EVEN(foot, foot+1)) foot++;
            for (int i = a; i < e; i++) {
                const uint8_t *up = PX(i, top-1), *down = PX(i, foot);
                const uint8_t *p = dist3(up, down) <= 60 || dist3(up, c) > dist3(down, c) ? up : down;
                for (int row = top; row < foot; row++) {
                    uint8_t *q = out + (size_t)row*stride + (size_t)i*4;
                    q[0] = p[0]; q[1] = p[1]; q[2] = p[2];
                    luma[(size_t)row*w + i] = (uint8_t)((p[0]*29 + p[1]*150 + p[2]*77) >> 8);
                }
            }
        }
    }
    #undef PX
    #undef EVEN
    return found;
}
