#!/usr/bin/env python3
"""udf_vts_sweep.py HOST [image...] -- the firmware's UDF reading of VIDEO_TS (dvd/fw/rd_uvts.h, built
for the host as HOST: bench/dvd/run_uvts.sh leaves .sim/uvts/green.host) against each image's own
ISO9660 directory. Default images: every *.iso under $DVD_ISO_DIR. Reads directories only.

Prints one line per difference and a count. Images without both file systems are counted apart.
"""
import collections
import glob
import os
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from udf_dvd_fixture import slot  # noqa: E402

BS = 2048


def iso_files(f):
    """[(set, what, lba, blocks, bytes)] of VIDEO_TS, or None"""
    def recs(lba, size):
        f.seek(lba * BS)
        d = f.read(size)
        p = 0
        while p < len(d):
            n = d[p]
            if not n:
                p = (p // BS + 1) * BS
                continue
            yield d[p + 33:p + 33 + d[p + 32]].decode('latin1').split(';')[0], struct.unpack_from('<I', d, p + 2)[0], struct.unpack_from('<I', d, p + 10)[0]
            p += n
    f.seek(16 * BS)
    pvd = f.read(BS)
    if pvd[1:6] != b'CD001':
        return None
    top = [r for r in recs(*struct.unpack_from('<I4xI', pvd, 158)) if r[0] == 'VIDEO_TS']
    if not top:
        return None
    out = {}
    for n, l, s in recs(top[0][1], top[0][2]):
        try:
            k = slot(n)
        except TypeError:
            continue
        if k[0] or 'VIDEO_TS' in n:
            out[k] = (l, (s + BS - 1) // BS, s)
    return [(*k, *v) for k, v in sorted(out.items())]


def main():
    host, imgs = sys.argv[1], sys.argv[2:]
    imgs = imgs or sorted(glob.glob(os.path.join(os.path.expanduser(os.environ.get('DVD_ISO_DIR', '~/dvd-isos')), '**', '*.iso'), recursive=True))
    n = collections.Counter()
    for p in imgs:
        with open(p, 'rb') as f, tempfile.NamedTemporaryFile('w', suffix='.txt') as t:
            files = iso_files(f)
            if not files:
                n['no VIDEO_TS in ISO9660'] += 1
                continue
            t.writelines('%d %d %d %d %d\n' % r for r in files if r[4])
            t.flush()
            r = subprocess.run([host, p, '-dvd', t.name], capture_output=True, text=True)
            if r.returncode == 0:
                n['same'] += 1
                continue
            head = r.stdout.splitlines()[0].split(': ', 1)[-1] if r.stdout else r.stderr[-200:]
            got, want = set(r.stdout.splitlines()[1:]), {'%d %d %d %d %d' % x for x in files if x[4]}
            n[head if not got else 'files differ'] += 1
            print(os.path.basename(p), '|', head, '| only UDF', sorted(got - want)[:4], '| only ISO', sorted(want - got)[:4], flush=True)
    for k, v in n.most_common():
        print('%5d %s' % (v, k))


if __name__ == '__main__':
    main()
