/* scrub.h -- hold-to-seek (dvd/scrub_ctrl.sv) as firmware. That module's behaviour is
 * the specification, and its header explains every rule below; the bench runs it beside
 * this code as the oracle (bench/dvd/fw_scrub_tb.sv).
 *
 * The RTL counts clk_sys cycles from the hold's edges: a tick every TICK+1 cycles from
 * the rise (or a direction flip), a tier from how long the hold has lasted, a linger
 * from the release. fw_io stamps those edges (CAP_STAMP), so this code counts the same
 * cycles from the stamps and reaches the same values: the only difference is that the
 * outputs appear up to one main-loop pass late. Every quantity keeps the RTL's width
 * (the masks below), including where the RTL wraps.
 *
 * No I/O here: player.c reads the inputs into scrub_in_t and writes the outputs. */
#pragma once
#include <stdint.h>
/* rare paths out of line, so the main loop's hot path fits the 4 KiB I-cache
 * (docs/firmware_model.md 4b, "The I-cache") */
#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

#ifndef SCRUB_SCALE              /* the bench divides every time constant by this */
#define SCRUB_SCALE 1u
#endif
/* scrub_ctrl.sv's parameter defaults (run_fw_scrub.sh checks they still agree) */
#define SCR_T1      (54000000u / SCRUB_SCALE)    /* 2.0 s -> tier 1 */
#define SCR_T2      (121500000u / SCRUB_SCALE)   /* 4.5 s -> tier 2 */
#define SCR_T3      (216000000u / SCRUB_SCALE)   /* 8.0 s -> tier 3 */
#define SCR_TICK    (1620000u / SCRUB_SCALE)     /* ~0.06 s accumulate tick */
#define SCR_LINGER  (40000000u / SCRUB_SCALE)    /* ~1.5 s bar after release */
#define SCR_SH0 13u
#define SCR_SH1 11u
#define SCR_SH2 9u
#define SCR_SH3 7u
#define SCR_LS0 6u
#define SCR_LS1 4u
#define SCR_LS2 2u
#define SCR_LS3 0u
#define SCR_LIN_K 6u
#define SCR_SECS_REF 12
#define SCR_TR0 14u
#define SCR_TR1 58u
#define SCR_TR2 230u
#define SCR_TR3 922u

typedef struct {
    uint32_t in_title, live_ok, tm_title, lin_ok, jump_dir;
    uint32_t cur_rbn, first, last, start, end;
    uint32_t live_secs, title_secs, lin_blk10, jump_base, jump_off;
} scrub_in_t;

typedef struct {
    uint32_t want;          /* CAP value: CAP_FWD, CAP_BWD or 0 */
    uint32_t r;             /* stamp of the rise (hold_cnt counts from here) */
    uint32_t held3;         /* the hold has reached T3 (hold_cnt saturated) */
    uint32_t next_tick;     /* stamp of the next accumulation */
    uint32_t off, dir;      /* pending_off, pending_dir */
    uint32_t bar_base, released_tgt;
    uint32_t base_t, pend_t, t_ok, released_t;
    uint32_t linger_on, linger_until;
    uint32_t seek_rbn, pulse;   /* a seek to issue: player.c writes seek_rbn, then pulse
                                 * (bit 0 PULSE_SEEK, bit 1 PULSE_SEEK_TM; io.h) */
} scrub_t;

/* the tier at stamp c >= the rise: hold_cnt = c - r, saturating at T3 (held3 keeps it
 * there past CYCLES' 159 s wrap) */
static inline uint32_t scr_tier_of(const scrub_t *s, uint32_t c)
{
    uint32_t h = c - s->r;
    if (s->held3 || h >= SCR_T3) return 3;
    return h >= SCR_T2 ? 2 : h >= SCR_T1 ? 1 : 0;
}

static inline uint32_t scr_span(const scrub_in_t *in)
{
    return in->last > in->first ? in->last - in->first : 1u;
}

/* the step, in sectors (or linear blocks), for one tick in tier t */
static inline uint32_t scr_step(const scrub_in_t *in, uint32_t t)
{
    if (in->lin_ok) {
        static const uint8_t ls[4] = { SCR_LS0, SCR_LS1, SCR_LS2, SCR_LS3 };
        uint32_t scaled = (in->lin_blk10 & 0xffffffu) * SCR_LIN_K;
        return (scaled >> ls[t]) | 1u;
    }
    static const uint8_t sh[4] = { SCR_SH0, SCR_SH1, SCR_SH2, SCR_SH3 };
    uint32_t ts = in->title_secs & 0xffffu, eff = sh[t];
    if (ts) {
        int lz = 31 - __builtin_clz(ts);              /* floor(log2(title_secs)) */
        int sum = (int)sh[t] + lz - SCR_SECS_REF;
        eff = sum < 0 ? 0u : sum > 31 ? 31u : (uint32_t)sum;
    }
    return (scr_span(in) >> eff) | 1u;
}

/* one accumulation at stamp c (scrub_ctrl.sv's `tick_cnt == 0` branch) */
static inline void scr_tick(scrub_t *s, const scrub_in_t *in, uint32_t c)
{
    static const uint16_t tr[4] = { SCR_TR0, SCR_TR1, SCR_TR2, SCR_TR3 };
    uint32_t t = scr_tier_of(s, c), span = scr_span(in), step = scr_step(in, t);
    s->off = (s->off + step >= span) ? span : s->off + step;
    if ((s->pend_t >> 20) != 3u) s->pend_t = (s->pend_t + tr[t]) & 0x3fffffu;
}

/* the accumulations strictly before stamp e (inclusive = 1: at or before) */
static inline void scr_ticks_to(scrub_t *s, const scrub_in_t *in, uint32_t e, int inclusive)
{
    while ((int32_t)(e - s->next_tick) > (inclusive ? -1 : 0)) {
        scr_tick(s, in, s->next_tick);
        s->next_tick += SCR_TICK + 1u;
    }
}

/* the target: stopped at a program end a gesture crosses from inside, then clamped
 * into the envelope (scrub_ctrl.sv tgt_acc / cross_lo / cross_hi / target) */
static inline uint32_t scr_target(const scrub_t *s, const scrub_in_t *in)
{
    uint32_t b = s->bar_base, o = s->off, acc;
    acc = s->dir ? b + o : (b > o ? b - o : in->start);
    int lo = !s->dir && b >= in->start && acc < in->start;
    int hi = s->dir && b <= in->end && acc > in->end;
    uint32_t raw = lo ? in->start : hi ? in->end : acc;
    return raw > in->last ? in->last : raw < in->first ? in->first : raw;
}

static inline uint32_t scr_t_tgt(const scrub_t *s, const scrub_in_t *in)
{
    uint32_t pend_s = s->pend_t >> 4;                          /* 18 bits */
    uint32_t t_fwd = (s->base_t + pend_s) & 0x3ffffu;          /* the RTL's 18-bit sum */
    uint32_t cap = (in->title_secs & 0xffffu) ? (in->title_secs & 0xffffu) : 0x1ffffu;
    if (s->dir) return t_fwd > cap ? cap : t_fwd;
    return s->base_t > pend_s ? (s->base_t - pend_s) & 0x1ffffu : 0u;
}

/* a want edge captured at stamp e, with value v */
FW_COLD static void scr_edge(scrub_t *s, const scrub_in_t *in, uint32_t e, uint32_t v)
{
    if (s->want) scr_ticks_to(s, in, e, 0);
    if (!s->want && v) {                                       /* rise */
        s->r = e; s->held3 = 0;
        s->bar_base = in->cur_rbn; s->off = 0; s->dir = (v == 1u);
        s->next_tick = e + SCR_TICK + 1u; s->linger_on = 0;
        s->base_t = in->live_secs & 0x1ffffu; s->pend_t = 0; s->t_ok = in->live_ok;
    } else if (s->want && v) {                                 /* direction flip */
        uint32_t d = (v == 1u);
        if (d != s->dir) {
            s->dir = d; s->off = 0; s->pend_t = 0;
            s->next_tick = e + SCR_TICK + 1u;
        }
    } else if (s->want && !v) {                                /* release */
        uint32_t tgt = scr_target(s, in);
        s->released_tgt = tgt;
        s->released_t = scr_t_tgt(s, in);
        s->linger_on = 1; s->linger_until = e + SCR_LINGER;
        if (s->off) {
            s->seek_rbn = tgt;
            s->pulse |= 1u | ((in->tm_title && s->t_ok) ? 2u : 0u);
        }
        s->off = 0;
    }
    s->want = v;
}

/* dpad_seek's resolved jump (JUMP MODE): a held gesture always wins */
FW_COLD static void scr_jump(scrub_t *s, const scrub_in_t *in, uint32_t now)
{
    if (!in->in_title || s->want) return;
    s->t_ok = 0;
    s->bar_base = in->jump_base; s->dir = in->jump_dir; s->off = in->jump_off;
    uint32_t tgt = scr_target(s, in);
    s->seek_rbn = tgt; s->pulse |= 1u;
    s->released_tgt = tgt; s->linger_on = 1; s->linger_until = now + SCR_LINGER;
    s->off = 0;
}

/* time passing with no edge up to and including stamp now */
static inline void scr_advance(scrub_t *s, const scrub_in_t *in, uint32_t now)
{
    if (s->want) {
        scr_ticks_to(s, in, now, 1);
        if ((int32_t)(now - s->r) >= (int32_t)SCR_T3) s->held3 = 1;
    }
    if (s->linger_on && (int32_t)(s->linger_until - now) < 0) s->linger_on = 0;
}

static inline uint32_t scr_bar_active(const scrub_t *s) { return s->want || s->linger_on; }
static inline uint32_t scr_tgt_ok(const scrub_t *s)     { return s->t_ok && scr_bar_active(s); }
static inline uint32_t scr_tgt_secs(const scrub_t *s, const scrub_in_t *in)
{
    return s->want ? scr_t_tgt(s, in) : s->released_t;
}
