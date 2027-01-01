#!/usr/bin/env python3
"""vr_fixture.py — build a synthetic DVD-VR disc image for main/tests/dvd_vr_test.cpp.

Writes, into OUTDIR:
  disc.img          a UDF 2.01 image: DVD_RTAV/VR_MANGR.IFO + DVD_RTAV/VR_MOVIE.VRO
  VR_MANGR.IFO      the same two files, loose, for the oracles (dvd-vr works on files)
  VR_MOVIE.VRO
  expected.bin      the byte stream a correct reader should serve for the disc:
                    the playable recordings joined in PROGRAM order, with the
                    16:9 recording's sequence header corrected from 4:3 to 16:9
  manifest.txt      key=value facts the C++ test reads (counts, sizes, layout)

The fixture is written to make wrong readers fail, so each quirk is deliberate:
  - program order is NOT physical order (recording E sits after B on the "disc"
    but is second in the program table);
  - a DELETED recording (D) occupies VRO space that no program references;
  - recording C is CPRM-scrambled (PES scrambling bits set; the VMGI says CPRM);
  - recording B's IFO format is 16:9 while its stream says 4:3 (dvd-vr's
    fix_mpeg2_aspect case); recording E is MPEG-1, whose aspect bits must NOT be
    touched even though its IFO aspect field is set;
  - one program has the "adjacent VOB" bit (0x80) and one has time-info entries,
    so both skips in dvd-vr's walk are exercised;
  - one VOBU size carries a high bit that the 0x3FF mask must remove;
  - the VRO is FRAGMENTED on the disc, with the fragment joins falling inside
    recordings, and 0xEE poison in the gaps so a mis-mapped read is visible.

Variants (--variant) cover the UDF refusals and the other allocation forms:
  basic, longad, efe, aed (continuation extent), anchor_end (AVDP only at N-1),
  deleted (a deleted directory entry named VR_MOVIE.VRO precedes the live one),
  videots (a DVD-Video disc that also has DVD_RTAV: must NOT be claimed),
  sparable (the Sylvania DVR90DEA's -RW layout, measured 2026-12-20: a Sparable
    map, packet 16, two sparing tables, nothing remapped, the VRO an ICB file
    type 249 "real-time file" with unrecorded extents listed past its end),
  spared (the same with two packets REMAPPED to a spare area -- the one holding
    the file system's metadata, and one that crosses VRO extents -- their
    in-place copies poisoned; the first sparing-table copy is a stale, older
    sequence that lacks the second remap),
  vat (an unsupported partition map: must NOT be claimed),
  allcprm (every recording protected: must NOT be claimed, and says why),
  wrapmark (a damaged chapter table: the last cell claims 32768 entries and inherits a
    131072-byte stride from the one before, a product of exactly 2^32, so a bound worked
    out in 32 bits passes and the reader runs off the index. Same recordings and marks).

The oracles are what keep this generator honest: tools/check_vr_oracles.sh runs
libudfread's udfcat over disc.img and pixelbeat dvd-vr over the loose files, and
both must reproduce the same files / the same expected.bin. A fixture checked only
by the reader it was written for proves nothing.
"""

import argparse
import os
import struct
import sys

BS = 2048

# ----------------------------------------------------------------- MPEG-PS content

def pack_sector(vob, idx, scrambled=False, seq_aspect=None, vobu_first=False, trap=False):
    """One 2048-byte MPEG-2 pack: pack header + one video PES carrying a marker.

    trap: the payload opens with 01 B3 -- slice data continuing the previous
    packet -- so the PES header's two trailing zero bytes (flags2, header length)
    and it read as a sequence-header start code. Bytes copied from a real
    recorder disc (Sylvania DVR90DEA, 8 such sectors in 448 MB), where an
    aspect fix that scanned whole sectors rewrote slice data (2026-12-20)."""
    ph = b"\x00\x00\x01\xBA" + bytes([0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8])
    flags1 = 0x80 | (0x10 if scrambled else 0)   # '10' + PES_scrambling_control
    payload = bytearray()
    if trap:
        payload += bytes([0x01, 0xB3, 0xC7, 0xC0, 0x34, 0x9A, 0x62, 0x35])
    if vobu_first and seq_aspect is not None:
        # sequence header: 720x480, aspect_ratio_information in the high nibble of
        # byte 7, frame_rate_code 4 (29.97) in the low nibble
        payload += b"\x00\x00\x01\xB3" + bytes([0x2D, 0x01, 0xE0, (seq_aspect << 4) | 4])
    marker = b"VRMK" + vob.encode() + struct.pack(">H", idx)
    payload += marker
    pes_len = BS - len(ph) - 6
    body_len = pes_len - 3
    payload += bytes((0x40 + (i + idx) % 64) for i in range(body_len - len(payload)))
    pes = b"\x00\x00\x01\xE0" + struct.pack(">H", pes_len) + bytes([flags1, 0x00, 0x00]) + payload
    s = ph + pes
    assert len(s) == BS
    return s

# Recordings as they sit in VR_MOVIE.VRO, in PHYSICAL order.
#   name, VOBU sizes (sectors), IFO format id, stream aspect, scrambled, referenced
VOBS = [
    ("A", [2, 3, 1], 1, 2, False, True),     # 4:3 MPEG-2
    ("D", [2, 2],    1, 2, False, False),    # deleted: never referenced
    ("B", [4, 3],    2, 2, False, True),     # IFO 16:9, stream 4:3 -> fix to 3
    ("C", [2, 2],    1, 2, True,  True),     # CPRM-scrambled
    ("E", [3],       3, 1, False, True),     # MPEG-1: aspect bits left alone
]
PROGRAM_ORDER = ["A", "E", "B", "C"]         # the program table (recording order)
CELL_ORDER    = ["C", "B", "E", "A"]         # the original PGC's cells (see build_ifo)

# ---- the timeline (docs/dvd_vr.md §8) ---------------------------------------------
# Each VOBU's length in FIELDS rides in the top six bits of its VOBU-info word, and a
# recording's e_ptm - s_ptm is exactly the field total x 1501.5 ticks (measured on
# five real IFOs from two recorders). Field counts here are small so that the rates
# land inside lin_rate's plausible band with these tiny recordings.
FIELDS = {"A": [2, 2, 2], "D": [2, 2], "B": [2, 2], "C": [2, 2], "E": [4]}
S_PTM  = {"A": 28025, "D": 4096, "B": 20761, "C": 4096, "E": 70000}   # A, B: the Sylvania's
FIELD_TICKS2 = 3003                          # two fields = one NTSC frame, 90 kHz

def dur_ticks(name):
    f = sum(FIELDS[name])
    assert f % 2 == 0, "keep the field total even: 1501.5 ticks per field"
    return f * FIELD_TICKS2 // 2

# Chapter-mark entry points (C_EPI), as PTM offsets from the recording's s_ptm. The
# traps: a mark at the very start (the recorder's 0:00.2 duplicate -- dropped), one a
# few ticks into a VOBU (lands on that VOBU's start), one exactly ON a VOBU boundary
# (belongs to the VOBU it opens), one past the recording's end (dropped), and marks on
# the CPRM recording (which is skipped, so they must not appear either).
EPOINTS = {
    "A": [0, 2 * FIELD_TICKS2 + 5],
    "E": [],
    "B": [FIELD_TICKS2, None],               # None = past e_ptm
    "C": [FIELD_TICKS2],
}

def ep_ptms(name):
    s0, d = S_PTM[name], dur_ticks(name)
    return [s0 + (d + 10 if t is None else t) for t in EPOINTS[name]]

def mark_sector(name, sizes, ptm):
    """The independent statement of the PTM -> sector rule: the VOBU whose start
    time (its field position scaled to the duration) is the last at or before
    the mark; its first sector; None if the mark is outside the recording or is
    the recording start itself."""
    s0, d = S_PTM[name], dur_ticks(name)
    t = ptm - s0
    if t < 0 or t >= d:
        return None
    total_f = sum(FIELDS[name])
    cum_f = cum_s = 0
    at = 0
    for f, sz in zip(FIELDS[name], sizes):
        if cum_f * d > t * total_f:
            break
        at = cum_s
        cum_f += f
        cum_s += sz
    return at or None

def blk10(count, ticks):
    r = (count * 900000 + ticks // 2) // ticks
    return r if 100 <= r <= 12000 else 0

def build_vro(all_cprm=False):
    vro = bytearray()
    layout = {}
    for name, sizes, fmt, asp, scr, ref in VOBS:
        scr = scr or (all_cprm and ref)
        start = len(vro) // BS
        idx = 0
        for vs in sizes:
            for k in range(vs):
                vro += pack_sector(name, start + idx, scrambled=scr, seq_aspect=asp,
                                   vobu_first=(k == 0),
                                   trap=(name == "B" and idx == 1))   # in the fixed recording
                idx += 1
        layout[name] = (start, sum(sizes), sizes, fmt, asp, scr, ref)
    return bytes(vro), layout

# ----------------------------------------------------------------- VR_MANGR.IFO

FORMATS = [
    0x4000,   # 1: MPEG-2, NTSC, 4:3, 720
    0x4400,   # 2: MPEG-2, NTSC, 16:9, 720
    0x0400,   # 3: MPEG-1, aspect field set -- must NOT be applied
]

def build_ifo(layout, cprm, wrapmark=False):
    # PGIT at 512: pgiti_t, vob_format_t[3], pgi_gi_t, vvobi_sa[], then the vvobs.
    fmts = b""
    for va in FORMATS:
        # video_attr, nr_of_audio_streams, data1, audio_attr0 (AC-3 2ch), audio_attr1, data2[50]
        fmts += struct.pack(">H", va) + bytes([1, 0]) + bytes([0x00, 0x01, 0x07]) + bytes(3) + bytes(50)
    nprog = len(PROGRAM_ORDER)
    head_len = 8 + len(fmts) + 2 + 4 * nprog
    vvobs = b""
    sa = []
    for n, name in enumerate(PROGRAM_ORDER):
        start, count, sizes, fmt, asp, scr, ref = layout[name]
        sa.append(head_len + len(vvobs))
        adjacent = (n == 1)                  # recording E carries the 0x80 adjacent-VOB block
        ntime = 1 if n == 2 else 0           # recording B carries one time_info entry
        v = struct.pack(">H", 0x80 if adjacent else 0)
        v += bytes([0x7D, 0x6C, 0x51, 0x23, 0x45])      # timestamp (2011-..)
        v += bytes([0, fmt])
        s0 = S_PTM[name]
        v += struct.pack(">IH", s0, 0) + struct.pack(">IH", s0 + dur_ticks(name), 0)   # s/e ptm
        if adjacent:
            v += bytes(12)
        v += bytes(2)                                    # the two unknown bytes dvd-vr skips
        v += struct.pack(">HHHI", ntime, len(sizes), 0, start)
        v += bytes(7) * ntime
        for k, s in enumerate(sizes):
            # the VOBU's field count above the 10-bit size: the 0x3FF mask must
            # remove it from the size, and the mark walk reads it
            v += bytes([0]) + struct.pack(">H", s | (FIELDS[name][k] << 10))
        vvobs += v
    pgit = struct.pack(">HBBI", 0, 1, len(FORMATS), 0) + fmts + struct.pack(">H", nprog)
    pgit += b"".join(struct.pack(">I", x) for x in sa) + vvobs
    pgit = pgit[:4] + struct.pack(">I", len(pgit) - 1) + pgit[8:]

    pgit_sa = 512
    # The original PGC: VMGI 260 -> an 8-byte header, then (at def_psi_sa) PG_Ns,
    # CI_SRP_Ns, the PGIs (142 bytes, dvd-vr's psi_t), the cell search pointers
    # (relative to def_psi_sa), and the cells with their entry points.
    org_sa = pgit_sa + len(pgit)
    psi_sa = org_sa + 8
    psi = struct.pack(">HH", 1, nprog)                    # PG_Ns = 1, one cell per program
    psi += bytes([0, 0]) + struct.pack(">H", nprog) + b"FIXTURE".ljust(64, b"\0") + bytes(64)
    psi += struct.pack(">HH", 1, 1) + bytes(6)
    cells = []
    # Cells in an order that is NOT the program order: a cell names its recording by
    # VOB number, and the LAST cell (whose length no next pointer bounds, so the
    # stride already measured is inherited) carries a playable mark in its SECOND entry,
    # so a wrong stride misreads it -- as on the D3 disc, whose last cell has marks.
    for name in CELL_ORDER:
        n = PROGRAM_ORDER.index(name)
        eps = ep_ptms(name)
        s0 = S_PTM[name]
        c = struct.pack(">HHH", 0, n + 1, len(eps))
        c += struct.pack(">IH", s0, 0) + struct.pack(">IH", s0 + dur_ticks(name), 0)
        for e in eps:
            c += bytes([0]) + struct.pack(">IH", e, 0)       # type, PTM[6]
        cells.append(c)
    if wrapmark:
        cells.append(struct.pack(">HHH", 0, 1, 1) + bytes(12 + 0x20000))
        cells.append(struct.pack(">HHH", 0, 1, 0x8000) + bytes(12 + 64))
        psi = psi[:2] + struct.pack(">H", len(cells)) + psi[4:]
    srp_len = 4 * len(cells)
    off = len(psi) + srp_len
    for c in cells:
        psi += struct.pack(">I", off)
        off += len(c)
    psi += b"".join(cells)
    psi = bytes([0] * 7 + [7]) + psi                      # the header, as on every sample

    total = org_sa + len(psi)
    vmgi = bytearray(512)
    vmgi[0:12] = b"DVD_RTR_VMG0"
    vmgi[12:16] = struct.pack(">I", total - 1)
    vmgi[28:32] = struct.pack(">I", total - 1)
    vmgi[32:34] = struct.pack(">H", 0x0011)
    vmgi[67] = 0x11
    vmgi[98:98 + 6] = b"DVD VR"
    vmgi[256:260] = struct.pack(">I", pgit_sa)
    vmgi[260:264] = struct.pack(">I", org_sa)
    vmgi[267] = 1 if cprm else 0
    vmgi[304:308] = struct.pack(">I", psi_sa)
    return bytes(vmgi) + pgit + psi

def expected_stream(vro, layout, all_cprm):
    out = bytearray()
    for name in PROGRAM_ORDER:
        start, count, sizes, fmt, asp, scr, ref = layout[name]
        if scr:
            continue
        for s in range(start, start + count):
            sec = bytearray(vro[s * BS:(s + 1) * BS])
            if fmt == 2:   # the 16:9 recording: header corrected to aspect 3
                # only inside the PES payload (pack 14 + PES header 9): the trap
                # sector's false start code straddles the header and is left alone
                i = sec.find(b"\x00\x00\x01\xB3", 14 + 9)
                if i >= 0:
                    sec[i + 7] = (3 << 4) | (sec[i + 7] & 0x0F)
            out += sec
    return bytes(out)

# ----------------------------------------------------------------- UDF

def crc_itu(data):
    crc = 0
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc

def tag(desc, ident, loc):
    """Fill in the 16-byte descriptor tag of a bytearray descriptor, in place."""
    body = desc[16:]
    struct.pack_into("<HHBBHHHI", desc, 0, ident, 2, 0, 0, 0, crc_itu(body), len(body), loc)
    desc[4] = sum(desc[i] for i in range(16) if i != 4) & 0xFF
    return desc

def entity(ident, suffix=b""):
    return bytes([0]) + ident.encode().ljust(23, b"\0") + suffix.ljust(8, b"\0")

def long_ad(length, lb, part=0):
    return struct.pack("<IIH", length, lb, part) + bytes(6)

def short_ad(length, pos, etype=0):
    return struct.pack("<II", (etype << 30) | length, pos)

def fid(name, lb, is_dir=False, parent=False, deleted=False):
    ch = 0x0A if parent else (0x02 if is_dir else 0x00) | (0x04 if deleted else 0)
    fi = b"" if parent else b"\x08" + name.encode()
    d = bytearray(38 + len(fi))
    struct.pack_into("<HBB", d, 16, 1, ch, len(fi))
    d[20:36] = long_ad(BS, lb)
    struct.pack_into("<H", d, 36, 0)
    d[38:] = fi
    d += bytes((4 - len(d) % 4) % 4)
    return d

def file_entry(loc, ftype, size, ads, adtype, efe=False):
    d = bytearray(BS)
    struct.pack_into("<IHHHBB", d, 16, 0, 4, 0, 1, 0, ftype)
    struct.pack_into("<H", d, 34, adtype)
    struct.pack_into("<IIIH", d, 36, 0xFFFFFFFF, 0xFFFFFFFF, 0x14A5, 1)
    struct.pack_into("<Q", d, 56, size)
    nblk = (size + BS - 1) // BS
    if efe:
        struct.pack_into("<QQ", d, 64, size, nblk)
        struct.pack_into("<I", d, 128, 1)
        d[168:200] = entity("*MiSTer DVD fixture")
        struct.pack_into("<II", d, 208, 0, len(ads))
        d[216:216 + len(ads)] = ads
        return tag(d, 266, loc)
    struct.pack_into("<Q", d, 64, nblk)
    struct.pack_into("<I", d, 108, 1)
    d[128:160] = entity("*MiSTer DVD fixture")
    struct.pack_into("<II", d, 168, 0, len(ads))
    d[176:176 + len(ads)] = ads
    return tag(d, 261, loc)

def build_image(ifo, vro, variant, outdir):
    P = 272                                  # partition start (absolute LBA)
    part = {}                                # partition block -> 2048 bytes

    videots = variant == "videots"
    adkind = {"longad": 1}.get(variant, 0)
    efe = variant == "efe"

    ifo_blocks = (len(ifo) + BS - 1) // BS
    vro_blocks = len(vro) // BS
    IFO0 = 16
    # The VRO in three fragments, with poisoned gaps, the joins mid-recording.
    cuts = [0, 5, 13, vro_blocks]
    frag_pos = []
    pos = IFO0 + ifo_blocks + 3
    for a, b in zip(cuts, cuts[1:]):
        frag_pos.append((pos, a, b - a))
        for k in range(b - a):
            part[pos + k] = vro[(a + k) * BS:(a + k + 1) * BS]
        for g in range(3):
            part[pos + (b - a) + g] = b"\xEE" * BS
        pos += (b - a) + 3
    AED = pos
    part_len = pos + 4

    # IFO data
    for k in range(ifo_blocks):
        part[IFO0 + k] = ifo[k * BS:(k + 1) * BS].ljust(BS, b"\0")

    def ad(length, lb, etype=0):
        if adkind == 1:
            return struct.pack("<II", (etype << 30) | length, lb) + struct.pack("<H", 0) + bytes(6)
        return short_ad(length, lb, etype)

    # root directory (block 3), DVD_RTAV (block 5), optional VIDEO_TS (block 10/11)
    root = fid("", 2, parent=True) + fid("DVD_RTAV", 4, is_dir=True)
    if videots:
        root += fid("VIDEO_TS", 10, is_dir=True)
    # Variant "deleted": a DELETED entry under the live name, ahead of it and
    # pointing at the wrong file (the IFO). A re-recorded file can leave exactly
    # this behind, and a reader that ignores the deleted bit finds it first.
    # ⚠ libudfread is one such reader (its _parse_dir skips only PARENT entries),
    # so this variant cannot be checked by the udfcat oracle -- which is why it is
    # a separate variant rather than part of "basic".
    rtav = fid("", 2, parent=True) + fid("VR_MANGR.IFO", 6)
    if variant == "deleted":
        rtav += fid("VR_MOVIE.VRO", 6, deleted=True)
    rtav += fid("VR_MOVIE.VRO", 7)
    for blk, data in ((3, root), (5, rtav)):
        dd = bytearray(data)
        o = 0
        while o < len(dd):          # FID tags carry their partition block as location
            lfi, liu = dd[o + 19], struct.unpack_from("<H", dd, o + 36)[0]
            n = 4 * ((38 + lfi + liu + 3) // 4)
            sub = tag(bytearray(dd[o:o + n]), 257, blk)
            dd[o:o + n] = sub
            o += n
        part[blk] = bytes(dd).ljust(BS, b"\0")
    part[2] = file_entry(2, 4, len(root), ad(len(root), 3), adkind)
    part[4] = file_entry(4, 4, len(rtav), ad(len(rtav), 5), adkind)
    if videots:
        vts = fid("", 2, parent=True)
        vd = tag(bytearray(vts), 257, 11)
        part[11] = bytes(vd).ljust(BS, b"\0")
        part[10] = file_entry(10, 4, len(vts), ad(len(vts), 11), adkind)

    sparing = variant in ("sparable", "spared")
    part[6] = file_entry(6, 5, len(ifo), ad(len(ifo), IFO0), adkind)
    frag_ads = [ad(n * BS, p) for (p, a, n) in frag_pos]
    if sparing:
        # As the recorder writes it: allocated-but-unrecorded extents listed after
        # the recorded ones, past the information length (here over the gaps).
        frag_ads += [ad(3 * BS, p + n, etype=1) for (p, a, n) in frag_pos[:2]]
    if variant == "aed":
        # the first extent inline, then a type-3 continuation to an AED holding the rest
        vro_ads = frag_ads[0] + ad(BS, AED, etype=3)
        aed = bytearray(BS)
        rest = b"".join(frag_ads[1:])
        struct.pack_into("<II", aed, 16, 0, len(rest))
        aed[24:24 + len(rest)] = rest
        part[AED] = bytes(tag(aed, 258, AED))
    else:
        vro_ads = b"".join(frag_ads)
    part[7] = file_entry(7, 249 if sparing else 5, len(vro), vro_ads, adkind, efe=efe)

    # FSD (block 0) + terminating descriptor (block 1)
    fsd = bytearray(BS)
    fsd[112:176] = b"\x00" + b"OSTA Compressed Unicode".ljust(63, b"\0")
    fsd[400:416] = long_ad(BS, 2)
    fsd[416:448] = entity("*OSTA UDF Compliant", struct.pack("<H", 0x0201))
    part[0] = bytes(tag(fsd, 256, 0))
    part[1] = bytes(tag(bytearray(BS), 8, 1))

    img = bytearray((P + part_len) * BS)
    for blk, data in part.items():
        img[(P + blk) * BS:(P + blk + 1) * BS] = data

    # Sparing (UDF 2.01 §2.2.9/§2.2.12). Packets are PLEN partition blocks; the
    # spare area follows the partition; the tables sit before it (LBA 64 and 80).
    PLEN, NSPARE, TABLES, TSIZE = 16, 8, (64, 80), 3 * BS
    remaps = []                              # (partition packet, spare slot)
    if sparing:
        spare0 = P + part_len
        img += bytes(NSPARE * PLEN * BS)
        if variant == "spared":
            # Packet 0 holds the FSD, every file entry and both directories: an
            # unapplied remap fails the mount. Packet 2 (blocks 32..47) crosses
            # VRO fragments 2 and 3 and the poisoned gap between them.
            remaps = [(32, 5), (0, 1)]       # deliberately unsorted
            assert 48 <= part_len and frag_pos[1][0] < 32 < frag_pos[2][0] + frag_pos[2][2]
            for pkt, slot in remaps:
                dst = spare0 + slot * PLEN
                img[dst * BS:(dst + PLEN) * BS] = img[(P + pkt) * BS:(P + pkt + PLEN) * BS]
                img[(P + pkt) * BS:(P + pkt + PLEN) * BS] = b"\xEE" * (PLEN * BS)

        def sparing_table(seq, live):
            t = bytearray(TSIZE)
            t[16:48] = entity("*UDF Sparing Table", struct.pack("<H", 0x0201))
            ents = []
            used = {slot for _, slot in live}
            for pkt, slot in live:
                ents.append((pkt, spare0 + slot * PLEN))
            for slot in range(NSPARE):
                if slot not in used:
                    ents.append((0xFFFFFFF1 if slot == 7 else 0xFFFFFFF0, spare0 + slot * PLEN))
            struct.pack_into("<HHI", t, 48, len(ents), 0, seq)
            for i, (o, m) in enumerate(ents):
                struct.pack_into("<II", t, 56 + 8 * i, o, m)
            # tag identifier 0; the CRC covers the whole table
            body = t[16:]
            struct.pack_into("<HHBBHHHI", t, 0, 0, 2, 0, 0, 0, crc_itu(body), len(body), TABLES[0])
            t[4] = sum(t[i] for i in range(16) if i != 4) & 0xFF
            return t
        copies = [sparing_table(1, remaps[1:]), sparing_table(2, remaps)] if remaps \
            else [sparing_table(1, []), sparing_table(1, [])]
        for loc, t in zip(TABLES, copies):
            img[loc * BS:loc * BS + TSIZE] = t

    # Volume recognition sequence
    for i, ident in enumerate((b"BEA01", b"NSR02", b"TEA01")):
        img[(16 + i) * BS:(16 + i) * BS + 7] = b"\0" + ident + b"\1"

    def put(lba, desc):
        img[lba * BS:(lba + 1) * BS] = desc

    for base in (32, 48):                    # main + reserve VDS
        pvd = bytearray(BS)
        struct.pack_into("<II", pvd, 16, 0, 0)
        pvd[24:56] = b"\x08" + b"DVDVR_FIXTURE".ljust(30, b"\0") + bytes([14])
        put(base, tag(pvd, 1, base))

        pd = bytearray(BS)
        struct.pack_into("<IHH", pd, 16, 1, 1, 0)
        pd[24:56] = entity("+NSR02")
        struct.pack_into("<III", pd, 184, 1, P, part_len)
        put(base + 1, tag(pd, 5, base + 1))

        lvd = bytearray(BS)
        struct.pack_into("<I", lvd, 16, 2)
        lvd[24:88] = b"\x00" + b"OSTA Compressed Unicode".ljust(63, b"\0")
        struct.pack_into("<I", lvd, 212, BS)
        lvd[216:248] = entity("*OSTA UDF Compliant", struct.pack("<H", 0x0201))
        lvd[248:264] = long_ad(BS, 0)
        if sparing:
            m = bytearray(64)
            m[0], m[1] = 2, 64
            m[4:36] = entity("*UDF Sparable Partition", struct.pack("<H", 0x0201))
            struct.pack_into("<HHHBBI", m, 36, 1, 0, PLEN, len(TABLES), 0, TSIZE)
            for i, loc in enumerate(TABLES):
                struct.pack_into("<I", m, 48 + 4 * i, loc)
            maps = bytes(m)
        elif variant == "vat":
            m1 = bytes([1, 6]) + struct.pack("<HH", 1, 0)
            m2 = bytearray(64)
            m2[0], m2[1] = 2, 64
            m2[4:36] = entity("*UDF Virtual Partition", struct.pack("<H", 0x0201))
            struct.pack_into("<HH", m2, 36, 1, 0)
            maps = m1 + bytes(m2)
        else:
            maps = bytes([1, 6]) + struct.pack("<HH", 1, 0)
        nmaps = 2 if variant == "vat" else 1
        struct.pack_into("<II", lvd, 264, len(maps), nmaps)
        lvd[272:304] = entity("*MiSTer DVD fixture")
        lvd[440:440 + len(maps)] = maps
        put(base + 2, tag(lvd, 6, base + 2))

        put(base + 3, tag(bytearray(BS), 8, base + 3))

    total = len(img) // BS
    avdp = bytearray(BS)
    struct.pack_into("<IIII", avdp, 16, 16 * BS, 32, 16 * BS, 48)
    if variant == "anchor_end":
        # No anchor at 256: only at N-1, which a reader finds only with the size.
        img += bytes(BS)
        total += 1
        put(total - 1, tag(avdp, 2, total - 1))
    else:
        put(256, tag(avdp, 2, 256))

    with open(os.path.join(outdir, "disc.img"), "wb") as f:
        f.write(img)
    return {
        "img_sectors": total,
        "vro_extents": len(frag_pos),
        "spared_packets": len(remaps),
        "vro_frag_cuts": ",".join(str(c) for c in cuts[1:-1]),
    }

# ----------------------------------------------------------------- main

VARIANTS = ["basic", "longad", "efe", "aed", "anchor_end", "deleted", "videots",
            "sparable", "spared", "vat", "allcprm", "wrapmark"]

def toc_entries(layout, playable):
    out, virt = [], 0
    for name in playable:
        start, count, sizes = layout[name][0], layout[name][1], layout[name][2]
        r = blk10(count, dur_ticks(name))
        out.append(f"{virt}:{r}:1")
        marks = sorted({m for m in (mark_sector(name, sizes, p) for p in ep_ptms(name)) if m})
        out += [f"{virt + m}:{r}:0" for m in marks]
        virt += count
    return out

def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("outdir")
    ap.add_argument("--variant", default="basic", choices=VARIANTS)
    a = ap.parse_args()
    os.makedirs(a.outdir, exist_ok=True)

    all_cprm = a.variant == "allcprm"
    vro, layout = build_vro(all_cprm)
    ifo = build_ifo(layout, cprm=True, wrapmark=a.variant == "wrapmark")
    exp = expected_stream(vro, layout, all_cprm)
    info = build_image(ifo, vro, a.variant, a.outdir)

    for name, data in (("VR_MANGR.IFO", ifo), ("VR_MOVIE.VRO", vro), ("expected.bin", exp)):
        with open(os.path.join(a.outdir, name), "wb") as f:
            f.write(data)

    claim = a.variant not in ("videots", "vat", "allcprm")
    playable = [n for n in PROGRAM_ORDER if not layout[n][5]]
    facts = {
        "variant": a.variant,
        "claim": int(claim),
        "programs": len(PROGRAM_ORDER),
        "playable": len(playable),
        "protected": len(PROGRAM_ORDER) - len(playable),
        "expected_sectors": len(exp) // BS,
        # virtual sector where each playable recording starts, in order
        "joins": ",".join(str(sum(layout[m][1] for m in playable[:i])) for i in range(1, len(playable))),
        # the v2 track table the Main must send: start:blk10:rec per entry
        "toc": ",".join(toc_entries(layout, playable)),
        "toc_total": len(exp) // BS,
        **info,
    }
    with open(os.path.join(a.outdir, "manifest.txt"), "w") as f:
        for k, v in facts.items():
            f.write(f"{k}={v}\n")

if __name__ == "__main__":
    main()
