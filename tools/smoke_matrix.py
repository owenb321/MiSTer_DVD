#!/usr/bin/env python3
"""smoke_matrix.py -- the release smoke test's format matrix
(.claude/skills/release-smoke/SKILL.md §4): every entry of the smoke set launched on
the rig, watched for a minute, and scored; then the same on the control build.

    tools/smoke_matrix.py run --rbf releases/X.rbf --out tools/streams/smoke/x/build
    tools/smoke_matrix.py run --rbf <control>.rbf  --out tools/streams/smoke/x/control
    tools/smoke_matrix.py compare tools/streams/smoke/x/control tools/streams/smoke/x/build
    tools/smoke_matrix.py selftest                 # the scorer's own arms, no hardware

Set: tools/.smoke_set.json, or --set FILE (any keys; null = NODATA). A row's checks:
  picture  neither shot is a flat failure colour (dvd_explore's), and the two differ,
           or telemetry says a menu/still is held. A sound-only file has no picture: there the
           HUD clock must advance between the shots.
  audio    aud_play advances
  popup    no failure popup in either shot
  pacing   lates and drops, counted by this file from the JSONL (never the summary of
           `telem --from`, whose first row can predate the core) while a picture is live and
           no menu or still is held, SETTLE_S after the first such row
  timer    the HUD shows a running clock (entries with a timeline)
A check that could not be made is NODATA, never PASS. `compare` marks what the control
passes and the build does not as a REGRESSION, and exits 1 on any.
"""
import argparse
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
SETTLE_S = 5.0          # a mount's first seconds re-arm gates by design
STALE_S = 30.0          # a first row this much older than the next is a previous core's
LATES_OK = 2            # over the scored window
MENU_KEYS = ('menu_disc', 'sstate_menu')        # started with Disc Menus on
SOUND_KEYS = ('wav', 'cdda')


def clean_rows(rows):
    rows = [r for r in rows if 't' in r and 'flags' in r]
    while len(rows) > 1 and rows[1]['t'] - rows[0]['t'] > STALE_S:
        rows = rows[1:]
    # the poller starts before the core loads, so the first rows can be the previous disc's:
    # `refreshes` going back (and not at its 16-bit wrap) is the load
    at = [i for i in range(1, len(rows))
          if rows[i].get('refreshes', 0) < rows[i - 1].get('refreshes', 0) < 65000]
    return rows[at[-1]:] if at else rows


def pacing(rows):
    """(lates, drops, seconds) over live, moving, settled telemetry."""
    def steady(r):
        f = r['flags']
        return f.get('video_live') and not (f.get('menu') or f.get('still') or f.get('pause'))
    t0 = next((r['t'] for r in rows if steady(r)), None)
    late = drop = 0
    span = 0.0
    for a, b in zip(rows, rows[1:]):
        if t0 is None or a['t'] < t0 + SETTLE_S or not (steady(a) and steady(b)):
            continue
        dl, dd = ((b[k] - a[k]) & 0xFFFF for k in ('lates', 'drops'))
        dt = b['t'] - a['t']
        if max(dl, dd) > 130 * dt + 2:
            continue                     # a counter reset, not events
        late, drop, span = late + dl, drop + dd, span + dt
    return late, drop, span


def startup(rows):
    """lates and drops from the core's load to the scored window: a note, not a verdict"""
    t0 = next((r['t'] for r in rows if r['flags'].get('video_live')), None)
    end = [r for r in rows if t0 is not None and r['t'] <= t0 + SETTLE_S]
    return f'; start {end[-1]["lates"]} late, {end[-1]["drops"]} dropped' if end else ''


def held(rows):
    n = sum(1 for r in rows if r['flags'].get('menu') or r['flags'].get('still'))
    return bool(rows) and n > len(rows) // 2


def score(key, rows, shots):
    """shots: [{'std','flat','small','elapsed','popup'}, ...] -> {check: (verdict, note)}"""
    out = {}
    rows = clean_rows(rows)
    sound = key in SOUND_KEYS
    clocks = [s.get('elapsed') for s in shots]
    if len(shots) < 2:
        out['picture'] = ('NODATA', f'{len(shots)} shot(s)')
    elif sound:
        ok = None not in clocks and clocks[0] != clocks[1]
        out['picture'] = ('PASS' if ok else 'FAIL', f'sound only; clock {clocks[0]} -> {clocks[1]}')
    else:
        flat = [s['flat'] for s in shots if s['flat']]
        moved = shots[0]['small'] != shots[1]['small']
        if flat:
            out['picture'] = ('FAIL', f'flat: {flat[0]}')
        elif moved or held(rows[-20:]):
            out['picture'] = ('PASS', 'moving' if moved else 'held (menu/still)')
        else:
            out['picture'] = ('FAIL', 'the two shots are the same')
    bad = [s['popup'] for s in shots if s.get('popup')
           and any(b in s['popup'].upper() for b in BAD)]
    out['popup'] = ('FAIL', bad[0]) if bad else (('PASS', '') if shots else ('NODATA', 'no shots'))
    if len(rows) < 20:
        out['audio'] = out['pacing'] = ('NODATA', f'{len(rows)} telemetry rows')
    else:
        n = sum((b['aud_play'] - a['aud_play']) & 0xFFFF for a, b in zip(rows, rows[1:])
                if ((b['aud_play'] - a['aud_play']) & 0xFFFF) < 40000)
        out['audio'] = ('PASS' if n > 1000 else 'FAIL', f'aud_play +{n}')
        late, drop, span = pacing(rows)
        if sound:
            out['pacing'] = ('PASS', 'no video')
        elif span < 10:
            out['pacing'] = ('NODATA', f'{span:.0f} s of moving picture')
        else:
            ok = drop == 0 and late <= LATES_OK
            out['pacing'] = ('PASS' if ok else 'FAIL', f'{late} late, {drop} dropped in {span:.0f} s{startup(rows)}')
    if None in clocks or len(clocks) < 2:
        out['timer'] = ('NODATA', 'no HUD clock read')
    else:
        out['timer'] = ('PASS' if clocks[0] != clocks[1] or held(rows[-20:]) else 'FAIL',
                        f'{clocks[0]} -> {clocks[1]}, total {shots[-1].get("total")}')
    return out


BAD = ('LINK FAIL', 'CSS ENCRYPTED', 'UNSUPPORTED', 'BAD IMAGE', 'NO CPU')


def read_shot(png):
    import numpy as np
    import dvd_explore as X
    import hud_read as H
    w, h, buf = H.load_image(png)
    a = np.frombuffer(buf, dtype=np.uint8).reshape(h, w, 3).astype(float)
    mean, std = a.mean(axis=(0, 1)), float(a.std(axis=(0, 1)).max())
    flat = None
    if std < X.FLAT_STD:
        flat = next((n for n, ref in X.FAULT_COLOURS
                     if all(abs(m - r) <= X.COLOUR_TOL for m, r in zip(mean, ref))),
                    f'colour {tuple(round(m) for m in mean)}')
    d = H.decode(H.Frame(w, h, buf))
    # the picture's lower-middle, away from the HUD row and the popup
    small = a[h // 4:h * 3 // 4:8, ::8].mean(axis=2).round(-1).tolist()
    return {'std': std, 'flat': flat, 'small': small, 'elapsed': d.get('elapsed'),
            'total': d.get('total'), 'popup': d.get('popup_text'), 'size': [w, h]}


def mister(*a, timeout=300):
    return subprocess.run([sys.executable, os.path.join(HERE, 'mister.py'), *a],
                          capture_output=True, text=True, timeout=timeout)


def cmd_run(a):
    rigs = json.load(open(os.path.join(HERE, '.mister_rigs.json')))
    share = rigs['rigs'][rigs['default']]['share_root']
    entries = {k: v for k, v in json.load(open(a.set)).items() if not k.startswith('_')}
    if a.only:
        entries = {k: v for k, v in entries.items() if k in a.only}
    os.makedirs(a.out, exist_ok=True)
    if a.rbf:
        r = mister('deploy', '--agent', '--rbf-only', '--rbf', a.rbf)
        if r.returncode:
            sys.exit('smoke_matrix: deploy failed: ' + (r.stderr or r.stdout)[-300:])
    jobs = [(k, v, None) for k, v in entries.items()]
    if entries.get('film_pacing') and not a.no_modes:
        jobs += [(f'film_pacing/{m}', entries['film_pacing'], m) for m in ('Progressive', 'Interlaced')]
    table = {}
    for name, path, mode in jobs:
        key, tag = name.split('/')[0], name.replace('/', '_')
        if not path:
            table[name] = {'all': ['NODATA', 'no image in the smoke set']}
            continue
        log = os.path.join(a.out, tag + '.jsonl')
        opts = ['--opt', 'Disc Menus=' + ('On' if key in MENU_KEYS else 'Off')]
        if mode:
            opts += ['--opt', 'Video Output=' + mode]
        rows, shots = [], []
        try:
            mister('launch', f'{share}/{path}', *opts, '--telem-log', log, '--telem-seconds', str(a.seconds))
            if os.path.exists(log):
                rows = [json.loads(x) for x in open(log)]
            for i in 'ab':
                png = os.path.join(a.out, f'{tag}_{i}.png')
                if os.path.exists(png):
                    os.remove(png)
                mister('shot', '-o', png)
                got = os.path.exists(png) and read_shot(png)
                if got and not got['elapsed'] and i == 'a':
                    mister('key', 'display')     # a toggle, and a sound-only file has it up already
                    time.sleep(1)
                    mister('shot', '-o', png)
                    got = read_shot(png)
                if got:
                    shots.append(got)
                time.sleep(4)
        except subprocess.TimeoutExpired as e:
            print(f'   {name}: harness timeout ({e.cmd[2]})')
        table[name] = score(key, rows, shots)
        print(f'{name:26} ' + '  '.join(f'{c}={v[0]}({v[1]})' for c, v in table[name].items()), flush=True)
        json.dump({'rbf': os.path.basename(a.rbf or ''), 'rows': table},
                  open(os.path.join(a.out, 'matrix.json'), 'w'), indent=1)
    return 0


def compare(ctl, new):
    """[(entry, check, control, build, tag)], regressions"""
    out, bad = [], 0
    for name in dict.fromkeys([*ctl, *new]):
        for c in dict.fromkeys([*ctl.get(name, {}), *new.get(name, {})]):
            x = ctl.get(name, {}).get(c, ('NODATA', 'no row'))
            y = new.get(name, {}).get(c, ('NODATA', 'no row'))
            tag = ''
            if x[0] == 'PASS' and y[0] != 'PASS':
                tag, bad = 'REGRESSION', bad + 1
            elif y[0] == 'FAIL':
                tag = 'fails on both' if x[0] == 'FAIL' else 'FAIL, no control'
                bad += x[0] != 'FAIL'
            elif x[0] == 'FAIL' and y[0] == 'PASS':
                tag = 'fixed'
            out.append((name, c, x, y, tag))
    return out, bad


def cmd_compare(a):
    c, n = (json.load(open(os.path.join(d, 'matrix.json')))['rows'] for d in (a.control, a.build))
    rows, bad = compare(c, n)
    print('| Entry | Check | Control | Build | |\n|---|---|---|---|---|')
    for name, ck, x, y, tag in rows:
        print(f'| {name} | {ck} | {x[0]} {x[1]} | {y[0]} {y[1]} | {tag} |')
    print(f'\n{len(rows)} checks, {bad} regression(s)')
    return 1 if bad else 0


def cmd_selftest(_a):
    def rows(n=200, late=0, drop=0, aud=60, t0=100.0, stale=False, **fl):
        r = [{'t': t0 + i * .25, 'refreshes': 15 * i, 'lates': (65530 + (late * i // (n - 1))) & 0xFFFF, 'drops': drop * i // (n - 1),
              'aud_play': (aud * i) & 0xFFFF, 'flags': {'video_live': 1, **fl}} for i in range(n)]
        return [dict(r[0], t=1.0, lates=9, aud_play=5000)] + r if stale else r

    def sh(small=1, flat=None, el='0:00:10', popup=None):
        return {'std': 50, 'flat': flat, 'small': [small], 'elapsed': el, 'total': '1:00:00', 'popup': popup}
    ok = [sh(1), sh(2, el='0:00:15')]
    fails = []

    def arm(name, got, check, want):
        if got[check][0] != want:
            fails.append(name)
        print(f'  {"ok  " if got[check][0] == want else "FAIL"} {name}: {check} {got[check]}')
    good = score('film', rows(), ok)
    for c in good:
        arm('healthy film', good, c, 'PASS')
    arm('stale first row', score('film', rows(stale=True), ok), 'pacing', 'PASS')
    prev = [dict(x, t=x['t'] - 60, refreshes=2000 + i, lates=0) for i, x in enumerate(rows(n=3))]
    arm('previous disc\'s rows, then a rough start',
        score('film', prev + [dict(x, lates=min(i, 12)) for i, x in enumerate(rows())], ok), 'pacing', 'PASS')
    arm('counter wrap', score('film', rows(late=1), ok), 'pacing', 'PASS')
    arm('20 lates', score('film', rows(late=20), ok), 'pacing', 'FAIL')
    arm('1 drop', score('film', rows(drop=1), ok), 'pacing', 'FAIL')
    arm('lates on a held still', score('film', rows(late=900, still=1), ok), 'pacing', 'NODATA')
    arm('silent', score('film', rows(aud=0), ok), 'audio', 'FAIL')
    arm('no telemetry', score('film', [], ok), 'pacing', 'NODATA')
    arm('green frame', score('film', rows(), [sh(1), sh(2, 'never written')]), 'picture', 'FAIL')
    arm('frozen film', score('film', rows(), [sh(1), sh(1)]), 'picture', 'FAIL')
    arm('menu still', score('menu_disc', rows(menu=1), [sh(1), sh(1)]), 'picture', 'PASS')
    arm('one shot', score('film', rows(), [sh(1)]), 'picture', 'NODATA')
    arm('css popup', score('film', rows(), [sh(1, popup='CSS ENCRYPTED'), sh(2)]), 'popup', 'FAIL')
    arm('wav clock runs', score('wav', rows(), [sh(1, 'black'), sh(1, 'black', '0:00:15')]), 'picture', 'PASS')
    arm('wav clock stuck', score('wav', rows(), [sh(1, 'black'), sh(1, 'black')]), 'picture', 'FAIL')
    P, F, N = ('PASS', ''), ('FAIL', ''), ('NODATA', '')
    for name, x, y, want in (('pass->fail', P, F, 1), ('pass->nodata', P, N, 1), ('fail->fail', F, F, 0),
                             ('nodata->fail', N, F, 1), ('fail->pass', F, P, 0)):
        got = compare({'e': {'c': x}}, {'e': {'c': y}})[1]
        if got != want:
            fails.append(name)
        print(f'  {"ok  " if got == want else "FAIL"} compare {name}: {got} regression(s)')
    print('smoke_matrix selftest: ' + ('FAIL ' + ', '.join(fails) if fails else 'PASS'))
    return 1 if fails else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sp = ap.add_subparsers(dest='cmd', required=True)
    p = sp.add_parser('run')
    p.add_argument('--rbf')
    p.add_argument('--out', required=True)
    p.add_argument('--set', default=os.path.join(HERE, '.smoke_set.json'))
    p.add_argument('--only', nargs='*')
    p.add_argument('--seconds', type=int, default=60)
    p.add_argument('--no-modes', action='store_true')
    p.set_defaults(fn=cmd_run)
    p = sp.add_parser('compare')
    p.add_argument('control')
    p.add_argument('build')
    p.set_defaults(fn=cmd_compare)
    sp.add_parser('selftest').set_defaults(fn=cmd_selftest)
    a = ap.parse_args()
    return a.fn(a)


if __name__ == '__main__':
    sys.exit(main())
