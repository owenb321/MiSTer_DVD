#!/usr/bin/env python3
"""reader_trace_cmp.py -- untimed equivalence of two reader output traces.

bench/dvd/reader_trace.sv writes one line per change of the reader's kept output ports:
"<time> <hex vector>". bench/dvd/run_reader_regress.sh compares a refactor's trace with a
baseline's byte for byte, which proves cycle identity. Since phase 3 of the firmware model
(docs/firmware_model.md 4d) the reader's parse states run on the player CPU, which cannot
be cycle-identical to the FSM it replaced. This is the comparison that replaces it:

  * time stamps are dropped: only the SEQUENCE of output states is compared;
  * one relaxation: a transition s -> t that one trace makes in a single step may arrive
    in the other as a chain s -> x1 -> ... -> t, where every bit of every x holds either
    its value in s or its value in t, and each bit changes at most once on the way (the
    firmware writes, one bus access at a time, registers that the RTL wrote in one cycle).

Everything else fails: a value on any port that the other trace never holds, transitions
in a different order, a missing or an extra transition, a different final state (so a
different sector read, which is on sd_lba, fails too).

  reader_trace_cmp.py BASE.trace[.gz] NEW.trace[.gz]   exit 0 = equivalent, 1 = not
  reader_trace_cmp.py --selftest                       the comparison's own red/green arms
"""
import gzip
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


HEX = set('0123456789abcdefABCDEF')


def load(path):
    """the distinct consecutive vectors, as their hex text (X/Z digits kept: lowercase x is
    four unknown bits, uppercase X some, as Verilog's %h prints them)"""
    op = gzip.open if str(path).endswith('.gz') else open
    out = []
    with op(path, 'rt') as f:
        for line in f:
            parts = line.split()
            if len(parts) != 2:
                continue
            v = parts[1]
            if not out or out[-1] != v:
                out.append(v)
    return out


def between(x, s, t):
    """every bit of x equals s's or t's: bitwise on known hex digits; a digit with X/Z in
    any of the three must equal s's or t's digit as a symbol"""
    if len(x) != len(s) or len(x) != len(t):
        return False
    for cx, cs, ct in zip(x, s, t):
        if cx == cs or cx == ct:
            continue
        if cx in HEX and cs in HEX and ct in HEX:
            vx, vs, vt = int(cx, 16), int(cs, 16), int(ct, 16)
            if (vx ^ vs) & (vx ^ vt):
                return False
        else:
            return False
    return True


def compare(a, b):
    """None if equivalent, else (index_a, index_b, reason)"""
    if not a and not b:
        return None
    if not a or not b or a[0] != b[0]:
        return (0, 0, 'initial states differ')
    i = j = 0
    while i < len(a) - 1 or j < len(b) - 1:
        if i == len(a) - 1 or j == len(b) - 1:
            return (i, j, 'one trace ends first')
        na, nb = a[i + 1], b[j + 1]
        if na == nb:
            i += 1; j += 1
            continue
        # one side splits the other's transition
        if between(nb, a[i], na):          # b steps towards na
            j += 1
            while b[j] != na:
                if j == len(b) - 1 or not between(b[j + 1], b[j], na):
                    return (i + 1, j + 1, 'a partial step leaves the transition it splits')
                j += 1
            i += 1
            continue
        if between(na, b[j], nb):          # a steps towards nb
            i += 1
            while a[i] != nb:
                if i == len(a) - 1 or not between(a[i + 1], a[i], nb):
                    return (i + 1, j + 1, 'a partial step leaves the transition it splits')
                i += 1
            j += 1
            continue
        return (i + 1, j + 1, 'the next states differ')
    return None


def port_map():
    """[(name, lo, hi)] of reader_trace.sv's vector, from the reader's port widths"""
    try:
        tr = (ROOT / 'bench/dvd/reader_trace.sv').read_text()
        rd = (ROOT / 'dvd/dvd_iso_reader.sv').read_text()
    except OSError:
        return []
    body = tr[tr.index('wire [1023:0] vec = {'):]
    body = body[:body.index('};')]
    names = re.findall(r'`RTRACE_DUT\.(\w+)', body)
    widths = {}
    for m in re.finditer(r'^\s*(?:input|output)\s+(?:reg|wire|logic)?\s*(?:\[(\d+):(\d+)\])?\s*([\w\s,]+?)\s*[,;)]?\s*(?://.*)?$',
                         rd, re.M):
        w = int(m.group(1)) - int(m.group(2)) + 1 if m.group(1) else 1
        for n in re.split(r'[\s,]+', m.group(3).strip()):
            if n:
                widths.setdefault(n, w)
    total = sum(widths.get(n, 1) for n in names)
    out, hi = [], total - 1
    for n in names:
        w = widths.get(n, 1)
        out.append((n, hi - w + 1, hi))
        hi -= w
    return out


def field(v, lo, hi):
    """bits [hi:lo] of a hex vector text, as hex text (X if any bit unknown)"""
    n = len(v) * 4
    bits = ''.join(format(int(c, 16), '04b') if c in HEX else c.lower() * 4 for c in v)
    seg = bits[n - 1 - hi:n - lo]
    if any(c not in '01' for c in seg):
        return seg
    return hex(int(seg, 2))


def describe(x, y, pm):
    rows = []
    for n, lo, hi in pm:
        fx, fy = field(x, lo, hi), field(y, lo, hi)
        if fx != fy:
            rows.append(f'      {n}: {fx} vs {fy}')
    return '\n'.join(rows) if rows else '      (no named port differs)'


def selftest():
    fails = 0

    def arm(name, a, b, want):
        nonlocal fails
        a = [format(v, '04x') if isinstance(v, int) else v for v in a]
        b = [format(v, '04x') if isinstance(v, int) else v for v in b]
        got = compare(a, b) is None
        ok = got == want
        fails += not ok
        print(f"  [{name}] {'ok' if ok else 'FAIL'}")

    s = 0b0000
    arm('same', [s, 0b0011, 0b0111], [s, 0b0011, 0b0111], True)
    arm('split', [s, 0b0011], [s, 0b0001, 0b0011], True)                   # 2 bits, 2 steps
    arm('split-rev', [s, 0b0001, 0b0011], [s, 0b0011], True)
    arm('reorder', [s, 0b0001, 0b0011], [s, 0b0010, 0b0011], False)        # two RTL steps, swapped
    arm('swap', [s, 0b0001, 0b0000, 0b0010], [s, 0b0010, 0b0000, 0b0001], False)
    arm('extra', [s, 0b0001], [s, 0b0001, 0b0011], False)
    arm('missing', [s, 0b0001, 0b0011], [s, 0b0011, 0b0111], False)
    arm('foreign', [s, 0b0011], [s, 0b0100, 0b0011], False)                # a bit neither holds
    arm('revisit', [s, 0b0011], [s, 0b0001, 0b0000, 0b0011], False)        # a bit flips twice
    arm('value', [s, 0x10], [s, 0x11], False)
    arm('init', [1, 2], [0, 2], False)
    arm('x-split', ['00x0', '11x0'], ['00x0', '01x0', '11x0'], True)       # known bits beside X
    arm('x-change', ['00x0', '0010'], ['00x0', '0000', '0010'], False)     # X digit's own path
    arm('x-same', ['0X00', '0X10'], ['0X00', '0X10'], True)
    print('reader_trace_cmp selftest:', 'PASS' if not fails else f'FAIL ({fails})')
    return 1 if fails else 0


def main(argv):
    if argv[1:] == ['--selftest']:
        return selftest()
    if len(argv) != 3:
        print(__doc__)
        return 2
    a, b = load(argv[1]), load(argv[2])
    r = compare(a, b)
    if r is None:
        print(f'reader_trace_cmp: EQUIVALENT ({len(a)} vs {len(b)} states)')
        return 0
    i, j, why = r
    print(f'reader_trace_cmp: DIFFERENT at state {i} (base) / {j} (new): {why}')
    pm = port_map()
    if i < len(a) and j < len(b):
        print(describe(a[i], b[j], pm))
    for k in range(max(0, i - 2), min(len(a), i + 3)):
        print(f'   base[{k}] vs prev: ' + (describe(a[k - 1], a[k], pm).strip() if k else 'initial'))
    for k in range(max(0, j - 2), min(len(b), j + 3)):
        print(f'   new[{k}] vs prev: ' + (describe(b[k - 1], b[k], pm).strip() if k else 'initial'))
    return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
