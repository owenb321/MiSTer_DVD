#!/usr/bin/env python3
"""check_yc_subc_wiring.py -- sys_top's subcarrier for an external encoder is wired as designed.

dvd/yc_exact.sv has a bench (bench/dvd/run_yc_subc.sh); sys/sys_top.v has none, and a wrong
reference or clock there still gives a coloured picture, only with the lines back:
  refclk    FPGA_CLK2_50, the pin emu's CLK_50M (the raster's PLL) uses: an exact 227.5 cycles a line
  refclk_p  FPGA_CLK3_50: a third PLL on one pin does not place (Error 175001)
  clk2x     clk_vid2x (never hdmi_tx_clk, which is the scaler's clock outside Direct Video)
  en        the stock condition, all five terms
  subc      ANDed into VGA_VS, and VGA_VS still a plain expression (no output register)
and emu must drive CLK_VIDEO2X. Usage: [--top FILE] [--red]. Exit 0 = wired.
"""
import argparse
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from check_hl_btnn_wiring import strip_comments  # noqa: E402


def check(top, emu, qsf):
    top, emu = strip_comments(top), strip_comments(emu)
    bad = []
    m = re.findall(r'\byc_exact\s+yc_exact\s*\((.*?)\)\s*;', top, re.S)
    if len(m) != 1:
        return ['sys_top: %d yc_exact instances' % len(m)]
    ports = {k: ''.join(v.split()) for k, v in re.findall(r'\.(\w+)\s*\(([^()]*)\)', m[0])}
    want = {'refclk': 'FPGA_CLK2_50', 'refclk_p': 'FPGA_CLK3_50', 'clk2x': 'clk_vid2x', 'phase_inc': 'PhaseInc',
            'en': 'subcarrier&csync_en&~ypbpr_en&~forced_scandoubler&~vgas_en', 'subc': 'subcarrier_out'}
    for k, v in want.items():
        if ports.get(k) != v:
            bad.append('yc_exact .%s is %s, want %s' % (k, ports.get(k), v))
    if ports.keys() - want.keys():
        bad.append('yc_exact: unknown ports %s' % sorted(ports.keys() - want.keys()))
    if not re.search(r'\.CLK_50M\s*\(\s*FPGA_CLK2_50\s*\)', top):
        bad.append('emu CLK_50M is not FPGA_CLK2_50: the raster and the subcarrier need one reference')
    if not re.search(r'\.CLK_VIDEO2X\s*\(\s*clk_vid2x\s*\)', top) or not re.search(r'assign\s+CLK_VIDEO2X\s*=\s*clk_vid\s*;', emu):
        bad.append('CLK_VIDEO2X is not driven through to clk_vid2x')
    vs = re.findall(r'assign\s+VGA_VS\s*=\s*([^;]*);', top)
    if len(vs) != 1 or not re.search(r'&\s*subcarrier_out\s*\)\s*$', vs[0].strip()):
        bad.append('VGA_VS does not end in "& subcarrier_out"')
    for f in ('dvd/yc_exact.sv', 'dvd/yc_subc.sv'):
        if not re.search(r'^set_global_assignment.*\b%s\s*$' % re.escape(f), qsf, re.M):
            bad.append('DVD.qsf does not list ' + f)
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--top', default=os.path.join(ROOT, 'sys', 'sys_top.v'))
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    top = open(a.top).read()
    emu = open(os.path.join(ROOT, 'dvd', 'emu.sv')).read()
    qsf = open(os.path.join(ROOT, 'DVD.qsf')).read()
    bad = check(top, emu, qsf)
    for b in bad:
        print('FAIL:', b)
    if bad:
        sys.exit(1)
    if a.red:
        muts = [('.refclk(FPGA_CLK2_50), ', '.refclk(FPGA_CLK1_50), ', '.refclk is'),
                ('.refclk_p(FPGA_CLK3_50)', '.refclk_p(FPGA_CLK2_50)', '.refclk_p is'),
                ('.clk2x(clk_vid2x)', '.clk2x(hdmi_tx_clk)', '.clk2x is'),
                ('.en(subcarrier & csync_en &', '.en(csync_en &', '.en is'),
                ('| csync_en) & subcarrier_out)', '| csync_en))', 'VGA_VS'),
                ('.CLK_VIDEO2X(clk_vid2x)', '.CLK_VIDEO2X()', 'CLK_VIDEO2X')]
        for old, new, arm in muts:
            if top.count(old) != 1:
                sys.exit('RED: stale mutation %r (%d)' % (old, top.count(old)))
            got = check(top.replace(old, new), emu, qsf)
            if len(got) != 1 or arm not in got[0]:
                sys.exit('RED: %r gave %s' % (old, got))
        print('RED: %d mutants killed' % len(muts))
    print('OK: the external encoder\'s subcarrier is wired')


if __name__ == '__main__':
    main()
