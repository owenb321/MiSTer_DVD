#!/usr/bin/env python3
"""check_prov_scan_wiring.py -- the provisional-anchor seam in rtl/mpeg2/mpeg2video.v.

The fix for audio playing late after a seek on a per-picture-PTS stream
(docs/dvd_vr.md "A/V after a seek", dvd/prov_scan.sv) is mostly WIRING:

    disp_sched .prov_pts / .prov_valid   <- prov_scan's outputs
                                            (was: pts_in / pts_in_valid, the first
                                             PTS at the parse front -- the defect)
    pts_assoc  .gap_bypass               <- prov_scan's gap_bypass
    prov_scan  inputs                    <- the bytes entering the VBUF and each one's
                                            position (stream_data/stream_valid/stream_pos),
                                            the paired stamps (stamp_*), the mark queue's
                                            head (mrkq_*), reset by vbuf_rst

bench/dvd/prov_scan_tb.sv is HANDED those values and cannot see a wrong wire; no
bench runs disp_sched inside the decoder with a mid-GOP landing. Reverting
.prov_pts to pts_in restores the defect in full and every module bench stays
green. strip_comments() first: the comments here quote pts_in by name.

Exit 0 = wired as designed. --red: mutate a copy (in a temp dir) once per seam and
require each mutant to FAIL. Optional argv[1] = a file to check instead.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def strip_comments(src):
    """Blank out // and /* */ comments, preserving offsets and newlines."""
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            j = src.find('\n', i)
            j = n if j < 0 else j
            out.append(' ' * (j - i))
            i = j
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            out.append(''.join(ch if ch == '\n' else ' ' for ch in src[i:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def connections(src, module):
    """{port: expr} for one module instantiation's named connections."""
    m = re.search(r'\b%s\s+(?:#\s*\([^;]*?\)\s*)?(\w+)\s*\(' % re.escape(module), src)
    if not m:
        return None
    depth, i, n = 0, m.end() - 1, len(src)
    body = None
    while i < n:
        if src[i] == '(':
            depth += 1
        elif src[i] == ')':
            depth -= 1
            if depth == 0:
                body = src[m.end():i]
                break
        i += 1
    if body is None:
        return None
    out, i, n = {}, 0, len(body)
    while i < n:
        if body[i] == '.':
            mm = re.match(r'\.\s*(\w+)\s*\(', body[i:])
            if mm:
                depth, j = 0, i + mm.end() - 1
                while j < n:
                    if body[j] == '(':
                        depth += 1
                    elif body[j] == ')':
                        depth -= 1
                        if depth == 0:
                            break
                    j += 1
                out[mm.group(1)] = ' '.join(body[i + mm.end():j].split())
                i = j
        i += 1
    return out


def tokens(expr):
    return set(re.findall(r'\w+', expr or ''))


def check(path):
    src = strip_comments(open(path).read())
    fails = []

    def bad(what, why):
        fails.append('%s: %s' % (what, why))

    ds = connections(src, 'disp_sched')
    ps = connections(src, 'prov_scan')
    pa = connections(src, 'pts_assoc')
    if ds is None: bad('disp_sched', 'no instantiation found')
    if ps is None: bad('prov_scan', 'no instantiation found (dvd/prov_scan.sv not wired in)')
    if pa is None: bad('pts_assoc', 'no instantiation found')
    if fails:
        return fails

    want = {  # instance: {port: the exact token set it must carry}
        'disp_sched': (ds, {'prov_pts': {ps.get('prov_pts', '?')}, 'prov_valid': {ps.get('prov_valid', '?')}}),
        'pts_assoc':  (pa, {'gap_bypass': {ps.get('gap_bypass', '?')}}),
        'prov_scan':  (ps, {'rst_n': {'vbuf_rst'}, 'data': {'stream_data'}, 'valid': {'stream_valid'},
                            'pos': {'stream_pos'}, 'stamp_valid': {'stamp_valid'},
                            'stamp_pts': {'stamp_pts'}, 'stamp_pos': {'stamp_pos'},
                            'mrk_pending': {'mrkq_cnt', '3', 'd0'},
                            'mrk_head_pos': {'mrkq_pos', '0'}}),
    }
    for inst, (conn, ports) in want.items():
        for port, toks in ports.items():
            got = tokens(conn.get(port))
            if got != toks:
                bad('%s.%s' % (inst, port), 'carries %r, want exactly %r' % (conn.get(port), sorted(toks)))
    for t in ('pts_in', 'pts_in_valid'):
        if t in tokens(ds.get('prov_pts')) | tokens(ds.get('prov_valid')):
            bad('disp_sched.prov_*', 'driven by %s: the first parse-front PTS (the defect)' % t)
    if 'stream_pos' in tokens(ps.get('pos')) and not re.search(r'\bvbuf_pos\s+\w+\s*\(', src):
        bad('stream_pos', 'no vbuf_pos instance drives it')
    return fails


# (name, the INSTANCE the mutation is scoped to, pattern, replacement). Scoped,
# because .prov_pts(prov_pts) and .gap_bypass(prov_gap_bypass) also appear in
# prov_scan's own port list, earlier in the file: an unscoped substitution mutates
# the wrong instance and is "caught" for the wrong reason.
MUTANTS = [
    ('disp_sched back on pts_in', 'disp_sched', r'\.prov_pts\(prov_pts\)', '.prov_pts(pts_in)'),
    ('disp_sched prov_valid back on pts_in_valid', 'disp_sched', r'\.prov_valid\(prov_valid\)', '.prov_valid(pts_in_valid)'),
    ('pts_assoc rate limit never waived', 'pts_assoc', r'\.gap_bypass\(prov_gap_bypass\)', ".gap_bypass(1'b0)"),
    ('prov_scan fed the wrong position', 'prov_scan', r'\.pos\(stream_pos\)', '.pos(stamp_pos)'),
    ('prov_scan blind to pending marks', 'prov_scan', r'\.mrk_pending\(mrkq_cnt != 3\'d0\)', ".mrk_pending(1'b0)"),
    ('prov_scan reset by the wrong reset', 'prov_scan', r'\.rst_n\(vbuf_rst\)', '.rst_n(sync_rst)'),
]


def main():
    red = '--red' in sys.argv
    args = [a for a in sys.argv[1:] if a != '--red']
    path = args[0] if args else os.path.join(ROOT, 'rtl/mpeg2/mpeg2video.v')
    fails = check(path)
    for f in fails:
        print('FAIL ' + f)
    if fails:
        return 1
    print('PASS check_prov_scan_wiring: %s' % os.path.relpath(path, ROOT))
    if not red:
        return 0
    import tempfile
    rc = 0
    text = open(path).read()
    with tempfile.TemporaryDirectory() as d:
        for name, inst, pat, rep in MUTANTS:
            m0 = re.search(r'\b%s\s+(?:#\s*\([^;]*?\)\s*)?\w+\s*\(' % inst, strip_comments(text))
            if not m0:
                print('RED %s: no %s instance -- proves nothing' % (name, inst)); rc = 1; continue
            tail, n = re.subn(pat, lambda m: rep, text[m0.start():], count=1)
            new = text[:m0.start()] + tail
            if n != 1:
                print('RED %s: mutation did not apply -- proves nothing' % name); rc = 1; continue
            mp = os.path.join(d, 'mpeg2video.v'); open(mp, 'w').write(new)
            got = check(mp)
            if got and any(f.startswith(inst + '.') or f.startswith(inst) for f in got):
                print('RED %s: caught (%s)' % (name, got[0]))
            else:
                print('RED %s: NOT CAUGHT' % name); rc = 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
