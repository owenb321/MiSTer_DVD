#!/usr/bin/env python3
"""Gate for the D-pad TIME seek (Phase 8b reopened, issue #127): check that emu.sv
hands the reader the right time, on the right pulse, and keeps it on the HUD.

WHY THIS EXISTS
---------------
bench/dvd/iso_reader_tmap_tb.sv proves the reader's time-map lookup, but it is
HANDED seek_tm_req / seek_tm_secs, and emu.sv has no bench. Each of these compiles,
passes every module bench, and quietly breaks the feature:
  * .seek_tm_req on seek_rbn_pulse (the ARBITRATED pulse): mode_realign's own
    re-align seeks share it, and would be taken as time seeks to a stale time;
  * .seek_tm_secs not seek_time's D-pad answer: the reader seeks to one time while
    the HUD previews another -- the defect this feature exists to remove;
  * dpad_tm_v set outside a DVD title (a linear file, a menu): a time map that is
    not the playing title's, or none;
  * dpad_tm_v's window closed by a cycle count instead of the firmware's jump ack:
    the scrub is firmware, which takes the jump a pass after the fire, so a window
    sized for the RTL's two clocks had always closed by the seek and every gesture
    took its sector fallback (it did, on the firmware branch, until the dpad port);
  * seek_time's bar left ungated / the HUD mux not holding the answer: after the
    fire the preview becomes an interpolation of the fallback sector again;
  * a save-state restore's landing seek (dvd/vm_snap.sv rst_seek_pulse,
    docs/nav_engine.md §10) not ORed in on ITS OWN pulse, its time not the one sent
    with it, not through mode_realign's arbitration, or popping the HUD as if the
    user had pressed a key.

Reads the connections out of dvd/emu.sv with the comment-stripping parser of
tools/check_hl_btnn_wiring.py (a grep would match the comments quoting them).

    python3 tools/check_tmap_seek_wiring.py [emu.sv]
    python3 tools/check_tmap_seek_wiring.py --red   # must FAIL main's emu.sv and
                                                    # each re-regression
"""
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..')
sys.path.insert(0, HERE)
from check_hl_btnn_wiring import strip_comments, instantiation_body  # noqa: E402
from check_fw_io_wiring import scrub_wire                            # noqa: E402

PLAYER_C = os.path.join(ROOT, 'dvd', 'fw', 'player.c')


def port_expr(body, port):
    m = re.search(r'\.' + re.escape(port) + r'\s*\(', body or '')
    if not m:
        return None
    i, depth = m.end() - 1, 0
    for j in range(i, len(body)):
        if body[j] == '(':
            depth += 1
        elif body[j] == ')':
            depth -= 1
            if depth == 0:
                return ' '.join(body[i + 1:j].split())
    return None


def toks(e):
    return set(re.findall(r'[A-Za-z_]\w*', e or ''))


def check(path, player=PLAYER_C):
    src = strip_comments(open(path).read())
    bad = []
    rd = instantiation_body(src, 'dvd_iso_reader')
    req = port_expr(rd, 'seek_tm_req')
    if req is None:
        return ['dvd_iso_reader has no .seek_tm_req: no seek is ever a time seek']
    want_req = '(scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse'
    if req != want_req:
        bad.append("dvd_iso_reader .seek_tm_req is '%s' -- must be %s (seek_rbn_pulse also "
                   "carries mode_realign's sector seeks)" % (req, want_req))
    want_secs = 'rst_seek_pulse ? rst_seek_secs : dpad_tm_v ? dpad_tm_s : scrub_tgt_secs'
    if port_expr(rd, 'seek_tm_secs') != want_secs:
        bad.append("dvd_iso_reader .seek_tm_secs is '%s', must be %s"
                   % (port_expr(rd, 'seek_tm_secs'), want_secs))
    # the restore's landing seek rides the scrub's arbitration (mode_realign), on its own
    # pulse with its own sector, and is not a user event for the HUD
    mr = instantiation_body(src, 'mode_realign')
    if port_expr(mr, 'scrub_pulse') != 'seek_any_pulse' or port_expr(mr, 'scrub_rbn') != 'seek_any_rbn':
        bad.append('mode_realign .scrub_pulse/.scrub_rbn must be seek_any_pulse/seek_any_rbn')
    m1 = re.search(r'wire\s+seek_any_pulse\s*=\s*([^;]*);', src)
    m2 = re.search(r'wire\s+\[31:0\]\s+seek_any_rbn\s*=\s*([^;]*);', src)
    # trick play's entry/exit seeks (dvd/trick_ctrl.sv) are a third producer: SECTOR
    # seeks to NAV packs, so not ORed into seek_tm_req (tools/check_trick_wiring.py)
    if not m1 or ' '.join(m1.group(1).split()) != 'scrub_seek_pulse | rst_seek_pulse | trick_seek_pulse':
        bad.append('seek_any_pulse must be scrub_seek_pulse | rst_seek_pulse | trick_seek_pulse')
    if not m2 or ' '.join(m2.group(1).split()) != \
            'rst_seek_pulse ? rst_seek_rbn : trick_seek_pulse ? trick_seek_rbn : scrub_seek_rbn':
        bad.append('seek_any_rbn must be rst_seek_pulse ? rst_seek_rbn : '
                   'trick_seek_pulse ? trick_seek_rbn : scrub_seek_rbn')
    m3 = re.search(r'wire\s+hud_user_evt\s*=\s*([^;]*);', src)
    if not m3 or 'rst_seek_pulse' in m3.group(1) or 'seek_any_pulse' in m3.group(1):
        bad.append('hud_user_evt must not include the restore\'s seek (not a user press)')
    vs = instantiation_body(src, 'vm_snap')
    for port, want in (('rst_seek_pulse', 'rst_seek_pulse'), ('rst_seek_secs', 'rst_seek_secs'),
                       ('rst_seek_rbn', 'rst_seek_rbn')):
        if port_expr(vs, port) != want:
            bad.append('vm_snap .%s must drive %s' % (port, want))
    # hold-to-seek is firmware (dvd/fw/scrub.h): its inputs are emu's scrub_* wires
    if scrub_wire(src, 'tm_title') != 'cell_ready':
        bad.append("scrub_tm_title is '%s', must be cell_ready (DVD titles only)" % scrub_wire(src, 'tm_title'))
    pc = re.sub(r'/\*.*?\*/', '', open(player).read(), flags=re.S)
    # the scrub's DVD live base is the playhead (IN_LIVE_BCD = whole_eltm_w, check_fw_io_wiring),
    # decoded in the firmware -- seek_time's live_secs_o, which it replaced
    if not re.search(r'in->live_secs\s*=\s*live_dec\(\s*FW_IN\(\s*IN_LIVE_BCD\s*\)\s*\)', pc) or \
            not re.search(r'live_secs\s*=\s*sk_bcd_secs\(\s*raw\s*\)', pc):
        bad.append("player.c's scrub live base is not the decoded DVD playhead (live_dec(FW_IN(IN_LIVE_BCD)))")
    # ...and the third clock slot shows its time target while valid, chosen inside the
    # firmware (the BCD converter is firmware too, and so is lin_rate, whose preview the
    # slot shows otherwise: bench/dvd/fw_linrate_tb.sv)
    if not re.search(r'put_bcd\(\s*2\s*,\s*tok\s*\?\s*ts\s*:', pc):
        bad.append("player.c no longer converts the scrub's time target in slot 2 (put_bcd(2, tok ? ts : ...))")

    # (the reset also assigns it: look for the latch among every assignment)
    if 'seek_prev_secs_w' not in [x.strip() for x in re.findall(r'dpad_tm_s\s*<=\s*([^;]*);', src)]:
        bad.append("dpad_tm_s is not latched from seek_time's answer (seek_prev_secs_w)")
    m = re.search(r'dpad_tm_v\s*<=\s*(cell_ready[^;]*);', src)
    if not m or not {'cell_ready', 'menu_active', 'seek_prev_ok_w'} <= toks(m.group(1)) \
            or '!menu_active' not in m.group(1).replace(' ', ''):
        bad.append('dpad_tm_v must require cell_ready && !menu_active && seek_prev_ok_w')
    # the window closes on the firmware's answer to the jump (PULSE_JUMP_ACK goes out in
    # the same store as the seek it causes: bench/dvd/fw_scrub_tb.sv [ack]), never on a count
    if not re.search(r"if\s*\(\s*fw_jump_ack\s*\|\|\s*scrub_seek_pulse\s*\)\s*dpad_tm_v\s*<=\s*1'b0\s*;", src):
        bad.append("dpad_tm_v must be cleared on (fw_jump_ack || scrub_seek_pulse): the firmware "
                   "answers a jump a pass after the fire")
    if re.search(r'\bdpad_tm_age\b', src):
        bad.append('dpad_tm_age is back: a cycle-count window expires before the firmware seeks')
    if not re.search(r'wire\s+fw_jump_ack\s*=\s*fw_pulse\[2\]\s*;', src):
        bad.append('fw_jump_ack is not PULSE_JUMP_ACK (fw_pulse[2])')

    # The preview is firmware (dvd/fw/seek.h; seek_time's bar arm, tied off for this issue,
    # was not ported). dpad_tm_s/v above latch it at dpad_jump_fire, so every write of
    # OUT_SEEK_PREV must come AFTER the strobe's post-fire HUD write: written before it, a
    # fired gesture's own pass would replace the answer the latch is about to take
    # (docs/firmware_model.md 4b, the [seam] lesson; bench/dvd/fw_dpad_tb.sv [seam]).
    # OUT_SEEK_PREV is written only inside seek_pass(), and main calls seek_pass() only
    # after the post-strobe HUD write.
    anchor = re.search(r'if\s*\(\s*hud\s*!=\s*dp_hud\s*\)\s*\{\s*FW_OUT\(\s*OUT_DPAD\s*\)', pc)
    fn = re.search(r'\bvoid\s+seek_pass\s*\([^)]*\)\s*\{', pc)
    body = (fn.end(), pc.find('\n}', fn.end())) if fn else (0, 0)
    writes = [m.start() for m in re.finditer(r'FW_OUT\(\s*OUT_SEEK_PREV\s*\)\s*=', pc)]
    calls = [m.start() for m in re.finditer(r'\bseek_pass\s*\(', pc) if not fn or m.start() != fn.start() + pc[fn.start():].find('seek_pass')]
    if not anchor or not fn or not writes or not calls or \
            any(not body[0] <= w < body[1] for w in writes) or min(calls) < anchor.start():
        bad.append('player.c writes OUT_SEEK_PREV before the D-pad strobe (or not at all): the '
                   'time-seek latch would take the next answer, not the fired one')

    m = re.search(r'wire\s+\[31:0\]\s+hud_prev_time\s*=\s*([^;]*);', src)
    if not m or not re.match(r'\(\s*dpad_hold\s*\|\|\s*dpad_pend\s*\)\s*\?\s*seek_prev_time_w', m.group(1).strip()):
        bad.append('hud_prev_time does not hold seek_time\'s answer while dpad_hold')
    if not re.search(r':\s*scrub_tgt_ok\s*\?\s*lin_prev_bcd_w', m.group(1) if m else ''):
        bad.append("hud_prev_time does not show the scrub's time target (slot 2) while scrub_tgt_ok")
    m = re.search(r'wire\s+hud_prev_ok\s*=\s*([^;]*);', src)
    if not m or not m.group(1).strip().startswith('(dpad_hold || scrub_tgt_ok)'):
        bad.append('hud_prev_ok does not keep the preview up while dpad_hold / scrub_tgt_ok')
    return bad


def red():
    emu = open(os.path.join(ROOT, 'dvd', 'emu.sv')).read()
    if check(os.path.join(ROOT, 'dvd', 'emu.sv')):
        print('  GREEN FAILS on the working tree -- fix that first')
        return 1
    rc = 0
    cases = []
    try:
        cases.append(('R0 main\'s emu.sv out of git',
                      subprocess.run(['git', '-C', ROOT, 'show', 'main:dvd/emu.sv'],
                                     capture_output=True, text=True, check=True).stdout))
    except subprocess.CalledProcessError:
        pass
    muts = [
        ('R1 qualifier on the arbitrated pulse',
         '.seek_tm_req    ((scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse),',
         '.seek_tm_req    ((seek_rbn_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse),'),
        ('R9 a restore is not a time seek',
         '.seek_tm_req    ((scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse),',
         '.seek_tm_req    (scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)),'),
        ('R10 the restore seeks to the D-pad\'s time',
         '.seek_tm_secs   (rst_seek_pulse ? rst_seek_secs : dpad_tm_v ? dpad_tm_s : scrub_tgt_secs),',
         '.seek_tm_secs   (dpad_tm_v ? dpad_tm_s : scrub_tgt_secs),'),
        ('R11 the restore bypasses mode_realign', '.scrub_pulse     (seek_any_pulse),',
         '.scrub_pulse     (scrub_seek_pulse),'),
        ('R12 the restore pops the HUD',
         '                  | scrub_seek_pulse\n                  | trick_seek_pulse\n                  | dpad_pend_evt;',
         '                  | seek_any_pulse\n                  | dpad_pend_evt;'),
        ('R13 the window expires by count again',
         "if (fw_jump_ack || scrub_seek_pulse) dpad_tm_v <= 1'b0;",
         "if (dpad_tm_age == 2'd1 || scrub_seek_pulse) dpad_tm_v <= 1'b0;"),
        ('R14 the window never closes on a refused jump',
         "if (fw_jump_ack || scrub_seek_pulse) dpad_tm_v <= 1'b0;",
         "if (scrub_seek_pulse) dpad_tm_v <= 1'b0;"),
        ('R2 the time is not seek_time\'s', 'dpad_tm_s     <= seek_prev_secs_w;', 'dpad_tm_s     <= 17\'d0;'),
        ('R3 time seeks outside a DVD title', 'dpad_tm_v     <= cell_ready && !menu_active && seek_prev_ok_w;',
         'dpad_tm_v     <= seek_prev_ok_w;'),
        ('R7 a held scrub seeks by time in a linear file', 'wire        scrub_tm_title    = cell_ready;',
         "wire        scrub_tm_title    = 1'b1;"),
        ('R5 HUD does not hold the answer', 'wire [31:0] hud_prev_time = (dpad_hold || dpad_pend) ? seek_prev_time_w',
         'wire [31:0] hud_prev_time = (dpad_pend) ? seek_prev_time_w'),
    ]
    for label, a, b in muts:
        if emu.count(a) != 1:
            print('  BROKEN %s: anchor found %d times' % (label, emu.count(a)))
            rc = 1
            continue
        cases.append((label, emu.replace(a, b)))
    cases.append(('R6 connection only in a comment',
                  emu.replace('.seek_tm_req    ((scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse),',
                              ".seek_tm_req    (1'b0), // was ((scrub_seek_pulse & (dpad_tm_v | scrub_tm_req)) | rst_seek_pulse)")))
    pc = open(PLAYER_C).read()
    a = 'put_bcd(2, tok ? ts : lin.prev_secs);'
    if pc.count(a) != 1:
        print('  BROKEN R8: anchor found %d times in player.c' % pc.count(a))
        rc = 1
    a4 = '        dpad_pass(ev, now,'
    a15 = 'in->live_secs  = live_dec(FW_IN(IN_LIVE_BCD));'
    for lb, x in (('R4', a4), ('R15', a15)):
        if pc.count(x) != 1:
            print('  BROKEN %s: anchor found %d times in player.c' % (lb, pc.count(x)))
            rc = 1
    pm = [('R8 the scrub time never reaches the HUD', pc.replace(a, 'put_bcd(2, lin.prev_secs);')),
          ('R4 the preview written before the strobe',
           pc.replace(a4, '        seek_pass(FW_IN(IN_CHAP), 0);\n' + a4)),
          ('R16 the preview written outside seek_pass, before the strobe',
           pc.replace(a4, '        FW_OUT(OUT_SEEK_PREV) = sk_out;\n' + a4)),
          ('R15 the scrub base is the title length', pc.replace(a15, 'in->live_secs  = FW_IN(IN_T_SECS);'))]
    for label, text, ptext in [(lb, t, None) for lb, t in cases] + [(lb, emu, t) for lb, t in pm]:
        with tempfile.NamedTemporaryFile('w', suffix='.sv', delete=False) as f:
            f.write(text)
            tmp = f.name
        ptmp = PLAYER_C
        if ptext is not None:
            with tempfile.NamedTemporaryFile('w', suffix='.c', delete=False) as f:
                f.write(ptext)
                ptmp = f.name
        bad = check(tmp, ptmp)
        os.unlink(tmp)
        if ptext is not None:
            os.unlink(ptmp)
        print(('  ok     %s -> %s' % (label, bad[0])) if bad else ('  MISSED %s' % label))
        rc |= 0 if bad else 1
    return rc


def main():
    if sys.argv[1:2] == ['--red']:
        return red()
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, 'dvd', 'emu.sv')
    bad = check(path)
    if bad:
        print('\n'.join('FAIL: ' + b for b in bad))
        return 1
    print('OK: D-pad and restore time seeks reach the reader on their own pulses, and the HUD holds the D-pad\'s time')
    return 0


if __name__ == '__main__':
    sys.exit(main())
