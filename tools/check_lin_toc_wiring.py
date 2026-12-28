#!/usr/bin/env python3
"""check_lin_toc_wiring.py -- the track-table seams in dvd/emu.sv (format v2).

The table (dvd/cdda_toc.sv; since the firmware port, its store dvd/toc_store.sv and its
walk dvd/fw/toc.h, whose ports keep cdda_toc's names) used to be audio-CD-only: every consumer in emu.sv
was gated on cdda_tracks_on = cdda_mode && valid. Format v2 (docs/dvd_vr.md §8)
serves DVD-VR discs, VCD spans and flat files too, so the generic consumers now
take toc_nav_on (valid && kind != flat). The modules' own benches are HANDED
these values and cannot see a wrong wire, and emu.sv has no bench, so:

    toc_skip_ev chap_pulse & toc_nav_on   (cdda_toc's .skip_req, now the firmware's
               EV_TOC_SKIP; was & cdda_mode_w: no VR skips)
    toc_store  .nav_on/.cur_blk10/.kind -> toc_nav_w / toc_blk10_w / toc_kind_w
    lin_rate   (player firmware since phase 2: dvd/fw/linrate.h, behind fw_io)
               IN_LIN_CTL carries toc_blk10_w            (the Main's exact rate)
               lin_pos_blk (EV_DAT 2) re-based on the recording under toc_nav_on; the IN
               words the firmware re-bases itself (read_lin_in, under IN_TOC_HDR's
               TOC_H_NAV = toc_nav_w: check_fw_io_wiring.py)
    scrub_ctrl .title_*_rbn   cdda_trk_span, itself keyed on toc_nav_on
    IN_OV_GEO  OVG_NOTICK includes toc_nav_on (the bar's notches; its span is the firmware's)
    transport_hud .trk_mode   toc_nav_on && kind != DVD-VR  ("TR": CD and VCD)
               .ttl_mode      toc_vr (= toc_nav_on && kind == DVD-VR: "TT n/N")
               .ttl_evt       toc_rec_chg && toc_vr  ("TITLE n/N" on a new recording)
               .chap_evt      toc_nav_on
    toc_rec_chg   the recording number changed (multi-title VR / multi-movie VCD),
                  ORed into hud_user_evt; the burst preview is off under toc_vr
    fw_io IN_CHAP chap_prev   masked by toc_nav_on (the seek preview, dvd/fw/seek.h)
    the burst projection (burst_cur/burst_nr/chap_past_start), hud_user_evt and
    the chapter debounce gate: toc_nav_on

strip_comments() first: the comments quote the pre-v2 names.

Exit 0 = wired as designed. --red: mutate a copy once per seam and require each
mutant to FAIL that seam. Optional argv[1] = a file to check instead.
"""
import os
import re
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_prov_scan_wiring import strip_comments, connections, tokens  # noqa: E402


sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_fw_io_wiring import ov_geo, scrub_wire, with_hud  # noqa: E402


def assign_expr(src, name):
    """The right-hand side of `wire ... name = expr;`, or None."""
    m = re.search(r'\bwire\b[^;=]*?\b%s\s*=\s*([^;]*);' % re.escape(name), src)
    return ' '.join(m.group(1).split()) if m else None


def check(path):
    src = with_hud(strip_comments(open(path).read()))
    fails = []

    def bad(what, why):
        fails.append('%s: %s' % (what, why))

    def need(what, expr, must, forbid=()):
        t = tokens(expr)
        if expr is None:
            bad(what, 'not found')
            return
        for m in must:
            if m not in t:
                bad(what, 'carries %r, missing %s' % (expr, m))
        for f in forbid:
            if f in t:
                bad(what, 'carries %r, must not use %s' % (expr, f))

    insts = {k: connections(src, k) for k in
             ('toc_store', 'fw_io', 'transport_hud')}
    for k, v in insts.items():
        if v is None:
            bad(k, 'no instantiation found')
    if fails:
        return fails
    ct, lr, th = (insts[k] for k in ('toc_store', 'fw_io', 'transport_hud'))

    need('toc_nav_on', assign_expr(src, 'toc_nav_on'), ['toc_nav_w'])
    need('toc_skip_ev', assign_expr(src, 'toc_skip_ev'), ['chap_pulse', 'toc_nav_on'], ['cdda_mode_w'])
    if 'toc_skip_ev' not in tokens(lr.get('ev_pulse') or ''):
        bad('toc_skip_ev', 'is not a fw_io event (EV_TOC_SKIP): %r' % lr.get('ev_pulse'))
    need('toc_store.nav_on', ct.get('nav_on'), ['toc_nav_w'])
    need('toc_store.cur_blk10', ct.get('cur_blk10'), ['toc_blk10_w'])
    need('toc_store.kind', ct.get('kind'), ['toc_kind_w'])

    need('lin_rate host_blk10 (fw_io in_flat)', lr.get('in_flat'), ['toc_blk10_w'])
    need('lin_rate lin_pos_blk', assign_expr(src, 'lin_pos_blk'), ['toc_nav_on'])
    need('lin_rate TOC_H_NAV (fw_io in_flat)', lr.get('in_flat'), ['toc_nav_w'])

    need('cdda_trk_span', assign_expr(src, 'cdda_trk_span'), ['toc_nav_on'])
    for p in ('title_first_rbn', 'title_last_rbn'):     # hold-to-seek is firmware (phase 2)
        need('scrub_' + p, scrub_wire(src, p), ['cdda_trk_span'])
    # the bar's span is the firmware's own (toc_bounds under TOC_H_NAV, run_fw_ov.sh); its
    # notches and chapter cursor go off with the table
    need('seek bar OVG_NOTICK', (ov_geo(src) or {}).get('notick'), ['toc_nav_on', 'cdda_mode_w'])

    need('transport_hud.trk_mode', th.get('trk_mode'), ['toc_nav_on', 'toc_kind_w'])
    if not re.search(r"toc_kind_w\s*!=\s*2'd1", th.get('trk_mode') or ''):
        bad('transport_hud.trk_mode', 'must exclude DVD-VR (kind 1): %r' % th.get('trk_mode'))
    need('transport_hud.chap_evt', th.get('chap_evt'), ['toc_nav_on'])
    # the chapter preview's request bit (IN_CHAP [8]; check_fw_io_wiring pins its slot)
    if not re.search(r'chap_disp_act\s*&\s*~\s*toc_nav_on\s*,\s*hud_cur_ch', lr.get('in_flat') or ''):
        bad('IN_CHAP chap_prev', 'is not chap_disp_act & ~toc_nav_on (DVD maps only)')

    for w in ('burst_cur', 'burst_nr', 'chap_past_start', 'hud_user_evt'):
        need(w, assign_expr(src, w), ['toc_nav_on'])
    if not re.search(r'else\s+if\s*\(\s*\(\s*cell_ready\s*\|\|\s*toc_nav_on\s*\)\s*&&\s*!menu_active\s*&&\s*!in_title_menu', src):
        bad('chapter debounce gate', 'does not admit presses under toc_nav_on')
    need('toc_vr', assign_expr(src, 'toc_vr'), ['toc_nav_on', 'toc_kind_w'])
    if not re.search(r"toc_kind_w\s*==\s*2'd1", assign_expr(src, 'toc_vr') or ''):
        bad('toc_vr', 'must select DVD-VR (kind 1): %r' % assign_expr(src, 'toc_vr'))
    need('transport_hud.ttl_mode', th.get('ttl_mode'), ['toc_vr'])
    need('transport_hud.ttl_evt', th.get('ttl_evt'), ['toc_rec_chg', 'toc_vr'])
    need('hud_user_evt', assign_expr(src, 'hud_user_evt'), ['toc_rec_chg'])
    # the LAST assignment: the first is the reset's 1'b0
    ms = re.findall(r'toc_rec_chg\s*<=\s*([^;]*);', src)
    chg = ' '.join(ms[-1].split()) if ms else None
    need('toc_rec_chg', chg, ['toc_nav_on', 'toc_kind_w', 'cdda_ntracks_w', 'cdda_curtrk_w', 'toc_rec_q'])
    if chg and not re.search(r"cdda_ntracks_w\s*>=\s*8'd2", chg):
        bad('toc_rec_chg', 'must be limited to discs with 2+ titles: %r' % chg)
    if not re.search(r"chap_timer != 24'd0 && chap_net != 6'sd0 && burst_cur != 8'd0 && !toc_vr", src):
        bad('burst preview', 'not switched off on a DVD-VR disc (it counts stops, the HUD titles)')
    if re.search(r'\bcdda_tracks_on\b', src):
        bad('cdda_tracks_on', 'still referenced: the CD-only gate the v2 table replaced')
    return fails


# (name, the seam its failure must name, pattern, replacement) -- each pattern is
# unique in the file, so the substitution lands on the seam it names.
MUTANTS = [
    ('skips back on cdda_mode', 'toc_skip_ev',
     r'wire        toc_skip_ev = chap_pulse & toc_nav_on;', 'wire        toc_skip_ev = chap_pulse & cdda_mode_w;'),
    ('skip request not an event', 'toc_skip_ev',
     r'ab_edge, toc_skip_ev, dpad_dn_ev', 'ab_edge, dpad_dn_ev'),
    ('host rate not wired', 'lin_rate host_blk10 (fw_io in_flat)',
     r'raw_mode_w, lin_mode_w, toc_blk10_w,', "raw_mode_w, lin_mode_w, 16'd0,"),
    ('clock not re-based on a VR recording', 'lin_rate lin_pos_blk',
     r'wire \[31:0\] lin_pos_blk  = toc_nav_on \?', 'wire [31:0] lin_pos_blk  = cdda_mode_w ?'),
    ('VR labelled TR', 'transport_hud.trk_mode',
     r"toc_vr, toc_nav_on && \(toc_kind_w != 2'd1\),", 'toc_vr, toc_nav_on,'),
    ('scrub clamp ignores VR recordings', 'cdda_trk_span',
     r'wire\s+cdda_trk_span = toc_nav_on', 'wire        cdda_trk_span = cdda_mode_w'),
    ('DVD notches on a track table', 'seek bar OVG_NOTICK',
     r'cdda_mode_w \| toc_nav_on, trick_active,', 'cdda_mode_w, trick_active,'),
    ('presses not admitted', 'chapter debounce gate',
     r'else if \(\(cell_ready \|\| toc_nav_on\) && !menu_active && !in_title_menu',
     'else if ((cell_ready) && !menu_active && !in_title_menu'),
    ('no TT label', 'transport_hud.ttl_mode',
     r"toc_vr, toc_nav_on && \(toc_kind_w", "1'b0, toc_nav_on && (toc_kind_w"),
    ('no TITLE popup', 'transport_hud.ttl_evt',
     r'toc_rec_chg && toc_vr, prot_evt_r', "1'b0, prot_evt_r"),
    ('a new title does not show the HUD', 'hud_user_evt',
     r'\| toc_rec_chg\n', '\n'),
    ('a one-title disc announces itself', 'toc_rec_chg',
     r"\(cdda_ntracks_w >= 8'd2\) &&", ''),
    ('preview on a VR disc', 'burst preview',
     r" && !toc_vr\) begin", ') begin'),
    ('toc_vr is any table', 'toc_vr',
     r"wire        toc_vr          = toc_nav_on && \(toc_kind_w == 2'd1\);",
     'wire        toc_vr          = toc_nav_on;'),
    ('chapter preview from a DVD map on a CD', 'IN_CHAP chap_prev',
     r'chap_disp_act & ~toc_nav_on, hud_cur_ch', 'chap_disp_act, hud_cur_ch'),
    ('HUD count stays the DVD chapter', 'burst_cur',
     r'wire \[7:0\]  burst_cur       = toc_nav_on', 'wire [7:0]  burst_cur       = 1\'b0'),
]


def main():
    red = '--red' in sys.argv
    args = [a for a in sys.argv[1:] if a != '--red']
    path = args[0] if args else os.path.join(ROOT, 'dvd/emu.sv')
    fails = check(path)
    for f in fails:
        print('FAIL ' + f)
    if fails:
        return 1
    print('PASS check_lin_toc_wiring: %s' % os.path.relpath(path, ROOT))
    if not red:
        return 0
    rc = 0
    text = open(path).read()
    with tempfile.TemporaryDirectory() as d:
        for name, seam, pat, rep in MUTANTS:
            new, n = re.subn(pat, lambda m: rep, text, count=1)
            if n != 1:
                print('RED %s: mutation did not apply -- proves nothing' % name); rc = 1; continue
            mp = os.path.join(d, 'emu.sv'); open(mp, 'w').write(new)
            got = check(mp)
            if any(f.startswith(seam) for f in got):
                print('RED %s: caught (%s)' % (name, [f for f in got if f.startswith(seam)][0]))
            else:
                print('RED %s: NOT CAUGHT (%s)' % (name, got)); rc = 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
