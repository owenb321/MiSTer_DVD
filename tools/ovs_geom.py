#!/usr/bin/env python3
"""ovs_geom.py -- golden model and table generator for dvd/ovs_geom.sv (docs/overscan.md §3, §13).

`geom()` is the geometry's equations (it mirrored the first, divider-based RTL bit for bit,
including its 12-bit wrap and guards). Since 2026-11-28 the RTL is a TABLE of those results for
the rasters the core actually produces (§13): `rom()` builds it from `geom()`, `geom_rtl()` is the
RTL's semantics (a listed geometry gives exactly `geom()`'s answer; anything else is Overscan off
with `bad` set), and the bench scores the RTL against `geom_rtl()` with !==.

  python3 tools/ovs_geom.py --selftest        check the equations against docs/overscan.md's table
  python3 tools/ovs_geom.py --vectors FILE    write the bench's vector file
  python3 tools/ovs_geom.py --rom DIR         write the ROM images (dvd/ovs_geom_{v,h}.mem)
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
    """OSD code -> (negative, magnitude). 0 centre, 1..7 = +1..+7, 8..14 = -7..-1, 15 centre."""
    if code == 0 or code == 15:
        return False, 0
    if 8 <= code <= 14:
        return True, 15 - code
    return False, code


def _pv(lvl, il, h):
    """The vertical border a level gives: u*round(H*lvl/(100u)), with its overflow flag."""
    u = 4 if il else 2
    q, o = muldiv(h, lvl, 100 * u, True)
    return (q * u) & M12, (o or q * u >= 1 << 12)


def geom(lvl, hp, vp, il, w, h, c, n, lvl_h=None):
    """The geometry for V Overscan lvl and H Overscan lvl_h (percent, 1..15; 0 = that axis off;
    lvl_h defaults to lvl, the uniform case) at positions hp/vp (0..15 codes).

    Vertical: P_v = u*round(H*lvl/(100u)), u = 4 interlaced / 2 progressive;
              D = (u/2)*round(C*H'/(H*u/2)).
    Horizontal: P_h = round(W*P_v(lvl_h)/H), the border the SAME level gives vertically scaled
              by W/H, so equal levels keep the picture's aspect exactly.
    Positions move the picture in fixed steps (4 px; u lines), clamped to the border.
    An axis whose level is 0, or whose geometry is unusable, is left untouched (neutral values);
    `bad` is set when a requested axis is unusable."""
    if lvl_h is None:
        lvl_h = lvl
    u = 4 if il else 2
    pv, ov = _pv(lvl, il, h)
    pvh, ovh = _pv(lvl_h, il, h)
    q, o = muldiv(w, pvh, h, True)
    ph = q & M12
    ovh = ovh or o or bool(q & 0x1000)
    hp_w = (h - pv) & M12
    q, o = muldiv(c, hp_w, (2 * h) if il else h, True)
    if il:
        dl = ((q & 0x7FF) << 1) & M12
        ov = ov or o or q >= 1 << 11
    else:
        dl = q & M12
        ov = ov or o or q >= 1 << 12
    q, _ = muldiv(hp_w, 2048, h, True)
    rp = q & M12
    q, _ = muldiv(dl, 2048, n, True)
    rc = q & M12

    hneg, hmag = pos_decode(hp)
    vneg, vmag = pos_decode(vp)
    hsh, vsh = hmag * 4, vmag * u
    side_h, side_v = ph >> 1, pv >> 1
    f_padl = (max(side_h - hsh, 0) if hneg else min(side_h + hsh, ph)) & M12
    f_top = (max(side_v - vsh, 0) if vneg else min(side_v + vsh, pv)) & M12
    slack = (hp_w - dl) & M12
    f_voff = (f_top + (((slack >> 2) << 1) if il else (slack >> 1))) & M12
    f_wp = (w - ph) & M12

    g_h = h == 0 or h > 1152
    g_c = c == 0 or c > h
    bad_v = lvl != 0 and (g_h or g_c or pv >= h or ov or
                          (pv != 0 and (n <= dl or n >= (dl << 1) or dl > hp_w)))
    bad_h = lvl_h != 0 and (g_h or ovh or (ph != 0 and (ph > 255 or ph >= w or (f_wp << 1) <= w)))
    ok_v = lvl != 0 and pv != 0 and not bad_v
    ok_h = lvl_h != 0 and ph != 0 and not bad_h
    raw = (f_padl - side_h) & M12 if ok_h else 0
    return dict(
        ok=int(ok_v or ok_h), bad=int(bad_v or bad_h), ok_h=int(ok_h), ok_v=int(ok_v),
        hcon=f_wp if ok_h else w, hpad_tot=ph if ok_h else 0, hpad_l=f_padl if ok_h else 0,
        top=f_top if ok_v else 0, hpic=hp_w if ok_v else h, dlines=dl if ok_v else c,
        voff=f_voff if ok_v else 0, nlines=n, raw_dx=raw,
        rcp_pic=((rp & 0x7FF) << 5) if ok_v else 0, rcp_con=((rc & 0x7FF) << 5) if ok_v else 0,
    )


# ---------------------------------------------------------------- the tables (§13)
# Raster classes: (H, interlaced) -> index. Widths: W -> index. Base modes from (h, c, n).
HCLASS = {(480, 1): 0, (480, 0): 1, (576, 1): 2, (576, 0): 3, (240, 0): 4, (288, 0): 5}
WCLASS = {720: 0, 704: 1, 544: 2, 480: 3, 352: 4}
LEVELS = range(1, 16)                   # 1..15 percent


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


def vslot(hc, md):
    """16 (raster, mode) slots: Fit/Letterbox for every raster class, Standard Convert on 480i/p."""
    if md < 2:
        return hc * 2 + md
    return 12 + hc * 2 + (md - 2) if hc < 2 else None


def vaddr(lvl, hc, md):
    return ((lvl - 1) * 16 + vslot(hc, md)) * 2


def haddr(lvl, hc, wc):
    return (lvl - 1) * 30 + hc * 5 + wc


def roms():
    """(vertical 512 x 40, horizontal 512 x 9). Vertical word 0: [39] valid [38:32] P_v [27:16] D
    [15:8] (u/2)*floor((H'-D)/u); word 1: [31:16] rcp_pic [15:0] rcp_con. Horizontal: [8] valid
    [7:0] P_h. A record is valid only where geom() says ok."""
    vimg, himg = [0] * 512, [0] * 512
    for (h, il), hc in HCLASS.items():
        for lvl in LEVELS:
            for c, n in ((h, h), ((h >> 1) + (h >> 2), h), (480, 576), (360, 576)):
                md = mode_of(h, c, n)
                if md is None or vslot(hc, md) is None:
                    continue
                g = geom(lvl, 0, 0, il, 720, h, c, n)
                if not g["ok"]:
                    continue
                u = 4 if il else 2
                pv = h - g["hpic"]
                slack = (u // 2) * ((g["hpic"] - g["dlines"]) // u)
                assert pv < 128 and slack < 256 and g["dlines"] < 4096
                a = vaddr(lvl, hc, md)
                vimg[a] = (1 << 39) | (pv << 32) | (g["dlines"] << 16) | (slack << 8)
                vimg[a + 1] = (g["rcp_pic"] << 16) | g["rcp_con"]
            for w, wc in WCLASS.items():
                g = geom(lvl, 0, 0, il, w, h, h, h)
                if not g["ok"]:
                    continue
                ph = g["hpad_tot"]
                assert ph < 256
                himg[haddr(lvl, hc, wc)] = (1 << 8) | ph
    return vimg, himg


_ROMS = None


def geom_rtl(lvl, hp, vp, il, w, h, c, n, lvl_h=None):
    """What the table-based RTL commits: each axis is geom()'s answer when its record is listed
    and valid, else that axis is left untouched (and bad when it was requested)."""
    global _ROMS
    if _ROMS is None:
        _ROMS = roms()
    if lvl_h is None:
        lvl_h = lvl
    hc, wc, md = HCLASS.get((h, il)), WCLASS.get(w), mode_of(h, c, n)
    v_ok = (lvl != 0 and hc is not None and md is not None and vslot(hc, md) is not None
            and (_ROMS[0][vaddr(lvl, hc, md)] >> 39) == 1)
    h_ok = (lvl_h != 0 and hc is not None and wc is not None
            and (_ROMS[1][haddr(lvl_h, hc, wc)] >> 8) == 1)
    g = geom(lvl if v_ok else 0, hp, vp, il, w, h, c, n, lvl_h if h_ok else 0)
    assert g["ok_v"] == int(v_ok) and g["ok_h"] == int(h_ok), (lvl, lvl_h, il, w, h, c, n)
    g["bad"] = int((lvl != 0 and not v_ok) or (lvl_h != 0 and not h_ok))
    return g


OUT_ORDER = ("ok", "bad", "hcon", "hpad_tot", "hpad_l", "top", "hpic", "dlines", "voff",
             "nlines", "raw_dx", "rcp_pic", "rcp_con", "ok_h", "ok_v")


def selftest():
    """docs/overscan.md §3's table at 5 % (the former middle level), plus 10 / 15 %, W = 720."""
    exp = {
        # (H, il, C, pct): (H', W', top, pad_l, D, v_off)
        (480, 1, 480, 5): (456, 684, 12, 18, 456, 12),
        (480, 1, 360, 5): (456, 684, 12, 18, 342, 68),
        (576, 1, 576, 5): (548, 685, 14, 17, 548, 14),
        (576, 1, 432, 5): (548, 685, 14, 17, 412, 82),
        (480, 1, 480, 10): (432, 648, 24, 36, 432, 24),
        (480, 1, 480, 15): (408, 612, 36, 54, 408, 36),
        (240, 0, 240, 5): (228, 684, 6, 18, 228, 6),
    }
    bad = 0
    for (h, il, c, k), want in exp.items():
        g = geom(k, 0, 0, il, 720, h, c, h)
        got = (g["hpic"], g["hcon"], g["top"], g["hpad_l"], g["dlines"], g["voff"])
        if got != want or not g["ok"]:
            print(f"FAIL selftest H={h} il={il} C={c} {k}%: got {got} ok={g['ok']} want {want}")
            bad = 1
    # Every listed geometry is usable at every level (15 % is the ceiling by design).
    for (h, il) in HCLASS:
        for c, n in ((h, h), ((h >> 1) + (h >> 2), h), (480, 576), (360, 576)):
            md = mode_of(h, c, n)
            if md is None or vslot(HCLASS[(h, il)], md) is None:
                continue
            for k in LEVELS:
                if not geom(k, 0, 0, il, 720, h, c, n)["ok"]:
                    print(f"FAIL selftest: H={h} il={il} C={c} N={n} at {k}% is not usable")
                    bad = 1
    # Positions: fixed steps, clamped to the border (480i at 5 %: side 12 lines / 18 px).
    for hp, want in ((1, 22), (4, 34), (7, 36), (14, 14), (8, 0)):
        if geom(5, hp, 0, 1, 720, 480, 480, 480)["hpad_l"] != want:
            print(f"FAIL selftest: H Position code {hp} at 5%"); bad = 1
    for vp, want in ((1, 16), (3, 24), (7, 24), (11, 0), (14, 8)):
        if geom(5, 0, vp, 1, 720, 480, 480, 480)["top"] != want:
            print(f"FAIL selftest: V Position code {vp} at 5%"); bad = 1
    print("FAIL ovs_geom selftest" if bad else "PASS ovs_geom selftest")
    return bad


def vectors(path):
    rows = []

    def add(cat, lvl, hp, vp, il, w, h, c, n, lvl_h=None):
        lh = lvl if lvl_h is None else lvl_h
        g = geom_rtl(lvl, hp, vp, il, w, h, c, n, lh)
        rows.append([cat, lvl, hp, vp, il, w, h, c, n] + [g[k] for k in OUT_ORDER] + [lh])

    allpos = [(a, b) for a in range(16) for b in range(16)]
    few = [(0, 0), (7, 8), (8, 7), (15, 1), (1, 14), (14, 3), (3, 11), (11, 15)]
    # every listed geometry at every level: all 256 position pairs on the main rasters (W 720,
    # 480i/576i, Fit and Letterbox), eight elsewhere; the table must equal the equations
    for (h, il) in HCLASS:
        for w in WCLASS:
            for c, n in ((h, h), ((h >> 1) + (h >> 2), h), (480, 576), (360, 576)):
                md = mode_of(h, c, n)
                if md is None or vslot(HCLASS[(h, il)], md) is None:
                    continue
                full = w == 720 and il == 1 and md < 2
                for lvl in range(16):
                    for hp, vp in (allpos if (lvl and full) else few):
                        add(0, lvl, hp, vp, il, w, h, c, n)
    # independent H and V levels (every pair, centre and two corner positions), incl. one axis off
    for (h, il) in ((480, 1), (576, 1), (480, 0)):
        for c, n in ((h, h), ((h >> 1) + (h >> 2), h)):
            for lv in range(16):
                for lh in range(16):
                    for hp, vp in ((0, 0), (7, 7), (8, 14)):
                        add(0, lv, hp, vp, il, 720, h, c, n, lh)
    # unlisted geometries: Overscan must come out off, with bad set when it was requested
    for il in (0, 1):
        for h, w, c, n in ((478, 720, 478, 478), (300, 704, 300, 300), (1152, 720, 1152, 1152),
                           (480, 719, 480, 480), (480, 640, 480, 480), (240, 720, 240, 240),
                           (576, 720, 480, 576), (480, 720, 400, 480)):
            for lvl in (0, 1, 7, 15):
                g = geom_rtl(lvl, 0, 0, il, w, h, c, n)
                add(1 if (lvl and not g["ok"]) else 0, lvl, 0, 0, il, w, h, c, n)
    for r in rows:
        if r[0] == 1:
            assert r[10] == 1 and r[9] == 0, f"guard vector not bad: {r}"
    # rows: cat lvl(V) hp vp il w h c n | outputs (OUT_ORDER) | lvl_h
    with open(path, "w") as f:
        for r in rows:
            f.write(" ".join(f"{v:x}" for v in r) + "\n")
    print(f"wrote {len(rows)} vectors to {path}")


def write_roms(vpath, hpath):
    vimg, himg = roms()
    for path, img, digits, what in ((vpath, vimg, 10, "vertical"), (hpath, himg, 3, "horizontal")):
        with open(path, "w") as f:
            f.write(f"// dvd/ovs_geom.sv's {what} geometry table: GENERATED by tools/ovs_geom.py --rom. Do not edit.\n")
            for wd in img:
                f.write(f"{wd:0{digits}x}\n")
    print(f"wrote {vpath} ({sum(1 for wd in vimg if wd >> 39)} vertical records) and "
          f"{hpath} ({sum(1 for wd in himg if wd >> 8)} horizontal)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--vectors")
    ap.add_argument("--rom", metavar="DIR", help="write DIR/ovs_geom_v.mem and DIR/ovs_geom_h.mem")
    a = ap.parse_args()
    rc = 0
    if a.selftest or not (a.vectors or a.rom):
        rc = selftest()
    if a.vectors:
        vectors(a.vectors)
    if a.rom:
        write_roms(a.rom + "/ovs_geom_v.mem", a.rom + "/ovs_geom_h.mem")
    sys.exit(rc)


if __name__ == "__main__":
    main()
