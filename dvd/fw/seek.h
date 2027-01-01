/* seek.h -- "what time will this seek land on?", dvd/seek_time.sv in the player firmware
 * (docs/firmware_model.md 4b, "Fifth module"). The RTL stays as the bench oracle
 * (bench/dvd/fw_dpad_tb.sv [prev]).
 *
 * Two arms are live, the two seek_time still answered after issue #127 tied its bar arm
 * off (a held scrub previews the time it counts, scrub.h):
 *   - a D-pad gesture: the live clock +/- the request, floored at 0 and capped at the
 *     title (scrub_ctrl clamps the real seek the same way);
 *   - a chapter burst: program map[chap - 1] -> entry cell, then that cell's authored
 *     start. Out of range, or a chapter the map does not describe: say nothing.
 * The tables are dvd/seek_map.sv's, read through the OUT_SMAP_ADDR / IN_SMAP window.
 *
 * Kept from the RTL, deliberately:
 *   - an answer is worked out only when the question CHANGES (the arm, or its key: the
 *     D-pad's dir/min/sec and the live second, or the chapter); a map rewritten under an
 *     unchanged question is not re-read, as seek_time did not;
 *   - no question clears ok and keeps the seconds (the HUD shows them through a fired
 *     gesture's linger, and emu's time-seek latch takes them at the fire);
 *   - a failed chapter lookup clears ok and keeps the old seconds too;
 *   - the live BCD's tens-of-hours digit is not decoded (every producer clamps at
 *     9:59:59; seek_time's header has the argument).
 * Differences: the answer is ready in the pass that saw the change (the RTL took 2-5
 * cycles); the scrub's live base is this pass's linear clock, not the last pass's word.
 */
#ifndef SEEK_H
#define SEEK_H
#include <stdint.h>

#define SK_NONE 0u
#define SK_DPAD 1u
#define SK_CHAP 2u

typedef struct {
    uint32_t sel_l, key_l;        /* the question last answered */
    uint32_t secs, ok;            /* seek_time's prev_secs [16:0], prev_ok */
} seek_t;

/* the window's read (player.c): the word at index i */
static uint32_t sk_map(uint32_t i);

/* packed BCD {4'd0, h, m10, m1, s10, s1, 8'h00} -> seconds: three MULs (the core's are
 * iterative, ~34 cycles each), which is fine because player.c memoises the
 * decode (live_dec), so it runs about once a second. A shift-only form behind an asm
 * barrier was measured and is larger, and on this I-cache size costs more (4b). */
static inline uint32_t sk_bcd_secs(uint32_t b)
{
    uint32_t h = (b >> 24) & 15u, m = ((b >> 20) & 15u), mo = (b >> 16) & 15u;
    uint32_t s = (b >> 12) & 15u, so = (b >> 8) & 15u;
    m = m * 10u + mo;
    s = s * 10u + so;
    return h * 3600u + m * 60u + s;
}

/* one pass. pend/dir/min/sec are the D-pad's HUD fields as emu sees them after this
 * pass's strobe; chap is IN_CHAP; lv the live clock in seconds; title the title's. */
static inline void sk_pass(seek_t *k, uint32_t pend, uint32_t dir, uint32_t min,
                           uint32_t sec, uint32_t chap, uint32_t lv, uint32_t title)
{
    uint32_t sel = pend ? SK_DPAD : (chap & CHAP_PREV) ? SK_CHAP : SK_NONE;
    if (sel == SK_NONE) { k->ok = 0; k->sel_l = SK_NONE; return; }
    uint32_t pgm = chap & 0xffu;
    uint32_t key = sel == SK_DPAD ? (dir << 27 | min << 20 | sec << 17 | lv) : pgm;
    if (sel == k->sel_l && key == k->key_l) return;
    k->sel_l = sel; k->key_l = key;
    if (sel == SK_DPAD) {
        uint32_t d = (min << 6) - (min << 2) + (sec << 3) + (sec << 1);   /* min*60 + sec*10 */
        uint32_t s = dir ? (lv + d > title ? title : lv + d) : (lv > d ? lv - d : 0u);
        k->secs = s & 0x1ffffu; k->ok = 1;
        return;
    }
    uint32_t pm_n = (chap >> 16) & 0xffu, cell_n = chap >> 24;
    if (pgm == 0 || pgm > pm_n) { k->ok = 0; return; }
    uint32_t cell = (sk_map(pgm - 1u) >> 16) & 0xffu;
    if (cell == 0 || cell > cell_n) { k->ok = 0; return; }
    k->secs = sk_map(cell - 1u) & 0xffffu;
    k->ok = 1;
}

#endif
