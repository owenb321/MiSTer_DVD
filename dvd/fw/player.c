/* player.c -- the player firmware (docs/firmware_model.md). Phase 2: the transport
 * layer, replacing dvd/secs_bcd.sv and dvd/scrub_ctrl.sv.
 *
 * One main loop, no interrupts (section 5): each pass services every job once, with
 * bounded work. Edges and events are latched by fw_io (CAP_STAMP, EVENTS), so nothing
 * is lost between passes and the scrub's timing is counted from the stamps, not from
 * when the loop noticed. Outputs are written before the strobe that announces them
 * (PULSE last), so a consumer of the seek pulse sees its target and time already
 * updated. Each OUT word is one full-word store, so a reader never sees it torn. */
#include "io.h"
#include "xform.h"
#include "scrub.h"

/* which input feeds which output: by name, so io.h is the one place the map lives */
static const uint8_t bcd_job[4][2] = {
    { IN_SECS0, OUT_BCD0 }, { IN_SECS1, OUT_BCD1 },
    { IN_SECS2, OUT_BCD2 }, { IN_SECS3, OUT_BCD3 },
};

static scrub_t scr;                    /* .bss: all zero = scrub_ctrl's reset state */
static uint32_t cap_overruns;          /* two want edges inside one pass (a bounce) */

static void read_scrub_in(scrub_in_t *in)
{
    uint32_t f = FW_IN(IN_SCR_FLAGS);
    in->in_title   = (f & SCR_F_IN_TITLE) != 0;
    in->live_ok    = (f & SCR_F_LIVE_OK) != 0;
    in->tm_title   = (f & SCR_F_TM_TITLE) != 0;
    in->lin_ok     = (f & SCR_F_LIN_OK) != 0;
    in->jump_dir   = (f & SCR_F_JUMP_DIR) != 0;
    in->cur_rbn    = FW_IN(IN_CUR_RBN);
    in->first      = FW_IN(IN_T_FIRST);
    in->last       = FW_IN(IN_T_LAST);
    in->start      = FW_IN(IN_T_START);
    in->end        = FW_IN(IN_T_END);
    in->live_secs  = FW_IN(IN_LIVE_SECS);
    in->title_secs = FW_IN(IN_T_SECS);
    in->lin_blk10  = FW_IN(IN_LIN_BLK10);
    in->jump_base  = FW_IN(IN_JUMP_BASE);
    in->jump_off   = FW_IN(IN_JUMP_OFF);
}

int main(void)
{
    for (;;) {
        /* now first: an edge at or before it is already captured when CAP is read */
        uint32_t now = FW_CYCLES;
        uint32_t cs = FW_CAP_STAT;
        uint32_t ev = FW_EVENTS;          /* before the inputs: a jump's operands are
                                           * registered with its pulse */
        scrub_in_t in;
        read_scrub_in(&in);

        if (cs & CAP_PEND) {
            uint32_t e = FW_CAP_STAMP;
            if (cs & CAP_OVR) cap_overruns++;
            FW_CAP_STAT = CAP_PEND | (cs & CAP_OVR);
            scr_edge(&scr, &in, e, cs & (CAP_FWD | CAP_BWD));
            if ((int32_t)(e - now) > 0) now = e;
        }
        if (ev & EV_JUMP) {
            FW_EVENTS = EV_JUMP;
            scr_jump(&scr, &in, now);
            scr.pulse |= PULSE_JUMP_ACK;      /* taken or refused, the envelope was read */
        }
        scr_advance(&scr, &in, now);

        uint32_t ba = scr_bar_active(&scr), tok = scr_tgt_ok(&scr);
        uint32_t ts = scr_tgt_secs(&scr, &in);
        uint32_t tier = scr.want ? scr_tier_of(&scr, now) : 0u;
        FW_OUT(OUT_BAR_BASE) = scr.bar_base;
        FW_OUT(OUT_BAR_TGT)  = scr.want ? scr_target(&scr, &in) : scr.released_tgt;
        FW_OUT(OUT_SCRUB)    = ts | tok << SCRUB_O_TOK | ba << SCRUB_O_BAR | scr.dir << SCRUB_O_DIR
                             | tier << SCRUB_O_TIER;

        for (uint32_t k = 0; k < 4; k++) {
            uint32_t secs = FW_IN(bcd_job[k][0]);
            if (bcd_job[k][0] == IN_SECS2 && tok) secs = ts;   /* the held scrub's target */
            FW_OUT(bcd_job[k][1]) = secs_bcd(secs);
        }

        if (scr.pulse) {                  /* the strobe goes last */
            FW_OUT(OUT_SEEK_RBN) = scr.seek_rbn;
            FW_PULSE = scr.pulse;
            scr.pulse = 0;
        }
    }
}
