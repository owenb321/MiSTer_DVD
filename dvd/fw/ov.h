/* ov.h -- the seek bar's decisions (docs/firmware_model.md 7c "the overlays"), ported from
 * dvd/seek_bar.sv, which stays as the bench oracle (bench/dvd/run_fw_ov.sh). The drawing is
 * dvd/ov_draw.sv's; this writes its registers, its notch words, and nothing per pixel.
 *
 * The model, as seek_bar's: a column is ((v clamped to the span) - first) * 512 / span, 0..512,
 * span = last - first, or 1 when that is not positive. The bar is up while a scrub owns it,
 * while a pause holds it, while a source with no picture holds it, and OV_POP cycles after an
 * event; never over a menu. The fill is the live playhead, or the scrub's base; the cursor the
 * scrub's target, or the chapter burst's projected chapter.
 *
 * Kept deliberately: the notches are converted once per loaded PGC, against the span of that
 * moment; 100 at most (99 is the spec's most programs, but the count shown may be a title's
 * PTTs); a program map entry of 0 reads as cell 1.
 *
 * Differences from the RTL:
 *   - everything is a few passes late: one piece of work a pass, and only in a pass with
 *     room, so the 5,400-cycle budget holds. A full set of 100 notches takes ~30 ms. Until the new set is ready the OLD notches stay up; seek_bar blanked them.
 *     A chapter skip inside one title therefore does not blink its notches;
 *   - ★ A CELL PAST 128 GETS ITS OWN NOTCH. seek_bar indexed its cell table with 7 bits, so
 *     program N in cell 130 was marked at cell 2's start. 255 cells is the spec's most;
 *   - on a track table the span is this module's own (toc_bounds), not IN_T_FIRST: that one
 *     opens to the whole disc while a skip is in flight (emu's cdda_skip_hold), and the bar
 *     never followed it there.
 * Nothing here runs while the bar is hidden but the notch conversion and a few compares.
 */
#ifndef OV_H
#define OV_H
#include <stdint.h>
#include "xdata.h"

#define FW_OV(a)     (*(volatile uint32_t *)(0x2000C000u + 4u * (a)))   /* write only */
/* dvd/ov_draw.sv's map */
#define OV_NOTCH     0x40u
#define OV_FLAGS     0x60u
#define OV_BOX       0x61u
#define OV_ROWS      0x62u
#define OV_POPROW    0x63u
#define OV_COLS      0x64u
#define OV_F_TICKS   0x01u
#define OV_F_CURS    0x02u
#define OV_F_BAR     0x10u
#define OV_F_WIDE    0x20u

/* contiguous (link.ld), so a turn's lines never alias each other in the I-cache */
#define FW_XOV __attribute__((noinline, cold, section(".xtext.ov")))
#ifndef OV_POP
#define OV_POP       67500000u      /* seek_bar's POP_TICKS: 2.5 s of clk_sys */
#endif
#define OV_MAXTICK   100u

typedef struct {
    uint32_t g;                     /* IN_OV_GEO as last acted on */
    uint32_t live;                  /* up, timing a popup or building notches: take turns */
    uint32_t tgt;                   /* OUT_BAR_TGT as main last wrote it */
    uint32_t cols, pop_t0;          /* cols, flags: as last written (the block resets */
    uint8_t  flags, pop;            /*              hidden) */
    uint8_t  ph, p, n;              /* a notch conversion: OV_PH_*, where it is, its count */
    uint8_t  tick_n;                /* the set on screen: its count, 0 = none */
    uint8_t  step, up;              /* the next turn's work, OV_S_*; the bar is wanted */
    uint8_t  fresh, curs;           /* columns worked out since it was hidden (3 = both);
                                     * the cursor is shown */
    uint8_t  back;                  /* the turn a notch step followed */
    uint8_t  skip;                  /* turns given up in a row */
} ov_t;
#define OV_S_CTL     0u
#define OV_S_FILL    1u
#define OV_S_CURS    2u
#define OV_S_TICKS   3u
#define OV_PH_IDLE   0u
#define OV_PH_CLEAR  1u
#define OV_PH_CONV   2u
#define OV_PH_EMIT   3u

static FW_XDATA uint32_t xd_tick[OV_MAXTICK];  /* each chapter's column, in program order */
static FW_XDATA uint32_t xd_notch[32];         /* the set being built, 16 columns a word */

typedef struct {
    uint32_t bar_active, tgt;                  /* the scrub (scrub.h): its base is IN's */
    uint32_t base, cur, first, last;           /* the playhead and the title's span */
    uint32_t chap, now;                        /* IN_CHAP, the clock */
} ov_in_t;
/* the track's own span while a track table navigates (player.c; toc_bounds) */
static uint32_t ov_trk(uint32_t *s, uint32_t *e);

/* the column of v: nine steps of long division, since delta <= span */
FW_XOV static uint32_t ov_col(uint32_t v, const ov_in_t *in)
{
    uint32_t first = in->first, last = in->last, ts, te;
    if (ov_trk(&ts, &te)) { first = ts; if (te < last) last = te; }
    uint32_t span = last > first ? last - first : 1u;
    uint32_t r = v <= first ? 0u : v >= last ? span : v - first, q = 0;
    if (r == span) return 512u;
    for (uint32_t i = 0; i < 9; i++) {
        uint32_t c = r >> 31;                  /* the bit the doubling loses */
        r <<= 1; q <<= 1;
        if (c || r >= span) { r -= span; q |= 1u; }
    }
    return q;
}

/* one step of a conversion: eight words cleared, one chapter, or eight words shown */
FW_XOV static void ov_ticks(ov_t *o, const ov_in_t *in)
{
    uint32_t p = o->p;
    if (o->ph == OV_PH_CONV) {
        if (p < o->n) {
            uint32_t cell = (sk_map(p) >> 16) & 0xffu;
            uint32_t c = ov_col(xd_cfirst[cell ? cell - 1u : 0u], in);
            xd_tick[p] = c;
            for (uint32_t x = c; x < c + 2u && x < 512u; x++) xd_notch[x >> 4] |= 1u << (x & 15u);
            if (++p < o->n) { o->p = (uint8_t)p; return; }
        }
    } else {
        for (uint32_t e = p + 8u; p < e; p++) {
            if (o->ph == OV_PH_CLEAR) xd_notch[p] = 0;
            else FW_OV(OV_NOTCH + p) = xd_notch[p];
        }
        if (p < 32u) { o->p = (uint8_t)p; return; }
        if (o->ph == OV_PH_EMIT) { o->tick_n = o->n; o->ph = OV_PH_IDLE; return; }
    }
    o->p = 0; o->ph++;
}

FW_XOV static void ov_geo(uint32_t geo)
{
    uint32_t w = geo & 0xfffu, h = (geo >> 12) & 0xfffu;
    uint32_t bw = w >= 544u ? 512u : 256u, x0 = ((w - bw) & 0xfffu) >> 1;
    FW_OV(OV_BOX)    = x0 | ((x0 + bw) & 0xfffu) << 12;
    FW_OV(OV_ROWS)   = ((h - 64u) & 0xfffu) | ((h - 78u) & 0xfffu) << 12;
    FW_OV(OV_POPROW) = (h - 112u) & 0xfffu;
}

FW_XOV static void ov_cols(ov_t *o, uint32_t cols, uint32_t bit)
{
    if (cols != o->cols) { FW_OV(OV_COLS) = cols; o->cols = cols; }
    o->fresh |= (uint8_t)bit;
}
FW_XOV static void ov_fill(ov_t *o, const ov_in_t *in)
{
    ov_cols(o, (o->cols & ~0x3ffu)
               | ov_col(in->bar_active ? in->base : in->cur, in), 1u);
}
FW_XOV static void ov_curs(ov_t *o, const ov_in_t *in)
{
    uint32_t pgm = in->chap & 0xffu, c = 0;
    o->curs = 1;
    if (in->bar_active) c = ov_col(in->tgt, in);
    else if ((in->chap & CHAP_PREV) && !(FW_IN(IN_OV_GEO) & OVG_NOTICK) && pgm != 0 && pgm <= o->tick_n)
        c = xd_tick[pgm - 1u];
    else o->curs = 0;
    ov_cols(o, (o->cols & 0x3ffu) | c << 10, 2u);
}

/* the events, the timer, the box and the flags. The bar appears when both its columns have
 * been worked out since it was hidden, so it never shows a stale one. */
FW_XOV static void ov_ctl(ov_t *o, const ov_in_t *in)
{
    uint32_t g = FW_IN(IN_OV_GEO), now = in->now, ev = FW_EVENTS & (EV_SHOW | EV_PGC);
    if (ev) FW_EVENTS = ev;
    if (ev & EV_SHOW) { o->pop = 1; o->pop_t0 = now; }
    else if (o->pop && now - o->pop_t0 >= OV_POP) o->pop = 0;
    if (ev & EV_PGC) {                         /* the maps are complete (the reader's order) */
        uint32_t n = FW_IN(IN_OV) & 0xffu;
        o->n = (uint8_t)(n > OV_MAXTICK ? OV_MAXTICK : n);
        o->p = 0; o->ph = n ? OV_PH_CLEAR : OV_PH_IDLE;
        if (!n) o->tick_n = 0;
    }
    if ((g ^ o->g) & 0xffffffu) ov_geo(g);
    o->g = g;
    uint32_t fl = (g & 0xfffu) >= 544u ? OV_F_WIDE : 0u;
    o->up = (o->pop || in->bar_active || (g & (OVG_PAUSE | OVG_FORCE))) && !(g & OVG_MENU);
    if (!o->up) o->fresh = 0;
    if (o->fresh == 3u)
        fl |= OV_F_BAR | (o->tick_n != 0 && !(g & OVG_NOTICK) ? OV_F_TICKS : 0u)
            | (o->curs ? OV_F_CURS : 0u);
    if (fl != o->flags) { FW_OV(OV_FLAGS) = fl; o->flags = (uint8_t)fl; }
    o->live = o->up | o->pop | o->ph;
}

/* One turn: ONE piece of work, so the pass that carries it stays inside its budget. Each is
 * a few hundred cycles, most of it fetching its own code from DDR3. An update is seen after
 * a round of four turns at most: ~1 ms, a fraction of a video frame.
 * In DDR3: call only with fw_xok(). */
FW_XOV static void ov_pass(ov_t *o, const ov_in_t *in)
{
    uint32_t s = o->step;
    o->skip = 0;
    if (s == OV_S_CTL) ov_ctl(o, in);
    else if (s == OV_S_FILL) ov_fill(o, in);
    else if (s == OV_S_CURS) ov_curs(o, in);
    else ov_ticks(o, in);
    /* the next one with something to do: a round of control, fill and cursor, and a notch
     * step in between each while a set is being built */
    if (o->ph && s != OV_S_TICKS) { o->back = (uint8_t)s; o->step = OV_S_TICKS; return; }
    if (s == OV_S_TICKS) s = o->back;
    o->step = (uint8_t)(!o->up || s == OV_S_CURS ? OV_S_CTL : s + 1u);
}

/* Hidden, with nothing new, the overlays take no turn at all: a turn's code pushes the main
 * loop's out of the 4 KiB I-cache, which cost every idle pass ~400 cycles. */
static inline uint32_t ov_wanted(const ov_t *o, uint32_t ev, uint32_t g, uint32_t ba)
{
    return o->live | (ev & (EV_SHOW | EV_PGC)) | (g ^ o->g) | ba;
}

/* The overlays give way: a pass already OV_BUSY cycles long leaves them for the next one, 8
 * times at most (a reader job's slices are long for as long as the job runs). Their events
 * are sticky, so nothing is lost by it. */
#define OV_BUSY      3950u      /* + the longest turn (a notch step, ~1,100) < 5,400 */
#define OV_SKIPS     8u

#endif
