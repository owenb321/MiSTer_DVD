---
name: hil-testing
description: Drive the maintainer's real MiSTer over ssh to test the DVD core — flash a build, launch a disc, press transport keys, pull back a decoded screenshot, read the decoder's live pacing counters, soak a disc unattended, or diff the core's navigation against libdvdnav. Use whenever a question would otherwise be answered by asking the user to test something on hardware, or when a change needs confirming on the board.
---

# Hardware-in-the-loop testing

The rig is reachable over ssh and can be driven end to end from here: flash, launch a
disc, press buttons, screenshot, read the decoder's own counters. **Prefer this to asking
the user to test something.** It turns "please try this and tell me what you see" into a
measurement you make yourself.

Design notes and the full evidence trail live in **`docs/hil_harness.md`** — this skill is
the operating manual.

## Setup (once per session)

```bash
cat tools/.mister_host          # e.g. root@192.168.1.x  (gitignored, never commit it)
tools/mister.py state           # core, running Main, key daemon, recent log
```

`tools/mister.py deploy --agent` starts the key daemon and arms telemetry.
Add `--rbf releases/DVD_x.rbf` to flash a core, `--main main/.build/MiSTer_DVDcss` for a
custom Main.

**Put the rig back when you are done** — the maintainer uses it:

```bash
tools/mister.py restore         # stock Main, harness files gone, saved settings restored
```

## The tools

| Command | What it does |
|---|---|
| `mister.py launch <iso> --opt "Name=Value"` | write settings, mount, load core (via MGL) |
| `mister.py key menu down select` | press transport keys (names derived from `kbd_map.sv`) |
| `mister.py shot --decode` | screenshot + decode the HUD to structured state |
| `mister.py telem --watch 120` | the decoder's pacing counters, as rates |
| `mister.py snap [-o x.json]` | the DVD VM's whole state by name: GPRMs, SPRMs, RSM, domain, the playhead (needs a core with `dvd/vm_snap.sv` and the harness Main; `docs/nav_engine.md` §8) |
| `mister.py vmload x.json` | restore a `snap -o` file: the VM's state comes back and it jumps to the saved PGC and cell (Disc Menus on, same disc; `docs/nav_engine.md` §9) |
| `mister.py osd "A/V Offset=+50ms"` | change a setting LIVE, no relaunch |
| `mister.py options` | every OSD option and key name, derived from the RTL |
| `hud_read.py read/blocks <png>` | decode a screenshot's HUD / `O[2]` diagnostic blocks |
| `dvd_explore.py <iso> --minutes 30` | unattended soak with self-tested oracles |
| `audio_check.py <iso>` | is every audio track the disc offers actually audible? |
| `iec61937_check.py <cap.wav> --iso <iso> --stream 0x80 --expect bitstream` | is a passthrough capture the disc's own AC-3/DTS frames, bit for bit? (`--expect silent`/`pcm` too; needs a bit-transparent capture path, `docs/hdmi_bitstream.md` "Bit-exact capture") |
| `acmod_scan.py [iso...]` | what acmod does each AC-3 track really carry, vs what the RTL accepts? (no hardware) |
| `nav_diff.py <disc> --script "1 2"` | diff the core's navigation against libdvdnav |
| `nav_offline.py <disc> --auto 3` / `--library` | the same diff with **no rig**: the core's VM microcode under a model of the reader (`docs/nav_engine.md` §5) -- try it before queueing for the board; a difference is a lead to reproduce with `nav_diff` |
| `lipsync_measure.py` + `sync_disc.py` | A/V **offset** measurement (see the warning below) |

Gates, all hardware-free: `bench/dvd/run_telem.sh`.

## Traps that have cost real time

**★ Resolve the capture card BY NAME, and go through PipeWire.** ALSA card numbers and
`/dev/videoN` are USB enumeration order and they move; a stale index does not error, it
records the *wrong device* and hands back a confident silent file. And a raw `hw:N,0`
fails "Device or resource busy" when the sound server owns the card, which ffmpeg reports
as an input error rather than as "something else has it". `mister.py capture_devices()`
handles both.

**★ A fresh capture's first ~1 s is not live audio.** It reads silent, or opens with a
fragment of STALE buffered samples and then a gap. A capture started just after a track
switch therefore "hears" the previous track for a moment, which read as a quiet tail on a
silent track (2026-10-03, `docs/ac3_engine.md`). Capture a lead-in and discard it
(`audio_check.LEAD_S`), or capture across the event with timestamped presses.

**★ Show-first popups (PR #145) make a press's meaning depend on time.** A press steps
the track only while its popup is up (2.5 s from the last press, `SHOW_TICKS`). Two
presses inside one popup step twice. Step from a known popup-down state: wait out the
popup, then "show, step" 0.5 s apart.

**★ Telemetry field names come from `main/support/dvd/dvd_ctl.cpp`'s `fprintf`, never from
the RTL port names.** Word 11 is `disp_lag` in `dvd_telem.sv` and `disp_lag_ms` in the JSON
— renamed AND pre-scaled to ms. `.get('disp_lag', 0)` returns a constant zero and produces
a **dead oracle that no selftest can see**, because selftests feed synthetic dicts. This
has happened twice.

**★ `flags.video_live` does not mark events in a disc MENU.** `emu.sv` forces the STD
mux-lead hold off while `menu_active`, so a mode switch or a flush never drops it there.
To time a counter against something you did, map host time onto the rows' clock: they are
CLOCK_MONOTONIC = the MiSTer's `/proc/uptime`, so read it around each command
(`tools/hil_field_toggles.py` does exactly this).

**★ Signals get RETIRED. Check a telemetry field is alive before believing it.** PR #63
tied word 5 (`vid_err`) to a literal `16'd0`; an oracle reading it was silently dead for
months. `dvd_explore` now prints a liveness report naming any field that never changed.

**★ Screenshots are the CORE's raw raster, taken upstream of the MiSTer OSD** (ascal's
input buffer). So a shot never contains the OSD, popups or scaling — and **you cannot see
the OSD at all**, which is why options are set by writing the settings file, not by
navigating menus.

**★ A sampled capture card measures OFFSETS, not RATES.** It holds the last complete frame
rather than integrating, so its "drift" figure changes with the capture frame rate (60 fps
gave +31 ms/min, 50 fps +40 ms/min on the same playback). `lipsync_measure` suppresses
drift figures from captures for this reason. For anything rate-shaped use `mister.py
telem`, whose ratios are counters in one clock domain.

**★ The MiSTer has no `pkill`** (and no `killall`). `pkill -f … 2>/dev/null` fails
silently, which is how 18 key daemons piled up across sessions before 2026-09-19. Use
`mister.py`'s `kill_exact()` (an exact `/proc/<pid>/cmdline` match).

**★ A physical disc can hang the Main for hours.** Copy-protected discs carry
deliberately unreadable sectors; each read costs the drive's ~30 s timeout, with the Main
blocked in state D (no screenshots, no telemetry). Seen on OZ (#112) at `VTS_08_1.VOB`
RBN ~2000. Recovery: eject the tray (pending reads then fail fast), then `restore`. Check
`dmesg | grep sr1` before blaming the core.

**★ Do not hand-restore `[DVD] main=` to the Main you found.** `deploy --main` deletes every
`MiSTer_DVDcss_hil_*` that is not running at that moment -- including the rig owner's,
once your own earlier deploy is the running one. Pointing the ini back at it by name
then names a file that is gone, and the next core load starts no Main. Check `ls
/media/fat/MiSTer_DVDcss_hil_*` first; if it is gone, rebuild that Main from its commit
(its `.json` names it) and `deploy --main` it (2026-10-26).

**★ Never overwrite the running `MiSTer_DVDcss`.** It reboots the box (`execl` on a
deleted exe → `app_restart` → `reboot(1)`). `deploy --main` handles this; it installs under
a hash-derived name and repoints `[DVD] main=`.

**★ `launch` overwrites the user's saved OSD settings** (it writes `config/DVD_v<N>.CFG`).
It backs them up once; `restore` puts them back. Do not leave a session without restoring.

**★ A target-side screenshot burst resolves ~1 s, not the sleep you asked for.** The
`screenshot` path takes ~1 s per frame, so `sleep 0.4` between commands yields ~3 of 8
frames. Sequence the key press and the burst on the target (one ssh session), read a
missing frame as missing, and pair a burst with a settled shot. For a defect that is a
FLASH the instrument is the burst; for one that HOLDS the settled shot is enough.

**★ `restore` does not stop a harness Main that is already running.** Loading the DVD
core re-execs into `[DVD] main=` (which `restore` re-points), but MENU and every other
core keep the running Main until a reboot. `restore` now warns when one is still
running. On a SHARED rig, reboot it (check `mister.py state` says MENU first) so the next
user is back on stock Main.

**★ For a press timed to the picture, use `key <code> 30` taps, never `keys`.** The key
daemon's `keys` command holds each key 50 ms, then sleeps 120 ms, and anything written
to the FIFO meanwhile QUEUES behind it. Three `keys` Rights pushed a Select written at a
planned PTS ~0.3 s late, and a whole control sweep measured the harness instead of the
core (issue #176). `tools/hil_shot_sweep.py` times presses against display PTS from
fast telemetry and fires within ~10 ms of plan.

**★ A data-starved run still reads PASS.** `moves_right`/`answers_right` pass on a handful of
moves, so a run that froze 30-90 s after a jump passes with 8 moves where 40 is normal. Count
picture-dead gaps (`flags.video_live` 0 for >= 5 s) in `agent.jsonl` before trusting a short
run, and when one appears on the control too, suspect the ISO share before the core: check
`dmesg | grep -i cifs` on the rig and the host (2026-12-22: the share's USB disk was resetting).

**★ Run the OLD core through the same script as the control arm when the defect is
intermittent.** The fried-still rate was ~1 onset in 8 re-entries; a clean fix arm alone
would have proved nothing. The control is what shows the instrument can see the defect.

**★ Ask "is the PICTURE frozen or is the MACHINE frozen?"** That one question separates an
HPS-side stall from a core-side one before any code is read.

## Reading the board's navigation state

With `--opt "Debug Overlay=On"` the HUD's `CH n/N` field becomes `{reader PGCN, VTS}`, and
the `O[2]` blocks appear (block 1 = `hl_btns_armed`). That is how `nav_diff` knows where
the core landed and whether it is waiting for input.

## Diffing navigation (nav_diff)

```bash
tools/nav_diff.py interactive/SOME.iso --script "1 2" --settle 3
tools/nav_diff.py <disc> --script "1" --red 2      # prove the comparison can fail
tools/nav_diff.py <disc> --no-board                # oracle only, no hardware
```

- **libdvdnav is the oracle, not `dvd_vm_ref.py`.** The golden model was written from the
  RTL and shares its assumptions; it agreed with the hardware all through the POST-only PGC
  bug. Use `dvd_vm_ref` only as a third opinion when the two disagree.
- **A park is where the disc waits for INPUT** — `buttons=N` in libdvdnav,
  `hl_btns_armed` on the board. Not a fixed sleep, not a still picture, not a settled PGCN
  (a First Play logo holds one PGCN for many seconds).
- **libdvdnav runs at CPU speed; the board plays every cell in real time.** Boot chains
  that cost the oracle milliseconds cost the board minutes.
- **Only well-defined inputs are comparable.** Pressing a button that does not exist at
  that park is undefined, not a difference.
- **A step that never parked was not measured.** Excluded, not diffed.
- **After the first divergence, nothing downstream is an independent finding** — the next
  button is pressed at two different menus, so a difference is guaranteed and meaningless.
- **libdvdnav answers SPRM14/15/20 with its constants; the core does not** (PR #154,
  `docs/dvd_vm.md` "Player parameters"). On HDMI, ~23 library discs (HARTSWAR_169, SPECIES2,
  ...) boot a 16:9 VTS libdvdnav does not, by design. Diff them on the analog Crop profile.
- **A disc whose navigation uses `rnd` cannot be diffed** (the core's LFSR and libdvdnav's
  RNG disagree by design). Detected by running the oracle twice under different seeds.
- **Do not compare VTS.** libdvdnav's is domain-relative (-1 in VMGM), the board's is the
  reader's absolute VTS; on a board game with 70+ title sets one says 72 where the other
  says 1 and neither is wrong. PGCN is the comparable field.

## Checking audio is actually there (audio_check)

```bash
tools/audio_check.py <iso-on-the-mister> --secs 6
tools/audio_check.py <iso> --red            # prove the finding path fires
```

Cycles the core's own `AUDIO n/N` popup, captures each track and measures its
level. **The disc's other tracks are the control** — a quiet passage silences all of
them equally, so a track that is digitally silent while its siblings are audible did
not decode. That is the acmod signature, which historically reached us as user reports.

⛔ **DO NOT go hunting acmod silence without running `tools/acmod_scan.py` first.**
`dvd/ac3` has decoded **acmod 1..7 since 2026-08-31**; only acmod 0 (1+1 dual mono)
is still rejected, and prose saying otherwise (including an older line in this file
and in CLAUDE.md) cost a session real hardware time. `acmod_scan.py` reads the
accepted set out of `bsi_parse.sv` so it cannot go stale, and a 223-image sweep on
2026-09-08 found **zero** unsupported streams in the local library.

⚠ **The IFO's channel count is NOT the acmod** — it is a number the authoring tool
wrote, the `progressive_frame` class again. Screening on the IFO flagged three discs;
the bitstream cleared one outright (declares 4ch, carries plain acmod 2). And locate
the syncframe via the PES `first_access_unit_pointer`, never by searching `0x0B77` —
that pattern appears inside payload and yields a plausible WRONG acmod.

- A capture card **is** the right instrument here. The offsets-not-rates rule is about
  frame sampling; silence is an amplitude question and amplitude is measured faithfully.
- Digital silence reads **−999 dBFS**; genuinely quiet programme material measured
  **−66 dBFS**. The gate is −80.
- If *every* track is silent the result is INCONCLUSIVE, not a finding — there is no
  working control on that disc.

## Playing an interactive disc in real time (hil_play)

For timing questions on games and interactive discs (when buttons go live, whether a
shot counts, junction freezes, missing audio), use the play harness rather than single
key presses. The design is in `docs/hil_play_harness.md`.

```bash
tools/hil_play.py list                                    # disc profiles + scenarios
tools/hil_play.py run --disc mad_dog --scenario vts15 --rbf releases/<core>.rbf
cat tools/streams/hil_runs/<time>/EXPECT.txt              # PASS / FAIL / NODATA per check
```

- It plays on the board (agent, FIFO-driven autoplayer), records the HDMI capture with
  wall-clock stamps, aligns every captured frame to the disc's own pictures, and judges
  the scenario's expectations.
- Runs land in `tools/streams/hil_runs/` (gitignored, on disk). ⚠ Never in `/tmp`: a
  capture is ~3 MB/s.
- ⚠ The capture card is on ONE rig only (see `tools/.mister_rigs.json`, gitignored).
  Without it a run still produces the FIFO and telemetry verdicts, and capture checks
  read NODATA.
- The autoplayer and FIFO checks need a core built with the nav event FIFO
  (`dvd/nav_trace.sv`) and a Main with its drain. On older cores those checks read
  NODATA, and the capture still judges what reached the screen.
- A new disc: `tools/hil_disc.py draft <iso>`, then its `explore` scenario, then
  `tools/hil_disc.py explored <run>`.

### Regression gate for a build (hil_suite)

Before saying a nav/VM/cell-command/HLI/still change is safe on interactive discs, run the
suite: one command, one PASS/FAIL table, build against a control.

```bash
tools/hil_suite.py plan                       # what runs, ~23 min per build (quick tier)
tools/hil_suite.py run --rbf releases/<new>.rbf --control releases/<old>.rbf
# -> tools/streams/hil_suite/<time>/suite.md: REGRESSION / fixed marked per check
```

- Membership is a `"suite"` entry on a profile scenario (tier, timeout, capture_s,
  align). `--tier full` adds the long ones (Mad Dog's blip, Castle's angle joins).
- Both builds need the nav event FIFO. `main` has carried it since PR #179, so any build
  of `main` from then on is a valid control; an older release reads NODATA, not PASS.
- ★ **The suite flashes cores, never a Main.** It runs on whatever `[DVD] main=` points at,
  and after a `restore` that is the installed Main. A Main without the nav FIFO drain makes
  every FIFO check NODATA and the capture checks FAIL, identically on both arms, so it reads
  as "the disc broke" rather than as setup (2026-10-28, a whole 85-minute suite void).
  `mister.py deploy --agent --main main/.build/MiSTer_DVDcss` first, and check
  `/tmp/dvd_report.log` doesn't say "core has no nav event FIFO".
- The rig is left on the build under test (`--leave control|none` otherwise). Say so to
  anyone else using the rig.

## Before believing a finding

1. Does it **reproduce**?
2. Would it change if you changed something **unrelated to the core** (capture rate, settle
   time, disc)? If so it is the harness.
3. Is the instrument **validated for the thing being claimed**? An offset validation says
   nothing about rates.
4. Is the control arm **capable of failing**? Prove it with a deliberate mutation.

Every one of those caught a wrong conclusion of mine that was already written down as fact.
