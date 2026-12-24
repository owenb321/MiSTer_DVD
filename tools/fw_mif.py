#!/usr/bin/env python3
"""fw_mif.py -- a dvd/fw .hex image as a Quartus .mif of a given depth (32-bit words).

The TCM's synthesis initialisation (dvd/fw_cpu_sys.sv's ram_init_file) reads this file,
so a firmware-only change can be applied to a fitted design with
`quartus_cdb --update_mif` + `quartus_asm`, without a refit (docs/firmware_model.md 4a).

Usage: fw_mif.py <image.hex> <out.mif> [--words 4096]
"""
import argparse, sys

ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
ap.add_argument('hex'); ap.add_argument('mif')
ap.add_argument('--words', type=int, default=4096)
a = ap.parse_args()
w = [int(l, 16) for l in open(a.hex) if l.strip()]
if len(w) > a.words:
    sys.exit('fw_mif: image is %d words, the RAM %d' % (len(w), a.words))
w += [0] * (a.words - len(w))
with open(a.mif, 'w') as f:
    f.write('DEPTH = %d;\nWIDTH = 32;\nADDRESS_RADIX = HEX;\nDATA_RADIX = HEX;\nCONTENT\nBEGIN\n' % a.words)
    for i, v in enumerate(w):
        f.write('%x : %08x;\n' % (i, v))
    f.write('END;\n')
