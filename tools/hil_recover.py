#!/usr/bin/env python3
"""hil_recover.py -- stop the player CPU on the board and see the core come back by itself.

    USE_DOCKER=1 tools/fw_hang_rbf.sh 1 2 3 6
    tools/hil_recover.py <disc.iso on the MiSTer> --kinds 1 2 3 [--drive] [--when play menu load]

docs/firmware_model.md 4r. The cores are the shipped build with only the firmware swapped, for one
that stops on the A-B Repeat key (kinds 1..5) or at every mount (6). For each kind and moment:
load the disc, press, and judge from 20 ms telemetry:
  [bite]  flags.fw_restart rises within 0.4..1.0 s of the press (never, without a press)
  [back]  the picture stops and runs again (kind 6: it does not, and the core stays up at the logo)
  [keys]  Next Chapter after that moves the picture again (play, load; Disc Menus Off)
  [menu]  a menu with live buttons is up again (menu; Disc Menus On)
Needs a Main that reports flags.fw_restart, deployed with the key daemon.
"""
import argparse, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mister as M  # noqa: E402


def run(kind, when, a, d):
    os.makedirs(d, exist_ok=True)
    M.scp(os.path.join(HERE, '..', '.sim', 'hang', f'DVD_hang{kind}.rbf'), f'{M.CORE_DIR}/{M.HIL_RBF}')
    blob = M.build_status([('Disc Menus', 'On' if when == 'menu' else 'Off')])
    k = M.key_names()
    pre = {'play': a.play_s, 'menu': a.menu_s, 'load': a.load_s}[when]
    if a.drive:
        load = f'{M.CORE_DIR}/{M.HIL_RBF}'
    else:
        load = f'{M.CORE_DIR}/{M.HIL_MGL}'
    mgl = (f'<mistergamedescription>\n<rbf>{os.path.basename(M.CORE_DIR)}/{M.HIL_RBF[:-4]}</rbf>\n'
           f'<file delay="1" type="s" index="0" path="{a.image}"/>\n</mistergamedescription>\n')
    press = '' if kind == 6 else f'echo "K press $(cut -d" " -f1 /proc/uptime)"; echo "key {k["a-b-repeat"]} 60" > {M.AGENT_FIFO}'
    _, out = M.ssh(f'''
[ -p {M.AGENT_FIFO} ] || {{ echo NOAGENT; exit 0; }}
[ -f {M.CFG_DIR}/{M.CFG_NAME}.hilbak ] || [ ! -f {M.CFG_DIR}/{M.CFG_NAME} ] || cp {M.CFG_DIR}/{M.CFG_NAME} {M.CFG_DIR}/{M.CFG_NAME}.hilbak
python3 -c "import sys;open('{M.CFG_DIR}/{M.CFG_NAME}','wb').write(bytes.fromhex('{blob.hex()}'))"
cat > {M.CORE_DIR}/{M.HIL_MGL} <<'E'
{mgl}E
rm -f {M.TELEM_FAST_LOG}; echo 20 > {M.TELEM_FAST}
echo "K core $(cut -d' ' -f1 /proc/uptime)"
echo 'load_core {load}' > /dev/MiSTer_cmd
# from the moment the disc is in the core: the first telemetry row with media
for i in $(seq 1 400); do sleep 0.05; grep -q '"media":1' {M.TELEM_FAST_LOG} 2>/dev/null && break; done
echo "K media $(cut -d' ' -f1 /proc/uptime)"
sleep {pre}
{press}
sleep {a.menu_s if when == 'menu' else 12}
echo "K next $(cut -d' ' -f1 /proc/uptime)"
{'' if when == 'menu' else f'echo "keys {k["next-chapter"]}" > {M.AGENT_FIFO}'}
sleep 8
echo "K end $(cut -d' ' -f1 /proc/uptime)"
grep "player CPU" /tmp/dvd_report.log | sed 's/^/R /'
''', timeout=pre + 120)
    if 'NOAGENT' in out:
        sys.exit('hil_recover: no key daemon (mister.py deploy --agent)')
    M.cmd_shot(argparse.Namespace(out=os.path.join(d, 'end.png'), decode=False))
    M.ssh(f'rm -f {M.TELEM_FAST}\n')
    time.sleep(2.5)
    rows = M.telem_poll_collect(M.TELEM_FAST_LOG)
    open(os.path.join(d, 'log.txt'), 'w').write(out)
    with open(os.path.join(d, 'telem.jsonl'), 'w') as f:
        f.writelines(json.dumps(r) + '\n' for r in rows)
    return judge(kind, when, d)


def judge(kind, when, d):
    out = open(os.path.join(d, 'log.txt')).read()
    rows = [json.loads(l) for l in open(os.path.join(d, 'telem.jsonl'))]
    t = {l.split()[1]: float(l.split()[2]) for l in out.splitlines() if l.startswith('K ')}
    t0 = t.get('press', t['media'])
    rows = [r for r in rows if r['t'] > t['core'] + 1]
    pics = lambda lo, hi: [b['t'] for a, b in zip(rows, rows[1:])
                           if lo <= b['t'] < hi and b['flags']['video_live'] and b['pickups'] != a['pickups']]
    bite = next((r['t'] for r in rows if r['flags'].get('fw_restart')), None)
    res = {'kind': kind, 'when': when, 'live_at_press': bool(pics(t0 - 0.5, t0)),
           'bite_s': bite and round(bite - t0, 2), 'log': 'R ' in out}
    ok = bite is not None and res['log'] and (kind == 6 or 0.4 <= bite - t0 <= 1.0)
    # play: moving at the press; menu: a menu; load: no picture yet
    at = [r for r in rows if r['t'] <= t0][-1:]
    if kind != 6:
        ok &= {'play': res['live_at_press'], 'load': not res['live_at_press'],
               'menu': bool(at and at[0]['flags']['menu'])}[when]
    if bite:
        dark = next((r['t'] for r in rows if r['t'] >= bite and not r['flags']['video_live']), None)
        again = pics(dark or bite, t['next'])
        res['dark'] = dark is not None
        res['back_s'] = again and round(again[0] - t0, 2) or None
        ok &= (dark is not None) and (bool(again) == (kind != 6))
        if when == 'menu':
            last = rows[-1]['flags']
            res['menu_again'] = bool(last['menu'] and last['video_live'])
            ok &= res['menu_again']
        elif kind != 6:
            nx = [r for r in rows if t['next'] <= r['t'] <= t['end']]
            off = next((r['t'] for r in nx if not r['flags']['video_live']), None)
            res['next_works'] = off is not None and bool(pics(off, t['end']))
            ok &= res['next_works']
    res['verdict'] = 'PASS' if ok else 'FAIL'
    json.dump(res, open(os.path.join(d, 'result.json'), 'w'), indent=1)
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('image', nargs='?', default='')
    ap.add_argument('--drive', action='store_true', help='the disc in the drive, not an image')
    ap.add_argument('--kinds', type=int, nargs='+', default=[1, 2, 3])
    ap.add_argument('--when', nargs='+', default=['play', 'menu', 'load'], choices=['play', 'menu', 'load'])
    ap.add_argument('--play-s', type=float, default=15)
    ap.add_argument('--menu-s', type=float, default=30, help='seconds until the disc is at a menu')
    ap.add_argument('--load-s', type=float, default=0.1, help='seconds after the mount: before the first picture')
    a = ap.parse_args()
    base = os.path.join(HERE, 'streams', 'hil_recover', time.strftime('%Y%m%d_%H%M%S'))
    bad = 0
    for k in a.kinds:
        for w in (['play'] if k == 6 else a.when):
            r = run(k, w, a, os.path.join(base, f'{w}_{k}'))
            bad += r['verdict'] != 'PASS'
            print(json.dumps(r), flush=True)
    print('RESULT:', 'FAIL' if bad else 'PASS', base)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
