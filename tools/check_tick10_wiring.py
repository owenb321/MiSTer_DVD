#!/usr/bin/env python3
"""check_tick10_wiring.py -- emu.sv's 10 ms tick (docs/firmware_model.md 7d "The slow timers").

The slow timers count tick10, not clk_sys. No bench instantiates emu.sv, so read out of it:
  [tick]  tick10 is one clk_sys cycle in 270,000 (10 ms at 27 MHz)
  [use]   every module that times in ticks gets .tick(tick10): a level or an open port would run
          its timers 270,000 times too fast, or never
  [step]  every slow counter in emu.sv itself moves under tick10
Usage: check_tick10_wiring.py [--red]. Run by bench/dvd/run_kbd_hold.sh.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from check_fw_io_wiring import conn, instances  # noqa: E402
from check_hl_btnn_wiring import strip_comments  # noqa: E402

MODULES = {'kbd_hold': 2, 'host_flags': 1, 'mode_realign': 1, 'aspect_ctl': 1, 'vm_snap': 1}
COUNTERS = ('osd_wait', 'chap_timer', 'chap_disp_tmr', 'sec_div', 'aud_jw_tmr', 'menu_aud_tmr', 'img_wd_cnt',
            'img_idle_cnt', 'aud_bp_wd', 'av_vid_hold_tmr', 'rephase_cool')


def check(raw):
    src, fails = strip_comments(raw), []
    flat = re.sub(r'\s+', '', src)
    if "tick10<=(tick_div==19'd269_999);tick_div<=(tick_div==19'd269_999)?19'd0:tick_div+19'd1;" not in flat:
        fails.append('[tick] tick10 is not one clk_sys cycle in 270,000')
    if len(re.findall(r'\btick10\s*<=', src)) != 1:
        fails.append('[tick] tick10 has another driver')
    for m, n in MODULES.items():
        got = [conn(b, 'tick') for _, b in instances(src, m)]
        if got != ['tick10'] * n:
            fails.append(f'[use] {m} .tick is {got}, want {n} x tick10')
    pieces = src.split(';')
    for c in COUNTERS:
        # the one statement that steps it, as emu.sv's ;-separated pieces
        st = [p for p in pieces if re.search(r'\b' + c + r"\s*<=.*\b" + c + r"\s*[+-]\s*\d+'d1\b", p, re.S)]
        if len(st) != 1:
            fails.append(f'[step] {c}: {len(st)} step statements, want 1')
        elif 'tick10' not in st[0]:
            fails.append(f'[step] {c} steps without tick10')
    return fails


RED = [
    ('a tick every 1 ms', "tick_div == 19'd269_999) ? 19'd0", "tick_div == 19'd26_999) ? 19'd0", '[tick]'),
    ('kbd_hold on a level', '.rst_n(reset_n), .tick(tick10), .press(kbd_joy[13])',
     ".rst_n(reset_n), .tick(1'b1), .press(kbd_joy[13])", '[use]'),
    ('the image watchdog on clocks', 'end else if (tick10) begin\n            img_wd_cnt', 'end else begin\n            img_wd_cnt', '[step]'),
    ('the chapter debounce on clocks', "else if (tick10 && chap_timer != 6'd0)", "else if (chap_timer != 6'd0)", '[step]'),
]


def main():
    raw = open(os.path.join(HERE, '..', 'dvd', 'emu.sv'), encoding='utf-8').read()
    fails = check(raw)
    for f in fails:
        print('  ' + f)
    if '--red' in sys.argv and not fails:
        for name, a, b, arm in RED:
            if raw.count(a) != 1:
                fails.append(name)
                print(f'  red {name}: the anchor matched {raw.count(a)} times')
                continue
            got = sorted({f.split(']')[0] + ']' for f in check(raw.replace(a, b))})
            if got != [arm]:
                fails.append(name)
            print(f'  red {name}: {got}' + ('' if got == [arm] else f', want {arm}'))
    print('check_tick10_wiring: ' + ('FAIL' if fails else 'PASS'))
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
