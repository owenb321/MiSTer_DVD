#!/usr/bin/env python3
"""check_fw_io_wiring.py -- the player firmware's seams in dvd/emu.sv match dvd/fw/io.h.

WHY THIS IS A SCRIPT AND NOT A BENCH
------------------------------------
bench/dvd/run_fw_xform.sh proves the firmware converts IN[k] into OUT[k] exactly, but it
is HANDED the slots: it drives IN[k] itself and reads OUT[k] itself. Which core signal
feeds IN[k], and which consumer reads OUT[k], is a set of connections in dvd/emu.sv (no
bench), and the slot numbers live in a C header the RTL never sees. A slot swapped on
either side is a clock that shows the wrong time; a bench sees none of it.

What is checked (docs/firmware_model.md phase 2):
  [cpu]   one fw_cpu_sys and one fw_io, both on clk_sys and the same synchronous reset
          (the CPU's ORed with xm_cpu_hold, fw_xmem's: tools/check_fw_xmem_wiring.py);
          every io_* port of the CPU is the same net as fw_io's; no irq yet (32'd0)
  [map]   fw_io's NIN/NOUT/NEV/NPULSE/NCAP equal io.h's; each io.h IN_/OUT_ slot is the
          signal SLOTS below names, read out of fw_io's in_flat concatenation and the
          `assign <net> = fw_out_flat[..]` lines
  [image] the TCM's ram_init_file is the .mif DVD.qsf names, the Makefile builds it from
          the image emu.sv hands the simulation (FW_HEX), and DVD.qsf compiles the CPU,
          fw_cpu_sys and fw_io
  [err]   fw_io's io_err reaches telemetry word 26 bit 5 (never silent), directly or as a
          term of `assign fw_fault = ... | ...` (which also carries the XMEM faults)
  [retired] secs_bcd, scrub_ctrl, lin_rate, dpad_seek, seek_time, trick_ctrl, cdda_toc and
          ab_repeat are no longer instantiated in emu.sv
  The seek preview (dvd/fw/seek.h): IN_CHAP's chapter fields and seek_map's counts,
  IN_LIVE_BCD = the DVD playhead, OUT_SEEK_PREV on seek_prev_secs_w/ok_w, seek_map fed by
  the reader's streams with the firmware its table's only reader, its ovr in telemetry
  word 26 bit 6 ([err]).
  Also in [map]: the scrub's OUT_SCRUB and lin_rate's OUT_LIN fields, the PULSE bits, the
  cap_in edge vector, the ev_pulse vector (EV_*) and the stamped-event/data counts against
  io.h; EV_DAT's reader position is lin_pos_blk, the form read_lin_in reproduces; the IN_LIN_CTL
  word from io.h's LIN_C_* bits; the jump operands latched at jmp_fire; the audio-CD
  disc-span window held until the firmware's jump ack; hold_freeze from the want vector.
  The D-pad seek (dvd/fw/dpad.h): the press edges gated by O[45] exactly as dpad_seek's
  instance gated them (the keyboard/pad taps not), the cancel, dsi_busy's set and clear,
  nav_dsi's one table read port on OUT_DSI_ADDR / IN_DSI_TBL with no other reader, the
  OUT_DPAD fields and PULSE_DPAD_* on the dpad_* wires, and dpad_jump_fire into jmp_fire.
  Trick play (dvd/fw/trick.h): IN_TRICK from io.h's TRK_F_* bits (the pad|keyboard holds,
  trick_allowed, the reader's edge), IN_TRK_NAV = the reader's trick_nav, IN_TRK_CUR =
  dsi_nv_pck_lbn (the HUD's NAV pack, not IN_CUR_RBN's linear mux), the OUT_TRICK fields
  and OUT_TRK_RBN on the trick_* wires, PULSE_TRK_*, EV_TRK_BRK = trick_brk_ev and the
  break's definition (a clean allowed hold falling, gated by trick_active). The flops the
  pulses drive are tools/check_trick_wiring.py's.
  Unused numbers (io.h's table, returned by the two parallel ports): an IN slot is tied to
  32'd0 in in_flat, an EVENT bit is a zero literal in ev_pulse.
  The track table (dvd/fw/toc.h, the store dvd/toc_store.sv): IN_TOC_HDR from io.h's TOC_H_*
  fields, the window (OUT_TOC_ADDR -> IN_TOC_LO/HI, the firmware its only reader), the
  absolute lin_blk_w, EV_TOC_SKIP = chap_pulse & toc_nav_on, the OUT_TOC_* words and
  PULSE_TOC_* into toc_store's output stage, whose OUT_TOC_TRK slices match io.h's TOC_O_*,
  and its outputs onto cdda_toc's old wires; toc_err at telemetry word 26 bit 7 ([err]).
  [seam]  the C side of two orders the consumers depend on (fw_toc_tb scores them in
          simulation): a track skip's PULSE_TOC_* rides the same FW_PULSE store as the jump
          ack (emu's cdda_skip_hold: fire wins a tie, so an ack in a LATER store would end
          the skip's disc-span window early), after a re-check of the table; and
          OUT_TOC_START/END are written before OUT_TOC_TRK, the echo after it; A-B repeat's
          loop-back takes the shared jump words when it and the D-pad fire in one pass
          (the old mux's priority), with direction 0, all before the strobe.
  A-B repeat (dvd/fw/ab.h): EV_AB = ab_edge, EV_AB_CXL = chap_pulse | stop_restart, the
  state on OUT_DPAD [16:15], PULSE_AB_* on ab_jump_fire / ab_evt_w, ab_jump_fire into
  jmp_fire, and the operand mux reduced to the CD skip or the D-pad words.

Traps written against: strip_comments() first (the comments quote the old secs_bcd
hookup); nested parentheses in port nets (balanced extraction, not a regex); a lookup
that finds nothing or two is a NAMED FAIL.

Usage: check_fw_io_wiring.py [--emu F] [--io-h F] [--qsf F] [--sys F] [--make F] [--toc F]
                             [--player F] [--toc-h F] [--red]
Exit 0 = wired; 1 = named failures. --red mutates copies and requires each to fail.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from check_hl_btnn_wiring import strip_comments  # noqa: E402

# io.h slot name -> the concatenation elements emu.sv must put in it (whitespace-free,
# most significant first). IN_SCR_FLAGS is built from io.h's SCR_F_* bits instead.
SLOTS_IN = {
    'IN_SYS': ["31'd0", 'xm_xok'],
    'IN_OV_GEO': ['cdda_mode_w', '!step_paused', 'hud_dbg', '|hud_lv', 'cdda_mode_w|toc_nav_on',
                  'trick_active', 'pause_q', '(menus_on&&menu_active)|vcd_menu',
                  'logo_tt', 'ov_ah[10:0]', 'logo_base', 'ov_aw[10:0]'],
    'IN_SUB_PTS': ['ps_sp_pts[31:0]'],
    'IN_SUB': ['cd_sub_in'],
    'IN_VCD': ['av_stc[23:11]', 'ps_strm_seen', 'menus_on', 'vcd_seq', 'vcd_key'],
    'IN_LOGO': ['logo_hdr'],
    'IN_LOGO_COL': ['logo_hdr_col'],
    # the status line and popups (dvd/fw/hud.h); the levels in hud_lv are HUD_LV below
    'IN_HUD_LV': ["9'd0", 'prot_n', "2'd0", 'dpad_hold', 'lin_mode_w', 'toc_vr',
                  "toc_nav_on&&(toc_kind_w!=2'd1)", 'sub_on_eff', 'aspct_evt_analog_w',
                  'aspct_evt_val_w', 'hud_lv'],
    'IN_HUD_NUM': ["8'd0", 'rdr_play_vtsn', 'hud_dbg?cur_vts:burst_nr',
                   'hud_dbg?cur_pgcn_rd[7:0]:hud_cur_ch'],
    'IN_HUD_TOT': ["4'd0", 'pgc_playback_time_w[27:8]', 'vm_link_fail_pgcn'],
    'IN_HUD_AUD': ["1'b0", 'angle_count', 'cur_angle', 'audio_ntracks_w', 'aud_log', 'attr_a_lang_w'],
    'IN_HUD_SUB': ["5'd0", 'hud_sub_cnt', 'sp_sel', 'attr_s_lang_w'],
    'IN_OV': ["24'd0", 'hud_nr_ch'],
    'IN_PREV_RBN': ['bar_tgt_rbn_w'],
    'IN_CHAP': ['smap_cell_n', 'smap_pm_n', "7'd0", 'chap_disp_act&~toc_nav_on', 'hud_cur_ch'],
    'IN_CUR_RBN': ['scrub_cur_rbn'],
    'IN_T_FIRST': ['scrub_title_first_rbn'],
    'IN_T_LAST': ['scrub_title_last_rbn'],
    'IN_T_START': ['scrub_title_start_rbn'],
    'IN_T_END': ['scrub_title_end_rbn'],
    'IN_LIVE_BCD': ['cell_ready?whole_eltm_w:dsi_c_eltm'],
    'IN_T_SECS': ["16'd0", 'scrub_title_secs'],
    'IN_JUMP_BASE': ['scrub_jump_base'],
    'IN_JUMP_OFF': ['scrub_jump_off'],
    'IN_DSI_EA': ['dsi_vobu_ea'],
    'IN_DSI_NEXT': ['dsi_next_vobu'],
    'IN_DSI_PREV': ['dsi_prev_vobu'],
    'IN_DSI_TBL': ['dsi_tbl_rdata'],
    'IN_SMAP': ["8'd0", 'smap_rdata'],
    'IN_TRK_NAV': ['trick_nav_w'],
    'IN_TRK_CUR': ['dsi_nv_pck_lbn'],
    'IN_TOC_TOT': ['toc_total_w'],
    'IN_TOC_LO': ['toc_rdata_w[31:0]'],
    'IN_TOC_HI': ["15'd0", 'toc_rdata_w[48:32]'],
    'IN_TOC_LIN': ['lin_blk_w'],
}
# IN slots no port uses (io.h's RESERVED RANGES, returned): tied to 0
RESERVED_IN = {}
# IN_OV_GEO's elements, as ov_geo() names them, and io.h's bit for each flag
OV_GEO = ('cdda', 'seed', 'dbg', 'warn', 'notick', 'trick', 'pause', 'menu', 'tick', 'act_h', 'logo', 'act_w')
OV_GEO_BITS = {'OVG_LOGO': 11, 'OVG_TICK': 23, 'OVG_MENU': 24, 'OVG_PAUSE': 25, 'OVG_TRICK': 26, 'OVG_NOTICK': 27, 'OVG_WARN': 28,
               'OVG_DBG': 29, 'OVG_SEED': 30, 'OVG_CDDA': 31}
# IN_HUD_LV's fields: io.h's value for each, as the concatenation above places them
HUD_LV_BITS = {'HLV_ASP_SH': 6, 'HLV_ASP_AN': 1 << 8, 'HLV_SUB': 1 << 9, 'HLV_TR': 1 << 10,
               'HLV_TT': 1 << 11, 'HLV_LINEAR': 1 << 12, 'HLV_HOLD': 1 << 13, 'HLV_PROT_SH': 16}
# hud_lv, most significant first: hud.h's hud_lvt[] order (5 = unsupported audio .. 0 = stop)
HUD_LV = ('aud_unsupported', 'img_unplayable', 'css_scrambled', "prot_n!=7'd0&&iso_mode_w",
          'drive_busy_w', 'stopped_w&stop_kept_w')
# EV_DAT 2: the track-relative position, latched in hardware with the PTS (the one place
# the core still forms it), with toc_store's gated bounds
LIN_POS = 'toc_nav_on?(lin_blk_w-cdda_cur_start_w):lin_blk_w'
# IN_TOC_HDR: io.h field (mask/bit/shift name) -> (wire, width), contiguous from bit 0
TOC_HDR = {'TOC_H_N': ('toc_n_ent_w', 11), 'TOC_H_VALID': ('cdda_toc_valid_w', 1),
           'TOC_H_GEN_SH': ('toc_gen_w', 4), 'TOC_H_DIR': ('chap_dir', 1),
           'TOC_H_MAG_SH': ('chap_mag', 5), 'TOC_H_NAV': ('toc_nav_w', 1),
           'TOC_H_TXT': ('toc_txt_v', 1), 'TOC_H_TXG_SH': ('toc_txt_gen', 3)}
# toc_store: port -> net
TOC_STORE = {'clk': 'clk_sys', 'rst_n': 'reset_n', 'ioctl_download': 'ioctl_download',
             'ioctl_wr': 'ioctl_wr', 'ioctl_addr': 'ioctl_addr', 'ioctl_dout': 'ioctl_dout',
             'ioctl_index': 'ioctl_index', 'mount': 'start_streaming',
             'toc_valid': 'cdda_toc_valid_w', 'kind': 'toc_kind_w', 'nav_on': 'toc_nav_w',
             'n_ent': 'toc_n_ent_w', 'total_blk': 'toc_total_w', 'gen': 'toc_gen_w',
             'txt_valid': 'toc_txt_v', 'txt_gen': 'toc_txt_gen',
             'raddr': 'toc_raddr', 'rdata': 'toc_rdata_w', 'fw_start': 'toc_fw_start',
             'fw_end': 'toc_fw_end', 'fw_trk': 'toc_fw_trk', 'fw_echo': 'toc_echo',
             'fw_fire': 'toc_fw_fire', 'fw_fire_end': 'toc_fw_fire_end',
             'n_tracks': 'cdda_ntracks_w', 'cur_track': 'cdda_curtrk_w',
             'cur_start': 'cdda_cur_start_w', 'cur_end': 'cdda_cur_end_w',
             'cur_blk10': 'toc_blk10_w', 'past_start': 'cdda_past_start_w',
             'skip_fire': 'cdda_jump_fire', 'skip_tgt': 'cdda_jump_base'}
# fields of OUT_TOC_ADDR: wire -> (io.h bit name or literal low bit, width)
TOC_ADDR_FIELDS = {'toc_raddr': (0, 10), 'toc_echo': ('TOC_O_ECHO', 4), 'toc_err': ('TOC_O_ERR', 1)}
# IN_TRICK: io.h bit -> wire; the flags are 4 bits, the VCD's auto pause mark above them
TRK_FLAGS = {'TRK_F_FF': 'trick_held_ff', 'TRK_F_REW': 'trick_held_rew',
             'TRK_F_ALLOW': 'trick_allowed', 'TRK_F_EDGE': 'trick_edge_w'}
TRK_FLAGS_W = 4
# the trick wires behind IN_TRICK and EV_TRK_BRK (whitespace-free): the holds that drove
# trick_ctrl's .held_ff/.held_rew, and the break = a clean allowed hold falling, gated by
# trick_active (so a pending break belongs to the firmware's current session)
TRK_WIRES = {'trick_held_ff': 'pad_ff_held|kbd_ff_held', 'trick_held_rew': 'pad_rew_held|kbd_rew_held',
             'trick_ok_ff': 'trick_allowed&trick_held_ff&~trick_held_rew',
             'trick_ok_rew': 'trick_allowed&trick_held_rew&~trick_held_ff',
             'trick_brk_ev': 'trick_active&((trick_ok_q[0]&~trick_ok_ff)|(trick_ok_q[1]&~trick_ok_rew))'}
# fields of OUT_TRICK: wire -> (io.h bit name, width)
TRK_FIELDS = {'trick_tier': ('TRK_O_TIER', 2), 'trick_rev': ('TRK_O_REV', 1),
              'trick_need_rel': ('TRK_O_REL', 1), 'trick_entries_w': ('TRK_O_NENT', 16)}
# IN_SCR_FLAGS: io.h bit -> wire; the word is FLAGS_W bits wide, an unnamed bit is 1'b0
FLAGS = {'SCR_F_IN_TITLE': 'scrub_in_title', 'SCR_F_TM_TITLE': 'scrub_tm_title',
         'SCR_F_JUMP_DIR': 'scrub_jump_dir', 'SCR_F_MENU_NAV': 'menu_nav',
         'SCR_F_LIN_SEEK': 'lin_seek_ok_w', 'SCR_F_DSI_BUSY': 'dsi_busy',
         'SCR_F_AUD_DRY': 'aud_drained_w', 'SCR_F_VBUF_EMPTY': 'vbuf_empty'}
FLAGS_W = 8
# IN_LIN_CTL: io.h bit (or shift) -> (wire, width); [15:0] is the host rate
LIN_CTL = {'LIN_C_EN': ('lin_mode_w', 1), 'LIN_C_RAW': ('raw_mode_w', 1),
           'LIN_C_CDDA': ('cdda_mode_w', 1), 'LIN_C_FS_SH': ('cdda_fs_w', 2),
           'LIN_C_PREV_REQ': ('bar_active_w', 1), '': ('toc_blk10_w', 16)}
# fields of OUT_LIN / OUT_LIN_TOT
LIN_FIELDS = {'lin_blk10_w': ('OUT_LIN', 0, 24), 'lin_blk10_ok_w': ('OUT_LIN', 'LIN_O_OK', 1),
              'lin_total_secs_w': ('OUT_LIN_TOT', 0, 17),
              # the seek preview (dvd/fw/seek.h) and seek_map's read address
              'seek_prev_secs_w': ('OUT_SEEK_PREV', 0, 17), 'seek_prev_ok_w': ('OUT_SEEK_PREV', 'SEEK_O_OK', 1),
              'smap_raddr': ('OUT_SMAP_ADDR', 0, 8)}
EVENTS = {'EV_PTS': 'ps_vid_pts_valid', 'EV_MOUNT': 'start_streaming', 'EV_FLUSH': 'load_flush',
          'EV_SEC': 'sec_tick', 'EV_JUMP': 'jmp_fire', 'EV_DSI': 'dsi_commit',
          'EV_CANCEL': 'dpad_cancel_ev', 'EV_RT': 'dpad_rt_ev', 'EV_LF': 'dpad_lf_ev',
          'EV_UP': 'dpad_up_ev', 'EV_DN': 'dpad_dn_ev', 'EV_TOC_SKIP': 'toc_skip_ev',
          'EV_TRK_BRK': 'trick_brk_ev', 'EV_AB': 'ab_edge', 'EV_AB_CXL': 'ab_cxl_ev',
          'EV_SHOW': 'hud_user_evt', 'EV_PGC': 'pgc_loaded', 'EV_LINK': 'vm_link_fail',
          'EV_AUD': 'audio_edge', 'EV_SUB': 'sub_edge', 'EV_ANG': "angle_edge&&(angle_count!=4'd0)",
          'EV_CHAP': 'hud_chap_ev', 'EV_PROT': 'prot_evt_r', 'EV_TTL': 'toc_rec_chg&&toc_vr',
          'EV_VTS': 'vts_evt_r', 'EV_SKPOP': 'dpad_pend_evt', 'EV_ASP': 'aspct_evt_w',
          'EV_ABPOP': 'ab_evt_w', 'EV_DISP': 'display_edge', 'EV_PERSIST': 'cdda_rise',
          'EV_LOAD': 'start_streaming', 'EV_NUDGE': 'angle_edge&&!media_seen'}
# the idle logo (dvd/logo_draw.sv draws, dvd/fw/logo.h moves it): port -> net. Its raster
# position is the overlays' (ov_hx / ov_vy: the overscan box), its vis the ungated level,
# so a logo that must go goes in the same cycle, not at the firmware's next turn.
LOGO_DRAW = {'clk': 'clk_sys', 'rst_n': 'reset_n', 'h_pos': 'ov_hx', 'v_pos': 'ov_vy', 'vis': 'logo_base',
             'ioctl_download': 'ioctl_download', 'ioctl_wr': 'ioctl_wr', 'ioctl_addr': 'ioctl_addr',
             'ioctl_dout': 'ioctl_dout', 'ioctl_index': 'ioctl_index', 'hdr': 'logo_hdr',
             'hdr_col': 'logo_hdr_col', 'logo_on': 'logo_on_w', 'logo_rgb': '{logo_r_w,logo_g_w,logo_b_w}'}
LOGO_BASE = ('(logo_hold||cd_screen||(!media_seen&&!video_live_s2&&!img_streaming))&&!img_unplayable&&'
             "!(ioctl_download&&ioctl_index==16'd0)")
# EVENT bits no port uses (returned): a zero literal in ev_pulse
RESERVED_EV = {}
# A-B repeat's event wires, as ab_repeat_inst's ports were (whitespace-free); its
# start_streaming term is EV_MOUNT, already an event
AB_EV = {'ab_edge': 'joy_ab&~joy_prev[20]', 'ab_cxl_ev': 'chap_pulse|stop_restart'}
# the D-pad's event wires, as dpad_seek_inst's ports were (whitespace-free)
DPAD_EV = {'dpad_rt_ev': '(dpad_seek_en&rt_edge)|kbd_ff_jump|pad_ff_jump',
           'dpad_lf_ev': '(dpad_seek_en&lf_edge)|kbd_rew_jump|pad_rew_jump',
           'dpad_up_ev': 'dpad_seek_en&up_edge', 'dpad_dn_ev': 'dpad_seek_en&dn_edge',
           'dpad_cancel_ev': 'jump_ack|chap_pulse'}
# fields of OUT_VCD
VCD_FIELDS = {'vcd_vid_sid': ('VCD_O_SID', 2), 'vcd_aud1': ('VCD_O_AUD', 1), 'vcd_ch': ('VCD_O_CH', 2), 'vcd_sub_on': ('VCD_O_SUB', 1), 'vcd_skind': ('VCD_O_SKIND', 3), 'vcd_menu': ('VCD_O_MENU', 1)}   # vcd_menu: only while the disc is in
# fields of OUT_DPAD: wire -> (io.h bit name, width)
DPAD_FIELDS = {'dpad_pend': ('DPAD_O_PEND', 1), 'dpad_pend_dir': ('DPAD_O_DIR', 1),
               'dpad_jump_dir': ('DPAD_O_JDIR', 1)}
# OUT slot -> the wire an `assign <wire> = fw_out_flat[..]` drives from the whole word
SLOTS_OUT = {
    'OUT_SEEK_RBN': 'scrub_seek_rbn',
    'OUT_BAR_BASE': 'bar_base_rbn_w',
    'OUT_BAR_TGT': 'bar_tgt_rbn_w',
    'OUT_DPAD_BASE': 'dpad_jump_base',
    'OUT_DPAD_OFF': 'dpad_jump_off',
    'OUT_TOC_START': 'toc_fw_start',
    'OUT_TOC_END': 'toc_fw_end',
    'OUT_TOC_TRK': 'toc_fw_trk',
    'OUT_TRK_RBN': 'trick_seek_rbn',
}
# fields of OUT_SCRUB: wire -> (io.h bit name or literal low bit, width)
SCRUB_FIELDS = {'scrub_tgt_secs': (0, 17), 'bar_active_w': ('SCRUB_O_BAR', 1)}
PULSES = {'PULSE_SEEK': 'scrub_seek_pulse', 'PULSE_SEEK_TM': 'scrub_tm_req',
          'PULSE_JUMP_ACK': 'fw_jump_ack', 'PULSE_DPAD_FIRE': 'dpad_jump_fire',
          'PULSE_DPAD_EVT': 'dpad_pend_evt', 'PULSE_DPAD_FAIL': 'dpad_pend_fail',
          'PULSE_TOC_FIRE': 'toc_fw_fire', 'PULSE_TOC_FIRE_END': 'toc_fw_fire_end',
          'PULSE_TRK_ENTER': 'trick_enter_p', 'PULSE_TRK_EXIT': 'trick_exit_p',
          'PULSE_TRK_GO': 'trick_go', 'PULSE_TRK_TAILEND': 'trick_tail_end',
          'PULSE_AB_FIRE': 'ab_jump_fire', 'PULSE_AB_EVT': 'ab_evt_w',
          'PULSE_AUD_STEP': 'hud_aud_step_w', 'PULSE_SUB_STEP': 'hud_sub_step_w'}
CAPS = {'CAP_FWD': 'scrub_want_fwd', 'CAP_BWD': 'scrub_want_bwd'}
IO_PORTS = ('io_addr', 'io_wdata', 'io_sel', 'io_we', 'io_stb', 'io_ack', 'io_rdata')


def scrub_wire(src, port):
    """The expression on `wire [..] scrub_<port> = <expr>;` in emu.sv (whitespace-free),
    or None. These wires replaced dvd/scrub_ctrl.sv's input ports when hold-to-seek
    became firmware; checkers that read `.port(...)` off the old instance read them
    here instead (src: strip_comments()'d emu.sv)."""
    m = re.findall(r'\bwire\s*(?:\[[^\]]*\]\s*)?scrub_' + re.escape(port) + r'\s*=\s*([^;]+);', src)
    return re.sub(r'\s+', '', m[0]) if len(m) == 1 else None


def ov_geo(src):
    """{OV_GEO name: the expression emu.sv puts in IN_OV_GEO}, whitespace-free, or None. They were dvd/seek_bar.sv's ports until the bar became
    firmware; the checkers that read them off the instance read them here
    (src: strip_comments()'d emu.sv)."""
    ios = instances(src, 'fw_io')
    el = split_concat(conn(ios[0][1], 'in_flat') or '') if len(ios) == 1 else None
    if not el or el.count('bar_tgt_rbn_w') != 1:
        return None
    i = el.index('bar_tgt_rbn_w') + 1
    if len(el) < i + len(OV_GEO):
        return None
    geo = dict(zip(OV_GEO, el[i:i + len(OV_GEO)]))
    # 11 bits hold every raster; the net is what the callers compare
    geo.update((k, re.sub(r'\[10:0\]$', '', geo[k])) for k in ('act_h', 'act_w'))
    return geo


def wire_rhs(src, name):
    """The one `wire .. name = expr;`, whitespace-free, or the name itself."""
    m = re.findall(r'\bwire\b[^;=]*?\b' + re.escape(name) + r'\s*=\s*([^;]+);', src)
    return re.sub(r'\s+', '', m[0]) if len(m) == 1 else name


def with_hud(src):
    """src plus a transport_hud instance as emu.sv used to carry it, rebuilt from what the
    firmware's status line (dvd/fw/hud.h) is given now: fw_io's IN_HUD_* / IN_OV_GEO elements,
    its events and its step pulses, and ov_draw's raster position. The checkers that state the
    status line's wiring port by port read it here unchanged. A word that is not the shape
    SLOTS_IN names gives no instance, which they all report. (src: strip_comments()'d emu.sv)"""
    ios, dr = instances(src, 'fw_io'), instances(src, 'ov_draw')
    if len(ios) != 1 or len(dr) != 1 or instances(src, 'transport_hud'):
        return src
    el = split_concat(conn(ios[0][1], 'in_flat') or '') or []
    ev = split_concat(conn(ios[0][1], 'ev_pulse') or '') or []
    geo = ov_geo(src)
    if 'logo_hdr_col' in el:
        el = el[el.index('logo_hdr_col'):]      # the slots above are a VCD's
    if el[:2] != ['logo_hdr_col', 'logo_hdr'] or ev[:1] != [EVENTS['EV_NUDGE']]:
        return src
    el, ev = el[2:], ev[1:]          # the logo's, ahead of the status line's
    # IN 33..29, the next elements: SUB 4, AUD 6, TOT 3, NUM 4, LV 11
    if len(el) < 28 or len(ev) < 17 or geo is None or el[27] != 'hud_lv':
        return src
    lv = split_concat(wire_rhs(src, 'hud_lv'))
    if not lv or len(lv) != 6:
        return src
    p = {'sub_cnt': wire_rhs(src, el[1]), 'sub_no': "{1'b0,%s}+6'd1" % el[2], 'sub_lang': el[3],
         'ang_cnt': el[5], 'ang_no': el[6], 'aud_cnt': el[7], 'aud_no': "{1'b0,%s}+4'd1" % el[8],
         'aud_lang': el[9], 'total_time': el[11], 'link_pgcn': el[12], 'vts_no': el[14],
         'nr_pgm': el[15], 'cur_pgm': el[16], 'prot_no': el[18], 'ttl_mode': el[22],
         'trk_mode': el[23], 'sub_enabled': el[24], 'aspct_analog': el[25], 'aspct_val': el[26]}
    p.update(zip(('aud_warn', 'img_warn', 'css_warn', 'prot_hold', 'busy_warn', 'stop_on'), lv))
    p.update(zip(('load_evt', 'persist_set', 'display_edge', 'ab_evt', 'aspct_evt', 'seek_evt', 'vts_evt',
                  'ttl_evt', 'prot_evt', 'chap_evt', 'angle_evt', 'sub_evt', 'aud_evt', 'link_evt'), ev))
    p['chap_evt'] = wire_rhs(src, p['chap_evt'])
    p['show_evt'] = ev[15]
    p.update(menu_active=geo['menu'], pause_q=geo['pause'], pause_seed=geo['seed'], dbg_mode=geo['dbg'],
             trick=geo['trick'], act_h_i=geo['act_h'], act_w_i=geo['act_w'],
             h_pos=conn(dr[0][1], 'h_pos'), v_pos=conn(dr[0][1], 'v_pos'))
    for port, bit in (('aud_step_o', 14), ('sub_step_o', 15)):
        m = re.findall(r'\bassign\s+(\w+)\s*=\s*fw_pulse\[%d\]\s*;' % bit, src)
        p[port] = m[0] if len(m) == 1 else ''
    return src + '\ntransport_hud transport_hud_inst (\n' + ',\n'.join('    .%s (%s)' % kv for kv in p.items()) + '\n);\n'


def balanced(src, i):
    """src[i] == '(' -> the text up to its matching ')'."""
    depth = 0
    for j in range(i, len(src)):
        if src[j] == '(':
            depth += 1
        elif src[j] == ')':
            depth -= 1
            if depth == 0:
                return src[i + 1:j]
    return None


def instances(src, module):
    """[(params, body)] for every instantiation of module."""
    out = []
    for m in re.finditer(r'(?m)^\s*' + re.escape(module) + r'\b', src):
        i = m.end()
        params = ''
        k = re.match(r'\s*#\s*\(', src[i:])
        if k:
            p0 = i + k.end() - 1
            params = balanced(src, p0) or ''
            i = p0 + len(params) + 2
        k = re.match(r'\s*\w+\s*\(', src[i:])
        if not k:
            continue
        b0 = i + k.end() - 1
        out.append((params, balanced(src, b0) or ''))
    return out


def conn(body, port):
    m = re.search(r'\.' + re.escape(port) + r'\s*\(', body or '')
    if not m:
        return None
    v = balanced(body, m.end() - 1)
    return None if v is None else re.sub(r'\s+', '', v)


def split_concat(expr):
    """'{a,{b,c},(d?e:f)}' -> ['a', '{b,c}', '(d?e:f)'] (top level only)."""
    if not (expr.startswith('{') and expr.endswith('}')):
        return None
    parts, depth, cur = [], 0, ''
    for ch in expr[1:-1]:
        if ch in '({':
            depth += 1
        elif ch in ')}':
            depth -= 1
        if ch == ',' and depth == 0:
            parts.append(cur)
            cur = ''
        else:
            cur += ch
    parts.append(cur)
    return parts


def defines(hsrc):
    """io.h's numeric #defines: 12, 0x10u, or (1u << 16)."""
    out = {}
    for m in re.finditer(r'(?m)^\s*#define\s+(\w+)\s+(?:(0x[0-9a-fA-F]+|\d+)[uU]?\b|\(\s*1[uU]?\s*<<\s*(\d+)\s*\))', hsrc):
        out[m.group(1)] = int(m.group(2), 0) if m.group(2) else 1 << int(m.group(3))
    return out


def check(emu_p, ioh_p, qsf_p, sys_p, make_p, toc_p, pc_p, th_p):
    fails = []
    toc_src = strip_comments(open(toc_p).read())
    cstrip = lambda t: re.sub(r'\s+', '', re.sub(r'//[^\n]*', '', re.sub(r'/\*.*?\*/', '', t, flags=re.S)))
    pc, th = cstrip(open(pc_p).read()), cstrip(open(th_p).read())
    emu = strip_comments(open(emu_p).read())
    ioh = re.sub(r'/\*.*?\*/', '', open(ioh_p).read(), flags=re.S)
    qsf = '\n'.join(l for l in open(qsf_p).read().splitlines() if not l.lstrip().startswith('#'))
    sysv = strip_comments(open(sys_p).read())
    mk = open(make_p).read()
    d = defines(ioh)

    # [ov] the overlay window: the drawing block takes fw_io's strobe and the shared address
    # and data, and io.h's flag bits are where ov_geo's order puts them
    dr = instances(emu, 'ov_draw')
    if len(dr) != 1:
        fails.append(f'[ov] want one ov_draw in emu.sv, found {len(dr)}')
    else:
        io0 = instances(emu, 'fw_io')
        iob = io0[0][1] if io0 else ''
        for p, w in (('clk', 'clk_sys'), ('rst_n', 'reset_n'), ('h_pos', 'ov_hx'), ('v_pos', 'ov_vy'),
                     ('short_h', "act_h_eff<=12'd288?ov_ah:12'd0"),
                     ('we', conn(iob, 'ov_we')), ('waddr', (conn(iob, 'rw_addr') or '') + '[9:2]'),
                     ('wdata', conn(iob, 'rw_wdata')),
                     ('pal_idx', 'sp_sel_col'), ('pal_rgb', '{pal_r,pal_g,pal_b}'), ('bar_on', 'bar_on_w'),
                     ('bar_rgb', '{bar_r_w,bar_g_w,bar_b_w}'), ('bar_alpha', 'bar_alpha_w'),
                     ('hud_on', 'hud_on_w'), ('hud_rgb', '{hud_r_w,hud_g_w,hud_b_w}'), ('hud_alpha', 'hud_alpha_w')):
            if not w or conn(dr[0][1], p) != w:
                fails.append(f'[ov] ov_draw .{p}({conn(dr[0][1], p)}), want {w}')
        if conn(iob, 'ov_we') and not re.search(r'\bwire\s+' + re.escape(conn(iob, 'ov_we')) + r'\s*;', emu):
            fails.append('[ov] fw_io .ov_we drives an undeclared net')
        # [logo] the same window, three addresses of it, and the logo's own nets
        lo = instances(emu, 'logo_draw')
        if len(lo) != 1:
            fails.append(f'[logo] want one logo_draw in emu.sv, found {len(lo)}')
        else:
            want = dict(LOGO_DRAW, we=conn(iob, 'ov_we'), waddr=(conn(iob, 'rw_addr') or '') + '[8:2]',
                        wdata=conn(iob, 'rw_wdata'))
            for p, w in want.items():
                if not w or conn(lo[0][1], p) != w:
                    fails.append(f'[logo] logo_draw .{p}({conn(lo[0][1], p)}), want {w}')
    flat = re.sub(r'\s+', '', emu)
    if flat.count('assignlogo_base=' + LOGO_BASE + ';') != 1:
        fails.append('[logo] logo_base is not ' + LOGO_BASE)
    if flat.count("always@(posedgeclk_sys)if(!reset_n)logo_tt<=1'b0;"
                  "elseif(av_refresh_tick&&logo_base)logo_tt<=~logo_tt;") != 1:
        fails.append('[logo] logo_tt does not flip once per refresh while logo_base, from 0 at reset_n')
    if 'LGH_GOOD(1u<<19|1u<<28)' not in re.sub(r'\s+', '', ioh):
        fails.append('[logo] io.h LGH_GOOD is not logo_draw hdr bits 19 and 28')
    for f, b in (('LGH_FIX', 17), ('LGH_1X', 18)):
        if d.get(f) != 1 << b:
            fails.append(f'[logo] io.h {f} is {d.get(f)}, want bit {b}')
    if d.get('OV_PAL') != 0x70 or d.get('OVG_H_SH') != 12 or d.get('OVG_WH') != 0x7ff:
        fails.append('[ov] io.h OV_PAL / OVG_H_SH / OVG_WH are not 0x70 / 12 / 0x7ff')
    for f in ('ov_draw', 'logo_draw'):
        if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/' + f + r'\.sv\s*$', qsf):
            fails.append(f'[ov] DVD.qsf does not compile dvd/{f}.sv')
    for f, b in OV_GEO_BITS.items():
        if d.get(f) != 1 << b:
            fails.append(f'[ov] io.h {f} is {d.get(f)}, want bit {b}')
    for f, v in HUD_LV_BITS.items():
        if d.get(f) != v:
            fails.append(f'[ov] io.h {f} is {d.get(f)}, want {v}')
    if split_concat(wire_rhs(emu, 'hud_lv')) != list(HUD_LV):
        fails.append(f'[ov] hud_lv is {wire_rhs(emu, "hud_lv")}, want hud.h\'s hud_lvt order {HUD_LV}')
    if wire_rhs(emu, 'hud_chap_ev') != '(chnext_edge|chprev_edge)&&(cell_ready||toc_nav_on)&&!menu_active':
        fails.append(f'[ov] hud_chap_ev is {wire_rhs(emu, "hud_chap_ev")}')
    if wire_rhs(emu, 'hud_sub_cnt') != "sp_tbl_ok?({1'b0,subp_last_decl}+6'd1):subp_ntracks_w":
        fails.append(f'[ov] hud_sub_cnt is {wire_rhs(emu, "hud_sub_cnt")}')

    cpus, ios = instances(emu, 'fw_cpu_sys'), instances(emu, 'fw_io')
    if len(cpus) != 1 or len(ios) != 1:
        fails.append(f'[cpu] want one fw_cpu_sys and one fw_io in emu.sv, found {len(cpus)} and {len(ios)}')
        return fails
    (cp, cb), (ip, ib) = cpus[0], ios[0]
    # [cpu]
    if conn(cb, 'clk') != 'clk_sys' or conn(ib, 'clk') != 'clk_sys':
        fails.append(f'[cpu] clocks: fw_cpu_sys .clk({conn(cb, "clk")}), fw_io .clk({conn(ib, "clk")}), want clk_sys')
    if conn(cb, 'reset') is None or conn(cb, 'reset') != f"{conn(ib, 'rst')}|xm_cpu_hold":
        fails.append(f'[cpu] resets differ: fw_cpu_sys .reset({conn(cb, "reset")}), fw_io .rst({conn(ib, "rst")})')
    for p in IO_PORTS:
        if conn(cb, p) is None or conn(cb, p) != conn(ib, p):
            fails.append(f'[cpu] .{p}: fw_cpu_sys ({conn(cb, p)}) != fw_io ({conn(ib, p)})')
    if conn(cb, 'irq') != "32'd0":
        fails.append(f'[cpu] .irq({conn(cb, "irq")}): no interrupt source is defined yet, want 32\'d0')
    # [map]
    for prm, key in (('NIN', 'FW_NIN'), ('NOUT', 'FW_NOUT')):
        got = conn(ip, prm)
        if key not in d or got is None or int(got) != d[key]:
            fails.append(f'[map] fw_io #(.{prm}({got})) vs io.h {key} = {d.get(key)}')
    # in_flat: expected elements, highest slot first
    exp, why = [], {}
    for k in range(d.get('FW_NIN', 0) - 1, -1, -1):
        names = [n for n, v in d.items() if n.startswith('IN_') and v == k]
        if not names and k in RESERVED_IN:
            why[len(exp)] = f'IN {k} reserved: {RESERVED_IN[k]}'
            exp.append("32'd0")
            continue
        if len(names) != 1:
            fails.append(f'[map] io.h names IN slot {k} {len(names)} times')
            continue
        n = names[0]
        if n == 'IN_SCR_FLAGS':
            at = {d[f].bit_length() - 1: w for f, w in FLAGS.items() if f in d and d[f]}
            if len(at) != len(FLAGS) or max(at) >= FLAGS_W:
                fails.append('[map] io.h SCR_F_* are not %d distinct bits below %d' % (len(FLAGS), FLAGS_W))
            el = ["%d'd0" % (32 - FLAGS_W)] + [at.get(b, "1'b0") for b in range(FLAGS_W - 1, -1, -1)]
        elif n == 'IN_TRICK':
            at = {d[f].bit_length() - 1: w for f, w in TRK_FLAGS.items() if f in d and d[f]}
            if len(at) != len(TRK_FLAGS) or max(at) >= TRK_FLAGS_W:
                fails.append('[map] io.h TRK_F_* are not %d distinct bits below %d' % (len(TRK_FLAGS), TRK_FLAGS_W))
            if d.get('TRK_F_TRG_SH') != TRK_FLAGS_W:       # above them, cd_trig's 17 bits
                fails.append('[map] io.h TRK_F_TRG_SH is not %d' % TRK_FLAGS_W)
            el = ["%d'd0" % (32 - TRK_FLAGS_W - 17), 'trig_mark'] + [at.get(b, "1'b0") for b in range(TRK_FLAGS_W - 1, -1, -1)]
        elif n == 'IN_LIN_CTL':
            fld, top = [], 0
            for f, (w, wd) in LIN_CTL.items():
                lo = 0 if f == '' else (d.get(f, -1) if f.endswith('_SH') else d.get(f, 0).bit_length() - 1)
                if lo < 0:
                    fails.append(f'[map] io.h has no {f}')
                fld.append((lo, w, wd))
                top = max(top, lo + wd)
            fld.sort(reverse=True)
            if any(fld[i][0] != fld[i + 1][0] + fld[i + 1][2] for i in range(len(fld) - 1)) or fld[-1][0] != 0:
                fails.append('[map] io.h LIN_C_* fields are not contiguous from bit 0: %s' % fld)
            el = ["%d'd0" % (32 - top)] + [w for _, w, _ in fld]
        elif n == 'IN_TOC_HDR':
            fld, top = [], 0
            for f, (w, wd) in TOC_HDR.items():
                v = d.get(f, -1)
                if v < 0:
                    fails.append(f'[map] io.h has no {f}')
                lo = v if f.endswith('_SH') else (v & -v).bit_length() - 1
                if f == 'TOC_H_N' and v != (1 << wd) - 1:
                    fails.append(f'[map] io.h {f} is {v:#x}, want {(1 << wd) - 1:#x}')
                fld.append((lo, w, wd))
                top = max(top, lo + wd)
            fld.sort(reverse=True)
            if any(fld[i][0] != fld[i + 1][0] + fld[i + 1][2] for i in range(len(fld) - 1)) or fld[-1][0] != 0:
                fails.append('[map] io.h TOC_H_* fields are not contiguous from bit 0: %s' % fld)
            el = ["%d'd0" % (32 - top)] + [w for _, w, _ in fld]
        elif n in SLOTS_IN:
            el = SLOTS_IN[n]
        else:
            fails.append(f'[map] io.h slot {n} has no expected wiring in this checker')
            continue
        for e in el:
            why[len(exp)] = n
            exp.append(e)
    got = split_concat(conn(ib, 'in_flat') or '') or []
    if got != exp:
        i = next((i for i in range(min(len(got), len(exp))) if got[i] != exp[i]), min(len(got), len(exp)))
        fails.append(f'[map] in_flat element {i} ({why.get(i, "past the end")}) is '
                     f'{got[i] if i < len(got) else None}, want {exp[i] if i < len(exp) else None}')
    outn = conn(ib, 'out_flat')

    def assigned(net):
        a = re.findall(r'\bassign\s+' + re.escape(net) + r'\s*=\s*([^;]+);', emu)
        return re.sub(r'\s+', '', a[0]) if len(a) == 1 else None
    for name, net in SLOTS_OUT.items():
        k = d.get(name)
        if k is None:
            fails.append(f'[map] io.h has no {name}')
        elif assigned(net) != f'{outn}[{32 * k + 31}:{32 * k}]':
            fails.append(f'[map] {net} = {assigned(net)}, want {outn}[{32 * k + 31}:{32 * k}] ({name})')
    k = d.get('OUT_SCRUB', 0)
    for net, (lo, w) in SCRUB_FIELDS.items():
        lo = d.get(lo, -999) if isinstance(lo, str) else lo
        b0 = 32 * k + lo
        want = f'{outn}[{b0}]' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if assigned(net) != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} (OUT_SCRUB)')
    for net, (lo, w) in DPAD_FIELDS.items():
        b0 = 32 * d.get('OUT_DPAD', -999) + d.get(lo, -999)
        want = f'{outn}[{b0}]' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if assigned(net) != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} (OUT_DPAD)')
    for net, (lo, w) in TRK_FIELDS.items():
        b0 = 32 * d.get('OUT_TRICK', -999) + d.get(lo, -999)
        want = f'{outn}[{b0}]' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if assigned(net) != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} (OUT_TRICK)')
    for net, (lo, w) in VCD_FIELDS.items():
        b0 = 32 * d.get('OUT_VCD', -999) + d.get(lo, -999)
        want = f'{outn}[{b0}]&raw_mode_w' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if net == 'vcd_ch':                    # like the one-bit fields: nothing outlives the disc
            want += '&{2{raw_mode_w}}'
        if (assigned(net) or '').replace(' ', '') != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} (OUT_VCD)')
    b0 = 32 * d.get('OUT_DSI_ADDR', -999)
    if assigned('dsi_tbl_raddr') != f'{outn}[{b0 + 5}:{b0}]':
        fails.append(f'[map] dsi_tbl_raddr = {assigned("dsi_tbl_raddr")}, want {outn}[{b0 + 5}:{b0}] (OUT_DSI_ADDR)')
    for net, (slot, lo, w) in LIN_FIELDS.items():
        lo = d.get(lo, -999) if isinstance(lo, str) else lo
        b0 = 32 * d.get(slot, -999) + lo
        want = f'{outn}[{b0}]' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if assigned(net) != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} ({slot})')
    for net, (lo, w) in TOC_ADDR_FIELDS.items():
        lo = d.get(lo, -999) if isinstance(lo, str) else lo
        b0 = 32 * d.get('OUT_TOC_ADDR', -999) + lo
        want = f'{outn}[{b0}]' if w == 1 else f'{outn}[{b0 + w - 1}:{b0}]'
        if assigned(net) != want:
            fails.append(f'[map] {net} = {assigned(net)}, want {want} (OUT_TOC_ADDR)')
    # the track table's store: its ports, its window's only reader, the request event, and
    # the OUT_TOC_TRK slices its output stage takes against io.h's TOC_O_* bits
    ts = instances(emu, 'toc_store')
    if len(ts) != 1:
        fails.append(f'[map] {len(ts)} toc_store instances, want 1')
    else:
        for p_, w_ in TOC_STORE.items():
            if conn(ts[0][1], p_) != w_:
                fails.append(f'[map] toc_store .{p_}({conn(ts[0][1], p_)}), want {w_}')
    if len(re.findall(r'\btoc_rdata_w\b', emu)) != 4:      # declared, toc_store, IN_TOC_HI/LO
        fails.append('[map] toc_rdata_w has a reader besides the firmware (or is not in in_flat)')
    tse = re.findall(r'\bwire\s+toc_skip_ev\s*=\s*([^;]+);', emu)
    if len(tse) != 1 or re.sub(r'\s+', '', tse[0]) != 'chap_pulse&toc_nav_on':
        fails.append(f'[map] toc_skip_ev = {tse}, want chap_pulse & toc_nav_on (cdda_toc .skip_req)')
    if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/toc_store\.sv\s*$', qsf):
        fails.append('[map] DVD.qsf does not compile dvd/toc_store.sv')
    tsv = re.sub(r'\s+', '', toc_src)
    for net, (lo, w) in {'cur_blk10': (0, 16), 'cur_track': ('TOC_O_TRK', 7),
                         'n_tracks': ('TOC_O_NTR', 7), 'past_start': ('TOC_O_PAST', 1)}.items():
        lo = d.get(lo, -999) if isinstance(lo, str) else lo
        sl = f'fw_trk[{lo}]' if w == 1 else f'fw_trk[{lo + w - 1}:{lo}]'
        if not re.search(r'assign' + net + r'=[^;]*' + re.escape(sl), tsv):
            fails.append(f'[map] toc_store {net} does not take {sl} (io.h OUT_TOC_TRK)')
    # [seam] the firmware's order (player.c, toc.h; comments stripped)
    if not re.search(r'if\(tc\.pulse\)toc_recheck\(&tc\);uint32_tpul=scr\.pulse\|[^;]*\|tc\.pulse;', pc):
        fails.append('[seam] player.c: tc.pulse is not ORed into the strobe with scr.pulse (the jump ack), right after toc_recheck')
    if not re.search(r'toc_pass\(&tc,ev\);(?:(?!FW_PULSE=).)*uint32_tpul=', pc):
        fails.append('[seam] player.c: toc_pass does not run before the strobe it feeds')
    # A-B's loop-back owns the shared jump words in a pass both fire in, and the direction
    # bit reads 0 then (the old jmp mux: A-B first, its jump_dir 0); words before the strobe
    if not re.search(r'if\(ab\.fire\)\{FW_OUT\(OUT_DPAD_BASE\)=ab\.jump_base;FW_OUT\(OUT_DPAD_OFF\)=ab\.jump_off;\}'
                     r'elseif\(dp\.fire\)\{vc_rbn\(OUT_DPAD_BASE,dp\.jump_base\);FW_OUT\(OUT_DPAD_OFF\)=dp\.jump_off;\}'
                     r'(?:(?!FW_PULSE=).)*FW_PULSE=pul;', pc):
        fails.append('[seam] player.c: A-B\'s jump words do not win the shared OUT_DPAD_BASE/OFF before the strobe')
    if '(ab.fire?0u:dp.jump_dir)<<DPAD_O_JDIR' not in pc or '|(ab.fire?PULSE_AB_FIRE:0u)' not in pc:
        fails.append('[seam] player.c: the direction bit is not 0 on an A-B fire, or PULSE_AB_FIRE is not in the strobe')
    if not re.search(r'toc_pass\(&tc,ev\);(?:(?!uint32_thud=).)*ab_pass\(&ab,(?:(?!uint32_thud=).)*uint32_thud=', pc):
        fails.append('[seam] player.c: ab_pass does not run before the HUD word that carries its state')
    def fn_body(name):
        m = re.search(r'staticvoid' + name + r'\(', th)
        if not m:
            return ''
        i, depth = th.find('{', m.end()), 0
        for j in range(i, len(th)):
            depth += {'{': 1, '}': -1}.get(th[j], 0)
            if depth == 0:
                return th[i + 1:j]
        return ''
    lk = fn_body('toc_lookup').endswith('FW_OUT(OUT_TOC_START)=t->o_start=t->r_lo;FW_OUT(OUT_TOC_END)=t->o_end=t->r_hi;')
    sl = fn_body('toc_slow')
    i_trk, i_echo = sl.find('FW_OUT(OUT_TOC_TRK)=trk;'), sl.find('t->echo=t->gen;toc_put_addr(t);')
    i_look = sl.find('toc_lookup(t,lin);')
    if not lk or min(i_trk, i_echo, i_look) < 0 or not (i_look < i_trk < i_echo):
        fails.append('[seam] toc.h: OUT_TOC_START/END are not written at the end of the lookup, '
                     'before OUT_TOC_TRK, with the echo last')
    # PULSE / CAP / EVENT
    for prm, key in (('NEV', 'FW_NEV'), ('NPULSE', 'FW_NPULSE'), ('NCAP', 'FW_NCAP'),
                     ('NEVS', 'FW_NEVS'), ('NDAT', 'FW_NDAT')):
        got = conn(ip, prm)
        if key not in d or got is None or int(got) != d[key]:
            fails.append(f'[map] fw_io #(.{prm}({got})) vs io.h {key} = {d.get(key)}')
    pn = conn(ib, 'pulse_out')
    # the vectors on out_flat / pulse_out are declared exactly NOUT*32 / NPULSE wide:
    # emu.sv has no bench, so a port raised without its vector (fw/trick-port, 2026-12-25:
    # NOUT 22 on a [511:0] fw_out_flat, NPULSE 12 on a [5:0] fw_pulse) fails only in Quartus
    for port, key, mul in (('out_flat', 'FW_NOUT', 32), ('pulse_out', 'FW_NPULSE', 1)):
        net = conn(ib, port)
        m = re.search(r'\bwire\s*\[\s*(\d+)\s*:\s*0\s*\]\s*' + re.escape(net or '?') + r'\s*;', emu)
        if not m or key not in d or int(m.group(1)) + 1 != d[key] * mul:
            fails.append(f'[map] {net} declared {m.group(0) if m else "?"}, want [{d.get(key, 0) * mul - 1}:0] ({key} * {mul})')
    for name, net in PULSES.items():
        bit = d.get(name, 0).bit_length() - 1
        rhs = assigned(net) or re.sub(r'\s+', '', (re.findall(r'\bwire\s+' + re.escape(net) + r'\s*=\s*([^;]+);', emu) or [''])[0])
        if rhs != f'{pn}[{bit}]':
            fails.append(f'[map] {net} is {rhs or None}, want {pn}[{bit}] ({name})')
    cap = split_concat(conn(ib, 'cap_in') or '') or []
    want_cap = [CAPS[n] for n in sorted(CAPS, key=lambda n: -d.get(n, 0))]
    if cap != want_cap or any(d.get(n) != 1 << i for i, n in enumerate(sorted(CAPS, key=lambda n: d.get(n, 0)))):
        fails.append(f'[map] cap_in is {cap}, want {want_cap} (io.h CAP_*)')
    # ev_pulse, highest bit first: each named EV_* bit is its wire, and a run of bits
    # another port owns (RESERVED_EV) is one zero literal; every bit below NEV is one or
    # the other, and no EV_* bit is reserved or repeated
    bit_of = {d.get(n, 0).bit_length() - 1: n for n in EVENTS if d.get(n, 0)}
    want_ev, b, ev_ok = [], d.get('FW_NEV', 0) - 1, len(bit_of) == len(EVENTS)
    while b >= 0:
        if b in bit_of and b not in RESERVED_EV:
            want_ev.append(EVENTS[bit_of[b]])
            b -= 1
        elif b in RESERVED_EV and b not in bit_of:
            run = 0
            while b >= 0 and b in RESERVED_EV and b not in bit_of:
                run += 1
                b -= 1
            want_ev.append("%d'd0" % run)
        else:
            ev_ok = False
            b -= 1
    if not ev_ok or any(d.get(n, 0) != 1 << (d.get(n, 0).bit_length() - 1) for n in EVENTS) or \
            split_concat(conn(ib, 'ev_pulse') or '') != want_ev:
        fails.append(f'[map] ev_pulse is {conn(ib, "ev_pulse")}, want {{{",".join(want_ev)}}} (io.h EV_*)')
    # trick play's input wires (as trick_ctrl_inst's ports were) and its break event
    for net, want in TRK_WIRES.items():
        got = re.findall(r'\bwire\s+(?:\[[^\]]*\]\s*)?' + net + r'\s*=\s*([^;]+);', emu)
        got = re.sub(r'\s+', '', got[0]) if len(got) == 1 else None
        if got != want:
            fails.append(f'[map] {net} = {got}, want {want}')
    if not re.search(r'always\s*@\s*\(\s*posedge\s+clk_sys\s*\)\s*trick_ok_q\s*<=\s*\{\s*trick_ok_rew\s*,\s*trick_ok_ff\s*\}\s*;', emu):
        fails.append('[map] trick_ok_q is not {trick_ok_rew, trick_ok_ff} one clk_sys cycle late')
    # EV_DAT: {lin_blk, pts[32], pts[31:0]} = words 2, 1, 0, the reader position being
    # lin_pos_blk: what the firmware forms in read_lin_in (so the window and the clock see
    # one position), here from toc_store's gated bounds in the PTS's own cycle
    if split_concat(conn(ib, 'ev_dat') or '') != ['lin_pos_blk', "31'd0", 'ps_vid_pts']:
        fails.append(f'[map] ev_dat is {conn(ib, "ev_dat")}, want {{lin_pos_blk,31\'d0,ps_vid_pts}}')
    got = re.findall(r'\bwire\s+\[31:0\]\s*lin_pos_blk\s*=\s*([^;]+);', emu)
    if len(got) != 1 or re.sub(r'\s+', '', got[0]) != LIN_POS:
        fails.append(f'[map] lin_pos_blk = {got}, want {LIN_POS}')
    # read_lin_in: the firmware's form of the removed lin_pos_blk / lin_tot_blk / lin_prev_rbn
    rl = re.search(r'staticvoidread_lin_in\(lin_in_t\*in\)\{(.*?)\n?\}staticvoid', pc, re.S)
    rl = rl.group(1) if rl else ''
    for want in ('uint32_thdr=FW_IN(IN_TOC_HDR),lin=FW_IN(IN_TOC_LIN),prev=FW_IN(IN_PREV_RBN);',
                 'if(toc_bounds(&tc,hdr,&s,&e)){in->lin_blk=lin-s;in->total_blk=e-s;'
                 'in->prev_rbn=prev<=s?0u:prev-s;}else{in->lin_blk=lin;'
                 'in->total_blk=FW_IN(IN_T_LAST)+1u;in->prev_rbn=prev;}'):
        if want not in rl:
            fails.append(f'[map] player.c read_lin_in lacks {want}')
    tb = re.search(r'staticinlineuint32_ttoc_bounds\([^)]*\)\{(.*?)\}', th, re.S)
    if not tb or tb.group(1) != ('uint32_tfresh=(hdr&TOC_H_VALID)&&((hdr>>TOC_H_GEN_SH)&15u)==t->echo;'
                                 '*s=fresh?t->o_start:0u;*e=fresh?t->o_end:0u;return(hdr&TOC_H_NAV)!=0;'):
        fails.append('[map] toc.h toc_bounds is not toc_store\'s fresh ? fw_start/fw_end : 0 under TOC_H_NAV')
    # the jump operands are latched at the fire (the source mux switches back next cycle)
    for q, src_ in (('scrub_jump_dir', 'jmp_dir'), ('scrub_jump_base', 'jmp_base'), ('scrub_jump_off', 'jmp_off')):
        if not re.search(r'if\s*\(\s*jmp_fire\s*\)\s*begin(?:(?!\bend\b).)*?\b' + q + r'\s*<=\s*' + src_ + r'\s*;', emu, re.S):
            fails.append(f'[map] {q} is not latched from {src_} on jmp_fire')
    # the audio-CD disc-span window lasts until the firmware acks the jump
    if not re.search(r'else\s+if\s*\(\s*fw_jump_ack\s*\)\s*cdda_skip_hold\s*<=\s*1\'b0', emu) or \
            not re.search(r'else\s+if\s*\(\s*cdda_jump_fire\s*\)\s*cdda_skip_hold\s*<=\s*1\'b1', emu) or \
            '!cdda_skip_hold' not in re.sub(r'\s+', '', (re.findall(r'\bwire\s+cdda_trk_span\s*=\s*([^;]+);', emu) or [''])[0]):
        fails.append('[map] cdda_skip_hold is not set by cdda_jump_fire, cleared by fw_jump_ack and gating cdda_trk_span')
    if re.sub(r'\s+', '', (re.findall(r'\bassign\s+hold_freeze\s*=\s*([^;]+);', emu) or [''])[0]) != 'scrub_want_fwd|scrub_want_bwd':
        fails.append('[map] hold_freeze is not scrub_want_fwd | scrub_want_bwd')
    # the D-pad: its events, as dpad_seek_inst's ports were; its jump into the jmp mux
    for net, want in DPAD_EV.items():
        got = re.findall(r'\bwire\s+' + net + r'\s*=\s*([^;]+);', emu)
        got = re.sub(r'\s+', '', got[0]) if len(got) == 1 else None
        if got != want:
            fails.append(f'[map] {net} = {got}, want {want}')
    jf = re.split(r'\|', re.sub(r'\s+', '', (re.findall(r'\bwire\s+jmp_fire\s*=\s*([^;]+);', emu) or [''])[0]))
    if 'dpad_jump_fire' not in jf:
        fails.append('[map] dpad_jump_fire does not reach jmp_fire')
    # A-B repeat (dvd/fw/ab.h): its events as ab_repeat_inst's ports were; its fire into
    # jmp_fire, its operands the D-pad's words (the firmware writes A-B's into them), so
    # the operand mux is the CD's skip or those words and nothing else
    for net, want in AB_EV.items():
        got = re.findall(r'\bwire\s+' + re.escape(net) + r'\s*=\s*([^;]+);', emu)
        got = re.sub(r'\s+', '', got[0]) if len(got) == 1 else None
        if got != want:
            fails.append(f'[map] {net} = {got}, want {want}')
    if 'ab_jump_fire' not in jf:
        fails.append('[map] ab_jump_fire does not reach jmp_fire')
    for q, want in (('jmp_dir', "cdda_jump_fire?1'b1:dpad_jump_dir"), ('jmp_base', 'cdda_jump_fire?cdda_jump_base:dpad_jump_base'),
                    ('jmp_off', "cdda_jump_fire?32'd0:dpad_jump_off")):
        got = re.findall(r'\bwire\s+(?:\[[^\]]*\]\s*)?' + q + r'\s*=\s*([^;]+);', emu)
        got = re.sub(r'\s+', '', got[0]) if len(got) == 1 else None
        if got != want:
            fails.append(f'[map] {q} = {got}, want {want} (A-B rides the D-pad words)')
    # dsi_busy: set by a packet's first byte, cleared by its commit or a flush (nav_dsi's reset)
    busy = re.sub(r'\s+', '', ' '.join(re.findall(r'(?s)always\s*@\([^)]*\)\s*if\s*\(\s*!reset_n\s*\)\s*dsi_busy[^;]*;.*?dsi_busy\s*<=\s*1\'b1\s*;', emu)))
    if "elseif(load_flush||dsi_commit)dsi_busy<=1'b0;elseif(ps_dsi_valid&&ps_dsi_frame_start)dsi_busy<=1'b1;" not in busy:
        fails.append('[map] dsi_busy is not set by ps_dsi_valid && ps_dsi_frame_start and cleared by load_flush || dsi_commit')
    # nav_dsi's one table read port: the firmware's address, and the firmware its only reader
    nd = instances(emu, 'nav_dsi')
    if len(nd) != 1 or conn(nd[0][1], 'tbl_raddr') != 'dsi_tbl_raddr' or conn(nd[0][1], 'tbl_rdata') != 'dsi_tbl_rdata':
        fails.append('[map] nav_dsi .tbl_raddr/.tbl_rdata are not dsi_tbl_raddr/dsi_tbl_rdata')
    if len(re.findall(r'\bdsi_tbl_rdata\b', emu)) != 3:      # declared, nav_dsi, in_flat
        fails.append('[map] dsi_tbl_rdata has a reader besides the firmware (or is not in in_flat)')
    # seek_map: the reader's two map streams in, the firmware's window, the counts into
    # IN_CHAP (above), the lost-write flag to telemetry ([err]); on reset_n, not a flush
    # (the maps outlive the seeks they describe, as seek_time's did)
    sm = instances(emu, 'seek_map')
    want_sm = {'clk': 'clk_sys', 'rst_n': 'reset_n', 'pm_we': 'vm_pm_we', 'pm_waddr': 'vm_pm_waddr',
               'pm_wdata': 'vm_pm_wdata', 'cellf_we': 'cellf_we_w', 'cellf_idx': 'cellf_idx_w',
               'cellf_secs': 'cellf_secs_w', 'raddr': 'smap_raddr', 'rdata': 'smap_rdata',
               'pm_n': 'smap_pm_n', 'cell_n': 'smap_cell_n', 'ovr': 'smap_ovr'}
    if len(sm) != 1:
        fails.append(f'[map] {len(sm)} seek_map instances, want 1')
    else:
        for p_, w_ in want_sm.items():
            if conn(sm[0][1], p_) != w_:
                fails.append(f'[map] seek_map .{p_}({conn(sm[0][1], p_)}), want {w_}')
    if len(re.findall(r'\bsmap_rdata\b', emu)) != 3:         # declared, seek_map, in_flat
        fails.append('[map] smap_rdata has a reader besides the firmware (or is not in in_flat)')
    if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/seek_map\.sv\s*$', qsf):
        fails.append('[map] DVD.qsf does not compile dvd/seek_map.sv')
    # [image]
    mif = re.search(r'ram_init_file\s*=\s*"([^"]+)"', sysv)
    if not mif or not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+MIF_FILE\s+' + re.escape(mif.group(1)) + r'\s*$', qsf):
        fails.append(f'[image] the TCM ram_init_file ({mif and mif.group(1)}) is not a MIF_FILE in DVD.qsf')
    hexp = re.fullmatch(r'"dvd/fw/(\w+)\.hex"', conn(cp, 'FW_HEX') or '')
    img = re.search(r'(?m)^TCM_IMAGE\s*\?=\s*(\w+)\s*$', mk)
    if not hexp or not img or hexp.group(1) != img.group(1):
        fails.append(f'[image] emu.sv simulates FW_HEX {conn(cp, "FW_HEX")} but the Makefile images '
                     f'TCM_IMAGE {img and img.group(1)} into the .mif')
    for f in ('dvd/cpu/VexRiscv_Lite.v', 'dvd/fw_cpu_sys.sv', 'dvd/fw_io.sv'):
        if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+(SYSTEM)?VERILOG_FILE\s+' + re.escape(f) + r'\s*$', qsf):
            fails.append(f'[image] DVD.qsf does not compile {f}')
    # [err]
    err = conn(ib, 'io_err')
    tel = instances(emu, 'dvd_telem')
    flags = split_concat(conn(tel[0][1], 'dts_flags') or '') if len(tel) == 1 else None
    ff = re.search(r'\bassign\s+fw_fault\s*=\s*([^;]*);', emu)
    if err and flags is not None and err not in flags and 'fw_fault' in flags and ff \
            and err in [x.strip() for x in ff.group(1).split('|')]:
        err = 'fw_fault'          # fw_io_err reaches bit 5 as a term of fw_fault
    if not err or err in ("1'b0", "1'b1") or flags is None:
        fails.append(f'[err] fw_io .io_err({err}) or dvd_telem .dts_flags not found')
    else:
        bits, pos = [], 0     # walk the concat LSB first, by each element's width
        width = {'ovs_bad': 1, 'smap_ovr': 1, 'toc_err': 1, 'vs_flags_sys': 2, 'eng_last_err_w': 5, 'drc_capped_w': 1,
                 'dts_dynf_w': 1, 'dts_active_w': 1, 'cb_tables_ok': 1, '~cb_busy': 1}
        ok = True
        for e in reversed(flags):
            m = re.fullmatch(r"(\d+)'[db]\d+", e)
            w = int(m.group(1)) if m else (1 if e == err else width.get(e))
            if w is None:
                ok = False
                break
            bits.append((pos, e))
            pos += w
        if not ok or (5, err) not in bits:
            fails.append(f'[err] {err} is not dts_flags bit 5 ({flags})')
        if not ok or (6, 'smap_ovr') not in bits:
            fails.append(f'[err] smap_ovr is not dts_flags bit 6 ({flags})')
        if not ok or (7, 'toc_err') not in bits:
            fails.append(f'[err] toc_err is not dts_flags bit 7 ({flags})')
    # [retired]
    for m in ('secs_bcd', 'scrub_ctrl', 'lin_rate', 'dpad_seek', 'seek_time', 'trick_ctrl', 'cdda_toc', 'ab_repeat',
              'seek_bar', 'transport_hud', 'idle_logo', 'pgc_palette'):
        if instances(emu, m):
            fails.append(f'[retired] {m} is still instantiated: two drivers on what the firmware drives')
    return fails


RED = [  # (name, file key, regex, replacement, arm that must fail)
    ('in_swap',  'emu',  r'bar_tgt_rbn_w,( +)//  2', r'bar_base_rbn_w,\1//  2', '[map]'),
    ('ov_nr',    'emu',  r"24'd0, hud_nr_ch,", "24'd0, vm_nr_pgm,", '[map]'),
    ('pos_expr', 'emu',  r'wire \[31:0\] lin_pos_blk  = toc_nav_on \? \(lin_blk_w - cdda_cur_start_w\)', 'wire [31:0] lin_pos_blk  = toc_nav_on ? (lin_blk_w - toc_fw_start)', '[map]'),
    ('rl_tot',   'pc',   r'in->total_blk = FW_IN\(IN_T_LAST\) \+ 1u;', 'in->total_blk = FW_IN(IN_T_LAST);', '[map]'),
    ('rl_floor', 'pc',   r'in->prev_rbn  = prev <= s \? 0u : prev - s;', 'in->prev_rbn  = prev - s;', '[map]'),
    ('tb_fresh', 'toch', r'\(\(hdr >> TOC_H_GEN_SH\) & 15u\) == t->echo;', '1;', '[map]'),
    ('tc_nav',   'emu',  r"toc_txt_v, toc_nav_w, chap_mag,", "toc_txt_v, cdda_toc_valid_w, chap_mag,", '[map]'),
    ('flag_swap', 'emu', r"scrub_tm_title, menu_nav, scrub_in_title", "menu_nav, scrub_tm_title, scrub_in_title", '[map]'),
    ('ioh_flag', 'ioh',  r'#define SCR_F_TM_TITLE 0x04u', '#define SCR_F_TM_TITLE 0x02u', '[map]'),
    ('ctl_swap', 'emu',  r'cdda_mode_w,( +)// 12 IN_LIN_CTL\n( +)raw_mode_w,', r'raw_mode_w,\1// 12 IN_LIN_CTL\n\2cdda_mode_w,', '[map]'),
    ('ioh_ctl',  'ioh',  r'#define LIN_C_PREV_REQ \(1u << 21\)', '#define LIN_C_PREV_REQ (1u << 22)', '[map]'),
    ('lin_field', 'emu', r'assign lin_blk10_ok_w   = fw_out_flat\[280\]', 'assign lin_blk10_ok_w = fw_out_flat[281]', '[map]'),
    ('ev_swap',  'emu',  r'jmp_fire, sec_tick, load_flush,', 'jmp_fire, load_flush, sec_tick,', '[map]'),
    ('ev_dat',   'emu',  r'\.ev_dat   \(\{lin_pos_blk,', '.ev_dat   ({lin_blk_w,', '[map]'),
    ('nevs',     'emu',  r'\.NEVS\(4\)', '.NEVS(3)', '[map]'),
    ('out_swap', 'emu',  r'assign bar_base_rbn_w   = fw_out_flat\[191:160\]', 'assign bar_base_rbn_w = fw_out_flat[159:128]', '[map]'),
    ('ioh_swap', 'ioh',  r'#define OUT_BAR_BASE 5', '#define OUT_BAR_BASE 1', '[map]'),
    ('field',    'emu',  r'assign bar_active_w     = fw_out_flat\[242\]', 'assign bar_active_w = fw_out_flat[243]', '[map]'),
    ('pulse',    'emu',  r'assign scrub_tm_req     = fw_pulse\[1\]', 'assign scrub_tm_req = fw_pulse[0]', '[map]'),
    ('cap',      'emu',  r'\{scrub_want_bwd, scrub_want_fwd\}', '{scrub_want_fwd, scrub_want_bwd}', '[map]'),
    ('latch',    'emu',  r'scrub_jump_base <= jmp_base;', 'scrub_jump_base <= dpad_jump_base;', '[map]'),
    ('cd_window', 'emu', r"else if \(fw_jump_ack\)    cdda_skip_hold <= 1'b0;", "else                     cdda_skip_hold <= 1'b0;", '[map]'),
    ('nout',     'emu',  r'\.NOUT\(28\)', '.NOUT(27)', '[map]'),
    ('dp_ev',    'emu',  r'wire dpad_up_ev  = dpad_seek_en & up_edge;', 'wire dpad_up_ev  = up_edge;', '[map]'),
    ('dp_tap',   'emu',  r'\| kbd_ff_jump  \| pad_ff_jump;', '| kbd_ff_jump;', '[map]'),
    ('dp_cancel', 'emu', r'wire dpad_cancel_ev = jump_ack \| chap_pulse;', 'wire dpad_cancel_ev = chap_pulse;', '[map]'),
    ('dp_evswap', 'emu', r'toc_skip_ev, dpad_dn_ev, dpad_up_ev,', 'toc_skip_ev, dpad_up_ev, dpad_dn_ev,', '[map]'),
    ('dp_busy',  'emu',  r'else if \(ps_dsi_valid && ps_dsi_frame_start\) dsi_busy', 'else if (ps_dsi_valid) dsi_busy', '[map]'),
    ('dp_busy2', 'emu',  r'else if \(load_flush \|\| dsi_commit\) dsi_busy', 'else if (dsi_commit) dsi_busy', '[map]'),
    ('dp_flag',  'emu',  r'dsi_busy, scrub_jump_dir, lin', "1'b0, scrub_jump_dir, lin", '[map]'),
    ('dp_field', 'emu',  r'assign dpad_pend_dir    = fw_out_flat\[321\]', 'assign dpad_pend_dir = fw_out_flat[320]', '[map]'),
    ('dp_addr',  'emu',  r'assign dsi_tbl_raddr    = fw_out_flat\[421:416\]', 'assign dsi_tbl_raddr = fw_out_flat[389:384]', '[map]'),
    ('dp_pulse', 'emu',  r'assign dpad_jump_fire   = fw_pulse\[3\]', 'assign dpad_jump_fire = fw_pulse[4]', '[map]'),
    ('dp_jmp',   'emu',  r'wire        jmp_fire = cdda_jump_fire \| ab_jump_fire \| dpad_jump_fire;', 'wire        jmp_fire = cdda_jump_fire | ab_jump_fire;', '[map]'),
    ('dp_reader', 'emu', r'wire \[31:0\] lin_pos_blk  =', 'wire [31:0] dsi_dbg = dsi_tbl_rdata;\nwire [31:0] lin_pos_blk  =', '[map]'),
    ('bus',      'emu',  r'\.io_we    \(fw_io_we\),\n    \.io_stb   \(fw_io_stb\),\n    \.io_ack   \(fw_io_ack\),\n    \.io_rdata \(fw_io_rdata\),\n    \.irq', '.io_we (fw_io_stb),\n    .io_stb (fw_io_stb),\n    .io_ack (fw_io_ack),\n    .io_rdata (fw_io_rdata),\n    .irq', '[cpu]'),
    ('reset',    'emu',  r'\.rst      \(fw_rst\)', '.rst      (~reset_n)', '[cpu]'),
    ('err_bit',  'emu',  r"toc_err, smap_ovr, fw_fault, drc_capped_w", "toc_err, fw_fault, smap_ovr, drc_capped_w", '[err]'),
    ('ovr_bit',  'emu',  r"toc_err, smap_ovr, fw_fault,", "smap_ovr, toc_err, fw_fault,", '[err]'),
    ('err_term', 'emu',  r"assign      fw_fault = fw_io_err \| ", "assign      fw_fault = ", '[err]'),
    ('sys_slot', 'emu',  r"31'd0, xm_xok\}\)", "31'd0, xm_cpu_hold})", '[map]'),
    ('cpu_hold', 'emu',  r"\.reset    \(fw_rst \| xm_cpu_hold\)", ".reset    (fw_rst)", '[cpu]'),
    ('image',    'make', r'TCM_IMAGE \?= player', 'TCM_IMAGE ?= selftest', '[image]'),
    ('qsf',      'qsf',  r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/fw_io\.sv\n', '', '[image]'),
    ('retired',  'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'scrub_ctrl x (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('retired2', 'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'lin_rate y (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('sk_chap',  'emu',  r'chap_disp_act & ~toc_nav_on, hud_cur_ch,', 'chap_disp_act, hud_cur_ch,', '[map]'),
    ('sk_cnt',   'emu',  r'smap_cell_n, smap_pm_n, 7\'d0,', "smap_pm_n, smap_cell_n, 7'd0,", '[map]'),
    ('sk_live',  'emu',  r'cell_ready \? whole_eltm_w : dsi_c_eltm,', 'whole_eltm_w,', '[map]'),
    ('sk_prev',  'emu',  r'assign seek_prev_ok_w   = fw_out_flat\[465\]', 'assign seek_prev_ok_w = fw_out_flat[464]', '[map]'),
    ('sk_addr',  'emu',  r'assign smap_raddr       = fw_out_flat\[487:480\]', 'assign smap_raddr = fw_out_flat[455:448]', '[map]'),
    ('sk_ioh',   'ioh',  r'#define SEEK_O_OK    17', '#define SEEK_O_OK    18', '[map]'),
    ('sk_strm',  'emu',  r'\.cellf_idx  \(cellf_idx_w\)', '.cellf_idx  (cellf_idx_w + 8\'d1)', '[map]'),
    ('sk_rst',   'emu',  r'\.rst_n      \(reset_n\),\n    \.pm_we', '.rst_n      (pipe_rst_n),\n    .pm_we', '[map]'),
    ('sk_reader', 'emu', r'wire \[31:0\] lin_pos_blk  =', 'wire [23:0] sm_dbg = smap_rdata;\nwire [31:0] lin_pos_blk  =', '[map]'),
    ('sk_qsf',   'qsf',  r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/seek_map\.sv\n', '', '[map]'),
    ('retired4', 'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'seek_time w (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('retired3', 'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'dpad_seek z (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    # the status line and popups (dvd/fw/hud.h)
    ('hu_lv',    'emu',  r'css_scrambled,', "1'b0,", '[ov]'),
    ('hu_lvord', 'emu',  r'\{aud_unsupported, img_unplayable,', '{img_unplayable, aud_unsupported,', '[ov]'),
    ('hu_chap',  'emu',  r'\(cell_ready \|\| toc_nav_on\) && !menu_active;', 'cell_ready && !menu_active;', '[ov]'),
    ('hu_subn',  'emu',  r"wire \[5:0\] hud_sub_cnt = sp_tbl_ok \?", "wire [5:0] hud_sub_cnt = 1'b0 ?", '[ov]'),
    ('hu_num',   'emu',  r'hud_dbg \? cur_vts : burst_nr', 'burst_nr', '[map]'),
    ('hu_hold',  'emu',  r"2'd0, dpad_hold, lin_mode_w,", "2'd0, dpad_pend, lin_mode_w,", '[map]'),
    ('hu_seed',  'emu',  r'cdda_mode_w, !step_paused, hud_dbg,', 'cdda_mode_w, step_paused, hud_dbg,', '[map]'),
    ('hu_ev',    'emu',  r'sub_edge, audio_edge, vm_link_fail,', 'audio_edge, sub_edge, vm_link_fail,', '[map]'),
    ('hu_step',  'emu',  r'assign hud_aud_step_w   = fw_pulse\[14\]', 'assign hud_aud_step_w = fw_pulse[15]', '[map]'),
    ('hu_ioh',   'ioh',  r'#define HLV_TR       \(1u << 10\)', '#define HLV_TR       (1u << 11)', '[ov]'),
    ('hu_seedb', 'ioh',  r'#define OVG_SEED     \(1u << 30\)', '#define OVG_SEED     (1u << 29)', '[ov]'),
    ('hu_on',    'emu',  r'\.hud_on     \(hud_on_w\)', '.hud_on     ()', '[ov]'),
    ('hu_retired', 'emu', r'// LINEAR-MODE RATE \+ CLOCK', 'transport_hud v (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    # trick play (dvd/fw/trick.h)
    ('tk_cur',   'emu',  r'dsi_nv_pck_lbn,( +)// 28 IN_TRK_CUR', r'scrub_cur_rbn,\1// 28 IN_TRK_CUR', '[map]'),
    ('tk_nav',   'emu',  r'trick_nav_w,( +)// 27 IN_TRK_NAV', r'dsi_nv_pck_lbn,\1// 27 IN_TRK_NAV', '[map]'),
    ('tk_flag',  'emu',  r"trick_edge_w, trick_allowed,", "trick_allowed, trick_edge_w,", '[map]'),
    ('tk_ioh',   'ioh',  r'#define TRK_F_EDGE   0x8u', '#define TRK_F_EDGE   0x10u', '[map]'),
    ('ov_notick', 'emu', r'cdda_mode_w \| toc_nav_on, trick_active,', 'cdda_mode_w, trick_active,', '[map]'),
    ('tk_nin',   'emu',  r'\.NIN\(39\)', '.NIN(38)', '[map]'),
    ('tk_field', 'emu',  r'assign trick_rev        = fw_out_flat\[642\]', 'assign trick_rev = fw_out_flat[643]', '[map]'),
    ('tk_rel',   'ioh',  r'#define TRK_O_REL    3', '#define TRK_O_REL    4', '[map]'),
    ('tk_rbn',   'emu',  r'assign trick_seek_rbn   = fw_out_flat\[703:672\]', 'assign trick_seek_rbn = fw_out_flat[671:640]', '[map]'),
    ('tk_pulse', 'emu',  r'wire   trick_exit_p     = fw_pulse\[9\]', 'wire   trick_exit_p = fw_pulse[8]', '[map]'),
    ('tk_go',    'emu',  r'assign trick_go         = fw_pulse\[10\]', 'assign trick_go = fw_pulse[11]', '[map]'),
    ('tk_npul',  'emu',  r'\.NPULSE\(16\)', '.NPULSE(14)', '[map]'),
    ('sf_dry',   'emu',  r"24'd0, vbuf_empty, aud_drained_w,", "24'd0, aud_drained_w, vbuf_empty,", '[map]'),
    ('vcd_mraw', 'emu',  r'fw_out_flat\[706\] & raw_mode_w', 'fw_out_flat[706]', '[map]'),
    ('vcd_mbox', 'emu',  r'menus_on, vcd_seq, vcd_key', 'menus_on, vcd_key, vcd_seq', '[map]'),
    ('vcd_sid',  'emu',  r'= fw_out_flat\[705:704\];', '= fw_out_flat[706:705];', '[map]'),
    ('outw',     'emu',  r'wire \[895:0\] fw_out_flat;', 'wire [511:0] fw_out_flat;', '[map]'),
    ('pulw',     'emu',  r'wire \[15:0\] fw_pulse;', 'wire [13:0] fw_pulse;', '[map]'),
    ('tk_ev',    'emu',  r'hud_user_evt, trick_brk_ev, ab_cxl_ev, ab_edge, toc_skip_ev,', "hud_user_evt, ab_cxl_ev, ab_edge, trick_brk_ev, toc_skip_ev,", '[map]'),
    ('tk_evres', 'emu',  r'hud_user_evt, trick_brk_ev, ab_cxl_ev, ab_edge, toc_skip_ev,', "hud_user_evt, trick_brk_ev, 1'd0, ab_edge, toc_skip_ev,", '[map]'),
    ('ov_evswap', 'emu', r'pgc_loaded, hud_user_evt,', 'hud_user_evt, pgc_loaded,', '[map]'),
    ('ov_addr',  'emu',  r'fw_rw_addr\[9:2\]', 'fw_rw_addr[8:2]', '[ov]'),
    ('ov_addrl', 'emu',  r'fw_rw_addr\[8:2\]', 'fw_rw_addr[9:3]', '[logo]'),
    ('ov_box',   'emu',  r'logo_tt, ov_ah\[10:0\],', 'logo_tt, act_h_eff[10:0],', '[map]'),
    ('ov_short', 'emu',  r'\.short_h    \(act_h_eff <= 12.d288 \? ov_ah : 12.d0\)', ".short_h    (12'd0)", '[ov]'),
    ('ov_we',    'emu',  r'\.we         \(fw_ov_we\)', '.we         (fw_rw_we)', '[ov]'),
    ('tk_nev',   'emu',  r'\.NEV\(32\)', '.NEV(31)', '[map]'),
    ('pal_idx',  'emu',  r'\.pal_idx    \(sp_sel_col\)', '.pal_idx    (sp_spu_col)', '[ov]'),
    ('pal_ioh',  'ioh',  r'#define OV_PAL       0x70u', '#define OV_PAL       0x60u', '[ov]'),
    ('lg_retired', 'emu', r'// LINEAR-MODE RATE \+ CLOCK', 'pgc_palette v (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('lg_vis',   'emu',  r'\.vis            \(logo_base\)', '.vis            (1\'b1)', '[logo]'),
    ('lg_box',   'emu',  r'(logo_draw_inst \([\s\S]*?)\.h_pos          \(ov_hx\)', r'\1.h_pos          (ov_h_gen)', '[logo]'),
    ('lg_unpl',  'emu',  r'!img_unplayable && !\(ioctl', '!(ioctl', '[logo]'),
    ('lg_index', 'emu',  r"!\(ioctl_download && ioctl_index == 16'd0\)", '!ioctl_download', '[logo]'),
    ('lg_tick',  'emu',  r'else if \(av_refresh_tick && logo_base\) logo_tt', 'else if (av_refresh_tick) logo_tt', '[logo]'),
    ('lg_ioh',   'ioh',  r'1u << 19 \| 1u << 28', '1u << 19 | 1u << 27', '[logo]'),
    ('lg_qsf',   'qsf',  r'(?m)^.*dvd/logo_draw\.sv$', '', '[ov]'),
    ('lg_nudge', 'emu',  r'\{angle_edge && !media_seen,', '{angle_edge,', '[map]'),
    ('lg_hdr',   'emu',  r' logo_hdr_col,( +)// 35 IN_LOGO_COL\n( +)logo_hdr,', r' logo_hdr,\1// 35 IN_LOGO_COL\n\2logo_hdr_col,', '[map]'),
    ('tk_held',  'emu',  r'wire        trick_held_ff  = pad_ff_held  \| kbd_ff_held;', 'wire        trick_held_ff  = pad_ff_held;', '[map]'),
    ('tk_raw',   'emu',  r'wire        trick_held_rew = pad_rew_held \| kbd_rew_held;', 'wire        trick_held_rew = joy_rew | kbd_rew_held;', '[map]'),
    ('tk_brk',   'emu',  r'wire        trick_brk_ev = trick_active & ', 'wire        trick_brk_ev = ', '[map]'),
    ('tk_ok',    'emu',  r'wire        trick_ok_ff  = trick_allowed & ', 'wire        trick_ok_ff  = ', '[map]'),
    ('tk_okq',   'emu',  r'trick_ok_q <= \{trick_ok_rew, trick_ok_ff\};', 'trick_ok_q <= {trick_ok_ff, trick_ok_rew};', '[map]'),
    ('retired5', 'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'trick_ctrl v (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    # the track table (dvd/fw/toc.h, dvd/toc_store.sv)
    ('tc_hdr',   'emu',  r'toc_nav_w, chap_mag, chap_dir, toc_gen_w,', "toc_nav_w, chap_dir, chap_mag, toc_gen_w,", '[map]'),
    ('tc_ioh',   'ioh',  r'#define TOC_H_MAG_SH 17', '#define TOC_H_MAG_SH 18', '[map]'),
    ('tc_txt',   'emu',  r'toc_txt_gen, toc_txt_v, toc_nav_w', 'toc_txt_v, toc_txt_gen, toc_nav_w', '[map]'),
    ('tc_txtv',  'emu',  r'\.txt_valid      \(toc_txt_v\)', '.txt_valid      ()', '[map]'),
    ('tc_lin',   'emu',  r'lin_blk_w,( +)// 24 IN_TOC_LIN', r'lin_pos_blk,\1// 24 IN_TOC_LIN', '[map]'),
    ('tc_hi',    'emu',  r"15'd0, toc_rdata_w\[48:32\],", "15'd0, toc_rdata_w[47:31],", '[map]'),
    ('tc_ev',    'emu',  r'wire        toc_skip_ev = chap_pulse & toc_nav_on;', 'wire        toc_skip_ev = chap_pulse;', '[map]'),
    ('tc_evpos', 'emu',  r"ab_edge, toc_skip_ev, dpad_dn_ev,", "ab_edge, dpad_dn_ev, toc_skip_ev,", '[map]'),
    ('tc_out',   'emu',  r'assign toc_fw_end       = fw_out_flat\[575:544\]', 'assign toc_fw_end = fw_out_flat[543:512]', '[map]'),
    ('tc_addr',  'emu',  r'assign toc_raddr        = fw_out_flat\[617:608\]', 'assign toc_raddr = fw_out_flat[618:609]', '[map]'),
    ('tc_echo',  'ioh',  r'#define TOC_O_ECHO   12', '#define TOC_O_ECHO   11', '[map]'),
    ('tc_pulse', 'emu',  r'assign toc_fw_fire_end  = fw_pulse\[7\]', 'assign toc_fw_fire_end = fw_pulse[6]', '[map]'),
    ('tc_port',  'emu',  r'\.fw_echo        \(toc_echo\)', '.fw_echo        (toc_gen_w)', '[map]'),
    ('tc_mount', 'emu',  r"\.mount          \(start_streaming\),   // a table belongs to ONE disc\n    \.toc_valid", ".mount          (1'b0),\n    .toc_valid", '[map]'),
    ('tc_reader', 'emu', r'wire \[31:0\] lin_pos_blk  =', 'wire [48:0] toc_dbg = toc_rdata_w;\nwire [31:0] lin_pos_blk  =', '[map]'),
    ('tc_qsf',   'qsf',  r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/toc_store\.sv\n', '', '[map]'),
    ('tc_slice', 'toc',  r'assign cur_track  = fresh \? \{1\'b0, fw_trk\[22:16\]\}', "assign cur_track  = fresh ? {1'b0, fw_trk[23:17]}", '[map]'),
    ('tc_trkbit', 'ioh', r'#define TOC_O_NTR    23', '#define TOC_O_NTR    24', '[map]'),
    ('tc_errbit', 'emu', r"eng_last_err_w, toc_err, smap_ovr,", "eng_last_err_w, 1'b0, smap_ovr,", '[err]'),
    ('tc_retired', 'emu', r'// LINEAR-MODE RATE \+ CLOCK', 'cdda_toc v (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('tc_strobe', 'pc',  r' \| tc\.pulse;', ';\n        if (tc.pulse) { FW_PULSE = tc.pulse; tc.pulse = 0; }', '[seam]'),
    ('tc_order', 'pc',   r'        toc_pass\(&tc, ev\);[^\n]*\n', '', '[seam]'),
    ('tc_trkord', 'toch', r'    if \(t->state == TOC_READY && t->echo != t->gen\) \{ t->echo = t->gen; toc_put_addr\(t\); \}\n    if \(t->recent\)',
     '    if (t->recent)', '[seam]'),
    ('tc_startord', 'toch', r'    FW_OUT\(OUT_TOC_START\) = t->o_start = t->r_lo;   /\* before TRK: emu\'s toc_rec_chg \*/\n    FW_OUT\(OUT_TOC_END\)   = t->o_end   = t->r_hi;\n',
     '', '[seam]'),
    # A-B repeat (dvd/fw/ab.h)
    ('ab_evswap', 'emu', r'trick_brk_ev, ab_cxl_ev, ab_edge,', 'trick_brk_ev, ab_edge, ab_cxl_ev,', '[map]'),
    ('ab_cxl',   'emu',  r'wire        ab_cxl_ev = chap_pulse \| stop_restart;', 'wire        ab_cxl_ev = chap_pulse;', '[map]'),
    ('ab_pulse', 'emu',  r'assign ab_jump_fire     = fw_pulse\[12\]', 'assign ab_jump_fire     = fw_pulse[13]', '[map]'),
    ('ab_jmp',   'emu',  r'wire        jmp_fire = cdda_jump_fire \| ab_jump_fire \| dpad_jump_fire;', 'wire        jmp_fire = cdda_jump_fire | dpad_jump_fire;', '[map]'),
    ('ab_retired', 'emu', r'// LINEAR-MODE RATE \+ CLOCK', 'ab_repeat v (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
    ('ab_prio',  'pc',   r'if \(ab\.fire\) \{ FW_OUT\(OUT_DPAD_BASE\) = ab\.jump_base; FW_OUT\(OUT_DPAD_OFF\) = ab\.jump_off; \}\n            else if \(dp\.fire\) \{ vc_rbn\(OUT_DPAD_BASE, dp\.jump_base\); FW_OUT\(OUT_DPAD_OFF\) = dp\.jump_off; \}',
     'if (dp.fire) { vc_rbn(OUT_DPAD_BASE, dp.jump_base); FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }\n            else if (ab.fire) { FW_OUT(OUT_DPAD_BASE) = ab.jump_base; FW_OUT(OUT_DPAD_OFF) = ab.jump_off; }', '[seam]'),
    ('ab_jdir',  'pc',   r'\(ab\.fire \? 0u : dp\.jump_dir\)', 'dp.jump_dir', '[seam]'),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--emu', default=os.path.join(ROOT, 'dvd', 'emu.sv'))
    ap.add_argument('--io-h', dest='ioh', default=os.path.join(ROOT, 'dvd', 'fw', 'io.h'))
    ap.add_argument('--qsf', default=os.path.join(ROOT, 'DVD.qsf'))
    ap.add_argument('--sys', default=os.path.join(ROOT, 'dvd', 'fw_cpu_sys.sv'))
    ap.add_argument('--make', default=os.path.join(ROOT, 'dvd', 'fw', 'Makefile'))
    ap.add_argument('--toc', default=os.path.join(ROOT, 'dvd', 'toc_store.sv'))
    ap.add_argument('--player', default=os.path.join(ROOT, 'dvd', 'fw', 'player.c'))
    ap.add_argument('--toc-h', dest='toch', default=os.path.join(ROOT, 'dvd', 'fw', 'toc.h'))
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    paths = {'emu': a.emu, 'ioh': a.ioh, 'qsf': a.qsf, 'sys': a.sys, 'make': a.make,
             'toc': a.toc, 'pc': a.player, 'toch': a.toch}
    if not a.red:
        fails = check(*paths.values())
        for f in fails:
            print('  ' + f)
        print('RESULT: PASS' if not fails else f'RESULT: FAIL ({len(fails)})')
        return 1 if fails else 0
    bad = 0
    if check(*paths.values()):
        print('  red: the unmutated tree fails; fix that first')
        return 1
    with tempfile.TemporaryDirectory() as td:
        for name, key, rx, rep, arm in RED:
            src = open(paths[key]).read()
            new, n = re.subn(rx, lambda _m: _m.expand(rep) if '\\1' in rep else rep, src, count=1)
            if n != 1:
                print(f'  red {name}: mutation matched nothing')
                bad = 1
                continue
            mp = dict(paths)
            mp[key] = os.path.join(td, name + os.path.basename(paths[key]))
            open(mp[key], 'w').write(new)
            fails = check(*mp.values())
            arms = sorted({f.split(']')[0] + ']' for f in fails})
            if arms == [arm]:
                print(f'  red {name}: fails {arm} as expected')
            else:
                print(f'  red {name}: fails {arms}, expected [{arm}]')
                bad = 1
    print('RESULT: PASS (red)' if not bad else 'RESULT: FAIL (red)')
    return bad


if __name__ == '__main__':
    sys.exit(main())
