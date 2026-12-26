#!/usr/bin/env python3
"""fw_mif.py -- a dvd/fw image as a Quartus .mif, or the XMEM image balanced for fw_xmem.

Three modes:
  fw_mif.py <image.hex> <out.mif> [--words 4096]
      the TCM: one 32-bit word per line in, a word-wide MIF of that depth out
      (dvd/fw_cpu_sys.sv's ram_init_file).
  fw_mif.py <image.xbin> <out.xhex> --xhex
      the XMEM image (objcopy -j .xtext): padded to the host's 53,248 bytes, the last word
      set so the little-endian word sum is 0xF1A5C0DE (dvd/fw_xmem.sv's SUM_MAGIC), written
      as 13,312 words for the benches' $readmemh.
  fw_mif.py <image.xhex> <out.mif> --xmem
      that image as a byte-wide MIF of 53,248 entries (dvd/spu_decode.sv's spubuf
      ram_init_file).

A firmware-only change goes into a fitted design with `quartus_cdb --update_mif` +
`quartus_asm`, no refit (docs/firmware_model.md 4a, 4c).
"""
import argparse, sys

XBYTES = 53248
MAGIC = 0xF1A5C0DE

ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
ap.add_argument('src'); ap.add_argument('dst')
ap.add_argument('--words', type=int, default=4096)
ap.add_argument('--xhex', action='store_true')
ap.add_argument('--xmem', action='store_true')
a = ap.parse_args()


def mif(path, width, vals, runs=False):
    """runs: a run of 4+ equal values as one `[a..b] : v;` line (standard MIF syntax),
    which keeps the mostly-padding XMEM image small in git"""
    with open(path, 'w') as f:
        f.write('DEPTH = %d;\nWIDTH = %d;\nADDRESS_RADIX = HEX;\nDATA_RADIX = HEX;\nCONTENT\nBEGIN\n'
                % (len(vals), width))
        d = '%0' + str(width // 4) + 'x'
        i = 0
        while i < len(vals):
            j = i
            while runs and j + 1 < len(vals) and vals[j + 1] == vals[i]:
                j += 1
            if j - i >= 3:
                f.write(('[%x..%x] : ' + d + ';\n') % (i, j, vals[i]))
            else:
                j = i
                f.write(('%x : ' + d + ';\n') % (i, vals[i]))
            i = j + 1
        f.write('END;\n')


if a.xhex:
    b = open(a.src, 'rb').read()
    if len(b) > XBYTES - 4:
        sys.exit('fw_mif: the XMEM image is %d bytes, the window %d' % (len(b), XBYTES - 4))
    b += b'\0' * (XBYTES - 4 - len(b))
    w = [int.from_bytes(b[i:i + 4], 'little') for i in range(0, len(b), 4)]
    w.append((MAGIC - sum(w)) & 0xFFFFFFFF)
    assert sum(w) & 0xFFFFFFFF == MAGIC and len(w) * 4 == XBYTES
    with open(a.dst, 'w') as f:
        f.write(''.join('%08x\n' % v for v in w))
    print('fw_mif: XMEM image %d bytes of %d' % (len(open(a.src, 'rb').read()), XBYTES - 4))
elif a.xmem:
    w = [int(l, 16) for l in open(a.src) if l.strip()]
    if len(w) * 4 != XBYTES or sum(w) & 0xFFFFFFFF != MAGIC:
        sys.exit('fw_mif: %s is not a balanced XMEM image (fw_mif.py --xhex)' % a.src)
    mif(a.dst, 8, [(v >> (8 * k)) & 0xFF for v in w for k in range(4)], runs=True)
else:
    w = [int(l, 16) for l in open(a.src) if l.strip()]
    if len(w) > a.words:
        sys.exit('fw_mif: image is %d words, the RAM %d' % (len(w), a.words))
    mif(a.dst, 32, w + [0] * (a.words - len(w)))
