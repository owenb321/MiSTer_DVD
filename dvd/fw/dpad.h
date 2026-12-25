/* dpad.h -- the D-pad fixed-time seek, ported from dvd/dpad_seek.sv (kept as the bench
 * oracle, bench/dvd/fw_dpad_tb.sv). Read that module's header for the why of every
 * rule here: the coalescing window, the greedy {120,60,30,10} s ladder over the DSI's
 * VOBU_SRI tables, the stale-table trap, the +/-1-VOBU fallback.
 *
 * The RTL walked the ladder one table read per state; here the whole resolve runs in
 * one pass, reading nav_dsi's table through an OUT word (the address) and an IN slot
 * (the data). It is only trusted if, once it is done, no packet is being parsed
 * (emu's dsi_busy: first byte .. commit) and no commit or flush arrived since the pass
 * began; otherwise it is thrown away and retried next pass, inside the same FRESH_TO
 * bound. One check AFTER the reads is enough: a resolve that began inside a packet
 * ends with the packet still busy, or with its commit (or a flush) pending. That is
 * the RTL's "disturb restarts the resolve", made whole.
 *
 * Accepted differences from the RTL (none changes where a jump lands):
 *  - the window and the freshness wait are timed from the pass that saw the press,
 *    not the press's cycle: at most one pass (~0.1 ms) late;
 *  - a flush and a DSI commit in the same pass leave the table NOT fresh (the RTL
 *    knew their order); the next VOBU's commit, <= 1 s later, makes it fresh;
 *  - a cancel and a press in the same pass drop the press (the RTL kept a press
 *    that came after the cancel within those ~0.1 ms);
 *  - the MM:SS readout is exact at once (the RTL took up to ~100 cycles to divide);
 *  - the RTL entered a resolve in any cycle between two DSI byte strobes, so it
 *    could read a new packet's base (byte 7) against the old table; dsi_busy closes
 *    that;
 *  - a resolve reads each table entry at most once (the RTL re-read a rung on every
 *    term): <= 19 reads and 64 terms, ~2k cycles, once per gesture. */
#ifndef DPAD_H
#define DPAD_H
#include <stdint.h>
/* rare paths out of line, so the main loop's hot path fits the 2 KiB I-cache
 * (docs/firmware_model.md 4b, "The I-cache") */
#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

#ifndef SCRUB_SCALE                   /* shared with scrub.h: the bench's time divisor */
#define SCRUB_SCALE 1u
#endif
#define DP_COALESCE (10800000u / SCRUB_SCALE)  /* ~400 ms window */
#define DP_FRESH_TO (54000000u / SCRUB_SCALE)  /* ~2 s wait for a fresh table */
#define DP_UNIT_CAP 599                        /* 99:50, the widest MM:SS readout */
#define DP_MAXTERMS 64u
#define DP_EOC      0x3fffffffu                /* END_OF_CELL */

enum { DP_IDLE = 0, DP_WIN = 1, DP_WAIT = 2 };

typedef struct {
    uint32_t seek_ok, dvd, lin;       /* the RTL's seek_ok, dvd_mode, lin_mode */
    uint32_t cur_rbn;                 /* dsi_nv_pck_lbn (DVD) / lin_blk (linear) */
    uint32_t blk10;
} dp_in_t;

typedef struct {
    uint32_t state, t0;               /* t0: the window's press, or the wait's start */
    int32_t  net10;                   /* signed request, units of 10 s */
    uint32_t units, req_dir, base;
    uint32_t press_n, fresh;
    /* outputs */
    uint32_t pend_dir, pend_n, pend_min, pend_sec;
    uint32_t jump_dir, jump_base, jump_off;
    uint32_t fire, evt, fail;         /* this pass's pulses */
    uint32_t retries;                 /* resolves thrown away (a DSI arrived) */
} dpad_t;

static uint32_t dp_abs(int32_t v) { return v < 0 ? (uint32_t)-v : (uint32_t)v; }

/* the RTL's sat_add: 24-bit saturating (acc <= 2^24 - 1 and add < 2^30 cannot wrap, so
 * the clamp alone gives its "an addend >= 2^24 saturates outright" too) */
/* the one 24-bit clamp: every offset sum goes through it (the batched ladder too) */
static uint32_t dp_c24(uint64_t s) { return s > 0xffffffu ? 0xffffffu : (uint32_t)s; }
static uint32_t dp_sat(uint32_t acc, uint32_t add) { return dp_c24((uint64_t)acc + (add & 0x3fffffffu)); }

static uint32_t dp_ent_ok(uint32_t e) { return (e >> 31) && (e & DP_EOC) != DP_EOC; }

static uint32_t dp_rung_u(uint32_t r) { return r == 0 ? 12u : r == 1 ? 6u : r == 2 ? 3u : 1u; }
static uint32_t dp_pick(uint32_t u)   { return u >= 12 ? 0u : u >= 6 ? 1u : u >= 3 ? 2u : 3u; }
static uint32_t dp_addr(uint32_t dir, uint32_t r) { return dir ? r : 37u - r; }

static void dp_idle(dpad_t *d)        /* the RTL's cancel branch */
{
    d->state = DP_IDLE; d->net10 = 0; d->units = 0;
    d->pend_min = 0; d->pend_sec = 0;
}

/* one counted press: delta in units of 10 s (+-1 Right/Left, +-6 Up/Down) */
FW_COLD static void dp_press(dpad_t *d, int32_t delta, uint32_t now)
{
    int32_t n = d->net10 + delta;
    if (n > DP_UNIT_CAP) n = DP_UNIT_CAP;
    if (n < -DP_UNIT_CAP) n = -DP_UNIT_CAP;
    uint32_t a = dp_abs(n);
    d->net10 = n;
    d->pend_min = (a * 10923u) >> 16;           /* a / 6, exact for a <= 599 */
    d->pend_sec = a - d->pend_min * 6u;
    d->pend_dir = n > 0;
    uint32_t idle = d->state == DP_IDLE;
    d->pend_n  = idle ? 0u : d->press_n >= 4 ? 3u : (d->press_n & 3u);
    d->press_n = idle ? 1u : d->press_n >= 4 ? 4u : d->press_n + 1u;
    d->evt = 1;
    d->t0 = now;
    d->state = DP_WIN;
}

/* the hardware the resolve reads: supplied by player.c (fw_io), or by a host test */
static uint32_t dp_tbl(uint32_t addr);
static void dp_dsi(uint32_t *ea, uint32_t *next, uint32_t *prev);

/* The DVD resolve, whole: the ladder, then the structural fallback. Returns the
 * offset (0 = nothing usable, the RTL's pend_fail). The RTL re-read a rung each time
 * the greedy walk came back to it (a 70-press gesture past an END_OF_CELL 120 s rung:
 * 128 reads); a resolve is only trusted if the table did not change while it ran, so
 * each entry is read at most once here (<= 19 reads, ~2k cycles worst case). */
FW_COLD static uint32_t dp_ladder(const dpad_t *d)
{
    uint32_t left = d->units, r = dp_pick(left), off = 0, terms = 0;
    uint32_t ent[19], have = 0;
    for (;;) {
        if (!(have >> r & 1u)) { ent[r] = dp_tbl(dp_addr(d->req_dir, r)); have |= 1u << r; }
        uint32_t e = ent[r];
        if (dp_ent_ok(e)) {
            if (r >= 4) return dp_sat(off, e);    /* a fine rung: take it and stop */
            /* k greedy terms on this rung at once (the RTL takes one per state). While
             * left >= use the next pick lands here again: a rung above it is either too
             * big for `left` or one the descent already found unusable. A saturating add
             * repeated k times is one add of k*e, saturated. Without this a MAXTERMS
             * gesture walked 64 terms in one pass: 7,151 cycles against the 5,400 budget
             * (fw_pass.svh). left >= use holds on entry, so k >= 1. */
            uint32_t use = dp_rung_u(r), n = left / use, cap = DP_MAXTERMS - terms;
            uint32_t k = n < cap ? n : cap;
            off = dp_c24((uint64_t)off + (uint64_t)k * (e & 0x3fffffffu));
            terms += k;
            left -= k * use;
            if (k == cap || left == 0u) return off;   /* MAXTERMS, or an exact fit */
            r = dp_pick(left);
        } else if (r >= 15) {
            break;                                /* the whole ladder is END_OF_CELL */
        } else {
            r++;                                  /* descend one rung */
        }
    }
    if (off) return off;                          /* a partial jump: keep it */
    uint32_t ea, nx, pv;
    dp_dsi(&ea, &nx, &pv);
    if (d->req_dir)
        return dp_ent_ok(nx) ? dp_sat(0, nx) : dp_sat(0, (ea + 1u) & 0x3fffffffu);
    return dp_ent_ok(pv) ? dp_sat(0, pv) : 0u;
}

FW_COLD static void dp_fire(dpad_t *d, uint32_t off)
{
    if (off) { d->fire = 1; d->jump_dir = d->req_dir; d->jump_base = d->base; d->jump_off = off; }
    else d->fail = 1;
    d->net10 = 0;
    d->state = DP_IDLE;
}

#endif
