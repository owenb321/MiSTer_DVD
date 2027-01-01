#!/usr/bin/env python3
"""check_drive_busy_wiring.py -- gate the "DRIVE BUSY" seam by READING dvd/emu.sv.

The custom Main tells the core the optical drive is busy (EXT_BUS 0x7E,
dvd/host_flags.sv): on a CD-i disc put in while the core runs, udev's blkid
fails reads on it for ~60-90 s, the drive trickles data, and the core's
UNSUPPORTED IMAGE watchdog used to expire over a disc that then played (rig,
2026-12-12; docs/vcd_svcd.md §3b). host_flags_tb proves the module and
transport_hud_tb the popup; emu.sv has no bench, so the three wires between them
are read out of the file here:

  1. host_flags_inst listens on the bus hps_io drives (ext_bus[34]/[33]/[31:16]),
     at clk_sys, under reset_n, and drives drive_busy_w;
  2. the status line's busy_warn is drive_busy_w (IN_HUD_LV [1]: with_hud);
  3. the IMG watchdog's HOLD branch -- the `else if` that leaves img_wd_cnt alone
     on a stalled stream -- also holds while drive_busy_w is up;
  and DVD.qsf names dvd/host_flags.sv (a module Quartus is not told about is
  invisible to the build and to tools/lint_undriven.sh).

strip_comments() is mandatory: emu.sv's comments quote the old watchdog line.

    python3 tools/check_drive_busy_wiring.py [emu.sv [DVD.qsf]]   # exit 0 = wired
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_saver_overlay_wiring import strip_comments, connections  # noqa: E402
from check_fw_io_wiring import with_hud  # noqa: E402


def find_inst(src, inst):
    """Port list of the instance NAMED `inst` (survives a #(...) parameter list)."""
    m = re.search(r'\b%s\s*\(' % re.escape(inst), src)
    if not m:
        return None
    depth, i = 0, m.end() - 1
    while i < len(src):
        if src[i] == '(':
            depth += 1
        elif src[i] == ')':
            depth -= 1
            if depth == 0:
                return src[m.end():i]
        i += 1
    return None


def main():
    emu = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, 'dvd', 'emu.sv')
    qsf = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, 'DVD.qsf')
    src = with_hud(strip_comments(open(emu).read()))
    errs = []

    body = find_inst(src, 'host_flags_inst')
    if body is None:
        errs.append('host_flags_inst: no instance in emu.sv')
    else:
        c = connections(body)
        want = {'clk': 'clk_sys', 'rst_n': 'reset_n', 'io_enable': 'ext_bus[34]',
                'io_strobe': 'ext_bus[33]', 'io_din': 'ext_bus[31:16]',
                'drive_busy': 'drive_busy_w'}
        for port, expr in want.items():
            got = c.get(port)
            if got is None:
                errs.append('host_flags.%s: not connected (want %s)' % (port, expr))
            elif got.replace(' ', '') != expr:
                errs.append('host_flags.%s: is %s, want %s' % (port, got, expr))

    hud = find_inst(src, 'transport_hud_inst')
    if hud is None:
        errs.append('transport_hud_inst: no instance in emu.sv')
    else:
        got = connections(hud).get('busy_warn')
        if got is None:
            errs.append('transport_hud.busy_warn: not connected (floats Z)')
        elif got.replace(' ', '') != 'drive_busy_w':
            errs.append('transport_hud.busy_warn: is %s, want drive_busy_w' % got)

    # The watchdog's hold branch: the `else if (...)` whose condition OPENS with
    # !img_streaming (the slot_empty branch above it also reads img_streaming).
    holds = re.findall(r'else\s+if\s*\(\s*(!\s*img_streaming[^)]*)\)', src)
    if not holds:
        errs.append('IMG watchdog: no `else if (!img_streaming ...)` hold branch found')
    else:
        toks = set(re.findall(r'\w+', holds[0]))
        if 'drive_busy_w' not in toks:
            errs.append('IMG watchdog: the hold branch `%s` does not hold on drive_busy_w'
                        % ' '.join(holds[0].split()))
        elif not re.search(r'\|\|\s*drive_busy_w|drive_busy_w\s*\|\|', holds[0]):
            errs.append('IMG watchdog: drive_busy_w must be OR-ed into the hold, got `%s`'
                        % ' '.join(holds[0].split()))

    q = open(qsf).read()
    if not re.search(r'^set_global_assignment -name SYSTEMVERILOG_FILE dvd/host_flags\.sv\s*$', q, re.M):
        errs.append('DVD.qsf: dvd/host_flags.sv is not in the build')

    if errs:
        for e in errs:
            print('FAIL ' + e)
        return 1
    print('check_drive_busy_wiring: host_flags on the bus, busy_warn and the watchdog hold wired')
    return 0


if __name__ == '__main__':
    sys.exit(main())
