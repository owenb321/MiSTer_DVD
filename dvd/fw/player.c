/* player.c -- the player firmware (docs/firmware_model.md). Phase 2: the transport
 * layer, replacing dvd/secs_bcd.sv, dvd/scrub_ctrl.sv, dvd/lin_rate.sv,
 * dvd/dpad_seek.sv, dvd/seek_time.sv, dvd/trick_ctrl.sv and dvd/cdda_toc.sv's walk.
 * Phase 3: the reader's parse states, as jobs the reader opens (rd.h).
 *
 * One main loop, no interrupts (section 5): each pass services every job once, with
 * bounded work. Edges and events are latched by fw_io (CAP_STAMP, EVENTS), so nothing
 * is lost between passes and the scrub's timing is counted from the stamps, not from
 * when the loop noticed. Outputs are written before the strobe that announces them
 * (PULSE last), so a consumer of the seek pulse sees its target and time already
 * updated. Each OUT word is one full-word store, so a reader never sees it torn. */
#include "io.h"
#include "xform.h"
/* an SVCD's own times (rd_vcd.h, docs/firmware_model.md 4s), at the end of this file: a block of this
 * film in seconds, and a D-pad jump */
static uint32_t vcd_on;
static uint32_t own_secs(uint32_t blk, uint32_t b10);
static void own_dpad(uint32_t b10);
#define LIN_SECS_OWN(blk, b10) if (vcd_on == 2u) return own_secs(blk, b10);
#include "scrub.h"
#include "linrate.h"
#include "dpad.h"
#include "seek.h"
#include "trick.h"
#include "toc.h"
#include "ab.h"
#include "rd.h"
#include "vm.h"
#include "hli.h"
#include "ov.h"

static scrub_t scr;                    /* .bss: all zero = scrub_ctrl's reset state */
static lin_t lin;                      /* ... and lin_rate's */
static dpad_t dp;                      /* ... and dpad_seek's */
static seek_t sk;                      /* ... and seek_time's */
static trick_t tk;                     /* ... and trick_ctrl's */
static ab_t ab;                        /* ... and ab_repeat's */
static hli_t hl;                       /* the menus' buttons (hli.h): unclaimed */
static rd_t rd;                        /* the reader's parse jobs (rd.h): no job open */
static ov_t ov;                        /* the overlays (ov.h): hidden, as ov_draw resets */
static uint32_t tk_outw;               /* OUT_TRICK as last written (OUT resets to 0) */
static toc_t tc;                       /* ... and cdda_toc's walk (toc.h) */
static uint32_t sk_out;                /* OUT_SEEK_PREV as last written */
static uint32_t dp_hud;                /* OUT_DPAD as last written (OUT resets to 0) */
static uint32_t cap_overruns;          /* two want edges inside one pass (a bounce) */

/* nav_dsi's one table read port. Its RAM answers one cycle after the address; the
 * dummy read is a whole bus access of margin over that, so a register added on
 * either wire in emu.sv still reads the new entry. */
static uint32_t dp_tbl(uint32_t addr)
{
    FW_OUT(OUT_DSI_ADDR) = addr;
    (void)FW_IN(IN_DSI_TBL);
    return FW_IN(IN_DSI_TBL);
}
/* the DVD playhead (IN_LIVE_BCD) in seconds. It changes about once a second and is read
 * twice a pass (the scrub's base, the D-pad preview), so the decode is memoised: unmemoised
 * it cost ~230 cycles a pass, which the linear-mode worst pass could not spare (fw_pass.svh) */
static uint32_t live_raw, live_secs;           /* .bss: raw 0 decodes to 0 */
static uint32_t live_dec(uint32_t raw)
{
    if (raw != live_raw) { live_raw = raw; live_secs = sk_bcd_secs(raw); }
    return live_secs;
}
/* seek_map's read port, the same shape */
static uint32_t sk_map(uint32_t i)
{
    FW_OUT(OUT_SMAP_ADDR) = i;
    (void)FW_IN(IN_SMAP);
    return FW_IN(IN_SMAP);
}
/* trick play's two seek targets, read at the decision (trick.h) */
static uint32_t tk_in_nav(void) { return FW_IN(IN_TRK_NAV); }
static uint32_t tk_in_cur(void);               /* own_trick's, below */
static FW_XGP struct { uint32_t pos, lo, hi, t; } vt;          /* its: blocks; when the last segment began */
static void dp_dsi(uint32_t *ea, uint32_t *next, uint32_t *prev)
{
    *ea = FW_IN(IN_DSI_EA); *next = FW_IN(IN_DSI_NEXT); *prev = FW_IN(IN_DSI_PREV);
}

/* One pass of the D-pad seek: events, then the window, then the resolve (dpad.h). */
__attribute__((noinline)) static void dpad_pass(uint32_t ev, uint32_t now, uint32_t flags, uint32_t want,
                      uint32_t b10, uint32_t b10ok)
{
    uint32_t dvd = (flags & SCR_F_TM_TITLE) != 0;
    uint32_t lin = (flags & SCR_F_LIN_SEEK) && !dvd && b10ok;
    uint32_t seek_ok = (flags & SCR_F_IN_TITLE) && !(flags & SCR_F_MENU_NAV) && (dvd || lin);
    uint32_t mine = ev & (EV_DSI | EV_CANCEL | EV_RT | EV_LF | EV_UP | EV_DN);
    if (mine) FW_EVENTS = mine;               /* EV_FLUSH and EV_MOUNT: lin_events */
    if (ev & EV_FLUSH) dp.fresh = 0;          /* with a commit in the same pass too */
    else if (ev & EV_DSI) dp.fresh = 1;
    if ((ev & (EV_CANCEL | EV_MOUNT)) || want || !seek_ok) { dp_idle(&dp); return; }
    if (ev & (EV_RT | EV_LF | EV_UP | EV_DN)) {   /* a press cycle does nothing else */
        if (ev & EV_RT) dp_press(&dp, 1, now);
        if (ev & EV_LF) dp_press(&dp, -1, now);
        if (ev & EV_UP) dp_press(&dp, 6, now);
        if (ev & EV_DN) dp_press(&dp, -6, now);
        return;
    }
    if (dp.state == DP_WIN) {
        if (now - dp.t0 <= DP_COALESCE) return;
        if (!dp.net10) { dp.state = DP_IDLE; return; }    /* L and R cancelled out */
        dp.req_dir = dp.net10 > 0;
        dp.units = dp_abs(dp.net10);
        dp.t0 = now;
        if (lin) dp.base = FW_IN(IN_CUR_RBN);
        dp.state = DP_WAIT;
    }
    if (dp.state != DP_WAIT) return;
    if (lin) {                                /* units x the rate, saturating at 24 bits */
        own_dpad(b10);                        /* in DDR3: with a stream in, that code is there */
        return;
    }
    if (now - dp.t0 > DP_FRESH_TO) { dp.fail = 1; dp.net10 = 0; dp.state = DP_IDLE; return; }
    if (!dp.fresh) return;
    uint32_t base = FW_IN(IN_CUR_RBN);
    uint32_t off = dp_ladder(&dp);
    /* trusted only if no packet is mid-parse and none committed (or flushed) since the
     * pass began: the one check, after the reads (dpad.h) */
    if ((FW_IN(IN_SCR_FLAGS) & SCR_F_DSI_BUSY) || (FW_EVENTS & (EV_DSI | EV_FLUSH))) {
        dp.retries++;
        return;
    }
    dp.base = base;
    dp_fire(&dp, off);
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
    /* what emu.sv formed until the fw_io trim (lin_pos_blk, lin_tot_blk, lin_prev_rbn):
     * on a navigating table the clock and the preview are track-relative, the preview
     * floored at the track start (a previous-track target lies before it) */
    uint32_t hdr = FW_IN(IN_TOC_HDR), lin = FW_IN(IN_TOC_LIN), prev = FW_IN(IN_PREV_RBN);
    uint32_t s, e;
    if (vcd_on && tk.active) lin = vt.pos;      /* where trick play is going: the reader may not be there yet */
    if (toc_bounds(&tc, hdr, &s, &e)) {
        in->lin_blk   = lin - s;
        in->total_blk = e - s;
        in->prev_rbn  = prev <= s ? 0u : prev - s;
    } else {
        in->lin_blk   = lin;
        in->total_blk = FW_IN(IN_T_LAST) + 1u;
        in->prev_rbn  = prev;
    }
}

/* the clock's events, taken in the order they happened (their fw_io stamps; a tie in
 * lin_rate's priority: mount, flush, PTS, tick), each followed by the jobs it queues */
__attribute__((noinline)) static void lin_events(const lin_in_t *in, uint32_t ev)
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

/* The seek preview, from the D-pad's state as emu now sees it (main calls it after the
 * strobe; see there). FW_COLD, and called only when a question is up or one just went:
 * inlined it grew main by ~500 bytes and the hot loop out of the I-cache (4b). The live
 * clock is the mode's: lin_rate's while time_ok (seek_time read lin_cur_bcd_w, clamped at
 * 9:59:59), else the DVD playhead. */
FW_COLD static void seek_pass(uint32_t chap, uint32_t pend)
{
    uint32_t lv = lin.time_ok ? (lin.cur_secs > 35999u ? 35999u : lin.cur_secs)
                              : live_dec(FW_IN(IN_LIVE_BCD));
    uint32_t tsec = lin.time_ok ? (lin.total_secs & 0xffffu) : FW_IN(IN_T_SECS) & 0xffffu;
    sk_pass(&sk, pend, dp.pend_dir, dp.pend_min, dp.pend_sec, chap, lv, tsec);
    uint32_t so = sk.secs | sk.ok << SEEK_O_OK;
    if (so != sk_out) { FW_OUT(OUT_SEEK_PREV) = so; sk_out = so; }
    FW_OUT(OUT_SEC3) = sk.secs;
}

FW_XMEM static uint32_t own_secs(uint32_t blk, uint32_t b10)
{
    uint32_t s, e, v = VC_NONE;
    (void)toc_bounds(&tc, FW_IN(IN_TOC_HDR), &s, &e);
    if (vc.srn && e) v = sr_secs(s + blk, s, e);
    if (v == VC_NONE) v = blk * LIN_K_TEN / b10;               /* as lin_secs */
    return v > 0x1ffffu ? 0x1ffffu : v;
}
FW_XMEM static void own_dpad(uint32_t b10)     /* units x the rate, saturating at 24 bits */
{
    dp_fire(&dp, vcd_on == 2u && vc.srn ? sr_off(dp.base, dp.req_dir, dp.units * 160u)
                                        : dp_c24((uint64_t)dp.units * b10));
}
/* pbc.h's visit, once a millisecond: a held scrub's cursor goes by the time counted, not by the rate */
FW_XMEM static void own_scrub(void)
{
    uint32_t k = scr.pend_t << 1 | scr.dir;
    if (!scr.want) { vc.srs = VC_NONE; return; }
    if (!vc.srn || !scr.off || k == vc.srs) return;
    vc.srs = k;
    scr.off = sr_off(scr.bar_base, scr.dir, scr.pend_t);
}
/* FF/REW held on a raw disc (docs/firmware_model.md 4s): trick.h's entry, tiers and exit, and here its
 * walk, a segment every 250 ms: from a sector until one I picture is through */
FW_XMEM static uint32_t tk_in_cur(void)        /* trick.h's two seeks: in, and out again */
{
    if (!vcd_on) return FW_IN(IN_TRK_CUR);
    if (tk.active) {
        vt.pos = FW_IN(IN_CUR_RBN); vt.t = FW_CYCLES;
        vt.lo = FW_IN(IN_T_FIRST); vt.hi = FW_IN(IN_T_LAST);                /* a lone track */
        if (vcd_on == 2u) {
            uint32_t l = pb.mode == PB_LINEAR;                 /* its film; without a list, all of them */
            vt.lo = SR_BLK(xd_vtrk[l ? vc.first : pb.trk].start);
            vt.hi = SR_BLK(xd_vtrk[l ? vc.last : pb.trk].end);
        }
    }
    return vt.pos + (vt.pos >> 11) + (vt.pos >> 13);           /* vc_rbn's */
}
/* 0: no trick play; 1: it goes on; 2: it has come to the film's edge */
FW_XMEM static uint32_t own_trick(uint32_t now, uint32_t job)
{
    uint32_t k = tk.tier, dt = now - vt.t, o;
    if (!tk.active) return 0;
    if (dt < TRK_GO_PERIOD || (!(job & (JOB_SEG | JOB_ITEM)) && dt < 12u * TRK_GO_PERIOD)) return 1;
    for (;; k--) {                             /* the speed's step (4, 10, 30, 120 s: 16, 40, 120, 480 times), or the longest that stays inside */
        o = (0x781E0A04u >> 8u * k & 255u) << 4;
        o = vcd_on == 2u && vc.srn ? sr_off(vt.pos, !tk.rev, o) : o * 689u >> 7;
        if (tk.rev ? vt.pos > vt.lo + o : vt.pos + o + 86u < vt.hi) break;
        if (!k) { if (tk.rev) vt.pos = vt.lo; return 2; }
    }
    vt.pos = tk.rev ? vt.pos - o : vt.pos + o;
    vt.t = dt < 2u * TRK_GO_PERIOD ? vt.t + TRK_GO_PERIOD : now;
    pb_at((vt.pos * 2048u + 2351u) / 2352u);
    lin.req |= LIN_J_CUR;                      /* the clock goes with it */
    return 1;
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
    in->live_secs  = live_dec(FW_IN(IN_LIVE_BCD));
    in->title_secs = FW_IN(IN_T_SECS);
    in->jump_base  = FW_IN(IN_JUMP_BASE);
    in->jump_off   = FW_IN(IN_JUMP_OFF);
}

/* the bar's span on a track table (ov.h) */
static uint32_t ov_trk(uint32_t *s, uint32_t *e)
{
    return toc_bounds(&tc, FW_IN(IN_TOC_HDR), s, e);
}

/* the status line's sources (hud.h). The seconds are turned into digits here, in the row's own
 * turn: the four divides cost ~400 cycles, which main could not spare in a scrub's pass. While
 * a gesture is open its target outranks the clock, so the number moves with the bar's cursor. */
FW_XOV static uint32_t hud_clock(uint32_t lv)
{
    uint32_t hold = lv & HLV_HOLD, linear = lv & HLV_LINEAR, s = lin.cur_secs;
    uint32_t tok = scr_tgt_ok(&scr), pend = dp.state != DP_IDLE;
    if (hold || tok ? 1u : !pend && linear ? lin.prev_ok : sk.ok)
        s = !(hold || pend) && (tok || linear) ? ov.tsec : sk.secs;
    else if (!lin.time_ok) return FW_IN(IN_LIVE_BCD);
    return secs_bcd(s);
}
FW_XOV static uint32_t hud_total(void)
{
    return lin.time_ok ? secs_bcd(lin.total_secs) : FW_IN(IN_HUD_TOT);
}
/* A held scrub or trick play draws its speed as 2..5 arrows; an open D-pad window has no
 * speed, only a direction: two. (Never "xN": these are not multiples of real time.) */
FW_XOV static uint32_t hud_arrows(void)
{
    if (tk.active) return tk.tier + 2u + (tk.rev ? 8u : 0u);
    if (scr.want) return scr_tier_of(&scr, FW_CYCLES) + 2u + (scr.dir ? 0u : 8u);
    if (dp.state != DP_IDLE) return 2u + (dp.pend_dir ? 0u : 8u);
    return 0;
}
FW_XOV static uint32_t hud_seek(void) { return dp.pend_min | dp.pend_sec << 8 | dp.pend_dir << 12; }
FW_XOV static uint32_t hud_abst(void) { return ab.state; }

FW_XOV static void ov_run(void)
{
    ov.skip = 0;
    ov_turn[ov.step](&ov);
    ov_next(&ov);
}

/* start.S's mark under the stack, 16 bytes: one word was stepped over when it fell on a frame's
 * padding (2026-12-30). An overflow has already run over .bss, so nothing here can be
 * trusted: stop, and let dvd/fw_guard.sv reset the core. Once a pass, from the TCM: fetched from
 * XMEM it made the longest pass 240 cycles longer and the seek bar late (run_fw_ov.sh [vis]). */
extern uint32_t __stack_guard[4];
static __attribute__((noinline)) void stack_ok(void) {
    const uint32_t *g = __stack_guard, m = 0x5AFE5000u;
    if ((g[0] ^ m) | (g[1] ^ m) | (g[2] ^ m) | (g[3] ^ m)) for (;;) ;
}

#ifdef HANG_TEST
/* Never in a shipped image: `make HANG=<n>` builds one whose A-B Repeat key stops the CPU in one
 * of the ways dvd/fw_guard.sv must recover from (bench/dvd/run_fw_guard.sh, and on the board). */
#if HANG_TEST == 3
FW_XMEM static uint32_t hang_deep(uint32_t n)
{
    volatile uint32_t a[12];
    for (uint32_t i = 0; i < 12u; i++) a[i] = n;    /* whole frames, as a real one writes */
    return n ? hang_deep(n - 1u) + a[n % 12u] : a[0];
}
#endif
FW_XMEM static void hang(void)
{
    const uint32_t e = HANG_TEST == 6 ? EV_MOUNT : EV_AB;       /* 6: a disc that stops it at every mount */
    if (!(FW_EVENTS & e)) return;
    FW_EVENTS = e;                                  /* taken: a restarted firmware must not see it again */
#if HANG_TEST == 1 || HANG_TEST == 6
    for (;;) ;                                      /* a plain loop */
#elif HANG_TEST == 2
    __asm__ volatile (".word 0");                   /* an illegal instruction */
#elif HANG_TEST == 3
    ov.p = hang_deep(24);                           /* 24 frames: past the end of the stack */
#elif HANG_TEST == 4
    uint32_t a = 0x100u;                            /* a stray store into the code */
    __asm__ ("" : "+r"(a));                         /* (gcc refuses a constant one) */
    *(volatile uint32_t *)a = 0xFFFFFFFFu;
#else
    ((void (*)(void))0x50000000u)();                /* a jump to where no bus answers */
#endif
}
#endif

int main(void)
{
    vm_init();
    for (;;) {
        /* now first: an edge at or before it is already captured when CAP is read */
        uint32_t now = FW_CYCLES;
        uint32_t cs = FW_CAP_STAT;
        uint32_t ev = FW_EVENTS;          /* before the inputs: a jump's operands are
                                           * registered with its pulse */
#ifdef HANG_TEST
        hang();
#endif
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
        FW_OUT(OUT_BAR_TGT)  = ov.tgt = scr.want ? scr_target(&scr, &in) : scr.released_tgt;
        FW_OUT(OUT_SCRUB)    = ts | tok << SCRUB_O_TOK | ba << SCRUB_O_BAR | scr.dir << SCRUB_O_DIR
                             | tier << SCRUB_O_TIER;

        /* the clocks, in seconds: the status line's turn makes the digits (hud_clock) */
        FW_OUT(OUT_SEC0) = lin.cur_secs;     /* every pass: also dvd/fw_guard.sv's kick */
        FW_OUT(OUT_SEC1) = lin.total_secs;
        FW_OUT(OUT_SEC2) = ov.tsec = tok ? ts : lin.prev_secs;     /* the held scrub's target */

        uint32_t fl = FW_IN(IN_SCR_FLAGS);
        dpad_pass(ev, now, fl, scr.want, b10, b10ok);
        if (vcd_on && (now - vcd_t0 >= PB_TICK / 10u || (ev & EV_TOC_SKIP))) { vcd_t0 = now; ev = vcd_pass(now, ev); }
        toc_pass(&tc, ev);                /* may leave a skip's PULSE_TOC_* in tc.pulse */
        /* A-B repeat (ab.h): after the D-pad, whose dp.fresh (this pass's commit/flush) it
         * shares; ab_repeat's in_title is cell_ready && !menu_active && !in_title_menu &&
         * !menu_nav, i.e. scrub_in_title && cell_ready && !menu_nav */
        uint32_t aev = ev & (EV_AB | EV_AB_CXL);
        if (aev) FW_EVENTS = aev;
        uint32_t ab_in = (fl & SCR_F_IN_TITLE) && (fl & SCR_F_TM_TITLE) && !(fl & SCR_F_MENU_NAV);
        ab_pass(&ab, (ev & (EV_AB_CXL | EV_MOUNT)) || !ab_in, (ev & EV_AB) != 0, dp.fresh);
        /* The HUD word: once before the strobe and, on a fire, once after it. emu reads the
         * jump's direction from it at dpad_jump_fire (bit 14), and its time-seek latch reads
         * seek_time's prev_ok there, which seek_time drops a cycle after dpad_pend falls;
         * dpad_seek dropped pend in the fire's own cycle. So the pend bit must still be set
         * at the strobe. With it cleared first, every D-pad seek in a DVD title took the
         * sector fallback (flags.tmap 0, HIL 2026-12-25; v0.12.0 reads 1). fw_dpad_tb [seam]. */
        uint32_t hud = (dp.state != DP_IDLE) << DPAD_O_PEND | dp.pend_dir << DPAD_O_DIR
                     | dp.pend_n << DPAD_O_N | dp.pend_min << DPAD_O_MIN
                     | dp.pend_sec << DPAD_O_SEC | (ab.fire ? 0u : dp.jump_dir) << DPAD_O_JDIR
                     | ab.state << DPAD_O_AB;
        uint32_t hud_pre = (dp.fire || dp.fail) ? hud | 1u << DPAD_O_PEND : hud;
        if (hud_pre != dp_hud) { FW_OUT(OUT_DPAD) = hud_pre; dp_hud = hud_pre; }

        /* Trick play (trick.h). Its levels word goes out BEFORE the strobe: rev and tier 0
         * must be up when PULSE_TRK_ENTER raises emu's trick_active, and need_rel when
         * PULSE_TRK_EXIT drops it, or trick_owns dips and the scrub takes the held button
         * (fw_trick_tb [seam]). EV_TRK_BRK is raised only while trick_active, so a pending
         * one belongs to this session. */
        uint32_t tev = ev & EV_TRK_BRK;
        if (tev) FW_EVENTS = tev;
        uint32_t tf = FW_IN(IN_TRICK);
        if (tk_busy(&tk, tf)) {
            tk_pass(&tk, now, tf, tev);
            uint32_t tw = tk_word(&tk);
            if (tw != tk_outw) { FW_OUT(OUT_TRICK) = tw; tk_outw = tw; }
        }

        /* A track skip's fire rides the SAME store as this pass's jump ack: emu's
         * cdda_skip_hold is set by the fire and cleared by an ack, the fire winning a tie,
         * so an ack for an earlier jump in a LATER store would end the skip's disc-span
         * window before the scrub has read its envelope (fw_toc_tb [seam]). */
        if (tc.pulse) toc_recheck(&tc);
        uint32_t pul = scr.pulse | (dp.fire ? PULSE_DPAD_FIRE : 0u)
                     | (dp.evt ? PULSE_DPAD_EVT : 0u) | (dp.fail ? PULSE_DPAD_FAIL : 0u)
                     | (ab.fire ? PULSE_AB_FIRE : 0u) | (ab.evt ? PULSE_AB_EVT : 0u)
                     | tk.pulse | tc.pulse;
        if (pul) {                        /* the strobe goes last */
            if (scr.pulse) vc_rbn(OUT_SEEK_RBN, scr.seek_rbn);
            /* one set of jump words: A-B's loop-back wins a pass both fire in, as it won
             * emu's old jmp mux (the D-pad's press is one the user can repeat) */
            if (ab.fire) { FW_OUT(OUT_DPAD_BASE) = ab.jump_base; FW_OUT(OUT_DPAD_OFF) = ab.jump_off; }
            else if (dp.fire) { vc_rbn(OUT_DPAD_BASE, dp.jump_base); FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }
            if (tk.pulse & (PULSE_TRK_ENTER | PULSE_TRK_EXIT)) FW_OUT(OUT_TRK_RBN) = tk.seek_rbn;
            FW_PULSE = pul;
            scr.pulse = 0; dp.fire = 0; dp.evt = 0; dp.fail = 0; tc.pulse = 0;
            tk.pulse = 0; ab.fire = 0; ab.evt = 0;
        }

        if (hud != dp_hud) { FW_OUT(OUT_DPAD) = hud; dp_hud = hud; }   /* pend falls, after */

        /* The seek preview, from the D-pad's state as emu now sees it. Written AFTER the
         * strobe, like pend: emu's time-seek latch takes prev_ok/prev_secs at
         * dpad_jump_fire, so a fired gesture's answer must still be up at the strobe
         * (docs/firmware_model.md 4b, the [seam] lesson). */
        uint32_t chap = FW_IN(IN_CHAP), pend = dp.state != DP_IDLE;
        /* ...and not in the pass after one that had no room for the overlays (ov.skip odd):
         * both would not fit, and the preview changes once a second */
        if ((pend || (chap & CHAP_PREV) || sk.sel_l != SK_NONE)   /* else a no-op */
            && !(ov.skip & 1u))
            seek_pass(chap, pend);

        /* The reader's parse jobs (rd.h, docs/firmware_model.md 4d): last, so a job's
         * slice never delays this pass's transport outputs. Idle, it is one read. */
        /* The DVD VM (vm.h, 4m) on both sides of it: a jump the VM issues is claimed, and
         * a finished load is acted on, in the same pass. Its code is in DDR3. */
        uint32_t vm_on = fw_xok();
        /* The menus' buttons (hli.h, 4n) before it, so a button's command runs in the pass
         * that saw the key. */
        if (vm_on) { stack_ok(); hli_pass(&hl, now); }
        if (vm_on) vm_pass();
        rd_pass(&rd);
        if (vm_on) vm_pass();
        /* The overlays (ov.h): last, and only if this pass has room. */
        if (vm_on && ov_wanted(&ov, ev, FW_IN(IN_OV_GEO), ba)
            && (FW_CYCLES - now < OV_BUSY || ++ov.skip >= OV_SKIPS))
            ov_run();
    }
}
