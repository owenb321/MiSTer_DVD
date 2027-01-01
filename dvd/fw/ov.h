/* ov.h -- the overlays' turns, and the seek bar's decisions (docs/firmware_model.md 7d), ported
 * from dvd/seek_bar.sv, which stays as the bench oracle (bench/dvd/run_fw_ov.sh). The status
 * line and popups are hud.h's. The drawing is dvd/ov_draw.sv's; this writes its registers, its
 * notch words and its text cells, and nothing per pixel.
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
 *     room, so the 5,400-cycle budget holds. A full set of 100 notches takes ~45 ms. Until
 *     the new set is ready the OLD notches stay up; seek_bar blanked them.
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
    uint32_t tgt, tsec;             /* OUT_BAR_TGT, OUT_SEC2 as main last wrote them */
    uint32_t cols, pop_t0;          /* cols, flags: as last written (the block resets */
    uint8_t  flags, pop;            /*              hidden) */
    uint8_t  ph, p, n;              /* a notch conversion: OV_PH_*, where it is, its count */
    uint8_t  tick_n;                /* the set on screen: its count, 0 = none */
    uint8_t  step, up;              /* the next turn's work, OV_S_*; the bar is wanted */
    uint8_t  fresh, curs;           /* OV_FR_*: worked out since its part was hidden; the
                                     * cursor is shown */
    uint8_t  back;                  /* the turn a notch step followed */
    uint8_t  geo;                   /* the raster's size changed */
    uint8_t  skip;                  /* turns given up in a row */
    uint8_t  lg, lgt, nud;          /* logo.h: 0 after a reset, 1 waiting out LG_DLY, 2 shown; a
                                     * refresh, an Angle press to act on */
    /* hud.h: the status line and the popup */
    uint8_t  svis, pvis;            /* each is wanted on screen */
    uint8_t  persist, show;         /* Display's toggle; a transport event's 2.5 s */
    uint8_t  paused, pshow;         /* the pause as last seen; its own latch */
    uint8_t  pt, pt_on, ld, pr;     /* the slot's type (PT_*), taken; a mount to act on; the
                                     * type being formatted */
    uint8_t  tx, tvis;              /* cdtext.h: TX_*; its rows are wanted with the line */
    uint32_t show_t0, pt_t0;
    uint8_t  row[32] __attribute__((aligned(4)));   /* the row being formatted, a glyph a byte */
} ov_t;
/* a round of turns, in this order; the ones with nothing to do are left out */
#define OV_S_CTL     0u
#define OV_S_LOGO    1u             /* a refresh's move, soon after it: two parts */
#define OV_S_LOGO2   2u
#define OV_S_GEO     3u             /* a new raster size or chapter list, only then */
#define OV_S_SLOT    4u
#define OV_S_HIDE    5u             /* what is no longer wanted goes at once */
#define OV_S_POP     6u             /* the popup row, first: it answers a press. Two parts, */
#define OV_S_POP2    7u
#define OV_S_POPE    8u             /* then on screen */
#define OV_S_FILL    9u
#define OV_S_CURS    10u
#define OV_S_STAT    11u             /* the status line: four parts, then on screen */
#define OV_S_STAT1   12u
#define OV_S_STAT2   13u
#define OV_S_STAT3   14u
#define OV_S_STATE   15u
#define OV_S_TXT     16u             /* an audio CD's names (cdtext.h): what to show, */
#define OV_S_TXTC    17u             /* a piece of the copy, */
#define OV_S_TXTR    18u             /* a row on screen */
#define OV_S_FLAGS   19u             /* the bar's */
#define OV_S_TICKS   20u
#define OV_FR_FILL   1u
#define OV_FR_CURS   2u
#define OV_FR_STAT   4u
#define OV_FR_POP    8u
#define OV_FR_TXT    16u
#define OV_PH_IDLE   0u
#define OV_PH_CLEAR  1u
#define OV_PH_CONV   2u
#define OV_PH_MARK   3u
#define OV_PH_EMIT   4u

static FW_XDATA uint32_t xd_tick[OV_MAXTICK];  /* each chapter's column, in program order */
static FW_XDATA uint32_t xd_notch[32];         /* the set being built, 16 columns a word */

/* A turn reads its own inputs: handed over in a struct they cost every turn ~150 cycles. */
static scrub_t scr;                            /* player.c's (scrub.h) */
/* the track's own span while a track table navigates (player.c; toc_bounds) */
static uint32_t ov_trk(uint32_t *s, uint32_t *e);
typedef void (*ov_turn_t)(ov_t *);
#include "hud.h"
#include "logo.h"
#include "cdtext.h"

/* the column of v: nine steps of long division, since delta <= span */
FW_XOV FW_LINE static uint32_t ov_col(uint32_t v)
{
    uint32_t first = FW_IN(IN_T_FIRST), last = FW_IN(IN_T_LAST), ts, te;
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

/* one step of a conversion: eight words cleared, one chapter's column, four of them marked, or
 * eight words shown */
FW_XOV static void ov_ticks(ov_t *o)
{
    uint32_t p = o->p, end = o->n;
    if (o->ph == OV_PH_CONV) {
        uint32_t cell = (sk_map(p) >> 16) & 0xffu;
        xd_tick[p++] = ov_col(xd_cfirst[cell ? cell - 1u : 0u]);
    } else if (o->ph == OV_PH_MARK) {
        for (uint32_t e = p + 4u; p < e && p < end; p++) {
            uint32_t c = xd_tick[p], m = 3u << (c & 15u);    /* a pair of columns, 512 on dropped */
            if (c < 512u) xd_notch[c >> 4] |= m & 0xffffu;
            if (m >> 16 && c < 511u) xd_notch[(c >> 4) + 1u] |= 1u;
        }
    } else {
        end = 32u;
        for (uint32_t e = p + 8u; p < e; p++) {
            if (o->ph == OV_PH_CLEAR) xd_notch[p] = 0;
            else FW_OV(OV_NOTCH + p) = xd_notch[p];
        }
    }
    o->p = (uint8_t)p;
    if (p < end) return;
    o->p = 0;
    if (o->ph == OV_PH_EMIT) { o->tick_n = o->n; o->ph = OV_PH_IDLE; }
    else o->ph++;
}

FW_XOV static void ov_geo(ov_t *o)
{
    uint32_t w = o->g & OVG_WH, h = (o->g >> OVG_H_SH) & OVG_WH;
    uint32_t bw = w >= 544u ? 512u : 256u, x0 = ((w - bw) & 0xfffu) >> 1;
    o->geo = 0;
    FW_OV(OV_BOX)    = x0 | ((x0 + bw) & 0xfffu) << 12;
    FW_OV(OV_ROWS)   = ((h - 64u) & 0xfffu) | ((h - 78u) & 0xfffu) << 12;
    FW_OV(OV_POPROW) = (h - 112u) & 0xfffu;
    FW_OV(OV_INFROW) = (h - 208u) & 0xfffu;
    if (FW_EVENTS & EV_PGC) {                  /* the maps are complete (the reader's order) */
        FW_EVENTS = EV_PGC;
        uint32_t n = FW_IN(IN_OV) & 0xffu;
        o->n = (uint8_t)(n > OV_MAXTICK ? OV_MAXTICK : n);
        o->p = 0; o->ph = n ? OV_PH_CLEAR : OV_PH_IDLE;
        if (!n) o->tick_n = 0;
    }
}

FW_XOV static void ov_cols(ov_t *o, uint32_t cols, uint32_t bit)
{
    if (cols != o->cols) { FW_OV(OV_COLS) = cols; o->cols = cols; }
    o->fresh |= (uint8_t)bit;
}
FW_XOV static void ov_fill(ov_t *o)
{
    uint32_t v = scr_bar_active(&scr) ? scr.bar_base : FW_IN(IN_CUR_RBN);
    ov_cols(o, (o->cols & ~0x3ffu) | ov_col(v), OV_FR_FILL);
}
FW_XOV static void ov_curs(ov_t *o)
{
    uint32_t chap = FW_IN(IN_CHAP), pgm = chap & 0xffu, c = 0;
    o->curs = 1;
    if (scr_bar_active(&scr)) c = ov_col(o->tgt);
    else if ((chap & CHAP_PREV) && !(FW_IN(IN_OV_GEO) & OVG_NOTICK) && pgm != 0 && pgm <= o->tick_n)
        c = xd_tick[pgm - 1u];
    else o->curs = 0;
    ov_cols(o, (o->cols & 0x3ffu) | c << 10, OV_FR_CURS);
}

static inline uint32_t ov_unwanted(const ov_t *o)      /* OV_FR_* */
{
    return (o->up ? 0u : OV_FR_FILL | OV_FR_CURS) | (o->svis ? 0u : OV_FR_STAT)
         | (o->pvis ? 0u : OV_FR_POP) | (o->svis && o->tvis ? 0u : OV_FR_TXT);
}
/* What is on screen. Each part appears when everything it shows has been worked out since it was
 * hidden, so it never shows a stale value. */
FW_XOV static void ov_flags(ov_t *o)
{
    uint32_t g = o->g, fl = (g & OVG_WH) >= 544u ? OV_F_WIDE : 0u;
    uint32_t f = o->fresh & ~ov_unwanted(o);
    o->fresh = (uint8_t)f;
    if ((f & 3u) == 3u)
        fl |= OV_F_BAR | (o->tick_n != 0 && !(g & OVG_NOTICK) ? OV_F_TICKS : 0u)
            | (o->curs ? OV_F_CURS : 0u);
    if (f & OV_FR_STAT) fl |= OV_F_STAT;
    if (f & OV_FR_POP)  fl |= OV_F_POP;
    if (f & OV_FR_TXT)  fl |= OV_F_TXT;
    if (fl != o->flags) { FW_OV(OV_FLAGS) = fl; o->flags = (uint8_t)fl; }
    o->live = o->up | o->pop | o->ph | o->svis | o->show | o->pt_on | o->ld;
}

/* the events and the timers */
FW_XOV static void ov_ctl(ov_t *o)
{
    uint32_t g = FW_IN(IN_OV_GEO), now = FW_CYCLES, ba = scr_bar_active(&scr), ev = FW_EVENTS & EV_OVCTL;
    if (ev) FW_EVENTS = ev;
    if (ev & EV_SHOW) { o->pop = 1; o->pop_t0 = now; }
    else if (o->pop && now - o->pop_t0 >= OV_POP) o->pop = 0;
    if ((g ^ o->g) & (OVG_WH | OVG_WH << OVG_H_SH)) o->geo = 1;
    if ((g ^ o->g) & OVG_TICK) o->lgt = 1;
    if (ev & EV_NUDGE) o->nud = 1;
    o->g = g;
    hud_vis(o, ev, g, ba, now);
    o->up = !(g & OVG_MENU) && (o->pop || ba || o->pshow || (g & OVG_TRICK)
                                || ((g & OVG_CDDA) && o->persist));
    o->live = 1;                               /* the round is finished, whatever it finds */
}

FW_XOV static void ov_state(ov_t *o) { hud_emit(o, 0); ov_flags(o); }
FW_XOV static void ov_pope(ov_t *o)  { hud_emit(o, 1); ov_flags(o); }

/* One turn: ONE piece of work, so the pass that carries it stays inside its budget. Each is
 * about a thousand cycles, a good part of it fetching its own code from DDR3, which is why the
 * dispatch is a table: as a chain of tests over three functions it cost ~500. An update is seen
 * after a round of seventeen turns at most (~2.5 ms), or twice that while notches are built: a
 * fraction of a video frame. In DDR3: call only with fw_xok(). */
FW_XSTR ov_turn_t ov_turn[OV_S_TICKS + 1u] = {              /* by OV_S_* */
    ov_ctl, ov_logo, ov_logo2, ov_geo, hud_slot, ov_flags, hud_popup, hud_popup2, ov_pope, ov_fill, ov_curs,
    hud_stat, hud_stat1, hud_stat2, hud_stat3, ov_state, ov_txt, ov_txtc, ov_txtr,
    ov_flags, ov_ticks };
/* the next turn with something to do, and a notch step in between each while a set is built. An
 * event starts the round again: a press must find the popup slot as the last one left it, and a
 * row half formatted is on no screen yet. */
FW_XOV static void ov_next(ov_t *o)
{
    uint32_t s = o->step;
    if (s > OV_S_SLOT && FW_EVENTS >> EV_OV_SH) { o->step = OV_S_CTL; return; }
    if (o->ph && s != OV_S_TICKS) { o->back = (uint8_t)s; o->step = OV_S_TICKS; return; }
    if (s == OV_S_TICKS) s = o->back;
    s++;
    if (s == OV_S_LOGO && !o->lgt) s = OV_S_GEO;
    if (s == OV_S_GEO && !o->geo && !(FW_EVENTS & EV_PGC)) s = OV_S_SLOT;
    if (s == OV_S_HIDE && !(o->fresh & ov_unwanted(o))) s = OV_S_POP;
    if (s == OV_S_POP && !o->pvis) s = OV_S_FILL;
    if (s == OV_S_FILL && !o->up) s = OV_S_STAT;
    if (s == OV_S_STAT && !o->svis) s = OV_S_FLAGS;
    if (s == OV_S_TXT && !(o->g & OVG_CDDA) && !o->tvis) s = OV_S_FLAGS;
    if (s == OV_S_TXTC && (o->tx & (TX_ON | TX_RDY | TX_BAD)) != TX_ON) s = OV_S_TXTR;
    if (s == OV_S_TXTR && !(o->tvis && ct.dirty)) s = OV_S_FLAGS;
    if (s > OV_S_FLAGS) s = OV_S_CTL;
    o->step = (uint8_t)s;
}

/* Hidden, with nothing new, the overlays take no turn at all: a turn's code pushes the main
 * loop's out of the 4 KiB I-cache, which cost every idle pass ~400 cycles. */
static inline uint32_t ov_wanted(const ov_t *o, uint32_t ev, uint32_t g, uint32_t ba)
{
    return o->live | ev >> EV_OV_SH | (g ^ o->g) | ba | (g & (OVG_WARN | OVG_DBG));
}

/* The overlays give way: a pass already OV_BUSY cycles long leaves them for the next one, 8
 * times at most (a reader job's slices are long for as long as the job runs). Their events
 * are sticky, so nothing is lost by it. */
#define OV_BUSY      3500u      /* + the longest turn (~1,850) = 5,350 */
#define OV_SKIPS     8u

#endif
