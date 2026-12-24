#!/usr/bin/env python3
"""fw_ifo.py -- one VTS IFO out of a disc image, for the firmware benches.

Writes the first --max bytes of VTS_<nn>_0.IFO as $readmemh words (little-endian, one
32-bit word per line) for bench/dvd/fw_cpu_tb.sv's +IFO sector-buffer region, and the
raw bytes beside it (-o x.hex also writes x.bin) for the firmware's host build.
Disc data is never committed: run this from $DVD_ISO_DIR into .sim/.

Usage: fw_ifo.py <disc.iso> --vts N -o .sim/fw/vts.hex [--max 65536]
       fw_ifo.py --specmax -o .sim/fw/specmax.hex
       (a synthetic VTSI whose one PGC is at every spec maximum: 255 cells, 99
        programs, 128 commands; the benches' worst case, no disc needed)
"""
import argparse, os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import nav_extract as ne  # noqa: E402


def vts_ifo(iso, vts, maxb):
    with open(iso, 'rb') as f:
        f.seek(16 * 2048)
        pvd = f.read(2048)
        if pvd[1:6] != b'CD001':
            sys.exit('fw_ifo: not an ISO9660 image')
        root = (struct.unpack('<I', pvd[158:162])[0], struct.unpack('<I', pvd[166:170])[0])
        vdir = next(((e, l) for n, e, l in ne.walk_dir(f, *root) if n.startswith(b'VIDEO_TS')), None)
        if not vdir:
            sys.exit('fw_ifo: no VIDEO_TS')
        want = b'VTS_%02d_0.IFO' % vts
        ifo = next(((e, l) for n, e, l in ne.walk_dir(f, *vdir) if n.startswith(want)), None)
        if not ifo:
            sys.exit('fw_ifo: no %s' % want.decode())
        f.seek(ifo[0] * 2048)
        return f.read(min(ifo[1], maxb))


def specmax():
    b = bytearray(65536)
    b[0:12] = b'DVDVIDEO-VTS'
    struct.pack_into('>I', b, 0xcc, 1)                  # VTS_PGCIT at sector 1
    pgcit = 2048
    struct.pack_into('>HHI', b, pgcit, 1, 0, 0)         # one search pointer
    struct.pack_into('>I', b, pgcit + 12, 16)           # its PGC, 16 bytes in
    o = pgcit + 16
    b[o + 2], b[o + 3] = 99, 255                        # programs, cells
    b[o + 4:o + 8] = bytes([0x02, 0x15, 0x30, 0xc0])    # 2:15:30
    cmd_o, ncmd = 0xec, 128
    map_o = cmd_o + 8 + 8 * ncmd
    cpb_o = map_o + 100
    struct.pack_into('>HHHH', b, o + 0xe4, cmd_o, map_o, cpb_o, cpb_o + 24 * 255)
    struct.pack_into('>HHHH', b, o + cmd_o, 40, 40, 48, 8 + 8 * ncmd - 1)
    for k in range(ncmd):
        b[o + cmd_o + 8 + 8 * k:o + cmd_o + 16 + 8 * k] = bytes((k * 7 + i) & 255 for i in range(8))
    for i in range(99):
        b[o + map_o + i] = 1 + 2 * i
    for i in range(255):
        struct.pack_into('>IIIIII', b, o + cpb_o + 24 * i, i, 0x00012345 + i,
                         1000 * i, 1000 * i + 10, 1000 * i + 900, 1000 * i + 999)
    return bytes(b)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('iso', nargs='?')
    ap.add_argument('--vts', type=int)
    ap.add_argument('--specmax', action='store_true')
    ap.add_argument('-o', '--out', required=True)
    ap.add_argument('--max', type=int, default=65536)
    a = ap.parse_args()
    if a.specmax:
        b = specmax()
    elif a.iso and a.vts:
        b = vts_ifo(a.iso, a.vts, a.max)
    else:
        ap.error('give <disc.iso> --vts N, or --specmax')
    b += b'\0' * (-len(b) % 4)
    with open(a.out, 'w') as f:
        f.write(''.join('%08x\n' % int.from_bytes(b[i:i + 4], 'little') for i in range(0, len(b), 4)))
    open(os.path.splitext(a.out)[0] + '.bin', 'wb').write(b)
    print('fw_ifo: %s, %d bytes' % ('spec maximum' if a.specmax else 'VTS_%02d_0.IFO' % a.vts, len(b)))


if __name__ == '__main__':
    main()
