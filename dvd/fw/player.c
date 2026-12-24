/* player.c -- the player firmware (docs/firmware_model.md). Phase 2: the transport
 * layer, replacing dvd/secs_bcd.sv, dvd/scrub_ctrl.sv and dvd/lin_rate.sv.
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
#include "linrate.h"

static scrub_t scr;                    /* .bss: all zero = scrub_ctrl's reset state */
static lin_t lin;                      /* ... and lin_rate's */
static uint32_t cap_overruns;          /* two want edges inside one pass (a bounce) */

/* The clock words: a conversion costs ~400 cycles (four iterative divides), so it runs
 * only when its seconds change, which is at most once a second (once a tick for the
 * scrub's slot). OUT resets to 0 = secs_bcd(0), so the zeroed cache starts in step. */
_Static_assert(OUT_BCD3 == OUT_BCD0 + 3, "put_bcd indexes the clock words");
static uint32_t bcd_last[4];
static void put_bcd(uint32_t k, uint32_t secs)
{
    if (secs == bcd_last[k]) return;
    bcd_last[k] = secs;
    FW_OUT(OUT_BCD0 + k) = secs_bcd(secs);
}

static void read_lin_in(lin_in_t *in)
{
    uint32_t c = FW_IN(IN_LIN_CTL);
    in->host_blk10 = c & 0xffffu;
    in->en       = (c & LIN_C_EN) != 0;
    in->raw      = (c & LIN_C_RAW) != 0;
    in->cdda     = (c & LIN_C_CDDA) != 0;
    in->fs       = (c >> LIN_C_FS_SH) & 3u;
    in->prev_req = (c & LIN_C_PREV_REQ) != 0;
    in->lin_blk   = FW_IN(IN_LIN_BLK);
    in->total_blk = FW_IN(IN_TOT_BLK);
    in->prev_rbn  = FW_IN(IN_PREV_RBN);
}

/* the clock's events, taken in the order they happened (their fw_io stamps; a tie in
 * lin_rate's priority: mount, flush, PTS, tick), each followed by the jobs it queues */
static void lin_events(const lin_in_t *in, uint32_t ev)
{
    uint32_t now = FW_CYCLES;   /* after EVENTS was read, so no taken stamp is later */
    static const uint8_t order[4][2] = {        /* { bit, stamp index } */
        { EV_MOUNT, 1 }, { EV_FLUSH, 2 }, { EV_PTS, 0 }, { EV_SEC, 3 } };
    ev &= EV_PTS | EV_MOUNT | EV_FLUSH | EV_SEC;
    if (!ev) return;
    uint32_t age[4], left = 0;
    for (uint32_t i = 0; i < 4; i++)
        if (ev & order[i][0]) { age[i] = now - FW_EV_STAMP(order[i][1]); left |= 1u << i; }
    uint32_t lo = 0, hi = 0, blk = 0;
    if (ev & EV_PTS) { lo = FW_EV_DAT(0); hi = FW_EV_DAT(1); blk = FW_EV_DAT(2); }
    FW_EVENTS = ev;                             /* stamps and data read: release them */
    while (left) {
        uint32_t pick = 0, best = 0;
        for (uint32_t i = 0; i < 4; i++)              /* the oldest; ties keep the order */
            if ((left >> i & 1u) && (!best || age[i] > age[pick])) { pick = i; best = 1; }
        left &= ~(1u << pick);
        switch (order[pick][0]) {
        case EV_MOUNT: lin_mount(&lin); break;
        case EV_FLUSH: lin.win_open = 0; break;
        case EV_PTS:   if (in->en) lin_pts(&lin, lo, hi, blk); break;
        default:       lin.req |= LIN_J_CUR | LIN_J_TOT; break;
        }
        lin_jobs(&lin, in);
    }
}

static void read_scrub_in(scrub_in_t *in)
{
    uint32_t f = FW_IN(IN_SCR_FLAGS);
    in->in_title   = (f & SCR_F_IN_TITLE) != 0;
    in->tm_title   = (f & SCR_F_TM_TITLE) != 0;
    in->jump_dir   = (f & SCR_F_JUMP_DIR) != 0;
    in->cur_rbn    = FW_IN(IN_CUR_RBN);
    in->first      = FW_IN(IN_T_FIRST);
    in->last       = FW_IN(IN_T_LAST);
    in->start      = FW_IN(IN_T_START);
    in->end        = FW_IN(IN_T_END);
    in->live_secs  = FW_IN(IN_LIVE_SECS);
    in->title_secs = FW_IN(IN_T_SECS);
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
        lin_in_t li;
        read_lin_in(&li);
        scrub_in_t in;
        read_scrub_in(&in);

        /* the linear clock first: the scrub reads its rate and its live time */
        if (!li.en) lin.win_open = 0;
        lin_events(&li, ev);
        uint32_t eo = FW_EV_OVR;
        if (eo) { lin.ovr++; FW_EV_OVR = eo; }
        lin_prev(&lin, &li);
        lin_jobs(&lin, &li);
        lin_publish(&lin, &li);
        uint32_t b10 = lin_blk10(&lin, &li), b10ok = lin_blk10_ok(&lin, &li);
        FW_OUT(OUT_LIN)     = b10 | b10ok << LIN_O_OK | lin.time_ok << LIN_O_TIME
                            | lin.prev_ok << LIN_O_PREV;
        FW_OUT(OUT_LIN_TOT) = lin.total_secs;
        in.lin_ok    = li.en && b10ok;
        in.lin_blk10 = b10;
        in.live_ok   = lin.time_ok || in.tm_title;
        if (lin.time_ok) in.live_secs = lin.cur_secs;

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

        put_bcd(0, lin.cur_secs);
        put_bcd(1, lin.total_secs);
        put_bcd(2, tok ? ts : lin.prev_secs);       /* the held scrub's target */
        put_bcd(3, FW_IN(IN_SECS3));

        if (scr.pulse) {                  /* the strobe goes last */
            FW_OUT(OUT_SEEK_RBN) = scr.seek_rbn;
            FW_PULSE = scr.pulse;
            scr.pulse = 0;
        }
    }
}
