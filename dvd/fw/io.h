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
 * Both ports merged (2026-12-25). Returned unused: IN 25 (cdda_toc's), IN 29, OUT 22-23,
 * EVENT 12-13 (cdda_toc's), EVENT 15-17, CAP 2-3 (trick's). IN 25 is tied to 0 in emu.sv.
 * Since then: IN 0-1 returned by the fw_io trim; EVENT 12-13 and PULSE 12-13 taken by A-B
 * repeat (ab.h), whose state rides OUT_DPAD [16:15].
 */
#pragma once
#include <stdint.h>
#include "xmem.h"

#define FW_IN(k)     (*(volatile uint32_t *)(0x30000000u + 4u * (k)))
#define FW_OUT(k)    (*(volatile uint32_t *)(0x30000100u + 4u * (k)))  /* write only */
/* 0x30000200 (TIME_US) retired: no reader; CYCLES serves every timing need */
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

/* dvd/ov_draw.sv's and dvd/logo_draw.sv's window; write only (the maps: ov.h, logo.h) */
#define FW_OV(a)     (*(volatile uint32_t *)(0x2000C000u + 4u * (a)))
#define OV_PAL       0x70u        /* 16 palette entries, R G B */

/* ---- IN slots ---- */
/* IN 0 and 1 were lin_rate's lin_blk and total_blk. The firmware forms both now from
 * IN_TOC_LIN, IN_T_LAST and the track bounds: player.c read_lin_in. EV_DAT 2 is still
 * the track-relative lin_blk, latched in hardware at a PTS) */
#define IN_SYS       0   /* [0] SYS_XOK: the XMEM image (cold code in DDR3, xmem.h) passed
                          *     its checksum; never call into the window while it is low */
#define SYS_XOK      0x01u
#define fw_xok()     (FW_IN(IN_SYS) & SYS_XOK)
#define IN_OV_GEO    1   /* overlays: [10:0] the box's width, [22:12] its height (act_w_eff,
                          *           act_h_eff or the overscan picture), then OVG_* */
#define OVG_WH       0x7ffu
#define OVG_H_SH     12
#define OVG_LOGO     (1u << 11)   /* logo_base: the idle logo may show */
#define OVG_TICK     (1u << 23)   /* flips at every refresh (av_refresh_tick) while it may */
#define OVG_MENU     (1u << 24)   /* menus on and a menu up: no bar, no status line */
#define OVG_PAUSE    (1u << 25)   /* pause_q, the state */
#define OVG_TRICK    (1u << 26)   /* trick_active: the bar and the line stay up */
#define OVG_NOTICK   (1u << 27)   /* CD-DA or a track table: no notches, no chapter cursor */
#define OVG_WARN     (1u << 28)   /* any of IN_HUD_LV [5:0]: a popup that is a level */
#define OVG_DBG      (1u << 29)   /* hud_dbg, O[2]: the line always up, {PGCN, VTS} in it */
#define OVG_SEED     (1u << 30)   /* !step_paused: this pause brings the line up */
#define OVG_CDDA     (1u << 31)   /* a source with no picture: the bar follows the line */
#define IN_PREV_RBN  2   /* lin_rate: the seek-preview target, RAW (bar_tgt_rbn); the
                          *           firmware makes it track-relative under TOC_H_NAV */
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
#define IN_LIVE_BCD  10  /*        the DVD playhead as packed BCD: whole_eltm_w, or the DSI's
                          *        own cell time while no PGC is loaded (a bare .VOB);
                          *        lin_rate's own clock replaces it while time_ok */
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
/* the track table (dvd/fw/toc.h; the store is dvd/toc_store.sv) */
#define IN_TOC_HDR   20  /* toc: [10:0] n_ent [11] toc_valid [15:12] gen (+1 per commit)
                          *      [16] chap_dir (1 = next) [21:17] chap_mag: the burst's
                          *      operands, held from chap_pulse to the next one */
#define IN_TOC_TOT   21  /*      total_blk */
#define IN_TOC_LO    22  /*      the entry at OUT_TOC_ADDR, one cycle later: start_blk */
#define IN_TOC_HI    23  /*      ... [15:0] blk10 [16] recording-start flag */
#define IN_TOC_LIN   24  /*      lin_blk_w, the reader's absolute linear block (read_lin_in
                          *      re-bases it on the recording this module publishes) */

#define TOC_H_N      0x7ffu
#define TOC_H_VALID  (1u << 11)
#define TOC_H_GEN_SH 12
#define TOC_H_DIR    (1u << 16)
#define TOC_H_MAG_SH 17
#define TOC_H_NAV    (1u << 22)   /* toc_nav_w: valid && kind != flat (skips, span, bounds) */
#define TOC_H_TXT    (1u << 23)   /* an audio CD's text is in the store, entries 128 up */
#define TOC_H_TXG_SH 24           /* its generation [26:24], +1 per commit (cdtext.h) */
#define TOC_HI_FLAG  (1u << 16)
#define IN_OV        25  /* overlays: [7:0] the chapter count (hud_nr_ch), read at EV_PGC */
#define IN_TRICK     26  /* trick: [0] held_ff [1] held_rew (pad | keyboard holds) [2] allowed
                          *        [3] the reader's trick_edge (a level, held at the edge) */
#define IN_TRK_NAV   27  /*        the reader's trick_nav: its latest armed VOBU (the edge
                          *        exit's target; = trick_ctrl's ex_last, see trick.h) */
#define IN_TRK_CUR   28  /*        dsi_nv_pck_lbn: the NAV pack the HUD clock shows (the
                          *        entry and release exit's target; NOT IN_CUR_RBN, which
                          *        is the linear block once cell_ready falls) */
/* the status line and popups (hud.h) */
#define IN_HUD_LV    29  /* hud: the popup levels, in hud_lvt's order: [0] stage-1 stop [1] drive
                          *      busy [2] only protected recordings [3] CSS [4] unplayable image
                          *      [5] unsupported audio; then HLV_* */
#define HLV_ASP_SH   6            /* [7:6] the Aspect button's value, [8] which control */
#define HLV_ASP_AN   (1u << 8)
#define HLV_SUB      (1u << 9)    /* sub_on_eff */
#define HLV_TR       (1u << 10)   /* the count is tracks */
#define HLV_TT       (1u << 11)   /* ... or a VR disc's titles */
#define HLV_LINEAR   (1u << 12)   /* lin_mode_w */
#define HLV_HOLD     (1u << 13)   /* dpad_hold: a fired D-pad seek's own answer */
#define HLV_PROT_SH  16           /* [22:16] prot_n */
#define IN_HUD_NUM   30  /*      [7:0] n [15:8] N (chapter, track, title; PGCN and VTS under
                          *      hud_dbg) [23:16] rdr_play_vtsn */
#define IN_HUD_TOT   31  /*      [27:8] pgc_playback_time_w [7:0] the failed link's PGCN */
#define IN_HUD_AUD   32  /*      [15:0] language [18:16] track, 0-based [22:19] count
                          *      [26:23] angle [30:27] angles */
#define IN_HUD_SUB   33  /*      [15:0] language [20:16] track, 0-based [26:21] count */
#define IN_LOGO      34  /* logo: the last boot.rom's header as dvd/logo_draw.sv stored it: [7:0]
                          *       width [15:8] height [16] format 1, then LGH_*, [27:20] the
                          *       16-byte units after it, less one */
#define LGH_FIX      (1u << 17)   /* a fixed colour */
#define LGH_1X       (1u << 18)   /* drawn at 1x */
#define LGH_GOOD     (1u << 19 | 1u << 28)   /* magic and format; whole units, not past the bitmap */
#define IN_LOGO_COL  35  /*       [23:0] its colour [31:24] its speeds */
#define IN_VCD       36  /* VCD/SVCD: the last menu key as a mailbox: [4:0] its code (pbc.h K_*), then */
#define VCD_I_SEQ    5   /*        [8:5] counts presses */
#define VCD_I_MENUS  9   /*        Disc Menus is On */
#define VCD_I_SEEN   10  /*        [18:10] streams met since the last flush: audio 0xC1; then SVCD
                          *        subtitles 0-3, CVD subtitles 0-3 (ps_demux.sv) */
#define VCD_I_STC    19  /*        [31:19] the clock pictures are shown by, 90 kHz / 2048 */
#define IN_SUB       37  /* dvd/cd_sub.sv, a VCD's subtitles: [7:0] a byte, and */
#define SUB_I_PTS32  8   /*        bit 32 of its packet's PTS */
#define SUB_I_LAST   0x10000000u /* it is its packet's last */
#define SUB_I_PTS    0x20000000u /* the packet has a PTS */
#define SUB_I_FIRST  0x40000000u /* it is its packet's first */
#define SUB_I_FULL   0x80000000u /* it is there */
#define IN_SUB_PTS   38  /*        the PTS, [31:0] */
#define FW_NIN       39

#define TRK_F_FF     0x1u
#define TRK_F_REW    0x2u
#define TRK_F_ALLOW  0x4u
#define TRK_F_EDGE   0x8u
#define TRK_F_TRG_SH 4        /* a VCD's auto pause (dvd/cd_trig.sv): [16:4] the triggered picture's time, on
                               * VCD_I_STC's scale, and [20:17] a count of them, 0 since a flush */

#define CHAP_PREV      0x100u

#define SCR_F_IN_TITLE 0x01u
#define SCR_F_TM_TITLE 0x04u
#define SCR_F_JUMP_DIR 0x10u
#define SCR_F_MENU_NAV 0x02u
#define SCR_F_LIN_SEEK 0x08u
#define SCR_F_DSI_BUSY 0x20u
#define SCR_F_AUD_DRY  0x40u   /* aud_drained: the audio path has played out */
#define SCR_F_VBUF_EMPTY 0x80u /* the decoder's bitstream buffer is empty */

#define LIN_C_EN       (1u << 16)
#define LIN_C_RAW      (1u << 17)
#define LIN_C_CDDA     (1u << 18)
#define LIN_C_FS_SH    19
#define LIN_C_PREV_REQ (1u << 21)

/* ---- OUT slots ---- */
/* 0..3: the clocks in seconds, for the benches and a register dump: nothing in the core reads
 * them (the status line's digits are made in hud.h's turns) */
#define OUT_SEC0     0   /* lin_rate's cur_secs */
#define OUT_SEC1     1   /* ... total_secs */
#define OUT_SEC2     2   /* ... prev_secs, or the held scrub's target while tgt_ok */
#define OUT_SEC3     3   /* the seek preview (seek.h's secs) */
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
#define DPAD_O_JDIR  14  /*        jump_dir (A-B's 0 in a pass where A-B fires: it owns the
                          *        jump words then, as it won emu's old jmp mux) */
#define DPAD_O_AB    15  /*        A-B repeat's state [16:15]: 0 off, 1 A set, 2 armed (HUD) */
#define OUT_DPAD_BASE 11 /*        jump_base, written before PULSE_DPAD_FIRE or PULSE_AB_FIRE */
#define OUT_DPAD_OFF 12  /*        jump_off */
#define OUT_DSI_ADDR 13  /*        nav_dsi tbl_raddr [5:0] (the one read port) */
#define OUT_SEEK_PREV 14 /* seek: [16:0] prev_secs [17] prev_ok (seek_time's outputs);
                          *       written AFTER the strobe: emu's time-seek latch reads it
                          *       at dpad_jump_fire (docs/firmware_model.md 4b) */
#define SEEK_O_OK    17
#define OUT_SMAP_ADDR 15 /* seek: seek_map raddr [7:0] */
/* the track table: toc_store's output stage masks START/END/TRK's numbers to 0 until the
 * echoed generation matches (written in this order, the echo last: docs 4b) */
#define OUT_TOC_START 16 /* toc: the current recording's first block (cdda_toc cur_start) */
#define OUT_TOC_END   17 /*      the block after it (cur_end) */
#define OUT_TOC_TRK   18 /*      the HUD word, bits below; written AFTER START/END */
#define TOC_O_TRK    16  /*      cur_track [22:16] (saturated at 99), blk10 is [15:0] */
#define TOC_O_NTR    23  /*      n_tracks  [29:23] (saturated at 99) */
#define TOC_O_PAST   30  /*      past_start (not masked) */
#define OUT_TOC_ADDR  19 /*      [9:0] the window's address (a skip's target entry at
                          *      PULSE_TOC_FIRE), [15:12] the generation published for,
                          *      [16] toc_err: sticky, a skip was dropped or a table refused */
#define TOC_O_ECHO   12
#define TOC_O_ERR    16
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
#define OUT_VCD      22  /* VCD/SVCD (rd_vcd.h): the levels below */
#define VCD_O_SID    0   /*        the video stream to decode, 0xE0 + this [1:0] */
#define VCD_O_MENU   2   /*        a menu is up: the D-pad is its */
#define VCD_O_AUD    3   /*        the MPEG audio stream, 0xC0 + this */
#define VCD_O_CH     4   /*        [5:4] 0 both channels, 1 the left on both sides, 2 the right */
#define VCD_O_SUB    6   /*        subtitles on */
#define VCD_O_SKIND  7   /*        [7] 1: SVCD's (0xBD 0x70), 0: CVD's; [9:8] a CVD's stream */
#define VCD_O_PAUSE  10  /*        the disc's own pause: its edges set and clear emu's pause_q */
#define VCD_O_TRICK  11  /*        a film plays: FF/REW held are trick play's */
#define OUT_SUB      23  /* cd_sub: [7:0] a byte for spu_decode; the bits below */
#define SUB_O_FIRST  8   /*        it is the unit's first */
#define SUB_O_PUSH   0x200u /*     changes: take this byte */
#define SUB_O_POP    0x400u /*     changes: IN_SUB's byte has been read */
#define SUB_O_PTS32  11
#define OUT_SUB_PTS  24  /*        the unit's PTS, [31:0] */
#define OUT_SUB_HX   25  /* an SVCD subtitle's second highlighted area (dvd/cd_hl2.sv): [31] there is
                          *        one [29:20] first [17:8] last column, 704 to a line */
#define OUT_SUB_HY   26  /*        [21:12] first [9:0] last line */
#define OUT_SUB_HC   27  /*        its colours, as HW_COLI */
#define FW_NOUT      28

/* ---- PULSE bits (fw_io NPULSE) ---- */
#define PULSE_SEEK    0x1u   /* scrub_seek_pulse */
#define PULSE_SEEK_TM 0x2u   /* scrub_tm_req: the same seek, by TIME */
#define PULSE_JUMP_ACK 0x4u  /* a jump event was handled (taken or refused): ends emu's
                              * audio-CD disc-span window, which must outlast the
                              * firmware's read of the envelope */
#define PULSE_DPAD_FIRE 0x08u /* dpad_jump_fire: into emu's jmp mux, back as EV_JUMP */
#define PULSE_DPAD_EVT  0x10u /* dpad_pend_evt: a counted press (pops the HUD) */
#define PULSE_DPAD_FAIL 0x20u /* dpad_pend_fail */
#define PULSE_TOC_FIRE  0x40u /* toc: skip to the start of the entry at OUT_TOC_ADDR (the
                               * target is read from the RAM: toc_store), into emu's jmp
                               * mux; in the SAME store as any PULSE_JUMP_ACK (emu's
                               * cdda_skip_hold: the fire must win over an earlier ack) */
#define PULSE_TOC_FIRE_END 0x80u /* ... to the image end (total_blk) */
#define PULSE_TRK_ENTER 0x100u /* trick: the entry seek; emu sets trick_active in this cycle */
#define PULSE_TRK_EXIT  0x200u /*        the exit seek; trick_active drops and trick_tail
                                *        rises in this cycle (the tail ends at seek_ack, in
                                *        emu, the cycle trick_ctrl ended it) */
#define PULSE_TRK_GO    0x400u /*        trick_go: the next jump may fire (every 250 ms) */
#define PULSE_TRK_TAILEND 0x800u /*      TAIL_MAX passed with no seek_ack: end the tail */
#define PULSE_AB_FIRE   0x1000u /* ab_jump_fire: A-B's loop-back, on the D-pad's jump words */
#define PULSE_AB_EVT    0x2000u /* ab_evt_w: A-B's state changed (the HUD popup) */
#define PULSE_AUD_STEP  0x4000u /* hud_aud_step_w: a press made while its own popup was up */
#define PULSE_SUB_STEP  0x8000u /* hud_sub_step_w */
#define FW_NPULSE     16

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
#define EV_TOC_SKIP   0x800u /* chap_pulse & toc_nav_on: a chapter burst on a track table
                              * (operands in IN_TOC_HDR) */
#define EV_AB         0x1000u /* ab_edge: the A-B Repeat press (B17) */
#define EV_AB_CXL     0x2000u /* chap_pulse | stop_restart: A-B's cancel (with EV_MOUNT) */
#define EV_TRK_BRK    0x4000u /* trick: while trick_active, the held direction stopped being
                               * a clean allowed hold for even one cycle (released, the other
                               * button, `allowed` falling): trick_ctrl exited on any such
                               * cycle, and a pass is longer than one */
#define EV_SHOW       0x8000u  /* hud_user_evt: a pause, seek, chapter or track change (bar up) */
#define EV_PGC        0x10000u /* pgc_loaded: a PGC's maps are complete (the bar's notches) */
/* the popup slot's, in transport_hud's ranking (hud.h's hud_evt) */
#define EV_LINK       0x20000u  /* vm_link_fail */
#define EV_AUD        0x40000u  /* audio_edge: the raw press */
#define EV_SUB        0x80000u  /* sub_edge */
#define EV_ANG        0x100000u /* the Angle press, inside an angle block */
#define EV_CHAP       0x200000u /* a chapter / track press that can act */
#define EV_PROT       0x400000u /* prot_evt_r */
#define EV_TTL        0x800000u /* a VR disc's new recording */
#define EV_VTS        0x1000000u /* vts_evt_r */
#define EV_SKPOP      0x2000000u /* dpad_pend_evt, the firmware's own strobe come back */
#define EV_ASP        0x4000000u /* aspct_evt_w */
#define EV_ABPOP      0x8000000u /* ab_evt_w, likewise */
#define EV_POPS       0xffe0000u
#define EV_DISP       0x10000000u /* display_edge */
#define EV_PERSIST    0x20000000u /* cdda_rise: a source with no picture starts with the line up */
#define EV_LOAD       0x40000000u /* start_streaming again: EV_MOUNT is the clock's to clear */
#define EV_NUDGE      0x80000000u /* Angle with no disc in: a notch on the logo's course */
#define EV_OVCTL      (EV_SHOW | EV_DISP | EV_PERSIST | EV_LOAD | EV_NUDGE)
#define EV_OV_SH      15          /* every event from here up is the overlays' */
#define FW_NEV        32
#define FW_NEVS       4
#define FW_NDAT       3
