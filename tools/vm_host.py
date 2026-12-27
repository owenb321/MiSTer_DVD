#!/usr/bin/env python3
"""vm_host.py -- the firmware's DVD VM (dvd/fw/vm.h) on the host, as the machine inside
tools/nav_shell.py's wrapper model (docs/firmware_model.md 4m).

FwMachine has the interface of nav_isa.Machine, the microcode emulator it replaces: the
same wrapper callbacks (inp, out, ldc, ldp, wev), reset / restart / run, .ram, .waiting,
.fuse. The code is the C the player runs, compiled natively from tools/vm_host.c.

Checked at every rest: the GPRM copies the firmware sends nav_trace equal its own GPRMs.
YIELD=n makes a command block yield every n commands, as a spent slice does.

RED arms (MUT below): a text substitution in a copy of vm.h, one per claim. The names are
the ;MUT arms of the microcode the C was ported from; vm_ab.py and vm_restore_check.py run
them, `snap*` against the snapshot's words and `rst*` against a restore's round trip.
"""
import ctypes
import hashlib
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import nav_isa as N  # noqa: E402

VMH = os.path.join(REPO, 'dvd', 'fw', 'vm.h')
SRC = os.path.join(HERE, 'vm_host.c')
OUT = os.path.join(REPO, '.sim', 'vm_host')
SP = (4, 5, 9, 10, 13)

MUT = {   # name: (text in vm.h, replacement); the text must occur exactly once
    'mountclear': ('for (uint32_t i = 0; i < 16; i++) gset(i, 0);', ''),
    'usrstuck': ('if (a == A_IDLE)   { vm_flags(0xFFFFu ^ F_USR, 0);', 'if (a == A_IDLE)   { vm_flags(0xFFFFu, 0);'),
    'gidx': ('return vm.r[M_GPRM + (x & 15u)];\n    switch', 'return vm.r[M_GPRM + (x & 7u)];\n    switch'),
    'tickwrite': ('gset(i, vm.r[M_GPRM + i] + 1u);', '(void)i;'),
    'snapram': ('i < SNAP_RAM_END; i++) VO(O_SNAP,', 'i < SNAP_RAM_END - 1u; i++) VO(O_SNAP,'),
    'snapsprm': ('VO(O_SNAP, evreg(0x80u | i));', 'VO(O_SNAP, evreg(0x80u | (i & 23u)));'),
    'rstram': ('gset(i, v); else vm.r[i] = (uint16_t)v;', '(void)v; else vm.r[i] = (uint16_t)v;'),
    'rstsprm': ('vm.sp[i] = (uint16_t)rdw(SNAP_RAM_END + spn[i]);', '(void)spn[i];'),
    'rstw': ('VO(O_RSTW, rdw(RSTW_FIRST + i));', '(void)i;'),
    'rstfrz': ('    VO(O_PULSE, PB_FRZ8);\n', ''),
    'rsthint': ('vm.sp[SP5] | 0x8000u);', 'vm.sp[SP5]);'),
    'rstttr': ('    vm.r[M_TT_RESOLVE] = 0;\n    VO(O_PULSE, PB_RSTDONE);', '    VO(O_PULSE, PB_RSTDONE);'),
    'chnat': ('vm_flags(0xFFFFu ^ F_NAT, 0);\n    if (VI(P_MENU_ACTIVE))', 'vm_flags(0xFFFFu, F_NAT);\n    if (VI(P_MENU_ACTIVE))'),
    'chmenu': ('    if (VI(P_MENU_ACTIVE)) return A_IDLE;\n', ''),
    'chfirst': ('VO(O_J_PGN, 0xFFu);', 'VO(O_J_PGN, 0);'),
    'chnext': ('if ((vm.blkf & F_USR) && (p =', 'if (0 && (p ='),
    'werrbtn': ('else { VO(O_EVCLR, EV_BTN);', 'else { if ((ev & 15u) == WEVW_TIMEOUT) VO(O_EVCLR, EV_BTN);'),
    'wtobtn': ('else { VO(O_EVCLR, EV_BTN);', 'else { if ((ev & 15u) != WEVW_TIMEOUT) VO(O_EVCLR, EV_BTN);'),
    'cmpswap': ('return dcmp(i0 >> 4, a, b);', 'return dcmp(i0 >> 4, b, a);'),
    'setalways': ('if (op && (c || type == 4u)) {', 'if (op) {'),
    'swaporder': ('case 2:  gset(reg2, d); break;', 'case 2:  gset(reg2, v); break;'),
    'swap1': ('case 2:  gset(reg2, d); break;', 'case 2:  gset(reg2, d); return;'),
    't4latched': ('if (type == 4u) c = cond(i, CT4);', ''),
    'callss': ('if (call) v = VI(P_CUR_VTS);', 'if (0) v = VI(P_CUR_VTS);'),
    # the port's own: a yield that loses its place
    'yieldlost': ('{ vm.run = 1; return; }', '{ return; }'),
}


class State(ctypes.Structure):
    _fields_ = [('r', ctypes.c_uint16 * N.VM_NRAM), ('sp', ctypes.c_uint16 * 5)] + \
               [(n, ctypes.c_uint16) for n in ('pc', 'base', 'end', 'fuse', 'blkf', 'run')]


U = ctypes.c_uint32
FN1 = ctypes.CFUNCTYPE(U, U)
FN0 = ctypes.CFUNCTYPE(U)
PR2 = ctypes.CFUNCTYPE(None, U, U)
PR1 = ctypes.CFUNCTYPE(None, U)
_libs = {}


def mutate_text(text, arm):
    """vm.h with the RED arm `arm` applied."""
    if arm not in MUT:
        raise N.SeqError('vm_host: no arm %s in MUT' % arm)
    old, new = MUT[arm]
    if text.count(old) != 1:
        raise N.SeqError('vm_host: arm %s: its text occurs %d times in vm.h' % (arm, text.count(old)))
    return text.replace(old, new)


def lib(mutate=None):
    """The compiled VM (cached by its sources' hash, so parallel runs can share it)."""
    if mutate in _libs:
        return _libs[mutate]
    text = open(VMH).read()
    if mutate:
        text = mutate_text(text, mutate)
    parts = text + open(SRC).read() + open(N.VMMAP).read()
    tag = hashlib.sha256(parts.encode()).hexdigest()[:16]
    os.makedirs(OUT, exist_ok=True)
    so = os.path.join(OUT, tag + '.so')
    if not os.path.exists(so):
        h = os.path.join(OUT, '%s.%d.h' % (tag, os.getpid()))
        open(h, 'w').write(text)
        tmp = so + '.%d' % os.getpid()
        p = subprocess.run(['gcc', '-O1', '-Wall', '-shared', '-fPIC', '-I', os.path.dirname(VMH),
                            '-DVM_H="%s"' % h, '-o', tmp, SRC], capture_output=True, text=True)
        os.remove(h)
        if p.returncode:
            raise N.SeqError('vm_host: build failed:\n' + p.stderr)
        os.replace(tmp, so)
    li = ctypes.CDLL(so)
    li.vmh_state.restype = ctypes.POINTER(State)
    li.vmh_bind.argtypes = [ctypes.c_void_p] * 7 + [U]
    _libs[mutate] = li
    return li


class FwMachine:
    MAXPASS = 200000

    def __init__(self, io, mutate=None):
        self.io = io
        self.lib = lib(mutate)
        self.live = self.lib.vmh_state().contents
        self.yield_n = int(os.environ.get('YIELD', '0'))
        self.exc = None
        self.cb = [FN1(self._g(io.inp)), FN1(self._g(io.ldp)), FN1(self._g(io.ldc)), FN0(self._g(self._ev)),
                   PR2(self._g(io.out)), PR1(self._g(self._park)), PR2(self._g(self._gprm))]
        self.trace = []
        self.cycles = 0
        self.reset()

    def _g(self, f):
        """A callback that keeps its exception for run() (ctypes only prints it)."""
        def g(*a):
            try:
                return f(*a) or 0
            except Exception as e:           # noqa: BLE001
                self.exc = self.exc or e
                return 0
        return g

    # ---- the adapter (dvd/dvd_vm.sv vm_fw_port) ----
    def _ev(self):
        if not self.own:
            return 0
        if self.waiting is None:
            return 0x80000000
        m = self.waiting
        idx = self.io.wev(m)
        if idx is None:
            self.quiet = True
            return 0x80000000 | m << 5
        self.waiting = None
        return 0x80000000 | m << 5 | 0x10 | idx

    def _park(self, m):
        if m == 2:
            self.own = True
        else:
            self.waiting = m

    def _gprm(self, k, v):
        self.gcopy[k] = v

    # ---- the machine ----
    def reset(self):
        self.st = State()
        self.gcopy = [0] * 16
        self.restart()

    def restart(self):
        self.own = False
        self.waiting = None

    def run(self):
        self.lib.vmh_bind(*[ctypes.cast(c, ctypes.c_void_p) for c in self.cb], self.yield_n)
        ctypes.memmove(ctypes.byref(self.live), ctypes.byref(self.st), ctypes.sizeof(State))
        self.quiet = False
        n = 0
        while not self.quiet:
            self.lib.vmh_pass()
            n += 1
            if self.exc:
                e, self.exc = self.exc, None
                raise e
            if n > self.MAXPASS:
                raise N.SeqError('no rest after %d passes' % n)
        ctypes.memmove(ctypes.byref(self.st), ctypes.byref(self.live), ctypes.sizeof(State))
        if self.gcopy != list(self.st.r[:16]):
            raise N.SeqError('the GPRM copies differ: %s vs %s' % (self.gcopy, list(self.st.r[:16])))
        return n

    @property
    def ram(self):
        """The microcode's data RAM, as its map lays it out."""
        r = list(self.st.r) + [0] * (N.RAM_WORDS - N.VM_NRAM)
        for i, n in enumerate(SP):
            r[N.RAM_MAP['SPRMI'] + n] = self.st.sp[i]
        return r

    @property
    def fuse(self):
        return self.st.fuse


if __name__ == '__main__':
    # vm_host.py --mutate ARM FILE: apply the arm to a copy of vm.h (bench/dvd/fw_mut.sh)
    if len(sys.argv) != 4 or sys.argv[1] != '--mutate':
        sys.exit('usage: vm_host.py --mutate ARM FILE')
    try:
        new_text = mutate_text(open(sys.argv[3]).read(), sys.argv[2])
    except N.SeqError as e:
        sys.exit(str(e))
    open(sys.argv[3], 'w').write(new_text)
