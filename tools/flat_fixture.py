#!/usr/bin/env python3
"""flat_fixture.py OUTDIR -- plain program streams for the running-time probe (bench/dvd/run_flat.sh).

Each NAME.mpg is made of packs whose numbers are known here, so NAME.txt, the rate a correct
reader sends (blocks per 10 s; 0 = no table), is arithmetic on the generator's own parameters:
first to last stamped picture, inclusive, x F ticks. Nothing here reads a stream back.
"""
import os
import sys

W = 1 << 33


def pts(v, pre):
    v %= W
    return bytes([pre << 4 | v >> 30 << 1 | 1, v >> 22 & 255, (v >> 15 & 127) << 1 | 1, v >> 7 & 255, (v & 127) << 1 | 1])


def order(k):
    """I P B B in decode order: picture k's display place."""
    return k // 4 * 4 + (0, 3, 1, 2)[k % 4]


def pack(size, body, m1):
    p = b'\0\0\1\xba' + (b'\x21\0\1\0\1\x80\1\1' if m1 else b'\x44\0\4\0\4\1\0\0\3\xf8')
    p += body
    left = size - len(p) - 6
    return p + b'\0\0\1\xbe' + left.to_bytes(2, 'big') + b'\xff' * left


def pes(sid, stamp, m1, load, stuff=0):
    if m1:
        h = b'\xff' * stuff + b'\x60\x20' + (pts(stamp, 2) if stamp is not None else b'\x0f')
    else:
        h = b'\x80' + (b'\x80\5' + pts(stamp, 2) if stamp is not None else b'\0\0')
    return b'\0\0\1' + bytes([sid]) + (len(h) + len(load)).to_bytes(2, 'big') + h + load


def seqhdr(code):
    return b'\0\0\1\xb3\x2d\x01\xe0' + bytes([0x30 | code]) + b'\x12\x3a\x23\x80'


def stream(n, frame=3003, code=4, base=9000, size=2048, m1=False, every=1, per=1, stuff=0, tail=0,
           restart=0, second=False, marks=True):
    """n pictures, one stamped every `every`, `per` packs each; tail: packs of audio at the end."""
    out = []
    for k in range(n):
        at = base + (order(k) - (restart if restart and k >= restart else 0)) * frame
        body = (seqhdr(code) if k % 12 == 0 else b'') + b'\0\0\1\0' + bytes([k & 127]) * 40
        v = pes(0xE0, at if k % every == 0 else None, m1, body, stuff)
        if second:                               # another video stream, an hour on
            v += pes(0xE1, at + 3600 * 90000, m1, b'\x55' * 20)
        if not marks:                            # a stamp without its marker bits is no stamp
            v += b'\0\0\1\xe0\0\x08\x80\x80\5\x2e\0\0\0\0'
        out.append(pack(size, v, m1))
        for _ in range(per - 1):
            out.append(pack(size, pes(0xE0, None, m1, b'\x55' * 1500), m1))
    out += [pack(size, pes(0xC0, None, m1, b'\x33' * 1500), m1)] * tail
    data = b''.join(out)
    blocks = (len(data) + 2047) // 2048
    shown = [order(k) for k in range(0, n, every)]
    dur = (max(shown) - min(shown) + 1) * frame
    r = (blocks * 900000 + dur // 2) // dur
    return data, (0 if restart or not 100 <= r <= 12000 else r)


def crossing(hdr):
    """A pack size and a length whose last shown picture has its packet header across a sector end."""
    for size in range(2324, 2400):
        for k in range(41, 120, 4):              # the group's second in decode order is its last shown
            if 2048 - hdr < (size * k + 12) % 2048 < 2046:
                return dict(size=size, n=k + 3)
    sys.exit('no crossing')


V = {
    'cross':   lambda: stream(frame=3600, code=3, m1=True, stuff=9, **crossing(20)),
    'mpeg2':   lambda: stream(960),
    'mpeg1':   lambda: stream(800, frame=3600, code=3, size=2324, m1=True, stuff=9),
    'wrap':    lambda: stream(700, base=W - 300 * 3003),
    'small':   lambda: stream(60),                       # too short for the samples inside
    'sparse':  lambda: stream(240, every=4, per=4),      # one stamp in sixteen packs
    'tail':    lambda: stream(700, tail=60),             # the last picture is 60 packs from the end
    'second':  lambda: stream(640, second=True),
    'marks':   lambda: stream(640, marks=False),
    'restart': lambda: stream(900, restart=450),
    'band':    lambda: stream(24, per=41),               # 41 packs a picture: past the clock's rate band
}


def main():
    d = sys.argv[1]
    os.makedirs(d, exist_ok=True)
    for name, f in V.items():
        data, r = f()
        open(f'{d}/{name}.mpg', 'wb').write(data)
        open(f'{d}/{name}.txt', 'w').write(f'{r}\n')
        if len(data) > 1 << 21:
            sys.exit(f'{name}: too big for the bench')
        print(f'{name}: {len(data)} bytes, rate {r}')


main()
