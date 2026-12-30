#!/usr/bin/env python3
"""vcd_trick_model.py -- discs whose films are real MPEG packs, for bench/dvd/vcd_trick_tb.sv, and what that
bench's log has to say (docs/firmware_model.md 4s, "Auto Pause" and "Fast forward and rewind").

  vcd_trick_model.py make <dir> menus|search|lone|slow     disc.bin, script.txt
  vcd_trick_model.py check <dir> <log> <es>           PASS, or one [name] line per broken rule

The films: 25 pictures a second in 3-sector steps, an I picture every 15 sectors, an audio sector among them,
every picture starting in the middle of a sector. The expected pictures are cut out of the sectors here.
  menus   a VCD: a play list of two films, the second item's wait and the auto pauses, then a menu's film
  search  an SVCD without lists whose SEARCH.DAT runs at two rates
  lone    one track's own file, without tables; slow: the same, for +SLOW, blocks that take 4 times as long"""
import os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vcd_model import Disc, SYNC, msf, bcd

GOP, I_LEN = 15, 5                                   # sectors: a group, its I picture's
PIC = {0: 1, 5: 2, 8: 3, 11: 3}                      # the sector of the group a picture starts in: its type
AUDIO = 13
NOISE = bytes(0x80 | (i * 37 + i // 128) & 0x7f for i in range(128)) * 40
PERIOD, STEP = 8.4375, (4, 10, 30, 120)              # ticks of the bench firmware's 250 ms; seconds a step


def pts_of(k):                                       # the time of the film's sector k, 90 kHz, from half a second
    return 45000 + k * 1200


def head(l, k):                                      # the picture (and group) that starts in sector k of a film
    t = PIC.get(k % GOP)
    if t is None: return b''
    b = b''
    if t == 1:                                       # a sequence header, the sector's number, a group
        b = b'\0\0\1\xb3' + bytes((0x16, 0x01, 0x20, 0x13, 0xff, 0xff, 0xe0, 0x18)) + \
            b'\0\0\1\xb2' + bytes(0x80 | l >> s & 0x7f for s in (21, 14, 7, 0)) + b'\0\0\1\xb8\x80\x08\0\x40'
    return b + b'\0\0\1\0' + bytes((0, t << 3 | 7, 0xff, 0xf8)) + b'\0\0\1\1\x82'


def cut(l, k):                                       # where in the sector's video it starts
    return 40 + l * 53 % 900 if k % GOP in PIC else None


def video(l, k):                                     # the elementary stream in sector k of a film
    if k % GOP == AUDIO: return b''
    size = 2324 - 12 - 6 - (5 if k % GOP in PIC else 1)
    b = NOISE[l % 128:l % 128 + size]
    if k % GOP in PIC:
        h = head(l, k); b = (b[:cut(l, k)] + h + b)[:size]
    return b


def packet(l, k):
    scr = pts_of(k) - 30000
    t = lambda n, v: bytes((n << 4 | v >> 29 & 14 | 1, v >> 22 & 255, v >> 14 & 254 | 1, v >> 7 & 255, v << 1 & 254 | 1))
    pack = b'\0\0\1\xba' + t(2, max(scr, 0)) + b'\x80\x1b\x91'
    if k % GOP == AUDIO:
        return pack + b'\0\0\1\xc0' + struct.pack('>H', 2324 - 18) + b'\x0f' + b'\x55' * (2324 - 19)
    v = video(l, k)
    h = t(2, pts_of(k)) if k % GOP in PIC else b'\x0f'
    return pack + b'\0\0\1\xe0' + struct.pack('>H', len(h) + len(v)) + h + v


def picture(a, l):                                   # the first I picture whose header starts in sector l or later
    k = l - a
    k += -k % GOP
    b = video(a + k, k)[cut(a + k, k):]
    for j in range(k + 1, k + I_LEN): b += video(a + j, j)
    e = video(a + k + I_LEN, k + I_LEN)
    return a + k, b + e[:cut(a + k + I_LEN, k + I_LEN)]


KEYS = {
    # the disc's pauses at 3 s and 8 s, the viewer playing on from the second; one long hold through every speed;
    # a rewind; Next during a hold; past film 3's start and past its end, with the button still down; the menu's film
    'menus': '420 F 0\n450 U 0\n1150 Z 0\n1500 F 0\n1795 U 0\n1900 B 0\n2000 U 0\n2200 F 0\n2230 N 1\n2300 U 0\n2350 B 0\n2420 U 0\n2500 F 0\n2900 U 0\n3700 F 0\n3750 U 0\n3800 Q 0\n',
    'search': '500 F 0\n650 U 0\n800 B 0\n950 U 0\n1050 Q 0\n',
    'lone': '400 F 0\n480 U 0\n700 B 0\n900 U 0\n1100 Q 0\n'}


def make(out, kind):                                  # slow: lone's disc
    os.makedirs(out, exist_ok=True)
    s, trig = {}, set()
    if kind == 'slow': KEYS['slow'], kind = KEYS['lone'], 'lone'
    if kind == 'lone': films, first = [(2, 0, 9000)], 0
    elif kind == 'search': films, first = [(2, 450, 9000), (3, 9600, 4500)], 450
    else:
        films, first = [(2, 450, 72000), (3, 72600, 3000), (4, 75750, 1500)], 450
        # two sectors of one picture; a picture between two of the disc's pauses
        trig = {450 + 225, 450 + 226, 450 + 600}
    total = films[-1][1] + films[-1][2]
    if kind != 'lone':
        svcd = kind == 'search'
        ent = [(t, a) for t, a, _ in films] + ([(3, 73350)] if not svcd else [])
        ent.sort()
        no = 0xffff
        psd = b'' if svcd else (struct.pack('>BBHHHHHBBHH', 0x10, 2, 1, no, 4, no, 0, 1, 2, 2, 3) + bytes(14))[:32] + \
            struct.pack('>BBBBHHHHHHBBHH', 0x18, 0, 1, 1, 1, no, no, no, no, no, 255, 1, 4, 0)
        info = bytearray(2048); info[:10] = b'SUPERVCD\1\0' if svcd else b'VIDEO_CD\2\0'
        info[44:48] = struct.pack('>I', len(psd)); info[48:51] = msf(300); info[51] = 8
        e = bytearray(2048); e[:8] = b'ENTRYSVD' if svcd else b'ENTRYVCD'; e[10:12] = struct.pack('>H', len(ent))
        for i, (t, p) in enumerate(ent): e[12 + 4 * i:16 + 4 * i] = bytes((bcd(t),)) + msf(p)
        s[150], s[151] = bytes(info), bytes(e)
        if psd: s[184] = psd
        if svcd:
            at = []
            for _, a, n in films:
                x = a
                while x < a + n:
                    at.append(x); x += 75 if x < a + n // 2 else 40

            def d(*names):
                b = b''
                for n, l, z in names:
                    r = bytearray(33 + len(n) + (1 - len(n) % 2))
                    r[0] = len(r); r[2:6] = struct.pack('<I', l); r[10:14] = struct.pack('<I', z); r[32] = len(n); r[33:33 + len(n)] = n
                    b += r
                return b
            x = b'SEARCHSV\1\0' + struct.pack('>HB', len(at), 1) + b''.join(map(msf, at))
            s[16] = (b'\1CD001' + bytes(150) + d((b'\0', 18, 2048))).ljust(2048, b'\0')
            s[18], s[21], s[230] = d((b'\0', 18, 2048), (b'SVCD', 21, 2048)), d((b'SEARCH.DAT;1', 230, len(x))), x
    base = 700 if kind == 'lone' else 0              # a track's own file starts somewhere on its disc
    zero = bytes(2324)
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        f.truncate(total * 2352)
        for l in range(first):
            f.write((SYNC + msf(base + l) + b'\2' + b'\0\0\x08\0' * 2 + s.get(l, zero)).ljust(2352, b'\0'))
        i = 0
        for l in range(first, total):
            while i + 1 < len(films) and l >= films[i + 1][1]: i += 1
            t, a, n = films[i]
            inside = a <= l < a + n
            sub = (bytes((1, 1, 0x74 if l in trig else 0x64, 0)) if inside else b'\0\0\x20\0') * 2
            f.write((SYNC + msf(base + l) + b'\2' + sub + (packet(l, l - a) if inside else zero)).ljust(2352, b'\0'))
    open(os.path.join(out, 'script.txt'), 'w').write(KEYS[kind])


def check(where, kind, log, es):
    slow, kind = kind == 'slow', 'lone' if kind == 'slow' else kind
    d = Disc(os.path.join(where, 'disc.bin'))
    films = sorted((a, e) for a, e in d.films.values()) if kind != 'lone' else [(0, d.n - 1)]
    es = open(es, 'rb').read()
    ups = {int(l.split()[0]) + i for l in open(os.path.join(where, 'script.txt')) if ' U ' in l for i in (0, 1)}
    ev = []
    for l in open(log):
        w = l.split(); ev.append((w[0], *map(int, w[1:])))
    bad, count = [], {}
    blk = lambda s: s * 2352 // 2048
    sec = lambda b: (b * 2048 + 2351) // 2352        # the first sector to start in a block or after it
    span = lambda l: (films[0][0], films[-1][1]) if kind == 'search' else next(f for f in films if f[0] <= l <= f[1] + 160 or f == films[-1])

    def step(b, rev, k, lo, hi):                     # the next place, in blocks; None: the edge
        while k >= 0:
            if kind == 'search':
                t = d.time(max(x for x in range(b * 2048 // 2352, b * 2048 // 2352 + 3) if blk(x) <= b)) + (-STEP[k] if rev else STEP[k]) * 16
                o = abs(blk(d.place(max(0, t))) - b)
            else: o = STEP[k] * 16 * 689 // 128
            if (b > lo + o) if rev else (b + o + 86 < hi): return b - o if rev else b + o
            k -= 1
        return None
    note = lambda n, t: bad.append('[%s] %s' % (n, t))
    s, holds, was, pauses, n = None, [], None, [], 0
    for i, e in enumerate(ev):
        ends = ev[i + 1:i + 2] and ev[i + 1][0] == 'exit'      # let go while it was being read
        if e[0] == 'enter': s = dict(t=e[1], at=e[2], rev=e[3], segs=[], last=e[2], tl=e[1]); holds.append(s)
        elif e[0] == 'exit': s['exit'] = e; s['tx'] = e[1]; was, s = s, None
        elif e[0] == 'seg':
            n += 1
            _, t, b, tier, o0, o1, clock = e         # when, its first block, the speed, its bytes of the stream, the clock as its picture went through
            if s is None: note('stray', 'a segment outside a hold at %d' % t); continue
            # the entry's seek is in the stream first, and is not a segment
            h = (t - s['t']) / PERIOD
            want = 0 if h < 8 else 1 if h < 18 else 2 if h < 32 else 3
            near = min(abs(h - x) for x in (8, 18, 32)) < .3
            if tier != want and not near: note('tier', 'speed %d after %.1f steps' % (tier, h))
            gap = t - s['tl']
            if gap > PERIOD * (4 if slow else 2) or h < len(s['segs']) + .7: note('pace', 'segment %d, %.1f periods in, %d ticks after the last' % (len(s['segs']) + 1, h, gap))
            f = span(sec(s['last']))
            w = step(s['last'], s['rev'], tier, blk(f[0]), blk(f[1]))
            if w is None or abs(b - w) > 1: note('step', 'speed %d from block %d went to %d, not %s' % (tier, s['last'], b, w))
            s['segs'].append(b); s['last'] = b; s['tl'] = t; s['tier'] = tier
            f = max((x for x in films if x[0] <= sec(b)), key=lambda x: x[0])
            if sec(b) <= f[1] - 25:                 # a picture that is whole before the film's end
                l, want = picture(f[0], sec(b))
                if es[o0:o1] != want and not (ends and want.startswith(es[o0:o1])): note('picture', 'block %d gave %d bytes, not the picture at %d (%d)' % (b, o1 - o0, l, len(want)))
            f = (films[0] if kind == 'search' else f)
            f = max((x for x in films if x[0] <= sec(b)), key=lambda x: x[0])
            c = (d.time(sec(b)) - d.time(f[0])) / 16 if kind == 'search' else (sec(b) - f[0]) / 75
            if not ends and not -1.2 <= clock - c <= 1.2: note('clock', 'reads %d s at %.1f s' % (clock, c))
        elif e[0] == 'seek' and was:                 # the reader lands: at the picture last shown, a little early
            _, t, l = e
            f = span(sec(was['last']))
            if was['rev'] and was['tx'] not in ups and step(was['last'], 1, 0, blk(f[0]), blk(f[1])) is None:
                if l != f[0]: note('edge', 'a rewind past the film\'s start lands at %d, not %d' % (l, f[0]))
            elif not -1 <= sec(was['last']) - l <= 38: note('landing', 'at sector %d, the last picture was from %d' % (l, sec(was['last'])))
            was = None
        elif e[0] == 'seek' and s is not None:
            if s['segs'] or not -1 <= sec(s['at']) - e[2] <= 38: note('entry', 'the entry seek is at %d, the film was at %d' % (e[2], sec(s['at'])))
        elif e[0] == 'pause': pauses.append(e[1:])
        elif e[0] == 'item' and s is not None: note('item', 'an item starts in a hold')
        elif e[0] == 'hud' : note('hud', 'the status line is up in the disc\'s own pause')
        count[e[0]] = count.get(e[0], 0) + 1
    items = [e[2] for e in ev if e[0] == 'item']
    if kind == 'menus':
        k = lambda p: p * 2048 / 90000 * 1000        # the marks' unit, in ms
        want = [(1, 225), (0, 225), (1, 600), (0, 600)]
        if len(pauses) != 4: note('pauses', 'there were %d changes, not 4: %s' % (len(pauses), pauses))
        else:
            for (on, at, shown), (w, q) in zip(pauses, want):
                if on >> 0 != w: note('pauses', 'out of turn')
                p = pts_of(q) >> 11
                if not 0 <= shown - p <= 3: note('when', 'the pause for %d is at %d' % (p, shown))
            if abs(pauses[1][1] - pauses[0][1] - 200) > 4: note('length', '%d ticks, not 200' % (pauses[1][1] - pauses[0][1]))
            if not 1149 <= pauses[3][1] <= 1152: note('viewer', 'the second pause ended at %d' % pauses[3][1])
        if items != [450, 72600, 75750]: note('items', 'started at %s' % items)
        want = 5
    else: want = 2
    if kind == 'menus' and len(holds) == 5:
        if len(holds[2]['segs']) and holds[2]['tx'] > 2233: note('key', 'the hold went on after Next, to %d' % holds[2]['tx'])
        if holds[0]['tier'] != 3: note('few', 'the long hold never reached the last speed')
        if sec(holds[4]['last']) < 75600 - 5 * 75 - 80: note('edge', 'film 3 left at sector %d' % sec(holds[4]['last']))
    if kind != 'menus' and len(holds) == 2:
        if holds[1].get('exit') and holds[1]['last'] > blk(films[0][0]) + 4 * 689 // 8 + 2 and kind == 'lone': note('edge', 'the rewind stops at %d' % holds[1]['last'])
    if any('exit' not in h for h in holds): note('stuck', 'a hold never ended')
    if len(holds) != want: note('holds', '%d, not %d' % (len(holds), want))
    if n < (5 if slow else 12): note('few', '%d segments' % n)
    if count.get('end') != 1: note('end', 'the run was cut short')
    print('\n'.join(bad) or 'vcd_trick %s: PASS (%d holds, %d segments, %d pauses)' % ('slow' if slow else kind, len(holds), n, len(pauses) // 2))
    return bool(bad)


if __name__ == '__main__':
    a = sys.argv
    if a[1:2] == ['make'] and len(a) == 4: make(a[2], a[3])
    elif a[1:2] == ['check'] and len(a) == 6: sys.exit(check(a[2], a[3], a[4], a[5]))
    else: sys.exit(__doc__)
