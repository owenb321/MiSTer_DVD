#!/usr/bin/env python3
"""check_fw_guard_wiring.py -- the player CPU's watchdog is wired as its benches assume.

bench/dvd/run_fw_guard.sh proves dvd/fw_guard.sv, and the real CPU stopping and coming back,
with the bench playing emu.sv. emu.sv has no bench, and the constants the recovery rests on
live in C, assembly, a linker script and two RTL files. Docs: docs/firmware_model.md 4r.

  [guard] one fw_guard on clk_sys, default parameters: tick10, the copier's hold, the CPU's own
          reset, the mount and eject events, and the level that says the Main sent the table
  [kick]  the kick is an acknowledged write of OUT_SEC0's address (io.h), which player.c writes
          in one place
  [act]   core_rst joins user_rst_q; remount joins start_streaming and reloads the file size
  [ro]    fw_cpu_sys's TCM_RO default = link.ld's lowest .bss, not overridden, and its ro_err
          reaches fw_fault
  [trap]  start.S points mtvec at _trap, a loop; the four guard words start.S writes are the
          ones player.c's stack_ok compares (one alone was stepped over), and main() calls stack_ok
  [telem] bitten is telemetry word 14's bit 15; DVD.qsf compiles fw_guard.sv
Exit 0 = wired; 1 = named failures. --red mutates copies; each must fail exactly its arm.
"""
import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_hl_btnn_wiring import strip_comments  # noqa: E402
from check_fw_io_wiring import instances, conn, split_concat  # noqa: E402

FILES = dict(emu='dvd/emu.sv', sys='dvd/fw_cpu_sys.sv', ld='dvd/fw/link.ld', st='dvd/fw/start.S',
             pl='dvd/fw/player.c', io='dvd/fw/io.h', qsf='DVD.qsf')


def c_strip(s):
    return re.sub(r'//[^\n]*', '', re.sub(r'/\*.*?\*/', '', s, flags=re.S))


def check(src):
    bad = []
    emu, sysv = strip_comments(src['emu']), strip_comments(src['sys'])
    ld, st, pl, io = (c_strip(src[k]) for k in ('ld', 'st', 'pl', 'io'))
    flat = re.sub(r'\s+', '', emu)

    gs, cpus = instances(emu, 'fw_guard'), instances(emu, 'fw_cpu_sys')
    if len(gs) != 1 or len(cpus) != 1:
        return ['[guard] want one fw_guard and one fw_cpu_sys, found %d/%d' % (len(gs), len(cpus))]
    (gp, g), (cp, c) = gs[0], cpus[0]
    if gp.strip():
        bad.append('[guard] parameters overridden: ' + gp.strip())
    want = dict(clk='clk_sys', tick='tick10', hold='xm_cpu_hold', rst='fw_rst', mounted='start_streaming',
                ejected='img_ejected', no_remount='cdda_toc_valid_w&toc_main_w&~toc_kind_w[0]')
    for p, w in want.items():
        if conn(g, p) != w:
            bad.append('[guard] .%s is %s, want %s' % (p, conn(g, p), w))
    ts = instances(emu, 'toc_store')
    if len(ts) != 1 or conn(ts[0][1], 'from_main') != 'toc_main_w':
        bad.append('[guard] toc_main_w is not toc_store\'s from_main')
    rst = conn(c, 'reset') or ''
    if 'fw_rst' not in re.findall(r'\w+', rst):
        bad.append('[guard] fw_cpu_sys .reset(%s) is not the reset the guard watches' % rst)

    base = re.search(r'define\s+FW_OUT\(k\)[^\n]*?0x([0-9a-fA-F]+)u', io)
    sec = re.search(r'define\s+OUT_SEC0\s+(\d+)', io)
    k = re.sub(r'[()]', '', conn(g, 'kick') or '')
    m = re.fullmatch(r"fw_io_stb&fw_io_we&fw_io_ack&fw_io_addr==32'h([0-9a-fA-F_]+)", k)
    if not (base and sec and m) or int(m.group(1).replace('_', ''), 16) != int(base.group(1), 16) + 4 * int(sec.group(1)):
        bad.append('[kick] .kick(%s) is not an acknowledged write of OUT_SEC0' % k)
    if len(re.findall(r'FW_OUT\(\s*OUT_SEC0\s*\)\s*=', pl)) != 1:
        bad.append('[kick] player.c must write OUT_SEC0 in exactly one place')

    rn, mn, bn = conn(g, 'core_rst'), conn(g, 'remount'), conn(g, 'bitten')
    m = re.search(r'user_rst_q<=([^;]*);', flat)
    if not m or rn not in m.group(1).split('|'):
        bad.append('[act] user_rst_q does not OR core_rst')
    m = re.search(r'wirestart_streaming=([^;]*);', flat)
    if not m or mn not in m.group(1).split('||'):
        bad.append('[act] start_streaming does not OR remount')
    m = re.search(r'if\(([^;]*?)\)(?:begin)?current_file_size<=img_size;', flat)
    if not m or mn not in m.group(1).split('||'):
        bad.append('[act] a remount does not reload current_file_size')

    ro = re.search(r"parameter\s+TCM_RO\s*=\s*16'h([0-9a-fA-F]+)", sysv)
    lo = re.search(r'BSS_MIN\s*:\s*0x([0-9a-fA-F]+)', ld)
    if not ro or not lo or int(ro.group(1), 16) != int(lo.group(1), 16):
        bad.append('[ro] TCM_RO and link.ld\'s lowest .bss differ')
    if conn(cp, 'TCM_RO') is not None:
        bad.append('[ro] emu.sv overrides TCM_RO')
    m = re.search(r'assignfw_fault=([^;]*);', flat)
    if not conn(c, 'ro_err') or not m or conn(c, 'ro_err') not in m.group(1).split('|'):
        bad.append('[ro] ro_err does not reach fw_fault')

    if not re.search(r'la\s+t0\s*,\s*_trap\s+\.word\s+0x30529073', st) or not re.search(r'_trap:\s*j\s+_trap\b', st):
        bad.append('[trap] start.S does not point mtvec at a _trap loop')
    a = re.search(r'la\s+t0\s*,\s*__stack_guard\s+lui\s+t1\s*,\s*0x([0-9a-fA-F]+)\s+sw\s+t1\s*,\s*0\(t0\)\s+sw\s+t1\s*,\s*4\(t0\)\s+sw\s+t1\s*,\s*8\(t0\)\s+sw\s+t1\s*,\s*12\(t0\)', st)
    b = re.search(r'void\s+stack_ok\(void\)\s*\{\s*const uint32_t \*g = __stack_guard, m = 0x([0-9a-fA-F]+)u;\s*if \(\(g\[0\] \^ m\) \| \(g\[1\] \^ m\) \| \(g\[2\] \^ m\) \| \(g\[3\] \^ m\)\) for \(;;\) ;', pl)
    if not a or not b or int(a.group(1), 16) << 12 != int(b.group(1), 16):
        bad.append('[trap] the four stack guard words are not written and compared alike')
    if not re.search(r'\. = ALIGN\(16\);\s*__stack_guard = \.;\s*\. \+= 16;\s*__stack_limit = \.;', ld):
        bad.append('[trap] link.ld does not keep the guard\'s 16 bytes')
    if not re.search(r'\bstack_ok\(\);', pl.split('int main(void)')[-1]):
        bad.append('[trap] main() does not call stack_ok')

    ts = instances(emu, 'dvd_telem')
    parts = split_concat(conn(ts[0][1], 'sched_flags') or '') if ts else None
    if not parts or parts[0] != bn:
        bad.append('[telem] word 14 bit 15 is not bitten')
    if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+dvd/fw_guard\.sv', src['qsf']):
        bad.append('[telem] DVD.qsf does not compile fw_guard.sv')
    return bad


MUT = [
    ('guard', 'emu', r'\.tick(\s*)\(tick10\),(\s*)\.hold', r'.tick\1(1\'b0),\2.hold'),
    ('guard', 'emu', r'\.no_remount(\s*)\([^)]*\)', r".no_remount\1(1'b0)"),
    ('guard', 'emu', r'cdda_toc_valid_w & toc_main_w & ', 'cdda_toc_valid_w & '),
    ('guard', 'emu', r'\.from_main(\s*)\(toc_main_w\)', r'.from_main\1()'),
    ('kick', 'emu', r"fw_io_addr == 32'h3000_0100", "fw_io_addr == 32'h3000_0104"),
    ('kick', 'emu', r'\.kick(\s*)\(fw_io_stb & fw_io_we', r'.kick\1(fw_io_stb & ~fw_io_we'),
    ('act', 'emu', r'status\[0\] \| fwg_rst', 'status[0]'),
    ('act', 'emu', r'\|\| fwg_remount;', ';'),
    ('act', 'emu', r'img_mounted\[0\] \|\| fwg_remount', 'img_mounted[0]'),
    ('ro', 'sys', r"16'h2800", "16'h2000"),
    ('ro', 'emu', r'\| fw_ro_err', ''),
    ('trap', 'st', r'\.word 0x30529073', 'nop'),
    ('trap', 'pl', r'0x5AFE5000u', '0x5AFE5001u'),
    ('trap', 'st', r'sw    t1, 8\(t0\)', 'nop'),
    ('trap', 'pl', r' \| \(g\[2\] \^ m\)', ''),
    ('trap', 'ld', r'\. \+= 16', '. += 4'),
    ('trap', 'pl', r'\{ stack_ok\(\); hli_pass', '{ hli_pass'),
    ('telem', 'emu', r'\{fwg_bitten,', "{1'b0,"),
    ('telem', 'qsf', r'SYSTEMVERILOG_FILE dvd/fw_guard\.sv', 'SYSTEMVERILOG_FILE dvd/fw_gone.sv'),
]


def main():
    src = {k: open(os.path.join(ROOT, v)).read() for k, v in FILES.items()}
    bad = check(src)
    if '--red' not in sys.argv:
        print('\n'.join(bad) if bad else 'check_fw_guard_wiring: OK')
        return 1 if bad else 0
    rc = 1 if bad else 0
    for b in bad:
        print('unmutated: ' + b)
    for arm, f, pat, rep in MUT:
        s, n = re.subn(pat, rep, src[f], count=1)
        got = {re.match(r'\[(\w+)\]', b).group(1) for b in check(dict(src, **{f: s}))}
        ok = n == 1 and got == {arm}
        rc |= not ok
        print('%s %s %s -> %s' % ('ok  ' if ok else 'FAIL', arm, pat, sorted(got) if n else 'did not apply'))
    return rc


sys.exit(main())
