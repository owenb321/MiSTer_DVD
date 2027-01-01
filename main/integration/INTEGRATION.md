# Integrating `MiSTer_DVDcss` into stock Main_MiSTer

The custom Main is **stock Main_MiSTer + this overlay**. `build_main.sh` applies all
of this automatically; this file is the human-readable source of truth for exactly
what changes, so a stock-version bump that breaks an anchor can be fixed by hand.

Base pinned in `build_main.sh`: `MAIN_MISTER_REF` (a MiSTer-devel/Main_MiSTer commit).

**Current pin: `fed03e5` (2026-11-14, issue #198)**, moved from `7317947` (2026-07-13) to pick
up the stock `MiSTer.ini` options added since (`fb_terminal=2`, `osd_rotate=3`,
`dpad_threshold`, `screenshot_info`, `sanity_check`). Of the 60-odd steps only step 32 needed
a new anchor. ⚠ **The next bump is not an anchor fix.** Two days after this pin upstream
started moving core identification into `support/core/core_ids.cpp` (`50f0bd3`) and SD/poll
dispatch into per-core handlers (`af60c2e`); at its tip step 2 (`SD_TYPE_A2`) and step 3
(`is_3do()`) have no anchor at all. Steps 2-6 have to be redesigned as a `support/dvd`
registration in that model. Line numbers quoted below are from `7317947`.

## Files copied in (no edits needed — the Makefile auto-globs `support/*/*.cpp`)

- `support/dvd/dvd_css.cpp` / `dvd_css.h`   — CSS-decrypted sector reads (dlopen libdvdcss)
- `support/dvd/dvd_detect.cpp` / `dvd_detect.h` — READ(10) DVD-Video probe
- `support/dvd/dvd_vcd.cpp` / `dvd_vcd.h`   — raw (no-decrypt) VCD/SVCD sector reads
- `support/dvd/dvd_vcd_detect.cpp` / `dvd_vcd_detect.h` — ISO9660 VCD/SVCD probe
- `support/dvd/dvd_phys.cpp` / `dvd_phys.h` — standalone auto-mount trigger
- `support/dvd/dvd_remote.cpp` / `dvd_remote.h` — DVD-remote Eject + Volume buttons
- `support/dvd/dvd_vmsnap.cpp` / `dvd_vmsnap.h` — the VM snapshot/restore transport
  (EXT_BUS `0x7D`), shared by `dvd_ctl` (HIL) and `dvd_sstate`
- `support/dvd/dvd_sstate.cpp` / `dvd_sstate.h` — OSD save states: disc identity, slot
  files, the Save/Load Slot requests. Steps **57-59** below.
- `support/dvd/dvd_udf.cpp` / `dvd_udf.h`   — minimal read-only UDF reader (Type-1 only)
- `support/dvd/dvd_vr.cpp` / `dvd_vr.h`     — DVD-VR recorder discs as a flat stream (steps 66-71)
- `Scripts/install_dvdcss.sh`               — user-run libdvdcss installer

## Makefile — one edit

Add `-ldl` (dlopen) to `LFLAGS`:

```
-LFLAGS	= -lc -lstdc++ -lm -lrt $(IMLIB2_LIB) -Llib/bluetooth -lbluetooth -lpthread
+LFLAGS	= -lc -lstdc++ -lm -lrt -ldl $(IMLIB2_LIB) -Llib/bluetooth -lbluetooth -lpthread
```

## user_io.cpp — six edits

Note: unlike the MiSTer Physical Disc fork, we do **not** include
`support/physical_disc/physical_disc.h`; the mount is triggered by our own
`dvd_phys_tick()` using `DVD_PHYS_SENTINEL`, so the custom Main is self-contained
on stock MiSTer.

**1. Includes** — after `#include "ide_cdrom.h"`:

```cpp
#include "support/dvd/dvd_css.h"
#include "support/dvd/dvd_phys.h"
```

**2. Slot type** — after `#define SD_TYPE_A2 2`:

```cpp
#define  SD_TYPE_DVDCSS 4   // physical DVD-Video, sectors served CSS-decrypted via libdvdcss
                            // (3 == SD_TYPE_IIGS in support/a2/iigs_disk.h — must differ)
```

**3. `is_dvd()`** — after the `is_3do()` function (anchor: `return (is_3do_type == 1);` `}`):

```cpp
static int is_dvd_type = 0;
char is_dvd()
{
	if (!is_dvd_type) is_dvd_type = strcasecmp(orig_name, "DVD") ? 2 : 1;
	return (is_dvd_type == 1);
}
```

Also declare `char is_dvd();` in `user_io.h` (near the other `is_*()` declarations).

**4. Reset in `user_io_read_core_name()`** — after `is_uneon_type = 0;`:

```cpp
	is_dvd_type = 0;
```

**5. Mount path in `user_io_file_mount()`** — after `sd_image_cangrow[index] = (pre != 0);`:

```cpp
	if (sd_type[index] == SD_TYPE_DVDCSS) dvd_css_close();
```

and replace the opening `if (x2trd_ext_supp(name))` of the mount dispatch with the
physical-disc branch, the encrypted-ISO branch, and an `else if` back to `x2trd`:

```cpp
			if (!strcmp(name, DVD_PHYS_SENTINEL) && is_dvd())
			{
				// Physical DVD-Video: no file to open. libdvdcss (user-supplied)
				// serves CSS-decrypted 2048-byte sectors; drive-backed, read-only.
				// Without libdvdcss it falls back to raw reads (unencrypted discs
				// still play); an encrypted disc gets the "install libdvdcss" popup.
				if (dvd_css_open())
				{
					sd_type[index] = SD_TYPE_DVDCSS;
					sd_image[index].size = dvd_css_size();
					writable = 0;
					ret = 1;
				}
			}
			else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".iso")
			         && dvd_css_open_image(name))
			{
				// ISO image (no drive needed): decrypted if it is scrambled, and
				// behind the read-ahead either way. dvd_css_open_image() returns 0
				// only when it cannot open the file: the direct-file path below.
				sd_type[index] = SD_TYPE_DVDCSS;
				sd_image[index].size = dvd_css_size();
				writable = 0;
				ret = 1;
			}
			else if (x2trd_ext_supp(name))
```

**6. Poll hooks + block-read servicing** — in `user_io_poll()`, after
`add_frame_callback(screenshot_cb);`:

```cpp
	dvd_css_tick();    // deferred "install libdvdcss" popup once launch settles
	dvd_phys_tick();   // auto-mount / unmount the optical drive
```

and in the two sd block-read branches, before the `else if (sd_image[disk].size)` /
`else if (FileSeek(...))` fallbacks, add the CSS read source:

```cpp
					else if (sd_type[disk] == SD_TYPE_DVDCSS)
					{
						diskled_on();
						if (dvd_css_read(buffer[disk], lba, buf_n) > 0)
						{
							done = 1;                  // (first branch only)
							buffer_lba[disk] = lba;
						}
					}
```

(The second read site sets `buffer_lba[disk] = lba` on success and zero-fills +
`buffer_lba[disk] = -1` on failure — see `dvd_phys`/fork history for the exact
form; `build_main.sh` inserts both.)

## HDMI IEC 61937 bitstream (steps 12-21)

Lets `Audio Out = Passthru` reach an AV receiver over **HDMI** as well as optical
S/PDIF. The core serializes IEC 60958 subframes into the ADV7513's I2S input, but
only the HPS can put that chip into IEC958-direct mode over I2C — so the core
refuses to emit a bitstream until Main sets the `cfg[14]` ack. **Stock Main never
sets it**, which is what makes a stock-Main user safe: without the mode change the
sink expects PCM, and a bitstream would arrive as full-scale noise.

> ⚠ These are the overlay's **first edits to `video.cpp`, `video.h` and `cfg.*`**.
> Everything before step 12 touches only `user_io.*` and the `Makefile`. On a
> `MAIN_MISTER_REF` bump, re-verify these specifically.

| Step | File | What |
|---|---|---|
| 12 | `user_io.cpp` | include `support/dvd/dvd_hdmi_audio.h` |
| 13 | `user_io.cpp` | `dvd_hdmi_audio_tick()` on the step-7 poll site |
| 14 | `user_io.cpp` | `CONF_DVD_HDMI_BS` into the `cfg[]` word sent to the core |
| 15 | `user_io.cpp` | `dvd_hdmi_audio_declare()` off the `OX` arm in `parse_config()` |
| 16 | `user_io.h` | `#define CONF_DVD_HDMI_BS 0b0100000000000000` (bit 14) |
| 61 | `user_io.cpp` | `CONF_DVD_HDMI_NODTS` into the `cfg[]` word, after step 14's line (issue #201) |
| 62 | `user_io.h` | `#define CONF_DVD_HDMI_NODTS 0b1000000000000000` (bit 15, the last free one) |
| 17 | `video.h` | export `hdmi_config_set_audio()` + `video_hdmi_config_generation()` |
| 18 | `video.cpp` | `static int hdmi_cfg_generation` beside the other file statics |
| 19 | `video.cpp` | bump that counter in `hdmi_config_init()` |
| 20 | `video.cpp` | `hdmi_config_set_audio()` — the audio-only register writer |
| 21 | `cfg.h` / `cfg.cpp` | `dvd_hdmi_bitstream` ini key (0=auto, 1=off, 2=force) |
| 35 | `fpga_io.cpp` | include `support/dvd/dvd_hdmi_audio.h` |
| 36 | `fpga_io.cpp` | `dvd_hdmi_audio_teardown()` in `app_restart()` — every core load ends here |
| 37 | `fpga_io.cpp` | `dvd_hdmi_audio_teardown()` in `reboot()` — a warm reboot resets the HPS, not the ADV7513 |
| 38 | `video.cpp` | clear `0x12` (the non-PCM flag) in `hdmi_config_init()` — self-heal after an unclean exit |
| 39 | `user_io.cpp` | include `support/dvd/dvd_remote.h` |
| 40 | `user_io.cpp` | `dvd_remote_tick()` — last of the DVD ticks (it may unmount) |
| 41 | `hdmi_cec.cpp` | DVD-remote CEC mapping: Stop→`KEY_Q`, Exit→`KEY_B`, Eject/Display/Contents claimed |

Four things here are easy to get subtly wrong:

- **Step 19's anchor is the `for (uint i = 0; ...)` write-loop header, not
  `hdmi_config_set_csc();`.** That second string appears again later in
  `video.cpp`, and `insert_after` takes the FIRST match — it would apply today and
  silently land in the wrong function after any stock reorder.
- **Step 20 is a small audio-only writer on purpose.** Reusing
  `hdmi_config_init()` would rewrite ~50 registers plus the CSC and blank the
  picture on every Audio Out toggle. But that full init *does* revert the audio
  block, so step 18/19's generation counter exists to notice and re-apply.
- **Bit 14 is nearly the last free `cfg[]` bit.** Stock defines up to
  `CONF_DIRECT_VIDEO2` (bit 13); only 14 and 15 remain. If a future stock version
  claims 14, this step must move rather than collide silently.
- **Steps 36–38 exist because register `0x12` is STICKY and nobody else clears
  it.** Stock `init_data` rewrites `0x0C` but has no `0x12` entry at all, so the
  non-PCM flag we set survives into the next core — which runs stock Main, sends
  ordinary PCM, and is rendered as a data burst: silent. This process is the only
  one that can put it back, and it cannot do so on its own re-exec either, because
  `user_io_init()` hands off to the core's `main=` binary **before** `video_init()`
  runs. Hence teardown at both exits (36/37), plus 38 so an unclean exit is
  recovered by loading this core again. Both teardown anchors sit immediately after
  that function's own `fpga_core_reset(1)`, so the core is already silent when the
  registers change.

The core marks the option `OX6` rather than `O6`. `OX` means "also handled by the
HPS": the bit still reaches the core exactly as before, but Main sees the
declaration and learns this build *has* the HDMI path. A core without it never
declares `OX6`, so Main never reconfigures the chip for a core that cannot drive
it.

## Steps 39-41 — the DVD-remote buttons that only the HPS can service

`Eject` (B19) and `Vol Up`/`Vol Down` (B20/B21) ask Main to do things the core
cannot: Main owns the mount slot and the optical drive, and `sys_top.v`'s
`vol_att` is the framework's ONE attenuator (it covers I2S, the analog DAC and
S/PDIF together — which is why volume is **not** a second gain stage in fabric).

They ride the existing **`CMD_AF` word (0x7B)**, whose layout is documented in
`dvd/dvd_telem.sv`. Three things about that protocol are load-bearing:

- ⚠ **Main POLLS, so the requests are not levels.** A level would be re-read as
  a fresh request every poll and one press would eject repeatedly. Eject is a
  **toggle** Main edge-detects; the volume requests are **wrapping counters**, so
  Main applies the *difference* since its last poll — a burst between two polls
  still yields the right number of steps.
- ⚠ **Bit 12 is a format version**, for exactly the reason bit 15 is: a core
  built before these fields existed answers with them clear, which is
  indistinguishable from "no request". `dvd_remote.cpp` refuses to act without it,
  and drops its baseline when it disappears so a newer core re-latches.
- ⚠ **The first valid word acts on NOTHING.** Whatever the counters hold when a
  core loads is history; acting on it would eject at boot.

`dvd_phys_eject()` is the action, deliberately living in `dvd_phys.cpp` next to
the slot-ownership state rather than in `dvd_remote.cpp`: `mounted` /
`mounted_dev` / `reset_release_at` are that file's, and issue #48 is what happens
when something else decides it owns slot 0. It runs the same teardown as a disc
removal and additionally opens the tray — but only for a disc *this module*
mounted.

⛔ **`set_volume()` renders an on-screen bar via `Info()`**, so both actions are
gated on `dvd_launch_ui_busy()`. UI work from a poll tick while an MGL is still
walking its state machine is the issue #48 freeze.

★ **Step 41 must SPLIT the shared `ROOT_MENU`/`EXIT` case, not remap the pair.**
CEC presses arrive as keyboard events, and stock Main maps `STOP` → `KEY_ESC`,
which `kbd_map` binds to **Return** — so a TV remote's Stop key does GoUp, and
since `EXIT` resolves to `KEY_MENU` (which Main eats as the OSD toggle) that path
is currently a TV remote's *only* back button. After the split: `ROOT_MENU` keeps
`KEY_MENU` so the MiSTer OSD stays reachable, `EXIT` becomes a real back button,
and `STOP` finally means Stop. `EJECT` (0x4A), `DISPLAY_INFO` (0x35) and
`CONTENTS_MENU` (0x0B) hit `default: return` in stock and are simply free.

⚠ This is DVD-scoped — other cores run stock Main via `main=`, so nothing else
sees these mappings. And it **cannot be hardware-gated on the maintainer's rig**,
whose CEC engine never initialises (`CEC: no clock detected`).

Host tests: `main/tests/dvd_remote_test.cpp`, 12 arms, **7 RED mutations each
caught by its own arm** (`run_tests.sh --red`).

## Steps 48-49 — RAM read-ahead (`support/dvd/dvd_readahead.{h,cpp}`)

Main services every core sector request on its one thread (`user_io_poll`), so a
source read that stalls used to stall the core's data AND the OSD, input and
telemetry: a dual-layer drive refocusing, a re-spin, a scratch the `sr` driver
retries (~30 s per sector), a network hiccup under an encrypted `.iso`.
`dvd_readahead.cpp` runs the source (`dvd_css_read`'s source for DVD-Video,
encrypted images and audio CDs; `dvd_vcd_read`'s for VCD/SVCD) on a worker thread
that keeps a 32 MB RAM ring ahead of the core. The read hooks of steps 8/9 and
46/47 are unchanged: `dvd_css_read`/`dvd_vcd_read` become non-blocking copies out
of the ring while it runs.

| # | File | Edit |
|---|---|---|
| 48 | `user_io.cpp` | include `support/dvd/dvd_readahead.h` |
| 49 | `user_io.cpp` | `// dvdra:defer` — a new arm IMMEDIATELY before the stock `else if (op & 1)` read arm |

```cpp
else if ((op & 1) && (sd_type[disk] == SD_TYPE_DVDCSS || sd_type[disk] == SD_TYPE_VCD) &&   // dvdra:defer
         !dvd_readahead_ready(lba, blks, buffer_lba[disk], sizeof(buffer[0]) / blksz))
{
	break;   // not buffered yet: leave the request pending, serve it next poll pass
}
```

★ **`break` leaves the request UN-ACKED, and that is the whole mechanism.** It runs
after `DisableIO()` (the status transaction is closed) and before anything is sent.
The core holds `sd_rd` until it is acked, and hps_io keeps presenting the request,
so the next poll pass picks it up again. The poll thread therefore never blocks on
the drive. A request the ring cannot serve yet costs one poll pass, not a stall.

★ **`dvd_readahead_ready()` checks Main's own window first.** A request that
`buffer[disk]` already holds is a hit and needs no source read, so only a window
miss consults the ring. The ring then has to hold the WHOLE window that readA is
about to copy, never just its first sector: readA caches all `buf_n` sectors, and a
partly present window would put stale sectors in its tail (the defect
`dvd_css_read` was fixed for; `run_tests.sh` mutation `ra-serves-partial`).

⚠ The anchor is the read arm's first three lines, `else if (op & 1)` then `{` then
`uint32_t buf_n`. The A2/IIGS arms above it also contain `else if (op & 1)` on a
single line, and a looser anchor would land on them.

## MiSTer.ini (end user)

```
[DVD]
main=MiSTer_DVDcss

; HDMI bitstream for Audio Out = Passthru.
;   0 = auto  (default) engage only when the sink's EDID advertises AC-3/DTS
;   1 = off   never engage; HDMI behaves as it did before
;   2 = force engage regardless of EDID (sinks do mis-report, especially over ARC)
dvd_hdmi_bitstream=0
```

## Steps 22-26 — on-player support bundle

`main/support/dvd/dvd_report.{h,cpp}`. A gamepad chord (Audio + Subtitle, held
2 s) makes the Main build a navigation support bundle from whatever is mounted
and write it to `/media/fat/DVD_reports/`. Design, and the alternatives that were
rejected: `MiSTer_DVD/docs/support_bundle_hps.md`.

| # | File | Edit |
|---|---|---|
| 22 | `user_io.cpp` | include `support/dvd/dvd_report.h` |
| 23 | `user_io.cpp` | `dvd_report_tick()` at the step-7 tick site |
| 24 | `user_io.cpp` | `dvd_report_joy(map)` at the top of `user_io_digital_joystick()` |
| 25 | `user_io.cpp` + `user_io.h` | `user_io_last_lba(int index)` accessor |
| 26 | `user_io.cpp` | `dvd_report_note_mount(name)` inside `user_io_file_mount()` |

Notes that matter on a `MAIN_MISTER_REF` bump:

- **Step 24 observes only.** It reads `map` and never writes it, so the chord's
  buttons still reach the core and a bug here cannot stop a button working. Do
  not "improve" it into masking the chord bits — that trades a harmless
  double-action for the risk of breaking input outright, and it would swallow a
  legitimate fast double-press.
- **Step 25 is anchored on the end of the `buffer_lba[16]` initialiser**, i.e. the
  line `ULLONG_MAX,ULLONG_MAX,ULLONG_MAX,ULLONG_MAX };`. If stock reformats that
  array the anchor breaks loudly, which is correct — the accessor must sit after
  the declaration it reads.
- **Step 26 exists because nothing else keeps the mounted path.** `fileTYPE::name`
  is the basename only and `fileTYPE::path` is filled only in this function's
  pre-create branch, so a normal mount has neither. It observes `name` and never
  modifies it.
- **No Makefile edit is needed.** `CPP_SRC` already has
  `$(wildcard ./support/*/*.cpp)`.
- The work forks; it must never run inline in the poll loop, which also services
  SD blocks for the core.

## Steps 27-29 — MGL launch (issue #48)

`main/support/dvd/dvd_launch.{h,cpp}`. Design and the full launch timeline:
`MiSTer_DVD/docs/mgl_launch.md`.

| # | File | Edit |
|---|---|---|
| 27 | `user_io.cpp` | include `support/dvd/dvd_launch.h` |
| 28 | `user_io.cpp` | `dvd_launch_tick()` **first** of the DVD ticks in `user_io_poll()` |
| 29 | `user_io.cpp` | `dvd_report_note_mount_result(...)` immediately before `UIO_SET_SDSTAT` |
| 30 | `user_io.cpp` | `dvd_phys_note_mount(name, index)` beside step 26, so the drive can see slot 0 being taken |
| 31 | `user_io.cpp` | `dvd_launch_note_status(opt, value)` in `user_io_status_set()` — logs writes to the core's reset bit |

The rule these steps exist to enforce, and it applies to **any** future overlay
code that runs from a `user_io_poll()` tick:

> **Never raise `Info()` / `InfoMessage()` / `ProgressMessage()` while
> `mgl_get()->done == 0`.** Check `dvd_launch_ui_busy()` first and defer.

Why it is not merely cosmetic: during an MGL launch `HandleUI()` takes the MGL
branch and **never calls `menu_key_get()`**, which is the sole source of every
input event — keyboard menu key, gamepad menu key, the physical OSD button and
the core's own virtual one. The MGL's only forward edge out of `state == 1`
requires `menustate == MENU_NONE2`, and `InfoMessage()` pins
`menustate = MENU_INFO`. So a notice raised from a poll tick stalls the load
**and** every input path on the machine — the reported "completely unresponsive,
the MiSTer must be restarted".

- **Step 28 is placed first** so that when the watchdog releases a stalled MGL,
  the notice pumps see `done == 1` in the same poll iteration.
- **The watchdog is a floor, not the fix.** It bounds a stall at ~20 s and hands
  the UI back; the fix is the `dvd_launch_ui_busy()` gate in the pumps
  (`dvd_css_tick`, `report_pump`). Keep both: the gate covers the causes we know
  about, the watchdog covers the ones we do not.
- **Step 29 is a log line only.** It matters because `UIO_SET_SDSTAT` is sent
  even when the open FAILED (with size 0), so from the core's side a failed mount
  and a real one are the same pulse. `/tmp/dvd_report.log` then says which
  happened, which is the difference between a Main-side and a core-side bug.

### Step 30 — slot 0 has more than one claimant

The optical drive shares slot 0 with every image the user can load, and
`dvd_phys.cpp` used to track only *"we mounted a disc at some point"*. Two field
bugs came out of that on an MGL launch with a disc in the drive:

- the drive auto-mounted on the first poll, so a `.mpg` named by the MGL waited
  minutes for CSS key extraction nobody asked for — on a disc that was then
  replaced by the file anyway;
- ejecting that disc unmounted the file that *was* playing (freezing it) and reset
  the core.

`dvd_phys_note_mount()` gives the module the one fact it was missing. The rules it
now follows are pinned by `main/tests/run_tests.sh` (host-side, no MiSTer needed),
which reproduces both symptoms against the pre-fix module.

⚠ It takes the **index** as well as the path. Main mounts `boot*.vhd` across slots
0–3 during init, and the drive only ever binds slot 0 — without the index a
`boot.vhd` in `games/DVD/` would read as a claim on the drive's slot and silently
disable physical-disc playback.

### Step 31 — who asked for the reset

`status[0]` is the core's reset, and both the OSD **Reset** row and the disc-eject
teardown reach it through `user_io_status_set()`. When neither appears to work
there are exactly two possibilities — Main never dispatched, or it dispatched and
the core ignored it — and they are fixed in completely different places. This logs
the write to `/tmp/dvd_report.log` so the next test says which.

⚠ **The anchor is `if (!size) return;`**, which is the only line in
`user_io_status_set()` that is unique in the file: `user_io_status_get()` opens with
the same two body lines and first differs at its `return 0;`. It cannot be the
signature either — `insert_after()` splits on the first newline *after* the anchor,
so a `signature\n{` anchor lands the call between the signature and its brace (the
same trap as step 24). One consequence, and it is acceptable: a write whose option
string fails to parse logs nothing, but that is still on Main's side of the line
this exists to draw.

## Step 32 — an unarmed MGL timer is not an expired one

**The first edit outside `user_io.cpp`.** `menu.cpp`, one condition:

```c
   case 0:
-  if (CheckTimer(mgl->timer))
+  if (mgl->timer && CheckTimer(mgl->timer))
```

Anchored on `case 0:` and the condition only. Up to `7317947` the anchor also quoted the
`if`'s first body line, and upstream rewrote that body (MGL `info` items, the Atari ST's
state 6), which broke the step on the `fed03e5` bump. The bug itself is still upstream.

`mgl_parse()` memsets the struct, so `mgl->timer` is **0** from the moment the MGL
is parsed (`user_io_init` line ~1516) until it is armed at that function's very end
(~line 1760). And `CheckTimer(0)` returns **true** — its `(!time) ||` clause reads an
unarmed timer as an expired one.

So anything that re-enters `HandleUI()` inside that window advances the MGL state
machine past its `case 0` and **consumes the delay before it is ever set**. The file
then mounts as soon as the menu opens, with no wait at all. `user_io_file_tx()`
finishes with `ProgressMessage(0, 0, 0, 0)`, whose zero-argument form calls
`MenuHide()`, which calls `HandleUI()` — so a `boot.rom` transfer does exactly this,
and this fork ships a `boot.rom` (the idle logo).

This is stock behaviour, not something the overlay introduced; it just costs *this*
core its MGL delay more readily than most, because of the idle logo. The fix states
the invariant where the bug is rather than working around it elsewhere, and the
`replace_once()` helper fails loudly if the three-line anchor ever moves.

⚠ `mgl->timer` is only ever 0 while unarmed: `delay="0"` still yields
`GetTimer(0)`, a live millisecond count, so a zero delay keeps working.

## Step 42 — the small info popup inside the CRT safe area

`menu.cpp`, one line in `Info()`:

```c
-  InfoEnable(20, (cfg.direct_video && get_vga_fb()) ? 30 : 10, width, height);
+  const int dvd_info_x = 72, dvd_info_y = 24;
+  InfoEnable(dvd_info_x, (cfg.direct_video && get_vga_fb()) ? 30 : dvd_info_y, width, height);
```

`Info()` draws the small top-left box: the **volume bar and Mute** (`set_volume()`,
which our Volume buttons call), the **resolution popup**, "Screenshot saved",
keyboard-mode and controller-info messages, and cfg errors. Stock puts it at
x=20 / y=10, which is inside a CRT's overscan, so it is clipped or sits against the
bezel. It now starts about 10 % in from the top and left (title-safe).

**What the two numbers are in**, from `sys/osd.v`, since `Info()` only hands them to
the OSD block (`InfoEnable` → `infox`/`infoy`):

- **x is in OSD pixels.** An OSD pixel is ⌊DE width / 512⌋ clocks. This core's DE
  line is 720 dots in 480p and 1440 clocks with pixel repetition in
  Interlaced/240p, so either way **one OSD pixel is one of the 720 DVD pixels**:
  72 = 10 %.
- **y is in lines from the top of DE.** A 15 kHz field (240/288 lines) is under
  320 lines, so `osd.v` uses y directly as field lines: 24/240 = 10 %
  (8.3 % on PAL). In 480p it doubles y, so the fraction is the same.
- Over HDMI the `hdmi_osd` instance applies the same x/y to the scaled output
  (~x/640 of a 1920 line, ~4·y of 1080 lines), so HDMI moves by about the same
  fraction.

Stock's direct-video y of 30 is kept; it is already past 24.

**Scope:** every `Info()` popup moves, on purpose. They share one position and all
of them are clipped the same way. `InfoMessage()` / `ProgressMessage()` (the CSS
progress bar, the support-bundle messages) use the centred full OSD instead and are
not affected. This Main only runs for the DVD core (`main=`), so no other core
changes. The two constants are the only knobs if the margin needs tuning on a
particular set.

✅ **HW-CONFIRMED 2026-09-18** by the maintainer: the volume popup is fully visible on a CRT.

## Steps 43-47 — physical Video CD / Super Video CD

`main/support/dvd/dvd_vcd.{h,cpp}` + `dvd_vcd_detect.{h,cpp}`. Adds a SECOND
physical-disc source alongside DVD-Video, on the SAME drive `dvd_phys.cpp`
already scans. No CSS, no region, no decrypt handshake of any kind — VCD and
SVCD carry no protection at all — and no RTL change: `dvd_iso_reader.sv`
already auto-detects a raw MODE2/2352 image purely from the CD sync pattern at
byte 0 (the same content-sniff a ripped `.bin` file already uses), so this
module only has to hand the FPGA the disc's raw 2352-byte sectors.

| # | File | Edit |
|---|---|---|
| 43 | `user_io.cpp` | include `support/dvd/dvd_vcd.h` |
| 44 | `user_io.cpp` | `#define SD_TYPE_VCD 5` |
| 44b | `user_io.cpp` | `dvd_vcd_close()` on remount, beside step 5's `dvd_css_close()` |
| 45 | `user_io.cpp` | mount dispatch: a third `else if` arm, `DVD_PHYS_VCD_SENTINEL` |
| 46 | `user_io.cpp` | read source A (`dvdvcd:readA`), same anchor as step 8's DVD-CSS arm |
| 47 | `user_io.cpp` | read source B (`dvdvcd:readB`), same anchor as step 9's |

Every step is deliberately the SAME shape as its DVD-Video counterpart (1→43,
2→44, 5→44b, 6→45, 8→46, 9→47), one arm further along the same if/else-if
chains — `dvd_phys.cpp` tries `dvd_video_probe()` first and `dvd_vcd_probe()`
second, mounting via whichever sentinel matched.

★ **Step 45's `insert_before` does NOT consume the anchor line, unlike step
6's raw string replace.** Step 6 rewrites the *entire* `if (x2trd_ext_supp
(name))` line as part of its own replacement text (so it has to re-emit that
line at the end of its inserted block); step 45 runs afterward and only
*prepends* before that same line, which stays untouched. Ending step 45's
inserted block with the anchor line too — an easy copy-paste mistake from
step 6's shape — duplicates it. Caught by running `apply_integration.py`
against the real cross-compile (`USE_DOCKER=1 main/build_main.sh`); a syntax
error here fails loudly rather than silently, but it is one to know about
before writing a SIXTH `insert_before` arm onto this same chain.

★ **`dvd_vcd_open()` takes no arguments and does its own drive scan**, unlike
`dvd_vcd_probe()` (which takes the fd `dvd_phys.cpp`'s own probe already has
open). This mirrors `dvd_css_open()` exactly and for the same reason:
`dvd_phys.cpp` closes its probe fd before calling `user_io_file_mount()`, so
by the time this dispatch runs there is no fd to hand over — the module must
find and open the drive itself (`find_vcd_device()`, the same `/dev/sr0..7` +
`CDROM_DRIVE_STATUS` walk `dvd_css.cpp`'s `find_dvd_device()` uses, minus the
CSS-only not-ready fallback and size query).

⚠ **`<limits.h>` is required in `dvd_vcd.cpp`** for the same reason
`dvd_phys.cpp` already includes it: `CDSL_CURRENT` (used by
`CDROM_DRIVE_STATUS`) expands to `INT_MAX` via `<linux/cdrom.h>`, which does
not itself declare it. Missing it compiles fine on a host `g++` smoke test
(glibc pulls it in transitively) and fails only under the ARM cross-compiler
— caught here by actually running `USE_DOCKER=1 main/build_main.sh`, not by
the host-side `main/tests/` suite, which cannot see this class of error at
all (it never targets the ARM toolchain).

Host tests: `main/tests/dvd_vcd_test.cpp` (13 arms — the ISO9660 probe, TOC
track selection, and read()'s byte assembly against a synthetic disc where
every byte is a pure function of disc LBA/offset) plus new arms in
`dvd_phys_test.cpp` covering the dispatch itself. 6 RED mutations, each
caught by its own arm (`run_tests.sh --red`). Detail:
`MiSTer_DVD/docs/physical_disc.md`, `MiSTer_DVD/docs/vcd_svcd.md`.

## Steps 50-51 — `.cue` sheets (`support/dvd/dvd_cue.{h,cpp}`)

An audio CD or Video CD rip selected by its `.cue`. The Main parses the sheet and
serves the stream a physical disc of that kind already produces: an audio CD
through `dvd_css`'s CD-DA source (`SD_TYPE_DVDCSS`), a VCD/SVCD through `dvd_vcd`'s
source (`SD_TYPE_VCD`). So the read hooks (8/9, 46/47), the read-ahead defer (49)
and the close on remount (5, 44b) all apply unchanged, and only the dispatch is new.
Design: `MiSTer_DVD/docs/cdda.md` "`.cue` sheets".

| # | File | Edit |
|---|---|---|
| 50 | `menu.cpp` | `static char fs_pFileExt[13]` → `[256]` (`// dvd:ext-len`) |
| 51a | `user_io.cpp` | include `support/dvd/dvd_cue.h` |
| 51b | `user_io.cpp` | `// dvd:cue` — a mount arm before `else if (x2trd_ext_supp(name))` |

```cpp
else if (is_dvd() && len > 4 && !strcasecmp(name + len - 4, ".cue"))   // dvd:cue
{
	int kind = dvd_cue_mount(name);
	if (kind == DVD_CUE_AUDIO) { sd_type[index] = SD_TYPE_DVDCSS; sd_image[index].size = dvd_css_size(); writable = 0; ret = 1; }
	else if (kind == DVD_CUE_VCD) { sd_type[index] = SD_TYPE_VCD; sd_image[index].size = dvd_vcd_size(); writable = 0; ret = 1; }
}
```

★ **Step 50 fixes a stock overflow this core is the one to trip.** The OSD file
picker `strcpy`s a core's `S` extension list (from a 256-byte buffer) into the
13-byte `fs_pFileExt`. Our list was 24 characters before this feature and is 27
with `CUE`; in the built object the bytes past the buffer are `menu_visible`,
`osd_unlocked` and `config_scale[0]`, a pointer. It stayed harmless because those
are rewritten every pass or read only by other cores, and Main restarts at every
core load, but that is layout luck. ⚠ A stock-Main bump that renames or resizes
this buffer breaks the anchor loudly, as intended.

★ **A refused sheet must NOT fall through to the plain-file branch.** The arm
matches every `.cue`; when `dvd_cue_mount()` fails, `ret` stays 0, the size goes to
0, and the core sees an empty mount (the idle screen). Falling through would hand
the core the sheet's TEXT as an image.

★ **The track table is NOT sent here.** `user_io_file_mount()` sends
`UIO_SET_SDSTAT` last, and the core clears its table on that mount, so an upload
from inside the dispatch would be thrown away. `dvd_cdda_toc_service()`, called
from `dvd_css_tick()` on the next poll, sends it.

⚠ This is another `insert_before` arm on the `x2trd_ext_supp` anchor, the chain the
step 43-47 notes above warn about. The block does not repeat the anchor line.

Host tests: `main/tests/dvd_cue_test.cpp` (parser and layout from sheet text; real
temporary files mounted and read back through the real `dvd_cdda.cpp`) and 12 RED
mutations in `run_tests.sh --red`.

---

## Steps 52-56 — IR / media-remote keycode normalisation (`support/dvd/dvd_ir.{h,cpp}`)

| Step | File | What |
|---|---|---|
| 52 | `input.cpp` | `#include "support/dvd/dvd_ir.h"` after `#include "file_io.h"` (1 match) |
| 53 | `input.cpp` | the rewrite itself (`// dvd:ir`), by `replace_once` on the `has_advanced_map` block |
| 54 | `cfg.h` | `uint8_t dvd_ir_remap;` after step 21's `dvd_hdmi_bitstream` |
| 55 | `cfg.cpp` | the `DVD_IR_REMAP` ini row after step 21's `DVD_HDMI_BITSTREAM` |
| 56 | `cfg.cpp` | `cfg.dvd_ir_remap = 1` in `cfg_parse()`'s defaults block |

**The problem.** A remote reaches Main as an ordinary keyboard, and stock Main
then drops nearly everything it sends. Three stacked ceilings, measured against
the pinned stock tree rather than assumed:

| Ceiling | Where | Effect |
|---|---|---|
| `ev->code >= 256` routed to the **joystick** handler | `input.cpp:3602` | 39 of a Media Center receiver's 63 keycodes never reach the keyboard path — Title, Subtitle, Audio, DVD, Info, Next/Prev, the numeric pad |
| `get_ps2_code()` returns `NONE` for `key > 255` | `input.cpp:1409-1412` | a second barrier behind the first |
| `ev2ps2[]` is 256 entries **and most media keys are `NONE` in it** | `input.cpp:367` | PLAY, STOP, REWIND, FASTFORWARD, PLAYPAUSE, EJECTCD, EXIT, MEDIA all dropped |

Without step 53: **arrows, Enter and volume work; nothing else does.**
`KEY_PAUSE` is the sharpest case — `ev2ps2[119]` is `0xE1`, the multi-byte PS/2
Pause sequence `dvd/kbd_map.sv` deliberately never binds, so the most obvious
button on the handset is inert.

### ★★ Step 53's PLACEMENT is the design, not a convenience

It must sit **after** the three map-loading blocks and **before**
`if (!input[dev].num)`. Three independent reasons, each of which alone would
pin it there:

1. **`input[dev].map[]` / `mmap[]` are filled by the blocks immediately above.**
   That is where "Define buttons" stores the RAW `ev->code`, `>= 256` included.
   At the `kbdmap` site ~20 lines up they are still **empty on a device's first
   event**, so the "did the user bind this themselves?" test would read an empty
   array and steal the binding exactly once.
2. **Downstream of `input[dev].kbdmap`**, so an explicit
   `config/kbd_<vid>_<pid>.map` still wins outright.
3. **Upstream of the OSD chord** (`mmap[SYS_BTN_OSD_KTGL+1/+2]`), the mapping
   session, and the `ev->code >= 256` joystick split — the three consumers that
   must see the **rewritten** code. Ceiling (1) above *is* that split, so a hook
   placed below it would fix nothing at all.

⚠ **`insert_before` is unusable here.** The next statement,
`if (!input[dev].num)`, has **four** matches in `input.cpp` — hence
`replace_once` on the five-line `has_advanced_map` block above it, which the
step re-emits verbatim.

★ **`tools/tests/test_ir_integration.py` gates the ordering, not just the
anchors** — it lifts these steps verbatim out of `apply_integration.py`, runs
them against copies of the real stock files, and asserts all three placement
properties. Its two RED arms cut the applied hook out and paste it back in the
wrong places (before the map loads; below the `>= 256` split), because an
ordering assertion that cannot fail is worse than none — it reads as
protection. **A hook below the split applies cleanly, compiles, passes every
host test in `main/tests/`, and fixes nothing at all.**

⚠ **`!mapping` is load-bearing.** It keeps "Define buttons" capturing RAW
codes, so a user can still deliberately bind a remote key; the `ir_user_bound`
test then makes that binding win at runtime. Without it a remote key could never
be re-bound by hand.

### The ini key

`DVD_IR_REMAP`, **default on**: `0` = off, `1` = on for the DVD core (the
default), `2` = on for every core. No OSD option: `CONF_STR` is inside the
netlist and a menu row would re-roll the pinned fitter seed for a setting nobody
changes.

⚠⚠ **The default is set by step 56, in `cfg_parse()`'s defaults block.** An
earlier cut instead defined `0` as ON, on the belief that cfg had no defaults
pass — **false**, and disproved by the very block step 56 inserts into
(`cfg.csync = 1`, `cfg.bootscreen = 1`, `cfg.dvi_mode = 2` …). It also read
backwards in the ini, where `1` should enable a thing.

⚠ **Steps 54/55/56 re-`read()` `cfg.h` and `cfg.cpp`** — step 21 already wrote
both, and these anchors are lines step 21 *inserted*. Working from a stale copy
would drop step 21's rows.

### Scope, stated honestly

This cannot help a receiver the **kernel** never turns into an input device.
MiSTer's kernel ships no IR support on any line (`# CONFIG_RC_CORE is not set`
on `MiSTer-v5.15`, `MiSTer-v6.18` and `master` alike), so an eHome/`mceusb`
dongle produces no `/dev/input` node and there is nothing here to remap — a
kernel matter, not a core one, and `dvd_ir_probe_summary()` says so in
`/tmp/dvd_report.log`. The supported path is a receiver that presents as a USB
HID keyboard (Flirc and equivalents, 2.4 GHz RF media remotes, dock receivers,
USB media keyboards); the manual documents the DIY kernel-module route beside
it. **The two halves compose**: a user's own modules plus this normalisation is
a working Media Center remote, and neither alone is.

⛔ **Volume and mute are deliberately NOT remapped.** Main already drives the
framework's ONE attenuator (`sys_top.v` `vol_att`, covering I2S, the analog DAC
and S/PDIF together) at `user_io.cpp:4266-4280`. A second route would desync
from the OSD bar and could not touch passthrough at all. `KEY_MENU`,
`KEY_DELETE` and the power keys are reserved for the same class of reason; all
of them are listed in `ir_deny[]` **with the reason beside each**, because an
omission is not a decision.

Host tests: `main/tests/dvd_ir_test.cpp` (76 assertions), 17 RED mutations in
`run_tests.sh --red` each caught by its own named arm, plus
`tools/check_ir_remap.py` — the derived-table gate, run from `build_main.sh`
with `--require-stock` — and `tools/tests/test_check_ir_remap.py`, nine RED arms
proving that checker can fail. Detail: `MiSTer_DVD/docs/ir_remote.md`.

## Steps 57-59 — save states (`support/dvd/dvd_sstate.{h,cpp}`)

`57` include `support/dvd/dvd_sstate.h` in `user_io.cpp`, after `dvd_remote.h`.

`58` `dvd_sstate_note_mount(name)` beside `dvd_report_note_mount`: reads VIDEO_TS.IFO's
first sector once and caches the disc identity that keys the slots. The mount PATH cannot
name the file: every physical disc mounts as the same sentinel.

`59` `dvd_sstate_tick()` after `dvd_remote_tick()`, i.e. last: remote can unmount, and a
save must never be written against a slot being torn down in the same pass. Three SPI
words per 20 ms unless a request counter moved, and it defers entirely while
`dvd_launch_ui_busy()`, because raising UI during an MGL launch pins the menu FSM.

All three anchors are lines the overlay itself inserts, so they add no stock anchor to
re-verify on a `MAIN_MISTER_REF` bump.

## Step 60 — autosave on a core switch (`fpga_io.cpp`)

`60` `dvd_sstate_autosave_flush();` at the top of `fpga_load_rbf()`, after
`OsdDisable();\n\tstatic char path[1024];`, plus the include after the hdmi-audio one. Every
core switch goes through that function (the OSD core browser, an MGL, the return to
`menu.rbf`) and the DVD core is still running at its top: the flush reads the VM's
snapshot over SPI, which is impossible after `fpga_core_reset(1)`. It is silent, bounded
(~300 ms) and does nothing unless a DVD-Video disc has been playing. The new-mount case needs
no step: `dvd_sstate_note_mount` (step 58) calls the flush itself. **One stock anchor**
(`OsdDisable();` + `static char path[1024];`, unique at `7317947` and at `fed03e5`): re-verify it on a
`MAIN_MISTER_REF` bump. Power-off and the reset button never reach it. Detail:
`docs/nav_engine.md` §11i.

## Steps 63-65 — the `Load Video` row names what is mounted (`support/dvd/dvd_mountname.{h,cpp}`)

| Step | File | What |
|---|---|---|
| 63 | `user_io.cpp` | include `support/dvd/dvd_mountname.h` after the `dvd_css.h` include |
| 64 | `user_io.cpp` | `dvd_mountname_note(...)` (`// dvd:mountname`) before `if (!index \|\| is_cdi() \|\| ...) use_save = pre;` |
| 65a | `menu.cpp` | include `support/dvd/dvd_mountname.h` after `#include "support.h"` |
| 65b | `menu.cpp` | the S-row's `strcpy(s, "\x16");` → the disc glyph while the drive holds the slot (`// dvd:loadrow`) |

**Why.** Stock `fed03e5` carries upstream `2dd3662` ("menu: show mounted file for S
option"): a mounted S slot is drawn as `\x16` plus the basename of `sd_image[n].name`
(through `pc88_slot_label()`, a pass-through for every other core). Only `FileOpen()` writes
that field, and the drive (`DVD_PHYS_SENTINEL`, `DVD_PHYS_VCD_SENTINEL`), an `.iso`
(`dvd_css_open_image()`) and a `.cue` (`dvd_cue_mount()`) never call it. So the row read the
arrow and nothing else (maintainer, 2026-11-25), or, after a plain `.VOB`/`.mpg`, that
file's stale name: `FileClose()` does not clear it.

**Step 64's placement.** After `pc88_mount()`, which can still fail a mount, and on every
call, mount or unmount: the drive mark must be cleared by a file or an eject as surely as the
drive sets it. `sd_type[index]` is final there (reset to `SD_TYPE_DEFAULT` at the top), and it
is what says the slot sits on one of our sources rather than an open file. For those the name
becomes the mount path (an `.iso`, a `.cue`) or `dvd_phys_label()` (the drive); every other
mount is left to `FileOpen()`.

**The drive's name** is the ISO9660 volume label, read by `dvd_volume_label()`
(`dvd_detect.cpp`) once per insertion while `dvd_phys` still holds the probe fd, before the
mount, because the step-64 hook runs inside `user_io_file_mount()`. Missing, non-printable or
generic labels (`CDROM`, `DVDVOLUME`, `DVD_VIDEO`, `DVDVIDEO`: the generic ones seen in a
1,618-image library sweep, where 1,494 rebuilt rips read `CDROM`) fall back to `DVD in
drive` / `Video CD in drive` / `Audio CD in drive`. An audio CD has no volume and is never
read for one.

**The glyph** is `0x97` (`DVD_MOUNTNAME_GLYPH`), a solid disc with a pin hole, written into
`charfont[]` at the first drive mount. `charrom.cpp` defines nothing past `0x96`; a custom
`font=` only replaces it if it is a full 2 KB font, which then also draws its own `0x97`
there. Files keep the stock arrow, by the maintainer's choice (2026-11-25): only the drive
needs to stand out.

**Anchors** (unique at `fed03e5`): the `use_save = pre;` line, `#include "support.h"` and
`strcpy(s, "\x16");` in `menu.cpp`. Re-verify on a `MAIN_MISTER_REF` bump; `2dd3662` is what
introduced the last one. **Gate:** `main/tests/run_tests.sh --red`
(`dvd_mountname_test` [1]-[4], `dvd_phys_test` [18]; arms `mn-*`, `phys-label-*`).

## Steps 66-71 — DVD-VR recorder discs

A third slot-0 source beside the CSS drive/image and the VCD: a VR-mode recorder disc
(UDF-only, `DVD_RTAV/`), whose recordings `dvd_vr.cpp` serves as ONE virtual MPEG-PS
stream, so the core plays it on its existing flat path. Design:
`MiSTer_DVD/docs/dvd_vr.md`. All six are in `user_io.cpp`. (These were steps 43-48 on
the original 2026-09 branch; main had used 43-65 by the time it was rebased.)

| Step | Edit |
|---|---|
| 66 | `#include "support/dvd/dvd_vr.h"` after the `dvd_phys.h` include |
| 67 | `#define  SD_TYPE_DVDVR 6` after `SD_TYPE_DVDCSS 4` (5 is the physical VCD's, step 44) |
| 68 | after step 5's close: `if (sd_type[index] == SD_TYPE_DVDVR) dvd_vr_close();` |
| 69 | two mount arms **ahead of** step 6's `DVD_PHYS_SENTINEL` arm: `DVD_PHYS_VR_SENTINEL` → `dvd_vr_open_drive()`, and `.iso`/`.img` → `dvd_vr_open_image()`. Both set `sd_type = SD_TYPE_DVDVR`, `size = dvd_vr_size()`, `writable = 0`, `ret = 1` |
| 70 | read arms `// dvdvr:readA` / `// dvdvr:readB`, inserted before step 8/9's CSS arms, calling `dvd_vr_read(buffer[disk], lba, buf_n)` |
| 71 | `dvd_vr_tick();` after `dvd_phys_tick();` — the deferred CPRM notice |

Two earlier steps also name `SD_TYPE_DVDVR`: **49** (the read-ahead defer arm), because the
VR stream sits behind the ring like every other slot-0 source, and **64** (the load row's
name), because the slot is ours and `FileOpen()` never named it.

**Why ahead of the CSS arms:** `dvd_css_open_image()` `dlopen`s libdvdcss and opens the
image before discovering it has no `VIDEO_TS`. `dvd_vr_open_image()` is a handful of
sector reads, and returns 0 for anything that is not a VR disc: a DVD-Video image with a
UDF bridge fails its `DVD_RTAV` lookup, and a disc with both trees fails its `VIDEO_TS`
check. So putting it first costs a DVD-Video mount a few reads and nothing else. A failed
claim never stops the read-ahead ring: `dvd_vr_close()` stops only a ring it started.

**`dvd_vr_read()` fills all `buf_n` sectors.** With the ring running it is a copy out of the
ring (step 49 already checked the window is there); without it, the source is read
synchronously. The source crosses recording joins and UDF extent joins, zero-fills past the
end, and returns -1 only when the window's first sector cannot be read — the ring's contract
(`dvd_readahead.h`).

## Step 72 — a plain `.mpg`/`.VOB`'s exact running time (`support/dvd/dvd_flat.{h,cpp}`)

| Step | File | What |
|---|---|---|
| 72a | `user_io.cpp` | include `support/dvd/dvd_flat.h` after the `dvd_mountname.h` include |
| 72b | `user_io.cpp` | `if (is_dvd()) dvd_flat_note(index, ret, <ours>, name);` (`// dvd:flat`) after step 64, before `if (!index \|\| is_cdi() \|\| ...) use_save = pre;` |

**Why.** A file the stock path opens plays on the core's flat path, whose HUD clock and
total come from `lin_rate.sv` measuring the bitrate as it plays: the total wanders for the
first minutes and is never exact on VBR. At mount, `dvd_flat_note()` reads 256 KB at each
end, takes the earliest head PTS and the latest tail PTS (plus one frame), and sends the
rate as a one-entry v2 track table, kind 3 (`dvd_lin_toc.h`). The core uses its rate and
nothing else: no skip stops, no span change.

**What it refuses**, sending nothing and logging why to `/tmp/dvd_report.log` (the core
then keeps measuring, as on stock Main): no video PTS at either end (an `.m2v`), a
running time ≤ 0 or over 24 h, a rate outside `lin_rate`'s `[100, 12000]` band, or a
clock that does not run straight through. The last is three 64 KB samples at ¼, ½ and ¾
of the file, each of which must sit within a quarter of the running time of where its bytes put it.
Two real SVCD files concatenated read "18 s, expected about 123 s" at ½ and are refused;
each alone matches ffprobe to within 0.1 s.

**Placement** is step 64's, for step 64's reasons: after `pc88_mount()` (which can still
fail the mount), with `sd_type[]` final, and on every call, so an unmount or another
mount drops a table of its own that has not gone out yet. `<ours>` is step 64's
expression (`SD_TYPE_DVDCSS`, `SD_TYPE_VCD`, `SD_TYPE_DVDVR`): those sources send their
own tables. Only slot 0, only `.mpg`/`.mpeg`/`.vob`. The file is opened a second time by
path (`getFullPath`), so a file inside a zip is simply not timed.

**Gate:** `main/tests/run_tests.sh --red` (`dvd_flat_test` [1]-[9]; arms `flat-*`).

## Step 73 — `.chd` images (`support/dvd/dvd_chd.{h,cpp}`)

| Step | File | What |
|---|---|---|
| 73a | `user_io.cpp` | include `support/dvd/dvd_chd.h` |
| 73b | `user_io.cpp` | a `.chd` arm (`// dvd:chd`) in the mount dispatch, before step 51b's `.cue` arm |

**Why.** Stock Main has `libchdr` but opens a CHD only in each core's own support code, so
for this core it would mount the compressed file. `dvd_chd_mount()` returns
`DVD_CHD_DISC` (a DVD or an audio CD: `SD_TYPE_DVDCSS`), `DVD_CHD_VCD` (`SD_TYPE_VCD`) or
`DVD_CHD_NONE`, which fails the mount. ⚠ A refusal must not reach the plain-file branch.
Both slot types already have their read, poll and close steps, so nothing else is patched.

`libchdr` is already linked by stock. Design: `docs/cdda.md` "`.chd` images".

**Gate:** `main/tests/run_tests.sh --red` (`dvd_chd_test` [1]-[9]; arms `chd-*`).
