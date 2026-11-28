#!/usr/bin/env python3
"""ovs_geom.py -- golden model and table generator for dvd/ovs_geom.sv (docs/overscan.md §3, §13).

`geom()` is the geometry's equations (it mirrored the first, divider-based RTL bit for bit,
including its 12-bit wrap and guards). Since 2026-11-28 the RTL is a TABLE of those results for
the rasters the core actually produces (§13): `rom()` builds it from `geom()`, `geom_rtl()` is the
RTL's semantics (a listed geometry gives exactly `geom()`'s answer; anything else is Overscan off
with `bad` set), and the bench scores the RTL against `geom_rtl()` with !==.

  python3 tools/ovs_geom.py --selftest        check the equations against docs/overscan.md's table
  python3 tools/ovs_geom.py --vectors FILE    write the bench's vector file
  python3 tools/ovs_geom.py --rom FILE        write the ROM image (dvd/ovs_geom.mem)
"""
import argparse
import sys

M12 = 0xFFF


def muldiv(a, b, c, rnd):
    """The equations' rounding (the retired dvd/ovs_muldiv.sv): q = floor((2ab + (c if rnd)) / 2c), 13-bit saturating."""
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


# ---------------------------------------------------------------- the table (§13)
# Raster classes: (H, interlaced) -> index. Widths: W -> index. Base modes from (h, c, n).
HCLASS = {(480, 1): 0, (480, 0): 1, (576, 1): 2, (576, 0): 3, (240, 0): 4, (288, 0): 5}
WCLASS = {720: 0, 704: 1, 544: 2, 480: 3, 352: 4}
V_BASE, H_BASE = 0, 144                 # 72 vertical records x 2 words, then 90 horizontal words


def mode_of(h, c, n):
    """0 Fit, 1 Letterbox (3/4), 2 Standard Convert Fit, 3 Standard Convert Letterbox, else None."""
    if n == h and c == h:
        return 0
    if n == h and c == (h >> 1) + (h >> 2):
        return 1
    if h == 480 and n == 576 and c == 480:
        return 2
    if h == 480 and n == 576 and c == 360:
        return 3
    return None


def vaddr(lvl, hc, md):
    return V_BASE + ((lvl - 1) * 24 + hc * 4 + md) * 2


def haddr(lvl, hc, wc):
    return H_BASE + (lvl - 1) * 30 + hc * 5 + wc


def rom():
    """The 256 x 40 image. Vertical word 0: [39] valid [38:32] P_v [31:28] step_v [27:16] D
    [15:8] (u/2)*floor((H'-D)/u); word 1: [31:16] rcp_pic [15:0] rcp_con. Horizontal: [39] valid
    [20:13] P_h [5:0] step_h. A record is valid only where geom() says ok at centre."""
    img = [0] * 256
    for (h, il), hc in HCLASS.items():
        for lvl in (1, 2, 3):
            for c, n in ((h, h), ((h >> 1) + (h >> 2), h), (480, 576), (360, 576)):
                md = mode_of(h, c, n)
                if md is None:
                    continue
                g = geom(lvl, 0, 0, il, 720, h, c, n)
                if not g["ok"]:
                    continue
                u = 4 if il else 2
                pv = h - g["hpic"]
                stv = (u // 2) * ((pv // 2) // (3 * u // 2))
                slack = (u // 2) * ((g["hpic"] - g["dlines"]) // u)
                assert pv < 128 and stv < 16 and slack < 256 and g["dlines"] < 4096
                a = vaddr(lvl, hc, md)
                img[a] = (1 << 39) | (pv << 32) | (stv << 28) | (g["dlines"] << 16) | (slack << 8)
                img[a + 1] = (g["rcp_pic"] << 16) | g["rcp_con"]
            for w, wc in WCLASS.items():
                g = geom(lvl, 0, 0, il, w, h, h, h)
                if not g["ok"]:
                    continue
                ph = g["hpad_tot"]
                sth = (ph >> 1) // 3
                assert ph < 256 and sth < 64
                img[haddr(lvl, hc, wc)] = (1 << 39) | (ph << 13) | sth
    return img


_ROM = None


def geom_rtl(lvl, hp, vp, il, w, h, c, n):
    """What the table-based RTL commits: a listed geometry is geom()'s answer, the rest is off."""
    global _ROM
    if _ROM is None:
        _ROM = rom()
    off = dict(ok=0, bad=int(lvl != 0), hcon=w, hpad_tot=0, hpad_l=0, top=0, hpic=h, dlines=c,
               voff=0, nlines=n, raw_dx=0, rcp_pic=0, rcp_con=0)
    if lvl == 0:
        return off
    hc, wc, md = HCLASS.get((h, il)), WCLASS.get(w), mode_of(h, c, n)
    if hc is None or wc is None or md is None:
        return off
    va, ha = _ROM[vaddr(lvl, hc, md)], _ROM[haddr(lvl, hc, wc)]
    if not (va >> 39) or not (ha >> 39):
        return off
    g = geom(lvl, hp, vp, il, w, h, c, n)
    assert g["ok"], (lvl, hp, vp, il, w, h, c, n)
    return g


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
        g = geom_rtl(lvl, hp, vp, il, w, h, c, n)
        rows.append([cat, lvl, hp, vp, il, w, h, c, n] + [g[k] for k in OUT_ORDER])

    allpos = [(a, b) for a in range(8) for b in range(8)]
    few = [(0, 0), (3, 6), (4, 1), (7, 2), (1, 4), (6, 3)]
    # every listed geometry, every level, every position: the table must equal the equations
    for (h, il) in HCLASS:
        for w in WCLASS:
            for c, n in ((h, h), ((h >> 1) + (h >> 2), h), (480, 576), (360, 576)):
                if mode_of(h, c, n) is None:
                    continue
                for lvl in range(4):
                    for hp, vp in (allpos if lvl else few):
                        add(0, lvl, hp, vp, il, w, h, c, n)
    # unlisted geometries: Overscan must come out off, with bad set when it was requested
    for il in (0, 1):
        for h, w, c, n in ((478, 720, 478, 478), (300, 704, 300, 300), (1152, 720, 1152, 1152),
                           (480, 719, 480, 480), (480, 640, 480, 480), (240, 720, 240, 240),
                           (576, 720, 480, 576), (480, 720, 400, 480)):
            for lvl in range(4):
                g = geom_rtl(lvl, 0, 0, il, w, h, c, n)
                add(1 if (lvl and not g["ok"]) else 0, lvl, 0, 0, il, w, h, c, n)
    for r in rows:
        if r[0] == 1:
            assert r[10] == 1 and r[9] == 0, f"guard vector not bad: {r}"
    with open(path, "w") as f:
        for r in rows:
            f.write(" ".join(f"{v:x}" for v in r) + "\n")
    print(f"wrote {len(rows)} vectors to {path}")


def write_rom(path):
    img = rom()
    with open(path, "w") as f:
        f.write("// dvd/ovs_geom.sv's geometry table: GENERATED by tools/ovs_geom.py --rom. Do not edit.\n")
        for wd in img:
            f.write(f"{wd:010x}\n")
    print(f"wrote {path} ({sum(1 for wd in img if wd >> 39)} valid records of 256 words)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--vectors")
    ap.add_argument("--rom")
    a = ap.parse_args()
    rc = 0
    if a.selftest or not (a.vectors or a.rom):
        rc = selftest()
    if a.vectors:
        vectors(a.vectors)
    if a.rom:
        write_rom(a.rom)
    sys.exit(rc)


if __name__ == "__main__":
    main()
