#!/usr/bin/env python3
"""Gate for trick play's seams in dvd/emu.sv (docs/trick_play.md "Wiring").

Each module has its own bench (run_trick_ctrl, run_trick_reader, run_trick_demux,
run_trick_es_filter, run_disp_sched [15]), and each is handed its inputs. What no
module bench can see is whether emu.sv connects them: a reader port left on the
tie-off, the filter bypassed, the cadence fed from the wrong clock domain. emu.sv has
no bench, so this reads the connections out of it.

Checked:
  * the controller is player firmware (dvd/fw/trick.h, docs/firmware_model.md 4b "Seventh
    module"; dvd/trick_ctrl.sv is its bench oracle and is no longer instantiated). Its
    inputs reach fw_io's in_flat: the pad|keyboard holds, `allowed`, the reader's edge and
    nav, and the playhead dsi_nv_pck_lbn (the HUD's NAV pack); which slot each lands in is
    tools/check_fw_io_wiring.py's job. Its levels are flops its strobes drive:
    trick_active = (act_q | enter) & ~exit, trick_tail = exit | (tail_q & ~enter), the tail
    ended by seek_ack or the firmware's TAIL_MAX strobe; trick_seek_pulse = enter | exit;
    trick_owns = active | need_rel; `allowed` is a DVD title with no menu, in-title menu,
    armed buttons, still or stop; trick_claim = allowed | owns;
  * scrub_ctrl sees FF/REW only through ~trick_claim;
  * the seek: trick_seek_pulse/rbn reach the reader through seek_any (mode_realign's
    arbitration) and NOT through seek_tm_req (a sector seek, not a time seek);
  * the reader's trick ports are the controller's nets (not the tie-offs);
  * ps_demux: .aud_drop(trick_active); sp_enable and pci_enable gated by ~trick_active;
  * the ES filter sits between ps_demux and es_stuff, enabled by trick_active and
    reset by pipe_rst_n (the entry seek restarts its hunt);
  * mpeg2video .trick_cad is trick_active crossed into clk_dec by two flops;
  * DVD.qsf names dvd/trick_es_filter.sv, kbd_hold, pad_hold and fw_io (a file it does
    not name is invisible to Quartus), and no longer compiles dvd/trick_ctrl.sv;
  * the HUD's user event includes trick play's seek;
  * the HUD clock adds a cell start and a c_eltm latched TOGETHER at dsi_commit
    (dropped by pipe_rst_n), not the reader-timed cell start; trick play's exit
    keeps the last pair (hud_keep) until the landing's first NAV pack;
  * THE EXIT (2026-11-27): the exit target is dsi_nv_pck_lbn, the NAV pack whose time the
    HUD shows (maintainer's decision: the release resumes at the clock, not at the trick
    picture), and the tail ends at the reader's seek_ack;
    the filter, audio drop, subpicture/PCI gates and
    the cadence run on trick_hold = trick_active | trick_tail, so the tail between the
    exit seek and its flush is still filtered; the reader keeps trick_active.

    python3 tools/check_trick_wiring.py [emu.sv]
    python3 tools/check_trick_wiring.py --red    # each re-regression must FAIL

Walks to each instantiation's matching ')' and strips comments: do NOT "simplify" it
to a grep (the comments above these instances quote the nets).
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..')


sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_fw_io_wiring import scrub_wire  # noqa: E402


def strip_comments(src):
    out, i, n = [], 0, len(src)
    while i < n:
        if src.startswith('//', i):
            j = src.find('\n', i)
            j = n if j < 0 else j
            out.append(' ' * (j - i))
            i = j
        elif src.startswith('/*', i):
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            out.append(re.sub(r'[^\n]', ' ', src[i:j]))
            i = j
        else:
            out.append(src[i])
            i += 1
    return ''.join(out)


def inst(src, module):
    m = re.search(r'(?m)^\s*' + re.escape(module) + r'\s+(#\s*\(.*?\)\s*)?\w+\s*\(', src, re.S)
    if not m:
        return None
    i = m.end() - 1
    depth = 0
    for j in range(i, len(src)):
        if src[j] == '(':
            depth += 1
        elif src[j] == ')':
            depth -= 1
            if depth == 0:
                return src[i + 1:j]
    return None


def inst_named(src, module, name):
    m = re.search(r'(?m)^\s*' + re.escape(module) + r'\s+' + re.escape(name) + r'\s*\(', src)
    if not m:
        return None
    i, depth = m.end() - 1, 0
    for j in range(i, len(src)):
        if src[j] == '(':
            depth += 1
        elif src[j] == ')':
            depth -= 1
            if depth == 0:
                return src[i + 1:j]
    return None


def port(body, name):
    """The expression connected to .name( ... ), balanced parentheses."""
    m = re.search(r'\.' + re.escape(name) + r'\s*\(', body)
    if not m:
        return None
    i, depth = m.end() - 1, 0
    for j in range(i, len(body)):
        if body[j] == '(':
            depth += 1
        elif body[j] == ')':
            depth -= 1
            if depth == 0:
                return ' '.join(body[i + 1:j].split())
    return None


def assign_rhs(src, name):
    m = re.search(r'(?:wire|assign)\s+(?:\[[^\]]*\]\s*)?' + re.escape(name) + r'\s*=\s*([^;]*);', src)
    return None if not m else ' '.join(m.group(1).split())


def check(emu_src, qsf_src):
    src = strip_comments(emu_src)
    bad = []

    def want(cond, msg):
        if not cond:
            bad.append(msg)

    rd = inst(src, 'dvd_iso_reader')
    pd = inst(src, 'ps_demux')
    tf = inst(src, 'trick_es_filter')
    sh = inst(src, 'es_stuff')
    mv = inst(src, 'mpeg2video')
    fio = inst(src, 'fw_io')
    for n, b in (('dvd_iso_reader', rd), ('ps_demux', pd), ('trick_es_filter', tf),
                 ('es_stuff', sh), ('mpeg2video', mv), ('fw_io', fio)):
        want(b is not None, f'{n} is not instantiated in emu.sv')
    if bad:
        return bad
    want(inst(src, 'trick_ctrl') is None,
         'trick_ctrl is still instantiated: two drivers on what the firmware drives (it is the bench oracle)')

    # the controller's inputs reach the firmware (the slot each is in: check_fw_io_wiring)
    def wire_rhs(name):
        m = re.findall(r'\bwire\s+(?:\[[^\]]*\]\s*)?' + re.escape(name) + r'\s*=\s*([^;]+);', src)
        return ' '.join(m[0].split()) if len(m) == 1 else None
    want(wire_rhs('trick_held_ff') == 'pad_ff_held | kbd_ff_held',
         f"trick_held_ff is {wire_rhs('trick_held_ff')!r}, must be pad_ff_held | kbd_ff_held")
    want(wire_rhs('trick_held_rew') == 'pad_rew_held | kbd_rew_held',
         f"trick_held_rew is {wire_rhs('trick_held_rew')!r}, must be pad_rew_held | kbd_rew_held")
    inf = [e.strip() for e in re.split(r',', (port(fio, 'in_flat') or '').strip('{} '))]
    for net in ('trick_held_ff', 'trick_held_rew', 'trick_allowed', 'trick_edge_w', 'trick_nav_w',
                'dsi_nv_pck_lbn'):
        want(net in inf, f'fw_io in_flat lacks {net}: the firmware cannot see it')
    # the levels: flops the firmware's strobes set and clear, so they change in the
    # strobe's cycle, as trick_ctrl's registers did
    for name, rhs in (('trick_active', '(trick_act_q | trick_enter_p) & ~trick_exit_p'),
                      ('trick_tail', 'trick_exit_p | (trick_tail_q & ~trick_enter_p)'),
                      ('trick_seek_pulse', 'trick_enter_p | trick_exit_p'),
                      ('trick_owns', 'trick_active | trick_need_rel')):
        want(assign_rhs(src, name) == rhs, f'{name} is {assign_rhs(src, name)!r}, must be {rhs}')
    fl = re.search(r'always\s*@\s*\(\s*posedge\s+clk_sys\s+or\s+negedge\s+reset_n\s*\)\s*'
                   r'if\s*\(\s*!reset_n\s*\)\s*begin\s*trick_act_q\s*<=\s*1\'b0\s*;\s*trick_tail_q\s*<=\s*1\'b0\s*;\s*'
                   r'end\s*else\s*begin\s*trick_act_q\s*<=\s*trick_active\s*;\s*'
                   r'trick_tail_q\s*<=\s*trick_tail\s*&\s*~\s*seek_ack\s*&\s*~\s*trick_tail_end\s*;\s*end', src)
    want(fl, 'the trick_act_q / trick_tail_q flops are not reset_n-cleared, active held, the tail '
             'ended by seek_ack (the reader executed the exit seek) or trick_tail_end (TAIL_MAX)')
    al = assign_rhs(src, 'trick_allowed') or ''
    for need in ('cell_ready', '!menu_active', '!in_title_menu', '!menu_nav',
                 '!hl_btns_armed', '!still_active', '!stopped_w', '!status[30]'):
        want(need in al.replace(' ', ''), f'trick_allowed lacks {need}: {al!r}')
    want(assign_rhs(src, 'trick_claim') == 'trick_allowed || trick_owns',
         f"trick_claim must be trick_allowed || trick_owns, is {assign_rhs(src, 'trick_claim')!r}")

    # the scrub never sees a gesture trick play owns (hold-to-seek is firmware since
    # phase 2: its inputs are emu's scrub_* wires, docs/firmware_model.md 4b)
    hr, hl = scrub_wire(src, 'held_right'), scrub_wire(src, 'held_left')
    want(hr == 'joy_ff&~trick_claim', f"scrub_held_right is {hr!r}, must be joy_ff & ~trick_claim")
    want(hl == 'joy_rew&~trick_claim', f"scrub_held_left is {hl!r}, must be joy_rew & ~trick_claim")

    # the seek: through the arbitration, and not a time seek
    sap = assign_rhs(src, 'seek_any_pulse') or ''
    sar = assign_rhs(src, 'seek_any_rbn') or ''
    want(re.search(r'\btrick_seek_pulse\b', sap), f'seek_any_pulse lacks trick_seek_pulse: {sap!r}')
    want('trick_seek_pulse ? trick_seek_rbn' in sar, f'seek_any_rbn lacks trick_seek_rbn: {sar!r}')
    tm = port(rd, 'seek_tm_req') or ''
    want('trick' not in tm and 'seek_any' not in tm, f'reader .seek_tm_req carries trick play: {tm!r}')
    hud = assign_rhs(src, 'hud_user_evt') or ''
    want(re.search(r'\btrick_seek_pulse\b', hud), 'hud_user_evt lacks trick_seek_pulse')

    # the reader
    for p, net in (('trick_en', 'trick_active'), ('trick_tier', 'trick_tier'),
                   ('trick_rev', 'trick_rev'), ('trick_go', 'trick_go'),
                   ('trick_vobu', 'trick_vobu_w'), ('trick_nav', 'trick_nav_w'),
                   ('trick_edge', 'trick_edge_w')):
        want(port(rd, p) == net, f'dvd_iso_reader .{p} is {port(rd, p)!r}, must be {net}')

    # the demux
    want(port(pd, 'aud_drop') == 'trick_hold', f"ps_demux .aud_drop is {port(pd, 'aud_drop')!r}")
    want(re.search(r'&\s*~\s*trick_hold\b', port(pd, 'sp_enable') or ''),
         f"ps_demux .sp_enable is not gated by ~trick_hold: {port(pd, 'sp_enable')!r}")
    want(re.search(r'&\s*~\s*trick_hold\b', port(pd, 'pci_enable') or ''),
         f"ps_demux .pci_enable is not gated by ~trick_hold: {port(pd, 'pci_enable')!r}")
    # the tail and the on-screen queue's inputs
    want(re.search(r'wire\s+trick_hold\s*=\s*trick_active\s*\|\s*trick_tail\s*;', src),
         'trick_hold is not trick_active | trick_tail')
    want(port(rd, 'trick_en') == 'trick_active', f"the reader's trick_en is {port(rd, 'trick_en')!r}, must stay trick_active")

    # the ES filter between the demux and the shim
    want(port(tf, 'en') == 'trick_hold', f"trick_es_filter .en is {port(tf, 'en')!r}")
    want(port(tf, 'rst_n') == 'pipe_rst_n', f"trick_es_filter .rst_n is {port(tf, 'rst_n')!r}, must be pipe_rst_n")
    for dp, fi, fo, sp in (('vid_byte', 'in_byte', 'out_byte', 'in_byte'),
                           ('vid_mark', 'in_mark', 'out_mark', 'in_mark'),
                           ('vid_valid', 'in_valid', 'out_valid', 'in_valid'),
                           ('vid_ready', 'in_ready', 'out_ready', 'in_ready')):
        if dp == 'vid_byte':          # the byte alone goes through dvd/seq_aspect.sv first
            sa = inst(src, 'seq_aspect')
            want(sa and port(sa, 'in_byte') == port(pd, dp) and port(sa, 'out_byte') == port(tf, fi),
                 'ps_demux .vid_byte -> seq_aspect -> trick_es_filter .in_byte is broken')
        else: want(port(pd, dp) == port(tf, fi), f'ps_demux .{dp} ({port(pd, dp)!r}) != trick_es_filter .{fi} ({port(tf, fi)!r})')
        want(port(tf, fo) == port(sh, sp), f'trick_es_filter .{fo} ({port(tf, fo)!r}) != es_stuff .{sp} ({port(sh, sp)!r})')

    # the cadence: trick_hold, two flops into clk_dec
    want(port(mv, 'trick_cad') == 'trick_cad_dec', f"mpeg2video .trick_cad is {port(mv, 'trick_cad')!r}")
    m = re.search(r'always\s*@\s*\(\s*posedge\s+clk_dec\s*\)\s*begin\s*trick_cad_s1\s*<=\s*trick_hold\s*;'
                  r'\s*trick_cad_dec\s*<=\s*trick_cad_s1\s*;\s*end', src)
    want(m, 'trick_cad_dec is not trick_hold through two clk_dec flops')

    # keyboard / remote FF/REW: a tap is the 10 s jump, a hold is trick play (kbd_hold)
    km = inst(src, 'kbd_map')
    want(km is not None and port(km, 'rel') == 'kbd_rel', 'kbd_map .rel is not kbd_rel')
    for name, press, rel, tap, held in (('kbd_hold_ff', 'kbd_joy[13]', 'kbd_rel[0]', 'kbd_ff_tap', 'kbd_ff_held'),
                                        ('kbd_hold_rew', 'kbd_joy[14]', 'kbd_rel[1]', 'kbd_rew_tap', 'kbd_rew_held')):
        b = inst_named(src, 'kbd_hold', name)
        want(b is not None, f'kbd_hold {name} is not instantiated')
        if b is not None:
            for p, net in (('press', press), ('release_', rel), ('tap', tap), ('held', held)):
                want(port(b, p) == net, f'{name} .{p} is {port(b, p)!r}, must be {net}')
    want(assign_rhs(src, 'kbd_ff_jump') == 'trick_claim ? kbd_ff_tap : kbd_joy[13]',
         f"kbd_ff_jump is {assign_rhs(src, 'kbd_ff_jump')!r}")
    want(assign_rhs(src, 'kbd_rew_jump') == 'trick_claim ? kbd_rew_tap : kbd_joy[14]',
         f"kbd_rew_jump is {assign_rhs(src, 'kbd_rew_jump')!r}")
    # the D-pad seek is player firmware (dvd/fw/dpad.h): its Right/Left presses are the
    # fw_io events dpad_rt_ev / dpad_lf_ev (they were dpad_seek's .rt_edge / .lf_edge)
    rt, lf = assign_rhs(src, 'dpad_rt_ev') or '', assign_rhs(src, 'dpad_lf_ev') or ''
    want(re.search(r'\bkbd_ff_jump\b', rt) and 'kbd_joy' not in rt,
         f"dpad_rt_ev is not the keyboard FF tap: {rt!r}")
    want(re.search(r'\bkbd_rew_jump\b', lf) and 'kbd_joy' not in lf,
         f"dpad_lf_ev is not the keyboard REW tap: {lf!r}")
    want(re.search(r'\bpad_ff_jump\b', rt), f"dpad_rt_ev lacks the gamepad FF tap: {rt!r}")
    want(re.search(r'\bpad_rew_jump\b', lf), f"dpad_lf_ev lacks the gamepad REW tap: {lf!r}")
    # the gamepad: a tap is the 10 s jump, a hold is trick play (pad_hold)
    ph = inst(src, 'pad_hold')
    want(ph is not None, 'pad_hold is not instantiated')
    if ph is not None:
        for p_, net in (('ff', 'joy_ff'), ('rew', 'joy_rew'), ('tap_ff', 'pad_ff_tap'), ('tap_rew', 'pad_rew_tap'),
                        ('held_ff', 'pad_ff_held'), ('held_rew', 'pad_rew_held')):
            want(port(ph, p_) == net, f'pad_hold .{p_} is {port(ph, p_)!r}, must be {net}')
    want(assign_rhs(src, 'pad_ff_jump') == 'trick_claim & pad_ff_tap',
         f"pad_ff_jump is {assign_rhs(src, 'pad_ff_jump')!r}")
    want(assign_rhs(src, 'pad_rew_jump') == 'trick_claim & pad_rew_tap',
         f"pad_rew_jump is {assign_rhs(src, 'pad_rew_jump')!r}")

    # the HUD: the line stays up, the direction arrows show the tier
    th = inst(src, 'transport_hud')
    want(th is not None, 'transport_hud is not instantiated')
    if th is not None:
        want(re.search(r'\btrick_active\b', port(th, 'bar_active') or ''),
             f"transport_hud .bar_active lacks trick_active: {port(th, 'bar_active')!r}")
        want(re.search(r'\btrick_active\b', port(th, 'scrub_held') or ''),
             f"transport_hud .scrub_held lacks trick_active: {port(th, 'scrub_held')!r}")
        want((port(th, 'scrub_tier') or '').startswith('trick_active ? trick_tier'),
             f"transport_hud .scrub_tier is not trick_tier in trick play: {port(th, 'scrub_tier')!r}")
        want((port(th, 'scrub_dir') or '').startswith('trick_active ? ~trick_rev'),
             f"transport_hud .scrub_dir is not ~trick_rev in trick play: {port(th, 'scrub_dir')!r}")
    sb = inst(src, 'seek_bar')
    if sb is not None:
        want('trick' not in (port(sb, 'active') or port(sb, 'bar_active') or ''),
             'seek_bar shows in trick play (it is the scrub\'s bar: base and target are stale)')
        want(re.search(r'\|\s*trick_active\s*\)?\s*$', (port(sb, 'force_show') or '').strip()),
             f"seek_bar .force_show lacks trick_active (no progress bar in trick play): {port(sb, 'force_show')!r}")

    # the HUD clock: cell start and cell-elapsed from the SAME NAV pack (latched
    # together at dsi_commit), else a cell crossing reads a cell ahead, then back
    ta = inst(src, 'bcd_time_add')
    want(ta is not None, 'bcd_time_add (the HUD clock) is not instantiated')
    if ta is not None:
        want(re.sub(r'\s+', ' ', port(ta, 'a') or '') == 'hud_use_l ? hud_cs_l : cur_cell_start_w',
             f"hud_time_add .a is not the latched cell start: {port(ta, 'a')!r}")
        want(re.sub(r'\s+', ' ', port(ta, 'b') or '') == 'hud_use_l ? hud_eltm_l : dsi_c_eltm',
             f"hud_time_add .b is not the latched c_eltm: {port(ta, 'b')!r}")
    want(re.search(r'if \(dsi_commit\) begin hud_cs_l <= cur_cell_start_w; hud_eltm_l <= dsi_c_eltm; end', src),
         'the HUD clock pair is not latched together at dsi_commit')
    want(re.search(r'if \(!pipe_rst_n\)\s+hud_pair_v <= 1\'b0;\s*else if \(dsi_commit\) hud_pair_v <= 1\'b1;', src),
         'the HUD clock pair is not dropped by a flush (pipe_rst_n) and taken at dsi_commit')
    want(re.search(r'else if \(dsi_commit\) hud_keep <= 1\'b0;\s*else if \(trick_tail\) hud_keep <= 1\'b1;', src)
         and assign_rhs(src, 'hud_use_l') == 'hud_pair_v | hud_keep',
         "trick play's exit does not keep the HUD pair until the landing's NAV pack (hud_keep)")

    # Quartus sees the files
    for f in ('dvd/trick_es_filter.sv', 'dvd/kbd_hold.sv', 'dvd/pad_hold.sv', 'dvd/fw_io.sv'):
        want(re.search(r'(?m)^set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+' + re.escape(f) + r'\s*$',
                       qsf_src), f'DVD.qsf does not name {f}')
    want(not re.search(r'(?m)^set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/trick_ctrl\.sv\s*$', qsf_src),
         'DVD.qsf still compiles dvd/trick_ctrl.sv (the firmware replaced it; it is the bench oracle)')
    return bad


RED = [
    ('R1 the reader left on the tie-off', '.trick_en       (trick_active),', ".trick_en       (1'b0),"),
    ('R2 the scrub still takes FF', 'wire        scrub_held_right = joy_ff  & ~trick_claim;',
     'wire        scrub_held_right = joy_ff;'),
    ('R3 the seek bypasses the arbitration',
     'wire        seek_any_pulse = scrub_seek_pulse | rst_seek_pulse | trick_seek_pulse;',
     'wire        seek_any_pulse = scrub_seek_pulse | rst_seek_pulse;'),
    ('R4 audio not dropped', '.aud_drop     (trick_hold),', ".aud_drop     (1'b0),"),
    ('R5 subtitles over trick frames', '.sp_enable    (sp_route_en & ~trick_hold),', '.sp_enable    (sp_route_en),'),
    ('R6 buttons over trick frames', '.pci_enable       (menus_on & ~trick_hold),', '.pci_enable       (menus_on),'),
    ('R27 no tail: the exit seek plays unfiltered until its flush', 'wire        trick_hold = trick_active | trick_tail;',
     'wire        trick_hold = trick_active;'),
    ('R28 the exit follows the reader, not the HUD', 'in_flat  ({dsi_nv_pck_lbn,', 'in_flat  ({trick_nav_w,'),
    ('R30 the tail never ends at the flush', 'trick_tail_q <= trick_tail & ~seek_ack & ~trick_tail_end;',
     'trick_tail_q <= trick_tail & ~trick_tail_end;'),
    ('R31 the controller back in logic beside the firmware', '// A-B REPEAT (B17) - the player firmware',
     'trick_ctrl trick_ctrl_inst (.clk(clk_sys));\n// A-B REPEAT (B17) - the player firmware'),
    ('R34 the claim forgets the release wait (the scrub takes a held button after an exit)',
     'assign trick_owns       = trick_active | trick_need_rel;', 'assign trick_owns       = trick_active;'),
    ('R35 active from an OUT-like level: the exit strobe does not drop it',
     'assign trick_active     = (trick_act_q | trick_enter_p) & ~trick_exit_p;',
     'assign trick_active     = trick_act_q | trick_enter_p;'),
    ('R36 the tail rises a cycle after the exit (trick_hold dips)',
     'assign trick_tail       = trick_exit_p | (trick_tail_q & ~trick_enter_p);',
     'assign trick_tail       = trick_tail_q & ~trick_enter_p;'),
    ('R37 the tail outlives a new entry', 'assign trick_tail       = trick_exit_p | (trick_tail_q & ~trick_enter_p);',
     'assign trick_tail       = trick_exit_p | trick_tail_q;'),
    ('R38 the seek on entry only', 'assign trick_seek_pulse = trick_enter_p | trick_exit_p;',
     'assign trick_seek_pulse = trick_enter_p;'),
    ('R39 the edge flag never reaches the firmware', "28'd0, trick_edge_w, trick_allowed,", "28'd0, 1'b0, trick_allowed,"),
    ('R32 the exit forgets the HUD pair', 'wire hud_use_l = hud_pair_v | hud_keep;', 'wire hud_use_l = hud_pair_v;'),
    ('R33 the reader kept in trick play through the tail', '.trick_en       (trick_active),', '.trick_en       (trick_hold),'),
    ('R7 the filter bypassed', '.in_byte    (tf_byte),', '.in_byte    (ps_vid_byte),'),
    ('R8 the filter never reset', '.rst_n     (pipe_rst_n),\n    .en        (trick_hold),',
     '.rst_n     (reset_n),\n    .en        (trick_hold),'),
    ('R9 the cadence from clk_sys', '.trick_cad    (trick_cad_dec),', '.trick_cad    (trick_active),'),
    ('R10 a still allowed', '!hl_btns_armed && !still_active && !stopped_w &&', '!hl_btns_armed && !stopped_w &&'),
    ('R11 the claim forgets an exit in progress', 'assign trick_claim   = trick_allowed || trick_owns;',
     'assign trick_claim   = trick_allowed;'),
    ('R14 the HUD line hides mid-gesture', '.bar_active   (bar_active_w | trick_active),', '.bar_active   (bar_active_w),'),
    ('R15 the arrows ignore the tier', '.scrub_tier   (trick_active ? trick_tier : hold_freeze ? hud_tier_w : 2\'d0),',
     '.scrub_tier   (hold_freeze ? hud_tier_w : 2\'d0),'),
    ('R16 a keyboard hold never reaches trick play', 'wire        trick_held_ff  = pad_ff_held  | kbd_ff_held;',
     'wire        trick_held_ff  = pad_ff_held;'),
    ('R23 the raw pad level drives trick play (a tap enters and leaves)', 'wire        trick_held_ff  = pad_ff_held  | kbd_ff_held;',
     'wire        trick_held_ff  = joy_ff  | kbd_ff_held;'),
    ('R24 a pad tap never jumps', '| kbd_ff_jump  | pad_ff_jump;', '| kbd_ff_jump;'),
    ('R25 a pad tap jumps outside trick play too', 'wire pad_ff_jump  = trick_claim & pad_ff_tap;', 'wire pad_ff_jump  = pad_ff_tap;'),
    ('R17 a keyboard hold also jumps 10 s', 'wire kbd_ff_jump  = trick_claim ? kbd_ff_tap  : kbd_joy[13];',
     'wire kbd_ff_jump  = kbd_joy[13];'),
    ('R18 the jump bypasses the tap', 'wire dpad_rt_ev  = (dpad_seek_en & rt_edge) | kbd_ff_jump  | pad_ff_jump;',
     'wire dpad_rt_ev  = (dpad_seek_en & rt_edge) | kbd_joy[13]  | pad_ff_jump;'),
    ('R19 the HUD clock adds the reader-timed cell start', '.a   (hud_use_l ? hud_cs_l   : cur_cell_start_w),',
     '.a   (cur_cell_start_w),'),
    ('R20 the pair not latched at a NAV pack', 'if (dsi_commit) begin hud_cs_l <= cur_cell_start_w;',
     'if (1\'b0) begin hud_cs_l <= cur_cell_start_w;'),
    ('R21 the pair survives a flush', "if (!pipe_rst_n)     hud_pair_v <= 1'b0;", "if (1'b0)     hud_pair_v <= 1'b0;"),
    ('R22 no progress bar in trick play', '.force_show ((cdda_mode_w && hud_persist_w) | trick_active),',
     '.force_show ((cdda_mode_w && hud_persist_w)),'),
    ('R26 the OSD Trick Play option ignored', '!hl_btns_armed && !still_active && !stopped_w &&\n                       !status[30];',
     '!hl_btns_armed && !still_active && !stopped_w;'),
    ('R12 connection only in a comment', '.trick_go       (trick_go),', ".trick_go       (1'b0), // (trick_go)"),
]
RED_QSF = [('R13 Quartus does not see the filter',
            'set_global_assignment -name SYSTEMVERILOG_FILE dvd/trick_es_filter.sv\n', ''),
           ('R40 the retired controller compiled again',
            '# dvd/trick_ctrl.sv: player firmware since phase 2',
            'set_global_assignment -name SYSTEMVERILOG_FILE dvd/trick_ctrl.sv\n# dvd/trick_ctrl.sv: player firmware since phase 2')]


def main():
    args = [a for a in sys.argv[1:] if a != '--red']
    emu = args[0] if args else os.path.join(ROOT, 'dvd', 'emu.sv')
    qsf = os.path.join(ROOT, 'DVD.qsf')
    e, q = open(emu).read(), open(qsf).read()
    if '--red' not in sys.argv:
        bad = check(e, q)
        for b in bad:
            print('FAIL:', b)
        if bad:
            return 1
        print('OK: trick play is wired: firmware inputs, strobe-driven levels, scrub claim, seek, reader, demux, ES filter, cadence, qsf')
        return 0
    rc = 0
    for name, old, new in RED:
        if e.count(old) != 1:
            print(f'  BAD    {name}: anchor not found once'); rc = 1; continue
        bad = check(e.replace(old, new), q)
        print(f"  {'ok  ' if bad else 'MISS'}   {name} -> {bad[0] if bad else 'survived'}")
        rc |= not bad
    for name, old, new in RED_QSF:
        if q.count(old) != 1:
            print(f'  BAD    {name}: anchor not found once'); rc = 1
            continue
        bad = check(e, q.replace(old, new))
        print(f"  {'ok  ' if bad else 'MISS'}   {name} -> {bad[0] if bad else 'survived'}")
        rc |= not bad
    if check(e, q):
        print('  BAD    the shipping emu.sv itself fails'); rc = 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
