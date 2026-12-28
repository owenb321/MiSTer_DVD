#!/usr/bin/env python3
"""vcd_sub.py -- SVCD (OGT) and CVD subtitles: write them, read them, judge the firmware's DVD units.

    vcd_sub.py make <seed> <script>          a random run of units for bench/dvd/vcd_sub_host.cpp
    vcd_sub.py check <script> <host's out>   every unit that must be there, pixel for pixel
    vcd_sub.py disc <ogt|cvd> <dir>          a small raw image with subtitles (bench/dvd/vcd_sub_tb.sv)
    vcd_sub.py disccheck <dir> <log>         that bench's log

The reference reader (`ogt`, `cvd` below) follows VLC's svcdsub.c / cvdsub.c step by step, and is not
the writer run backwards: `make` refuses a unit the two disagree on. DVD units are read by tools/spu_ref.py."""
import json, os, random, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import spu_ref


class Bits:
    def __init__(self, b): self.b, self.p = b, 0
    def get(self, n):
        v = 0
        for _ in range(n):
            byte = self.b[self.p >> 3] if self.p >> 3 < len(self.b) else 0
            v = v << 1 | byte >> (7 - (self.p & 7)) & 1
            self.p += 1
        return v
    def align(self): self.p = (self.p + 7) & ~7


# ---- readers, after VLC
def ogt(u):
    p = 4
    dur = 0
    if u[2] & 8: dur = struct.unpack('>I', u[4:8])[0]; p = 8
    x, y, w, h = struct.unpack('>4H', u[p:p + 8]); p += 8
    pal = [tuple(u[p + 4 * i:p + 4 * i + 4]) for i in range(4)]; p += 16      # Y Cr Cb T
    p += 5 if u[p] else 1
    o2 = struct.unpack('>H', u[p:p + 2])[0]; p += 2
    img = [[0] * w for _ in range(h)]
    for f in (0, 1):
        b = Bits(u[p + (o2 if f else 0):])
        for r in range(f, h, 2):
            c = 0
            while c < w:
                v = b.get(2)
                if v == 0:
                    n = min(b.get(2), w - c - 1)
                    c += n + 1
                    continue
                img[r][c] = v; c += 1
            b.align()
    return dict(x=x, y=y, w=w, h=h, dur=dur, pal=pal, img=img)


def cvd(u):
    meta = struct.unpack('>H', u[2:4])[0]
    d = dict(dur=0, x=0, y=0); pal = [[0, 0, 0, 0] for _ in range(4)]; end = (0, 0); o2 = None
    for i in range(meta, len(u) - 3, 4):
        t, a, b, c = u[i:i + 4]
        xy = ((a & 15) << 6 | b >> 2, (b & 3) << 8 | c)
        if t == 4: d['dur'] = a << 16 | b << 8 | c
        elif t == 0x17: d['x'], d['y'] = xy
        elif t == 0x1f: end = xy
        elif 0x24 <= t <= 0x27: pal[t - 0x24][:3] = [a, c, b]                    # Y Cb Cr -> Y Cr Cb
        elif t == 0x37:
            for k, v in enumerate((c & 15, c >> 4, b & 15, b >> 4)): pal[k][3] = v << 4
        elif t == 0x4f: o2 = b << 8 | c
    w, h = end[0] - d['x'] + 1, end[1] - d['y'] + 1
    img = [[0] * w for _ in range(h)]
    b = Bits(u[4:])
    for f in (0, 1):
        if f and o2 is not None: b = Bits(u[o2:])
        for r in range(f, h, 2):
            c = 0
            while c < w:
                v = b.get(4)
                n, col = v >> 2, v & 3
                if v == 0: col, n = b.get(4) & 3, w
                for _ in range(min(n, w - c)): img[r][c] = col; c += 1
            b.align()
    return dict(d, w=w, h=h, pal=[tuple(p) for p in pal], img=img)


# ---- writers
class Out:
    def __init__(self): self.s = ''
    def put(self, v, n): self.s += format(v, '0%db' % n)
    def align(self): self.s += '0' * (-len(self.s) % 8)
    def bytes(self): return int(self.s, 2).to_bytes(len(self.s) // 8, 'big') if self.s else b''


def w_ogt(r, x, y, img, pal, dur, cmd=0):
    h, w = len(img), len(img[0]); f = []
    for k in (0, 1):
        o = Out()
        for row in img[k::2]:
            c = 0
            while c < w:
                if row[c]: o.put(row[c], 2); c += 1; continue
                n = 1
                while n < 4 and c + n < w and not row[c + n]: n += 1
                n = r.randint(1, n) if r.random() < .1 else n
                o.put(n - 1, 4); c += n
            o.align()
        f.append(o.bytes())
    f[0] += b'\0' * (len(f[0]) & 1)
    b = struct.pack('>BB', 8 if dur else 0, 0) + (struct.pack('>I', dur) if dur else b'')
    b += struct.pack('>4H', x, y, w, h) + bytes(v for p in pal for v in p) + (bytes([cmd]) + b'\0\0\1\0' if cmd else b'\0')
    if len(f[0]) + len(f[1]) > 65000: return b'\0' * 70000
    b += struct.pack('>H', len(f[0])) + f[0] + f[1] + b'\0'
    b += b'\0' * (-(len(b) + 2) % 4)
    return struct.pack('>H', (len(b) + 2) & 65535) + b


def w_cvd(r, x, y, img, pal, dur, o2=True):
    h, w = len(img), len(img[0]); f = []
    for k in (0, 1):
        o = Out()
        for row in img[k::2]:
            c = 0
            while c < w:
                n = 1
                while c + n < w and row[c + n] == row[c]: n += 1
                if c + n == w and n > 3: o.put(row[c], 8); break
                n = min(n, 3); o.put(n << 2 | row[c], 4); c += n
            o.align()
        f.append(o.bytes())
    xy = lambda t, a, b: bytes([t, 0x80 | a >> 6, (a & 63) << 2 | b >> 8, b & 255])
    m = [bytes([4]) + dur.to_bytes(3, 'big') if dur else b'', xy(0x17, x, y), xy(0x1f, x + w - 1, y + h - 1), b'\x0c\0\0\0',
         bytes([0x37, 0, pal[3][3] >> 4 << 4 | pal[2][3] >> 4, pal[1][3] >> 4 << 4 | pal[0][3] >> 4])]
    m += [bytes([0x24 + k, p[0], p[2], p[1]]) for k, p in enumerate(pal)]
    m += [bytes([0x2c + k, 1, 2, 3]) for k in range(4)] + [b'\x47\0\0\4']
    if o2: m.append(b'\x4f\0' + struct.pack('>H', 4 + len(f[0])))
    r.shuffle(m)
    b = f[0] + f[1]; m = b''.join(m)
    if len(b) + len(m) > 65000: return b'\0' * 70000
    return struct.pack('>HH', len(b) + len(m), 4 + len(b)) + b + m


def picture(r, w, h):
    """text-like, blocks, noise, or empty"""
    k = r.random(); img = [[0] * w for _ in range(h)]
    if k < .15:
        return [[r.randrange(4) for _ in range(w)] for _ in range(h)]
    if k < .9:
        for _ in range(r.randint(1, 40)):
            a, b, c = r.randrange(w), r.randrange(h), r.randrange(4)
            for yy in range(b, min(h, b + r.choice((1, 2, 9, 30)))):
                for xx in range(a, min(w, a + r.choice((1, 2, 3, 5, 14, 70, 300)))): img[yy][xx] = c
    return img


def packets(r, kind, unit, stream, img):
    size = r.choice([z for z in (40, 700, 2279, 2000) if len(unit) < 120 * (z - 4)]); out = []; n = 0
    at = 0
    while at < len(unit):
        part = unit[at:at + size - 4 * (kind == 'ogt')]; at += len(part)
        if kind == 'ogt': part = bytes([stream, n | (0x80 if at >= len(unit) else 0)]) + struct.pack('>H', img) + part
        out.append(part); n += 1
    return out


def make(seed, path):
    r = random.Random(seed); kind = r.choice(('ogt', 'ogt', 'cvd')); how = {0: 'noise', 3: 'tight', 5: 'many'}.get(seed % 10)
    if how: kind = 'ogt'
    f = open(path, 'w'); want = []
    stream = r.randrange(4); wide = r.choice((480, 480, 704, 352)) if kind == 'ogt' else r.choice((352, 352, 704))
    span = 704 if kind == 'cvd' else wide
    f.write('W %d\nS %d\nT 1\n' % (wide, stream + 1 + 4 * (kind == 'cvd')))
    clock = r.choice((0, 5000, (1 << 32) - 400000)); f.write('C %d\n' % clock)
    pts = clock + r.randrange(20000, 90000)
    for i in range(18 if how == 'many' else r.randint(2, 7)):
        w, h = r.choice((2, 9, 100, 333, span)), r.choice((1, 2, 7, 40, 41, 90))
        if r.random() < .03: w, h = span, 300
        if how == 'many': w, h = 333, 90
        if how == 'noise' and not i: w, h = span, 400
        w = min(w, span); x = r.randrange(0, span - w + 1); y = r.randrange(0, 480 - h)
        if r.random() < .1: x += 40                                          # over the edge
        if kind == 'cvd' and x + w > 1023: x = 0
        img = [[r.randrange(4) for _ in range(w)] for _ in range(h)] if (how == 'noise' and not i) or how == 'many' else picture(r, w, h); dur = r.choice((0, 90000, 45000, 300000))
        pal = [(r.randrange(16, 236), r.randrange(16, 240), r.randrange(16, 240), r.randrange(16) << 4 | (r.randrange(16) if kind == 'ogt' else 0)) for _ in range(4)]
        u = w_ogt(r, x, y, img, pal, dur, r.choice((0, 0, 0x40))) if kind == 'ogt' else w_cvd(r, x, y, img, pal, dur, r.random() < .7)
        if len(u) > 65535: continue
        d = ogt(u) if kind == 'ogt' else cvd(u)
        assert d['img'] == img and (d['x'], d['y'], d['dur']) == (x, y, dur) and [tuple(p) for p in d['pal']] == pal, 'writer and reader disagree'
        ps = packets(r, kind, u, stream, i); lost = r.random() < .15 and len(ps) > 2
        if lost: del ps[r.randrange(1, len(ps) - (kind == 'cvd'))]           # a hole: the unit must go
        for n, p in enumerate(ps):
            if kind == 'ogt' and r.random() < .1:                             # another language in between
                f.write('P %d %s\n' % (pts, (bytes([(stream + 1) & 3, 0x80, 0, 9]) + b'\0' * 20).hex()))
            f.write('P %d %s\n' % (-1 if n else pts, p.hex()))
        if not lost: want.append(dict(d, pts=pts, half=kind == 'cvd' and x + w > wide))
        if lost and kind == 'cvd': want.append(None)                         # the next PTS restarts; nothing shown
        step = 6000 if how == 'tight' else r.randrange(20000, 200000)
        to = pts - 25000 * (how == 'tight')                                  # tight: several units wait at once
        for c in range(clock, to, 2000): f.write('C %d\nT %d\n' % (c, 40 + 2000 * (how == 'tight')))
        f.write('C %d\nT 30000\n' % to); clock = max(clock, to); pts += step
    for c in range(clock, pts, 2000): f.write('C %d\nT 2000\n' % c)
    f.close(); json.dump([w for w in want if w], open(path + '.want', 'w'))


def check(path, out):
    want = json.load(open(path + '.want')); bad = []; got = []; wmax = 0; tail = ''
    for l in open(out):
        if l.startswith('unit'): got.append(l.split())
        elif l.startswith('fault'): tail = l.strip()
        else: bad.append('host: ' + l.strip())
    exp = []
    big = 0
    for d in want:
        W, H = d['w'], d['h']; ox = d['x'] >> 1 if d['half'] else d['x']
        rows = [row[(d['x'] & 0)::2] if d['half'] else row for row in d['img']]
        ow = min(len(rows[0]), 720 - ox); oh = min(H, 576 - d['y'])
        exp.append(dict(area=(ox, ox + ow - 1, d['y'], d['y'] + oh - 1), img=[q[:ow] for q in rows[:oh]], d=d))
    gi = 0
    for e in exp:
        g = got[gi] if gi < len(got) else None
        if g is None or int(g[2]) != e['d']['pts']:
            # left out: only right when it cannot fit in a DVD unit
            if size_dvd(e['img']) > 53248 - 60: big += 1; continue
            bad.append('the unit at %d is missing' % e['d']['pts']); continue
        gi += 1
        u = bytes.fromhex(g[10]); s = spu_ref.decode_spu(u, 0)
        if s['spdsz'] != len(u): bad.append('length')
        if tuple(s['darea']) != tuple(e['area']): bad.append('area %s, not %s' % (s['darea'], e['area']))
        elif s['bitmap'] != e['img']: bad.append('pixels at %d' % e['d']['pts'])
        if s['contrast'] != [p[3] >> 4 for p in e['d']['pal']]: bad.append('contrast')
        ticks = min(e['d']['dur'] >> 10, 65535)
        if s['show_tick'] != 0 or s['hide_tick'] != (ticks << 10 if ticks else None): bad.append('times')
        if not 0 <= e['d']['pts'] - int(g[4]) <= 5 * 2048: bad.append('sent %d before its time' % (e['d']['pts'] - int(g[4])))
        for p, c in zip(e['d']['pal'], g[6:10]):
            y, cr, cb = 1.164 * (p[0] - 16), p[1] - 128, p[2] - 128
            rgb = [min(255, max(0, v)) for v in (y + 1.596 * cr, y - .813 * cr - .391 * cb, y + 2.018 * cb)]
            if max(abs(a - b) for a, b in zip(rgb, bytes.fromhex(c))) > 4: bad.append('colour %s for %s' % (c, p))
    for p, q in zip(got, got[1:]):          # spu_decode holds one unit: the next one waits for this one's time
        if int(p[2]) >> 11 < int(q[2]) >> 11 and int(q[4]) < int(p[2]): bad.append('sent over the one before')
    if gi < len(got): bad.append('%d units too many' % (len(got) - gi))
    t = tail.split()
    if len(t) < 2 or (int(t[1]) > 0) != (big > 0): bad.append('fault says %s, %d left out' % (tail, big))
    print('ok %d units, %d left out, %s' % (gi, big, tail) if not bad else 'BAD ' + '; '.join(sorted(set(bad))[:4]))
    return bool(bad)


def size_dvd(img):
    n = 0
    for row in img:
        k = 0; c = 0
        while c < len(row):
            m = 1
            while c + m < len(row) and row[c + m] == row[c]: m += 1
            c += m
            if c == len(row) and m >= 64: k += 4; break
            while m: q = min(m, 255); m -= q; k += 1 if q < 4 else 2 if q < 16 else 3 if q < 64 else 4
        n += (k + 1) // 2
    return n + 4


# ---- the RTL bench's disc: one pack a sector, no tables
SYNC = b'\0' + b'\xff' * 10 + b'\0'
bcd = lambda v: v // 10 << 4 | v % 10


def pes(sid, sub, body, pts):
    h = b'\x80\x80\x05' + bytes([0x21 | pts >> 29 & 14, pts >> 22 & 255, pts >> 14 & 254 | 1, pts >> 7 & 255, pts << 1 & 254 | 1]) if pts is not None else b'\x80\0\0'
    return b'\0\0\1' + bytes([sid]) + struct.pack('>H', len(h) + len(sub) + len(body)) + h + sub + body


def disc(kind, out):
    r = random.Random(kind); os.makedirs(out, exist_ok=True); at = {}; want = []
    span = 480 if kind == 'ogt' else 704
    def add(sec, stream, unit, pts, img):
        body = [unit[i:i + 2000] for i in range(0, len(unit), 2000)]
        for n, b in enumerate(body):
            if kind == 'ogt': b = bytes([stream, n | 0x80 * (n == len(body) - 1)]) + struct.pack('>H', img) + b
            while sec in at: sec += 1
            at[sec] = pes(0xBD, b'\x70' if kind == 'ogt' else bytes([stream]), b, None if n else pts)
    boxes = [(30, 300, 200, 40), (90, 380, 300, 60), (0, 0, span, 24), (17, 401, 333, 33)]
    write = w_ogt if kind == 'ogt' else w_cvd
    pals = [[(16, 128, 128, 0), (235, 128, 128, 240), (16, 128, 128, 192), (110, 200, 90, 128)], [(16, 128, 128, 0), (81, 240, 90, 240), (145, 34, 54, 240), (41, 110, 240, 240)]]
    for s in (2, 1): add(3 * s, s, write(r, 0, 0, [[1] * 8] * 2, pals[0], 900), 500, 1)     # streams 1 and 2 are met; early
    for i, (x, y, w, h) in enumerate(boxes):
        img = [[0] * w for _ in range(h)]
        for _ in range(60):
            a, b, c = r.randrange(w), r.randrange(h), r.randrange(1, 4)
            for yy in range(b, min(h, b + 6)):
                for xx in range(a, min(w, a + r.choice((2, 5, 14)))): img[yy][xx] = c
        pts = 15000 + 9000 * i; dur = (2048, 0, 1500, 4096)[i]
        add(120 + 14 * i, 1, write(r, x, y, img, pals[i & 1], dur), pts, i + 2)
        add(121 + 14 * i, 2, write(r, 5, 5, [[2] * 40] * 8, pals[0], 0), pts, i + 2)           # the other language
        want.append(dict(pts=pts, dur=dur, x=x, y=y, img=img, pal=pals[i & 1]))
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        for l in range(900):
            a = l + 150; m = bytes((bcd(a // 4500), bcd(a // 75 % 60), bcd(a % 75)))
            scr = l * 13
            pack = b'\0\0\1\xba' + bytes([0x44 | scr >> 27 & 0x38 | scr >> 28 & 3, scr >> 20 & 255, scr >> 12 & 0xf8 | 4 | scr >> 13 & 3, scr >> 5 & 255, scr << 3 & 0xf8 | 4, 1, 1, 0x89, 0xc3, 0xf8])
            p = pack + at.get(l, b''); p += b'\0\0\1\xbe' + struct.pack('>H', 2324 - len(p) - 6) + b'\xff' * (2324 - len(p) - 6)
            f.write((SYNC + m + b'\2' + b'\1\1\x62\x0f' * 2 + p).ljust(2352, b'\0'))
    json.dump(want, open(os.path.join(out, 'want'), 'w'))


def disccheck(where, log):
    """what fails, by name: [popup] [units] [area] [pixels] [times] [colour] [pass]"""
    want = json.load(open(os.path.join(where, 'want'))); kind = 'cvd' if any(len(d['img'][0]) > 480 for d in want) else 'ogt'
    L = open(log).read().split('\n'); bad = set(); units = []; pops = []
    for l in L:
        if l.startswith('unit'): units.append((l.split(), []))
        elif l.startswith('popup'): pops.append(''.join(l.split()[1:]))
        elif l[:1].isdigit(): units[-1][1].append([int(c) for c in l])
        elif l.startswith('end') and int(l.split()[2]) > 17000: bad.add('pass')
    if [p for p in pops if p] != ['SUBOFF', 'SUB1/2']: bad.add('popup')
    if len(units) != len(want): bad.add('units')
    for (u, bmp), d in zip(units, want):
        half = kind == 'cvd'; ox = d['x'] >> half; img = [row[::1 + half] for row in d['img']]
        # a picture 352 wide; what lies inside it anyway is still text for 704
        if half and d['x'] + len(d['img'][0]) <= 352: ox, img = d['x'], d['img']
        if [int(v) for v in u[8:12]] != [ox, ox + len(img[0]) - 1, d['y'], d['y'] + len(img) - 1]: bad.add('area')
        elif bmp != img: bad.add('pixels')
        t = d['dur'] >> 10
        if not d['pts'] - 400 <= int(u[4]) <= d['pts'] or int(u[6]) != ((d['pts'] + (t << 10)) if t else (1 << 33) - 1) or int(u[2]) > d['pts'] + 400: bad.add('times')
        if [int(v) for v in u[13:17]] != [p[3] >> 4 for p in d['pal']]: bad.add('colour')
        for p, c in zip(d['pal'], u[18:22]):
            y, cr, cb = 1.164 * (p[0] - 16), p[1] - 128, p[2] - 128
            rgb = [min(255, max(0, v)) for v in (y + 1.596 * cr, y - .813 * cr - .391 * cb, y + 2.018 * cb)]
            if max(abs(a - b) for a, b in zip(rgb, bytes.fromhex(c))) > 4: bad.add('colour')
    print('vcd_sub: PASS, %d units, %s' % (len(units), next((l for l in L if l.startswith('end')), '')) if not bad else '\n'.join('[%s]' % b for b in sorted(bad)))
    return bool(bad)


if __name__ == '__main__':
    if sys.argv[1] == 'make': make(int(sys.argv[2]), sys.argv[3])
    elif sys.argv[1] == 'check': sys.exit(check(sys.argv[2], sys.argv[3]))
    elif sys.argv[1] == 'disc': disc(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == 'disccheck': sys.exit(disccheck(sys.argv[2], sys.argv[3]))
