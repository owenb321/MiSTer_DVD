#!/usr/bin/env python3
"""reader_parse_measure.py -- how much of dvd_iso_reader is parsing? (firmware model, phase 0)

docs/firmware_model.md phase 0 / logic_reclaim.md 10b's first step: split the reader's
state arms into "pump" (drives sd_* or the stream) and "parse" (only reads the sector
buffer), and measure what the parse side costs.

Method (measurement only, nothing here is built into the core):
  1. Synthesize dvd/dvd_iso_reader.sv on its own (quartus_map, the reader as top).
  2. Write a variant where every parse arm of the state case is REPLACED by one arm
     that is a firmware-style register write port: each register any parse arm wrote
     becomes writable from fw_we/fw_sel/fw_a/fw_d, and the next state comes from
     fw_next. The kept arms and everything outside the case are verbatim.
  3. Synthesize the variant. The difference is what moving the parse arms into
     firmware removes from the reader, with the write port's own cost already paid.

Why a stub and not a bit-identical module split: the parse and pump arms share one
always block and ~250 registers. A physical split would be a large refactor whose only
product is a number, and phase 3 deletes the parse arms anyway. The write port keeps
every register the pump still reads alive (fed from an input), so the pump's logic is
not optimised away and the saving is not overstated. Registers that only parse logic
read disappear, which is right: they become firmware variables.

Two keep-sets bound the answer:
  pump      only S_SECREAD and S_STREAM stay (everything else is firmware)
  junction  also keeps the cell-to-cell junction, the NAV probe and the angle pick
            (firmware_model.md 3 keeps seamless junctions and the NAV probe in logic)

Usage:
  tools/reader_parse_measure.py classify          # state arms, lines, pump/parse
  tools/reader_parse_measure.py synth [--out DIR] # quartus_map x3 in Docker, table
"""
import argparse, os, re, shutil, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
READER = os.path.join(ROOT, 'dvd', 'dvd_iso_reader.sv')
EXTRA = [os.path.join(ROOT, 'dvd', 'bcd_time_add.sv')]
IMAGE = os.environ.get('QUARTUS_DOCKER_IMAGE', 'raetro/quartus:mister')

KEEP = {
    'pump': ['S_SECREAD', 'S_STREAM'],
    'junction': ['S_SECREAD', 'S_STREAM', 'S_EXT_LOAD', 'S_CELL_LOAD', 'S_CELL_LOAD2',
                 'S_CELL_SEEK', 'S_LAT', 'S_NAV_SEEK', 'S_NAV_CHK', 'S_NAV_VOB',
                 'S_ANGLE_PICK', 'S_FETCH'],
}
PUMP_RE = re.compile(r'\b(sd_rd|sd_lba|stream_valid|stream_data)\s*<=')
# a nonblocking assignment at a statement start (not a <= comparison in a condition)
NBA_RE = re.compile(r'(?:^|;|\bbegin\b|\belse\b|\bend\b|:)\s*([A-Za-z_]\w*)\s*((?:\[[^\]]*\])*)\s*<=(?!=)', re.M)
KW = {'state', 'if', 'else', 'begin', 'end', 'case'}


def strip(line):
    return re.sub(r'//.*', '', line)


def arms(lines):
    """[(first_line, end_line, state)] for the main state case's arms."""
    nc = [strip(l) for l in lines]
    case0 = next(i for i, l in enumerate(nc) if re.match(r'\s*case\s*\(\s*state\s*\)', l)
                 and any(re.match(r'\s{12}S_INIT\s*:', x) for x in nc[i:i + 200]))
    st = [(i, m.group(1)) for i, l in enumerate(nc) if i > case0
          and (m := re.match(r'\s{12}(S_[A-Z0-9_]+)\s*:', l))]
    err = next(i for i, n in st if n == 'S_ERROR')
    end = err + 1
    while not re.match(r'\s{12}(default|endcase)\b', nc[end]):
        end += 1
    out = []
    for k, (a, n) in enumerate(st):
        b = st[k + 1][0] if k + 1 < len(st) else end
        out.append((a, b, n))
        if n == 'S_ERROR':
            break
    return out


def classify(lines):
    nc = [strip(l) for l in lines]
    for a, b, n in arms(lines):
        p = sorted(set(PUMP_RE.findall('\n'.join(nc[a:b]))))
        yield n, b - a, p


def stub(src, keep):
    lines = src.split('\n')
    nc = [strip(l) for l in lines]
    mems = set(re.findall(r'^\s*(?:reg|logic)\b[^;\n]*?\b(\w+)\s*\[[^\]]+\]\s*;',
                          '\n'.join(nc), re.M))
    targets, parse, skip = {}, [], set()
    for a, b, n in arms(lines):
        if n in keep:
            continue
        parse.append(n)
        skip.update(range(a, b))
        for t, _ in NBA_RE.findall('\n'.join(nc[a:b])):
            if t not in KW:
                targets.setdefault(t, t in mems)
    if not parse:
        raise SystemExit('reader_parse_measure: no parse arms found')
    arm = ['            ' + ', '.join(parse) + ': begin',
           '                if (fw_we) case (fw_sel)']
    for k, (t, ism) in enumerate(sorted(targets.items())):
        arm.append(f"                    10'd{k}: {t}{'[fw_a]' if ism else ''} <= fw_d;")
    arm += ['                    default: ;', '                endcase',
            '                state <= fw_next;', '            end']
    first = min(skip)
    out = []
    for i, l in enumerate(lines):
        if i == first:
            out += arm
        if i not in skip:
            out.append(l)
    s = '\n'.join(out)
    s, n = re.subn(r'(\n\s*input\s+clk\s*,)',
                   r'\n    input fw_we, input [9:0] fw_sel, input [15:0] fw_a,'
                   r' input [127:0] fw_d, input [5:0] fw_next,\1', s, count=1)
    if n != 1:
        raise SystemExit('reader_parse_measure: could not add the write port')
    return s, len(parse), len(targets)


QSF = """set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE 5CSEBA6U23I7
set_global_assignment -name TOP_LEVEL_ENTITY dvd_iso_reader
set_global_assignment -name SYSTEMVERILOG_FILE dvd_iso_reader.sv
set_global_assignment -name SYSTEMVERILOG_FILE bcd_time_add.sv
"""


def synth_one(d, reader_text):
    os.makedirs(d, exist_ok=True)
    open(os.path.join(d, 'dvd_iso_reader.sv'), 'w').write(reader_text)
    for f in EXTRA:
        shutil.copy(f, d)
    open(os.path.join(d, 'rdr.qsf'), 'w').write(QSF)
    open(os.path.join(d, 'rdr.qpf'), 'w').write('PROJECT_REVISION = "rdr"\n')
    d = os.path.abspath(d)
    cmd = ['quartus_map', 'rdr']
    if not shutil.which('quartus_map'):
        cmd = ['docker', 'run', '--rm', '-u', f'{os.getuid()}:{os.getgid()}', '-e', 'HOME=/tmp',
               '-v', f'{d}:{d}', '-w', d, IMAGE] + cmd
    with open(os.path.join(d, 'map.log'), 'w') as log:
        rc = subprocess.call(cmd, cwd=d, stdout=log, stderr=subprocess.STDOUT)
    rpt = os.path.join(d, 'rdr.map.rpt')
    if rc or not os.path.exists(rpt):
        raise SystemExit(f'reader_parse_measure: quartus_map failed, see {d}/map.log')
    t = open(rpt).read()
    get = lambda k: int(re.search(re.escape(k) + r'\s*;\s*([\d,]+)', t).group(1).replace(',', ''))
    return {'aluts': get('Combinational ALUT usage for logic'),
            'regs': get('Dedicated logic registers'),
            'bits': get('Total block memory bits')}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sp = ap.add_subparsers(dest='cmd', required=True)
    sp.add_parser('classify')
    s = sp.add_parser('synth')
    s.add_argument('--out', default=os.path.join(ROOT, '.sim', 'reader_parse'))
    a = ap.parse_args()
    src = open(READER).read()
    if a.cmd == 'classify':
        tot = {'pump': 0, 'parse': 0}
        for n, ln, p in classify(src.split('\n')):
            side = 'pump' if p else 'parse'
            tot[side] += ln
            print(f'{n:15s} {ln:5d} lines  {side}{"  (" + ",".join(p) + ")" if p else ""}')
        print(f'arm lines: pump {tot["pump"]}, parse {tot["parse"]}')
        return
    rows = [('as is', synth_one(os.path.join(a.out, 'full'), src), None)]
    for name, keep in KEEP.items():
        text, na, nt = stub(src, set(keep))
        rows.append((f'{name}-only ({na} arms -> port, {nt} regs)',
                     synth_one(os.path.join(a.out, name), text), None))
    base = rows[0][1]
    print(f'{"reader":44s} {"ALUTs":>7s} {"regs":>6s} {"M10K bits":>10s}  ALUT delta')
    for name, r, _ in rows:
        d = r['aluts'] - base['aluts']
        print(f'{name:44s} {r["aluts"]:7d} {r["regs"]:6d} {r["bits"]:10d}  '
              f'{d:+d} ({100 * d / base["aluts"]:+.0f} %)')


if __name__ == '__main__':
    main()
