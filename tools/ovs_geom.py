#!/usr/bin/env python3
"""ovs_geom.py -- golden model of dvd/ovs_geom.sv (the overscan geometry, docs/overscan.md §3).

Mirrors the RTL bit for bit, including its 12-bit wrap, the divider's overflow rules and the
`bad` guards, so the bench can score every output with !==.

  python3 tools/ovs_geom.py --selftest        check the model against docs/overscan.md's table
  python3 tools/ovs_geom.py --vectors FILE    write the bench's vector file
"""
import argparse
import sys

M12 = 0xFFF


def muldiv(a, b, c, rnd):
    """ovs_muldiv: (q, ovf). q = floor((2ab + (c if rnd)) / 2c), 13-bit saturating."""
    if c == 0:
        return 0x1FFF, True
    q = (2 * a * b + (c if rnd else 0)) // (2 * c)
    if q >= 1 << 13:
        return 0x1FFF, True
    return q, False


def pos_decode(code):
    """OSD code -> (negative, magnitude). 0 centre, 1..3 = +1..+3, 4..6 = -3..-1, 7 centre."""
    if code == 7 or code == 0:
        return False, 0
    if code in (4, 5, 6):
        return True, 7 - code
    return False, code


def geom(lvl, hp, vp, il, w, h, c, n):
    """Return the committed outputs as a dict, exactly as ovs_geom.sv computes them."""
    movf = False
    q, o = muldiv(h, lvl, 160 if il else 80, True)
    if il:
        pv = ((q & 0x3FF) << 2) & M12
        movf |= o or q >= 1 << 10
    else:
        pv = ((q & 0x7FF) << 1) & M12
        movf |= o or q >= 1 << 11
    q, o = muldiv(w, pv, h, True)
    ph = q & M12
    movf |= o or bool(q & 0x1000)
    hp_w = (h - pv) & M12
    q, o = muldiv(c, hp_w, (2 * h) if il else h, True)
    if il:
        dl = ((q & 0x7FF) << 1) & M12
        movf |= o or q >= 1 << 11
    else:
        dl = q & M12
        movf |= o or q >= 1 << 12
    q, _ = muldiv(pv >> 1, 1, 6 if il else 3, False)
    stv = (((q & 0x7FF) << 1) if il else q) & M12
    q, _ = muldiv(ph >> 1, 1, 3, False)
    sth = q & M12
    q, _ = muldiv(hp_w, 2048, h, True)
    rp = q & M12
    q, _ = muldiv(dl, 2048, n, True)
    rc = q & M12

    hneg, hmag = pos_decode(hp)
    vneg, vmag = pos_decode(vp)
    hsh = (((sth << 1) & M12 if hmag & 2 else 0) + (sth if hmag & 1 else 0)) & M12
    vsh = (((stv << 1) & M12 if vmag & 2 else 0) + (stv if vmag & 1 else 0)) & M12
    side_h, side_v = ph >> 1, pv >> 1
    f_padl = (side_h - hsh if hneg else side_h + hsh) & M12
    f_top = (side_v - vsh if vneg else side_v + vsh) & M12
    slack = (hp_w - dl) & M12
    f_voff = (f_top + (((slack >> 2) << 1) if il else (slack >> 1))) & M12
    f_wp = (w - ph) & M12

    g_h = h == 0 or h > 1152
    g_c = c == 0 or c > h
    g_pv = pv >= h
    g_ph = ph > 255 or ph >= w or (f_wp << 1) <= w
    g_n = n <= dl or n >= (dl << 1) or dl > hp_w
    bad = lvl != 0 and (g_h or g_c or g_pv or movf or (pv != 0 and (g_ph or g_n)))
    ok = lvl != 0 and pv != 0 and not bad
    raw = 0 if not ok else ((-hsh) & M12 if hneg else hsh)
    return dict(
        ok=int(ok), bad=int(bad),
        hcon=f_wp if ok else w, hpad_tot=ph if ok else 0, hpad_l=f_padl if ok else 0,
        top=f_top if ok else 0, hpic=hp_w if ok else h, dlines=dl if ok else c,
        voff=f_voff if ok else 0, nlines=n, raw_dx=raw,
        rcp_pic=((rp & 0x7FF) << 5) if ok else 0, rcp_con=((rc & 0x7FF) << 5) if ok else 0,
    )


OUT_ORDER = ("ok", "bad", "hcon", "hpad_tot", "hpad_l", "top", "hpic", "dlines", "voff",
             "nlines", "raw_dx", "rcp_pic", "rcp_con")


def selftest():
    """docs/overscan.md §3's table (480i/576i at W=720, centre positions)."""
    exp = {
        # (H, il, C, k): (H', W', top, pad_l, D, v_off)
        (480, 1, 480, 1): (468, 702, 6, 9, 468, 6),
        (480, 1, 480, 2): (456, 684, 12, 18, 456, 12),
        (480, 1, 480, 3): (444, 666, 18, 27, 444, 18),
        (480, 1, 360, 1): (468, 702, 6, 9, 352, 64),
        (480, 1, 360, 2): (456, 684, 12, 18, 342, 68),
        (480, 1, 360, 3): (444, 666, 18, 27, 334, 72),
        (576, 1, 576, 1): (560, 700, 8, 10, 560, 8),
        (576, 1, 576, 2): (548, 685, 14, 17, 548, 14),
        (576, 1, 576, 3): (532, 665, 22, 27, 532, 22),
        (576, 1, 432, 1): (560, 700, 8, 10, 420, 78),
        (576, 1, 432, 2): (548, 685, 14, 17, 412, 82),
        (576, 1, 432, 3): (532, 665, 22, 27, 400, 88),
        (240, 0, 240, 1): (234, 702, 3, 9, 234, 3),
        (240, 0, 240, 3): (222, 666, 9, 27, 222, 9),
    }
    bad = 0
    for (h, il, c, k), want in exp.items():
        g = geom(k, 0, 0, il, 720, h, c, h)
        got = (g["hpic"], g["hcon"], g["top"], g["hpad_l"], g["dlines"], g["voff"])
        if got != want or not g["ok"]:
            print(f"FAIL selftest H={h} il={il} C={c} k={k}: got {got} ok={g['ok']} want {want}")
            bad = 1
    # Standard Convert PAL->NTSC: N = 576 into a 480 raster.
    for c, d in ((480, (468, 456, 444)), (360, (352, 342, 334))):
        for k in (1, 2, 3):
            g = geom(k, 0, 0, 1, 720, 480, c, 576)
            if not g["ok"] or g["dlines"] != d[k - 1]:
                print(f"FAIL selftest std-convert C={c} k={k}: {g}")
                bad = 1
    print("FAIL ovs_geom selftest" if bad else "PASS ovs_geom selftest")
    return bad


def vectors(path):
    rows = []

    def add(cat, lvl, hp, vp, il, w, h, c, n):
        g = geom(lvl, hp, vp, il, w, h, c, n)
        rows.append([cat, lvl, hp, vp, il, w, h, c, n] + [g[k] for k in OUT_ORDER])

    few = [(0, 0), (3, 6), (4, 1), (7, 2), (1, 4), (6, 3)]
    allpos = [(a, b) for a in range(8) for b in range(8)]
    for il in (0, 1):
        for h in (480, 576, 240, 288, 478, 300, 1152):
            for w in (720, 704, 352, 544, 480, 719):
                for c, n in ((h, h), ((3 * h) // 4, h)):
                    pos = allpos if (w == 720 and h in (480, 576)) else few
                    for lvl in range(4):
                        for hp, vp in pos:
                            add(0, lvl, hp, vp, il, w, h, c, n)
        for w in (720, 352):                       # Standard Convert: 576 lines into 480
            for c in (480, 360):
                for lvl in range(4):
                    for hp, vp in few:
                        add(0, lvl, hp, vp, il, w, 480, c, 576)
    # Guard cases: each must come out bad (and ok = 0) when Overscan is requested.
    for il in (0, 1):
        for lvl in (1, 3):
            add(1, lvl, 0, 0, il, 720, 0, 0, 0)           # H = 0
            add(1, lvl, 0, 0, il, 720, 1200, 1200, 1200)  # H > 1152
            add(1, lvl, 0, 0, il, 720, 480, 0, 480)       # C = 0
            add(1, lvl, 0, 0, il, 720, 480, 500, 480)     # C > H
            add(1, lvl, 0, 0, il, 720, 480, 480, 400)     # N <= D
            add(1, lvl, 0, 0, il, 720, 480, 240, 480)     # N >= 2D
            hs = 40 if il else 20                         # P_h > 255 (P_v = 4 / 2)
            add(1, 3, 0, 0, il, 4095, hs, hs, hs)
    for r in rows:
        if r[0] == 1:
            assert r[10] == 1 and r[9] == 0, f"guard vector not bad: {r}"
    with open(path, "w") as f:
        for r in rows:
            f.write(" ".join(f"{v:x}" for v in r) + "\n")
    print(f"wrote {len(rows)} vectors to {path}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--vectors")
    a = ap.parse_args()
    rc = 0
    if a.selftest or not a.vectors:
        rc = selftest()
    if a.vectors:
        vectors(a.vectors)
    sys.exit(rc)


if __name__ == "__main__":
    main()
