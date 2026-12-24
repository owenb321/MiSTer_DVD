#!/usr/bin/env python3
"""fw_linrate_consts.py -- dvd/fw/linrate.h's constants equal dvd/lin_rate.sv's.

lin_rate.sv is the specification of the linear-stream clock (it stays in the tree as the
bench oracle). bench/dvd/fw_linrate_tb.sv runs both at full scale, but a constant that
only matters at an edge it never reaches (a guard, a rejection bound) could differ and
still pass. This compares every one: the parameter defaults and the engine's two
multipliers.

Usage: fw_linrate_consts.py [--rtl F] [--fw F]. Exit 0 = equal, 1 = named differences.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fw_scrub_consts import num  # noqa: E402

NAMES = ['WIN_ARM', 'WIN_REF', 'PTS_MAX', 'DBLK_MAX', 'BLK10_RAW', 'BLK10_441', 'BLK10_48',
         'BLK10_MIN', 'BLK10_MAX', 'K_RATE', 'K_TEN']


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rtl', default=os.path.join(ROOT, 'dvd', 'lin_rate.sv'))
    ap.add_argument('--fw', default=os.path.join(ROOT, 'dvd', 'fw', 'linrate.h'))
    a = ap.parse_args()
    rtl = re.sub(r'//[^\n]*', '', open(a.rtl).read())
    fw = re.sub(r'/\*.*?\*/', '', open(a.fw).read(), flags=re.S)
    bad = []
    for n in NAMES:
        m = re.findall(r'\b(?:local)?param(?:eter)?\s*(?:\[[^\]]*\]\s*)?' + n +
                       r"\s*=\s*(\d*'[sS]?[dhb][0-9a-fA-F_]+|[0-9_]+)", rtl)
        f = re.findall(r'(?m)^#define\s+LIN_' + n + r'\s+(\w+)', fw)
        if len(m) != 1 or len(f) != 1:
            bad.append(f'{n}: found {len(m)} in lin_rate.sv, {len(f)} in linrate.h (want one each)')
            continue
        if num(m[0]) != num(f[0]):
            bad.append(f'{n}: lin_rate.sv {num(m[0])}, linrate.h {num(f[0])}')
    for b in bad:
        print('  ' + b)
    print('RESULT: PASS (%d constants)' % len(NAMES) if not bad else 'RESULT: FAIL (%d)' % len(bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
