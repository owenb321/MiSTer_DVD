#!/usr/bin/env python3
"""check_fw_xmem_wiring.py -- the firmware's DDR3 code path (XMEM) is wired as its benches assume.

WHY THIS IS A SCRIPT AND NOT A BENCH
------------------------------------
bench/dvd/run_fw_xmem.sh proves fw_xmem + ram2_arb + spu_decode's host ports, and
run_fw_cpu.sh [xmem] proves the CPU's window, each HANDED its neighbours. Whether emu.sv
puts the arbiter between dts_cb_mem and the ram2 pins, gives the copier spubuf's ports,
holds the CPU on the copier's flag and routes the faults to telemetry is a set of
connections in a file with no bench -- and half the constants (the window, the host size,
the checksum magic, the DDR3 region) live in C, a linker script and a Python tool the RTL
never sees. Docs: docs/firmware_model.md 4c.

What is checked:
  [arb]   one ram2_arb on clk_sys: master A is dts_cb_mem's ddr_* nets, master B fw_xmem's,
          its ddr_* side the DDRAM2_* pins; DDRAM2_CLK = clk_sys; nothing else in emu.sv
          names a DDRAM2_ pin (one driver)
  [host]  spu_decode's h_* are fw_xmem's same-named nets, and its spubuf's and bitmap's
          ram_init_files are the dvd/fw/xmem.mif and xmem2.mif DVD.qsf names and the Makefile
          builds from the TCM image
  [cpu]   fw_cpu_sys .reset ORs fw_xmem's cpu_hold; its x_* are fw_xmem's c_*
  [const] the window (fw_cpu_sys's decode = link.ld's XMEM ORIGIN = xmem.h's comment), the
          image size (fw_xmem XBYTES = fw_mif.py XBYTES = link.ld's XMEM LENGTH + 4), its split
          (HBYTES = SPU_CAP, the rest within the bitmap), the magic (fw_xmem SUM_MAGIC = fw_mif.py MAGIC), and the DDR3 region
          (fw_xmem DDR_BASE at or above dts_cb_mem's CB_BASE + its 8192 rows)
  [fault] fw_fault ORs the failed sum (~cpu_hold & ~xok) and ram2_arb's own_ovr, and is
          telemetry word 26's bit-5 element; DVD.qsf compiles fw_xmem.sv and ram2_arb.sv
Exit 0 = wired; 1 = named failures. --red mutates copies and requires each to fail
exactly its arm.
"""
import argparse, os, re, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from check_hl_btnn_wiring import strip_comments  # noqa: E402
from check_fw_io_wiring import instances, conn, split_concat  # noqa: E402

DDR_PORTS = ['addr', 'burstcnt', 'read', 'write', 'wdata', 'be', 'busy', 'rdata', 'rvalid']
PIN = {'addr': 'DDRAM2_ADDR', 'burstcnt': 'DDRAM2_BURSTCNT', 'read': 'DDRAM2_RD', 'write': 'DDRAM2_WE',
       'wdata': 'DDRAM2_DIN', 'be': 'DDRAM2_BE', 'busy': 'DDRAM2_BUSY', 'rdata': 'DDRAM2_DOUT',
       'rvalid': 'DDRAM2_DOUT_READY'}


def param(params, src_default, name):
    """a parameter's value: the instance's override, else the module's default"""
    v = conn(params, name)
    if v is None:
        m = re.search(r'parameter\s+(?:\[[^\]]*\]\s*|int(?:eger)?\s+)?' + name + r'\s*=\s*([^,)\n/]+)', src_default)
        v = m and re.sub(r'\s+', '', m.group(1))
    return v


def num(v):
    """29'h0610_2000 / 53248 / 32'hF1A5_C0DE / 0x40000000 -> int (None if not a literal)"""
    if v is None:
        return None
    v = v.replace('_', '')
    m = re.fullmatch(r"(?:\d+)?'([hdb])([0-9a-fA-F]+)", v)
    if m:
        return int(m.group(2), {'h': 16, 'd': 10, 'b': 2}[m.group(1)])
    m = re.fullmatch(r'(0x[0-9a-fA-F]+|\d+)[uU]?', v)
    return int(m.group(1), 0) if m else None


def check(p):
    fails = []
    emu = strip_comments(open(p['emu']).read())
    qsf = '\n'.join(l for l in open(p['qsf']).read().splitlines() if not l.lstrip().startswith('#'))
    sysv = strip_comments(open(p['sys']).read())
    spu = strip_comments(open(p['spu']).read())
    xm = strip_comments(open(p['xmem']).read())
    cbm = strip_comments(open(p['cbm']).read())
    ld = re.sub(r'/\*.*?\*/', '', open(p['ld']).read(), flags=re.S)
    mif = open(p['mif']).read()
    mk = open(p['make']).read()

    arbs, xms = instances(emu, 'ram2_arb'), instances(emu, 'fw_xmem')
    cbs, spus = instances(emu, 'dts_cb_mem'), instances(emu, 'spu_decode')
    cpus = instances(emu, 'fw_cpu_sys')
    if not (len(arbs) == len(xms) == len(cbs) == len(spus) == len(cpus) == 1):
        return [f'[arb] want one each of ram2_arb/fw_xmem/dts_cb_mem/spu_decode/fw_cpu_sys, found '
                f'{len(arbs)}/{len(xms)}/{len(cbs)}/{len(spus)}/{len(cpus)}']
    (ap, ab), (xp, xb), (cp, cb), (sp, sb), (_, ub) = arbs[0], xms[0], cbs[0], spus[0], cpus[0]

    # [arb]
    if conn(ab, 'clk') != 'clk_sys' or conn(xb, 'clk') != 'clk_sys':
        fails.append(f'[arb] ram2_arb .clk({conn(ab, "clk")}) / fw_xmem .clk({conn(xb, "clk")}): want clk_sys')
    for q in DDR_PORTS:
        a, b, d = conn(ab, 'a_' + q), conn(ab, 'b_' + q), conn(ab, 'ddr_' + q)
        if a is None or a != conn(cb, 'ddr_' + q):
            fails.append(f'[arb] .a_{q}({a}) is not dts_cb_mem .ddr_{q}({conn(cb, "ddr_" + q)})')
        if b is None or b != conn(xb, 'ddr_' + q):
            fails.append(f'[arb] .b_{q}({b}) is not fw_xmem .ddr_{q}({conn(xb, "ddr_" + q)})')
        if d != PIN[q]:
            fails.append(f'[arb] .ddr_{q}({d}): want the pin {PIN[q]}')
    if not re.search(r'\bassign\s+DDRAM2_CLK\s*=\s*clk_sys\s*;', emu):
        fails.append('[arb] DDRAM2_CLK is not clk_sys')
    uses = len(re.findall(r'\bDDRAM2_(?:ADDR|BURSTCNT|RD|WE|DIN|BE|BUSY|DOUT_READY|DOUT)\b', emu))
    port_decl = len(re.findall(r'(?m)^\s*(?:input|output)\b[^\n]*\bDDRAM2_(?:ADDR|BURSTCNT|RD|WE|DIN|BE|BUSY|DOUT_READY|DOUT)\b', emu))
    if uses - port_decl != len(PIN):
        fails.append(f'[arb] the DDRAM2 pins are named {uses - port_decl} times outside the port list, '
                     f'want {len(PIN)} (ram2_arb only)')

    # [host]
    for q in ('h_own', 'h_raddr', 'h_q', 'h_q2', 'h_we', 'h_we2', 'h_waddr'):
        if conn(sb, q) is None or conn(sb, q) != conn(xb, q):
            fails.append(f'[host] spu_decode .{q}({conn(sb, q)}) is not fw_xmem .{q}({conn(xb, q)})')
    ri = re.search(r'ram_init_file\s*=\s*"([^"]+)"[^;]*?\breg\s*\[7:0\]\s*spubuf\b', spu)
    if not ri or ri.group(1) != 'dvd/fw/xmem.mif':
        fails.append(f'[host] spubuf ram_init_file is {ri and ri.group(1)}, want dvd/fw/xmem.mif')
    rb = re.search(r'ram_init_file\s*=\s*"([^"]+)"[^;]*?\breg\s*\[1:0\]\s*bmp\b', spu)
    if not rb or rb.group(1) != 'dvd/fw/xmem2.mif':
        fails.append(f'[host] bmp ram_init_file is {rb and rb.group(1)}, want dvd/fw/xmem2.mif')
    for f in ('xmem', 'xmem2'):
        if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+MIF_FILE\s+dvd/fw/' + f + r'\.mif\s*$', qsf):
            fails.append(f'[host] DVD.qsf does not name dvd/fw/{f}.mif')
        if not re.search(r'(?m)^' + f + r'\.mif:\s*\$\(TCM_IMAGE\)\.xhex\b', mk):
            fails.append(f'[host] the Makefile does not build {f}.mif from $(TCM_IMAGE).xhex')

    # [cpu]
    hold = conn(xb, 'cpu_hold')
    rs = (conn(ub, 'reset') or '').split('|')
    if not hold or hold not in rs or len(rs) != 2:
        fails.append(f'[cpu] fw_cpu_sys .reset({conn(ub, "reset")}) does not OR fw_xmem .cpu_hold({hold})')
    for x, c in (('x_stb', 'c_stb'), ('x_we', 'c_we'), ('x_addr', 'c_addr'), ('x_wdata', 'c_wdata'),
                 ('x_sel', 'c_sel'), ('x_ack', 'c_ack'), ('x_data', 'c_data')):
        if conn(ub, x) is None or conn(ub, x) != conn(xb, c):
            fails.append(f'[cpu] fw_cpu_sys .{x}({conn(ub, x)}) is not fw_xmem .{c}({conn(xb, c)})')

    # [const]
    dec = re.search(r"wire\s+i_x\s*=\s*i_adr\[29:14\]\s*==\s*16'h([0-9a-fA-F]+)\s*;", sysv)
    decd = re.search(r"wire\s+d_x\s*=\s*d_adr\[29:18\]\s*==\s*12'h([0-9a-fA-F]+)\s*;", sysv)
    ro = re.search(r"wire\s+d_xro\s*=\s*d_adr\[17:14\]\s*==\s*4'd0\s*\|\|\s*&d_adr\[17:14\]\s*;", sysv)
    xd = re.search(r'XDATA\s*\([^)]*\)\s*:\s*ORIGIN\s*=\s*(0x[0-9a-fA-F]+)\s*,\s*LENGTH\s*=\s*(\d+)K', ld)
    org = re.search(r'XMEM\s*\([^)]*\)\s*:\s*ORIGIN\s*=\s*(0x[0-9a-fA-F]+)\s*,\s*LENGTH\s*=\s*(\d+)', ld)
    win = dec and int(dec.group(1), 16) << 16
    if not dec or not decd or int(decd.group(1), 16) << 20 != win or not org or int(org.group(1), 16) != win:
        fails.append(f'[const] the window: fw_cpu_sys decodes {dec and dec.group(1)}/{decd and decd.group(1)} '
                     f'(byte {win and hex(win)}), link.ld XMEM ORIGIN {org and org.group(1)}')
    # XDATA: the window's 1 MiB less the read-only image's 64 KiB and the top 64, which is past the audio window
    if not ro or not xd or not win or int(xd.group(1), 16) != win + 0x10000 or int(xd.group(2)) != 896:
        fails.append(f'[const] XDATA: link.ld {xd and xd.groups()}, want ({win and hex(win + 0x10000)}, 896), '
                     f'and the image read-only (d_xro {bool(ro)})')
    xbytes = num(param(xp, xm, 'XBYTES'))
    cap = num(param(sp, spu, 'SPU_CAP'))
    mb = re.search(r'(?m)^XBYTES\s*=\s*(\d+)', mif)
    mm = re.search(r'(?m)^MAGIC\s*=\s*(0x[0-9a-fA-F]+)', mif)
    if not (xbytes and mb and org) or not (xbytes == int(mb.group(1)) == int(org.group(2)) + 4 == 65536):
        fails.append(f'[const] the image size: fw_xmem XBYTES {xbytes}, fw_mif.py {mb and mb.group(1)}, '
                     f'link.ld XMEM LENGTH {org and org.group(2)} (+4 for the balance word), want 65536')
    hbytes = num(param(xp, xm, 'HBYTES'))
    mh = re.search(r'(?m)^HBYTES\s*=\s*(\d+)', mif)
    if not (hbytes and cap and mh) or not (hbytes == cap == int(mh.group(1))):
        fails.append(f'[const] the first host: fw_xmem HBYTES {hbytes}, spu_decode SPU_CAP {cap}, fw_mif.py {mh and mh.group(1)}')
    bn = num(param(sp, spu, 'BMP_N'))
    mn = re.search(r'(?m)^BMP_N\s*=\s*(\d+)', mif)
    if not (bn and mn and xbytes and hbytes) or bn != int(mn.group(1)) or (xbytes - hbytes) * 4 > min(bn, 65536):
        fails.append(f'[const] the second host: spu_decode BMP_N {bn}, fw_mif.py {mn and mn.group(1)}, entries '
                     f'{xbytes and hbytes and (xbytes - hbytes) * 4}')
    magic = num(param(xp, xm, 'SUM_MAGIC'))
    if magic is None or not mm or magic != int(mm.group(1), 16):
        fails.append(f'[const] the magic: fw_xmem {magic and hex(magic)}, fw_mif.py {mm and mm.group(1)}')
    base, cbase = num(param(xp, xm, 'DDR_BASE')), num(param(cp, cbm, 'CB_BASE'))
    if base is None or cbase is None or base < cbase + 8192 or base + (960 << 10) // 8 > 0x6120000:
        fails.append(f'[const] the DDR3 region: fw_xmem DDR_BASE {base and hex(base)} overlaps the codebooks '
                     f'(CB_BASE {cbase and hex(cbase)} + 8192 rows) or XDATA leaves the retired audio window (byte 0x30900000)')

    # [fault]
    ok = conn(xb, 'xok')
    ovr = conn(ab, 'own_ovr')
    ff = re.search(r'\bassign\s+fw_fault\s*=\s*([^;]*);', emu)
    terms = [re.sub(r'[\s()]', '', x) for x in ff.group(1).split('|')] if ff else []
    if not ok or not hold or f'~{hold}&~{ok}' not in terms:
        fails.append(f'[fault] fw_fault ({ff and ff.group(1).strip()}) lacks the failed sum ~{hold}&~{ok}')
    if not ovr or ovr not in terms:
        fails.append(f'[fault] fw_fault ({ff and ff.group(1).strip()}) lacks ram2_arb .own_ovr({ovr})')
    tel = instances(emu, 'dvd_telem')
    flags = split_concat(conn(tel[0][1], 'dts_flags') or '') if len(tel) == 1 else None
    if not flags or 'fw_fault' not in flags:
        fails.append(f'[fault] fw_fault is not in dvd_telem .dts_flags ({flags})')
    for f in ('dvd/fw_xmem.sv', 'dvd/ram2_arb.sv'):
        if not re.search(r'(?m)^\s*set_global_assignment\s+-name\s+SYSTEMVERILOG_FILE\s+' + re.escape(f) + r'\s*$', qsf):
            fails.append(f'[fault] DVD.qsf does not compile {f}')
    return fails


RED = [  # (name, file key, regex, replacement, arm that must fail)
    ('a_swap',   'emu',  r'\.a_read \(cb_ddr_read\)', '.a_read (xm_ddr_read)', '[arb]'),
    ('b_rvalid', 'emu',  r'\.b_rvalid \(xm_ddr_rvalid\)', '.b_rvalid (cb_ddr_rvalid)', '[arb]'),
    ('pin',      'emu',  r'\.ddr_busy     \(DDRAM2_BUSY\),\n    \.ddr_rdata    \(DDRAM2_DOUT\),\n    \.ddr_rvalid   \(DDRAM2_DOUT_READY\),\n    \.own_ovr',
                         '.ddr_busy     (1\'b0),\n    .ddr_rdata    (DDRAM2_DOUT),\n    .ddr_rvalid   (DDRAM2_DOUT_READY),\n    .own_ovr', '[arb]'),
    ('direct',   'emu',  r'    \.ddr_addr     \(cb_ddr_addr\),', '    .ddr_addr     (DDRAM2_ADDR),', '[arb]'),
    ('h_we',     'emu',  r'\.h_we       \(xm_h_we\),', ".h_we       (1'b0),", '[host]'),
    ('h_we2',    'emu',  r'\.h_we2      \(xm_h_we2\)', '.h_we2      (xm_h_we)', '[host]'),
    ('init2',    'spu',  r'ram_init_file = "dvd/fw/xmem2\.mif"', 'ram_init_file = "dvd/fw/xmem.mif"', '[host]'),
    ('split',    'emu',  r'\.HBYTES\(53248\)', '.HBYTES(49152)', '[const]'),
    ('init',     'spu',  r'ram_init_file = "dvd/fw/xmem\.mif"', 'ram_init_file = "dvd/fw/tcm.mif"', '[host]'),
    ('qsf_mif',  'qsf',  r'(?m)^set_global_assignment -name MIF_FILE dvd/fw/xmem\.mif\n', '', '[host]'),
    ('hold',     'emu',  r'\.reset    \(fw_rst \| xm_cpu_hold\)', '.reset    (fw_rst)', '[cpu]'),
    ('x_ack',    'emu',  r'\.x_ack    \(xm_ack\)', '.x_ack    (xm_stb)', '[cpu]'),
    ('x_we',     'emu',  r'\.x_we     \(xm_we\)', ".x_we     ()", '[cpu]'),
    ('xdata',    'ld',   r'ORIGIN = 0x40010000', 'ORIGIN = 0x40000000', '[const]'),
    ('xdro',     'sys',  r"d_adr\[17:14\] == 4'd0", "d_adr[17:14] == 4'd5", '[const]'),
    ('window',   'ld',   r'ORIGIN = 0x40000000', 'ORIGIN = 0x10000000', '[const]'),
    ('size',     'ld',   r'LENGTH = 65532', 'LENGTH = 65536', '[const]'),
    ('magic',    'mif',  r'MAGIC = 0xF1A5C0DE', 'MAGIC = 0xF1A5C0DF', '[const]'),
    ('base',     'emu',  r"\.DDR_BASE\(29'h0610_2000\)", ".DDR_BASE(29'h0610_1000)", '[const]'),
    ('f_sum',    'emu',  r'\(~xm_cpu_hold & ~xm_xok\) \| ', '', '[fault]'),
    ('f_ovr',    'emu',  r' \| ram2_own_ovr\b', '', '[fault]'),
    ('qsf_arb',  'qsf',  r'(?m)^set_global_assignment -name SYSTEMVERILOG_FILE dvd/ram2_arb\.sv\n', '', '[fault]'),
]


def main():
    ap = argparse.ArgumentParser()
    j = lambda *a: os.path.join(ROOT, *a)
    paths = {'emu': j('dvd', 'emu.sv'), 'qsf': j('DVD.qsf'), 'sys': j('dvd', 'fw_cpu_sys.sv'),
             'spu': j('dvd', 'spu_decode.sv'), 'xmem': j('dvd', 'fw_xmem.sv'),
             'cbm': j('dvd', 'dts', 'dts_cb_mem.sv'), 'ld': j('dvd', 'fw', 'link.ld'),
             'mif': j('tools', 'fw_mif.py'), 'make': j('dvd', 'fw', 'Makefile')}
    for k in paths:
        ap.add_argument('--' + k, default=paths[k])
    ap.add_argument('--red', action='store_true')
    a = ap.parse_args()
    paths = {k: getattr(a, k) for k in paths}
    if not a.red:
        fails = check(paths)
        for f in fails:
            print('  ' + f)
        print('RESULT: PASS' if not fails else f'RESULT: FAIL ({len(fails)})')
        return 1 if fails else 0
    bad = 0
    if check(paths):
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
            fails = check(mp)
            arms = sorted({f.split(']')[0] + ']' for f in fails})
            if arms == [arm]:
                print(f'  red {name}: fails {arm} as expected')
            else:
                print(f'  red {name}: fails {arms}, expected [{arm}]')
                for f in fails[:3]:
                    print('      ' + f)
                bad = 1
    print('RESULT: PASS (red)' if not bad else 'RESULT: FAIL (red)')
    return bad


if __name__ == '__main__':
    sys.exit(main())
