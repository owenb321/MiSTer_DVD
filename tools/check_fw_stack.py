#!/usr/bin/env python3
"""The player firmware's deepest stack use, from its disassembly (docs/firmware_model.md 4r).

    tools/check_fw_stack.py dvd/fw/player.lst dvd/fw/player.map
    tools/check_fw_stack.py --selftest

There are two stacks: main's (what .bss leaves of the TCM) and the one coroutine's (coro.h,
CO_STACK). For each, the worst call chain's frames are added up and must leave MARGIN bytes.
Frames are the `addi sp,sp,-N` of each function; calls are every jal/j/jalr objdump names.
A call through a pointer is charged the deepest function that nothing calls by name (the
overlays' turns). Refused, not guessed: recursion, a pointer call from a function not listed in
POINTER, a frame whose size is computed. dvd/fw/Makefile runs this at every build.
"""
import re, sys
MARGIN = 128
CO_STACK, CO_USED = 1024, 64 + 4      # the first frame co_start lays out, and the mark
CO_ENTRY = re.compile(r'_co(\.|$)')   # coroutine entries by name: vr_co, fl_co
POINTER = {'ov_run'}


def parse(text):
    fn, frame, calls, ptr, bad = None, {}, {}, set(), []
    for l in text.splitlines():
        m = re.match(r'^[0-9a-f]+ <([^>]+)>:', l)
        if m:
            fn = m[1]; frame[fn] = 0; calls[fn] = set(); continue
        p = l.rstrip().split('\t')
        if fn is None or len(p) < 3:
            continue
        op, arg = p[2].strip(), ' '.join(p[3:])
        m = re.match(r'sp,sp,(-?\d+)', arg)
        if op in ('addi', 'add') and m:
            frame[fn] += max(0, -int(m[1]))
        elif op in ('add', 'sub') and arg.startswith('sp,') and fn != '_start':
            bad.append(f'{fn}: the frame size is computed ({op} {arg})')
        t = re.search(r'<([^>+]+)>', arg)
        if op in ('jal', 'j', 'call', 'tail', 'jalr', 'jr') and t:
            if t[1] != fn:
                calls[fn].add(t[1])
            elif op in ('jal', 'call') :
                bad.append(f'{fn}: calls itself')
        elif op in ('jalr', 'jr') and not (op == 'jr' and arg.strip() == 'ra'):
            ptr.add(fn)
    return frame, calls, ptr, bad


def deepest(text):
    """-> (main bytes, chain), (coroutine bytes, chain), problems"""
    frame, calls, ptr, bad = parse(text)
    for f in sorted(ptr - POINTER):
        bad.append(f'{f}: calls through a pointer and is not in POINTER')
    named = set().union(*calls.values()) if calls else set()
    loose = [f for f in frame if f not in named and f != '_start' and f != 'main']
    co = [f for f in loose if CO_ENTRY.search(f)]
    turns = [f for f in loose if f not in co and f != '_trap']
    memo = {}

    def d(f, path=()):
        if f in path:
            bad.append('recursion: ' + ' > '.join(path[path.index(f):] + (f,)))
            return 0, ()
        if f not in memo:
            best = (0, ())
            for c in list(calls.get(f, ())) + (turns if f in ptr else []):
                best = max(best, d(c, path + (f,)))
            memo[f] = (frame.get(f, 0) + best[0], (f,) + best[1])
        return memo[f]
    m = d('main') if 'main' in frame else (0, ())
    if not m[1]:
        bad.append('no main in the listing')
    c = max((d(f) for f in co), default=(0, ()))
    if ptr and not turns:
        bad.append('a pointer call but no function it could reach')
    return m, c, bad


def check(lst, room):
    m, c, bad = deepest(lst)
    for name, (n, chain), size in (('main', m, room), ('coroutine', c, CO_STACK - CO_USED)):
        print(f'  {name}: {n} of {size} bytes: ' + ' > '.join(chain))
        if n + MARGIN > size:
            bad.append(f'{name} stack: {n} bytes used of {size}, less than {MARGIN} spare')
    return bad


def selftest():
    def fn(name, *ops):
        return f'00000000 <{name}>:\n' + ''.join(f'   0:\t0\t{o}\n' for o in ops)
    base = (fn('main', 'add\tsp,sp,-32', 'jal\t0 <a>', 'jal\t0 <ov_run>') + fn('a', 'add\tsp,sp,-16', 'jr\tra')
            + fn('ov_run', 'add\tsp,sp,-16', 'jalr\ta5') + fn('turn', 'add\tsp,sp,-200')
            + fn('vr_co', 'add\tsp,sp,-300', 'jalr\t8(ra) # 40 <a>'))
    m, c, bad = deepest(base)
    t = [('chain through a pointer', m[0] == 248 and not bad), ('coroutine', c[0] == 316),
         ('fits', not check(base, 400)), ('too deep', len(check(base, 300)) == 1),
         ('coroutine too deep', len(check(base.replace('-300', '-900'), 400)) == 1),
         ('recursion', any('recursion' in b for b in deepest(base.replace('jr\tra', 'jal\t0 <main>'))[2])),
         ('unknown pointer call', any('POINTER' in b for b in deepest(base.replace('jr\tra', 'jalr\ta5'))[2])),
         ('computed frame', any('computed' in b for b in deepest(base.replace('jr\tra', 'sub\tsp,sp,a5'))[2])),
         ('empty listing', bool(deepest('')[2]))]
    for n, ok in t:
        print(f'  [{n}] {"PASS" if ok else "FAIL"}')
    return all(ok for _, ok in t)


def main():
    if sys.argv[1:] == ['--selftest']:
        ok = selftest(); print('RESULT: ' + ('PASS' if ok else 'FAIL')); return not ok
    lst, mp = (open(f).read() for f in sys.argv[1:3])
    sym = {k: int(v, 16) for v, k in re.findall(r'0x([0-9a-f]+)\s+(__stack_top|__stack_limit) = ', mp)}
    bad = check(lst, sym['__stack_top'] - sym['__stack_limit'])
    for b in bad:
        print('check_fw_stack: ' + b)
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main())
