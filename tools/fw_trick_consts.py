#!/usr/bin/env python3
"""fw_trick_consts.py -- dvd/fw/trick.h's constants equal dvd/trick_ctrl.sv's defaults.

trick_ctrl.sv is the specification of trick play's controller (it stays in the tree as
the bench oracle), and bench/dvd/fw_trick_tb.sv runs both with every TIME constant
divided by 100. That proves the logic, not the constants: a tier dwell or the go period
changed on one side only would still pass the bench. This compares them at full scale.

Usage: fw_trick_consts.py [--rtl F] [--fw F]. Exit 0 = equal, 1 = named differences.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAMES = ['GO_PERIOD', 'T1', 'T2', 'T3', 'TAIL_MAX']


def num(t):
    t = t.replace('_', '').strip()
    m = re.fullmatch(r"(?:\d+)?'[sS]?([dhb])([0-9a-fA-F]+)", t)
    if m:
        return int(m.group(2), {'d': 10, 'h': 16, 'b': 2}[m.group(1)])
    return int(t.rstrip('uU'), 0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rtl', default=os.path.join(ROOT, 'dvd', 'trick_ctrl.sv'))
    ap.add_argument('--fw', default=os.path.join(ROOT, 'dvd', 'fw', 'trick.h'))
    a = ap.parse_args()
    rtl = re.sub(r'//[^\n]*', '', open(a.rtl).read())
    hdr = rtl[:rtl.index(') (')]
    fw = re.sub(r'/\*.*?\*/', '', open(a.fw).read(), flags=re.S)
    bad = []
    for n in NAMES:
        m = re.search(r'\b' + n + r"\s*=\s*(\d*'[sS]?[dhb][0-9a-fA-F_]+|[0-9_]+)", hdr)
        f = re.search(r'(?m)^#define\s+TRK_' + n + r'\s+\(?\s*(\w+)', fw)
        if not m or not f:
            bad.append(f'{n}: not found ({"rtl" if not m else "fw"})')
            continue
        if num(m.group(1)) != num(f.group(1)):
            bad.append(f'{n}: trick_ctrl.sv {num(m.group(1))}, trick.h {num(f.group(1))}')
    for b in bad:
        print('  ' + b)
    print('RESULT: PASS (%d constants)' % len(NAMES) if not bad else 'RESULT: FAIL (%d)' % len(bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
