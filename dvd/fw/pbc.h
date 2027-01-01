/* pbc.h -- White Book playback control: the menus of a VCD 2.0 or an SVCD (docs/vcd_svcd.md).
 *
 * The disc is a graph of lists (rd_vcd.h has them in xd_ifo). A PLAY list plays its items one
 * after the other, then goes on to its Next. A SELECTION list plays one item, a still or a short
 * film, and waits for a number; it gives up after its time and goes to its Timeout. An END list
 * stops the disc. An item is a film (2..99), an entry point in one, played TO THE END OF ITS FILM
 * and not to the next entry (100..599), or a segment (1000..2979). Prev, Next, Return and the
 * numbers are links, offsets of other lists; 0xFFFF is "nothing here".
 *
 * Without lists, or with Disc Menus off, the disc plays from its first film to its end and
 * Prev/Next step over the entry points. In a play list they step over its items, and only from
 * the last (first) one follow the list's link; an SVCD's first step over the entry points inside
 * the item. In a selection list they are its links. Ours: where a list has no such link they
 * step over the film's entry points, too, rather than do nothing.
 *
 * The disc's rules kept on purpose: a selection made while a "delayed" list's item still plays
 * waits for its end; a Timeout without a link picks a number at random; a wait of 255 is for
 * ever; a loop count of 0 is for ever. Ours: a silent still is shown once however many loops it
 * asks for (it would only be decoded again), and a play list's play time is taken as its item's
 * end only when more than three seconds of the item are left, because discs write the item's own
 * length there, rounded down.
 */
#pragma once
#ifndef FW_HOST
#include "hli.h"
#endif
#define PB_OFF    0xFFFFu
#define PB_MULTI  0xFFFEu                      /* Default: the entry being played picks the number... */
#define PB_MULTIN 0xFFFDu                      /* ...and there are no number keys */
#ifndef PB_TICK                                /* a bench has its own */
#define PB_TICK   270000u                      /* cycles: the timers count in 10 ms */
#endif
#define PB_DRY    30u                          /* the film is over this long after the buffers ran dry */
#define PB_WD     500u                         /* or this long after its last byte (lin_junction.sv's numbers) */
#define PB_LOOK   200u                         /* a film without the second stream the viewer chose shows it by then */
#define PB_FRESH  10u
#define PB_STALE  70u                          /* by now the clock is this stream's */
#define PB_DIGIT  150u                         /* a second digit may follow for this long */

enum { K_UP = 10, K_DN, K_LF, K_RT, K_SEL, K_RET = 17, K_MENU, K_TITLE, K_NEXT, K_PREV };
enum { PB_LINEAR, PB_LIST, PB_STOP };          /* no lists; in one; past an end list */
enum { PS_PLAY, PS_WAIT, PS_HOLD };            /* the item plays; its wait runs; nothing will happen */

typedef struct {
    uint32_t mode, st, o, type;                /* o: the list's byte in xd_ifo */
    uint32_t i, n;                             /* the item, of how many */
    uint32_t loops, wait;                      /* turns left (0: for ever), what is left of the wait */
    uint32_t start, end, sid, trk;             /* what plays: file sectors, stream, film (0: a segment) */
    uint32_t dry, wd, t, lim, cut;             /* end-of-item timers; ticks played; the play time's limit; past it */
    uint32_t pend;                             /* a selection waiting for its item's end; PB_OFF: none */
    uint32_t menu;                             /* the last selection list: where Menu goes */
    uint32_t num, dig, digt;                   /* the number shown; a first digit, and its time left */
    uint32_t pop, popped, shown;               /* counts: the number changed; hud.h has shown it; the number */
    uint32_t aud, seen;                        /* Audio's choice, stream * 3 + channels; streams met in this film */
    uint32_t sub;                              /* Subtitle's: 0 off, 1-4 an SVCD's streams, 5-8 a CVD's */
    uint32_t pal, box;                         /* the item's lines are PAL's; a number's box is drawn */
    uint32_t tn, ts, tl, ta, tage, tq[8];      /* auto pauses to come: how many, the count, the last; the first's: seen before, age */
    uint32_t tk;                               /* trick play may take what plays */
    uint32_t ap, apw;                          /* the disc has paused itself; for how long yet, VC_NONE: for ever */
    uint32_t gen;                              /* our track table's, in the store; 16: not seen yet */
    uint32_t t10, key, out, rnd, on;           /* bookkeeping: tick, key and output words, Disc Menus */
} pbc_t;
static FW_XGP pbc_t pb;
static void own_scrub(void);                   /* player.c */
static uint32_t own_trick(uint32_t now, uint32_t job);
#define PB_SEL (pb.type == 0x18u || pb.type == 0x1Au)
#ifndef PB_NO_SUB                              /* bench/dvd/vcd_fw_host.cpp: the menus alone */
#include "pbsub.h"
#endif

FW_XMEM static __attribute__((noinline)) uint32_t p16(uint32_t o) { return o + 2u <= vc.psd ? i16(o) : PB_OFF; }
FW_XMEM static __attribute__((noinline)) uint32_t p8(uint32_t o) { return o < vc.psd ? xd_ifo[o] : 0u; }

/* Audio: the stream as recorded, its left channel alone, its right, then the same of a second
 * stream if there is one. Always all three: a disc with a language a side, or a karaoke voice on
 * one of them, is as a rule marked plain stereo. */
FW_XMEM static uint32_t pb_naud(void) { return (pb.seen & 1u) || pb.aud >= 3u ? 2u : 1u; }
FW_XMEM static void pb_audio(void)
{
    pb.aud = pb.aud == 5u || (pb.aud == 2u && !(pb.seen & 1u)) ? 0u : pb.aud + 1u;
}
/* Subtitle: off, then every stream met. *n of *nn: the choice's place among them */
FW_XMEM static void pb_nsub(uint32_t *n, uint32_t *nn)
{
    *n = *nn = 0;
    for (uint32_t i = 1; i <= 8u; i++) {
        if (!(pb.seen >> i & 1u) && i != pb.sub) continue;
        ++*nn;
        if (i == pb.sub) *n = *nn;
    }
}
FW_XMEM static void pb_subt(void)
{
    do pb.sub = pb.sub == 8u ? 0u : pb.sub + 1u; while (pb.sub && !(pb.seen >> pb.sub & 1u));
}
FW_XMEM static void pb_out(void)
{
    uint32_t w = pb.sid | (uint32_t)(pb.mode == PB_LIST && PB_SEL) << VCD_O_MENU, a = pb.aud;
    if (a >= 3u) { a -= 3u; if ((pb.seen & 1u) || pb.t < PB_LOOK) w |= 1u << VCD_O_AUD; }
    w |= a << VCD_O_CH;
    if (pb.sub) w |= 1u << VCD_O_SUB | (uint32_t)(pb.sub <= 4u) << VCD_O_SKIND | ((pb.sub - 1u) & 3u) << (VCD_O_SKIND + 1u);
    w |= pb.ap << VCD_O_PAUSE | pb.tk << VCD_O_TRICK;
    if (w != pb.out) { FW_OUT(OUT_VCD) = w; pb.out = w; }
}
FW_XMEM static void pb_end(void)               /* the block after the one with the item's last byte */
{
    RD_W(W_IT_END) = (((pb.end + 1u) * 2352u - 1u) >> 11) + 1u;
}
FW_XMEM static void pb_at(uint32_t s)          /* start at sector s: a jump, or in trick play a segment */
{
    uint32_t b = s * 2352u, ph = b & 2047u;
    RD_W(W_IT_POS) = ph ? 2352u - ph : 0u;
    RD_W(W_IT_GO) = b >> 11;
}
FW_XMEM static void pb_play(uint32_t s, uint32_t e, uint32_t sid, uint32_t trk)
{
    if (!trk || trk != pb.trk) pb.seen = 0;
    pb.start = s; pb.end = e; pb.sid = sid; pb.trk = trk;
    pb.dry = pb.wd = pb.t = pb.cut = pb.tn = pb.ap = 0; pb.st = PS_PLAY;
    pb_out();                                  /* the stream first: the go flushes what is in flight */
    pb_end();
    pb_at(s);
}
/* Play item `id`. 0: there is none (or "play nothing"): the picture stays and the list goes on */
FW_XMEM static int pb_item(uint32_t id)
{
    pb.pal = vc.pal;
    if (id >= 2u && id <= 99u && xd_vtrk[id].start != VC_NONE) {
        pb_play(xd_vtrk[id].start, xd_vtrk[id].end, 0, id);
        return 1;
    }
    if (id >= 100u && id - 100u < vc.nent) {
        id -= 100u;
        pb_play(xd_vent[id], xd_vtrk[xd_ventt[id]].end, 0, xd_ventt[id]);
        return 1;
    }
    if (id >= 1000u && id - 1000u < vc.nseg) {
        uint32_t k = id - 1000u, n = k + 1u, v = xd_vseg[k] >> 2 & 7u;
        while (n < vc.nseg && (xd_vseg[n] & 0x20u)) n++;       /* it goes on in the next segments */
        pb.pal = v & 4u;
        k = vc.seg0 + 150u * k - vc.delta;
        pb_play(k, vc.seg0 + 150u * n - 1u - vc.delta, v == 3u || v == 7u ? 0u : v & 3u, 0);
        return 1;
    }
    return 0;
}
FW_XMEM static __attribute__((noinline)) uint32_t pb_secs(uint32_t o)  /* a wait byte, in ticks; 255 is for ever */
{
    uint32_t w = p8(pb.o + o);
    return w == 255u ? VC_NONE : (w <= 60u ? w : (w - 60u) * 10u + 60u) * 100u;
}
FW_XMEM static __attribute__((noinline)) void pb_wait(void)
{
    pb.wait = pb_secs(PB_SEL ? 16u : 12u);
    if (pb.wait != VC_NONE) pb.st = PS_WAIT;
}
/* a still without sound: showing it again changes nothing */
FW_XMEM static int pb_still(uint32_t id)
{
    return id >= 1000u && id - 1000u < vc.nseg && !(xd_vseg[id - 1000u] & 3u) && (xd_vseg[id - 1000u] >> 2 & 3u) != 3u;
}
/* an extended list has a box for each number: four bytes, x1 y1 x2 y2 in 256ths of the picture,
 * after four for its links. 0: this list, or this number, has none */
FW_XMEM static uint32_t pb_area(uint32_t n)
{
    uint32_t nos = p8(pb.o + 2u), o;
    n -= p8(pb.o + 3u);
    o = pb.o + 36u + 2u * nos + 4u * n;
    if (!PB_SEL || n >= nos || (pb.type == 0x18u && !(vc.svcd && (p8(pb.o + 1u) & 1u))) || o + 4u > vc.psd) return 0;
    return p8(o + 2u) > p8(o) && p8(o + 3u) > p8(o + 1u) ? o : 0u;
}
/* a side pair of the box at o: its two ends, times m / 2^s; and its middle, twice */
FW_XMEM static __attribute__((noinline)) uint32_t pb_ends(uint32_t o, uint32_t m, uint32_t s) { return (p8(o) * m >> s) << 12 | p8(o + 2u) * m >> s; }
FW_XMEM static __attribute__((noinline)) int32_t pb_mid(uint32_t o) { return (int32_t)(p8(o) + p8(o + 2u)); }
/* the number shown gets its box lit, through the menu highlight (hli.h's registers): white at a
 * third on whatever is there. Across, a raw disc's overlays are 704 wide whatever the picture is
 * (emu.sv, ov_src_mb); down, they are the decoded picture's lines, half as many on a VCD's film. A list's start has flushed the last one away already */
FW_XMEM static void pb_box(void)
{
    uint32_t a = pb.num ? pb_area(pb.num) : 0u, m = pb.pal ? 18u : 15u, s = pb.sid == 2u || vc.svcd ? 3u : 4u;
    if (a) {
        FW_OV(OV_PAL + 1u) = 0xFFFFFFu;
        HL_W(HW_X, pb_ends(a, 11u, 2u) << 8);
        HL_W(HW_Y, pb_ends(a + 1u, m, s));
        HL_W(HW_COLI, 0x11115555u);
    }
    if (a || pb.box) HL_W(HW_STATE, (uint32_t)(a != 0) << 12);
    pb.box = a;
}
FW_XMEM static void pb_over(void);
/* the stream ends here, a few blocks on: the end is an equality, so it must not be behind already */
FW_XMEM static void pb_cut(void) { RD_W(W_IT_END) = RD_R(R_MAPBLK) + 4u; pb.cut = 1; }
FW_XMEM static void pb_start(uint32_t id)
{
    if (pb_item(id)) return;
    if (!(RD_JOB & JOB_ITEM)) pb_cut();        /* nothing to play: what plays now is over */
    pb.trk = 0; pb_out();
    pb_over();                                 /* not pb_ended: nothing can be waiting here, and it would recurse */
}

FW_XMEM static void pb_linear(uint32_t s)      /* from sector s to the end of the disc */
{
    pb.mode = PB_LINEAR; pb.type = 0; pb.num = pb.dig = 0; pb.pend = PB_OFF;
    pb_play(s, xd_vtrk[vc.last].end, 0, 0);
}
/* a play list's item i. Its play time, in 1/15 s, is for each of them; and half a second to start */
FW_XMEM static void pb_nth(uint32_t i)
{
    uint32_t t = p16(pb.o + 10u);
    pb.i = i; pb.lim = t ? t * 20u / 3u + 50u : 0u;
    pb_start(i < pb.n ? p16(pb.o + 14u + 2u * i) : 0u);
}
/* go to the list at offset `ofs`. A damaged one: 0, and nothing changes */
FW_XMEM static int pb_goto(uint32_t ofs)
{
    uint32_t o = ofs * vc.mult, t;
    if (ofs >= PB_MULTIN || o >= vc.psd) return 0;
    t = p8(o);
    if (t != 0x10u && t != 0x18u && t != 0x1Au && t != 0x1Fu) return 0;
    pb.o = o; pb.type = t; pb.mode = PB_LIST;
    pb.i = pb.num = pb.dig = pb.lim = 0; pb.pend = PB_OFF;
    if (t == 0x10u) {
        pb.n = p8(o + 1u);
        pb_nth(0);
    } else if (t == 0x1Fu) {
        pb.mode = PB_STOP;
        if (!vc.svcd || !pb_still(p16(o + 2u)) || !pb_item(p16(o + 2u))) { pb.st = PS_HOLD; pb_out(); }
    } else {
        pb.menu = ofs;
        pb.n = 1; pb.loops = p8(o + 17u) & 0x7Fu;
        t = p16(o + 18u);
        if (pb_still(t)) pb.loops = 1;
        pb_start(t);
    }
    return 1;
}
FW_XMEM static uint32_t pb_link(uint32_t k) { return pb.mode == PB_LIST ? p16(pb.o + k) : PB_OFF; }
/* the target of number n in a selection list */
FW_XMEM static uint32_t pb_numofs(uint32_t n)
{
    uint32_t b = p8(pb.o + 3u);
    return n >= b && n - b < p8(pb.o + 2u) ? p16(pb.o + 20u + 2u * (n - b)) : PB_OFF;
}
FW_XMEM static int pb_go(uint32_t ofs)         /* a viewer's choice */
{
    if (ofs >= PB_MULTIN) return 0;
    if (PB_SEL && pb.st == PS_PLAY && (p8(pb.o + 17u) & 0x80u)) { pb.pend = ofs; return 1; }
    return pb_goto(ofs);
}
/* the entry playing, 0-based: the last that starts at or before the sector being read. For an
 * item's first tenth of a second that is its start: the reader may still be on its way */
FW_XMEM static uint32_t pb_entry(uint32_t *past)
{
    uint32_t b = pb.t < PB_FRESH ? pb.start * 2352u >> 11 : FW_IN(IN_TOC_LIN), lo = 0, hi = vc.nent;
    while (hi - lo > 1u) {
        uint32_t m = (lo + hi) >> 1;
        if (xd_vent[m] * 2352u >> 11 <= b) lo = m; else hi = m;
    }
    *past = b >= (xd_vent[lo] * 2352u >> 11) + 258u;           /* toc.h's three seconds */
    return lo;
}
/* the viewer may have gone into another film than the list's: it plays to its own end instead */
FW_XMEM static void pb_aim(void)
{
    uint32_t past, t = xd_ventt[pb_entry(&past)];
    if (t == pb.trk) return;
    pb.trk = t; pb.end = xd_vtrk[t].end; pb.lim = 0;
    pb_end();
}
/* Prev/Next by entry point: `n` steps, inside the film a list plays and not before entry `lo`,
 * anywhere without a list. 0: there was none that way (`any`: then to where it is, again) */
FW_XMEM static uint32_t pb_step(uint32_t next, uint32_t n, uint32_t lo, uint32_t any)
{
    uint32_t past, e = pb_entry(&past), t = xd_ventt[e], lin = pb.mode == PB_LINEAR;
    if (lo > e) lo = 0;                                        /* the viewer sought back past it */
    if (!lin) { if (!pb.trk) return 0; pb_aim(); t = pb.trk; }                  /* nothing in a still */
    for (; n; n--) {
        if (next) {
            if (e + 1u >= vc.nent || (!lin && xd_ventt[e + 1u] != t)) break;
            e++; any = 1;
        } else if (past) { past = 0; any = 1; }
        else if (e > lo && (lin || xd_ventt[e - 1u] == t)) { e--; any = 1; }
    }
    if (!any || (lin && next && n)) return 0;                  /* past the last: as on a DVD, nothing */
    pb.lim = 0;                                                /* the play time was from the item's start */
    pb_play(xd_vent[e], pb.end, 0, pb.trk);
    return 1;
}
FW_XMEM static void pb_skip(uint32_t next, uint32_t n)
{
    uint32_t sel = pb.mode == PB_LIST && PB_SEL, t;
    if (pb.mode == PB_LIST && !sel) {
        t = p16(pb.o + 14u + 2u * pb.i) - 100u;                /* an item can start at an entry point */
        if (vc.svcd && pb_step(next, n, t < vc.nent && xd_ventt[t] == pb.trk ? t : 0u, 0)) return;
        if (next ? pb.i + 1u < pb.n : pb.i) {
            t = next ? pb.i + n : pb.i - n;                    /* many at once stop at the list's end */
            pb_nth(!next && n > pb.i ? 0u : t < pb.n ? t : pb.n - 1u);
            return;
        }
    }
    if (!pb_go(pb_link((sel ? 6u : 4u) + 2u * next))) (void)pb_step(next, n, 0, !next);
}
/* the item is over (or its loop is) */
FW_XMEM static void pb_over(void)
{
    pb.st = PS_HOLD;
    if (pb.mode != PB_LIST) return;
    if (PB_SEL && pb.loops != 1u) { if (pb.loops) pb.loops--; if (pb_item(p16(pb.o + 18u))) return; }
    pb_wait();
}
/* ... and a selection may have waited for that (only a selection list's: pb_go) */
FW_XMEM static void pb_ended(void)
{
    uint32_t w = pb.pend;
    pb.st = PS_HOLD; pb.pend = PB_OFF;
    if (w == PB_OFF || !pb_goto(w)) pb_over();
}
/* the wait is over */
FW_XMEM static void pb_timeout(void)
{
    uint32_t t, k, n;
    pb.st = PS_HOLD;
    if (!PB_SEL) {
        if (pb.i + 1u < pb.n) { pb_nth(pb.i + 1u); return; }
        if (!pb_goto(p16(pb.o + 6u))) { pb.mode = PB_STOP; pb_out(); }
        return;
    }
    if (pb_goto(p16(pb.o + 14u))) return;
    n = p8(pb.o + 2u); t = p8(pb.o + 3u);
    if (!n) return;
    for (k = pb.rnd; k >= n; k -= n) ;
    for (pb.i = 0; pb.i < n; pb.i++, k = k + 1u < n ? k + 1u : 0u)
        if (pb_goto(pb_numofs(t + k))) return;
}
/* Default: a link, or by the entry playing */
FW_XMEM static uint32_t pb_default(void)
{
    uint32_t d = pb_link(12u), past, e, k;
    if (d != PB_MULTI && d != PB_MULTIN) return d;
    e = pb_entry(&past);
    for (k = 0; k < e && xd_ventt[e - k - 1u] == xd_ventt[e]; k++) ;
    return k < p8(pb.o + 2u) ? p16(pb.o + 20u + 2u * k) : PB_OFF;
}
FW_XMEM static void pb_pop(void) { pb.shown = pb.num; pb.pop++; pb_box(); }    /* show it, though a list may start at once */
/* the next number up (or down) that goes anywhere */
FW_XMEM static void pb_num(uint32_t up)
{
    uint32_t b = p8(pb.o + 3u), n = p8(pb.o + 2u), k, c = pb.num;
    for (k = 0; k < n; k++) {
        if (up) c = c + 1u < b || c + 1u >= b + n || !(k | c) ? b : c + 1u;
        else    c = !(k | c) || c <= b ? b + n - 1u : c - 1u;
        if (c < 100u && pb_numofs(c) < PB_MULTIN) { pb.num = c; pb_pop(); return; }
    }
}
/* the nearest number's box in the arrow's direction: within two across for one along, for a row's
 * boxes are seldom level to the line. Where there is none, or no boxes, the numbers are stepped */
FW_XMEM static void pb_arrow(uint32_t k)
{
    uint32_t a = pb.num ? pb_area(pb.num) : 0u, n, c, best = VC_NONE, to = 0;
    int32_t x, y, t;
    if (a) {
        x = pb_mid(a); y = pb_mid(a + 1u);
        for (n = p8(pb.o + 2u), c = p8(pb.o + 3u); n; n--, c++) {
            uint32_t q = pb_area(c);
            int32_t dx, dy;
            if (!q || c > 99u || pb_numofs(c) >= PB_MULTIN) continue;
            dx = pb_mid(q) - x; dy = pb_mid(q + 1u) - y;
            if (k == K_UP || k == K_DN) { t = dx; dx = dy; dy = t; }
            if (k == K_UP || k == K_LF) dx = -dx;
            if (dy < 0) dy = -dy;
            dx *= 2;
            if (dx <= dy) continue;                            /* behind, abreast, or itself */
            dx += 4 * dy;
            if ((uint32_t)dx < best) { best = (uint32_t)dx; to = c; }
        }
    }
    if (to) { pb.num = to; pb_pop(); } else pb_num(k == K_UP || k == K_RT);
}
/* the viewer's number is final */
FW_XMEM static __attribute__((noinline)) void pb_pick(void) { pb.dig = 0; if (!pb_go(pb_numofs(pb.num))) pb.num = 0; }
FW_XMEM static void pb_digit(uint32_t d)
{
    uint32_t max = p8(pb.o + 2u) + p8(pb.o + 3u);              /* one past the last number */
    if (pb_link(12u) == PB_MULTIN) return;
    if (pb.dig) d += 10u * (pb.dig - 1u);
    else if (d * 10u < max) { pb.dig = d + 1u; pb.digt = PB_DIGIT; pb.num = d; pb_pop(); return; }
    pb.num = d; pb_pop();
    pb_pick();
}
FW_XMEM static void pb_key(uint32_t k, uint32_t n)
{
    uint32_t sel = pb.mode == PB_LIST && PB_SEL;
    if (k == K_NEXT || k == K_PREV) { pb_skip(k == K_NEXT, n); return; }
    if (!pb.on) return;
    if (k == K_RET) { (void)pb_go(pb_link(sel ? 10u : 8u)); return; }
    if (k == K_MENU || k == K_TITLE) {
        if (!vc.psd) return;
        if (k == K_MENU && !sel && pb.menu != PB_OFF && pb_goto(pb.menu)) return;
        (void)pb_goto(0);
        return;
    }
    if (!sel) return;
    if (pb.st == PS_WAIT) pb_wait();                           /* a viewer who is choosing has the whole wait again */
    if (k < 10u) pb_digit(k);
    else if (k == K_SEL) {
        pb.dig = 0;
        if (!pb.num) { if (pb_go(pb_default())) return; pb_num(1); }
        pb_pick();
    } else { pb.dig = 0; pb_arrow(k); }
}
FW_XMEM static void pb_digt(void) { if (pb.dig && !--pb.digt) pb_pick(); }
/* Auto Pause (docs/firmware_model.md 4s), once a tick: a triggered sector's picture comes up, and the disc
 * pauses itself for its play list's time, or on a selection list until the viewer plays on */
FW_XMEM static void pb_trig(uint32_t paused)
{
    uint32_t w = FW_IN(IN_TRICK) >> TRK_F_TRG_SH, s = w >> 13 & 15u, i, d;
    w &= 8191u;
    if (pb.ap && (!paused || pb.mode != PB_LIST || (pb.apw != VC_NONE && !--pb.apw))) {
        pb.ap = 0; pb_out();
        paused = 1;                                            /* no other this time */
    }
    if (!s) pb.ts = 0;                                         /* a jump: the stream they were of is gone */
    if (!pb.ts) pb.tl = VC_NONE;
    d = s != pb.ts; pb.ts = s;
    if (!s || pb.mode != PB_LIST || pb.st != PS_PLAY) { pb.tn = 0; return; }
    if (d && w != pb.tl) {
        pb.tl = w;
        if (pb.tn == 8u) RD_W(W_FAULT) = 1u;
        else { if (!pb.tn) pb.ta = pb.tage = 0; pb.tq[pb.tn++] = w; }
    }
    if (!pb.tn || paused) return;
    d = (FW_IN(IN_VCD) >> VCD_I_STC) - pb.tq[0];
    if (d & 4096u) { pb.ta = 1; return; }                      /* still to come */
    if (!pb.ta && ++pb.tage < PB_STALE) return;                /* or the clock is the last stream's */
    pb.tn--; pb.ta = pb.tage = 0;
    for (i = 0; i < pb.tn; i++) pb.tq[i] = pb.tq[i + 1u];
    pb.apw = PB_SEL ? VC_NONE : pb_secs(13u);
    if (pb.apw) { pb.ap = 1; pb_out(); }
}
/* one 10 ms tick. fl: IN_SCR_FLAGS; job: the reader's JOB word */
FW_XMEM static void pb_tick(uint32_t fl, uint32_t job)
{
    pb_digt();
    pb.rnd = (pb.rnd * 5u + 1u) & 255u;
    if (!(job & JOB_ITEM)) {
        if (pb.st != PS_PLAY && pb.mode != PB_STOP && pb.trk) pb.st = PS_PLAY;   /* the viewer went back into the film */
        pb.dry = pb.wd = 0;
        if (pb.mode != PB_LINEAR && pb.trk) pb_aim();
        if (pb.st == PS_PLAY && ++pb.t >= pb.lim && pb.lim && !pb.cut
            && FW_IN(IN_TOC_LIN) + 3u * 86u < pb.end * 2352u >> 11) pb_cut();
        return;
    }
    if (pb.st == PS_PLAY) {
        if ((fl & (SCR_F_AUD_DRY | SCR_F_VBUF_EMPTY)) == (SCR_F_AUD_DRY | SCR_F_VBUF_EMPTY)) pb.dry++;
        else pb.dry = 0;
        if ((pb.dry >= PB_DRY && !pb.tn) || ++pb.wd >= PB_WD) pb_ended();
    } else if (pb.st == PS_WAIT) {
        if (pb.wait) pb.wait--; else pb_timeout();
    }
}
/* the disc is in: its first list, or its first film */
FW_XMEM static void pb_mount(uint32_t menus)
{
    uint32_t i;
    for (i = 0; i < sizeof pb / 4u; i++) ((uint32_t *)&pb)[i] = 0;
    pb.on = menus; pb.menu = pb.pend = PB_OFF; pb.out = VC_NONE; pb.gen = 16u; pb.rnd = FW_CYCLES & 255u;
    vcd_on = vc_ok ? 2u : 3u;
    if (!vc_ok) { pb_out(); return; }
    if (!menus || !vc.psd || !pb_goto(0)) pb_linear(xd_vtrk[vc.first].start);
}
/* Disc Menus was switched while the disc plays: a film goes on, to the disc's end or its own */
FW_XMEM static void pb_menus(uint32_t on)
{
    pb.on = on;
    if (on || pb.mode == PB_LINEAR) return;
    if (!pb.trk || (RD_JOB & JOB_ITEM)) { pb_linear(xd_vtrk[vc.first].start); return; }
    pb.mode = PB_LINEAR; pb.type = pb.num = pb.dig = 0; pb.pend = PB_OFF; pb.trk = pb.lim = 0; pb.end = xd_vtrk[vc.last].end;
    pb_end();
    pb_out();
}
/* The main loop's visit, about once a millisecond and at every Next/Prev. Returns the events left. */
FW_XMEM static uint32_t vcd_pass(uint32_t now, uint32_t ev)
{
    uint32_t c = FW_IN(IN_LIN_CTL), job = RD_JOB, k = FW_IN(IN_VCD), hdr;
    if (job & JOB_ON) return ev;
    if (!(c & LIN_C_RAW)) { vcd_on = 0; FW_OUT(OUT_VCD) = 0; return ev; }      /* the disc went */
    if (vcd_on == 1u) {
        pb_mount(k >> VCD_I_MENUS & 1u);
        pb.key = k; pb.t10 = now;
        return ev;
    }
    pb.seen |= k >> VCD_I_SEEN & 0x1FFu;
    /* FF/REW held: trick play (docs/firmware_model.md 4s). It has a film that plays; not a still, not a
     * menu, not in the disc's own pause. A key for elsewhere ends it first, and is taken once it is over */
    pb.tk = vcd_on == 3u ? !(job & JOB_ITEM)
          : pb.st == PS_PLAY && !(job & JOB_ITEM) && !pb.ap && (pb.mode == PB_LINEAR || (pb.trk && !PB_SEL));
    c = own_trick(now, job);
    if (c) pb.tk = c == 1u && !(ev & EV_TOC_SKIP) && (vcd_on == 3u || ((k >> VCD_I_MENUS & 1u) == pb.on
                                                && (!((k ^ pb.key) & (15u << VCD_I_SEQ)) || (k & 31u) < K_RET)));
    pb_out();
    if (c) return ev & ~EV_TOC_SKIP;                           /* the event stays up; toc.h must not take it meanwhile */
    if (sb_pass(k)) vcd_t0 = now - PB_TICK / 10u;              /* the main loop comes back in its next pass */
    if (vcd_on == 3u) return ev;
    own_scrub();
    hdr = FW_IN(IN_TOC_HDR);
    /* the Main's own table for this disc came after ours: it knows the films' starts only. Ours is known by
     * the store's count of tables, for theirs can be as long */
    if ((hdr & TOC_H_VALID) && FW_IN(IN_TOC_TOT)) {
        uint32_t g = hdr >> TOC_H_GEN_SH & 15u;
        if ((hdr & TOC_H_N) != vc.nent || (pb.gen < 16u && g != pb.gen)) { vc_toc(); g = 16u; }
        pb.gen = g;
    }
    if ((k >> VCD_I_MENUS & 1u) != pb.on) pb_menus(k >> VCD_I_MENUS & 1u);
    if (ev & EV_TOC_SKIP) {
        FW_EVENTS = EV_TOC_SKIP;
        ev &= ~EV_TOC_SKIP;
        pb_key(hdr & TOC_H_DIR ? K_NEXT : K_PREV, hdr >> TOC_H_MAG_SH & 31u);
    }
    if ((k ^ pb.key) & (15u << VCD_I_SEQ)) pb_key(k & 31u, 1);
    pb.key = k;
    if (now - pb.t10 >= PB_TICK) {
        pb.t10 = now - pb.t10 >= 8u * PB_TICK ? now : pb.t10 + PB_TICK;
        c = FW_IN(IN_OV_GEO) & OVG_PAUSE;
        pb_trig(c);
        if (!c) pb_tick(FW_IN(IN_SCR_FLAGS), job); else if (pb.ap) pb_digt();
    }
    if (pb.box && !pb.num) pb_box();
    return pb.pop != pb.popped ? ev | EV_LINK : ev;            /* a bit that only wakes the overlays: they read EVENTS */
}
/* The reader turns a seek's block into a sector by a sum that comes out low, by three seconds at
 * a full disc's end; this brings its error under half a second, still early. */
FW_XMEM static __attribute__((noinline)) void vc_rbn(uint32_t slot, uint32_t b)
{
    FW_OUT(slot) = vcd_on ? b + (b >> 11) + (b >> 13) : b;
}
