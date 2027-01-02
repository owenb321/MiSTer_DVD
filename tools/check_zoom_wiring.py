#!/usr/bin/env python3
"""check_zoom_wiring.py -- emu.sv's side of Aspect Ratio = Zoom (docs/wide_zoom.md).

dvd/emu.sv has no bench, and dvd/zoom_ctl.sv's is handed its inputs, so this reads the
connections out of the file, comments stripped:
  [osd]   Zoom is the option's fourth value, and value 3 is what selects it
  [gate]  it applies only to a 4:3 picture, on the Progressive raster, outside menus, without
          Direct Video, Overscan or a Letterbox/Crop, and with a disc in
  [btns]  a film's buttons reach the hold, as soon as they are parsed
  [aspect] the scaler is told 16:9 while it applies, and Auto's answer otherwise
  [de]    the cut is on VGA_DE, and on nothing else of the raster
  [hud]   the HUD, seek bar and logo are boxed into the rows shown
  [sub]   the subtitle mover is given the cut, 1:1

Exit 0 = wired as designed. argv[1] = a file to check instead of dvd/emu.sv.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_menu_panscan_wiring import strip_comments  # noqa: E402


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, 'dvd', 'emu.sv')
    src = re.sub(r'\s+', '', strip_comments(open(path, encoding='utf-8').read()))
    fails = []

    def need(arm, text):
        if src.count(text) != 1:
            fails.append('[%s] expected once: %s (found %d)' % (arm, text, src.count(text)))

    need('osd', '"P1O[20:19],AspectRatio,Auto,4:3,16:9,Zoom;"')
    need('osd', '.sel(ar_osd_sel==2\'d3)')
    m = re.search(r'wirezoom_ok=([^;]*);', src)
    terms = set(m.group(1).split('&')) if m else set()
    want = {'media_seen', '~interlaced_eff', '~direct_video', '~ar_wide_auto_eff', '~(menus_on', 'menu_active)',
            '~vcd_menu', '~analog_letterbox', '~analog_crop', '~ovs_ok'}
    for t in sorted(want ^ terms):
        fails.append('[gate] zoom_ok: %s %s' % ('missing' if t in want else 'unexpected', t))
    need('gate', '.ok(zoom_ok)')
    need('btns', '.btns(in_title_hli|sp_menu_early)')
    need('aspect', "zoom_on?1'b1:ar_wide_auto_eff;")
    need('de', 'vga_de_q<=core_pixel_en&~zoom_cut;')
    if src.count('zoom_cut') != 3:      # declaration, the instance, the DE register
        fails.append('[de] zoom_cut is used elsewhere too')
    need('hud', 'zoom_on?(core_v_pos-zoom_top):core_v_pos;')
    need('hud', 'zoom_on?zoom_hpic:act_h_eff;')
    need('sub', 'wiresub_move=((std_conv_an|ovs_ok_v)&~sp_map_en)|zoom_on;')
    need('sub', '.en(sub_move)')
    need('sub', ".rcp(zoom_on?16'd65535:")
    need('sub', ".a_top(zoom_on?12'd0:")
    need('sub', ".pic_bot(zoom_on?(zoom_bot-12'd16):")
    need('gate', '.frame(av_refresh_tick),.sel(')
    need('gate', '.h(act_h_eff),.v_pos(core_v_pos),.on(zoom_on)')

    for f in fails:
        print('FAIL ' + f)
    if not fails:
        print('check_zoom_wiring: OK')
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
