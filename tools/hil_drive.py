#!/usr/bin/env python3
"""hil_drive.py -- play the disc that is IN THE DRIVE on two builds, turn about, and compare.

    tools/hil_drive.py --core build=releases/<new>.rbf --core control=releases/<old>.rbf \
        [--rounds 2] [--menus On] [--script dvd|tracks|steady] [--out DIR]

The other rig tools name an image; a disc in the drive has no path, it mounts by itself when the
core starts. Each run loads the core with nothing named, logs telemetry every 20 ms in the Main,
presses a fixed script of keys on the rig's own clock, takes a screenshot, and reads back the
drive's kernel errors and the Main's report log.

Reported per run: seconds from the core load to the first moving picture (or to audio, on an
audio CD); per jump, seconds from the press to the picture running again; lates, drops and
seconds of dead picture in the steady stretch; the CSS and nav flags seen.
Scripts: dvd = chapter jumps, a time seek, pause, then a steady stretch; tracks = Next/Prev for a
VCD or an audio CD; seek = time seeks only, for a one-track disc; steady = no keys. Runs alternate between the cores (the drive warms up, and
the first read of a disc is slower than the next).
"""
import argparse, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mister as M  # noqa: E402

SCRIPTS = {   # (seconds since the last press, key)
    'dvd': [(25, 'next-chapter'), (9, 'next-chapter'), (9, 'next-chapter'), (9, 'prev-chapter'),
            (9, 'right'), (9, 'right'), (9, 'left'), (9, 'pause'), (4, 'pause')],
    'tracks': [(25, 'next-chapter'), (12, 'next-chapter'), (12, 'prev-chapter'), (12, 'pause'), (4, 'pause')],
    'seek': [(24, 'right'), (6, 'right'), (6, 'left'), (6, 'right'), (6, 'left')],
    'steady': [],
}


def run(rbf, args, d):
    os.makedirs(d, exist_ok=True)
    M.scp(rbf, f'{M.CORE_DIR}/{M.HIL_RBF}')
    blob = M.build_status([('Disc Menus', args.menus), ('Trick Play', 'Off'), ('D-Pad Seek', 'On')])
    names = M.key_names()
    steps = SCRIPTS[args.script]
    keys = '\n'.join(f'sleep {dt}; echo "K {k} $(cut -d" " -f1 /proc/uptime)"; echo "keys {names[k]}" > {M.AGENT_FIFO}'
                     for dt, k in steps)
    _, out = M.ssh(f'''
[ -p {M.AGENT_FIFO} ] || {{ echo NOAGENT; exit 0; }}
[ -f {M.CFG_DIR}/{M.CFG_NAME}.hilbak ] || [ ! -f {M.CFG_DIR}/{M.CFG_NAME} ] || cp {M.CFG_DIR}/{M.CFG_NAME} {M.CFG_DIR}/{M.CFG_NAME}.hilbak
python3 -c "import sys;open('{M.CFG_DIR}/{M.CFG_NAME}','wb').write(bytes.fromhex('{blob.hex()}'))"
rm -f {M.TELEM_FAST_LOG}; echo 20 > {M.TELEM_FAST}
dmesg | wc -l > /tmp/hil_dmesg0
echo "K load $(cut -d' ' -f1 /proc/uptime)"
echo 'load_core {M.CORE_DIR}/{M.HIL_RBF}' > /dev/MiSTer_cmd
sleep {args.boot}
{keys}
echo "K steady $(cut -d' ' -f1 /proc/uptime)"
sleep {args.steady}
echo "K end $(cut -d' ' -f1 /proc/uptime)"
dmesg | tail -n +$(($(cat /tmp/hil_dmesg0)+1)) | grep -iE "sr[0-9]|I/O error" | tail -20 | sed 's/^/D /'
tail -60 /tmp/dvd_report.log | sed 's/^/R /'
''', timeout=args.boot + args.steady + sum(s for s, _ in steps) + 90)
    if 'NOAGENT' in out:
        sys.exit('hil_drive: no key daemon (mister.py deploy --agent)')
    M.cmd_shot(argparse.Namespace(out=os.path.join(d, 'end.png'), decode=True))
    M.ssh(f'rm -f {M.TELEM_FAST}\n')
    time.sleep(2.5)
    rows = M.telem_poll_collect(M.TELEM_FAST_LOG)
    open(os.path.join(d, 'log.txt'), 'w').write(out)
    with open(os.path.join(d, 'telem.jsonl'), 'w') as f:
        f.writelines(json.dumps(r) + '\n' for r in rows)
    return report(d)


def report(d):
    out = open(os.path.join(d, 'log.txt')).read()
    rows = [json.loads(l) for l in open(os.path.join(d, 'telem.jsonl'))]
    marks = [(l.split()[1], float(l.split()[2])) for l in out.splitlines() if l.startswith('K ')]
    t = dict(marks)
    res = {'rows': len(rows), 'io_errors': sum(l.startswith('D ') for l in out.splitlines())}
    live = lambda r: r['flags'].get('video_live')
    after = [r for r in rows if r['t'] > t['load'] + 1]
    first = next((b['t'] for a, b in zip(after, after[1:]) if live(b) and b['pickups'] != a['pickups']), None)
    snd = next((b['t'] for a, b in zip(after, after[1:]) if b.get('aud_play', 0) != a.get('aud_play', 0)), None)
    res['first_picture_s'] = first and round(first - t['load'], 2)
    res['first_audio_s'] = snd and round(snd - t['load'], 2)
    jumps = []
    for (k, tk), (_, tn) in zip(marks, marks[1:]):
        if k in ('load', 'steady', 'end', 'pause'):
            continue
        w = [r for r in rows if tk <= r['t'] < tn]
        off = next((i for i, r in enumerate(w) if not live(r)), None)
        on = None if off is None else next((r['t'] for r in w[off:] if live(r)), None)
        jumps.append((k, on and round(on - tk, 2)))
    res['jumps'] = jumps
    st = [r for r in rows if t['steady'] + 1 <= r['t'] <= t['end']]
    if len(st) > 4:
        s = M.telem_summary(st)
        res['steady'] = dict(lates=s['count'].get('lates'), drops=s['count'].get('drops'),
                             fps=round(s['content_fps'], 3), audio_hz=s['audio_hz'] and round(s['audio_hz'], 1),
                             gate=s['gate_closures'],
                             dead_s=round(sum(b['t'] - a['t'] for a, b in zip(st, st[1:]) if not live(b)), 2))
    fl = sorted({k for r in rows for k, v in r['flags'].items() if v is True or (isinstance(v, int) and v)})
    res['flags_seen'] = fl
    json.dump(res, open(os.path.join(d, 'result.json'), 'w'), indent=1)
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--core', action='append', default=[], metavar='NAME=RBF')
    ap.add_argument('--rounds', type=int, default=2)
    ap.add_argument('--menus', default='Off', choices=['On', 'Off'])
    ap.add_argument('--script', default='dvd', choices=sorted(SCRIPTS))
    ap.add_argument('--boot', type=int, default=20, help='seconds before the script starts')
    ap.add_argument('--steady', type=int, default=60)
    ap.add_argument('--out')
    ap.add_argument('--report', metavar='RUNDIR', help='judge a finished run again')
    a = ap.parse_args()
    if a.report:
        print(json.dumps(report(a.report), indent=1))
        return
    base = a.out or os.path.join(HERE, 'streams', 'hil_drive', time.strftime('%Y%m%d_%H%M%S'))
    for n in range(a.rounds):
        for c in a.core if n % 2 == 0 else a.core[::-1]:
            name, rbf = c.split('=', 1)
            print(f'== round {n + 1} {name}', flush=True)
            print(json.dumps(run(rbf, a, os.path.join(base, f'{n + 1}_{name}'))), flush=True)
    print('runs:', base)


if __name__ == '__main__':
    main()
