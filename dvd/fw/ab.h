/* ab.h -- A-B repeat (B17), ported from dvd/ab_repeat.sv (kept as the bench oracle,
 * bench/dvd/run_fw_ab.sh; docs/firmware_model.md 4b, "Eighth module").
 *
 * Press once to mark A, again to mark B, again to clear. While armed, the playhead reaching
 * B jumps back to A, through the scrub's jump port (the same words the D-pad uses), so the
 * title-span clamp and the one proven raw-RBN seek are inherited.
 *
 * ⚠ THE STALE-TABLE TRAP (ab_repeat.sv's header, verbatim in substance): every seek clears
 * dsi_nv_pck_lbn to 0 while the DSI tables keep the previous VOBU, and A-B seeks by
 * construction. So the MARK and the COMPARE both need the table fresh: set by a DSI commit,
 * cleared by a flush. That is the D-pad's dp.fresh exactly (player.c dpad_pass), shared.
 * A second guard: after a loop-back the compare is locked out until the playhead is back
 * below B, so a playhead still reading near B before the seek lands cannot fire again.
 *
 * Inputs (player.c ab_pass): EV_AB (the press), EV_AB_CXL (chap_pulse | stop_restart) and
 * EV_MOUNT (start_streaming): ab_repeat's cancel; in_title = IN_SCR_FLAGS in_title &&
 * tm_title (cell_ready) && !menu_nav, which is ab_repeat's .in_title term for term; cur =
 * IN_TRK_CUR (dsi_nv_pck_lbn).
 *
 * Accepted differences (none moves a mark or a landing):
 *   - everything is a pass late (<= 5,400 cycles): the compare, the jump, the state and the
 *     HUD popup. The playhead moves once a VOBU (~0.5 s);
 *   - a flush and a DSI commit in one pass leave the table NOT fresh (dp.fresh's rule; the
 *     RTL knew their order); the next VOBU's commit makes it fresh;
 *   - a press and a cancel in one pass: the cancel wins, as in the same cycle in the RTL.
 *     The RTL saw them a cycle apart in either order; the firmware cannot.
 */
#ifndef AB_H
#define AB_H
#include <stdint.h>

#define AB_OFF   0u
#define AB_A     1u
#define AB_ARMED 2u

typedef struct {
    uint32_t state, pt_a, pt_b, lockout;
    uint32_t fire, evt;                 /* this pass's strobe bits */
    uint32_t jump_base, jump_off;       /* the loop-back: base - off = pt_a, direction 0 */
} ab_t;

#ifndef FW_COLD
#define FW_COLD __attribute__((noinline, cold))
#endif

/* A press (event-only, so cold: docs/firmware_model.md 4b, "The I-cache"). The XMEM pilot
 * (4c): it runs from DDR3, so a press with the image unverified (fw_xok() low) does nothing
 * -- A-B stays off, and telemetry word 26 [5] says why. */
FW_XMEM static void ab_press(ab_t *a, uint32_t fresh, uint32_t cur)
{
    switch (a->state) {
    case AB_OFF:
        if (fresh) { a->pt_a = cur; a->state = AB_A; a->evt = 1; }
        break;
    case AB_A:              /* B strictly after A, or an early second press re-marks A */
        if (fresh) {
            if (cur > a->pt_a) { a->pt_b = cur; a->state = AB_ARMED; a->lockout = 0; }
            else a->pt_a = cur;
            a->evt = 1;
        }
        break;
    default:
        a->state = AB_OFF; a->lockout = 0; a->evt = 1;
        break;
    }
}

/* Armed with a fresh table: every pass while a loop is set, so out of line but not cold */
__attribute__((noinline)) static void ab_armed(ab_t *a, uint32_t cur)
{
    if (a->lockout) {
        if (cur < a->pt_b) a->lockout = 0;  /* genuinely back inside the loop */
    } else if (cur >= a->pt_b) {
        a->fire = 1;
        a->jump_base = cur;
        a->jump_off = cur - a->pt_a;        /* BACKWARD: the scrub's jump_dir 1 = forward */
        a->lockout = 1;
    }
}

/* One pass: cxl = a cancel event (or !in_title), press = EV_AB, fresh = the DSI table. The
 * playhead (IN_TRK_CUR) is read only when it is used. What stays in the caller's pass is
 * two tests: the common case (no loop set, no press) costs nothing more. */
static inline void ab_pass(ab_t *a, uint32_t cxl, uint32_t press, uint32_t fresh)
{
    if (cxl) { a->state = AB_OFF; a->lockout = 0; return; }
    if (press) { if (fw_xok()) ab_press(a, fresh, FW_IN(IN_TRK_CUR)); return; }
    if (a->state == AB_ARMED && fresh) ab_armed(a, FW_IN(IN_TRK_CUR));
}

#endif
