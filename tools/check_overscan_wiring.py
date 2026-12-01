#!/usr/bin/env python3
"""check_overscan_wiring.py -- gate Overscan's seams by READING dvd/emu.sv and
rtl/mpeg2/mpeg2video.v (docs/overscan.md).

emu.sv has no bench, and every module bench is handed its geometry: none of them can see a
wrong wire between ovs_geom and its consumers. So the connections are read out of the files.
The other halves are gated where they already were:
  - the overlays' box (ov_hx/ov_vy/ov_aw/ov_ah)  tools/check_ov_geom_wiring.py, check_p240_wiring.py
  - crt_ov_map's pair/bar/band, sub_anchor       tools/check_std_convert_wiring.py
  - telemetry word 26 [15:13]                     tools/check_drc_wiring.py
  - the menu mask's bit 3                         tools/check_vm_snap_wiring.py
What this file owns:
  1. the request is analog-only: ovs_lvl = analog_want ? status[65:64] : 0
  2. ovs_geom's inputs: the positions' status bits, the raster, the base mode's band and N
  3. the OSD rows on the bits ovs_geom reads, the positions hidden at Off (H3)
  4. the decoder takes the whole committed bus, and nothing but it
  5. mpeg2video captures the bus on the commit toggle and selects on the CAPTURED ok
  6. the three display stages take overscan's values only behind their own axis's captured
     enable (vertical: ovs_okv_c, horizontal: ovs_okh_c; legacy else)
  7. crt_ov_map's horizontal box: hcon_w / h_org / raw_dx behind ovs_ok_h
  8. DVD.qsf names dvd/ovs_geom.sv (its table loads by path)

  python3 tools/check_overscan_wiring.py          # the shipping files
  python3 tools/check_overscan_wiring.py --red    # each mutation must FAIL
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..')
sys.path.insert(0, HERE)
from check_trick_wiring import strip_comments, inst, inst_named, port, assign_rhs  # noqa: E402


def norm(x):
    return None if x is None else ' '.join(x.split())


def check(emu_src, m2v_src, qsf_src):
    src = strip_comments(emu_src)
    mv = strip_comments(m2v_src)
    bad = []

    def want(cond, msg):
        if not cond:
            bad.append(msg)

    # 1. analog-only request
    want(assign_rhs(src, 'ovs_lvl_h') == "analog_want ? status[67:64] : 4'd0",
         '1 ovs_lvl_h must be analog_want ? status[67:64] : 0 -- an HDMI-only rig must stay bit-identical')
    want(assign_rhs(src, 'ovs_lvl_v') == "analog_want ? status[79:76] : 4'd0",
         '1 ovs_lvl_v must be analog_want ? status[79:76] : 0 -- an HDMI-only rig must stay bit-identical')

    # 2. ovs_geom's inputs
    g = inst_named(src, 'ovs_geom', 'ovs_geom_inst')
    want(g is not None, '2 ovs_geom_inst is not instanced in emu.sv')
    if g is not None:
        for p, v, why in (('lvl', 'ovs_lvl_v', 'the analog-gated V level'),
                          ('lvl_h', 'ovs_lvl_h', 'the analog-gated H level'),
                          ('ok_h', 'ovs_ok_h', 'the horizontal enable'), ('ok_v', 'ovs_ok_v', 'the vertical enable'),
                          ('hpos_c', 'status[71:68]', "H Position's bits"),
                          ('vpos_c', 'status[75:72]', "V Position's bits"),
                          ('il', 'fields_eff', 'even pads on the interlaced raster'),
                          ('w', 'ov_hdst_w', 'the line width disp_hstretch emits'),
                          ('h', 'act_h_eff', "the picture's raster height"),
                          ('c_band', 'ovs_c', "the base mode's content band"),
                          ('n_src', 'ovs_n', 'the source lines into disp_vscale'),
                          ('gen', 'ovs_gen', 'the commit toggle'), ('ok', 'ovs_ok', 'ok'),
                          ('voff', 'ovs_voff', 'voff'), ('hcon', 'ovs_hcon', 'hcon'),
                          ('hpad_l', 'ovs_padl', 'padl'), ('nlines', 'ovs_nlines', 'N'),
                          ('dlines', 'ovs_dlines', 'D')):
            want(port(g, p) == v, f'2 ovs_geom.{p} is {port(g, p)!r}, want {v!r} ({why})')
    want(assign_rhs(src, 'ovs_n') == 'std_conv_an ? vsz_s2[11:0] : act_h_eff',
         '2 ovs_n: 576 source lines under Standard Convert, else the picture height')
    want(norm(assign_rhs(src, 'ovs_c')) ==
         "std_conv_an ? (analog_letterbox ? 12'd360 : 12'd480) : analog_letterbox ? "
         "({1'b0, act_h_eff[11:1]} + {2'b00, act_h_eff[11:2]}) : act_h_eff",
         "2 ovs_c: Standard Convert's 480/360, Letterbox's 3/4, else the full height")

    # 3. OSD rows
    want('"P2O[67:64],H Overscan,Off,1%,2%,3%,4%,5%,6%,7%,8%,9%,10%,11%,12%,13%,14%,15%;"' in emu_src,
         '3 the H Overscan row is not P2O[67:64] Off + 1..15 % (ovs_geom reads the code as percent)')
    want('"P2O[79:76],V Overscan,Off,1%,2%,3%,4%,5%,6%,7%,8%,9%,10%,11%,12%,13%,14%,15%;"' in emu_src,
         '3 the V Overscan row is not P2O[79:76] Off + 1..15 %')
    want('"H3P2O[71:68],H Position,Center,Right 1,' in emu_src and ',Right 7,Left 7,' in emu_src,
         '3 H Position must be H3P2O[71:68], Center, Right 1..7, Left 7..1 (hidden at Off)')
    want('"H3P2O[75:72],V Position,Center,Down 1,' in emu_src and ',Down 7,Up 7,' in emu_src,
         '3 V Position must be H3P2O[75:72], Center, Down 1..7, Up 7..1 (hidden at Off)')

    # 4. the decoder takes the committed bus
    d = inst(src, 'mpeg2video')
    want(d is not None, '4 mpeg2video is not instanced')
    if d is not None:
        for p, v in (('disp_ovs_gen', 'ovs_gen'), ('disp_ovs_okh', 'ovs_ok_h'), ('disp_ovs_okv', 'ovs_ok_v'),
                     ('disp_ovs_num', 'ovs_nlines[10:0]'), ('disp_ovs_den', 'ovs_dlines[10:0]'),
                     ('disp_ovs_voff', 'ovs_voff'), ('disp_ovs_hcon', 'ovs_hcon'),
                     ('disp_ovs_padl', 'ovs_padl'), ('disp_vs_flags', 'vs_flags_dec')):
            want(port(d, p) == v, f'4 mpeg2video.{p} is {port(d, p)!r}, want {v!r}')

    # 5. capture on the toggle
    want(re.search(r'ovs_gen_s\s*<=\s*\{\s*ovs_gen_s\[1:0\]\s*,\s*disp_ovs_gen\s*\}\s*;', mv) is not None,
         '5 mpeg2video must synchronise disp_ovs_gen (2-FF shift)')
    want(re.search(r'if\s*\(\s*ovs_gen_s\[2\]\s*\^\s*ovs_gen_s\[1\]\s*\)\s*begin\s*ovs_okh_c\s*<=\s*disp_ovs_okh\s*;\s*ovs_okv_c\s*<=\s*disp_ovs_okv\s*;', mv)
         is not None, '5 the bus (ok first) must be captured on the synchronised toggle edge')
    for c, p in (('ovs_num_c', 'disp_ovs_num'), ('ovs_den_c', 'disp_ovs_den'), ('ovs_voff_c', 'disp_ovs_voff'),
                 ('ovs_hcon_c', 'disp_ovs_hcon'), ('ovs_padl_c', 'disp_ovs_padl')):
        want(re.search(r'\b%s\s*<=\s*%s\s*;' % (c, p), mv) is not None, f'5 {c} must capture {p}')

    # 6. the display stages
    for n, v in (('dvs_en_eff', 'disp_vscale_en | ovs_okv_c'), ('dvs_num_eff', 'ovs_okv_c ? ovs_num_c : dvs_num'),
                 ('dvs_den_eff', 'ovs_okv_c ? ovs_den_c : dvs_den'), ('dvs_bot_eff', 'ovs_okv_c | dvs_bot')):
        want(assign_rhs(mv, n) == v, f'6 {n} is {assign_rhs(mv, n)!r}, want {v!r}')
    vs = inst_named(mv, 'disp_vscale', 'disp_vscale')
    if vs is not None:
        for p, v in (('vscale_en', 'dvs_en_eff'), ('vs_num', 'dvs_num_eff'), ('vs_den', 'dvs_den_eff'),
                     ('vs_bot', 'dvs_bot_eff')):
            want(port(vs, p) == v, f'6 disp_vscale.{p} is {port(vs, p)!r}, want {v!r}')
    hs = inst_named(mv, 'disp_hstretch', 'disp_hstretch')
    if hs is not None:
        for p, v in (('hcrop_en', 'disp_hcrop_en | disp_hfill_en | ovs_okh_c'),
                     ('hcon_width', 'ovs_okh_c ? ovs_hcon_c : disp_hdst_w'),
                     ('hpad_l', "ovs_okh_c ? ovs_padl_c : 12'd0"), ('hdst_width', 'disp_hdst_w')):
            want(port(hs, p) == v, f'6 disp_hstretch.{p} is {port(hs, p)!r}, want {v!r}')
    vo = assign_rhs(mv, 'disp_v_offset') or ''
    want(vo.startswith('ovs_okv_c ? ovs_voff_c : ~disp_vscale_en ?'),
         "6 the mixer's disp_v_offset must be overscan's first line, else the legacy bars")

    # 7. crt_ov_map's horizontal box
    om = inst_named(src, 'crt_ov_map', 'crt_ov_map_inst')
    if om is not None:
        for p, v in (('hcon_w', 'ovs_ok_h ? ovs_hcon : ov_hdst_w'), ('h_org', "ovs_ok_h ? ovs_padl : 12'd0"),
                     ('hdst_w_in', 'ov_hdst_w'), ('raw_dx', 'ovs_raw_dx'),
                     ('crop_en', '((analog_crop | ovs_ok_h) & sp_map_en) | sif_hfill_eff')):
            want(port(om, p) == v, f'7 crt_ov_map.{p} is {port(om, p)!r}, want {v!r}')

    # 8. Quartus sees the files
    for f in ('dvd/ovs_geom.sv',):
        want(re.search(r'(?m)^set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+' + re.escape(f) + r'\s*$',
                       qsf_src) is not None, f'8 DVD.qsf does not name {f}')
    return bad


RED_EMU = [
    ('R1 overscan on an HDMI-only rig', "wire  [3:0] ovs_lvl_h = analog_want ? status[67:64] : 4'd0;",
     "wire  [3:0] ovs_lvl_h = status[67:64];"),
    ('R13 H and V levels swapped', '    .lvl      (ovs_lvl_v),', '    .lvl      (ovs_lvl_h),'),
    ('R14 the stretcher engaged by V alone', '    .disp_ovs_okh      (ovs_ok_h),', '    .disp_ovs_okh      (ovs_ok),'),
    ('R2 the positions swapped', '    .hpos_c   (status[71:68]),', '    .hpos_c   (status[75:72]),'),
    ('R3 odd pads on 480i', '    .il       (fields_eff),', "    .il       (1'b0),"),
    ('R4 Standard Convert N lost', 'wire [11:0] ovs_n   = std_conv_an ? vsz_s2[11:0] : act_h_eff;',
     'wire [11:0] ovs_n   = act_h_eff;'),
    ('R5 the decoder sees the live ok', '    .disp_ovs_gen      (ovs_gen),', '    .disp_ovs_gen      (ovs_ok),'),
    ('R6 positions always shown', '"H3P2O[71:68],H Position,', '"P2O[71:68],H Position,'),
    ('R7 the inverse never borders', "    .h_org        (ovs_ok_h ? ovs_padl : 12'd0),", "    .h_org        (12'd0),"),
]
RED_M2V = [
    ('R8 the bus taken without the toggle', '      if (ovs_gen_s[2] ^ ovs_gen_s[1]) begin', '      if (1\'b1) begin'),
    ('R9 the mixer keeps the legacy bars', "  wire [11:0] disp_v_offset = ovs_okv_c                     ? ovs_voff_c :",
     "  wire [11:0] disp_v_offset = 1'b0                          ? ovs_voff_c :"),
    ('R10 the border not drawn', ".hpad_l(ovs_okh_c ? ovs_padl_c : 12'd0),", ".hpad_l(12'd0),"),
    ('R11 the scaler not enabled for overscan', 'wire        dvs_en_eff  = disp_vscale_en | ovs_okv_c;',
     'wire        dvs_en_eff  = disp_vscale_en;'),
]
RED_QSF = ('R12 Quartus does not see the geometry', 'set_global_assignment -name SYSTEMVERILOG_FILE dvd/ovs_geom.sv\n', '')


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
        print('PASS check_overscan_wiring: request, geometry inputs, OSD, decoder capture, '
              'display stages, inverse box, qsf')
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
    print('PASS check_overscan_wiring --red' if rc == 0 else 'FAIL check_overscan_wiring --red')
    return rc


if __name__ == '__main__':
    sys.exit(main())
