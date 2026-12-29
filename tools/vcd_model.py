#!/usr/bin/env python3
"""A second reading of the White Book, to hold dvd/fw/rd_vcd.h and pbc.h against.

    vcd_model.py make <dir> <seed> <variant>   a small random disc: disc.bin, script.txt
    vcd_model.py run <image> [<script>]        the trace bench/dvd/vcd_fw_host.cpp must print
    vcd_model.py script <image> <seed> <path>  a random script for a real image
    vcd_model.py demo <dir>                    a fixed disc and script (bench/dvd/vcd_player_tb.sv)
    vcd_model.py check <dir> <log>             that bench's items and popups against the model
    vcd_model.py clockdisc <dir>               an SVCD whose rate changes, and its script
    vcd_model.py clockcheck <dir> <log>        that bench's clock, jumps and scrubs against SEARCH.DAT

Variants: plain, svcd, nopregap (the rip left the gaps out), audio (a mixed disc: CD audio
after the films), nopsd, extended (PSD_X.VCD), badentries, badpsd (random bytes in the lists),
badinfo, track2 (the films are in another file), unsorted, badsearch (a damaged SEARCH.DAT).
The rules are written from the vcdimager manual and the discs themselves, not from the C."""
import bisect, os, random, struct, sys
from fractions import Fraction as F

SYNC = b'\0' + b'\xff' * 10 + b'\0'
bcd = lambda n: (n // 10) << 4 | n % 10
unbcd = lambda b: (b >> 4) * 10 + (b & 15)


def msf(lsn):
    lsn += 150
    return bytes((bcd(lsn // 4500), bcd(lsn // 75 % 60), bcd(lsn % 75)))


# --------------------------------------------------------------------------- the disc
class Disc:
    def __init__(self, path):
        self.f = open(path, 'rb')
        self.bytes = os.fstat(self.f.fileno()).st_size
        self.n = self.bytes // 2352
        self.ok = self.open()

    def raw(self, s):
        self.f.seek(s * 2352)
        return self.f.read(2352)

    def lsn(self, s):
        """the address a file sector carries, or None"""
        if not 0 <= s < self.n:
            return None
        b = self.raw(s)
        if b[:12] != SYNC or b[15] != 2:
            return None
        return (unbcd(b[12]) * 60 + unbcd(b[13])) * 75 + unbcd(b[14]) - 150

    def find(self, lsn):
        """the file sector carrying an address"""
        lo, hi = 0, self.n              # addresses only rise; a sector without one is past the films
        while lo < hi:
            m = (lo + hi) // 2
            l = self.lsn(m)
            if l is not None and l < lsn:
                lo = m + 1
            else:
                hi = m
        return lo if self.lsn(lo) == lsn else None

    def data(self, lsn):
        s = self.find(lsn)
        return None if s is None else self.raw(s)[24:24 + 2048]

    def read(self, lsn, size):
        out = b''
        for i in range((size + 2047) // 2048):
            d = self.data(lsn + i)
            if d is None:
                return None
            out += d
        return out[:size]

    def lookup(self, lsn, size, name):
        d = self.read(lsn, min(size, 65536)) or b''
        for base in range(0, len(d), 2048):
            p = base
            while p < base + 2048 - 33 and d[p] >= 34 and p + d[p] <= base + 2048:
                r = d[p:p + d[p]]
                if r[33:33 + r[32]].split(b';')[0] == name:
                    return struct.unpack('<I', r[2:6])[0], struct.unpack('<I', r[10:14])[0]
                p += d[p]
        return None

    def open(self):
        if self.lsn(0) is None:
            return False
        i = self.data(150)
        if i is None or not (i[:3] in (b'SUP', b'VID') or i[:2] == b'HQ'):
            return False
        self.svcd = i[:3] != b'VID'
        e = self.data(151)
        if e is None or e[:5] != b'ENTRY':
            return False
        n = struct.unpack('>H', e[10:12])[0]
        if not 1 <= n <= 500:
            return False
        self.entries = []               # (film, file sector)
        for k in range(n):
            t, at = unbcd(e[12 + 4 * k]), e[13 + 4 * k:16 + 4 * k]
            s = self.find((unbcd(at[0]) * 60 + unbcd(at[1])) * 75 + unbcd(at[2]) - 150)
            if s is None or not 2 <= t <= 99:
                return False
            self.entries.append((t, s))
        if self.entries != sorted(self.entries) or [s for _, s in self.entries] != sorted(s for _, s in self.entries):
            return False
        self.films = {}
        order = sorted({t for t, _ in self.entries})
        for k, t in enumerate(order):
            mine = [s for u, s in self.entries if u == t]
            if k + 1 < len(order):
                nxt = min(s for u, s in self.entries if u == order[k + 1])
                want, end = self.lsn(nxt) - 150, nxt - 1    # two seconds of gap before a film
                for s in range(max(nxt - 152, mine[-1]), nxt):
                    if self.lsn(s) is not None and self.lsn(s) < want:
                        end = s
                if self.lsn(end) >= want and nxt - 1 != end:
                    end = nxt - 1
            else:
                end = self.n - 1
                if self.lsn(end) is None:
                    end = next(s for s in range(mine[-1], self.n) if self.lsn(s + 1) is None)
            self.films[t] = (mine[0], end)
        self.seg0 = (unbcd(i[48]) * 60 + unbcd(i[49])) * 75 + unbcd(i[50]) - 150
        nseg = struct.unpack('>H', i[54:56])[0]
        if nseg > 1980:
            nseg = 0
        self.segs = i[56:56 + nseg]
        self.pal = i[30] & 1
        self.unit = i[51] or 8
        self.psd = b''
        size = struct.unpack('>I', i[44:48])[0]
        if size:
            x = None
            if not self.svcd and i[43] & 0x80:
                r = self.data(16)
                if r:
                    r = r[156:190]
                    x = self.lookup(struct.unpack('<I', r[2:6])[0], struct.unpack('<I', r[10:14])[0], b'EXT')
                    x = x and self.lookup(*x, b'PSD_X.VCD')
            for at in ([x] if x else []) + [(184, size)]:
                d = self.read(*at) if 8 <= at[1] <= 512 << 10 else None
                if d and d[0] in (0x10, 0x18, 0x1a):
                    self.psd = d
                    break
        self.points = self.svcd and self.search() or None
        return True

    # ---- an SVCD's times: SEARCH.DAT, spec IV.3.5. Time in 1/16 s over all the films
    def search(self):
        r = self.data(16)
        r = r and r[156:190]
        x = r and self.lookup(struct.unpack('<I', r[2:6])[0], struct.unpack('<I', r[10:14])[0], b'SVCD')
        x = x and self.lookup(*x, b'SEARCH.DAT')
        d = x and self.read(*x)
        if not d or len(d) < 13 or d[:8] != b'SEARCHSV':
            return None
        n, f = struct.unpack('>H', d[10:12])[0], d[12]
        if not 2 <= n <= 32767 or not f or len(d) < 13 + 3 * n:
            return None
        first = {t: self.lsn(self.films[t][0]) for t in self.films}
        at, out = [], []
        for k in range(n):
            p = d[13 + 3 * k:16 + 3 * k]
            if any(b & 15 > 9 for b in p):
                return None
            at.append((unbcd(p[0]) * 60 + unbcd(p[1])) * 75 + unbcd(p[2]) - 150)
        if at != sorted(at):
            return None
        for a in at:
            t = max([t for t in first if first[t] <= a], default=min(first))
            s = a - first[t] + self.films[t][0]
            if s < 0 or a < 0 or s >= self.n:
                return None
            out.append(min(s, self.films[t][1]))         # one in the gap after a film is that film's last
        if out[-1] == out[0] or F((out[-1] - out[0]) * 2, (n - 1) * f) > 170:
            return None                                 # no CD is read that fast
        self.step = 8 * f
        return out

    def average(self):
        p = self.points
        return max(1, (p[-1] - p[0]) // (len(p) - 1))

    def time(self, s):
        p = self.points
        if s <= p[0]:
            return 0
        k = bisect.bisect_right(p, s) - 1
        d = p[k + 1] - p[k] if k + 1 < len(p) else self.average()
        return int(self.step * (k + F(s - p[k], d)))

    def place(self, t):
        p = self.points
        k = min(t // self.step, len(p) - 1)
        d = p[k + 1] - p[k] if k + 1 < len(p) else self.average()
        return p[k] + int(F(t - k * self.step, self.step) * d)

    def times(self):
        """what the clock, a D-pad jump and a scrub ask of the table"""
        if not self.points:
            return ['no times']
        blk = lambda s: s * 2352 // 2048
        o = ['times %d step %d' % (len(self.points), self.step)]
        starts = sorted(a for a, _ in self.films.values())
        ends = [blk(a) for a in starts[1:]] + [(self.n * 2352 + 2047) // 2048]
        x = 12345
        for i in range(300):
            x = x * 1103515245 + 12345 & 0x7fffffff
            f = i % len(starts)
            s, e = blk(starts[f]), ends[f]
            b = s + (x >> 8) % (e - s + 1) if i % 7 else e
            q = max(x for x in range(b * 2048 // 2352, b * 2048 // 2352 + 3) if blk(x) <= b)     # the last to begin in or before b
            t = self.time(q)
            secs = max(0, t - self.time(starts[f])) // 16
            d = (x >> 4) % 4000
            way = []
            for fwd in (1, 0):
                y = blk(self.place(t + d if fwd else max(0, t - d)))
                way.append(max(1, y - b if fwd else b - y))
            o.append('at %d of %d-%d: %d s, %d/16 on %d back %d' % (b, s, e, secs, d, *way))
        return o

    def tables(self):
        if not self.ok:
            return ['no tables fault 0']
        o = ['tables %s entries %d films %d segments %d at %d psd %d unit %d fault 0' % (
            'SVCD' if self.svcd else 'VCD', len(self.entries), len(self.films), len(self.segs), self.seg0 & 0xffffffff, len(self.psd), self.unit)]
        o += ['film %d %d-%d' % (t, *self.films[t]) for t in sorted(self.films)]
        last, rate = None, 0
        for k, (t, s) in enumerate(self.entries):
            if t != last and self.points:       # the film's average, blocks in ten seconds
                a, z = self.films[t]
                d = self.time(z) - self.time(a)
                rate = (z - a) * 2352 // 2048 * 160 // d if d else 0
                rate = rate if rate < 65536 else 0
            o.append('entry %d film %d at %d toc %X %X' % (k, t, s, 1 << 31 | s * 2352 // 2048, (t != last) << 26 | rate << 10 | k))
            last = t
        h = 2166136261
        for b in self.psd:
            h = (h ^ b) * 16777619 & 0xffffffff
        return o + ['psd hash %08X' % h] + self.times()


# --------------------------------------------------------------------------- a list, decoded once
class List:
    def __init__(self, d, ofs):
        p = d.psd + b'\xff' * 0             # reads past the end are "nothing"
        o = self.at = ofs * d.unit
        w = lambda k: struct.unpack('>H', p[o + k:o + k + 2])[0] if o + k + 2 <= len(p) else 0xffff
        b = lambda k: p[o + k] if o + k < len(p) else 0
        kind = b(0)
        self.kind = {0x10: 'play', 0x18: 'select', 0x1a: 'select', 0x1f: 'end'}[kind]
        self.links = {}
        if self.kind == 'play':
            self.items = [w(14 + 2 * k) for k in range(b(1))]
            self.prev, self.next, self.ret, self.dflt, self.tout = w(4), w(6), w(8), 0xffff, 0xffff
            self.time, self.wait, self.apause = w(10), b(12), b(13)
        elif self.kind == 'select':
            self.base, n = b(3), b(2)
            self.links = {self.base + k: w(20 + 2 * k) for k in range(n)}
            self.prev, self.next, self.ret, self.dflt, self.tout = w(6), w(8), w(10), w(12), w(14)
            self.areas = {}
            if kind == 0x1a or (d.svcd and b(1) & 1):       # after the numbers: 4 links' boxes, then theirs
                for k in range(n):
                    q = p[o + 20 + 2 * n + 16 + 4 * k:][:4]
                    if len(q) == 4 and q[2] > q[0] and q[3] > q[1]:
                        self.areas[self.base + k] = tuple(q)
            self.wait, self.loop, self.delayed, self.items = b(16), b(17) & 127, b(17) >> 7, [w(18)]
        else:
            self.items = [w(2)]


def wait_ticks(b):
    return None if b == 255 else 100 * (b if b <= 60 else 10 * (b - 60) + 60)


# --------------------------------------------------------------------------- the player
class Player:
    UP, DOWN, LEFT, RIGHT, SELECT, RETURN, MENU, TITLE = 10, 11, 12, 13, 14, 17, 18, 19

    def __init__(self, disc, menus):
        self.d, self.menus = disc, menus
        self.list = None; self.stopped = False; self.state = 'plays'
        self.idx = 0; self.shown = 0; self.first = None; self.first_left = 0
        self.queued = None; self.home = None; self.film = 0
        self.limit = 0; self.rnd = 0; self.ran = 0; self.cutdone = False; self.pops = []; self.lit = None; self.pal = disc.pal; self.sid = 0
        self.choice = (0, 0); self.met = self.film_met = 0; self.aud = 0;
        self.go = False; self.play_ = (0, 0)
        self.pos = self.end = 0; self.parked = 0; self.dries = True
        self.paused = self.asked = False; self.clock = 0; self.flushed(0)
        if not (menus and disc.psd and self.goto(0)):
            self.linear(disc.films[min(disc.films)][0])

    # ---- the pretend clock, and the triggered sectors met since the last jump
    def flushed(self, zero):
        self.zero, self.heard, self.paused = zero, 0, False
        self.marks, self.mark, self.last, self.before, self.late = [], None, None, False, 0

    def trigger(self, n):
        self.mark = (self.zero + self.heard // 2 + n) % 8192

    def own_pause(self, held):
        """a trigger bit pauses the play: the play list's time, or for as long as the viewer likes"""
        new, self.mark = self.mark, None
        if self.asked:
            if self.pause_left is not None:
                self.pause_left -= 1
            if not held or not self.in_list() or self.pause_left == 0:
                self.asked = self.paused = False
                held = True
        if not self.in_list() or self.state != 'plays':
            self.marks = []
            return
        if new is not None and new != self.last:
            self.last = new
            if len(self.marks) < 8:
                self.marks.append(new)
        if not self.marks or held:
            return
        if (self.clock - self.marks[0]) % 8192 >= 4096:
            self.before = True
            return
        self.late += 1
        if not self.before and self.late < 70:
            return
        self.marks.pop(0)
        self.before, self.late = False, 0
        self.pause_left = wait_ticks(self.list.apause) if self.list.kind == 'play' else None
        self.asked = self.paused = self.pause_left != 0

    # ---- the pretend reader
    def play(self, s, e, sid, film):
        if not film or film != self.film:
            self.film_met = 0
        self.play_, self.sid, self.film, self.go = (s, e), sid, film, True
        self.met = 0
        self.pos, self.end, self.parked = s * 2352 // 2048, ((e + 1) * 2352 - 1) // 2048 + 1, 0
        self.lit = None; self.asked = False; self.flushed(s)
        self.state, self.dry, self.since, self.ran, self.cutdone = 'plays', 0, 0, 0, False
        self.sound()

    def step_reader(self):
        if self.parked:
            self.parked += 1
        else:
            self.pos += 1
            self.parked = int(self.pos == self.end)

    def cut(self):
        self.end = self.pos + 4
        self.cutdone = True

    # ---- sound: (stream, channel); the second stream only where the film has it
    def audio(self):
        s, c = self.choice
        self.choice = (s, c + 1) if c < 2 else (1, 0) if not s and self.film_met & 1 else (0, 0)

    def sound(self):
        s, c = self.choice
        self.aud = 8 * (s and (self.film_met & 1 or self.ran < 200)) + 16 * c

    # ---- items
    def silent_still(self, n):
        n -= 1000
        if not 0 <= n < len(self.d.segs):
            return False
        c = self.d.segs[n]
        return c & 3 == 0 and c >> 2 & 3 in (0, 1, 2)

    def item(self, n):
        d = self.d
        self.pal = d.pal
        if n in d.films:
            self.play(*d.films[n], 0, n)
        elif 100 <= n < 100 + len(d.entries):
            t, s = d.entries[n - 100]
            self.play(s, d.films[t][1], 0, t)
        elif 1000 <= n < 1000 + len(d.segs):
            a = z = n - 1000
            while z + 1 < len(d.segs) and d.segs[z + 1] & 32:
                z += 1
            v = d.segs[a] >> 2 & 7
            self.pal = v >> 2
            s = d.seg0 + 150 * a - d.lsn(0)
            self.play(s, d.seg0 + 150 * (z + 1) - d.lsn(0) - 1, {1: 1, 2: 2, 5: 1, 6: 2}.get(v, 0), 0)
        else:
            return False
        return True

    def item_or_over(self, n):
        if self.item(n):
            return
        if not self.parked:
            self.cut()
        self.film = 0
        self.over()

    def linear(self, s):
        self.list, self.stopped, self.shown, self.first, self.queued = None, False, 0, None, None
        self.play(s, self.d.films[max(self.d.films)][1], 0, 0)

    # ---- the graph
    def goto(self, ofs):
        d = self.d
        if ofs >= 0xfffd or ofs * d.unit >= len(d.psd) or d.psd[ofs * d.unit] not in (0x10, 0x18, 0x1a, 0x1f):
            return False
        l = List(d, ofs)
        self.shown, self.first, self.queued, self.limit = 0, None, None, 0
        self.stopped, self.list, self.idx = False, l, 0
        if l.kind == 'play':
            self.nth(0)
        elif l.kind == 'select':
            self.home = ofs
            self.turns = 1 if self.silent_still(l.items[0]) else l.loop or None
            self.item_or_over(l.items[0])
        else:
            self.stopped = True
            if not (d.svcd and self.silent_still(l.items[0]) and self.item(l.items[0])):
                self.state = 'holds'
        return True

    def nth(self, i):
        """a play list's item; the list's play time is for each of them"""
        l = self.list
        self.idx, self.limit = i, l.time * 20 // 3 + 50 if l.time else 0
        self.item_or_over(l.items[i] if l.items else 0)

    def in_list(self, kind=None):
        return not self.stopped and self.list is not None and kind in (None, self.list.kind)

    def over(self):
        """the item, or one showing of it, is over"""
        self.state = 'holds'
        if not self.in_list():
            return
        if self.queued is not None:
            q, self.queued = self.queued, None
            if self.goto(q):
                return
        l = self.list
        if l.kind == 'select' and self.turns != 1:
            if self.turns:
                self.turns -= 1
            if self.item(l.items[0]):
                return
        self.left = wait_ticks(l.wait)
        if self.left is not None:
            self.state = 'waits'

    def waited(self):
        self.state = 'holds'
        l = self.list
        if l.kind == 'play':
            if self.idx + 1 < len(l.items):
                self.nth(self.idx + 1)
            elif not self.goto(l.next):
                self.stopped = True
            return
        if self.goto(l.tout) or not l.links:
            return
        n = sorted(l.links)
        k = self.rnd % len(n)
        for m in n[k:] + n[:k]:
            if self.goto(l.links[m]):
                return

    def choose(self, ofs):
        if ofs is None or ofs >= 0xfffd:
            return False
        if self.in_list('select') and self.state == 'plays' and self.list.delayed:
            self.queued = ofs
            return True
        return self.goto(ofs)

    def follow(self):
        """in a list's film, but the viewer sought into another: that one's end is the item's"""
        t = self.d.entries[self.entry()[0]][0]
        if self.list and self.film and t != self.film:
            self.film, self.limit = t, 0
            self.play_ = (self.play_[0], self.d.films[t][1])
            self.end = ((self.play_[1] + 1) * 2352 - 1) // 2048 + 1

    # ---- keys
    def entry(self):
        pos = self.play_[0] * 2352 // 2048 if self.ran < 10 else self.pos
        k = max(0, bisect.bisect_right([s * 2352 // 2048 for _, s in self.d.entries], pos) - 1)
        return k, pos >= self.d.entries[k][1] * 2352 // 2048 + 258

    def chapters(self, step, n, item=None):
        """`item`: only inside this play item; False if there is no entry point that way"""
        d = self.d
        if (self.list or self.stopped) and not self.film:
            return False
        self.follow()
        k, late = self.entry()
        mine = [j for j, (t, _) in enumerate(d.entries) if self.list is None or t == d.entries[k][0]]
        j = mine.index(k)
        first = 0
        if item is not None and item - 100 in mine and mine.index(item - 100) <= j:
            first = mine.index(item - 100)
        if step > 0:
            if j + n >= len(mine):
                if self.list is None or j + 1 == len(mine):
                    return False
                n = len(mine) - 1 - j
            j += n
        else:
            if item is not None and j == first and not late:
                return False
            j = max(first, j - (n - late))
        self.limit = 0
        self.play(d.entries[mine[j]][1], self.play_[1], 0, self.film)
        return True

    def skip(self, step, n):
        l = self.list if self.in_list() else None
        if l and l.kind == 'play':
            # White Book A.III.3 and the SVCD's A.3: what is left of the item (SVCD: its entry
            # points), then of the list, and only then its link
            if self.d.svcd and self.chapters(step, n, l.items[self.idx] if l.items else 0):
                return
            rest = l.items[self.idx + 1:] if step > 0 else l.items[:self.idx]
            if rest:
                self.nth(self.idx + step * min(n, len(rest)))
                return
        if not (l and l.kind != 'end' and self.choose(l.next if step > 0 else l.prev)):
            self.chapters(step, n)

    def box(self):
        if not self.lit:
            return 'none'
        x1, y1, x2, y2 = self.lit
        # a plane 704 wide, the decoded picture's own lines
        w, h = 704, 480 if self.sid == 2 or self.d.svcd else 240
        h = h * 6 // 5 if self.pal else h
        return '%d-%d,%d-%d' % (x1 * w // 256, x2 * w // 256, y1 * h // 256, y2 * h // 256)

    def arrow(self, k):
        l = self.list
        here = l.areas.get(self.shown) if self.shown else None
        if not here:
            return self.number(k in (self.UP, self.RIGHT))
        mid = lambda a: (a[0] + a[2], a[1] + a[3])
        x, y = mid(here)
        found = []
        for n, a in sorted(l.areas.items()):
            if n == self.shown or n > 99 or l.links[n] >= 0xfffd:
                continue
            dx, dy = mid(a)[0] - x, mid(a)[1] - y
            along, across = {self.UP: (-dy, dx), self.DOWN: (dy, dx), self.LEFT: (-dx, dy), self.RIGHT: (dx, dy)}[k]
            if 2 * along > abs(across):
                found.append((along + 2 * abs(across), n))
        if found and min(found)[1]:
            self.shown = min(found)[1]
            self.pop()
        else:
            self.number(k in (self.UP, self.RIGHT))

    def number(self, up):
        l = self.list
        good = [n for n in sorted(l.links) if n < 100 and l.links[n] < 0xfffd]
        if good:
            if up:
                self.shown = next((n for n in good if n > self.shown), good[0]) if self.shown else good[0]
            else:
                self.shown = next((n for n in good[::-1] if n < self.shown), good[-1]) if self.shown else good[-1]
            self.pop()

    def pop(self):
        self.pops.append(self.shown)     # the popup: every number, also one that acts at once
        self.lit = self.list.areas.get(self.shown) if self.shown else None

    def commit(self, n):
        self.shown = n
        if not self.choose(self.list.links.get(n)):
            self.shown = 0

    def default(self):
        l = self.list
        if l.dflt < 0xfffd:
            return l.dflt
        if l.dflt == 0xffff:
            return None
        k, _ = self.entry()
        k = [j for j, (t, _) in enumerate(self.d.entries) if t == self.d.entries[k][0]].index(k)
        return l.links.get(l.base + k)

    def key(self, k):
        if not self.menus:
            return
        l = self.list if self.in_list() else None
        if k == self.RETURN:
            if l:
                self.choose(l.ret)
        elif k in (self.MENU, self.TITLE):
            if self.d.psd:
                if k == self.MENU and not self.in_list('select') and self.home is not None and self.goto(self.home):
                    return
                self.goto(0)
        elif not self.in_list('select'):
            return
        else:
            if self.state == 'waits':
                self.left = wait_ticks(l.wait)       # a key starts the wait again
            self.menu_key(k)

    def menu_key(self, k):
        l = self.list
        if k < 10:
            if l.dflt == 0xfffd:
                return
            if self.first is not None:
                self.shown, self.first = self.first * 10 + k, None
                self.pop()
                self.commit(self.shown)
            elif k * 10 < l.base + len(l.links):
                self.first, self.first_left, self.shown = k, 150, k
                self.pop()
            else:
                self.shown = k
                self.pop()
                self.commit(k)
        elif k == self.SELECT:
            self.first = None
            if not self.shown:
                if self.choose(self.default()):
                    return
                self.number(True)
            self.commit(self.shown)
        else:
            self.first = None
            self.arrow(k)

    def set_menus(self, on):
        if on == self.menus:
            return
        self.menus = on
        if on or (self.list is None and not self.stopped):
            return
        if not self.film or self.parked:
            self.linear(self.d.films[min(self.d.films)][0])
            return
        self.list, self.stopped, self.film, self.limit = None, False, 0, 0
        self.shown, self.first, self.queued = 0, None, None
        self.play_ = (self.play_[0], self.d.films[max(self.d.films)][1])
        self.end = ((self.play_[1] + 1) * 2352 - 1) // 2048 + 1

    # ---- time
    def digits(self):
        if self.first is not None:
            self.first_left -= 1
            if not self.first_left:
                self.first = None
                self.commit(self.shown)

    def tick(self):
        self.digits()
        self.rnd = self.rnd * 5 + 1 & 255
        if not self.parked_now:
            if self.state != 'plays' and not self.stopped and self.film:
                self.state = 'plays'
            self.dry = self.since = 0
            self.follow()
            if self.state == 'plays':
                self.ran += 1
                if self.limit and self.ran >= self.limit and not self.cutdone and self.pos + 258 < self.play_[1] * 2352 // 2048:
                    self.cut()
        elif self.state == 'plays':
            self.dry = self.dry + 1 if self.dry_now else 0
            self.since += 1
            if self.dry >= 30 and not self.marks or self.since >= 500:
                self.over()
        elif self.state == 'waits':
            if self.left:
                self.left -= 1
            else:
                self.waited()

    def show(self):
        l = self.list
        if not self.shown:
            self.lit = None
        return '%s list %X item %d %s num %d%s pops %d:%d box %s out %d play %d-%d%s' % (
            'stopped' if self.stopped else 'in' if l else 'linear', l.at if l else 0,
            self.idx if self.in_list('play') else 0, self.state, self.shown, '-' if self.first is not None else '',
            len(self.pops), self.pops[-1] if self.pops else 0, self.box(),
            self.sid | 4 * self.in_list('select') | self.aud, *self.play_, ' paused' * self.paused)


def run(image, script):
    d = Disc(image)
    out = d.tables()
    if not script or not d.ok:
        return out
    ev = [(int(a), c, int(v)) for a, c, v in (x.split() for x in open(script))]
    menus, p, old, t = 1, None, None, 0
    while ev:
        if p and t and not p.paused:
            p.step_reader()
            p.heard += 1
        skip, keys = None, []
        while ev and ev[0][0] == t:
            _, c, v = ev.pop(0)
            if c == 'K': keys.append(v)
            if c in 'NP': skip = (1 if c == 'N' else -1, v)
            if c == 'S' and p: p.pos = v * 2352 // 2048; p.parked = 0; p.flushed(v)
            if c == 'G' and p: p.trigger(v)
            if c == 'Z' and p: p.paused = not p.paused
            if c == 'M': menus = v
            if c == 'A' and p: p.audio()
            if c in 'NPS' and p: p.met = 0
            if c == 'V' and p: p.met |= v
            if c == 'D': p.dries = v
            if c == 'Q': return out
        if p is None:
            p = Player(d, menus)
        else:
            if p.heard >= 5:
                p.clock = p.zero + p.heard // 2
            held = p.paused
            p.parked_now, p.dry_now = p.parked > 0, p.parked > 20 and p.dries
            p.job = p.parked_now
            p.film_met |= p.met
            p.sound()
            p.set_menus(menus)
            if skip: p.skip(*skip)
            if keys: p.key(keys[-1])
            p.own_pause(held)
            if not held: p.tick()
            elif p.asked: p.digits()
        s = p.show()
        if s != old or p.go:
            out.append('%d %s%s' % (t, 'GO ' if p.go else '', s))
        old, p.go = s, False
        t += 1
    return out


# --------------------------------------------------------------------------- random discs
def make(out, seed, variant):
    r = random.Random('%s %s' % (seed, variant))
    os.makedirs(out, exist_ok=True)
    svcd = variant in ('svcd', 'badsearch') or (variant not in ('extended',) and r.random() < .3)
    nseg = r.randrange(1, 9)
    content = bytearray()
    for k in range(nseg):
        cont = 0x20 if k and r.random() < .3 else 0
        content.append(cont | r.choice((1, 2, 3, 5, 6, 7)) << 2 | r.choice((0, 0, 0, 1, 2)))
    seg0 = 300
    track1 = seg0 + 150 * nseg + r.randrange(0, 40)
    films, entries, lsn = [], [], track1
    gap = 150
    for t in range(2, 2 + (1 if variant == 'extended' else r.randrange(1, 6))):
        start, size = lsn + gap, r.randrange(300, 2500)
        films.append((t, start, size))
        pts = sorted({start} | {start + r.randrange(size) for _ in range(r.randrange(0, 6))})
        entries += [(t, p) for p in pts]
        lsn = start + size
    sectors = {}
    total = lsn
    unit = 8

    def lists(ext):
        """a random graph of lists, every link going to a list's real offset"""
        n = r.randrange(3, 9)
        kinds = [r.choice(('sel', 'play', 'play' if k == 0 else 'end' if r.random() < .3 else 'sel')) for k in range(n)]
        shape = [(k, r.randrange(1, 13) if k == 'sel' else r.randrange(0, 4)) for k in kinds]
        areas = lambda: ext or (svcd and flags)
        flags = r.random() < .5
        length = lambda k, m: 14 + 2 * m if k == 'play' else 8 if k == 'end' else 20 + 2 * m + (16 + 4 * m if areas() else 0)
        ofs, o = [], 0
        for k, m in shape:
            ofs.append(o // unit)
            o = (o + length(k, m) + unit - 1) // unit * unit
        link = lambda p=.8: r.choice(ofs) if r.random() < p else 0xffff
        ids = [2 + k for k in range(len(films))] + [100 + k for k in range(len(entries))] + [1000 + k for k in range(nseg)]
        item = lambda: r.choice(ids) if r.random() < .92 else r.choice((0, 1, 77, 599, 2979))
        still = lambda: 1000 + r.randrange(nseg) if r.random() < .75 else item()
        b = bytearray()
        for (k, m), at in zip(shape, ofs):
            b += bytes(at * unit - len(b))
            wait = r.choice((0, 1, 2, 5, 61, 255))
            if k == 'play':
                b += struct.pack('>BBHHHHHBB', 0x10, m, 1, link(), link(.9), link(), r.choice((0, 0, 0, 20, 90, 400)), wait, r.choice((0, 1, 2, 3, 61, 255)))
                b += b''.join(struct.pack('>H', item()) for _ in range(m))
            elif k == 'end':
                b += struct.pack('>BBH4x', 0x1f, 0, still())
            else:
                dflt = r.choice((link(), link(), 0xfffe, 0xfffd, 0xffff))
                b += struct.pack('>BBBBHHHHHHBBH', 0x1a if ext else 0x18, int(svcd and flags), m, r.choice((1, 1, 1, 0, 5)), 1, link(.5), link(.5), link(),
                                 dflt, link(.7), wait, r.choice((0, 1, 2, 3)) | r.choice((0, 0x80)), still())
                b += b''.join(struct.pack('>H', link(.85)) for _ in range(m))
                if areas():
                    b += bytes(r.randrange(256) for _ in range(16 + 4 * m))
        return bytes(b)

    psd = lists(False)
    if variant == 'badpsd':
        b = bytearray(psd)
        for _ in range(r.randrange(1, 30)):
            b[r.randrange(1, len(b))] = r.randrange(256)
        psd = bytes(b[:r.randrange(max(8, len(b) // 2), len(b) + 1)])
    if variant == 'nopsd':
        psd = b''
    put = lambda l, d: [sectors.__setitem__(l + k // 2048, d[k:k + 2048]) for k in range(0, max(len(d), 1), 2048)]
    info = bytearray(2048)
    info[0:8] = b'SUPERVCD' if svcd else b'VIDEO_CD'
    info[8:10] = b'\2\0'
    info[30] = r.randrange(2)
    info[43] = 0x80 if variant == 'extended' else 0
    info[44:48] = struct.pack('>I', len(psd))
    info[48:51] = msf(seg0)
    info[51] = unit
    info[54:56] = struct.pack('>H', nseg)
    info[56:56 + nseg] = content
    if variant == 'badinfo':
        info[r.choice((0, 1))] ^= 0x55
    put(150, bytes(info))
    e = bytearray(2048)
    e[0:8] = b'ENTRYSVD' if svcd else b'ENTRYVCD'
    if variant == 'unsorted' and len(entries) > 1:
        entries[0], entries[-1] = entries[-1], entries[0]
    if variant == 'badentries':
        entries[r.randrange(len(entries))] = r.choice(((1, 200), (2, total + 9000), (0x7f, 5)))
    e[10:12] = struct.pack('>H', len(entries))
    for k, (t, p) in enumerate(entries):
        e[12 + 4 * k:16 + 4 * k] = bytes((bcd(t) if t < 100 else 0x7a,)) + msf(p)
    put(151, bytes(e))
    put(184, psd)

    def rec(name, at, size, isdir=False):
        b = bytearray(33 + len(name) + (1 - len(name) % 2))
        b[0] = len(b); b[2:6] = struct.pack('<I', at); b[10:14] = struct.pack('<I', size); b[25] = 2 * isdir; b[32] = len(name); b[33:33 + len(name)] = name
        return bytes(b)
    pvd = bytearray(2048); pvd[:6] = b'\1CD001'; pvd[156:190] = rec(b'\0', 18, 2048, True)
    put(16, bytes(pvd))
    put(18, (rec(b'\0', 18, 2048, True) + rec(b'\1', 18, 2048, True) + rec(b'CDI', 19, 2048, True) + rec(b'EXT', 20, 2048, True)
             + (rec(b'SVCD', 21, 2048, True) if svcd else b'')).ljust(2048, b'\0'))
    if svcd:
        x = times(r, films, variant == 'badsearch')
        put(21, (rec(b'\0', 21, 2048, True) + rec(b'INFO.SVD;1', 150, 2048) + rec(b'SEARCH.DAT;1', 230, x[1])).ljust(2048, b'\0'))
        put(230, x[0])
    if variant == 'extended':
        x = lists(True)
        put(20, (rec(b'\0', 20, 2048, True) + rec(b'LOT_X.VCD;1', 30, 65536) + rec(b'PSD_X.VCD;1', 250, len(x))).ljust(2048, b'\0'))
        put(250, x)
    keep = list(range(total))
    if variant == 'nopregap':
        gone = {s for _, a, _ in films for s in range(a - gap, a)}
        keep = [s for s in keep if s not in gone]
    if variant == 'track2':
        keep = [s for s in keep if s < track1]
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        for s in keep:
            f.write((SYNC + msf(s) + b'\2' + b'\0\0\x08\0' * 2 + sectors.get(s, b'')).ljust(2352, b'\0'))
        if variant == 'audio':
            f.write(bytes(r.randrange(1, 255) for _ in range(2352)) * r.randrange(1, 900))
        if r.random() < .3:
            f.write(b'x' * r.randrange(1, 2351))          # a torn last sector


def times(r, films, bad):
    """a SEARCH.DAT: a variable-rate stream's pictures, every f half seconds over all the films. -> bytes, size"""
    f = r.choice((1, 1, 1, 2, 4, 9))
    slow = r.choice((1, 1, 1, .1))               # a long table: more than one sector
    at, need = [], 0
    for _, start, size in films:
        s = start + (need if at else 0)
        while s < start + size:
            at.append(int(s))
            s += r.uniform(40, 150) * slow * f / 2
        need = r.uniform(0, 30)
    if r.random() < .2:
        at.append(at[-1] + r.randrange(200))     # past the last film's end
    b = bytearray(b'SEARCHSV\1\0' + struct.pack('>HB', len(at), f) + b''.join(map(msf, at)))
    size = len(b)
    k = 13 + 3 * r.randrange(len(at))
    if bad:
        what = r.randrange(9)
        if what == 0: b[r.randrange(8)] ^= 0x20
        elif what == 1: b[12] = 0
        elif what == 2: b[10:12] = struct.pack('>H', r.choice((0, 1, 32768, len(at) + 1)))
        elif what == 3: b[k + r.randrange(3)] |= 0x0f
        elif what == 4: b[k:k + 3] = msf(at[0] - 1 if k > 13 else at[-1] + 1)
        elif what == 5: size -= 1
        elif what == 6:                          # faster than a CD goes
            b[13:] = b''.join(map(msf, range(at[0], films[-1][1] + films[-1][2], 100 * f)))
            size = len(b); b[10:12] = struct.pack('>H', (size - 13) // 3)
        elif what == 7: b[13:] = msf(at[0]) * len(at)
        else: b[-3:] = msf(400000)
    return bytes(b), size


def script(image, seed, path, ticks=30000):
    r, d = random.Random(seed), Disc(image)
    f = open(path, 'w')
    t = 0
    if r.random() < .1:
        f.write('0 M 0\n')
    busy = r.choice((60, 300, 1500))
    while t < ticks and d.ok:
        t += 1 + int(r.expovariate(1 / busy))
        k = r.random()
        if r.random() < .15: f.write('%d G %d\n' % (t, r.choice((r.randrange(300), r.randrange(60), 20, 20, 0, 8191, 8150)))); continue
        if r.random() < .03: f.write('%d Z 0\n' % t); continue
        if k < .06: f.write('%d A 0\n' % t)
        elif k < .12: f.write('%d V %d\n' % (t, r.choice((1, 1, 2, 33))))
        elif k < .60: f.write('%d K %d\n' % (t, r.choice((1, 1, 2, 3, 4, 0, 5, 9, 10, 10, 11, 12, 13, 14, 14, 14, 17, 18, 19))))
        elif k < .80: f.write('%d %s %d\n' % (t, r.choice('NP'), r.choice((1, 1, 1, 2, 5))))
        elif k < .97 and d.films:
            a, b = d.films[r.choice(sorted(d.films))]
            f.write('%d S %d\n' % (t, r.choice((b - r.randrange(0, 40), r.randrange(a, b)))))
        elif k < .98: f.write('%d M %d\n' % (t, r.randrange(2)))
        else: f.write('%d D %d\n' % (t, r.randrange(2)))
    f.write('%d Q 0\n' % (t + 3000))


DEMO_KEYS = '''300 K 2
350 K 3
750 K 10
800 K 10
850 K 14
1200 K 17
1300 N 1
1500 P 1
3000 K 1
3800 Q 0
'''


def demo(out):
    """list 0: a still, three choices, a 4 s wait that goes to the entry list; every sector's
    payload starts with its own number"""
    os.makedirs(out, exist_ok=True)
    seg0, films = 225, [(2, 825, 700), (3, 1675, 500)]
    entries = [(2, 825), (2, 1000), (2, 1250), (3, 1675), (3, 1900)]
    sel = lambda item, links, prev, nxt, ret, dflt, tout, wait, loop: struct.pack(
        '>BBBBHHHHHHBBH', 0x18, 0, len(links), 1, 1, prev, nxt, ret, dflt, tout, wait, loop, item) + b''.join(struct.pack('>H', x) for x in links)
    play = lambda items, prev, nxt, ret, t, wait: struct.pack('>BBHHHHHBB', 0x10, len(items), 1, prev, nxt, ret, t, wait, 0) + b''.join(struct.pack('>H', x) for x in items)
    no = 0xffff
    parts = [(0, sel(1000, [8, 16, 24], no, 8, no, 16, 24, 4, 1)),   # 1: film 3   2: a delayed list   3: two items
             (8, play([3], 0, 0, 0, 0, 0)),
             (16, sel(1001, [8, 24, 0], 0, 8, 0, 24, no, 255, 0x81)),
             (24, play([102, 1002], 16, 0, 0, 0, 1))]
    psd = bytearray()
    for o, b in parts:
        psd += bytes(o * 8 - len(psd)) + b
    s, total = {}, films[-1][1] + films[-1][2]
    info = bytearray(2048); info[:10] = b'VIDEO_CD\2\0'; info[44:48] = struct.pack('>I', len(psd)); info[48:51] = msf(seg0); info[51] = 8
    info[54:56] = struct.pack('>H', 3); info[56:59] = bytes((1 << 2, 2 << 2, 3 << 2 | 1))
    e = bytearray(2048); e[:8] = b'ENTRYVCD'; e[10:12] = struct.pack('>H', len(entries))
    for k, (t, p) in enumerate(entries):
        e[12 + 4 * k:16 + 4 * k] = bytes((bcd(t),)) + msf(p)
    s[150], s[151], s[184] = bytes(info), bytes(e), bytes(psd)
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        for l in range(total):
            sub = b'\0\0\x08\0' if l in s or l < seg0 else b'\1\1\x64\0'
            f.write((SYNC + msf(l) + b'\2' + sub * 2 + s.get(l, struct.pack('>I', l) * 581)).ljust(2352, b'\0'))
    open(os.path.join(out, 'script.txt'), 'w').write(DEMO_KEYS)


CLOCK_KEYS = '''500 R 1
700 R 1
702 R 1
900 F 0
920 U 0
1200 F 0
1220 U 0
1500 L 1
1700 B 0
1712 U 0
2300 F 0
2324 U 0
2900 B 0
2908 U 0
3200 Q 0
'''


def clockdisc(out):
    """two films, no menus; the rate falls from 150 sectors a second to 60 inside each"""
    os.makedirs(out, exist_ok=True)
    films, s, at = [(2, 450, 2600), (3, 3200, 1500)], {}, []
    for _, a, n in films:
        x = a
        while x < a + n:
            at.append(int(x))
            x += (75 if x < a + n * 2 // 3 else 30) + len(at) % 5
    ent = [(t, a) for t, a, _ in films]
    info = bytearray(2048); info[:10] = b'SUPERVCD\1\0'; info[48:51] = msf(300); info[51] = 8
    e = bytearray(2048); e[:8] = b'ENTRYSVD'; e[10:12] = struct.pack('>H', len(ent))
    for k, (t, p) in enumerate(ent):
        e[12 + 4 * k:16 + 4 * k] = bytes((bcd(t),)) + msf(p)

    def d(*names):
        b = b''
        for n, l, z in names:
            r = bytearray(33 + len(n) + (1 - len(n) % 2))
            r[0] = len(r); r[2:6] = struct.pack('<I', l); r[10:14] = struct.pack('<I', z); r[32] = len(n); r[33:33 + len(n)] = n
            b += r
        return b
    x = b'SEARCHSV\1\0' + struct.pack('>HB', len(at), 1) + b''.join(map(msf, at))
    s[150], s[151] = bytes(info), bytes(e)
    s[16] = (b'\1CD001' + bytes(150) + d((b'\0', 18, 2048))).ljust(2048, b'\0')
    s[18], s[21], s[230] = d((b'\0', 18, 2048), (b'SVCD', 21, 2048)), d((b'SEARCH.DAT;1', 230, len(x))), x
    with open(os.path.join(out, 'disc.bin'), 'wb') as f:
        for l in range(films[-1][1] + films[-1][2]):
            sub = b'\0\0\x08\0' if l in s or l < 300 else b'\1\1\x64\0'
            f.write((SYNC + msf(l) + b'\2' + sub * 2 + s.get(l, struct.pack('>I', l) * 581)).ljust(2352, b'\0'))
    open(os.path.join(out, 'script.txt'), 'w').write(CLOCK_KEYS)


def clockcheck(where, log):
    d = Disc(os.path.join(where, 'disc.bin'))
    blk = lambda s: s * 2352 // 2048
    starts = sorted(a for a, _ in d.films.values())
    ends = [blk(a) for a in starts[1:]] + [(d.n * 2352 + 2047) // 2048]
    at = lambda b: d.time(max(x for x in range(b * 2048 // 2352, b * 2048 // 2352 + 3) if blk(x) <= b))
    film = lambda b: max(k for k, a in enumerate(starts) if blk(a) <= b)
    bad, n, presses = [], {'clock': 0, 'jump': 0, 'seek': 0}, []
    for l in open(os.path.join(where, 'script.txt')):          # presses close together are one jump
        t, c, _ = l.split()
        if c in 'RL':
            if presses and int(t) - presses[-1][0] < 10: presses[-1][1] += 1
            else: presses.append([int(t), 1])
    for l in open(log):
        w = l.split()
        if w[0] not in n:
            continue
        v = list(map(int, w[1:]))
        n[w[0]] += 1
        if w[0] == 'clock':
            k = film(v[0])
            t0 = at(blk(starts[k]))
            if v[1] not in {(at(b) - t0) // 16 for b in range(max(blk(starts[k]), v[0] - 6), v[0] + 1)}:
                bad.append('[clock] block %d reads %d s, want %d' % (v[0], v[1], (at(v[0]) - t0) // 16))
            if v[2] != (at(ends[k]) - t0) // 16:
                bad.append('[total] film %d reads %d s, want %d' % (k, v[2], (at(ends[k]) - t0) // 16))
        else:
            aim = lambda b: b + (b >> 11) + (b >> 13)          # the reader's sum comes out low (vc_rbn)
            if w[0] == 'jump':
                units = presses.pop(0)[1] if presses else 0
                b = next(b for b in range(v[0] - 9, v[0] + 1) if aim(b) == v[0])
                t = at(b) + 160 * units if v[1] else max(0, at(b) - 160 * units)
                want = abs(blk(d.place(t)) - b)
                if v[2] != want: bad.append('[jump] %d units from %d go %d blocks, want %d' % (units, b, v[2], want))
            else:
                b = next(b for b in range(v[0] - 9, v[0] + 1) if aim(b) == v[0])
                k = film(v[1])
                t = (at(b) - at(blk(starts[k]))) / 16
                # the clock said whole seconds, as of the last one, plus whole seconds held
                if not -.1 <= t - v[2] <= 2.1 and blk(starts[k]) < b < ends[k] - 1:
                    bad.append('[scrub] lands at %.1f s, the clock said %d' % (t, v[2]))
    if n['clock'] < 40 or n['jump'] != 3 or n['seek'] != 5: bad.append('[few] %s' % n)
    print('\n'.join(bad) or 'vcd_player: PASS (%(clock)d clock readings, %(jump)d jumps, %(seek)d scrubs)' % n)
    return 1 if bad else 0


def check(where, log):
    """the bench's lines: 'item <n> first <s> last <s> bytes <b> sid <v> menu <m>', 'select <text>'"""
    d = Disc(os.path.join(where, 'disc.bin'))
    want, shown = [], []
    for l in run(d.f.name, os.path.join(where, 'script.txt')):
        w = l.split()
        if 'play' not in w or not w[0].isdigit():
            continue
        if w[1] == 'GO':
            want.append([*map(int, w[-1].split('-')), int(w[-3]), False])
        elif 'plays' not in w and want:
            want[-1][3] = True               # it was let run to its end
        k, num = w[w.index('pops') + 1].split(':')
        if int(k) > len(shown):
            shown.append(num)
    got = [l.split() for l in open(log)]
    items = [list(map(int, (w[3], w[5], w[7], w[9], w[11]))) for w in got if w[:1] == ['item']]
    pops = [w[2] if len(w) > 2 else '' for w in got if w[:2] == ['popup', 'SELECT']]
    bad = []
    if len(items) != len(want):
        bad.append('[count] %d items, want %d' % (len(items), len(want)))
    for k, (g, w) in enumerate(zip(items, want)):
        if g[0] != w[0]: bad.append('[first] item %d starts at %d, want %d' % (k, g[0], w[0]))
        if g[1] > w[1] or (w[3] and g[1] != w[1]): bad.append('[last] item %d ends at %d, want %d' % (k, g[1], w[1]))
        if w[3] and g[2] != 2324 * (w[1] - w[0] + 1): bad.append('[bytes] item %d has %d' % (k, g[2]))
        if g[3] | g[4] << 2 != w[2]: bad.append('[sid] item %d: stream %d menu %d, want %d' % (k, g[3], g[4], w[2]))
    if ['table', str(len(d.entries))] not in got: bad.append('[table] the track table is not the disc\'s own')
    if [p for p in pops if p] != shown: bad.append('[popup] %s, want %s' % (pops, shown))
    print('\n'.join(bad) or 'vcd_player: PASS (%d items, %d numbers)' % (len(want), len(shown)))
    return 1 if bad else 0


if __name__ == '__main__':
    a = sys.argv
    if a[1:2] == ['make'] and len(a) == 5:
        make(a[2], a[3], a[4])
        script(os.path.join(a[2], 'disc.bin'), a[3], os.path.join(a[2], 'script.txt'))
    elif a[1:2] == ['demo'] and len(a) == 3:
        demo(a[2])
    elif a[1:2] == ['clockdisc'] and len(a) == 3:
        clockdisc(a[2])
    elif a[1:2] == ['clockcheck'] and len(a) == 4:
        sys.exit(clockcheck(a[2], a[3]))
    elif a[1:2] == ['check'] and len(a) == 4:
        sys.exit(check(a[2], a[3]))
    elif a[1:2] == ['script'] and len(a) == 5:
        script(a[2], a[3], a[4])
    elif a[1:2] == ['run'] and len(a) in (3, 4):
        print('\n'.join(run(a[2], a[3] if len(a) > 3 else None)))
    else:
        sys.exit(__doc__)
