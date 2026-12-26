#!/usr/bin/env python3
"""fw_bench.py -- the firmware-model latency bench (docs/firmware_model.md §6).

Every phase of the firmware refactor is gated on the latencies a player feels, against
v0.12.0. This tool runs "bench" scenarios from the disc profiles (tools/hil_discs/) on
the rig, repeatedly, and scores each probe press from the nav event FIFO, whose
timestamps resolve 0.356 ms on the board's own clock:

    key_highlight   JOY -> SEL        the selected button changed (fw_bench_ev, X2)
    button_jump     JOY -> BTN_ACT    the button was activated
                    JOY -> FLUSH      the jump started streaming
                    JOY -> PIC1       the first picture after the jump's flush
    chapter_skip    JOY -> FLUSH, JOY -> PIC1
    time_seek       JOY -> FLUSH, JOY -> PIC1
    menu_entry      JOY -> FLUSH, JOY -> PIC1
    mount           FLUSH(mount) -> PIC1   (every run, from the launch)

JOY is the key arriving in the fabric, so the ssh / key daemon / Main path (2-13 ms,
not the core's) is outside every measure; it is reported separately as key_path.
SEL and PIC1 need a core built with dvd/fw_bench_ev.sv (nav_trace X2). On an older
core those measures read None, never a guess.

    tools/fw_bench.py run --disc i_robot --scenario bench --reps 10 \\
        --rbf releases/X.rbf --label v0120_a          # -> tools/streams/fw_bench/<label>/
    tools/fw_bench.py analyze tools/streams/fw_bench/<label>   # (re)score its runs
    tools/fw_bench.py compare <base> <cand> --floor <base2> --floor <base3>   # the §6 gate

The gate (decided 2026-12-23): per measure, a candidate regresses when its p95 or max
is later than the base's by more than max(noise, one display frame), where noise is
|base - base2| on the same statistic: two independent v0.12.0 runs. Every probe that
fired in the base must fire in the candidate (a missing response is a regression, not
a smaller sample).
"""
import argparse
import glob
import json
import os
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
OUT_ROOT = os.path.join(HERE, 'streams', 'fw_bench')
FRAME_S = {False: 1001 / 60000, True: 1 / 50}     # one display field: NTSC, PAL
WINDOW_S = 8.0                                     # a response later than this is "none"

# what each probe kind is scored on: (measure name, matcher over a nav event)
def _x2(ev, bit):
    if ev.get('ev') != 'X2':
        return False
    return bool((int(ev.get('raw', '0'), 16) >> bit) & 1)


def is_sel(ev):
    return _x2(ev, 25)


def is_pic1(ev):
    return _x2(ev, 24)


def is_flush(ev):
    return ev.get('ev') == 'FLUSH' and (ev.get('load') or ev.get('seek'))


def is_act(ev):
    return ev.get('ev') == 'BTN_ACT'


MEASURES = {
    'key_highlight': [('sel', is_sel)],
    'button_jump': [('act', is_act), ('flush', is_flush), ('pic1', is_pic1)],
    'chapter_skip': [('flush', is_flush), ('pic1', is_pic1)],
    'time_seek': [('flush', is_flush), ('pic1', is_pic1)],
    'menu_entry': [('flush', is_flush), ('pic1', is_pic1)],
}


def load_run(d):
    """(scenario, key events, nav events sorted by board time) of one hil_play run."""
    sc = json.load(open(os.path.join(d, 'scenario.json')))
    keys, nav = [], []
    done = None
    for ln in open(os.path.join(d, 'agent.jsonl')):
        o = json.loads(ln)
        if 'done' in o:
            done = bool(o['done'])
        if 'nav' in o:
            if 't_ev' in o['nav']:
                nav.append(o['nav'])
        elif 'key' in o and 'step' in o:
            keys.append(o)
    nav.sort(key=lambda n: n['t_ev'])
    return sc, keys, nav, done


def first(nav, t0, pred, t1):
    for n in nav:
        if n['t_ev'] < t0:
            continue
        if n['t_ev'] > t1:
            return None
        if pred(n):
            return n
    return None


def parse_time(nav, t_flush, t_pic):
    """Flush -> the last CELL or PGC event before the first picture: the reader has
    parsed its way to the cell it streams. This is the part the firmware model moves
    into C; the rest of flush -> pic1 is share I/O and decoding, which it does not
    touch and which carries most of pic1's spread (2026-12-24 baseline). Absent (not
    a miss) when the jump lands in the same cell and PGC, e.g. a short time seek."""
    last = None
    for n in nav:
        if n['t_ev'] <= t_flush:
            continue
        if n['t_ev'] > t_pic:
            break
        if n.get('ev') in ('CELL', 'PGC'):
            last = n
    return None if last is None else last['t_ev'] - t_flush


def score_run(d):
    """[{probe, idx, key_path, <measure>: seconds or None}] for one run, plus mount."""
    sc, keys, nav, done = load_run(d)
    if not done:
        # the scenario did not finish (a wait timed out, the agent died): the rest
        # of its probes never ran. Counted per run set and gated in compare(),
        # because a missing tail of rows is not a 'miss' (2026-12-24: one Castle
        # rep stalled at the VTS 3 -> 2 join and only lowered n).
        incomplete = [{'probe': 'run', 'idx': 0, 'incomplete': 1}]
    else:
        incomplete = []
    out = []
    count = {}
    for k in keys:
        st = sc['steps'][k['step']]
        probe = st.get('probe')
        if not probe:
            continue
        idx = count.get(probe, 0)
        count[probe] = idx + 1
        row = {'probe': probe, 'idx': idx, 'step': k['step']}
        joy = first(nav, k['t'] - 0.002, lambda n: n.get('ev') == 'JOY', k['t'] + 0.5)
        if joy is None:
            row['error'] = 'no JOY within 0.5 s of the press'
            out.append(row)
            continue
        row['key_path'] = joy['t_ev'] - k['t']
        nxt = next((x['t'] for x in keys if x['t'] > k['t']), k['t'] + WINDOW_S)
        t1 = min(joy['t_ev'] + WINDOW_S, nxt)
        for name, pred in MEASURES.get(probe, []):
            e = first(nav, joy['t_ev'], pred, t1)
            row[name] = None if e is None else e['t_ev'] - joy['t_ev']
        if row.get('flush') is not None and row.get('pic1') is not None:
            pz = parse_time(nav, joy['t_ev'] + row['flush'], joy['t_ev'] + row['pic1'])
            if pz is not None:
                row['parse'] = pz
        out.append(row)
    mf = first(nav, -1e18, lambda n: n.get('ev') == 'FLUSH' and n.get('mount'), 1e18)
    if mf is not None:
        p = first(nav, mf['t_ev'], is_pic1, mf['t_ev'] + 60)
        row = {'probe': 'mount', 'idx': 0, 'pic1': None if p is None else p['t_ev'] - mf['t_ev']}
        if p is not None:
            pz = parse_time(nav, mf['t_ev'], p['t_ev'])
            if pz is not None:
                row['parse'] = pz
        out.append(row)
    return out + incomplete


def pct(v, q):
    v = sorted(v)
    if not v:
        return None
    k = (len(v) - 1) * q
    lo, hi = int(k), min(int(k) + 1, len(v) - 1)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)


def summarise(rows):
    """{probe/idx/measure: {n, miss, p50, p95, max}} over all runs' rows."""
    acc = {}
    for r in rows:
        for m, v in r.items():
            if m in ('probe', 'idx', 'step', 'error'):
                continue
            key = '%s/%d/%s' % (r['probe'], r['idx'], m)
            a = acc.setdefault(key, {'v': [], 'miss': 0})
            if v is None:
                a['miss'] += 1
            else:
                a['v'].append(v)
    out = {}
    for key, a in sorted(acc.items()):
        v = a['v']
        out[key] = {'n': len(v), 'miss': a['miss'],
                    'p50': pct(v, 0.5), 'p95': pct(v, 0.95), 'max': max(v) if v else None,
                    'sd': statistics.pstdev(v) if len(v) > 1 else 0.0}
    return out


def analyze(label_dir):
    runs = sorted(d for d in glob.glob(os.path.join(label_dir, 'run_*')) if os.path.isdir(d))
    rows = []
    for d in runs:
        try:
            for r in score_run(d):
                r['run'] = os.path.basename(d)
                rows.append(r)
        except FileNotFoundError as e:
            print('  skip %s: %s' % (d, e))
    summ = summarise([{k: v for k, v in r.items() if k != 'run'} for r in rows])
    summ.pop('run/0/incomplete', None)
    res = {'runs': len(runs), 'rows': rows, 'summary': summ,
           'incomplete': sorted(r['run'] for r in rows if r.get('incomplete'))}
    meta = os.path.join(label_dir, 'meta.json')
    if os.path.exists(meta):
        res['meta'] = json.load(open(meta))
    json.dump(res, open(os.path.join(label_dir, 'bench.json'), 'w'), indent=1)
    return res


def fmt_ms(v):
    return '   -   ' if v is None else '%7.1f' % (v * 1e3)


def print_summary(res):
    if res.get('incomplete'):
        print('INCOMPLETE runs (scenario did not finish): %s' % ', '.join(res['incomplete']))
    print('%-28s %4s %4s %7s %7s %7s  (ms)' % ('measure', 'n', 'miss', 'p50', 'p95', 'max'))
    for k, s in res['summary'].items():
        print('%-28s %4d %4d %s %s %s' % (k, s['n'], s['miss'], fmt_ms(s['p50']),
                                          fmt_ms(s['p95']), fmt_ms(s['max'])))


def compare(base, cand, floor=None, pal=False):
    """[(measure, stat, base, cand, threshold, verdict)] and the overall verdict.

    floor: one more base run set, or a list of them. The noise for a stat is the largest
    spread between ANY two base sets (base included), so one quiet pair cannot set the
    threshold: two v0.12.0 sets on Castle differed by 20-140 ms on pic1, while a single
    floor set had put the threshold at one frame (docs/firmware_model.md 4e)."""
    frame = FRAME_S[pal]
    floors = [] if floor is None else (list(floor) if isinstance(floor, (list, tuple)) else [floor])
    pool = [base] + floors
    lines, bad = [], 0
    ib, ic = len(base.get('incomplete', [])), len(cand.get('incomplete', []))
    ifl = max((len(f.get('incomplete', [])) for f in floors), default=0)
    if ic > max(ib, ifl):
        lines.append(('runs', 'incomplete', ib, ic, None, 'REGRESSION (more runs did not finish)'))
        bad += 1
    for k, b in base['summary'].items():
        if k.endswith('/key_path'):
            continue                                # the harness's path, not the core's
        c = cand['summary'].get(k)
        if c is None or (b['n'] and c['n'] == 0):
            lines.append((k, 'n', b['n'], 0, None, 'REGRESSION (no response)'))
            bad += 1
            continue
        fmiss = max((f['summary'].get(k, {}).get('miss', 0) for f in floors), default=0)
        if c['miss'] > b['miss'] + fmiss:
            lines.append((k, 'miss', b['miss'], c['miss'], None, 'REGRESSION (more misses)'))
            bad += 1
        for stat in ('p50', 'p95', 'max'):
            if b[stat] is None or c[stat] is None:
                continue
            vals = [x['summary'].get(k, {}).get(stat) for x in pool]
            vals = [x for x in vals if x is not None]
            noise = (max(vals) - min(vals)) if len(vals) > 1 else 0.0
            thr = max(noise, frame)
            d = c[stat] - b[stat]
            v = 'REGRESSION' if d > thr else ('faster' if d < -thr else 'ok')
            bad += v == 'REGRESSION'
            lines.append((k, stat, b[stat], c[stat], thr, v))
    return lines, ('FAIL' if bad else 'PASS')


def cmd_run(a):
    import hil_disc
    label_dir = os.path.join(a.out or OUT_ROOT, a.label)
    os.makedirs(label_dir, exist_ok=True)
    if a.rbf:
        subprocess.run([sys.executable, os.path.join(HERE, 'mister.py'), 'deploy', '--agent',
                        '--rbf', a.rbf], check=True)
    rbf_meta = None
    if a.rbf and os.path.exists(a.rbf + '.json'):
        rbf_meta = json.load(open(a.rbf + '.json'))
    meta = {'label': a.label, 'rbf': os.path.basename(a.rbf) if a.rbf else None,
            'rbf_meta': rbf_meta, 'disc': a.disc, 'scenario': a.scenario,
            'rig': hil_disc.rig(a.rig).get('host'), 'started': time.strftime('%Y-%m-%d %H:%M:%S')}
    json.dump(meta, open(os.path.join(label_dir, 'meta.json'), 'w'), indent=1)
    have = len(glob.glob(os.path.join(label_dir, 'run_*')))
    for i in range(have, have + a.reps):
        d = os.path.join(label_dir, 'run_%03d' % i)
        print('== %s run %d/%d' % (a.label, i - have + 1, a.reps), flush=True)
        cmd = [sys.executable, os.path.join(HERE, 'hil_play.py'), 'run', '--disc', a.disc,
               '--scenario', a.scenario, '--out', d]
        if a.rig:
            cmd += ['--rig', a.rig]
        if a.capture:
            # override the scenario's capture_s: bench scenarios set it to 0
            cmd += ['--capture-s', str(a.capture)]
        else:
            cmd.append('--no-capture')
        p = subprocess.run(cmd, capture_output=True, text=True)
        with open(os.path.join(d if os.path.isdir(d) else label_dir, 'hil_play.log'), 'w') as f:
            f.write(p.stdout + p.stderr)
        if p.returncode not in (0, 2):
            print('  run failed (rc %d), see %s/hil_play.log' % (p.returncode, d))
        for r in (score_run(d) if os.path.isdir(d) else []):
            ms = ', '.join('%s %s' % (m, 'none' if v is None else '%.1f ms' % (v * 1e3))
                           for m, v in r.items() if m not in ('probe', 'idx', 'step', 'error'))
            print('  %-14s #%d  %s%s' % (r['probe'], r['idx'], ms,
                                         ('  ERROR ' + r['error']) if 'error' in r else ''), flush=True)
    res = analyze(label_dir)
    print_summary(res)


def cmd_analyze(a):
    for d in a.dirs:
        print('== %s' % d)
        print_summary(analyze(d))


def cmd_compare(a):
    def load(d):
        p = os.path.join(d, 'bench.json')
        return json.load(open(p)) if os.path.exists(p) else analyze(d)
    base, cand = load(a.base), load(a.cand)
    floor = [load(f) for f in (a.floor or [])]
    if not floor:
        print('⚠ no --floor: the threshold is one display frame, not the measured noise')
    elif len(floor) < 2:
        print('⚠ one --floor set: the gate wants three or more base sets pooled '
              '(two v0.12.0 sets can agree by luck; docs/firmware_model.md 4e)')
    lines, verdict = compare(base, cand, floor, a.pal)
    print('%-28s %-4s %8s %8s %8s  %s' % ('measure', 'stat', 'base', 'cand', 'thr', 'verdict'))
    for k, stat, b, c, thr, v in lines:
        if stat in ('n', 'miss'):
            print('%-28s %-4s %8s %8s %8s  %s' % (k, stat, b, c, '', v))
        else:
            print('%-28s %-4s %s  %s  %s  %s' % (k, stat, fmt_ms(b), fmt_ms(c), fmt_ms(thr), v))
    print('VERDICT: %s' % verdict)
    return 0 if verdict == 'PASS' else 1


def selftest():
    """The scorer and the gate on synthetic runs: a known latency is measured exactly,
    a missing response is a regression, a late p95 is a regression, noise is not."""
    import tempfile
    def mk(d, lat_sel, lat_pic, missing=False, unfinished=False):
        os.makedirs(d, exist_ok=True)
        sc = {'steps': [{'key': 'down', 'probe': 'key_highlight'},
                        {'key': 'right', 'probe': 'time_seek'}]}
        json.dump(sc, open(os.path.join(d, 'scenario.json'), 'w'))
        L = [{'done': not unfinished, 't': 99.0},
             {'nav': {'t_ev': 0.9, 'ev': 'CELL'}},          # before the mount: not its parse
             {'nav': {'t_ev': 1.0, 'ev': 'FLUSH', 'mount': 1, 'load': 1}},
             {'nav': {'t_ev': 1.5, 'ev': 'X2', 'raw': '0x%07x' % (1 << 24)}},
             {'step': 0, 'key': 'down', 't': 10.0},
             {'nav': {'t_ev': 10.003, 'ev': 'JOY'}},
             {'step': 1, 'key': 'right', 't': 20.0},
             {'nav': {'t_ev': 20.004, 'ev': 'JOY'}},
             {'nav': {'t_ev': 20.004 + 0.02, 'ev': 'FLUSH', 'seek': 1, 'load': 1}},
             {'nav': {'t_ev': 20.004 + 0.06, 'ev': 'CELL'}},
             {'nav': {'t_ev': 20.004 + 0.10, 'ev': 'PGC'}}]
        if not missing:
            L.append({'nav': {'t_ev': 10.003 + lat_sel, 'ev': 'X2', 'raw': '0x%07x' % ((1 << 25) | 3)}})
        L.append({'nav': {'t_ev': 20.004 + lat_pic, 'ev': 'X2', 'raw': '0x%07x' % (1 << 24)}})
        with open(os.path.join(d, 'agent.jsonl'), 'w') as f:
            for o in L:
                f.write(json.dumps(o) + '\n')
    ok = True
    with tempfile.TemporaryDirectory() as t:
        for lab, sels, pics, miss in (('base', [.005] * 10, [.30] * 9 + [.32], False),
                                      ('base2', [.005] * 10, [.30] * 9 + [.33], False),
                                      # a third v0.12.0 set that caught the slow mode once
                                      ('base3', [.005] * 10, [.30] * 8 + [.42, .42], False),
                                      ('same', [.005] * 10, [.30] * 9 + [.325], False),
                                      ('late', [.005] * 10, [.30] * 8 + [.40, .40], False),
                                      ('miss', [.005] * 10, [.30] * 10, True),
                                      # a median shift that leaves p95 and max alone
                                      ('bimod', [.005] * 10, [.30] * 5 + [.40] * 5, False),
                                      ('bimod2', [.005] * 10, [.30] * 5 + [.40] * 5, False),
                                      ('midshift', [.005] * 10, [.39] * 5 + [.40] * 5, False)):
            for i, (s, p) in enumerate(zip(sels, pics)):
                mk(os.path.join(t, lab, 'run_%03d' % i), s, p, missing=miss)
        for i in range(10):                         # one of ten runs did not finish
            mk(os.path.join(t, 'unfin', 'run_%03d' % i), .005, .30, unfinished=(i == 3))
        b, b2 = analyze(os.path.join(t, 'base')), analyze(os.path.join(t, 'base2'))
        s = b['summary']
        checks = [
            ('exact sel', abs(s['key_highlight/0/sel']['p50'] - 0.005) < 1e-9),
            ('exact pic1', abs(s['time_seek/0/pic1']['max'] - 0.32) < 1e-9),
            ('mount', abs(s['mount/0/pic1']['p50'] - 0.5) < 1e-9),
            ('parse = last CELL/PGC', abs(s['time_seek/0/parse']['p50'] - 0.08) < 1e-9),
            ('no CELL = absent', 'mount/0/parse' not in s),
            ('key path', abs(s['key_highlight/0/key_path']['p50'] - 0.003) < 1e-9),
            ('noise passes', compare(b, analyze(os.path.join(t, 'same')), b2)[1] == 'PASS'),
            ('late fails', compare(b, analyze(os.path.join(t, 'late')), b2)[1] == 'FAIL'),
            ('missing fails', compare(b, analyze(os.path.join(t, 'miss')), b2)[1] == 'FAIL'),
            ('self passes', compare(b, b, b2)[1] == 'PASS'),
            ('unfinished run fails', compare(b, analyze(os.path.join(t, 'unfin')), b2)[1] == 'FAIL'),
            ('pooled floor absorbs noise', compare(b, analyze(os.path.join(t, 'late')),
                                                   [b2, analyze(os.path.join(t, 'base3'))])[1] == 'PASS'),
            ('pool order irrelevant', compare(b, analyze(os.path.join(t, 'late')),
                                              [analyze(os.path.join(t, 'base3')), b2])[1] == 'PASS'),
            ('pooled: missing still fails', compare(b, analyze(os.path.join(t, 'miss')),
                                                    [b2, analyze(os.path.join(t, 'base3'))])[1] == 'FAIL'),
            ('median shift fails', compare(analyze(os.path.join(t, 'bimod')),
                                           analyze(os.path.join(t, 'midshift')),
                                           analyze(os.path.join(t, 'bimod2')))[1] == 'FAIL'),
        ]
        for name, good in checks:
            print('%s %s' % ('ok  ' if good else 'FAIL', name))
            ok &= good
    print('selftest: %s' % ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sp = ap.add_subparsers(dest='cmd', required=True)
    p = sp.add_parser('run')
    p.add_argument('--disc', required=True)
    p.add_argument('--scenario', default='bench')
    p.add_argument('--reps', type=int, default=10)
    p.add_argument('--label', required=True, help='run set name, e.g. v0120_a')
    p.add_argument('--rbf', help='deploy this core first')
    p.add_argument('--rig')
    p.add_argument('--capture', type=float, nargs='?', const=900.0, default=None, metavar='SECS',
                   help='also record the capture card (up to SECS, default 900), whatever '
                   "the scenario's capture_s says")
    p.add_argument('--out', help='root (default tools/streams/fw_bench, gitignored)')
    p = sp.add_parser('analyze')
    p.add_argument('dirs', nargs='+')
    p = sp.add_parser('compare')
    p.add_argument('base')
    p.add_argument('cand')
    p.add_argument('--floor', action='append', metavar='BASE_N',
                   help='another base run set (repeatable); the threshold is the largest '
                   'spread between any two base sets, at least one frame')
    p.add_argument('--pal', action='store_true', help='one frame = 20 ms')
    sp.add_parser('selftest')
    a = ap.parse_args()
    if a.cmd == 'run':
        return cmd_run(a)
    if a.cmd == 'analyze':
        return cmd_analyze(a)
    if a.cmd == 'compare':
        return cmd_compare(a)
    return selftest()


if __name__ == '__main__':
    sys.exit(main() or 0)
