#!/usr/bin/env python3
"""rv32_iss.py -- a reference RV32IM instruction-set simulator for the firmware model.

Runs a dvd/fw image (the same .hex the RTL loads) on the spike's memory map
(dvd/fw/mmio.h) and writes the same trace lines as bench/dvd/fw_cpu_tb.sv:
    T <word>   TRACE store          S <addr> <word>   RAM store (the word after it)
    M <n> <i>  MARK (here: instructions retired, not cycles)
    D <word>   DONE
run_fw_cpu.sh diffs the T/S/D lines against the RTL CPU's: that is the lockstep check
(docs/firmware_model.md section 8). Written from the RISC-V unprivileged spec, not from
VexRiscv; the host build of the same C is the third opinion when the two disagree.

Usage: rv32_iss.py <image.hex> [-o trace] [--words 4096] [--max 50000000] [--ifo x.bin]
       rv32_iss.py --selftest      # hand-assembled checks of the encodings it decodes
"""
import argparse, sys

MASK = 0xffffffff


def sx(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


class ISS:
    def __init__(self, words, n_words=4096):
        self.mem = list(words) + [0] * (n_words - len(words))
        self.n = n_words
        self.x = [0] * 32
        self.pc = 0
        self.retired = 0
        self.out = []
        self.done = None
        self.ifo = b''

    # ---- memory (little-endian words) ----
    def load(self, a, size, signed):
        if a >> 28 == 1:
            return 0
        if a >> 28 == 2:                        # the read-only IFO window
            o = a & 0x0fffffff
            if o >= len(self.ifo):
                v = 0
            else:
                v = int.from_bytes(self.ifo[o:o + size].ljust(size, b'\0'), 'little')
            return sx(v, 8 * size) & MASK if signed else v
        w = a >> 2
        if w >= self.n:
            raise RuntimeError('load outside RAM: %08x at pc %08x' % (a, self.pc))
        if a % size:
            raise RuntimeError('misaligned load %08x at pc %08x' % (a, self.pc))
        v = (self.mem[w] >> (8 * (a & 3))) & ((1 << (8 * size)) - 1)
        return sx(v, 8 * size) & MASK if signed else v

    def store(self, a, size, v):
        if a % size:
            raise RuntimeError('misaligned store %08x at pc %08x' % (a, self.pc))
        if a >> 28 == 1:
            off = a & 0xff
            if off == 0x00:
                self.out.append('T %08x' % (v & MASK))
            elif off == 0x04:
                self.out.append('D %08x' % (v & MASK))
                self.done = v & MASK
            elif off == 0x08:
                self.out.append('M %d %d' % (v & MASK, self.retired))
            else:
                raise RuntimeError('MMIO store to %08x' % a)
            return
        w = a >> 2
        if w >= self.n:
            raise RuntimeError('store outside RAM: %08x at pc %08x' % (a, self.pc))
        sh = 8 * (a & 3)
        m = ((1 << (8 * size)) - 1) << sh
        self.mem[w] = (self.mem[w] & ~m & MASK) | ((v << sh) & m)
        self.out.append('S %08x %08x' % (a & ~3, self.mem[w]))

    # ---- one instruction ----
    def step(self):
        pc = self.pc
        if pc & 3 or (pc >> 2) >= self.n:
            raise RuntimeError('bad pc %08x' % pc)
        ins = self.mem[pc >> 2]
        op, rd, f3 = ins & 0x7f, (ins >> 7) & 31, (ins >> 12) & 7
        rs1, rs2, f7 = (ins >> 15) & 31, (ins >> 20) & 31, ins >> 25
        a, b = self.x[rs1], self.x[rs2]
        imm_i = sx(ins >> 20, 12)
        imm_s = sx(((ins >> 25) << 5) | ((ins >> 7) & 31), 12)
        imm_b = sx(((ins >> 31) << 12) | (((ins >> 7) & 1) << 11) | (((ins >> 25) & 63) << 5)
                   | (((ins >> 8) & 15) << 1), 13)
        imm_u = ins & 0xfffff000
        imm_j = sx(((ins >> 31) << 20) | (((ins >> 12) & 255) << 12) | (((ins >> 20) & 1) << 11)
                   | (((ins >> 21) & 1023) << 1), 21)
        npc, r = (pc + 4) & MASK, None
        if op == 0x37:
            r = imm_u
        elif op == 0x17:
            r = (pc + imm_u) & MASK
        elif op == 0x6f:
            r, npc = (pc + 4) & MASK, (pc + imm_j) & MASK
        elif op == 0x67 and f3 == 0:
            r, npc = (pc + 4) & MASK, (a + imm_i) & ~1 & MASK
        elif op == 0x63:
            sa, sb = sx(a, 32), sx(b, 32)
            take = {0: a == b, 1: a != b, 4: sa < sb, 5: sa >= sb, 6: a < b, 7: a >= b}.get(f3)
            if take is None:
                raise RuntimeError('bad branch %08x at %08x' % (ins, pc))
            if take:
                npc = (pc + imm_b) & MASK
        elif op == 0x03:
            size, signed = {0: (1, True), 1: (2, True), 2: (4, False), 4: (1, False),
                            5: (2, False)}[f3]
            r = self.load((a + imm_i) & MASK, size, signed)
        elif op == 0x23:
            self.store((a + imm_s) & MASK, {0: 1, 1: 2, 2: 4}[f3], b)
        elif op == 0x13:
            sh = (ins >> 20) & 31
            if f3 == 0: r = a + imm_i
            elif f3 == 2: r = int(sx(a, 32) < imm_i)
            elif f3 == 3: r = int(a < (imm_i & MASK))
            elif f3 == 4: r = a ^ imm_i
            elif f3 == 6: r = a | imm_i
            elif f3 == 7: r = a & imm_i
            elif f3 == 1: r = a << sh
            elif f3 == 5: r = (sx(a, 32) >> sh) if f7 & 0x20 else a >> sh
            r &= MASK
        elif op == 0x33 and f7 == 1:
            sa, sb = sx(a, 32), sx(b, 32)
            if f3 == 0: r = sa * sb
            elif f3 == 1: r = (sa * sb) >> 32
            elif f3 == 2: r = (sa * b) >> 32
            elif f3 == 3: r = (a * b) >> 32
            elif f3 == 4:
                r = -1 if sb == 0 else (sa if (sa == -2**31 and sb == -1) else
                                        abs(sa) // abs(sb) * (1 if (sa < 0) == (sb < 0) else -1))
            elif f3 == 5: r = MASK if b == 0 else a // b
            elif f3 == 6:
                r = sa if sb == 0 else (0 if (sa == -2**31 and sb == -1) else
                                        (abs(sa) % abs(sb)) * (1 if sa >= 0 else -1))
            elif f3 == 7: r = a if b == 0 else a % b
            r &= MASK
        elif op == 0x33:
            sh = b & 31
            key = (f3, f7)
            if key == (0, 0): r = a + b
            elif key == (0, 0x20): r = a - b
            elif key == (1, 0): r = a << sh
            elif key == (2, 0): r = int(sx(a, 32) < sx(b, 32))
            elif key == (3, 0): r = int(a < b)
            elif key == (4, 0): r = a ^ b
            elif key == (5, 0): r = a >> sh
            elif key == (5, 0x20): r = sx(a, 32) >> sh
            elif key == (6, 0): r = a | b
            elif key == (7, 0): r = a & b
            else: raise RuntimeError('bad op %08x at %08x' % (ins, pc))
            r &= MASK
        elif ins == 0x30529073:                    # csrw mtvec, t0 (start.S): no traps here
            pass
        elif op == 0x0f:
            pass                                    # fence: no-op here
        else:
            raise RuntimeError('unsupported instruction %08x at %08x' % (ins, pc))
        if r is not None and rd:
            self.x[rd] = r & MASK
        self.pc = npc
        self.retired += 1

    def run(self, max_ins):
        while self.done is None:
            if self.retired >= max_ins:
                raise RuntimeError('no DONE after %d instructions' % max_ins)
            self.step()
        return self.done


def selftest():
    """A few hand-assembled encodings with known results: the decoder's own red arm."""
    prog = [
        0x00500093,   # addi x1,x0,5
        0xffd00113,   # addi x2,x0,-3
        0x022081b3,   # mul  x3,x1,x2        -> -15
        0x0220c233,   # div  x4,x1,x2        -> -1
        0x0220e2b3,   # rem  x5,x1,x2        -> 2
        0x02015333,   # divu x6,x2,x0        -> 0xffffffff (div by zero)
        0x4020d393,   # srai x7,x1,2         -> 1
        0x100004b7,   # lui  x9,0x10000      (MMIO)
        0x0034a023,   # sw   x3,0(x9)        T fffffff1
        0x0044a023,   # sw   x4,0(x9)        T ffffffff
        0x0054a023,   # sw   x5,0(x9)        T 00000002
        0x0064a023,   # sw   x6,0(x9)        T ffffffff
        0x0074a023,   # sw   x7,0(x9)        T 00000001
        0x0014a223,   # sw   x1,4(x9)        D 00000005
    ]
    s = ISS(prog, 64)
    s.run(100)
    want = ['T fffffff1', 'T ffffffff', 'T 00000002', 'T ffffffff', 'T 00000001', 'D 00000005']
    ok = s.out == want
    print('rv32_iss selftest: %s' % ('PASS' if ok else 'FAIL %r' % s.out))
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('hex', nargs='?')
    ap.add_argument('-o', '--out')
    ap.add_argument('--words', type=int, default=4096)
    ap.add_argument('--max', type=int, default=50_000_000)
    ap.add_argument('--selftest', action='store_true')
    ap.add_argument('--ifo', help='raw bytes for the 0x2000_0000 window (fw_ifo.py .bin)')
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    words = [int(l, 16) for l in open(a.hex) if l.strip()]
    s = ISS(words, a.words)
    if a.ifo:
        s.ifo = open(a.ifo, 'rb').read()[:65536]
    try:
        s.run(a.max)
    except RuntimeError as e:
        print('rv32_iss: %s' % e, file=sys.stderr)
        return 2
    text = '\n'.join(s.out) + '\n'
    if a.out:
        open(a.out, 'w').write(text)
    else:
        sys.stdout.write(text)
    print('rv32_iss: DONE %08x after %d instructions' % (s.done, s.retired), file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())
