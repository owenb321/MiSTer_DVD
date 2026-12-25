/* trick.h -- trick play (dvd/trick_ctrl.sv) as player firmware (docs/firmware_model.md 4b,
 * "Seventh module"; docs/trick_play.md "The controller"). That module's header is the
 * specification and explains every rule below; it stays in the tree as the bench oracle
 * (bench/dvd/fw_trick_tb.sv).
 *
 * What moved: the state machine (idle / active / waiting for the release), the hold
 * timer and its tier ladder, the 250 ms go pacing, the entry and exit seek decisions and
 * their targets, and the tail's TAIL_MAX bound. What stayed in emu.sv, beside fw_io:
 *   - trick_active and trick_tail are two flops SET AND CLEARED BY THIS CODE'S PULSES
 *     (PULSE_TRK_ENTER / _EXIT / _TAILEND), so they change in the cycle of the seek strobe,
 *     as trick_ctrl's registers did: the reader sees trick_en and the seek together,
 *     trick_hold = active | tail never dips at the exit, and the tail ends at seek_ack in
 *     the cycle trick_ctrl ended it. An OUT bit would have changed a few cycles before the
 *     strobe, and a tail ended a pass after seek_ack would have run the ES filter, the
 *     audio drop and the cadence over the landing's first pictures;
 *   - trick_owns = trick_active | need_rel, trick_claim = allowed | owns: the scrub's want
 *     vector is logic (hold_freeze pauses at once), so its gate is too;
 *   - EV_TRK_BRK, the cycle the held direction stopped being a clean allowed hold.
 *
 * The edge exit's target. trick_ctrl kept nav_last (the latest arm) and exited on
 * ex_last = trick_vobu ? trick_nav : nav_last, so an arm landing in the edge's own clock
 * counted. The reader's trick_nav IS that value: it updates only with trick_vobu (in the
 * same clock, as a register), only while trick_en, and it holds once the reader raises
 * trick_edge (no further arm at the edge). So the firmware reads IN_TRK_NAV after the
 * edge flag and needs no event for the arms.
 *
 * Accepted differences from the RTL (none changes where a seek lands):
 *  - the entry, a release exit and need_rel's clear happen in the pass that sees the
 *    level, up to one pass (<= 200 us) after the cycle trick_ctrl acted; the hold timer
 *    and the go schedule count from that pass, so tiers and go pulses are late by the
 *    same amount, never early, and do not drift (the next go is scheduled from the
 *    entry, not from the pass that sent the last one);
 *  - a go due in the pass that also sees the exit is not sent (the RTL sent a go due
 *    before the release's cycle): the exit seek follows at once either way;
 *  - a dip of `allowed` or of the held button shorter than a pass is still an exit
 *    (EV_TRK_BRK), but a release and re-press of both buttons inside one pass leaves
 *    need_rel set until the next full release (200 us: not a human gesture);
 *  - the tail's TAIL_MAX ends a pass late; the normal end, at seek_ack, is in emu.
 *
 * No I/O here except the two target reads below: player.c passes the flags in and writes
 * OUT_TRICK, OUT_TRK_RBN and the pulses (data words before the strobe). */
#ifndef TRICK_H
#define TRICK_H
#include <stdint.h>
/* rare paths out of line, so the main loop's hot path fits the 4 KiB I-cache
 * (docs/firmware_model.md 4b, "The I-cache") */
#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

#ifndef TRICK_SCALE                 /* the bench divides every time constant by this */
#define TRICK_SCALE 1u
#endif
/* trick_ctrl.sv's parameter defaults (tools/fw_trick_consts.py checks they still agree) */
#define TRK_GO_PERIOD (6750000u / TRICK_SCALE)    /* 250 ms: one VOBU per period */
#define TRK_T1        (54000000u / TRICK_SCALE)   /* 2.0 s held -> 40x */
#define TRK_T2        (121500000u / TRICK_SCALE)  /* 4.5 s held -> 120x */
#define TRK_T3        (216000000u / TRICK_SCALE)  /* 8.0 s held -> 480x */
#define TRK_TAIL_MAX  (54000000u / TRICK_SCALE)   /* 2.0 s: the tail ends even with no flush */

typedef struct {
    uint32_t active;            /* the firmware's view of emu's trick_active flop */
    uint32_t rev, tier, need_rel, n_entries;
    uint32_t t_e;               /* the entry pass's CYCLES: held_cnt counts from here */
    uint32_t held3;             /* the hold reached T3 (stays past CYCLES' 159 s wrap) */
    uint32_t next_go;           /* CYCLES of the next go */
    uint32_t tail_on, tail_until;   /* TAIL_MAX pending: a PULSE_TRK_TAILEND at tail_until */
    uint32_t seek_rbn, pulse;   /* this pass's seek target and PULSE_TRK_* bits */
} trick_t;

/* the two targets (player.c: IN_TRK_NAV, IN_TRK_CUR) */
static uint32_t tk_in_nav(void);
static uint32_t tk_in_cur(void);

/* OUT_TRICK's word for this state */
static inline uint32_t tk_word(const trick_t *t)
{
    return t->tier << TRK_O_TIER | t->rev << TRK_O_REV | t->need_rel << TRK_O_REL
         | (t->n_entries & 0xffffu) << TRK_O_NENT;
}

/* ENTER: ONE seek to the playhead (its flush throws away the normal video buffered
 * ahead); emu raises trick_active in the strobe's cycle */
FW_COLD static void tk_enter(trick_t *t, uint32_t now, uint32_t rew)
{
    t->active = 1; t->rev = rew; t->tier = 0;
    t->t_e = now; t->held3 = 0; t->next_go = now + TRK_GO_PERIOD;
    t->tail_on = 0;                     /* emu's tail flop clears on the entry strobe */
    t->seek_rbn = tk_in_cur();
    t->pulse |= PULSE_TRK_ENTER;
    t->n_entries++;
}

/* EXIT: ONE seek to the VOBU whose time the HUD shows, or at the edge to the edge VOBU
 * (trick_ctrl.sv's header: "THE EXIT GOES WHERE THE HUD CLOCK SAYS"); then idle until
 * both buttons are released. emu drops trick_active and raises trick_tail in the
 * strobe's cycle; need_rel goes out in OUT_TRICK before it */
FW_COLD static void tk_exit(trick_t *t, uint32_t now, uint32_t edge)
{
    t->active = 0; t->need_rel = 1;
    t->tail_on = 1; t->tail_until = now + TRK_TAIL_MAX;
    t->seek_rbn = edge ? tk_in_nav() : tk_in_cur();
    t->pulse |= PULSE_TRK_EXIT;
}

/* one pass: f = IN_TRICK, brk = EV_TRK_BRK was pending (only raised while active).
 * Out of line: player.c calls it only when tk_busy(), so an idle pass pays one test
 * (inlined, it grew main by ~430 bytes against the 4 KiB I-cache) */
__attribute__((noinline)) static void tk_pass(trick_t *t, uint32_t now, uint32_t f, uint32_t brk)
{
    if (!t->active) {
        if (t->tail_on && (int32_t)(now - t->tail_until) >= 0) {
            t->tail_on = 0; t->pulse |= PULSE_TRK_TAILEND;
        }
        uint32_t b = f & (TRK_F_FF | TRK_F_REW);
        if (!b) t->need_rel = 0;
        /* a press enters (a level: holding through `allowed` rising enters too; both at
         * once is not a gesture); after an exit both must be released first */
        else if ((f & TRK_F_ALLOW) && !t->need_rel && b != (TRK_F_FF | TRK_F_REW))
            tk_enter(t, now, b == TRK_F_REW);
        return;
    }
    uint32_t dir = t->rev ? TRK_F_REW : TRK_F_FF, other = t->rev ? TRK_F_FF : TRK_F_REW;
    if (brk || !(f & dir) || (f & other) || !(f & TRK_F_ALLOW) || (f & TRK_F_EDGE)) {
        tk_exit(t, now, (f & TRK_F_EDGE) != 0);
        return;
    }
    uint32_t h = now - t->t_e;
    if (h >= TRK_T3) t->held3 = 1;
    t->tier = t->held3 ? 3u : h >= TRK_T2 ? 2u : h >= TRK_T1 ? 1u : 0u;
    if ((int32_t)(now - t->next_go) >= 0) {
        t->pulse |= PULSE_TRK_GO;           /* one go a pass at most: the reader's credit
                                             * holds one, and a pass is < GO_PERIOD */
        do t->next_go += TRK_GO_PERIOD; while ((int32_t)(now - t->next_go) >= 0);
    }
}

/* anything for tk_pass to do: a session, its release wait or tail bound, or a button
 * held (an entry, or nothing if not allowed) */
static inline uint32_t tk_busy(const trick_t *t, uint32_t f)
{
    return t->active | t->need_rel | t->tail_on | (f & (TRK_F_FF | TRK_F_REW));
}

#endif
