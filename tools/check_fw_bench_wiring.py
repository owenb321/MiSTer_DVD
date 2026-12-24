#!/usr/bin/env python3
"""check_fw_bench_wiring.py -- the emu.sv seam of the firmware-model bench events
(dvd/fw_bench_ev.sv -> nav_trace X2, code 16; docs/firmware_model.md §6).

emu.sv has no bench, so a wrong wire here would pass fw_bench_ev_tb and log a
plausible event that times the wrong thing. Checked:
  * fw_bench_ev is instantiated on clk_sys / reset_n, with
      .btn_sel   = hl_btn_sel   (nav_pci's selected button, the same net nav_trace's
                                 BTN_ACT payload and the highlight renderer read)
      .pickup_b0 = core_pickups[0]   (the decoder's pickup counter, bit 0)
      .flush_any = load_flush | seek_flush | mount_flush | soft_flush  (any order)
      .ev/.pl    = fwb_ev / fwb_pl
  * fwb_ev / fwb_pl are the LEADING (X2) slot of trc_x_ev / trc_x_pl.
  * DVD.qsf names dvd/fw_bench_ev.sv (a file Quartus does not list is not built).

    tools/check_fw_bench_wiring.py [emu.sv]       # exit 0 = wiring as described
    tools/check_fw_bench_wiring.py --red          # every mutation must be caught
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from check_bup_wiring import strip_comments, instantiation_body, port_expr  # noqa: E402

QSF = os.path.join(HERE, '..', 'DVD.qsf')
FLUSHES = {'load_flush', 'seek_flush', 'mount_flush', 'soft_flush'}


def norm(e):
    return re.sub(r'\s+', '', e or '')


def check(emu_raw, qsf_raw):
    bad = []
    src = strip_comments(emu_raw)
    b = instantiation_body(src, 'fw_bench_ev')
    if b is None:
        return ['fw_bench_ev is not instantiated in emu.sv']
    want = {'clk': 'clk_sys', 'rst_n': 'reset_n', 'btn_sel': 'hl_btn_sel',
            'pickup_b0': 'core_pickups[0]', 'ev': 'fwb_ev', 'pl': 'fwb_pl'}
    for port, net in want.items():
        got = norm(port_expr(b, port))
        if got != net:
            bad.append('fw_bench_ev .%s is %r, want %s' % (port, got, net))
    fl = norm(port_expr(b, 'flush_any'))
    terms = set(fl.split('|')) if fl else set()
    if terms != FLUSHES:
        bad.append('fw_bench_ev .flush_any is %r, want the OR of %s' % (fl, sorted(FLUSHES)))
    m = re.search(r'\bwire\s*\[2:0\]\s*trc_x_ev\s*=\s*\{([^;]+)\};', src)
    if not m or norm(m.group(1)).split(',')[0] != 'fwb_ev':
        bad.append('trc_x_ev does not lead with fwb_ev (X2)')
    m = re.search(r'\bwire\s*\[77:0\]\s*trc_x_pl\s*=\s*\{([^;]+)\};', src)
    if not m or not norm(m.group(1)).startswith('fwb_pl,'):
        bad.append('trc_x_pl does not lead with fwb_pl (X2)')
    if not re.search(r'(?m)^set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/fw_bench_ev\.sv\s*$',
                     qsf_raw):
        bad.append('DVD.qsf does not name dvd/fw_bench_ev.sv')
    return bad


MUTATIONS = [   # (label, file, pattern, replacement)
    ('sel wrong net', 'emu', r'\.btn_sel\s*\(hl_btn_sel\),\n    \.pickup_b0', '.btn_sel   (hl_btn_ns),\n    .pickup_b0'),
    ('pickup bit 1', 'emu', r'\.pickup_b0\s*\(core_pickups\[0\]\)', '.pickup_b0 (core_pickups[1])'),
    ('flush missing seek', 'emu', r'\.flush_any\s*\(load_flush \| seek_flush \| ', '.flush_any (load_flush | '),
    ('flush adds aud', 'emu', r'\.flush_any\s*\(load_flush \| ', '.flush_any (aud_flush | load_flush | '),
    ('x_ev tied', 'emu', r"\{fwb_ev, hl_fb_promo_w", "{1'b0, hl_fb_promo_w"),
    ('x_pl tied', 'emu', r'\{fwb_pl,', "{26'd0,"),
    ('instance gone', 'emu', r'fw_bench_ev fw_bench_ev_inst \(', 'fw_bench_ev_unused fw_bench_ev_inst ('),
    ('wrong clock', 'emu', r'\.clk\s*\(clk_sys\),\n    \.rst_n\s*\(reset_n\),\n    \.btn_sel', '.clk       (clk_dec),\n    .rst_n     (reset_n),\n    .btn_sel'),
    ('qsf missing', 'qsf', r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/fw_bench_ev\.sv\n', ''),
]


def main():
    args = [a for a in sys.argv[1:] if a != '--red']
    emu = args[0] if args else os.path.join(HERE, '..', 'dvd', 'emu.sv')
    emu_raw, qsf_raw = open(emu).read(), open(QSF).read()
    base = check(emu_raw, qsf_raw)
    if '--red' not in sys.argv:
        if base:
            print('\n'.join('FAIL: ' + b for b in base))
            return 1
        print('OK: fw_bench_ev on clk_sys, hl_btn_sel / core_pickups[0] / the four flushes, '
              'in nav_trace X2; DVD.qsf names it')
        return 0
    if base:
        print('FAIL: the unmutated files do not pass')
        print('\n'.join('  ' + b for b in base))
        return 1
    rc = 0
    for label, which, pat, rep in MUTATIONS:
        e, q = emu_raw, qsf_raw
        if which == 'emu':
            e, n = re.subn(pat, lambda _m: rep, e, count=1)
        else:
            q, n = re.subn(pat, lambda _m: rep, q, count=1)
        if n == 0:
            print('FAIL %s: the mutation did not apply (anchor moved)' % label)
            rc = 1
            continue
        found = check(e, q)
        print(('ok   %s -> %s' % (label, found[0])) if found else ('FAIL %s: the mutant PASSED' % label))
        rc |= 0 if found else 1
    return rc


if __name__ == '__main__':
    sys.exit(main())
