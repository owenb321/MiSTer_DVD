/* toc.h -- the linear-stream track table's walk and skip resolver, ported from
 * dvd/cdda_toc.sv (kept as the bench oracle, bench/dvd/fw_toc_tb.sv; docs/firmware_model.md
 * 4b, "Sixth module"). Read that module's header for the format and the why of each rule:
 * two levels (entries = skip stops; recordings = start-flag entries, the span the bar, the
 * clamp and the clock use), Previous's ~3 s restart window scaled by the rate, stacked
 * bursts. The table, its commit checks and its one read port stay in logic
 * (dvd/toc_store.sv); this reads entries through OUT_TOC_ADDR -> IN_TOC_LO/HI.
 *
 * HOW IT DIFFERS FROM THE RTL'S SWEEP. cdda_toc walked all n entries every n+1 cycles,
 * forever. A pass cannot read 1,024 entries (~4 bus accesses each), so:
 *   - once per table (a new generation), a SCAN reads every entry, TOC_SCAN_CHUNK per
 *     pass: it lists the recording starts (toc_rec[], the spec-max 1,024 of them) and
 *     checks the starts ascend;
 *   - then the answer is a function of WHICH entry interval holds the playhead, so each
 *     pass only compares lin_blk with the cached interval [ivl_lo, ivl_lo + ivl_len). Leaving it
 *     costs one LOOKUP: a binary search of the table (<= 11 reads) and of toc_rec[]
 *     (no reads), plus <= 3 reads for the recording's bounds and rate.
 * That equals the sweep for any table whose starts ascend (non-decreasing; equal starts
 * included), which is what the Main sends (dvd_lin_toc.cpp sorts and the format says
 * "entries ascend"). A table that does NOT ascend is refused here: never published (its
 * numbers read 0), its skips dropped, and toc_err set (telemetry word 26 [7]). The RTL gave
 * such a table a defined but meaningless walk; "never truncate silently" prefers a flag.
 *
 * Kept from the RTL, deliberately: the current ENTRY (Previous's restart point) is held
 * while the playhead is outside every entry (before the first, at or past the end), and
 * its start survives an invalidation (s_lo was never reset); the recording level
 * resets with the table; the HUD numbers saturate at 99.
 *
 * Accepted differences (none moves where a skip lands on a playing disc):
 *   - latency: a crossing is published in the pass that sees it, so <= 2 passes after the
 *     reader's block moves (~0.4 ms), against the RTL's <= ~2,050 cycles. At the fastest
 *     DVD-VR rate a block lasts ~1.6 ms; the consumers (HUD, the per-recording clock's
 *     re-base, the bar, the scrub clamp) all read a value that changes once a recording;
 *   - after a commit the numbers read 0 until the scan is done (~n/TOC_SCAN_CHUNK passes,
 *     and one more for the first lookup,
 *     a few ms at 1,024 entries) where the RTL took one sweep. The Main sends the table at
 *     mount, before the stream;
 *   - a skip is resolved from the pass that takes the event, so its "past the 3 s point"
 *     and current entry are the playhead's then, not at chap_pulse (< 1 pass apart, the
 *     500 ms debounce before it);
 *   - a skip taken in the pass that first sees a new table, or the pass after, is dropped
 *     (toc_err), even one pressed after that table's commit: the firmware cannot tell
 *     which table it was pressed on. The RTL resolved the second kind (against entry 1, during its first sweep);
 *     either needs a burst to end within ~0.2 ms of a commit;
 *   - START, END and TRK are three stores, so for a few cycles a consumer can see a new
 *     start with the old end. TRK (the recording number) goes last, so emu's toc_rec_chg
 *     (registered off cur_track) always sees the new bounds.
 *
 * THE SKIP. cdda_toc resolved "N entries" to an index, then waited (pend/pend_age) for its
 * walk to reach that entry. Here the index is known at once and the target needs no read:
 * the window is pointed at the entry and PULSE_TOC_FIRE makes toc_store take that entry's
 * start (FIRE_END: the image end). There is no timeout to expire; what replaces it is a
 * skip that cannot fire because the table went away or changed under it, or a refused
 * table: each sets the sticky toc_err rather than vanishing. */
#ifndef TOC_H
#define TOC_H
#include <stdint.h>
#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

#define TOC_MAXT       1024u          /* toc_store's bound (the user's, 2026-12-22) */
#define TOC_RESTART    258u           /* ~3 s at 86.13 blocks/s, cdda_toc RESTART_BLK */
#define TOC_SCAN_CHUNK 16u            /* entries a pass reads while scanning (~50
                                       * cycles each; fw_toc_tb [pass] and [settle]) */

enum { TOC_IDLE = 0, TOC_SCAN = 1, TOC_READY = 2, TOC_BAD = 3 };

typedef struct {
    uint32_t state, gen, n, tot;      /* the table being served (IN_TOC_HDR at its scan) */
    uint32_t scan_i, scan_lo, n_rec;  /* the scan: next entry, last start, starts listed */
    uint32_t ivl_lo, ivl_len;         /* lin_blk - ivl_lo < ivl_len (unsigned) keeps every
                                       * answer below; [ivl_lo, 2^32) is len = -ivl_lo */
    uint32_t cur_ent, s_lo;           /* the current ENTRY, 1-based (0 = unresolved), and its
                                       * start: Previous's restart point */
    uint32_t r_lo, r_hi, r_b10, r_cur;  /* the current RECORDING; r_cur 1-based, 0 = none */
    uint32_t echo, err, addr;         /* OUT_TOC_ADDR's fields as last written */
    uint32_t o_start, o_end;          /* OUT_TOC_START / END as last written (r_lo/r_hi are
                                       * reset without a write): toc_bounds() reads these */
    uint32_t trk;                     /* OUT_TOC_TRK as last written */
    uint32_t trk_base, w;             /* ... less past_start; the restart window, blocks */
    uint32_t hdr, busy;               /* IN_TOC_HDR as last handled; the slow path is needed
                                       * every pass (a scan, or `recent`) */
    uint32_t recent;                  /* a new table was seen this pass or the last: a burst
                                       * taken now may have been pressed on the old one */
    uint32_t pulse;                   /* PULSE_TOC_* for this pass's strobe */
} toc_t;

static uint16_t toc_rec[TOC_MAXT];    /* .bss: the recording starts' entry indexes */

static void toc_put_addr(toc_t *t)
{
    FW_OUT(OUT_TOC_ADDR) = t->addr | t->echo << TOC_O_ECHO | t->err << TOC_O_ERR;
}
/* the entry at i: its start, and (hi != 0) {flag, blk10}. The RAM answers one cycle after
 * the address; the dummy read is margin over that, as dp_tbl's. */
static uint32_t toc_rd(toc_t *t, uint32_t i, uint32_t *hi)
{
    t->addr = i;
    toc_put_addr(t);
    (void)FW_IN(IN_TOC_LO);
    if (hi) *hi = FW_IN(IN_TOC_HI);
    return FW_IN(IN_TOC_LO);
}

/* what cdda_toc reset while !toc_valid (ra, cur_ent, r_*, w_*): not s_lo */
static void toc_clear(toc_t *t)
{
    t->state = TOC_IDLE; t->cur_ent = 0;
    t->r_lo = 0; t->r_hi = 0; t->r_b10 = 0; t->r_cur = 0; t->n_rec = 0;
}

FW_COLD static void toc_begin(toc_t *t, uint32_t hdr)
{
    toc_clear(t);
    t->state = TOC_SCAN;
    t->gen = (hdr >> TOC_H_GEN_SH) & 15u;
    t->n = hdr & TOC_H_N;
    t->tot = FW_IN(IN_TOC_TOT);
    t->scan_i = 0; t->scan_lo = 0;
}

/* TOC_SCAN_CHUNK entries of the once-per-table scan (locals in registers: at ~75 cycles an
 * entry through toc_rd, a 64-entry chunk overran the pass budget) */
FW_COLD static void toc_scan(toc_t *t)
{
    uint32_t i = t->scan_i, end = i + TOC_SCAN_CHUNK, prev = t->scan_lo, nr = t->n_rec;
    uint32_t tag = t->echo << TOC_O_ECHO | t->err << TOC_O_ERR;
    if (end > t->n) end = t->n;
    for (; i < end; i++) {
        FW_OUT(OUT_TOC_ADDR) = i | tag;
        (void)FW_IN(IN_TOC_LO);                /* the RAM answers a cycle after the address */
        uint32_t hi = FW_IN(IN_TOC_HI), lo = FW_IN(IN_TOC_LO);
        if (lo < prev && i) {                  /* the starts do not ascend: refuse */
            t->addr = i; t->state = TOC_BAD; t->n_rec = 0;
            if (!t->err) { t->err = 1; toc_put_addr(t); }
            return;
        }
        prev = lo;
        if (hi & TOC_HI_FLAG) toc_rec[nr++] = (uint16_t)i;
    }
    t->addr = end - 1u; t->scan_i = end; t->scan_lo = prev; t->n_rec = nr;
    if (end == t->n) {                         /* done: force the first lookup */
        t->state = TOC_READY;
        t->ivl_lo = 1; t->ivl_len = 0;         /* matches nothing */
    }
}

/* where lin_blk is: the entry interval, the entry, the recording (header comment) */
FW_COLD static void toc_lookup(toc_t *t, uint32_t lin)
{
    /* k = the last entry whose start <= lin (k = lo - 1; -1 = none). The final lo - 1 and
     * hi were each probed, so their starts are known without a re-read. */
    uint32_t lo = 0, hi = t->n, v_k = 0, v_n = 0;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1, v = toc_rd(t, mid, 0);
        if (v <= lin) { lo = mid + 1; v_k = v; } else { hi = mid; v_n = v; }
    }
    if (lo == 0) {                             /* before the first entry */
        t->ivl_lo = 0; t->ivl_len = v_n;
    } else if (lo < t->n) {                    /* inside entry k = lo - 1 */
        t->ivl_lo = v_k; t->ivl_len = v_n - v_k;
        t->cur_ent = lo; t->s_lo = v_k;
    } else if (lin < t->tot) {                 /* inside the last entry */
        t->ivl_lo = v_k; t->ivl_len = t->tot - v_k;
        t->cur_ent = lo; t->s_lo = v_k;
    } else {                                   /* at or past the image end (total >= 1, so
                                                * ivl_lo >= 1 and -ivl_lo is the length) */
        t->ivl_lo = v_k > t->tot ? v_k : t->tot; t->ivl_len = 0u - t->ivl_lo;
    }
    /* r = the recording starts at or before entry k: an upper bound in toc_rec[] */
    uint32_t a = 0, b = t->n_rec;
    while (a < b) {
        uint32_t m = (a + b) >> 1;
        if ((uint32_t)toc_rec[m] + 1u <= lo) a = m + 1; else b = m;
    }
    t->r_cur = a;
    if (a) {
        uint32_t e = toc_rec[a - 1], h;
        t->r_lo = toc_rd(t, e, &h);
        t->r_b10 = h & 0xffffu;
    } else { t->r_lo = 0; t->r_b10 = 0; }
    t->r_hi = a < t->n_rec ? toc_rd(t, toc_rec[a], 0) : t->tot;
    FW_OUT(OUT_TOC_START) = t->o_start = t->r_lo;   /* before TRK: emu's toc_rec_chg */
    FW_OUT(OUT_TOC_END)   = t->o_end   = t->r_hi;
}

/* toc_store's cur_start/cur_end as the core sees them now: the bounds published for the
 * current table (the echoed generation matches), else 0. Returns TOC_H_NAV: the bounds
 * mean anything only while the table navigates (valid and not a flat file's). */
static inline uint32_t toc_bounds(const toc_t *t, uint32_t hdr, uint32_t *s, uint32_t *e)
{
    uint32_t fresh = (hdr & TOC_H_VALID) && ((hdr >> TOC_H_GEN_SH) & 15u) == t->echo;
    *s = fresh ? t->o_start : 0u;
    *e = fresh ? t->o_end : 0u;
    return (hdr & TOC_H_NAV) != 0;
}

/* "past ~3 s into this entry", with cdda_toc's rate scaling (blk10 x 5/16 = 3.1 s) */
static inline uint32_t toc_past(const toc_t *t, uint32_t lin)
{
    return lin - t->s_lo > t->w;
}

/* a chapter burst: cdda_toc's resolver, the target left to toc_store (header comment).
 * hdr = 0: a new table was seen this pass or the last, i.e. after the previous pass's
 * EVENTS read, so the burst may have been pressed on the old table (a download can start
 * and commit inside one pass): dropped, as cdda_toc dropped a pending skip when toc_valid
 * fell. */
FW_COLD static void toc_skip(toc_t *t, uint32_t hdr, uint32_t lin)
{
    if (!(hdr & TOC_H_VALID) || t->state == TOC_IDLE || t->state == TOC_BAD) {
        if (!t->err) { t->err = 1; toc_put_addr(t); }
        return;
    }
    uint32_t fwd = (hdr & TOC_H_DIR) != 0, mag = (hdr >> TOC_H_MAG_SH) & 31u;
    uint32_t cur_i = t->cur_ent ? t->cur_ent - 1u : 0u;
    uint32_t last_i = (t->n - 1u) & (TOC_MAXT - 1u);
    uint32_t mag1 = mag ? mag : 1u;
    uint32_t sum = cur_i + mag1;
    if (fwd && sum > last_i) { t->pulse = PULSE_TOC_FIRE_END; return; }
    uint32_t back = toc_past(t, lin) ? mag1 - 1u : mag1;
    t->addr = fwd ? sum : (back >= cur_i ? 0u : cur_i - back);
    toc_put_addr(t);
    (void)FW_IN(IN_TOC_LO);                    /* the RAM has the entry before the strobe */
    t->pulse = PULSE_TOC_FIRE;
}

/* just before the strobe: the table the skip was resolved on is still the one up (a new
 * one drops toc_valid at its download start; toc_store gates the fire on toc_valid too) */
FW_COLD static void toc_recheck(toc_t *t)
{
    uint32_t hdr = FW_IN(IN_TOC_HDR);
    if ((hdr & TOC_H_VALID) && ((hdr >> TOC_H_GEN_SH) & 15u) == t->gen) return;
    t->pulse = 0;
    if (!t->err) { t->err = 1; toc_put_addr(t); }
}

/* everything but the interval compare: a header change (validity, generation, a burst's
 * operands), the scan, a lookup, a skip; then the HUD word and, for a new table, the
 * echo that unmasks it (written last) */
FW_COLD static void toc_slow(toc_t *t, uint32_t ev, uint32_t hdr, uint32_t lin)
{
    t->hdr = hdr;
    if (!(hdr & TOC_H_VALID)) {
        if (t->state != TOC_IDLE) toc_clear(t);
    } else if (t->state == TOC_IDLE || ((hdr >> TOC_H_GEN_SH) & 15u) != t->gen) {
        toc_begin(t, hdr);
        t->recent = 2;
    }
    if (t->state == TOC_SCAN) {
        toc_scan(t);
        /* The pass that ends the scan does nothing else: the first lookup, the track word
         * and the echo come next pass (the interval "matches nothing" and busy keep the
         * slow path on). Stacked in one pass, the last chunk and the lookup were the suite's
         * worst pass (5,085 of 5,400 cycles; a per-PC profile, 2026-12-25). A skip pressed
         * now stays latched in EVENTS for that pass, and recent is not counted down. */
        if (t->state == TOC_READY) { t->busy = 1; return; }
    }
    if (t->state == TOC_READY && lin - t->ivl_lo >= t->ivl_len) toc_lookup(t, lin);
    if (t->state != TOC_READY) { t->ivl_lo = 0; t->ivl_len = 0xffffffffu; }
    t->w = t->r_b10 ? (t->r_b10 >> 2) + (t->r_b10 >> 4) : TOC_RESTART;
    if (ev & EV_TOC_SKIP) { FW_EVENTS = EV_TOC_SKIP; toc_skip(t, t->recent ? 0u : hdr, lin); }
    uint32_t cur = t->r_cur > 99u ? 99u : t->r_cur, ntr = t->n_rec > 99u ? 99u : t->n_rec;
    if (t->state != TOC_READY) ntr = 0;        /* cdda_toc: r_cnt publishes at a sweep's end */
    t->trk_base = t->r_b10 | cur << TOC_O_TRK | ntr << TOC_O_NTR;
    uint32_t trk = t->trk_base | toc_past(t, lin) << TOC_O_PAST;
    if (trk != t->trk) { FW_OUT(OUT_TOC_TRK) = trk; t->trk = trk; }
    if (t->state == TOC_READY && t->echo != t->gen) { t->echo = t->gen; toc_put_addr(t); }
    if (t->recent) t->recent--;
    t->busy = t->state == TOC_SCAN || t->recent;
}

/* one pass. The hot part is two reads and three compares: the slow path runs only when
 * the header changed, a scan is under way, a skip came in, or the playhead left the
 * cached interval. past_start moves with the playhead inside an entry, so it is the one
 * thing worked out every pass. */
__attribute__((noinline)) static void toc_pass(toc_t *t, uint32_t ev)
{
    uint32_t hdr = FW_IN(IN_TOC_HDR), lin = FW_IN(IN_TOC_LIN);
    if ((ev & EV_TOC_SKIP) || hdr != t->hdr || t->busy || lin - t->ivl_lo >= t->ivl_len)
        toc_slow(t, ev, hdr, lin);
    uint32_t trk = t->trk_base | toc_past(t, lin) << TOC_O_PAST;
    if (trk != t->trk) { FW_OUT(OUT_TOC_TRK) = trk; t->trk = trk; }
}

#endif
