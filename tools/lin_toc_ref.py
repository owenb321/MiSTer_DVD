#!/usr/bin/env python3
"""lin_toc_ref.py — golden model for the track table, FORMAT v2 (dvd/cdda_toc.sv).

The independent statement of the v2 wire format (docs/dvd_vr.md §8): the Main
builds it (main/support/dvd/dvd_lin_toc.cpp) and the core parses it back. Like
tools/cdda_toc_ref.py for v1, it is written from the FORMAT, not from either
implementation -- a model derived from the RTL agrees with the RTL by
construction and proves nothing.

  v2, little-endian:
    0..3  "CDTC"  4 version=2  5 kind (0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat)
    6..7  n_entries (1..1024)  8..11 total_blocks  12..15 reserved
    16..  entry[n]: start u32 | blk10 u16 | flags u8 (b0 = recording start) | rsvd u8

Two answers per playhead position:
  - the RECORDING NUMBER it is in (the HUD's "TT n/N": recordings are counted,
    chapter marks are not -- the maintainer, 2026-12-22), and
  - the RECORDING's span: the last start-flag entry at or before it, up to the
    next start-flag entry (or the end), with that recording's rate.
Skips step ENTRIES (recordings AND marks); the bench scores those by target.

  usage: tools/lin_toc_ref.py <outdir>
     writes, per case NAME:  NAME.hex (blob bytes), NAME.probes
     ("blk recno rec_lo rec_hi blk10", hex), NAME.meta ("n total len nprobes nrec")
"""

import os
import struct
import sys

MAGIC = b"CDTC"
MAXT = 1024


def build_blob(kind, entries, total, version=2):
    """entries = [(start, blk10, is_rec), ...] ascending."""
    b = bytearray(MAGIC)
    b += bytes([version, kind])
    b += struct.pack('<H', len(entries))
    b += struct.pack('<I', total)
    b += bytes(4)
    for start, blk10, rec in entries:
        b += struct.pack('<IHBB', start, blk10, 1 if rec else 0, 0)
    return bytes(b)


def recno_of(entries, blk):
    """1-based number of the recording holding blk (0 before the first start)."""
    n = 0
    for s, _b, rec in entries:
        if s > blk:
            break
        if rec:
            n += 1
    return n


def recording_of(entries, total, blk):
    lo, b10, hi = 0, 0, total
    for s, rate, rec in entries:
        if not rec:
            continue
        if s <= blk:
            lo, b10 = s, rate
        else:
            hi = s
            break
    return lo, hi, b10


def write_case(out, name, kind, entries, total, extra_probes=()):
    blob = build_blob(kind, entries, total)
    with open(os.path.join(out, name + '.hex'), 'w') as f:
        for x in blob:
            f.write(f'{x:02x}\n')
    probes = set(extra_probes)
    for i, (s, _b, _r) in enumerate(entries):
        hi = entries[i + 1][0] if i + 1 < len(entries) else total
        probes |= {s, s + 1, hi - 1}
    probes |= {0, total - 1}
    probes = sorted(p for p in probes if 0 <= p < total)
    with open(os.path.join(out, name + '.probes'), 'w') as f:
        for p in probes:
            lo, hi, b10 = recording_of(entries, total, p)
            f.write(f'{p:08x} {recno_of(entries, p):04x} {lo:08x} {hi:08x} {b10:04x}\n')
    with open(os.path.join(out, name + '.meta'), 'w') as f:
        nrec = sum(1 for _s, _b, r in entries if r)
        f.write(f'{len(entries)} {total} {len(blob)} {len(probes)} {nrec}\n')
    return blob, probes


def main():
    if len(sys.argv) < 2:
        sys.stderr.write(__doc__)
        return 1
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)

    # A DVD-VR disc shaped like the maintainer's D3 + D2: recordings at different
    # rates (XP 5539, SP 3640, SEP 727 blocks/10 s), the long one carrying the
    # recorder's automatic 10-minute marks. Marks sit INSIDE a recording, so the
    # recording span must step over them -- the defect a one-level walk would have.
    vr = [
        (0,      3926, True),      # SP, 2:09
        (50693,  3640, True),      # SP
        (96787,  5539, True),      # XP, 23:10, marks at 10:00 and 20:01
        (430000, 5539, False),     # mark
        (762000, 5539, False),     # mark
        (866926, 727,  True),      # SEP
        (876618, 727,  False),     # a user mark in the SEP recording
    ]
    write_case(out, 'vr', 1, vr, 886310)

    # The bound: 1024 entries, every 8th a recording start, rates varying with the
    # index. Entry 1023 (the last) must be reachable and the sweep must not wrap.
    big = []
    for i in range(MAXT):
        rec = (i % 8 == 0)
        big.append((i * 37 + 5 if i else 0, 700 + (i // 8) * 3, rec))
    write_case(out, 'big', 1, big, MAXT * 37 + 100,
               extra_probes=(1023 * 37 + 5, 1022 * 37 + 5, 1016 * 37 + 5))

    # A flat file: one entry, a rate, nothing to navigate.
    write_case(out, 'flat', 3, [(0, 4321, True)], 99999)

    # A VCD span: three tracks, no rate (the core's raw CD rate is exact).
    write_case(out, 'vcd', 2, [(0, 0, True), (12000, 0, True), (30001, 0, True)], 45000)

    print(f'  wrote vr/big/flat/vcd to {out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
