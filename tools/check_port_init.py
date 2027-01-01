#!/usr/bin/env python3
"""Gate: no power-up value is written on an output port, and no fault flag synthesised to a
constant.

Quartus 17 silently ignores the initialiser in `output reg x = 1'b0` in an ANSI port list,
where every simulator honours it. A register that has a reset hides that. One without a reset
powers up undefined, and if it is only ever SET, Quartus makes it a constant 1. nav_pci's
hli_ovr did that (2026-12-27): the firmware fault flag read 1 from power-up on every disc, and
the constant removed the other four sources of the OR. An `initial` block (or an initialiser on
an internal reg) is honoured.

    python3 tools/check_port_init.py                 # the RTL
    python3 tools/check_port_init.py --map output_files/DVD.map.rpt   # + a finished synthesis
    python3 tools/check_port_init.py --red           # must FAIL each re-regression
"""
import argparse
import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from check_hl_btnn_wiring import strip_comments  # noqa: E402

# `output [reg|logic|...] [signed] [[..]] name = value`, in a port list (it ends at , or );
# a body declaration of the old style ends at ; and is not one of these)
PORT = re.compile(r'\boutput\b(?:\s+(?:reg|logic|wire|var|signed|unsigned|bit))*'
                  r'(?:\s*\[[^\]]*\])*\s*(\w+)\s*=\s*[^,;()]*(?=,|\)\s*;|\s*output\b|\s*input\b)')
FAULTS = ('hli_ovr', 'own_ovr', 'fw_bad', 'io_err', 'xok')


def port_inits(text):
    return [m.group(1) for m in PORT.finditer(strip_comments(text))]


def stuck(report):
    """The fault flags synthesis turned into a constant or dropped."""
    out = []
    for line in report.splitlines():
        m = re.match(r";\s*emu:emu\|\S*?(\w+)\s*;\s*(Stuck at \w+|Lost fanout)", line)
        if m and m.group(1) in FAULTS:
            out.append(m.group(1) + ': ' + m.group(2))
    return sorted(set(out))


def sources():
    # what this fork owns or edits (bench/ is simulation only). sys/ is the stock framework: it
    # uses the form on ten ports, all of them written both ways, where a lost power-up value
    # only matters until the first write.
    fs = []
    for d in ('dvd', 'rtl'):
        for e in ('sv', 'v', 'svh', 'vh'):
            fs += glob.glob(os.path.join(ROOT, d, '**', '*.' + e), recursive=True)
    return sorted(fs)


def red():
    good = open(os.path.join(ROOT, 'dvd', 'nav_pci.sv')).read()
    arms = [
        ('the shipped defect', re.sub(r'(output reg\s+hli_ovr)(\s*\n\);)', r"\1 = 1'b0\2", good), True),
        ('mid-list, a vector', "module m(output reg [3:0] a = 4'd0, input b);", True),
        ('logic', "module m(input b, output logic q = 1'b1\n);", True),
        ('a comment is not a port', "module m(output reg a // was output reg a = 1'b0,\n);", False),
        ('an internal reg is fine', "module m(output a); reg r = 1'b0; endmodule", False),
    ]
    bad = 0
    for name, text, want in arms:
        assert name != 'the shipped defect' or text != good, 'the mutation did not apply'
        got = bool(port_inits(text))
        print('  %s %s: %s' % ('ok  ' if got == want else 'BLIND', name, 'flagged' if got else 'clean'))
        bad += got != want
    rep = '; emu:emu|nav_pci:nav_pci_inst|hli_ovr   ; Stuck at VCC due to stuck port data_in ;\n'
    for name, text, want in (('map: stuck at VCC', rep, True), ('map: clean', rep.replace('hli_ovr', 'x'), False)):
        got = bool(stuck(text))
        print('  %s %s' % ('ok  ' if got == want else 'BLIND', name))
        bad += got != want
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--map')
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    if a.red:
        n = red()
        print('check_port_init --red:', 'PASS' if not n else 'FAIL (%d blind)' % n)
        return 1 if n else 0
    errs = ['%s: output %s has an initialiser in the port list' % (os.path.relpath(f, ROOT), n)
            for f in sources() for n in port_inits(open(f, errors='replace').read())]
    if a.map:
        errs += ['%s: fault flag %s' % (a.map, s) for s in stuck(open(a.map, errors='replace').read())]
    for e in errs:
        print('FAIL', e)
    print('check_port_init:', 'FAIL' if errs else 'PASS')
    return 1 if errs else 0


if __name__ == '__main__':
    sys.exit(main())
