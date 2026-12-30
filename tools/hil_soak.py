#!/usr/bin/env python3
"""hil_soak.py -- hours of unattended play on two builds, turn about.

    tools/hil_soak.py --core build=releases/<new>.rbf --core control=releases/<old>.rbf \
        --hours 6 --minutes 12 <image on the MiSTer> [<image> ...]

One block = one build, one disc, one seeded dvd_explore walk (menus, chapter jumps, tracks, pauses,
and stretches of plain play whose late and dropped frames are counted). Every build gets the same
disc with the same seed before the next disc, and which goes first alternates, so a finding on one build has
its control beside it. Everything the walk judges is in tools/dvd_explore.py; this adds the tally.
Stops early after three blocks in a row without telemetry (the rig is gone), or when the disk is low.
"""
import argparse, json, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mister as M  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('images', nargs='+')
    ap.add_argument('--core', action='append', required=True, metavar='NAME=RBF')
    ap.add_argument('--hours', type=float, default=6)
    ap.add_argument('--minutes', type=float, default=12)
    ap.add_argument('--seed', type=int, default=1)
    a = ap.parse_args()
    base = os.path.join(HERE, 'streams', 'hil_soak', time.strftime('%Y%m%d_%H%M%S'))
    os.makedirs(base)
    cores = [c.split('=', 1) for c in a.core]
    end, n, dead = time.time() + a.hours * 3600, 0, 0
    tot = {c: dict(blocks=0, steps=0, findings=0, s=0.0, lates=0, drops=0) for c, _ in cores}
    loaded = None
    while time.time() < end and dead < 3 and shutil.disk_usage(base).free > 20e9:
        img, seed = a.images[n % len(a.images)], a.seed + n
        for name, rbf in cores if n % 2 == 0 else cores[::-1]:
            d = os.path.join(base, f'{n:03d}_{name}')
            try:
                if loaded != name:
                    M.scp(rbf, f'{M.CORE_DIR}/{M.HIL_RBF}')
                    loaded = name
                rc, o = M.ssh(f'[ -p {M.AGENT_FIFO} ] && echo UP; touch /media/fat/dvd_hil', check=False)
                if 'UP' not in o:               # gone after a reboot
                    subprocess.run([sys.executable, os.path.join(HERE, 'mister.py'), 'deploy', '--agent'], timeout=120)
                p = subprocess.run([sys.executable, os.path.join(HERE, 'dvd_explore.py'), img, '--seed', str(seed),
                                    '--minutes', str(a.minutes), '--watch', '45', '--out', d,
                                    '--opt', 'Debug Overlay=On',
                                    '--opt', 'Video Output=' + ('Progressive' if n % 3 else 'Interlaced')],
                                   capture_output=True, text=True, timeout=a.minutes * 60 + 600,
                                   env=dict(os.environ, NOTIFY_SILENT='1'))
                open(os.path.join(d, 'out.txt'), 'w').write(p.stdout + p.stderr)
                r = json.load(open(os.path.join(d, 'summary.json')))
                dead = 0
            except (Exception, SystemExit) as exc:
                print(f'{n:03d} {name}: no result: {type(exc).__name__}: {str(exc)[:200]}', flush=True)
                dead += 1
                time.sleep(60)
                continue
            t, w = tot[name], r['watched']
            t['blocks'] += 1; t['steps'] += r['steps']; t['findings'] += len(r['findings'])
            t['s'] += w['s']; t['lates'] += w['lates']; t['drops'] += w['drops']
            print(f"{time.strftime('%H:%M')} {n:03d} {name:8s} {os.path.basename(img)[:28]:28s} seed {seed} "
                  f"steps {r['steps']} watched {w['s']:.0f}s lates {w['lates']} drops {w['drops']} findings {r['findings']}",
                  flush=True)
            json.dump(tot, open(os.path.join(base, 'totals.json'), 'w'), indent=1)
        n += 1
    print('TOTALS', json.dumps(tot))
    print(base)


if __name__ == '__main__':
    main()
