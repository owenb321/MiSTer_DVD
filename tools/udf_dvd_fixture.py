#!/usr/bin/env python3
"""udf_dvd_fixture.py OUTDIR -- one DVD-Video-shaped disc, with and without its ISO9660.

genisoimage writes VIDEO_TS under both file systems. The ISO9660 directory, read here, is the
truth; the variants take it away, so a player has only UDF to go by
(docs/firmware_model.md 4q, phase 6 job 3; dvd/fw/rd_uvts.h).

  iso.img     as written: both file systems
  udf.img     the volume descriptors at sector 16 replaced by UDF's own (BEA01, NSR02, TEA01)
  hidden.img  both, but the ISO9660 root calls the directory VIDEO_TX
  order.img   udf.img with VIDEO_TS's UDF entries in reverse order
  frag.img    udf.img with VTS_02_2.VOB's two halves swapped on the disc: one file, two pieces
  big.img     udf.img with VTS_02_1.VOB exactly 1 GiB long, whose length does not fit its field and
              spills into the type's bits (Sherlock Holmes has this), and VIDEO_TS.BUP empty.
              A sparse file, for the host arm only
  truth.txt   set what lba blocks bytes, in the order the player takes them
              (set 0 = VIDEO_TS.*; what: 0 .BUP, 1 .IFO, 2 _0.VOB or VIDEO_TS.VOB, 3.. _1.VOB ..)
  frag.txt, big.txt   the same for frag.img and big.img
Every sector of every file says where it is: its LBA in four bytes, over and over.
"""
import os
import re
import struct
import subprocess
import sys

BS = 2048
FILES = {'VIDEO_TS.IFO': 6, 'VIDEO_TS.BUP': 6, 'VIDEO_TS.VOB': 9}
for vts, menu, parts in ((1, 0, [5]), (2, 7, [12, 12, 5]), (10, 3, [4, 2]), (99, 0, [3] * 9)):
    FILES['VTS_%02d_0.IFO' % vts] = 4 + vts % 3
    FILES['VTS_%02d_0.BUP' % vts] = 4 + vts % 3
    if menu:
        FILES['VTS_%02d_0.VOB' % vts] = menu
    for k, n in enumerate(parts, 1):
        FILES['VTS_%02d_%d.VOB' % (vts, k)] = n


def le32(b, o):
    return struct.unpack_from('<I', b, o)[0]


def slot(name):
    m = re.fullmatch(r'(?:VIDEO_TS|VTS_(\d\d)_(\d))\.(IFO|BUP|VOB)', name)
    return int(m[1] or 0), {'BUP': 0, 'IFO': 1, 'VOB': 2}[m[3]] + int(m[2] or 0)


def main():
    out = sys.argv[1]
    top = os.path.join(out, 'files', 'VIDEO_TS')
    os.makedirs(top, exist_ok=True)
    for n, sec in FILES.items():
        with open(os.path.join(top, n), 'wb') as f:
            f.write(b'\xff' * (sec * BS - (700 if n == 'VTS_02_3.VOB' else 0)))
    iso = os.path.join(out, 'iso.img')
    subprocess.run(['genisoimage', '-udf', '-quiet', '-o', iso, os.path.join(out, 'files')], check=True)
    img = bytearray(open(iso, 'rb').read())

    # ---- the truth: ISO9660's VIDEO_TS
    def records(lba, size):
        p = lba * BS
        while p < lba * BS + size:
            n = img[p]
            if not n:
                p = (p // BS + 1) * BS
                continue
            yield p, bytes(img[p + 33:p + 33 + img[p + 32]]).decode('latin1').split(';')[0], le32(img, p + 2), le32(img, p + 10)
            p += n
    root = next(r for r in records(le32(img, 16 * BS + 158), le32(img, 16 * BS + 166)) if r[1] == 'VIDEO_TS')
    where = {n: (l, s) for _, n, l, s in records(root[2], root[3]) if n in FILES}
    assert set(where) == set(FILES)
    for n, (l, s) in where.items():
        for sec in range(l, l + (s + BS - 1) // BS):
            img[sec * BS:(sec + 1) * BS] = struct.pack('>I', sec) * (BS // 4)
    # an IFO or a menu that nobody can parse is what the pack above gives: titles play linearly
    truth = sorted((*slot(n), l, (s + BS - 1) // BS, s) for n, (l, s) in where.items())
    open(os.path.join(out, 'truth.txt'), 'w').writelines('%d %d %d %d %d\n' % t for t in truth)
    open(iso, 'wb').write(img)

    hid = bytearray(img)
    hid[root[0] + 33:root[0] + 41] = b'VIDEO_TX'
    open(os.path.join(out, 'hidden.img'), 'wb').write(hid)

    udf = bytearray(img)
    for k in range(16, 32):
        udf[k * BS:(k + 1) * BS] = bytes(BS)
    for k, ident in enumerate((b'BEA01', b'NSR02', b'TEA01')):
        udf[(16 + k) * BS:(16 + k) * BS + 7] = b'\0' + ident + b'\x01'
    open(os.path.join(out, 'udf.img'), 'wb').write(udf)

    # ---- UDF: the partition, and VIDEO_TS's directory (the run of FIDs that names our files)
    vds = le32(udf, 256 * BS + 20)
    part = next(le32(udf, (vds + i) * BS + 188) for i in range(16) if struct.unpack_from('<H', udf, (vds + i) * BS)[0] == 5)
    fids = []
    for sec in range(part, part + 64):
        p = sec * BS
        if struct.unpack_from('<H', udf, p)[0] != 257 or fids:
            continue
        run, q = [], p
        while struct.unpack_from('<H', udf, q)[0] == 257:
            n = (38 + udf[q + 19] + struct.unpack_from('<H', udf, q + 36)[0] + 3) & ~3
            raw = bytes(udf[q + 38:q + 38 + udf[q + 19]])
            name = raw[1:].decode('latin1' if raw[:1] == b'\x08' else 'utf-16-be') if raw else ''
            run.append((q, n, name, le32(udf, q + 24)))
            q += n
        if any(r[2] in FILES for r in run):
            fids = run
    assert len(fids) == len(FILES) + 1

    order = bytearray(udf)
    order[fids[0][0]:fids[-1][0] + fids[-1][1]] = b''.join(
        bytes(udf[q:q + n]) for q, n, _, _ in fids[:1] + fids[:0:-1])
    open(os.path.join(out, 'order.img'), 'wb').write(order)

    big = bytearray(udf)
    for i in range(16):                             # room for it: both descriptor sequences
        for v in (vds, le32(udf, 256 * BS + 28)):
            if struct.unpack_from('<H', big, (v + i) * BS)[0] == 5:
                struct.pack_into('<I', big, (v + i) * BS + 192, 1 << 20)
    icb = {n: i for _, _, n, i in fids}
    fe = (part + icb['VTS_02_1.VOB']) * BS
    struct.pack_into('<Q', big, fe + 56, 1 << 30)
    struct.pack_into('<I', big, fe + 176 + le32(big, fe + 168), 1 << 30)
    fe = (part + icb['VIDEO_TS.BUP']) * BS
    struct.pack_into('<Q', big, fe + 56, 0)
    struct.pack_into('<I', big, fe + 172, 0)
    with open(os.path.join(out, 'big.img'), 'wb') as f:
        f.write(big)
        f.truncate((part + (1 << 20)) * BS)
    with open(os.path.join(out, 'big.txt'), 'w') as f:
        for t in truth:
            if t[:2] != (0, 0):
                f.write('%d %d %d %d %d\n' % (t if t[:2] != (2, 3) else (*t[:3], 1 << 19, 1 << 30)))

    frag = bytearray(udf)
    fe = (part + icb['VTS_02_2.VOB']) * BS
    assert struct.unpack_from('<H', frag, fe)[0] == 261 and struct.unpack_from('<H', frag, fe + 34)[0] & 7 == 0
    ad = fe + 176 + le32(frag, fe + 168)
    pos, half = le32(frag, ad + 4), FILES['VTS_02_2.VOB'] // 2
    struct.pack_into('<IIII', frag, ad, half * BS, pos + half, half * BS, pos)
    struct.pack_into('<I', frag, fe + 172, 16)
    open(os.path.join(out, 'frag.img'), 'wb').write(frag)
    with open(os.path.join(out, 'frag.txt'), 'w') as f:
        for t in truth:
            if t[:2] == (2, 4):
                f.write('2 4 %d %d %d\n2 4 %d %d 0\n' % (t[2] + half, half, t[4], t[2], half))
            else:
                f.write('%d %d %d %d %d\n' % t)


if __name__ == '__main__':
    main()
