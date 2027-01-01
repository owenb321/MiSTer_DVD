#!/usr/bin/env python3
"""check_vr_map_wiring.py -- the emu.sv seams of a DVD-VR image the core reads itself
(docs/firmware_model.md 4q). No bench runs emu.sv; bench/dvd/run_vr_map.sh makes these
connections itself, so it cannot see a wrong wire here.

  dvd_iso_reader .toc_w/.toc_wk  -> toc_store .fw_w (kinds 0..3 only) / .fw_wk, data = the window's
  dvd_iso_reader .lin_asp        -> seq_aspect .force_asp
  ps_demux .vid_byte -> seq_aspect -> trick_es_filter, on the demux's handshake, pipe reset
  kind 4 -> prot_n / prot_evt_r  -> the status line's prot_evt/prot_hold/prot_no (with_hud)
  DVD.qsf names dvd/seq_aspect.sv

--red: every seam broken in a copy; each must be reported. Exit 0 = as designed.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_prov_scan_wiring import strip_comments, connections  # noqa: E402
from check_fw_io_wiring import with_hud  # noqa: E402


def check(raw, qsf):
    src, bad = with_hud(strip_comments(raw)), []
    c = {m: {k: re.sub(r'\s+', '', v) for k, v in (connections(src, m) or {}).items()}
         for m in ('dvd_iso_reader', 'toc_store', 'seq_aspect', 'trick_es_filter', 'ps_demux', 'transport_hud')}

    def want(mod, port, net):
        got = c[mod].get(port)
        if got != net:
            bad.append(f'{mod} .{port} is {got!r}, want {net!r}')
    want('dvd_iso_reader', 'toc_w', 'rd_toc_w')
    want('dvd_iso_reader', 'toc_wk', 'rd_toc_wk')
    want('dvd_iso_reader', 'lin_asp', 'rd_lin_asp')
    want('toc_store', 'fw_w', 'rd_toc_w&&!rd_toc_wk[2]')
    want('toc_store', 'fw_wk', 'rd_toc_wk[1:0]')
    want('toc_store', 'fw_wdata', c['dvd_iso_reader'].get('rw_wdata'))
    want('seq_aspect', 'force_asp', 'rd_lin_asp')
    want('seq_aspect', 'rst_n', 'pipe_rst_n')
    want('seq_aspect', 'in_byte', c['ps_demux'].get('vid_byte'))
    want('seq_aspect', 'take', '%s&%s' % (c['ps_demux'].get('vid_valid'), c['ps_demux'].get('vid_ready')))
    want('trick_es_filter', 'in_byte', c['seq_aspect'].get('out_byte'))
    want('transport_hud', 'prot_evt', 'prot_evt_r')
    want('transport_hud', 'prot_hold', "prot_n!=7'd0&&iso_mode_w")
    want('transport_hud', 'prot_no', 'prot_n')
    if not re.search(r"if \(start_streaming\) prot_n <= 7'd0;\s*else if \(rd_toc_w && rd_toc_wk == 3'd4\)", src):
        bad.append('prot_n: not cleared by a mount, or not taken from kind 4')
    if not re.search(r'^set_global_assignment -name SYSTEMVERILOG_FILE dvd/seq_aspect\.sv', qsf, re.M):
        bad.append('DVD.qsf does not name dvd/seq_aspect.sv')
    return bad


MUT = [
    ('.fw_w           (rd_toc_w && !rd_toc_wk[2])', '.fw_w           (rd_toc_w)'),
    ('.fw_wk          (rd_toc_wk[1:0])', '.fw_wk          (rd_toc_wk[2:1])'),
    ('.fw_wdata       (fw_rw_wdata)', '.fw_wdata       (fw_rw_rdata)'),
    ('.lin_asp        (rd_lin_asp)', '.lin_asp        ()'),
    ('.force_asp (rd_lin_asp)', ".force_asp (2'd0)"),
    ('.take      (ps_vid_valid & ps_vid_ready)', '.take      (ps_vid_valid)'),
    ('.in_byte   (sa_byte)', '.in_byte   (ps_vid_byte)'),
    ('prot_n != 7\'d0 && iso_mode_w,', 'prot_n != 7\'d0,'),
    ("rd_toc_wk == 3'd4", "rd_toc_wk == 3'd3"),
]


def main():
    raw = open(os.path.join(ROOT, 'dvd/emu.sv')).read()
    qsf = open(os.path.join(ROOT, 'DVD.qsf')).read()
    bad = check(raw, qsf)
    for b in bad:
        print('  FAIL', b)
    rc = bool(bad)
    if '--red' in sys.argv:
        for old, new in MUT:
            if raw.count(old) != 1:
                print(f'  FAIL mutation not applied once: {old}'); rc = True
            elif not check(raw.replace(old, new), qsf):
                print(f'  FAIL not caught: {new}'); rc = True
        if not check(raw, qsf.replace('dvd/seq_aspect.sv', 'x')):
            print('  FAIL not caught: qsf'); rc = True
    print('check_vr_map_wiring: ' + ('FAIL' if rc else 'OK'))
    return int(rc)


if __name__ == '__main__':
    sys.exit(main())
