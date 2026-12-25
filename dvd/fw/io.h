/* io.h -- the player firmware's view of the core: dvd/fw_io.sv's register map and the
 * slot numbers emu.sv wires (tools/check_fw_io_wiring.py checks the two agree).
 *
 * IN slots are core -> firmware (read), OUT slots firmware -> core (write only; reset 0).
 * Add a slot here, wire it in emu.sv's fw_io instance, and extend the check.
 *
 * RESERVED RANGES (2026-12-25): two ports are written in parallel worktrees and merged
 * one at a time, so each owns a range and the merge has no numbering to resolve. A
 * branch that leaves a gap below its range ties the gap's IN slots to 0 in emu.sv
 * ("reserved: <owner>"); the second merge fills it. Unused reserved numbers go back.
 *             IN       OUT      PULSE bits  EVENT bits  CAP bits
 *   cdda_toc  20-25    16-19    6-7         11-13       --
 *   trick     26-28    20-21    8-11        14          --
 *   next free 29       22       12          15          2
 * (trick's port returned IN 29, OUT 22-23, EVENT 15-17 and CAP 2-3 unused, 2026-12-25)
 */
#pragma once
#include <stdint.h>

#define FW_IN(k)     (*(volatile uint32_t *)(0x30000000u + 4u * (k)))
#define FW_OUT(k)    (*(volatile uint32_t *)(0x30000100u + 4u * (k)))  /* write only */
#define FW_TIME_US   (*(volatile uint32_t *)0x30000200u)
#define FW_CYCLES    (*(volatile uint32_t *)0x30000204u)
#define FW_EVENTS    (*(volatile uint32_t *)0x30000300u)   /* read; write 1s to clear */
#define FW_IO_ERR    (*(volatile uint32_t *)0x30000304u)
#define FW_PULSE     (*(volatile uint32_t *)0x30000308u)   /* write: one-cycle strobes */
#define FW_CAP_STAMP (*(volatile uint32_t *)0x30000310u)   /* CYCLES at the captured edge */
#define FW_CAP_STAT  (*(volatile uint32_t *)0x30000314u)   /* {pend, ovr, .., val} */
#define CAP_PEND     0x80000000u                            /* write it to clear pending */
#define CAP_OVR      0x40000000u                            /* write it to clear overrun */
#define FW_EV_OVR    (*(volatile uint32_t *)0x3000030Cu)   /* event k pulsed again before
                                                             * its bit was cleared; W1C */
#define FW_EV_STAMP(k) (*(volatile uint32_t *)(0x30000380u + 4u * (k)))  /* k < FW_NEVS */
#define FW_EV_DAT(k)   (*(volatile uint32_t *)(0x300003C0u + 4u * (k)))  /* k < FW_NDAT */

/* ---- IN slots ---- */
#define IN_LIN_BLK   0   /* lin_rate: lin_blk, the reader's fetch block (audio CD: track-
                          *           relative); the same value is EV_DAT 2 at a PTS */
#define IN_TOT_BLK   1   /*           total_blk (title_last_rbn + 1; audio CD: track) */
#define IN_PREV_RBN  2   /*           prev_rbn, the seek-preview target */
#define IN_CHAP      3   /* seek: [7:0] chap_pgm (hud_cur_ch) [8] chap_prev (a chapter
                          *       burst's preview, DVD maps only) [23:16] seek_map pm_n
                          *       [31:24] seek_map cell_n */
#define IN_SCR_FLAGS 4   /* scrub: [0] in_title [2] tm_title (= cell_ready, which is also
                          *        live_ok's other half, and the D-pad's dvd_mode)
                          *        [4] jump_dir (latched at jmp_fire, as base/off);
                          * D-pad: [1] menu_nav [3] lin_seek_ok [5] dsi_busy (a DSI packet
                          *        is being parsed: its first byte .. its commit or a flush) */
#define IN_CUR_RBN   5   /*        cur_rbn: the playhead (DVD RBN or linear block) */
#define IN_T_FIRST   6   /*        title_first_rbn (envelope low) */
#define IN_T_LAST    7   /*        title_last_rbn  (envelope high) */
#define IN_T_START   8   /*        title_start_rbn (first program's first sector) */
#define IN_T_END     9   /*        title_end_rbn   (last program's last sector) */
#define IN_LIVE_BCD  10  /*        whole_eltm_w, the DVD playhead as packed BCD (decoded
                          *        in the firmware; lin_rate's own clock replaces it while
                          *        time_ok, as seek_time's live_time mux did) */
#define IN_T_SECS    11  /*        title_secs [15:0] */
#define IN_LIN_CTL   12  /* lin_rate: [15:0] host_blk10 [16] en [17] raw_mode [18] cdda_mode
                          *           [20:19] cdda_fs [21] prev_req (bar_active) */
#define IN_JUMP_BASE 13  /*        jmp_base, latched at jmp_fire (emu: the source mux */
#define IN_JUMP_OFF  14  /*        jmp_off    switches back the next cycle) */
#define IN_DSI_EA    15  /* D-pad:  dsi_vobu_ea   (the +/-1-VOBU fallback; the base is */
#define IN_DSI_NEXT  16  /*         dsi_next_vobu  IN_CUR_RBN = dsi_nv_pck_lbn in a DVD) */
#define IN_DSI_PREV  17  /*         dsi_prev_vobu */
#define IN_DSI_TBL   18  /*         nav_dsi tbl_rdata, one cycle after OUT_DSI_ADDR */
#define IN_SMAP      19  /* seek:   seek_map rdata, one cycle after OUT_SMAP_ADDR:
                          *         [23:16] program map (entry cell, 1-based)
                          *         [15:0] the cell's start, seconds */
/* IN 20-25: reserved for the cdda_toc port (tied to 0 in emu.sv until it merges) */
#define IN_TRICK     26  /* trick: [0] held_ff [1] held_rew (pad | keyboard holds) [2] allowed
                          *        [3] the reader's trick_edge (a level, held at the edge) */
#define IN_TRK_NAV   27  /*        the reader's trick_nav: its latest armed VOBU (the edge
                          *        exit's target; = trick_ctrl's ex_last, see trick.h) */
#define IN_TRK_CUR   28  /*        dsi_nv_pck_lbn: the NAV pack the HUD clock shows (the
                          *        entry and release exit's target; NOT IN_CUR_RBN, which
                          *        is the linear block once cell_ready falls) */
#define FW_NIN       29

#define TRK_F_FF     0x1u
#define TRK_F_REW    0x2u
#define TRK_F_ALLOW  0x4u
#define TRK_F_EDGE   0x8u

#define CHAP_PREV      0x100u

#define SCR_F_IN_TITLE 0x01u
#define SCR_F_TM_TITLE 0x04u
#define SCR_F_JUMP_DIR 0x10u
#define SCR_F_MENU_NAV 0x02u
#define SCR_F_LIN_SEEK 0x08u
#define SCR_F_DSI_BUSY 0x20u

#define LIN_C_EN       (1u << 16)
#define LIN_C_RAW      (1u << 17)
#define LIN_C_CDDA     (1u << 18)
#define LIN_C_FS_SH    19
#define LIN_C_PREV_REQ (1u << 21)

/* ---- OUT slots ---- */
#define OUT_BCD0     0   /* {4'd0, h, m10, m1, s10, s1, 8'h00} of lin_rate's cur_secs */
#define OUT_BCD1     1   /* ... of total_secs */
#define OUT_BCD2     2   /* ... of prev_secs, or the held scrub's target while tgt_ok */
#define OUT_BCD3     3   /* ... of the seek preview (seek.h's prev_secs) */
#define OUT_SEEK_RBN 4   /* scrub: the seek target, written before PULSE_SEEK */
#define OUT_BAR_BASE 5   /*        bar_base_rbn */
#define OUT_BAR_TGT  6   /*        bar_tgt_rbn */
#define OUT_SCRUB    7   /*        [16:0] tgt_secs, then the bits below */
#define SCRUB_O_TOK  17  /*        tgt_secs_ok */
#define SCRUB_O_BAR  18  /*        bar_active */
#define SCRUB_O_DIR  19  /*        hud_dir */
#define SCRUB_O_TIER 20  /*        hud_tier [21:20] */
#define OUT_LIN      8   /* lin_rate: [23:0] blk10, then the bits below */
#define LIN_O_OK     24  /*           blk10_ok */
#define LIN_O_TIME   25  /*           time_ok */
#define LIN_O_PREV   26  /*           prev_ok */
#define OUT_LIN_TOT  9   /*           total_secs [16:0] */
#define OUT_DPAD     10  /* D-pad: the HUD fields and the jump's direction (bits below) */
#define DPAD_O_PEND  0   /*        pend */
#define DPAD_O_DIR   1   /*        pend_dir */
#define DPAD_O_N     2   /*        pend_n [3:2] */
#define DPAD_O_MIN   4   /*        pend_min [10:4] */
#define DPAD_O_SEC   11  /*        pend_sec [13:11] */
#define DPAD_O_JDIR  14  /*        jump_dir */
#define OUT_DPAD_BASE 11 /*        jump_base, written before PULSE_DPAD_FIRE */
#define OUT_DPAD_OFF 12  /*        jump_off */
#define OUT_DSI_ADDR 13  /*        nav_dsi tbl_raddr [5:0] (the one read port) */
#define OUT_SEEK_PREV 14 /* seek: [16:0] prev_secs [17] prev_ok (seek_time's outputs);
                          *       written AFTER the strobe: emu's time-seek latch reads it
                          *       at dpad_jump_fire (docs/firmware_model.md 4b) */
#define SEEK_O_OK    17
#define OUT_SMAP_ADDR 15 /* seek: seek_map raddr [7:0] */
/* OUT 16-19: reserved for the cdda_toc port */
#define OUT_TRICK    20  /* trick: the levels below. Written BEFORE the strobe: rev and
                          *        tier 0 must be up when PULSE_TRK_ENTER raises trick_active,
                          *        and need_rel when PULSE_TRK_EXIT drops it (trick_owns =
                          *        trick_active | need_rel must not dip: scrub_held_* would
                          *        hand a held button to the scrub; fw_trick_tb [seam]) */
#define TRK_O_TIER   0   /*        tier [1:0] (0..3 = 16x / 40x / 120x / 480x) */
#define TRK_O_REV    2   /*        rev */
#define TRK_O_REL    3   /*        need_rel: exited, FF/REW not yet both released */
#define TRK_O_NENT   16  /*        n_entries [31:16] (telemetry; unused in the core) */
#define OUT_TRK_RBN  21  /*        the entry / exit seek's target, written before the strobe */
#define FW_NOUT      22

/* ---- PULSE bits (fw_io NPULSE) ---- */
#define PULSE_SEEK    0x1u   /* scrub_seek_pulse */
#define PULSE_SEEK_TM 0x2u   /* scrub_tm_req: the same seek, by TIME */
#define PULSE_JUMP_ACK 0x4u  /* a jump event was handled (taken or refused): ends emu's
                              * audio-CD disc-span window, which must outlast the
                              * firmware's read of the envelope */
#define PULSE_DPAD_FIRE 0x08u /* dpad_jump_fire: into emu's jmp mux, back as EV_JUMP */
#define PULSE_DPAD_EVT  0x10u /* dpad_pend_evt: a counted press (pops the HUD) */
#define PULSE_DPAD_FAIL 0x20u /* dpad_pend_fail */
/* PULSE 6-7: reserved for the cdda_toc port */
#define PULSE_TRK_ENTER 0x100u /* trick: the entry seek; emu sets trick_active in this cycle */
#define PULSE_TRK_EXIT  0x200u /*        the exit seek; trick_active drops and trick_tail
                                *        rises in this cycle (the tail ends at seek_ack, in
                                *        emu, the cycle trick_ctrl ended it) */
#define PULSE_TRK_GO    0x400u /*        trick_go: the next jump may fire (every 250 ms) */
#define PULSE_TRK_TAILEND 0x800u /*      TAIL_MAX passed with no seek_ack: end the tail */
#define FW_NPULSE     12

/* ---- CAP bits (fw_io NCAP): the held scrub's want, edges stamped ---- */
#define CAP_FWD       0x1u   /* in_title && Fast Fwd && !Rewind */
#define CAP_BWD       0x2u   /* in_title && Rewind && !Fast Fwd */
#define FW_NCAP       2

/* ---- EVENT bits (fw_io NEV); the first FW_NEVS carry a stamp ---- */
#define EV_PTS        0x01u  /* ps_vid_pts_valid; EV_DAT 0/1 = the PTS [31:0]/[32],
                              * EV_DAT 2 = lin_blk in the same cycle */
#define EV_MOUNT      0x02u  /* start_streaming */
#define EV_FLUSH      0x04u  /* load_flush */
#define EV_SEC        0x08u  /* sec_tick (1 Hz) */
#define EV_JUMP       0x10u  /* jmp_fire: a D-pad, A-B or audio-CD jump */
#define EV_DSI        0x20u  /* dsi_commit: a DSI packet parsed (the table is fresh) */
#define EV_CANCEL     0x40u  /* jump_ack | chap_pulse: drop a D-pad gesture (with EV_MOUNT
                              * and the scrub's own want, dpad_seek's cancel) */
#define EV_RT         0x80u  /* D-pad Right edge (gated by O[45]) | Fast Fwd tap */
#define EV_LF         0x100u /* D-pad Left edge  (gated by O[45]) | Rewind tap */
#define EV_UP         0x200u /* D-pad Up edge    (gated by O[45]) */
#define EV_DN         0x400u /* D-pad Down edge  (gated by O[45]) */
/* EVENT 11-13: reserved for the cdda_toc port */
#define EV_TRK_BRK    0x4000u /* trick: while trick_active, the held direction stopped being
                               * a clean allowed hold for even one cycle (released, the other
                               * button, `allowed` falling): trick_ctrl exited on any such
                               * cycle, and a pass is longer than one */
#define FW_NEV        15
#define FW_NEVS       4
#define FW_NDAT       3
