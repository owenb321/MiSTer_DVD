#!/usr/bin/env python3
"""vcd_sub.py -- SVCD (OGT) and CVD subtitles: write them, read them, judge the firmware's DVD units.

    vcd_sub.py make <seed> <script>          a random run of units for bench/dvd/vcd_sub_host.cpp
    vcd_sub.py check <script> <host's out>   every unit that must be there, pixel for pixel
    vcd_sub.py disc <ogt|cvd> <dir>          a small raw image with subtitles (bench/dvd/vcd_sub_tb.sv)
    vcd_sub.py disccheck <dir> <log>         that bench's log

The reference reader `ogt` is the SVCD specification's syntax tables (1.0, V.5) line by line, `cvd` VLC's
cvdsub.c; neither is the writer run backwards: `make` refuses a unit the two disagree on. DVD units are read by tools/spu_ref.py."""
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


# ---- readers. OGT: the SVCD specification 1.0, V.5; CVD: after VLC. Colours are (Y, Cb, Cr, opacity)
def ogt(u):
    """a page: x y w h pal, dur, hl [(x, y, w, h, pal)], img; None where the page has none"""
    size, b = struct.unpack('>H', u[:2])[0], Bits(u); b.get(16)
    assert size == len(u) and size % 4 == 0
    kind, dur, page, disp, h1, h2 = b.get(4), b.get(1), b.get(1), b.get(1), b.get(1), b.get(1); b.get(7)
    assert kind == 2
    d = dict(dur=b.get(32) if dur else 0, x=None, y=None, w=None, h=None, pal=None, hl=[], img=None)
    area = lambda: ([b.get(16) for _ in range(4)], [tuple(b.get(8) for _ in range(4)) for _ in range(4)])
    if page: (d['x'], d['y'], d['w'], d['h']), d['pal'] = area()
    for f in (h1, h2):
        if f: a, p = area(); d['hl'].append((*a, p))
    if disp:
        b.get(1); shift = b.get(3); b.get(4)
        if shift: b.get(32)
        top = b.get(16); at = b.p // 8
        img = [[0] * d['w'] for _ in range(d['h'])]
        for f in (0, 1):
            b.p = (at + f * top) * 8
            for r in range(f, d['h'], 2):
                c = 0
                while c < d['w']:
                    v = b.get(2)
                    if v: img[r][c] = v; c += 1
                    else: c += b.get(2) + 1
                b.align()
        d['img'] = img
    return d


def cvd(u):
    meta = struct.unpack('>H', u[2:4])[0]
    d = dict(dur=0, x=0, y=0); pal = [[0, 0, 0, 0] for _ in range(4)]; end = (0, 0); o2 = None
    for i in range(meta, len(u) - 3, 4):
        t, a, b, c = u[i:i + 4]
        xy = ((a & 15) << 6 | b >> 2, (b & 3) << 8 | c)
        if t == 4: d['dur'] = a << 16 | b << 8 | c
        elif t == 0x17: d['x'], d['y'] = xy
        elif t == 0x1f: end = xy
        elif 0x24 <= t <= 0x27: pal[t - 0x24][:3] = [a, b, c]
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
    return dict(d, w=w, h=h, pal=[tuple(p) for p in pal], img=img, hl=[])


# ---- writers
class Out:
    def __init__(self): self.s = ''
    def put(self, v, n): self.s += format(v, '0%db' % n)
    def align(self): self.s += '0' * (-len(self.s) % 8)
    def bytes(self): return int(self.s, 2).to_bytes(len(self.s) // 8, 'big') if self.s else b''


def lines(r, img):
    f = []
    for k in (0, 1):
        o = Out()
        for row in img[k::2]:
            c = 0; w = len(row)
            while c < w:
                if row[c]: o.put(row[c], 2); c += 1; continue
                n = 1
                while n < 4 and c + n < w and not row[c + n]: n += 1
                n = r.randint(1, n) if r.random() < .1 else n
                o.put(n - 1, 4); c += n
            o.align()
        f.append(o.bytes() + b'\0' * (len(o.bytes()) & 1))
    return f


def w_ogt(r, area, pal, img, dur, hl=(), flag=0):
    """area, pal: None for a page without; flag: the clear bit and the scroll, V.5.5"""
    b = struct.pack('>BB', 0x20 | 8 * bool(dur) | 4 * bool(area) | 2 * bool(img) | (len(hl) > 0), 0x80 * (len(hl) > 1))
    if dur: b += struct.pack('>I', dur)
    if area: b += struct.pack('>4H', *area) + bytes(v for p in pal for v in p)
    for h in hl: b += struct.pack('>4H', *h[:4]) + bytes(v for p in h[4] for v in p)
    if img:
        f = lines(r, img)
        if len(f[0]) + len(f[1]) > 65000: return b'\0' * 70000
        b += bytes([flag]) + (b'\0\0\1\0' if flag & 0x70 else b'') + struct.pack('>H', len(f[0])) + f[0] + f[1]
    b += b'\0' * (-(len(b) + 2) % 4)
    return struct.pack('>H', len(b) + 2) + b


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
    m += [bytes([0x24 + k, p[0], p[1], p[2]]) for k, p in enumerate(pal)]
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


def packets(r, kind, unit, stream, page):
    size = r.choice([z for z in (40, 700, 2280, 2000) if len(unit) < 120 * (z - 4)]); out = []; n = 0
    at = 0
    while at < len(unit):
        part = unit[at:at + size - 4 * (kind == 'ogt')]; at += len(part)
        if kind == 'ogt': part = bytes([stream, n | (0x80 if at >= len(unit) else 0)]) + struct.pack('>H', page & 65535) + part
        out.append(part); n += 1
    return out


colours = lambda r, kind: [(r.randrange(16, 236), r.randrange(16, 240), r.randrange(16, 240), r.randrange(16) << 4 | (r.randrange(16) if kind == 'ogt' else 0)) for _ in range(4)]


def areas(r, w, h):
    """none, one, or two highlighted areas, the second below the first"""
    n = min(r.choice((0, 1, 1, 2)), h); out = []; top = 0
    for k in range(n):
        a = r.randrange(w); y = r.randrange(top, h - (n - 1 - k)); t = r.randint(1, h - (n - 1 - k) - y); top = y + t
        out.append((a, y, r.randint(1, w - a), t, colours(r, 'ogt')))
    return out


class Screen:
    """what the pages amount to, in order: the pictures shown and the areas lit. A page is on the screen until the
    next one; without a picture it changes the one of the same number, or else takes the old one away"""
    def __init__(self): self.now = None; self.steps = []; self.lost = 0

    def page(self, d, number, pts):
        old = self.now
        if d['img'] is not None:
            if size_dvd(clip(d['img'], d['x'], d['y'])) > 53248 - 60:      # no DVD unit can hold it: left out, and said so
                self.lost += 1; self.now = None; return
            new = dict(d, number=number) if d['x'] < 720 and d['y'] < 576 else None
        elif old and old['number'] == number and (d['pal'] or d['hl'] or d['dur']):
            new = dict(old, dur=d['dur'], hl=d['hl'])
            if d['pal']: new.update(x=d['x'], y=d['y'], pal=d['pal'])
        else:
            new = None
        lit = [(x + new['x'], y + new['y'], w, h, p) for x, y, w, h, p in new['hl']] if new else []
        only = new and d['img'] is None and not d['pal'] and not d['dur'] >> 10 and not old['dur'] >> 10
        self.now = new
        self.steps.append(dict(pts=pts, lit=lit, show=None if only else new or 'nothing'))


def clip(img, x, y): return [row[:max(0, 720 - x)] for row in img[:max(0, 576 - y)]]


def make(seed, path):
    r = random.Random(seed); kind = r.choice(('ogt', 'ogt', 'cvd')); how = {0: 'noise', 3: 'tight', 5: 'many'}.get(seed % 10)
    if how: kind = 'ogt'
    f = open(path, 'w'); scr = Screen(); number = r.choice((0, 250, 65530))
    stream = r.randrange(4); span = 704
    f.write('S %d\nT 1\n' % (stream + 1 + 4 * (kind == 'cvd')))
    clock = r.choice((0, 5000, (1 << 32) - 400000)); f.write('C %d\n' % clock)
    pts = clock + r.randrange(20000, 90000); last = None
    for i in range(18 if how == 'many' else r.randint(3, 9)):
        w, h = r.choice((2, 10, 100, 334, span)), r.choice((2, 8, 40, 42, 90))
        if r.random() < .03: w, h = span, 300
        if how == 'many': w, h = 334, 90
        if how == 'noise' and not i: w, h = 480, 400              # fits its own coding, and no DVD unit
        x = r.randrange(0, span - w + 1) & ~1; y = r.randrange(0, 576 - h) & ~1
        if kind == 'cvd' or r.random() < .1: w -= r.randrange(2); h -= r.randrange(2); x += r.randrange(2)       # CVD's need not be even
        if r.random() < .05: x += 40                                          # over the edge: not allowed, but not fatal
        dur = r.choice((0, 0, 90000, 45000, 300000)); pal = colours(r, kind); what = r.random()
        if how == 'many' or (how == 'noise' and not i): img, what = [[r.randrange(4) for _ in range(w)] for _ in range(h)], 0
        else: img = picture(r, w, h)
        if kind == 'cvd': u = w_cvd(r, x, y, img, pal, dur, r.random() < .7); d = cvd(u) if len(u) < 65536 else None
        else:
            if what < .55 or not last: number += 1; last = (x, y, w, h); u = w_ogt(r, last, pal, img, dur, areas(r, w, h), r.choice((0, 0, 0x80, 0x40, 0xF0)))
            elif what < .9:                                                   # colours, a new place, or areas for the same picture
                n = number if r.random() < .85 else number + 1                # ...or for one that never came
                x, y, w, h = last; new = r.random() < .5
                if new and r.random() < .4 and x + w < 690: last = (x + 10, max(0, y - 6), w, h)
                u = w_ogt(r, last if new else None, pal, None, r.choice((0, dur)), areas(r, w, h)); number = n
            else: number += 1; u = w_ogt(r, None, None, None, r.choice((0, dur)))      # an empty page
            d = ogt(u) if len(u) < 65536 else None
        if d is None: continue
        if d['img'] is not None: assert d['img'] == img and (d['x'], d['y'], d['dur']) == (x, y, dur) and [tuple(p) for p in d['pal']] == pal, 'writer and reader disagree'
        ps = packets(r, kind, u, stream, number); lost = r.random() < .15 and len(ps) > 2
        if lost: del ps[r.randrange(1, len(ps) - (kind == 'cvd'))]           # a hole: the unit must go
        for n, p in enumerate(ps):
            if kind == 'ogt' and r.random() < .1:                             # another language in between
                f.write('P %d %s\n' % (pts, (bytes([(stream + 1) & 3, 0x80, 0, 9]) + b'\0' * 20).hex()))
            f.write('P %d %s\n' % (-1 if n else pts, p.hex()))
        if not lost: scr.page(d, number & 65535 if kind == 'ogt' else -i - 1, pts)
        step = 6000 if how == 'tight' else r.randrange(20000, 200000)
        to = pts - 25000 * (how == 'tight')                                  # tight: several units wait at once
        for c in range(clock, to, 2000): f.write('C %d\nT %d\n' % (c, 40 + 2000 * (how == 'tight')))
        f.write('C %d\nT 30000\n' % to); clock = max(clock, to); pts += step
    for c in range(clock, pts, 2000): f.write('C %d\nT 2000\n' % c)
    f.close(); json.dump(dict(steps=scr.steps, lost=scr.lost, early=how in ('tight', 'many')), open(path + '.want', 'w'))


def rgb_off(p, c):
    y, cb, cr = 1.164 * (p[0] - 16), p[1] - 128, p[2] - 128
    rgb = [min(255, max(0, v)) for v in (y + 1.596 * cr, y - .813 * cr - .391 * cb, y + 2.018 * cb)]
    return max(abs(a - b) for a, b in zip(rgb, bytes.fromhex(c))) > 4


def lights(bad, want, got, early):
    """got: lines 'light clock <c> <on> {<x1> <x2> <y1> <y2> <contrasts> <4 x RRGGBB>} x 2'. Written only when there is
    an area, or was one"""
    exp = []; on = False
    while got and got[0][3] == '0': got = got[1:]        # switched on: nothing lit is made sure of
    for s in want:
        if s['lit'] or on: exp.append(s)
        on = bool(s['lit'])
    if len(exp) != len(got): bad.append('%d changes of the areas, want %d' % (len(got), len(exp)))
    for s, g in zip(exp, got):
        if int(g[3]) != bool(s['lit']): bad.append('areas on or off'); continue
        if not early and not -2048 <= int(g[2]) - s['pts'] <= 4400: bad.append('areas %d after their time' % (int(g[2]) - s['pts']))
        for k in (0, 1):
            q = g[4 + 9 * k:13 + 9 * k]
            if k >= len(s['lit']):
                if k and s['lit'] and q[0] != '-': bad.append('a second area')
                continue
            x, y, w, h, pal = s['lit'][k]
            if q[0] == '-' or [int(v) for v in q[:4]] != [x, min(x + w, 720) - 1, y, min(y + h, 576) - 1]: bad.append('area %d is %s, not %s' % (k, q[:4], (x, y, w, h))); continue
            if [int(c, 16) for c in q[4][::-1]] != [p[3] >> 4 for p in pal]: bad.append('area contrast')
            if any(rgb_off(p, c) for p, c in zip(pal, q[5:9])): bad.append('area colour')


def check(path, out):
    want = json.load(open(path + '.want')); bad = []; got = []; lit = []; tail = ''
    for l in open(out):
        if l.startswith('unit'): got.append(l.split())
        elif l.startswith('light'): lit.append(l.split())
        elif l.startswith('fault'): tail = l.strip()
        else: bad.append('host: ' + l.strip())
    exp = [s for s in want['steps'] if s['show']]
    if len(exp) != len(got): bad.append('%d units, want %d' % (len(got), len(exp)))
    for e, g in zip(exp, got):
        d = e['show']
        if int(g[2]) != e['pts']: bad.append('the unit at %d is missing' % e['pts']); break
        u = bytes.fromhex(g[10]); s = spu_ref.decode_spu(u, 0)
        if s['spdsz'] != len(u): bad.append('length')
        if not 0 <= e['pts'] - int(g[4]) <= 5 * 2048: bad.append('sent %d before its time' % (e['pts'] - int(g[4])))
        if d == 'nothing':
            if s['contrast'] != [0] * 4 or s['hide_tick'] is not None: bad.append('not empty')
            continue
        img = clip(d['img'], d['x'], d['y'])
        if tuple(s['darea']) != (d['x'], d['x'] + len(img[0]) - 1, d['y'], d['y'] + len(img) - 1): bad.append('area %s' % (s['darea'],))
        elif s['bitmap'] != img: bad.append('pixels at %d' % e['pts'])
        if s['contrast'] != [p[3] >> 4 for p in d['pal']]: bad.append('contrast')
        ticks = min(d['dur'] >> 10, 65535)
        if s['show_tick'] != 0 or s['hide_tick'] != (ticks << 10 if ticks else None): bad.append('times')
        for p, c in zip(d['pal'], g[6:10]):
            if rgb_off(p, c): bad.append('colour %s for %s' % (c, p))
    for p, q in zip(got, got[1:]):          # spu_decode holds one unit: the next one waits for this one's time
        if int(p[2]) >> 11 < int(q[2]) >> 11 and int(q[4]) < int(p[2]) & ~2047: bad.append('sent over the one before')
    lights(bad, want['steps'], lit, want['early'])
    t = tail.split()
    if len(t) < 2 or (int(t[1]) > 0) != (want['lost'] > 0): bad.append('fault says %s, %d left out' % (tail, want['lost']))
    print('ok %d units, %d changes of areas, %d left out, %s' % (len(got), len(lit), want['lost'], tail) if not bad else 'BAD ' + '; '.join(sorted(set(bad))[:4]))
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
    r = random.Random(kind); os.makedirs(out, exist_ok=True); at = {}; scr = Screen()
    def add(sec, stream, unit, pts, page):
        body = [unit[i:i + 2000] for i in range(0, len(unit), 2000)]
        for n, b in enumerate(body):
            if kind == 'ogt': b = bytes([stream, n | 0x80 * (n == len(body) - 1)]) + struct.pack('>H', page) + b
            while sec in at: sec += 1
            at[sec] = pes(0xBD, b'\x70' if kind == 'ogt' else bytes([stream]), b, None if n else pts)
    boxes = [(30, 300, 200, 40), (90, 380, 300, 60), (0, 0, 704, 24), (17, 401, 333, 33)]
    def write(x, y, img, pal, dur, hl=()):
        return w_ogt(r, (x, y, len(img[0]), len(img)), pal, img, dur, hl) if kind == 'ogt' else w_cvd(r, x, y, img, pal, dur)
    pals = [[(16, 128, 128, 0), (235, 128, 128, 240), (16, 128, 128, 192), (110, 90, 200, 128)], [(16, 128, 128, 0), (81, 90, 240, 240), (145, 54, 34, 240), (41, 240, 110, 240)]]
    for s in (2, 1): add(3 * s, s, write(0, 0, [[1] * 8] * 2, pals[0], 900), 500, 1)     # streams 1 and 2 are met; early
    for i, (x, y, w, h) in enumerate(boxes):
        img = [[0] * w for _ in range(h)]
        for _ in range(60):
            a, b, c = r.randrange(w), r.randrange(h), r.randrange(1, 4)
            for yy in range(b, min(h, b + 6)):
                for xx in range(a, min(w, a + r.choice((2, 5, 14)))): img[yy][xx] = c
        pts = 15000 + 9000 * i + 6000 * (i > 1); dur = (2048, 0, 1500, 4096)[i]
        hl = [(4, 2, 100, 20, pals[0]), (0, 30, 150, 30, pals[1])] if i == 1 and kind == 'ogt' else []
        u = write(x, y, img, pals[i & 1], dur, hl)
        add(120 + 14 * i, 1, u, pts, i + 2)
        add(121 + 14 * i, 2, write(5, 5, [[2] * 40] * 8, pals[0], 0), pts, i + 2)           # the other language
        scr.page(ogt(u) if kind == 'ogt' else cvd(u), i + 2, pts)
        if hl:                                                                # the verse goes on: the areas grow, then its colours change
            for n, u in enumerate((w_ogt(r, None, None, None, 0, [(4, 2, 180, 20, pals[0]), hl[1]]), w_ogt(r, (x, y, w, h), pals[0], None, 0))):
                add(130 + 14 * i + n, 1, u, pts + 3000 + 2500 * n, i + 2); scr.page(ogt(u), i + 2, pts + 3000 + 2500 * n)
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        for l in range(900):
            a = l + 150; m = bytes((bcd(a // 4500), bcd(a // 75 % 60), bcd(a % 75)))
            scr_ = l * 13
            pack = b'\0\0\1\xba' + bytes([0x44 | scr_ >> 27 & 0x38 | scr_ >> 28 & 3, scr_ >> 20 & 255, scr_ >> 12 & 0xf8 | 4 | scr_ >> 13 & 3, scr_ >> 5 & 255, scr_ << 3 & 0xf8 | 4, 1, 1, 0x89, 0xc3, 0xf8])
            p = pack + at.get(l, b''); p += b'\0\0\1\xbe' + struct.pack('>H', 2324 - len(p) - 6) + b'\xff' * (2324 - len(p) - 6)
            f.write((SYNC + m + b'\2' + b'\1\1\x62\x0f' * 2 + p).ljust(2352, b'\0'))
    json.dump(scr.steps, open(os.path.join(out, 'want'), 'w'))


def disccheck(where, log):
    """what fails, by name: [popup] [units] [area] [pixels] [times] [colour] [light] [pass]"""
    steps = json.load(open(os.path.join(where, 'want'))); want = [dict(s['show'], pts=s['pts']) for s in steps if s['show']]
    L = open(log).read().split('\n'); bad = set(); units = []; pops = []; lit = []
    for l in L:
        if l.startswith('unit'): units.append((l.split(), []))
        elif l.startswith('popup'): pops.append(''.join(l.split()[1:]))
        elif l.startswith('light'): lit.append(l.split())
        elif l[:1].isdigit(): units[-1][1].append([int(c) for c in l])
        elif l.startswith('end') and int(l.split()[2]) > 17000: bad.add('pass')
    if [p for p in pops if p] != ['SUBOFF', 'SUB1/2']: bad.add('popup')
    if len(units) != len(want): bad.add('units')
    for (u, bmp), d in zip(units, want):
        img = d['img']
        if [int(v) for v in u[8:12]] != [d['x'], d['x'] + len(img[0]) - 1, d['y'], d['y'] + len(img) - 1]: bad.add('area')
        elif bmp != img: bad.add('pixels')
        t = d['dur'] >> 10
        if not d['pts'] - 400 <= int(u[4]) <= d['pts'] or int(u[6]) != ((d['pts'] + (t << 10)) if t else (1 << 33) - 1) or int(u[2]) > d['pts'] + 400: bad.add('times')
        if [int(v) for v in u[13:17]] != [p[3] >> 4 for p in d['pal']] or any(rgb_off(p, c) for p, c in zip(d['pal'], u[18:22])): bad.add('colour')
    why = []; lights(why, steps, lit, False)
    if why: bad.add('light')
    print('vcd_sub: PASS, %d units, %d changes of areas, %s' % (len(units), len(lit), next((l for l in L if l.startswith('end')), '')) if not bad else '\n'.join('[%s]' % b for b in sorted(bad)))
    return bool(bad)


if __name__ == '__main__':
    if sys.argv[1] == 'make': make(int(sys.argv[2]), sys.argv[3])
    elif sys.argv[1] == 'check': sys.exit(check(sys.argv[2], sys.argv[3]))
    elif sys.argv[1] == 'disc': disc(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == 'disccheck': sys.exit(disccheck(sys.argv[2], sys.argv[3]))
