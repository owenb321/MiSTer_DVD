#!/usr/bin/env python3
"""cdtext_ref.py -- the independent statement of the audio CD text blob ("CDTX", ioctl
index 249): main/support/dvd/dvd_cdinfo.cpp writes it, dvd/toc_store.sv stores it and
dvd/fw/cdtext.h reads it. Written from the format, not from any of them.

    0..3  "CDTX"   4  version 1   5  number of tracks   6..7  total bytes, little-endian
    8..   NUL-terminated strings: album, album artist, then title and artist of each
          served track; zero-padded to a multiple of 6 bytes; at most 5376 in all.
    0x7F stands for '@'. An empty track artist means the album artist.

  usage: tools/cdtext_ref.py <outdir>
Writes, for main/tests (blob.bin) and bench/dvd/cdtext_tb.sv (*.hex, one byte a line):
  small  3 tracks      full  99 tracks at the size limit
and <name>.rows.hex: the three 32-cell rows (title, artist, album, unscrolled) each track
must show, as dvd/ov_draw.sv cells, empty rows squeezed out upwards.
"""
import os
import sys

MAX = 5376
NONE = 0x3F
ACCENT = 0x40

SMALL = dict(album="Songs & Dances", artist="The Example Band", tracks=[
    ("Opening (Live)", ""),
    ("It's a Very Long Title That Cannot Fit On One Line", "Guest @ Home"),
    ("", "")])


def blob(d):
    s = [d['album'], d['artist']]
    for t, a in d['tracks']:
        s += [t, '' if a == d['artist'] else a]
    b = b''.join(x.replace('@', '\x7f').encode('ascii') + b'\0' for x in s)
    n = 8 + len(b)
    pad = -n % 6
    n += pad
    assert n <= MAX, n
    return b'CDTX' + bytes([1, len(d['tracks'])]) + n.to_bytes(2, 'little') + b + bytes(pad)


def cell(c):
    """A character's cell: {bank, accent, glyph[5:0]}, tools/hud_font.py's order."""
    if 'A' <= c <= 'Z':
        return 16 + ord(c) - ord('A')
    if c == '@':
        return 0x80 | 31
    return 0x80 | (ord(c) & 0x3F if ord(c) < 0x40 else ord(c) & 0x1F)


def rows(d, t):
    title, artist = d['tracks'][t]
    want = [(title, ACCENT), (artist or d['artist'], 0), (d['album'], 0)]
    want = [w for w in want if w[0]]
    out = [[NONE] * 32] * (3 - len(want))
    for s, acc in want:
        out.append([cell(c) | acc for c in s[:32]] + [NONE] * (32 - len(s[:32])))
    return [c for r in out for c in r]


def full():
    d = dict(album='A' * 40, artist='B' * 30, tracks=[])
    for i in range(99):
        d['tracks'].append((f'track number {i + 1:02d} {"x" * 10}', f'artist {i + 1:02d}' + 'y' * 15))
    room = MAX - len(blob(d))
    d['album'] += 'C' * (room if room < 100 else 0)
    return d


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, d in (('small', SMALL), ('full', full())):
        b = blob(d)
        open(os.path.join(out, name + '.bin'), 'wb').write(b)
        open(os.path.join(out, name + '.hex'), 'w').write(''.join(f'{x:02x}\n' for x in b))
        r = [c for t in range(len(d['tracks'])) for c in rows(d, t)]
        open(os.path.join(out, name + '.rows.hex'), 'w').write(''.join(f'{x:02x}\n' for x in r))
        print(name, len(b), 'bytes', len(d['tracks']), 'tracks')


if __name__ == '__main__':
    main()
