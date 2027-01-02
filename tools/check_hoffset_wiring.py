#!/usr/bin/env python3
"""check_hoffset_wiring.py -- gate Analog H Offset's seams by READING dvd/emu.sv,
rtl/mpeg2/mpeg2video.v and DVD.qsf (docs/overscan.md §16).

emu.sv has no bench. bench/dvd/hoffset_tb.sv proves dvd/hoff_ctl.sv's decode and
syncgen_intf's moved pulse, and bench/dvd/cc_e2e_tb.sv proves the caption path wired as
this file says. Neither can see a wrong wire in emu.sv. What this file owns:
  1. the OSD row: P2O[83:80], Center, Right 1..7, Left 7..1, NOT hidden (works at Off)
  2. the retired H Position row is gone, and ovs_geom's hpos_c is tied to 0
  3. hoff_ctl takes analog_want (HDMI-only rigs bit-identical), the H Offset bits, the
     raster's h_pos and EMITTED hsync, in clk_sys (= the decoder's dot_clk, no CDC)
  4. the decoder's hs_adj comes from hoff_ctl, and mpeg2video hands it to syncgen_intf
  5. cc_vbi takes the compensated h_pos, so line 21 moves with the sync
  6. the output stage blanks RGB on hoff_ctl's overlap term, and only RGB (sync untouched)
  7. DVD.qsf names dvd/hoff_ctl.sv

  python3 tools/check_hoffset_wiring.py          # the shipping files
  python3 tools/check_hoffset_wiring.py --red    # each mutation must FAIL
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..')
sys.path.insert(0, HERE)
from check_trick_wiring import strip_comments, inst, inst_named, port  # noqa: E402

ROW = ('"P2O[83:80],H Offset,Center,Right 1,Right 2,Right 3,Right 4,Right 5,Right 6,Right 7,'
       'Left 7,Left 6,Left 5,Left 4,Left 3,Left 2,Left 1;"')


def check(emu_src, m2v_src, qsf_src):
    src = strip_comments(emu_src)
    mv = strip_comments(m2v_src)
    bad = []

    def want(cond, msg):
        if not cond:
            bad.append(msg)

    # 1. OSD row
    want(ROW in src, '1 the H Offset row must be ' + ROW + ' (hoff_ctl decodes that code layout)')
    want('H3P2O[83:80]' not in src, '1 H Offset must not be H3-hidden: it works with Overscan Off')
    want(len(re.findall(r'O\[83:80\]', src)) == 1, '1 O[83:80] must be allocated exactly once')

    # 2. H Position retired
    want('H Position,' not in src, '2 the H Position row was retired (H Offset replaces it)')
    g = inst_named(src, 'ovs_geom', 'ovs_geom_inst')
    want(g is not None and port(g, 'hpos_c') == "4'd0", "2 ovs_geom.hpos_c must be tied to 4'd0")
    want('status[71:68]' not in src, '2 status[71:68] (the retired H Position) must not be read')

    # 3. hoff_ctl's inputs
    h = inst_named(src, 'hoff_ctl', 'hoff_ctl_inst')
    want(h is not None, '3 hoff_ctl_inst is not instanced in emu.sv')
    if h is not None:
        for p, v, why in (('clk', 'clk_sys', "the decoder's dot_clk (no CDC)"),
                          ('analog_want', 'analog_want', 'an HDMI-only rig must stay bit-identical'),
                          ('code', 'status[83:80]', "the H Offset row's bits"),
                          ('h_pos', 'core_h_pos', "the raster's h_pos"),
                          ('h_sync', 'core_h_sync', 'the EMITTED hsync, same cycle as DE'),
                          ('hs_adj', 'hs_adj_q', 'hs_adj'), ('nz', 'hoff_nz', 'nz'),
                          ('cc_hpos', 'cc_hpos', 'cc_hpos'), ('blank', 'hs_blank', 'blank')):
            want(port(h, p) == v, f'3 hoff_ctl.{p} is {port(h, p)!r}, want {v!r} ({why})')

    # 4. the decoder and syncgen_intf
    d = inst(src, 'mpeg2video')
    want(d is not None and port(d, 'hs_adj') == 'hs_adj_q', '4 mpeg2video.hs_adj must be hs_adj_q')
    sg = inst_named(mv, 'syncgen_intf', 'syncgen_intf')
    want(sg is not None and port(sg, 'hs_adj') == 'hs_adj', '4 mpeg2video must hand hs_adj to syncgen_intf')

    # 5. the caption
    c = inst_named(src, 'cc_vbi', 'cc_vbi_inst')
    want(c is not None and port(c, 'h_pos') == 'cc_hpos',
         '5 cc_vbi.h_pos must be cc_hpos: line 21 is timed from the previous hsync and must move with it')

    # 6. the output stage
    for ch in 'rgb':
        want(re.search(r'vga_%s_q\s*<=\s*cc_on\s*\?\s*cc_level\s*:\s*\(\s*~core_pixel_en\s*\|\s*hs_blank\s*\)\s*\?\s*8\'d0\s*:' % ch,
                       src) is not None,
             f'6 vga_{ch}_q must go black on (~core_pixel_en | hs_blank), after the caption')
    want(re.search(r'vga_hs_q\s*<=\s*core_h_sync\s*;', src) is not None and
         re.search(r'vga_de_q\s*<=\s*core_pixel_en\s*&\s*~zoom_cut\s*;', src) is not None,
         '6 sync and DE leave the output stage untouched (only RGB is blanked; Zoom drops whole lines of DE, tools/check_zoom_wiring.py)')

    # 7. Quartus sees the file
    want(re.search(r'(?m)^set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/hoff_ctl\.sv\s*$', qsf_src)
         is not None, '7 DVD.qsf does not name dvd/hoff_ctl.sv')
    return bad


RED_EMU = [
    ('R1 offset on an HDMI-only rig', '    .analog_want (analog_want),', "    .analog_want (1'b1),"),
    ('R2 hidden at Overscan Off', '"P2O[83:80],H Offset,', '"H3P2O[83:80],H Offset,'),
    ('R3 the decoder never sees it', '    .hs_adj            (hs_adj_q),', "    .hs_adj            (12'd0),"),
    ('R4 caption not compensated', '    .h_pos          (cc_hpos),', '    .h_pos          (core_h_pos),'),
    ('R5 overlap not blanked', "vga_g_q  <= cc_on ? cc_level : (~core_pixel_en | hs_blank) ? 8'd0 :",
     "vga_g_q  <= cc_on ? cc_level : ~core_pixel_en ? 8'd0 :"),
    ('R6 H Position revived', "    .hpos_c   (4'd0),", '    .hpos_c   (status[71:68]),'),
    ('R7 the wrong bits', '    .code        (status[83:80]),', '    .code        (status[71:68]),'),
    ('R8 blank keyed on the registered sync', '    .h_sync      (core_h_sync),', '    .h_sync      (vga_hs_q),'),
]
RED_M2V = [
    ('R9 syncgen_intf not handed the shift', '    .hs_adj(hs_adj),', "    .hs_adj(12'd0),"),
]
RED_QSF = ('R10 Quartus does not see hoff_ctl', 'set_global_assignment -name SYSTEMVERILOG_FILE dvd/hoff_ctl.sv\n', '')


def main():
    e = open(os.path.join(ROOT, 'dvd', 'emu.sv')).read()
    m = open(os.path.join(ROOT, 'rtl', 'mpeg2', 'mpeg2video.v')).read()
    q = open(os.path.join(ROOT, 'DVD.qsf')).read()
    if '--red' not in sys.argv:
        bad = check(e, m, q)
        for b in bad:
            print('FAIL:', b)
        if bad:
            return 1
        print('PASS check_hoffset_wiring: OSD row, H Position retired, hoff_ctl inputs, decoder + '
              'syncgen_intf, caption, output blank, qsf')
        return 0
    rc = 0
    cases = [(n, 'e', o, w) for n, o, w in RED_EMU] + [(n, 'm', o, w) for n, o, w in RED_M2V] + \
            [(RED_QSF[0], 'q', RED_QSF[1], RED_QSF[2])]
    for name, which, old, new in cases:
        base = {'e': e, 'm': m, 'q': q}[which]
        if base.count(old) != 1:
            print(f'  BAD    {name}: anchor not found once'); rc = 1; continue
        mut = base.replace(old, new)
        bad = check(mut if which == 'e' else e, mut if which == 'm' else m, mut if which == 'q' else q)
        print(f"  {'ok  ' if bad else 'MISS'}   {name} -> {bad[0] if bad else 'survived'}")
        rc |= not bad
    if check(e, m, q):
        print('  BAD    the shipping files themselves fail'); rc = 1
    print('PASS check_hoffset_wiring --red' if rc == 0 else 'FAIL check_hoffset_wiring --red')
    return rc


if __name__ == '__main__':
    sys.exit(main())
