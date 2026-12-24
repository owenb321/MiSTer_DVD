#!/usr/bin/env python3
"""check_fw_io_wiring.py -- the player firmware's seams in dvd/emu.sv match dvd/fw/io.h.

WHY THIS IS A SCRIPT AND NOT A BENCH
------------------------------------
bench/dvd/run_fw_xform.sh proves the firmware converts IN[k] into OUT[k] exactly, but it
is HANDED the slots: it drives IN[k] itself and reads OUT[k] itself. Which core signal
feeds IN[k], and which consumer reads OUT[k], is a set of connections in dvd/emu.sv (no
bench), and the slot numbers live in a C header the RTL never sees. A slot swapped on
either side is a clock that shows the wrong time; a bench sees none of it.

What is checked (docs/firmware_model.md phase 2):
  [cpu]   one fw_cpu_sys and one fw_io, both on clk_sys and the same synchronous reset;
          every io_* port of the CPU is the same net as fw_io's; no irq yet (32'd0)
  [map]   fw_io's NIN/NOUT equal io.h's FW_NIN/FW_NOUT; each io.h IN_/OUT_ slot is the
          signal SLOTS below names, read out of fw_io's in_flat concatenation and the
          `assign <net> = fw_out_flat[..]` lines
  [image] the TCM's ram_init_file is the .mif DVD.qsf names, the Makefile builds it from
          the image emu.sv hands the simulation (FW_HEX), and DVD.qsf compiles the CPU,
          fw_cpu_sys and fw_io
  [err]   fw_io's io_err reaches telemetry word 26 bit 5 (never silent)
  [retired] secs_bcd is no longer instantiated in emu.sv (two drivers otherwise)

Traps written against: strip_comments() first (the comments quote the old secs_bcd
hookup); nested parentheses in port nets (balanced extraction, not a regex); a lookup
that finds nothing or two is a NAMED FAIL.

Usage: check_fw_io_wiring.py [--emu F] [--io-h F] [--qsf F] [--sys F] [--make F] [--red]
Exit 0 = wired; 1 = named failures. --red mutates copies and requires each to fail.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from check_hl_btnn_wiring import strip_comments  # noqa: E402

# io.h slot name -> the emu.sv expression (whitespace-free) that must sit in it
SLOTS_IN = {
    'IN_SECS0': '{15\'d0,lin_cur_secs_w}',
    'IN_SECS1': '{15\'d0,lin_total_secs_w}',
    'IN_SECS2': '{15\'d0,(scrub_tgt_ok?scrub_tgt_secs:lin_prev_secs_w)}',
    'IN_SECS3': '{15\'d0,seek_prev_secs_w}',
}
SLOTS_OUT = {
    'OUT_BCD0': 'lin_cur_bcd_w',
    'OUT_BCD1': 'lin_tot_bcd_w',
    'OUT_BCD2': 'lin_prev_bcd_w',
    'OUT_BCD3': 'seek_prev_time_w',
}
IO_PORTS = ('io_addr', 'io_wdata', 'io_sel', 'io_we', 'io_stb', 'io_ack', 'io_rdata')


def balanced(src, i):
    """src[i] == '(' -> the text up to its matching ')'."""
    depth = 0
    for j in range(i, len(src)):
        if src[j] == '(':
            depth += 1
        elif src[j] == ')':
            depth -= 1
            if depth == 0:
                return src[i + 1:j]
    return None


def instances(src, module):
    """[(params, body)] for every instantiation of module."""
    out = []
    for m in re.finditer(r'(?m)^\s*' + re.escape(module) + r'\b', src):
        i = m.end()
        params = ''
        k = re.match(r'\s*#\s*\(', src[i:])
        if k:
            p0 = i + k.end() - 1
            params = balanced(src, p0) or ''
            i = p0 + len(params) + 2
        k = re.match(r'\s*\w+\s*\(', src[i:])
        if not k:
            continue
        b0 = i + k.end() - 1
        out.append((params, balanced(src, b0) or ''))
    return out


def conn(body, port):
    m = re.search(r'\.' + re.escape(port) + r'\s*\(', body or '')
    if not m:
        return None
    v = balanced(body, m.end() - 1)
    return None if v is None else re.sub(r'\s+', '', v)


def split_concat(expr):
    """'{a,{b,c},(d?e:f)}' -> ['a', '{b,c}', '(d?e:f)'] (top level only)."""
    if not (expr.startswith('{') and expr.endswith('}')):
        return None
    parts, depth, cur = [], 0, ''
    for ch in expr[1:-1]:
        if ch in '({':
            depth += 1
        elif ch in ')}':
            depth -= 1
        if ch == ',' and depth == 0:
            parts.append(cur)
            cur = ''
        else:
            cur += ch
    parts.append(cur)
    return parts


def defines(hsrc):
    return {m.group(1): int(m.group(2), 0)
            for m in re.finditer(r'(?m)^\s*#define\s+(\w+)\s+(\d+|0x[0-9a-fA-F]+)\b', hsrc)}


def check(emu_p, ioh_p, qsf_p, sys_p, make_p):
    fails = []
    emu = strip_comments(open(emu_p).read())
    ioh = re.sub(r'/\*.*?\*/', '', open(ioh_p).read(), flags=re.S)
    qsf = '\n'.join(l for l in open(qsf_p).read().splitlines() if not l.lstrip().startswith('#'))
    sysv = strip_comments(open(sys_p).read())
    mk = open(make_p).read()
    d = defines(ioh)

    cpus, ios = instances(emu, 'fw_cpu_sys'), instances(emu, 'fw_io')
    if len(cpus) != 1 or len(ios) != 1:
        fails.append(f'[cpu] want one fw_cpu_sys and one fw_io in emu.sv, found {len(cpus)} and {len(ios)}')
        return fails
    (cp, cb), (ip, ib) = cpus[0], ios[0]
    # [cpu]
    if conn(cb, 'clk') != 'clk_sys' or conn(ib, 'clk') != 'clk_sys':
        fails.append(f'[cpu] clocks: fw_cpu_sys .clk({conn(cb, "clk")}), fw_io .clk({conn(ib, "clk")}), want clk_sys')
    if conn(cb, 'reset') is None or conn(cb, 'reset') != conn(ib, 'rst'):
        fails.append(f'[cpu] resets differ: fw_cpu_sys .reset({conn(cb, "reset")}), fw_io .rst({conn(ib, "rst")})')
    for p in IO_PORTS:
        if conn(cb, p) is None or conn(cb, p) != conn(ib, p):
            fails.append(f'[cpu] .{p}: fw_cpu_sys ({conn(cb, p)}) != fw_io ({conn(ib, p)})')
    if conn(cb, 'irq') != "32'd0":
        fails.append(f'[cpu] .irq({conn(cb, "irq")}): no interrupt source is defined yet, want 32\'d0')
    # [map]
    for prm, key in (('NIN', 'FW_NIN'), ('NOUT', 'FW_NOUT')):
        got = conn(ip, prm)
        if key not in d or got is None or int(got) != d[key]:
            fails.append(f'[map] fw_io #(.{prm}({got})) vs io.h {key} = {d.get(key)}')
    parts = split_concat(conn(ib, 'in_flat') or '')
    nin = d.get('FW_NIN', 0)
    if parts is None or len(parts) != 2 * nin:
        fails.append(f'[map] in_flat is not a {nin}-slot concatenation of {{15\'d0, secs}} pairs')
    else:
        slot = ['{' + parts[i] + ',' + parts[i + 1] + '}' for i in range(0, len(parts), 2)][::-1]
        for name, want in SLOTS_IN.items():
            if name not in d or d[name] >= len(slot):
                fails.append(f'[map] io.h has no usable {name}')
            elif slot[d[name]] != want:
                fails.append(f'[map] IN[{d[name]}] ({name}) is {slot[d[name]]}, want {want}')
    outn = conn(ib, 'out_flat')
    for name, net in SLOTS_OUT.items():
        a = re.findall(r'\bassign\s+' + re.escape(net) + r'\s*=\s*([^;]+);', emu)
        if len(a) != 1:
            fails.append(f'[map] want one "assign {net} = ..." in emu.sv, found {len(a)}')
            continue
        m = re.fullmatch(re.escape(outn or '?') + r'\[(\d+):(\d+)\]', re.sub(r'\s+', '', a[0]))
        if name not in d:
            fails.append(f'[map] io.h has no {name}')
        elif not m or (int(m.group(1)), int(m.group(2))) != (32 * d[name] + 31, 32 * d[name]):
            fails.append(f'[map] {net} = {a[0].strip()}, want {outn}[{32 * d[name] + 31}:{32 * d[name]}] ({name})')
    # [image]
    mif = re.search(r'ram_init_file\s*=\s*"([^"]+)"', sysv)
    if not mif or not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+MIF_FILE\s+' + re.escape(mif.group(1)) + r'\s*$', qsf):
        fails.append(f'[image] the TCM ram_init_file ({mif and mif.group(1)}) is not a MIF_FILE in DVD.qsf')
    hexp = re.fullmatch(r'"dvd/fw/(\w+)\.hex"', conn(cp, 'FW_HEX') or '')
    img = re.search(r'(?m)^TCM_IMAGE\s*\?=\s*(\w+)\s*$', mk)
    if not hexp or not img or hexp.group(1) != img.group(1):
        fails.append(f'[image] emu.sv simulates FW_HEX {conn(cp, "FW_HEX")} but the Makefile images '
                     f'TCM_IMAGE {img and img.group(1)} into the .mif')
    for f in ('dvd/cpu/VexRiscv_Lite.v', 'dvd/fw_cpu_sys.sv', 'dvd/fw_io.sv'):
        if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+(SYSTEM)?VERILOG_FILE\s+' + re.escape(f) + r'\s*$', qsf):
            fails.append(f'[image] DVD.qsf does not compile {f}')
    # [err]
    err = conn(ib, 'io_err')
    tel = instances(emu, 'dvd_telem')
    flags = split_concat(conn(tel[0][1], 'dts_flags') or '') if len(tel) == 1 else None
    if not err or err in ("1'b0", "1'b1") or flags is None:
        fails.append(f'[err] fw_io .io_err({err}) or dvd_telem .dts_flags not found')
    else:
        bits, pos = [], 0     # walk the concat LSB first, by each element's width
        width = {'ovs_bad': 1, 'vs_flags_sys': 2, 'eng_last_err_w': 5, 'drc_capped_w': 1,
                 'dts_dynf_w': 1, 'dts_active_w': 1, 'cb_tables_ok': 1, '~cb_busy': 1}
        ok = True
        for e in reversed(flags):
            m = re.fullmatch(r"(\d+)'[db]\d+", e)
            w = int(m.group(1)) if m else (1 if e == err else width.get(e))
            if w is None:
                ok = False
                break
            bits.append((pos, e))
            pos += w
        if not ok or (5, err) not in bits:
            fails.append(f'[err] {err} is not dts_flags bit 5 ({flags})')
    # [retired]
    if instances(emu, 'secs_bcd'):
        fails.append('[retired] secs_bcd is still instantiated: two drivers on the BCD clocks')
    return fails


RED = [  # (name, file key, regex, replacement, arm that must fail)
    ('in_swap',  'emu',  r'15\'d0, lin_total_secs_w', "15'd0, lin_cur_secs_w", '[map]'),
    ('out_swap', 'emu',  r'assign lin_tot_bcd_w    = fw_out_flat\[63:32\]', 'assign lin_tot_bcd_w = fw_out_flat[95:64]', '[map]'),
    ('ioh_swap', 'ioh',  r'#define OUT_BCD1    1', '#define OUT_BCD1    2', '[map]'),
    ('nout',     'emu',  r'\.NOUT\(4\)', '.NOUT(5)', '[map]'),
    ('bus',      'emu',  r'\.io_we    \(fw_io_we\),\n    \.io_stb   \(fw_io_stb\),\n    \.io_ack   \(fw_io_ack\),\n    \.io_rdata \(fw_io_rdata\),\n    \.irq', '.io_we (fw_io_stb),\n    .io_stb (fw_io_stb),\n    .io_ack (fw_io_ack),\n    .io_rdata (fw_io_rdata),\n    .irq', '[cpu]'),
    ('reset',    'emu',  r'\.rst      \(fw_rst\)', '.rst      (~reset_n)', '[cpu]'),
    ('err_bit',  'emu',  r"2'd0, fw_io_err, drc_capped_w", "fw_io_err, 2'd0, drc_capped_w", '[err]'),
    ('image',    'make', r'TCM_IMAGE \?= player', 'TCM_IMAGE ?= selftest', '[image]'),
    ('qsf',      'qsf',  r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/fw_io\.sv\n', '', '[image]'),
    ('retired',  'emu',  r'// LINEAR-MODE RATE \+ CLOCK', 'secs_bcd x (.clk(clk_sys));\n// LINEAR-MODE RATE + CLOCK', '[retired]'),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--emu', default=os.path.join(ROOT, 'dvd', 'emu.sv'))
    ap.add_argument('--io-h', dest='ioh', default=os.path.join(ROOT, 'dvd', 'fw', 'io.h'))
    ap.add_argument('--qsf', default=os.path.join(ROOT, 'DVD.qsf'))
    ap.add_argument('--sys', default=os.path.join(ROOT, 'dvd', 'fw_cpu_sys.sv'))
    ap.add_argument('--make', default=os.path.join(ROOT, 'dvd', 'fw', 'Makefile'))
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    paths = {'emu': a.emu, 'ioh': a.ioh, 'qsf': a.qsf, 'sys': a.sys, 'make': a.make}
    if not a.red:
        fails = check(*paths.values())
        for f in fails:
            print('  ' + f)
        print('RESULT: PASS' if not fails else f'RESULT: FAIL ({len(fails)})')
        return 1 if fails else 0
    bad = 0
    if check(*paths.values()):
        print('  red: the unmutated tree fails; fix that first')
        return 1
    with tempfile.TemporaryDirectory() as td:
        for name, key, rx, rep, arm in RED:
            src = open(paths[key]).read()
            new, n = re.subn(rx, lambda _m: rep, src, count=1)
            if n != 1:
                print(f'  red {name}: mutation matched nothing')
                bad = 1
                continue
            mp = dict(paths)
            mp[key] = os.path.join(td, name + os.path.basename(paths[key]))
            open(mp[key], 'w').write(new)
            fails = check(*mp.values())
            arms = sorted({f.split(']')[0] + ']' for f in fails})
            if arms == [arm]:
                print(f'  red {name}: fails {arm} as expected')
            else:
                print(f'  red {name}: fails {arms}, expected [{arm}]')
                bad = 1
    print('RESULT: PASS (red)' if not bad else 'RESULT: FAIL (red)')
    return bad


if __name__ == '__main__':
    sys.exit(main())
