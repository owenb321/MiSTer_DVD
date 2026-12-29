#!/usr/bin/env python3
"""
mister_keyd.py -- key-injection daemon, runs ON the MiSTer.

Creates ONE uinput keyboard and feeds keystrokes to the core from a FIFO.
tools/mister.py deploys and drives it; see docs/hil_harness.md.

Why this works with no change to MiSTer's Main:

  * Main watches /dev/input with inotify and enumerates new devices
    (input.cpp:5164), skipping only its OWN, which is named exactly
    "MiSTer virtual input" (input.cpp:41, :5207).
  * Device classification is purely by event code -- any EV_KEY below 256 is
    treated as a keystroke (input.cpp:3601) and handed to user_io_kbd()
    (input.cpp:3894). No name, VID/PID or mapping file is required.
  * user_io_kbd() translates to a PS/2 set-2 scancode and sends it to the core,
    where dvd/kbd_map.sv turns it into a joystick bit. HDMI-CEC already uses
    this same non-HID route (hdmi_cec.cpp:331), so it is a supported path.

Two things this daemon exists to get right:

  * ONE device for its whole lifetime. Destroying a uinput device fires
    inotify IN_DELETE, which makes Main close and re-enumerate EVERY input
    device (input.cpp:5626). Creating one per keypress would do that per press.
  * A settle delay after UI_DEV_CREATE, before the first key, so Main's
    enumeration has actually picked the device up.

Keys are sent as make+break: dvd/kbd_map.sv pulses on the PRESS edge, and Main drops
auto-repeat (user_io.cpp:4059). Fast Fwd / Rewind also act on a HOLD (docs/trick_play.md
"Keyboard and remote: tap or hold"): use `key <code> <ms>`, or `down` / `up` to press
another key while one is held.

Protocol (one command per line, echoing 'ok'/'err' so the caller can tell):
    key <linux_keycode> [hold_ms]
    down <linux_keycode> / up <linux_keycode>
    keys <code> <code> ...
    ping
    quit
"""

import fcntl
import os
import struct
import sys
import time

UI_DEV_CREATE = 0x5501
UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
EV_SYN, EV_KEY, SYN_REPORT = 0, 1, 0

FIFO = os.environ.get('MISTER_KEYD_FIFO', '/tmp/mister_hil')
LOG = os.environ.get('MISTER_KEYD_LOG', '/tmp/mister_keyd.log')
SETTLE = float(os.environ.get('MISTER_KEYD_SETTLE', '1.0'))
DEV_NAME = b'MiSTer HIL keyboard'      # must NOT be "MiSTer virtual input"

# ⚠⚠ DECLARE EVERY ORDINARY KEYCODE, NOT A CURATED LIST.
#
# A uinput device can only emit keys it declared with UI_SET_KEYBIT -- the
# kernel drops anything else SILENTLY, with no error at either end. This list
# used to be a hand-maintained set of "every Linux keycode dvd/kbd_map.sv can
# act on", which made it the one transcribed table in a harness whose whole
# design is derived-from-the-RTL (`key_names()` reads kbd_map.sv itself). The
# two drifted the first time the RTL gained keys: the five DVD-remote buttons
# (B14..B18 = Q/Z/F5/L/DOT = 16/44/63/38/52) were injected, accepted by
# `mister.py key` because their NAMES derived fine, and then discarded by the
# kernel -- which on the board is indistinguishable from "the core ignores
# those buttons". It cost a HW round chasing a core defect that did not exist.
#
# Declaring a key is not emitting it, so a generous range costs nothing and
# cannot go stale. 1..248 covers the whole ordinary keyboard page; only EV_KEY
# is set, so Main still classifies this as a plain keyboard.
#
# ★★ AND THE CONSUMER/MEDIA PAGE ABOVE 351, ADDED 2026-09-24 FOR THE IR REMAP.
# A media remote's keys live there -- KEY_OK 352, KEY_TITLE 369, KEY_SUBTITLE
# 370, KEY_NUMERIC_0..9 512..521, KEY_ROOT_MENU 618 -- and 39 of the 58 source
# codes main/support/dvd/dvd_ir.cpp remaps are in this range. Those 39 ARE the
# case the feature exists for (input.cpp:3602 routes `ev->code >= 256` to the
# JOYSTICK handler), so without them the harness could only ever test the easy
# fifth of the table.
#
# ⛔⛔ THE GAP 249..351 IS DELIBERATE AND MUST NOT BE CLOSED. That block is
# BTN_*, not KEY_* -- BTN_MOUSE is 0x110 (272) and BTN_JOYSTICK is 0x120 (288).
# A uinput device that declares those is a MOUSE or a GAMEPAD as far as Main's
# device classification is concerned, and it would route this daemon's presses
# down the joystick path instead of the keyboard one, breaking every existing
# arm of the harness. KEY_OK (0x160 = 352) is the first KEY_ code above the BTN_
# block, which is why the second range starts exactly there.
KEYCODES = list(range(1, 249)) + list(range(0x160, 0x300))


def log(msg):
    with open(LOG, 'a') as f:
        f.write(f'{time.strftime("%H:%M:%S")} {msg}\n')


def main():
    fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    for code in KEYCODES:
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)

    # struct uinput_user_dev: char name[80]; struct input_id{4 x u16};
    # int ff_effects_max; int absmax/absmin/absfuzz/absflat[64]  -> 1116 bytes.
    # No EV_LED bits are set, so has_led() is false (input.cpp:5204) and Main
    # never writes LED state back at us.
    dev = (DEV_NAME.ljust(80, b'\0')
           + struct.pack('<HHHH', 0x03, 0xDEAD, 0xBEEF, 1)
           + struct.pack('<i', 0) + b'\0' * (4 * 64 * 4))
    assert len(dev) == 1116, len(dev)
    os.write(fd, dev)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    log(f'device created ({len(KEYCODES)} keys), settling {SETTLE}s')
    time.sleep(SETTLE)

    def emit(t, c, v):
        os.write(fd, struct.pack('<llHHi', 0, 0, t, c, v))

    def press(code, hold_ms):
        emit(EV_KEY, code, 1)
        emit(EV_SYN, SYN_REPORT, 0)
        time.sleep(hold_ms / 1000.0)
        emit(EV_KEY, code, 0)
        emit(EV_SYN, SYN_REPORT, 0)

    if os.path.exists(FIFO):
        os.unlink(FIFO)
    os.mkfifo(FIFO, 0o666)
    log(f'listening on {FIFO}')

    while True:
        # Reopen per batch: a FIFO read returns EOF when the last writer closes,
        # which is exactly how one `echo >` is framed.
        with open(FIFO) as f:
            for line in f:
                parts = line.split()
                if not parts:
                    continue
                cmd, args = parts[0], parts[1:]
                try:
                    if cmd == 'key':
                        press(int(args[0]), float(args[1]) if len(args) > 1 else 50)
                        log(f'key {args[0]}')
                    elif cmd == 'keys':
                        for a in args:
                            press(int(a), 50)
                            time.sleep(0.12)
                        log(f'keys {" ".join(args)}')
                    elif cmd in ('down', 'up'):          # a chord: hold one, press another
                        emit(EV_KEY, int(args[0]), 1 if cmd == 'down' else 0)
                        emit(EV_SYN, SYN_REPORT, 0)
                        log(f'{cmd} {args[0]}')
                    elif cmd == 'ping':
                        log('ping')
                    elif cmd == 'quit':
                        log('quit')
                        return 0
                    else:
                        log(f'unknown command {cmd!r}')
                except Exception as exc:                      # keep serving
                    log(f'ERROR on {line.strip()!r}: {exc}')


if __name__ == '__main__':
    sys.exit(main())
