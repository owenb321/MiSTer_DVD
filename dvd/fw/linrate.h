/* linrate.h -- the linear-stream clock (dvd/lin_rate.sv) as firmware. That module's
 * behaviour is the specification and its header explains every rule; the bench runs it
 * beside this code as the oracle (bench/dvd/fw_linrate_tb.sv).
 *
 * What the RTL does, in its own terms: it measures blocks-per-10-s (blk10) from the
 * video PTS against the reader's fetch position over a window (0.5 s to arm, then 8 s
 * with an EMA), and turns positions into seconds (secs = blk * 10 / blk10) on the 1 Hz
 * tick, on the first arm, and whenever the seek-preview target moves. A serial
 * multiply-divide engine runs one job at a time, RATE first, then PREV, CUR, TOT.
 *
 * Here a job is a C expression, so it finishes the moment it starts. What has to stay
 * exact is the ORDER of the events that feed it: fw_io stamps the PTS (with the reader
 * position latched in the same cycle), mount, flush and the tick, and lin_step() takes
 * them in stamp order, same-cycle ties in the RTL's priority (mount, flush, PTS, tick).
 *
 * Known, accepted differences from the RTL (docs/firmware_model.md §4b "lin_rate"):
 *  - CUR/TOT/PREV sample their position when the firmware runs the job, up to one loop
 *    pass after the tick, where the RTL samples it a cycle or so after (or up to one
 *    60-cycle job later). The position moves ~1 block per 0.2 ms at DVD rate, so a
 *    second boundary can land one tick apart; the clock is an estimate of a 1 Hz clock.
 *  - en (lin_mode) is read once per pass, so a low pulse shorter than a pass is unseen.
 *  - A RATE job started less than 60 cycles before a mount publishes AFTER the mount in
 *    the RTL (a stale rate survives it); here the mount wins. Neither occurs in practice.
 *
 * No I/O here: player.c reads the inputs into lin_in_t and the events, and writes the
 * outputs. */
#pragma once
#include <stdint.h>
/* rare paths out of line, so the main loop's hot path fits the 4 KiB I-cache
 * (docs/firmware_model.md 4b, "The I-cache") */
#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

/* lin_rate.sv's parameter defaults (tools/fw_linrate_consts.py checks they agree) */
#define LIN_WIN_ARM    45000u      /* 0.5 s of PTS */
#define LIN_WIN_REF    720000u     /* 8 s */
#define LIN_PTS_MAX    1800000u    /* > 20 s in one window = a discontinuity */
#define LIN_DBLK_MAX   131072u     /* 256 MB in one window, ditto */
#define LIN_BLK10_RAW  861u        /* 75*2352/2048*10: an exact CD */
#define LIN_BLK10_441  861u
#define LIN_BLK10_48   938u
#define LIN_BLK10_MIN  100u
#define LIN_BLK10_MAX  12000u
#define LIN_K_RATE     900000u     /* 90 kHz * 10 s */
#define LIN_K_TEN      10u

#define LIN_J_RATE 1u
#define LIN_J_PREV 2u
#define LIN_J_CUR  4u
#define LIN_J_TOT  8u

typedef struct {
    uint32_t en, raw, cdda, fs, host_blk10;   /* host_blk10 [15:0], fs [1:0] */
    uint32_t lin_blk, total_blk, prev_rbn, prev_req;
} lin_in_t;

typedef struct {
    uint32_t blk10_r, blk10_ok_r, win_open;
    uint32_t pts0_lo, pts0_hi, blk0;          /* pts0 is 33 bits */
    uint32_t req, d_blk_l, d_pts_l, prev_rbn_l;
    uint32_t prev_new, tot_seen, cur_seen, ok_d;
    uint32_t cur_secs, total_secs, prev_secs, prev_ok, time_ok;
    uint32_t ovr;                             /* events seen overrun (bench validity) */
} lin_t;

static inline uint32_t lin_blk10(const lin_t *l, const lin_in_t *in)
{
    if (in->host_blk10) return in->host_blk10;
    if (in->raw | in->cdda)
        return in->raw ? LIN_BLK10_RAW : in->fs == 0 ? LIN_BLK10_441 : LIN_BLK10_48;
    return l->blk10_r;
}

static inline uint32_t lin_blk10_ok(const lin_t *l, const lin_in_t *in)
{
    return (in->host_blk10 || in->raw || in->cdda) ? (in->en != 0) : l->blk10_ok_r;
}

static inline uint32_t lin_c24(uint32_t v) { return v > 0xffffffu ? 0xffffffu : v; }

/* the RATE job: d_blk * 900000 / d_pts, saturated to 24 bits. The RTL's 38-bit product
 * holds it (18 x 20 bits). Not as one 64-bit divide: libgcc's __udivdi3 cost ~600 cycles
 * and pushed passes past fw_pass.svh's budget. d_blk < 2^18, so x = d_blk * 9000 fits
 * 32 bits, and x*100/d = (x/d)*100 + (x%d)*100/d exactly ((x%d)*100 < 2^28, d < 2^21).
 * d_pts >= LIN_WIN_ARM: a window closes only past it. */
_Static_assert(LIN_K_RATE == 9000u * 100u, "lin_rate_q splits LIN_K_RATE");
static inline uint32_t lin_rate_q(uint32_t d_blk, uint32_t d_pts)
{
    uint32_t x = (d_blk & 0x3ffffu) * 9000u;
    uint32_t q = x / d_pts, r = x % d_pts;
    if (q > 0xffffffu / 100u + 1u) return 0xffffffu;
    uint32_t v = q * 100u + r * 100u / d_pts;
    return v < 0xffffffu ? v : 0xffffffu;
}

/* a position in seconds: blk (<= 24 bits) * 10 / blk10, so 32 bits hold the product;
 * the 17-bit saturation is tighter than the engine's 24-bit one. noinline: inlined, -Os
 * hoisted the CUR and TOT multiplies (~34 cycles each) out of lin_jobs' loop into its
 * preamble, so every call paid for both whether a job ran or not (~200 cycles a pass in
 * fw_linrate_tb's worst pass; fw_pass.svh) */
#ifndef LIN_SECS_OWN                    /* player.c: a disc whose own table has the times (rd_vcd.h) */
#define LIN_SECS_OWN(blk, b10)
#endif
__attribute__((noinline)) static uint32_t lin_secs(uint32_t blk, uint32_t b10)
{
    LIN_SECS_OWN(blk, b10)
    uint32_t q = blk * LIN_K_TEN / b10;
    return q > 0x1ffffu ? 0x1ffffu : q;
}

/* a video PTS (33 bits as hi:lo) with the reader position latched in its cycle */
FW_COLD static void lin_pts(lin_t *l, uint32_t lo, uint32_t hi, uint32_t blk)
{
    if (!l->win_open) {
        l->pts0_lo = lo; l->pts0_hi = hi; l->blk0 = blk; l->win_open = 1;
        return;
    }
    uint64_t p  = ((uint64_t)(hi & 1u) << 32) | lo;
    uint64_t p0 = ((uint64_t)(l->pts0_hi & 1u) << 32) | l->pts0_lo;
    uint32_t d_blk = blk - l->blk0;
    uint32_t win_cur = l->blk10_ok_r ? LIN_WIN_REF : LIN_WIN_ARM;
    int bad = p < p0 || (p - p0) > LIN_PTS_MAX || blk < l->blk0 || d_blk > LIN_DBLK_MAX;
    if (!bad && (p - p0) >= win_cur) {
        l->d_blk_l = d_blk & 0x3ffffu;
        l->d_pts_l = (uint32_t)(p - p0) & 0x1fffffu;
        l->req |= LIN_J_RATE;
    } else if (!bad) return;                  /* inside the window: keep going */
    l->pts0_lo = lo; l->pts0_hi = hi; l->blk0 = blk;   /* restart (bad, or done) */
}

FW_COLD static void lin_mount(lin_t *l)
{
    l->blk10_r = 0; l->blk10_ok_r = 0; l->win_open = 0;
    l->cur_seen = 0; l->tot_seen = 0; l->prev_new = 0; l->ok_d = 0;
    l->cur_secs = 0; l->total_secs = 0; l->prev_secs = 0;
}

/* run every job that can run, in the RTL's priority, re-checking the first-arm edge
 * (blk10_ok rising queues CUR and TOT) after each */
static inline void lin_jobs(lin_t *l, const lin_in_t *in)
{
    for (;;) {
        uint32_t ok = lin_blk10_ok(l, in);
        if (ok && !l->ok_d) l->req |= LIN_J_CUR | LIN_J_TOT;
        l->ok_d = ok;
        uint32_t b = lin_blk10(l, in);
        if (l->req & LIN_J_RATE) {
            l->req &= ~LIN_J_RATE;
            uint32_t q = lin_rate_q(l->d_blk_l, l->d_pts_l);
            if (q >= LIN_BLK10_MIN && q <= LIN_BLK10_MAX) {
                l->blk10_r = l->blk10_ok_r
                    ? ((l->blk10_r - (l->blk10_r >> 2) + (q >> 2)) & 0xffffffu) : q;
                l->blk10_ok_r = 1;
            }
        } else if (b && (l->req & LIN_J_PREV)) {
            l->req &= ~LIN_J_PREV;
            l->prev_secs = lin_secs(l->prev_rbn_l, b);
            l->prev_ok = in->prev_req && l->prev_new;
        } else if (b && (l->req & LIN_J_CUR)) {
            l->req &= ~LIN_J_CUR;
            l->cur_secs = lin_secs(lin_c24(in->lin_blk), b);
            l->cur_seen = 1;
        } else if (b && (l->req & LIN_J_TOT)) {
            l->req &= ~LIN_J_TOT;
            l->total_secs = lin_secs(lin_c24(in->total_blk), b);
            l->tot_seen = 1;
        } else break;
    }
}

/* the seek-preview request, sampled once per pass */
static inline void lin_prev(lin_t *l, const lin_in_t *in)
{
    uint32_t rbn = lin_c24(in->prev_rbn);
    if (in->prev_req && (!l->prev_new || rbn != l->prev_rbn_l)) {
        l->prev_rbn_l = rbn; l->prev_new = 1; l->req |= LIN_J_PREV;
    }
    if (!in->prev_req) { l->prev_new = 0; l->prev_ok = 0; }
}

static inline void lin_publish(lin_t *l, const lin_in_t *in)
{
    l->time_ok = in->en && lin_blk10_ok(l, in) && l->cur_seen && l->tot_seen;
}
