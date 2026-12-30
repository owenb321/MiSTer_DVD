#!/usr/bin/env python3
"""check_geom_stale_wiring.py -- geom_stale's way from the picture buffer to the pins.

bench/dvd/geom_stale_tb.sv joins motcomp_picbuf and resample_addrgen itself, so it cannot see the
wrappers between them or emu.sv (the shared blank, the vsync release). Comments are stripped first.
--red mutates each seam in memory; every mutation must be caught. Exit 0 = wired as designed."""
import os, re, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_field_order_wiring import strip_comments
M, E = 'rtl/mpeg2/', 'dvd/emu.sv'
P = lambda a, b: r'\.%s\s*\(\s*%s\s*\)' % (a, b)
WANT = [   # file, what, pattern, how many times
    (M + 'motcomp_addrgen.v', 'picbuf gets the live width', P('output_mbw', 'output_mbw'), 1),
    (M + 'motcomp.v', 'motcomp hands the picture width up', P('output_mbw', 'output_mbw'), 1),
    (M + 'mpeg2video.v', 'motcomp -> resample, both ends', P('output_mbw', 'output_mbw'), 2),
    (M + 'mpeg2video.v', 'resample -> top', P('geom_stale', 'geom_stale'), 1),
    (M + 'resample.v', 'resample -> addrgen', P('output_mbw', 'output_mbw'), 1),
    (M + 'resample.v', 'addrgen -> resample', P('geom_stale', 'geom_stale'), 1),
    (E, 'core -> emu', P('geom_stale', 'core_geom_stale'), 1),
    (E, 'synchroniser', r'geom_s1\s*<=\s*core_geom_stale\s*;\s*geom_s2\s*<=\s*geom_s1\s*;', 1),
    (E, 'set at once, cleared at a vsync', r'if\s*\(\s*geom_s2\s*\)\s*geom_blank\s*<=\s*1\'b1\s*;\s*else\s+if\s*\(\s*av_refresh_tick\s*\)\s*geom_blank\s*<=\s*1\'b0', 1),
    (E, 'red, green and blue go black', r'\(\s*sw_blank\s*\|\s*geom_blank\s*\)\s*\?\s*8\'d0\s*:\s*sub_[rgb]\b', 3),
]
def check(src):
    bad = []
    for f, what, pat, n in WANT:
        got = len(re.findall(pat, src[f]))
        if got != n: bad.append('%s: %s (%d, want %d)' % (f, what, got, n))
    m = re.search(r'motcomp_picbuf\s+picbuf\s*\((.*?)\);', src[M + 'motcomp_addrgen.v'], re.S)
    if not m or not re.search(P('mb_width', 'mb_width'), m.group(1)): bad.append('picbuf: mb_width not connected')
    return bad
src = {f: strip_comments(open(os.path.join(ROOT, f)).read()) for f in {w[0] for w in WANT}}
bad = check(src)
for b in bad: print('FAIL:', b)
if '--red' in sys.argv and not bad:
    for f, what, pat, _ in WANT:
        m = re.search(pat, src[f]); mut = dict(src); mut[f] = src[f][:m.start()] + src[f][m.end():]
        if not check(mut): bad.append(what); print('FAIL red: not caught:', what)
print('check_geom_stale_wiring:', 'FAIL' if bad else 'PASS'); sys.exit(bool(bad))
