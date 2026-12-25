#!/usr/bin/env python3
"""fw_dpad_consts.py -- dvd/fw/dpad.h's constants equal dvd/dpad_seek.sv's.

dpad_seek.sv is the specification of the D-pad fixed-time seek (it stays in the tree
as the bench oracle), and bench/dvd/fw_dpad_tb.sv runs both with the window and the
freshness timeout divided by 1000. That proves the logic, not the constants: one
changed on one side only would still pass the bench. This compares them at full scale:
the four parameter defaults, and END_OF_CELL.

Usage: fw_dpad_consts.py [--rtl F] [--fw F]. Exit 0 = equal, 1 = named differences.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# dpad_seek.sv name -> dpad.h name
NAMES = [('COALESCE', 'DP_COALESCE'), ('FRESH_TO', 'DP_FRESH_TO'),
         ('UNIT_CAP', 'DP_UNIT_CAP'), ('MAXTERMS', 'DP_MAXTERMS'), ('END_OF_CELL', 'DP_EOC')]


def num(t):
    t = t.replace('_', '').strip()
    m = re.fullmatch(r"(?:\d+)?'[sS]?([dhb])([0-9a-fA-F]+)", t)
    if m:
        return int(m.group(2), {'d': 10, 'h': 16, 'b': 2}[m.group(1)])
    return int(t.rstrip('uU'), 0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rtl', default=os.path.join(ROOT, 'dvd', 'dpad_seek.sv'))
    ap.add_argument('--fw', default=os.path.join(ROOT, 'dvd', 'fw', 'dpad.h'))
    a = ap.parse_args()
    rtl = re.sub(r'//[^\n]*', '', open(a.rtl).read())
    fw = re.sub(r'/\*.*?\*/', '', open(a.fw).read(), flags=re.S)
    bad = []
    for r, f in NAMES:
        m = re.search(r'\b' + r + r"\s*=\s*(\d*'[sS]?[dhb][0-9a-fA-F_]+|[0-9_]+)", rtl)
        g = re.search(r'(?m)^#define\s+' + f + r'\s+\(?\s*(\w+)', fw)
        if not m or not g:
            bad.append(f'{r}: not found ({"rtl" if not m else "fw"})')
            continue
        if num(m.group(1)) != num(g.group(1)):
            bad.append(f'{r}: dpad_seek.sv {num(m.group(1))}, dpad.h {num(g.group(1))}')
    for b in bad:
        print('  ' + b)
    print('RESULT: PASS (%d constants)' % len(NAMES) if not bad else 'RESULT: FAIL (%d)' % len(bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
