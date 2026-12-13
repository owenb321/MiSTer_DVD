# Physical DVD playback (custom Main + CSS)

Status: **✅ SHIPPED in v0.2.0** (PR #20, 2026-08-30) — physical disc and encrypted ISO
both HW-confirmed on the DE10-Nano. Later fixes are recorded in their own sections below;
the most recent is the VOB-start title-key seek (PR #104, HW-confirmed 2026-09-17).

*(This header read "🔧 in progress ... not yet built or HW-tested", naming the long-merged
`feature/physical-disc-css` branch, until 2026-09-17 — a stale marker on shipped work, the
exact class CLAUDE.md says to fix on sight.)*

This adds **physical DVD-Video playback** (and a planned encrypted-ISO path) to our
in-fabric DVD core, without changing the decode architecture. The core keeps decoding
in fabric; a small **custom MiSTer Main** (`MiSTer_DVDcss`, built under `main/`) reads
the optical drive, decrypts CSS with a user-supplied libdvdcss, and feeds plaintext
sectors to the core over the standard `sd_*` block interface.

## Why this shape

Our fabric core already ingests a DVD as random-access 2048-byte sectors: `sd_lba` is the
2048-byte LBA, 1:1 with the DVD RBN, and `dvd_iso_reader.sv` navigates VIDEO_TS in fabric
(the framework Main serves each `sd_lba` from a mounted image file). **A physical disc is
therefore just a different sector source** — decrypt-on-read from `/dev/srN` instead of
read-from-file — so the RTL is untouched. All the new logic is HPS-side, in the Main.

`main=` (name a custom Main per core in `MiSTer.ini`) is a **stock** MiSTer feature
(Sorgelig, Main_MiSTer commit `e61b111`, 2024-03), so this needs no forked primary Main.

## Handoff chain

```
Insert DVD → [optional] MiSTer Physical Disc fork → Auto Disc Discovery
                launches DVD.rbf (selected in MiSTer.ini)
                        │
DVD.rbf load → stock MiSTer re-execs  [DVD] main=MiSTer_DVDcss
                        │
MiSTer_DVDcss (our custom Main)
  ├─ dvd_phys : scan /dev/srN, probe DVD-Video, mount on insert / unmount on eject
  ├─ dvd_detect : READ(10) ISO9660 + VIDEO_TS probe (no mount needed to detect)
  ├─ dvd_css  : dlopen libdvdcss; region/CSS detect; per-VOB title keys; decrypt reads
  └─ user_io  : SD_TYPE_DVDCSS slot — serves each sd_lba CSS-decrypted
                        │  sd_* block interface (unchanged)
                        ▼
             dvd_iso_reader.sv → fabric decode → video / audio
```

The fork is **optional** and only provides cross-core auto-launch. With just
`MiSTer_DVDcss`, opening the DVD core with a disc present plays it, and inserting a disc
while the core is open plays it (`dvd_phys` polls for media change).

## Components (under `main/`)

| File | Role |
|---|---|
| `support/dvd/dvd_css.cpp/.h` | libdvdcss `dlopen` wrapper: find drive, RPC-region detect (SG_IO REPORT KEY), CSS detect (READ DVD STRUCTURE), per-VOB title keys, `dvd_css_read()` decrypted sectors, deferred "install libdvdcss" popup. Drive path lifted from the proven `feature/dvd-video-css` branch; `dvd_css_open_image()` (encrypted-ISO file source, reusing the same read/VOB-walk machinery) added here. |
| `support/dvd/dvd_detect.cpp/.h` | `READ(10)` ISO9660 PVD + root-dir walk for `VIDEO_TS` — recognises a DVD-Video without mounting. |
| `support/dvd/dvd_vcd_detect.cpp/.h` | Same `READ(10)` PVD + root-dir walk, looking for `MPEGAV/`/`MPEG2/` instead of `VIDEO_TS` — recognises a Video CD / Super Video CD. |
| `support/dvd/dvd_vcd.cpp/.h` | Physical VCD/SVCD source: own TOC read (`CDROMREADTOC*`) to find the data track, `SCSI READ CD (0xBE)` for raw 2352-byte sectors, `dvd_vcd_read()` — no decryption, no libdvdcss dependency. See "Video CD / Super Video CD" below. |
| `support/dvd/dvd_phys.cpp/.h` | **New, standalone.** Replaces the fork's launcher trigger: polls `/dev/srN`, mounts a DVD-Video via `user_io_file_mount(DVD_PHYS_SENTINEL)` (or a VCD/SVCD via `DVD_PHYS_VCD_SENTINEL`) on insert; on eject, unmounts **and** pulses `user_io_status_set("[0]", 1)` (the core's OSD-reset → unload + VM reset → idle logo) so a removed disc doesn't freeze the last frame. |
| `Scripts/install_dvdcss.sh` | User-run installer for a prebuilt armhf libdvdcss → `/media/fat/dvdcss/libdvdcss.so.2`. |
| `integration/` | `INTEGRATION.md` (the `user_io.cpp` edits + `-ldl`) and `apply_integration.py` (anchored, idempotent patcher). |
| `build_main.sh` | Fetch pinned stock Main, apply overlay, patch, build `MiSTer_DVDcss`. |

## The stock Main base (issue #198, 2026-11-21)

`MiSTer_DVDcss` **replaces** stock Main for the whole time the DVD core is loaded, so it is
also what parses `MiSTer.ini` then. A stock ini option newer than `MAIN_MISTER_REF` does
nothing inside the DVD core: field report, `fb_terminal=2` "gives an error when launching
the core" (the base was `7317947`, 2026-07-13; the option is Main_MiSTer PR #1337,
2026-10-05). On that base the value parses as a plain truthy 1, so the VGA nag that PR
suppresses for `fb_terminal=2` + `vga_scaler=0` + `direct_video=0` can be shown. More
directly, the old `cfg.cpp` declares `FB_TERMINAL` UINT8 0..1, so it clamps the 2 and raises
`cfg_error("FB_TERMINAL: '2' out of range")`, which is reported as an INI-error popup on
load. That is the likely "error". The reporter's exact text and ini were not given.

**Pin now `fed03e5` (2026-11-14).** It picks up `fb_terminal=2`, `osd_rotate=3`,
`dpad_threshold`, `screenshot_info` and `sanity_check`, and 188 commits of general fixes,
among them `36e752a` "video: fix EDID read after HPD and/or cold boot", which the HDMI
bitstream's EDID gate reads. Only step 32's anchor had to change. `video_get_edid()`, the
EDID version counter and the `hdmi_config_init()` audio block our steps hook are unchanged
in shape (checked by reading `fed03e5`, not just because the anchors matched).

**Why not the tip.** `af60c2e` / `e106d44` / `50f0bd3` / `f47acd3` (2026-11-16 onward) move
core identification into `support/core/core_ids.cpp` and SD/poll dispatch into per-core
handlers. At the tip `SD_TYPE_A2` and `is_3do()` (the anchors of steps 2 and 3) are gone,
and steps 2-6 (slot type, `is_dvd()`, its reset, the mount dispatch) need redesigning as a
registration in the new model. The refactor was still landing on the day of the pin
(`fb7d444`, 2026-11-21). The next bump should wait for it to settle, and plan for that
redesign. Upstream `#1426` (more than 4 ini files with an INI folder) is the only
ini-facing change past the pin.

**Verified:** `apply_integration.py` clean on `fed03e5`, `check_ir_remap.py --require-stock`
OK on that tree, the ARM build clean in the pinned image, `main/tests/run_tests.sh --red`
green. **HIL on the rig (2026-11-21):** MGL launch, playback, telemetry, `vmsnap`, the
HDMI bitstream engage/release, and `sstate_stress.py` (T2, 12 ops, seed 198: 2 loads, 0
fail, 0 warn). ✅ **Physical disc + CSS** on the rig's USB drive (Dell DW316, no region
set), retail *The Force Awakens*:
- The core loaded with no image and the disc auto-mounted.
- CSS: 19 VOBs and 12 title keys, from the key cache.
- The title VOB streamed with a clean picture (the opening crawl).
- 20 s of telemetry: 0 lates, 0 drops, `disp_lag` 0, `av_drift` +18 ms; HDMI audio −47 dBFS.
- Eject opened the tray. It also logged the known second `(image)` eject event, which is
  pre-existing; see "Drive compatibility".

⏳ The IR remote was not run (skipped by the maintainer's decision). `fb_terminal=2` is not
observable by the harness (the OSD popup and Main's console are invisible to it). On the
old base it is `cfg_error("FB_TERMINAL: '2' out of range")`, UINT8 0..1, clamped to 1:
very likely the reporter's error.

## Region / CSS edge cases handled (from the fork's dvd_css)

- **No drive region (RPC-II):** SG_IO REPORT KEY reports `region_mask == 0xff`; libdvdcss
  falls back to statistical cracking. Shown on screen as `No drive region: cracking`.
  ⚠ **An RPC-1 drive reports the same empty mask and means the opposite** — it enforces no
  region at all and answers the key exchange whatever the disc's region. `drive_region_set()`
  read only the mask until 2026-09-04, so a region-free drive (the best case there is) was
  labelled `No drive region: cracking` and logged as having no region set. The verdict now
  also passes on `rpc_scheme == 0` (REPORT KEY byte 6).
  ⏳ **The RPC-1 arm is UNGATED and cannot be gated here — every local drive reports RPC-2**
  (the new arm is unreachable on them by construction). What WAS re-checked on hardware
  2026-09-04 is the arm that could regress: an RPC-2 drive with no region set still cracks
  and still says `No drive region: cracking`. The blast radius is one message: `region_set`
  feeds the progress text and the log, never a code path, and a degenerate REPORT KEY reply
  (status 0, buffer left zeroed) already read as "set" under the mask-only test, so the new
  term adds no new way to be wrong. To gate it, a region-free drive is needed — the updated
  `set_dvd_region.sh` names one on sight (`RPC state` third byte `00`), so a user can say so
  without owning any of this.
- **CSS-without-libdvdcss:** READ DVD STRUCTURE copyright byte detects CSS upfront; a
  deferred popup asks the user to run `install_dvdcss.sh` (immediate reads would black-screen
  on many drives). The fabric core's own `pes_scrambled` → `CSS ENCRYPTED` + mute is the
  backstop.
- **One title key per title-set domain**, taken at its key block (`VTS_nn_0`'s start for
  the menu, `VTS_nn_1`'s for every title part; issue #122), libdvdread's pattern; filesystem/IFO sectors read NOFLAGS (raw), VOB payload DECRYPT.
  A raw read stops at the next VOB's start, as a VOB read stops at its end (issue #147):
  the read-ahead's 32-sector bursts start wherever the core's last read left off, so one
  that began in an IFO used to carry the following VOB's head out undecrypted.
  A burst that hits the edge now shows `2 chunks` in a `slow read` line of
  `/tmp/dvdcss.log`.

## Relationship to MiSTer Physical Disc (Anime0t4ku)

Per PR discussion (2026-08-29), the split is: **Physical Disc Main = detect + launch the
user-selected DVD core; no core-specific DVD/CSS logic, no CSS in that repo.** Our core
owns its own physical-disc handling here. Anime0t4ku will add a `MiSTer.ini` option to
choose which DVD core Auto Disc Discovery launches (like his audio-CD selection), so our
core and dvd-core coexist. Our upstream contribution is limited to the detection-only
`READ(10)` probe (with his fixes: run before the CD TOC path; add ISO9660 bounds checks).
Our PR #10 (CSS in his Main) is superseded by this custom-Main approach.

## Video CD / Super Video CD

Status: **sim/host-proven, ⏳ HW-confirm pending** (branch `feature/vcd-svcd-physical`).
Extends physical-disc playback to VCD/SVCD, on the exact same optical drive
`dvd_phys.cpp` already scans for DVD-Video.

**This needed zero RTL changes.** The rip-image VCD/SVCD feature
(`docs/vcd_svcd.md`) already made `dvd_iso_reader.sv` auto-detect a raw
MODE2/2352 CD image purely by content — the 12-byte CD sync pattern at file
byte 0 — with no dependence on how those bytes got there. A physical VCD/SVCD
source just has to hand the FPGA that same raw byte stream, sync pattern
intact, starting at the disc's data track. Everything new is HPS-side:

- **`dvd_vcd_detect.cpp`** — the same `READ(10)` PVD + root-directory walk as
  `dvd_video_probe()`, checked SECOND (after DVD-Video is ruled out), looking
  for `MPEGAV/` (VCD 2.0) or `MPEG2/` (SVCD) instead of `VIDEO_TS` — the
  directories that actually hold playable MPEG streams, as opposed to `VCD/`/
  `SVCD/` (metadata only) or `SEGMENT/` (still menus, not played).
- **`dvd_vcd.cpp`** — finds the disc's first DATA track via `CDROMREADTOCHDR`/
  `CDROMREADTOCENTRY` (a hybrid disc's later CD-DA audio tracks, or a
  multi-movie VCD's later data tracks, are not played — the same one-track
  limitation a rip-image mount already has, since that requires picking one
  `.bin` file), then reads raw sectors with SCSI **READ CD (`0xBE`)**.

**No decryption, no region, no libdvdcss dependency at all** — VCD/SVCD carry
no protection of any kind, so this module never touches `dvd_css.*`. It keeps
its own persistent drive handle (`dvd_vcd_open()`/`dvd_vcd_close()`, mirroring
`dvd_css_open()`/`dvd_css_close()`'s shape exactly, including the "closed on
remount" rule at `sd_type[index] == SD_TYPE_VCD`) and mounts through its own
sentinel, `DVD_PHYS_VCD_SENTINEL`, dispatched from `dvd_phys.cpp`'s existing
probe/mount state machine — the same `mounted`/`foreign`/`probed_unrecognized`
flags, the same insertion-edge and MGL-busy gating, the same eject teardown
(now closing whichever of `dvd_css`/`dvd_vcd` is actually open).

★ **`READ CD`'s flag byte is the one thing that had to differ from the
CD-DA precedent** (the shelved `feature/cdda-physical` branch's
`dvd_cdda.cpp`, whose `scsi_read_cd()` this module's is adapted from). CD-DA
requests `cdb[9]=0x10` ("user data only"), which for a CD-DA sector IS the
whole 2352 bytes — there is no header structure to a Red Book audio frame. A
VCD/SVCD data track is Mode 2, where "user data" is a SUBSET of the raw
sector: `dvd_iso_reader.sv`'s detector reads the sync pattern (bytes 0-11)
and the mode/submode bytes (offsets 15/18), all of which sit in the sync/
header/subheader region, not user data. So this module requests
`cdb[9]=0xF8` (Sync + full header, meaning header AND subheader + user data +
EDC/ECC) — the complete 2352-byte raw sector, byte-for-byte what a `.bin` rip
already contains — and `cdb[1]=0x00` ("expected sector type: any"), since a
VCD/SVCD data track mixes Mode 2 Form 1 (filesystem) and Form 2 (MPEG
payload) sectors, unlike CD-DA's single uniform type.

⚠ **The exact `READ CD` byte values are the one thing sim/host tests cannot
verify** — `dvd_vcd_test.cpp`'s synthetic-disc byte-assembly checks exercise
the surrounding arithmetic (burst sizing, the track-boundary clamp, the
EOF zero-fill) against a fake `read_frames()` that never issues the real
SCSI command; whether a real drive answers `0xBE`/`0x00`/`0xF8` the way the
MMC spec says is necessarily an HW-only gate. Watch this line first if a
real disc plays back scrambled/misdetected.

Host tests: `main/tests/dvd_vcd_test.cpp` (ISO9660 probe, TOC track
selection, and `dvd_vcd_read()`'s byte assembly against a synthetic disc
where every byte is a pure function of disc LBA/offset — the same
byte-traceable-disc instrument `dvd_cdda_test.cpp` used) plus new dispatch
arms in `dvd_phys_test.cpp`. 6 RED mutations, each caught by its own arm.
Full cross-compile proven: `USE_DOCKER=1 main/build_main.sh` links cleanly
(catching, among other things, a missing `<limits.h>` for `CDSL_CURRENT`'s
`INT_MAX` — the same gotcha `dvd_phys.cpp` already carries a comment about,
invisible to a host `g++` smoke test since glibc pulls it in transitively
there). Integration: `main/integration/INTEGRATION.md` "Steps 43-47".

## Encrypted ISOs (no drive needed)

Implemented. `dvd_css_open_image()` reuses the exact decrypt / VOB-walk machinery with a
**file** source instead of `/dev/srN`, so a CSS-encrypted `.iso` rip plays directly —
removing the "decrypt on PC first" step and, notably, **needing no optical drive at all**
(broadens the audience). On an `.iso` mount under the DVD core, `user_io_file_mount` opens
the image through libdvdcss and decrypts it **only if it is scrambled**; a decrypted ISO
pays no per-sector libdvdcss (since 2026-11-01 it is served as a plain file behind the
read-ahead, see "A plain .iso behind the ring"). With no drive to authenticate, title keys are cracked from the
data (same slow path as a no-region drive) and cached under `DVDCSS_CACHE`
(`/media/fat/dvdcss/cache`), so it is a one-time cost per disc.

libdvdcss reads image files directly (it is how VLC/mplayer play ISOs — no loop mount
needed). Note: `dvd_css` holds a single handle, so physical disc and encrypted ISO are
mutually exclusive (last mount wins) — a non-issue in normal use.

**★ Two real bugs found bringing encrypted ISOs up on HW (round 1, 2026-08-29):**
1. **Storage-relative mount path.** MiSTer passes `user_io_file_mount` a storage-relative
   name (`cifs/games/DVD/x.iso`), not an absolute path, so `stat()`/`dvdcss_open()` failed
   (`stat failed` in the log) and the mount fell through to `CSS ENCRYPTED`. Fix: resolve
   via `getFullPath()` (handles the CIFS/USB prefix) before touching the file. The
   framework's own `FileOpenEx` does this internally, which is why *decrypted* ISOs worked.
2. **Scramble detection — must read the BITSTREAM, not `dvdcss_is_scrambled()`.** The
   right question is "are the VOB *sectors* actually scrambled (need decrypting)?", which
   `dvdcss_is_scrambled()` does **not** answer — it reports the disc's CSS *structure*, so
   it reads 1 for a **decrypted rip of a CSS disc** too (structure says CSS, sectors are
   plaintext). Trusting it cracked keys for already-decrypted ISOs (Atlantis: `scrambled=1
   (lib=1 bitstream=0)`). Correct signal: `image_is_scrambled()` reads VOB payload sectors
   raw and checks the clear PES `scrambling_control` bits. Its own bug had to be fixed
   first — it returned on the *first* PES, so one unscrambled PES made it miss a genuinely
   encrypted disc (FAIRYTOPIA read `bitstream=0`); it now scans and only concludes
   "plaintext" after finding none scrambled (returns 1 found / 0 plaintext / -1
   inconclusive). Gate = bitstream primary, `dvdcss_is_scrambled()` only as the `-1`
   fallback. So: encrypted disc → crack; decrypted rip or never-CSS → fast direct path.

`/tmp/dvdcss.log` logs both verdicts per mount (`scrambled=N (bitstream=B lib=L)`).
Physical discs were unaffected by all of this. **HW-verify** a genuinely encrypted ISO
still reads `bitstream=1` and cracks + plays, and a decrypted/unencrypted ISO reads
`bitstream=0` and takes the direct path with no crack. (If an encrypted ISO ever claims
the mount but still shows `CSS ENCRYPTED`, that is the separate `DVDCSS_METHOD`-on-a-file
question — per-title cracking on a file may need `DVDCSS_METHOD=title`.)

**Why the probe tests two things, not one.** `dvd_video_probe()` requires an
ISO9660 primary volume descriptor (`CD001` at sector 16) **and** a `VIDEO_TS`
directory entry in the root. The second half is what makes it safe: `CD001` alone
matches most of the optical-console library, including several systems MiSTer runs.

| disc | ISO9660? | root `VIDEO_TS`? | mounted |
|---|---|---|---|
| PlayStation, Saturn, Sega CD, Neo Geo CD, CD32/CDTV, ao486 | yes | no (`SYSTEM.CNF`, `IP.BIN`, …) | no |
| PC Engine CD / TurboGrafx-CD | no (custom, CD-DA + data) | — | no |
| 3DO | no (Opera FS) | — | no |
| CD-i game | no (CD-i disc label `CD-I `, same offsets) | no | no: `dvd_cdi_probe()` finds no MPEG |
| CD-i Digital Video (issue #205) | no (CD-i disc label) | no | **yes, via `dvd_cdi_probe()`**: label + a Form 2 MPEG pack sampled at ¼/½/¾ of the data span; mounts through the VCD sentinel |
| Video CD / SVCD | yes | no (`VCD/`, `MPEGAV/`) | **yes — via `dvd_vcd_probe()`, a second module; see below** |
| GameCube, Wii, Xbox | no (proprietary; XDVDFS starts at sector 32) | — | no |
| audio CD | READ(10) fails outright | — | no |
| DVD-Video, incl. DVD games and home-burned `VIDEO_TS` | yes | yes | **yes** |
| DVD-Audio | yes | usually yes (the Video zone) | yes — and correctly: a real player plays that zone too |

So no console disc can be mistaken for a movie, and that is worth keeping in mind
before relaxing either half of the test.

⚠ The probe scans at most the **first 8 sectors** of the root directory (16 KB,
several hundred entries). A `VIDEO_TS` sorting past that would be missed — but that
is a false *negative*: the disc is simply not auto-mounted, which is the safe
direction. A rejection is now logged to `/tmp/dvd_report.log` once per insertion, so
"I put a disc in and nothing happened" has a record; without it, "we rejected it"
and "we never saw it" look identical from outside.

**⚠ The cache directory must be created two levels deep, and the result checked.**
`mkdir()` creates one level, and `/media/fat/dvdcss` only exists if libdvdcss was
installed by our own `Scripts/install_dvdcss.sh` — `css_lib_names` also finds the
library in `/media/fat/linux/` or on the system path, and then the parent is
missing, `mkdir("/media/fat/dvdcss/cache")` fails `ENOENT`, and the return was not
checked. libdvdcss then does its own single-level `mkdir` on the same path, fails
identically, and **disables caching silently** — so every play re-extracts the
keys, which on a no-region drive or an image file means the full crack every time.
`setup_cache()` now creates both levels, proves the directory is writable (a
removable card can be mounted read-only after an unclean shutdown, which looks
identical from `mkdir` alone), unsets `DVDCSS_CACHE` rather than leaving it
pointing somewhere unusable, and logs which of those happened. It also logs the
entry count either side of key extraction, so `/tmp/dvd_css.log` distinguishes
"the cache is not being written" from "it is being written but not read back".

**CSS key cache — legal guardrail.** Recovered keys are cached at
`/media/fat/dvdcss/cache` (device-local, runtime-generated). Caching adds no legal
exposure beyond the decryption itself — it is the standard `DVDCSS_CACHE` behaviour VLC
et al. use, the keys are disc-specific and re-derivable from media the user owns, and the
cache is never handed to anyone. The one hard rule: **a populated key cache must never be
committed to the repo, bundled in a release, or uploaded** — *distributing* CSS keys is
the genuinely fraught act (cf. the AACS "09 F9" case). The cache lives on the SD card,
nowhere near the repo, so this holds by construction; keep it that way.

## A title key is asked for at a VOB START, never at the read position

**Field report 2026-09-17:** on a physical *Land Before Time* DVD, Prev/Next Chapter
froze the whole machine for a few minutes and then played the chapter. **Reproduced by
the maintainer on their own copy**, on a drive with no region set — the mount is slow
(the pre-crack), each chapter seek ~10 s, **and new key files appear in the dvdcss cache
as the seeks happen**. That last observation is the decisive one: it was cracking a title
key at every skip.

**Cause.** `dvd_css_read()` fired `DVDCSS_SEEK_KEY` on *any* discontinuity, at the
**arbitrary target LBA**:

```c
if (vi != cur_vob || (int)lba != css_pos) p_seek(css, (int)lba, DVDCSS_SEEK_KEY);
```

and its comment claimed that was "a fast cached lookup now". It is not.

★★ **libdvdcss matches its title cache on the EXACT start LBA — MEASURED, not recalled.**
In the shipped `libdvdcss.so.2` (1.6.0) `_dvdcss_title` is inlined into `dvdcss_seek`; the
lookup is a list walk followed by an **equality** test, not a range test:

```asm
8298:  mov  0x48(%r13),%rax   ; rax = dvdcss->p_titles
82b0:  cmp  (%rax),%ebx       ; p_next->i_startlba  vs  i_block
82b4:  mov  %rax,%rdx
82b7:  mov  0x10(%rax),%rax   ; p_title = p_title->p_next
82c0:  cmp  (%rdx),%ebx       ; p_title->i_startlba vs i_block
82c2:  je   8822              ; EQUAL -> hit: copy the 5-byte key, skip acquisition
82c8:  ...                    ; otherwise the file cache ("%.10x" of the block), then acquire
```

The struct offsets match `dvd_title_t` (`i_startlba` at 0, `p_next` at 0x10), and the
on-disk cache agrees — one file per block, **named `"%.10x"` of the block number**, which
is why the maintainer could watch it grow one entry per seek.

`crack_title_keys()` only ever primes `g_vobs[i].start`, so **every chapter start missed
and re-acquired**. With no drive region that is the full statistical crack, on the thread
that also serves the core's SD blocks — hence the machine freezing, not just the picture.
⚠ Linear playback never tripped it (`lba == css_pos` every sector), which is exactly why
it only ever showed on a seek and why it survived every hardware round until now.

**libdvdread is the oracle, and we were the deviation** (`dvd_repos/libdvdread`):
`initAllCSSKeys()` primes one key per VOB **file**, at the file's start — structurally
identical to `crack_title_keys()` — and `DVDReadBlocks()` re-keys **only when the file
changes**, always at `dvd_file->lb_start`, **never at the read offset**:

```c
  /* Hack, and it will still fail for multiple opens in a threaded app ! */
  if( dvd->css_title != dvd_file->css_title ) {
      dvd->css_title = dvd_file->css_title;
    if( dvd->isImageFile ) dvdinput_title( dvd->dev, (int)dvd_file->lb_start );
  }
```

★ So one key per VOB file is the whole stack's model, not something this fix introduces —
and it is already what uninterrupted linear playback here relied on. libdvdread is in fact
*coarser*: its loop only primes `VTS_NN_0.VOB` and `VTS_NN_1.VOB` before breaking, so it
uses one key for all five parts of a 4.7 GB VTS where we key each part.

⛔ **CORRECTED 2026-09-24 (issue #122): that "coarser" difference was NOT harmless, and
"one key per VOB file" is not libdvdread's model.** libdvdread opens `VTS_nn_1..9` as ONE
file keyed at part 1's start, so its model is one key per title-set *domain*. Keying each
part at its own start is what put `CSS ENCRYPTED` on physical *Hitch*; see the next section.

**Fix.** `if (vi != cur_vob)` → `SEEK_KEY` at `g_vobs[vi].start`, then a plain `NOFLAGS`
seek to the target. Any seek anywhere in a VOB is now free.

⛔ **Pre-cracking more blocks is the WRONG lever and was considered and rejected.** The
cache is keyed by exact block, so it would mean enumerating every block anyone might seek
to — chapter starts are knowable from the IFO, but scrub-release, D-pad seek, A-B repeat
loop-back, menu → resume jumps and the `S_NAV_SEEK` probe landing all go to arbitrary
blocks. It would fix B2/B3, *look* fixed, and leave the scrub bar exactly as broken. It
would also multiply mount time by the number of blocks primed.

⛔ **Deriving title keys from the disc key does not help either, and this is worth
recording because it sounds like it should.** That *is* libdvdcss's default method
(`DVDCSS_METHOD_KEY`: authenticate → `ReadDiscKey` → per title `ReadTitleKey` →
decrypt with the disc key), and when it works every key is instant. But the input it
needs — the *encrypted* title key — lives in the physical sector's CPR_MAI header, which
a normal `READ(10)` does not return; the only way to get it is the `ReadTitleKey` ioctl,
**which is precisely what an RPC-II drive with no region set refuses** (libdvdcss:
`ioctl ReadTitleKey failed (region mismatch?)` → `failed to decrypt the disc key, faulty
drive/kernel? cracking title keys instead`). So on the affected drives the disc key is
not the missing piece, and on unaffected drives there is nothing to fix. Setting the
drive region is what buys the fast path — see the tool below; this fix reduces **how
often** the slow path is taken, from every seek to once per VOB per disc, ever.

★ **Second, pre-existing defect found en route.** On a failed key seek the old code set a
*local* `decrypt = 0` for that read while still advancing `cur_vob`, so the **next**
sequential read re-entered with `decrypt = 1`, skipped the seek block entirely
(`lba == css_pos`), and decrypted with a key that had never been obtained — garbage for
the rest of the VOB instead of the intended raw-read fallback. The verdict is latched in
`key_ok` now.

**Gate: `main/tests/run_tests.sh --red`**, arms `[1]`–`[8]` of `dvd_css_test.cpp` plus
four mutations, each caught by its own assertion — `css-rekey-every-seek` (restores the
shipped behaviour: 17 keys acquired over 17 chapter skips), `css-key-at-read-lba`,
`css-key-verdict-not-latched`, and `css-never-keys`, the control that stops the fix
over-reaching into "never ask for a key at all". ★ The fake `p_seek` models libdvdcss's
cache the way it actually behaves — a `SEEK_KEY` at a block never asked for before *costs
an acquisition and is then cached* — so the test measures what the user experiences (keys
cracked), never a signal the fix names. ⚠ The test cannot be compiled against the true
pre-fix file (it resets `key_ok`, which did not exist), so the RED arm restores the
behaviour by mutation rather than checking the old file out of git; that is weaker than
the usual R0 arm and is called out in the test header.

✅ **HW-CONFIRMED 2026-09-17 on the reported disc** (maintainer, region-less drive):
*"no additional keys cached and the seeks are quick now"* — both halves of the claim, and
the first of them is a COUNT rather than an impression, which is what makes it evidence.

★ **The instrument is the cache directory, not a stopwatch.** After the mount's pre-crack
the count must not change again, however far you skip: `crack_title_keys()` primes all 23
of this disc's VOBs, and a key is now only ever requested at one of those blocks. Stronger
still, the filenames ARE the block number in hex, so every entry can be checked against
the VOB start list — an entry outside it is a key we should not have asked for.

⚠⚠ **The cache is PERSISTENT AND PER-DISC, so it must be cleared before each arm.** Every
chapter already visited is already cached, so a *pre-fix* build measures as fixed and the
test passes on both — the "step that never reached the state" failure, in a form that
looks like success. Remove only that disc's subdirectory (`rm -rf
/media/fat/dvdcss/cache/<disc>`), and expect the next mount to be slow on BOTH builds:
that is the 23-VOB pre-crack, not the bug.

⚠ **Not chapter 1.** Its cell starts at RBN 0, which IS `VTS_01_1.VOB`'s own start LBA
(614926), so it is primed at mount and even the broken build never cracks there. Chapters
2 and up are the test.

## A title set has ONE key, taken at part 1, and a bad key shows in the data (issue #122)

**Field report:** on physical *Hitch* and *Kung Fu Panda*, Next/Prev Chapter raised
`CSS ENCRYPTED` and muted the audio, while playback from the start was fine. It reproduces
on v0.6.1. Branch `fix/css-titleset-key`. ✅ **Reproduced and fixed on the rig 2026-09-24,
control arm first, on both discs** (the table is at the end of this section).

**Where it happens.** Only on the **crack path**, i.e. a drive with **no region set** (the
rig's drive: `drive is RPC-II with NO region set` in `/tmp/dvdcss.log`) or an encrypted
image. With a region set, the drive hands every key over, and both discs are clean.
Measured on a region-1 drive: all six Hitch VTS_01 VOBs return the one key
`c0:75:9c:a2:09`.

### The crack's 2000-block rule (Hitch)

libdvdcss `css.c` `CrackTitleKey()` scans forward from the key block, one sector at a time.
It stops at the first non-pack sector, at a read error, or **after 2000 blocks with no
scrambled sector**. In that last case it returns 0 ("no scrambled sectors found") and
`dvdcss_title()` **caches an all-zero key** as an "unencrypted title". `dvdcss_seek`
returns success, so `key_ok` reads 1. A zero key makes `dvdcss_read(DECRYPT)` a no-op, so
the scrambled sectors reach the core with their scrambling bits set.

MEASURED on Hitch (read raw from each VOB start, replaying the crack's exit rules):

| VOB | start | first 2000–2624 sectors | crack result |
|---|---|---|---|
| `VTS_01_1` | 239944 | 1010 scrambled, first at +1 | `c0:75:9c:a2:09` |
| `VTS_01_2` | 764231 | **0 scrambled in 2000** | **zero key** |
| `VTS_01_3` | 1288518 | **0 in 2000** | **zero key** |
| `VTS_01_4` | 1812805 | **0 in 2000** | **zero key** |
| `VTS_01_5` | 2337092 | **0 in 2000** | **zero key** |

Parts 2–5 are scrambled further in (a 32-point raw probe finds scrambled sectors across
all of them). `DVDCSS_METHOD=title` on the host writes a cache that matches the rig's
`/media/fat/dvdcss/cache/HITCH-2005042417492100-3c1dd3a3a9/` **byte for byte**. So
everything past the first ~1 GB of the feature was served scrambled. A chapter skip gets
there in a few presses; linear playback past ~25 min would too.

**Fix: key parts 2..9 at `VTS_nn_1`'s start.** This is libdvdread's model.
`initAllCSSKeys()` keys only `VTS_nn_0` and `VTS_nn_1`, and
`DVDOpenFile(DVD_READ_TITLE_VOBS)` reads parts 1..9 as one file keyed at
`dvd_file->lb_start`. Every other libdvdnav player has always done this. The pieces:
- `g_vobs[].key` holds the block a SEEK_KEY is issued at.
- `resolve_vob_keys()` fills it from the ISO9660 names.
- `crack_title_keys()` primes each distinct key block once. On Hitch that is 3 blocks
  instead of 7, which also removes four 2000-sector crack scans from the mount.
- `css_read_chunk()` re-keys only when the key block changes.

The rig's poisoned entries at the part-2..5 starts are simply never consulted again, so no
cache clean-up is needed. ⚠ An oddly named part (a name that is not `VTS_nn_k`, or a part
with no `VTS_nn_1` sibling) keeps its own start as before. It is counted in
`g_orphan_parts` and logged.

### A VOB too short to crack (Kung Fu Panda)

Panda's feature parts (VTS_10_1..5) all crack to the same correct key, so the Hitch
mechanism does not apply to it. The one failure is **`VTS_14_1.VOB`**: LBA 3187367, 169
sectors, 57 of them scrambled. **No crack succeeds from any block in it**. Tried at +0,
+1, +33, +83 and +133: "successful attempts 0/11". The crack returns -1, nothing is cached,
`key_ok = 0`, and the VOB is read raw. Because `css_detect` is sticky per mount, **one play
of that 169-sector clip latches `CSS ENCRYPTED` and the mute for the rest of the disc**,
even though the feature itself decrypts fine. The rig's Panda cache matches a host
`DVDCSS_METHOD=title` run exactly, and has no entry for 3187367.

Its true key, from a region-set drive, is `d6:eb:3b:13:a8`. That is **`VTS_14_0`'s key**,
and `VTS_14_0` cracks at once. Every other title set on both discs also has identical
`_0` / `_1` keys.

### The heal: noticed in the data, and proven before use

★ **A zero or missing key has an exact signature.** libdvdcss clears the scrambling bits
of every sector it decrypts, so a VOB sector that comes back with
`(s[0x14] & 0x30)` set was not decrypted. The test is the one `CrackTitleKey()` uses
itself: a pack start, `s[0x11]` not `BB/BE/BF`. It covers both the DECRYPT path (zero key)
and the raw fallback (no key). `css_read_chunk()` scans every VOB chunk it returns.

On the first such sector, `heal_key()` runs **once per key domain per session** and tries:
1. the title set's **other** key block (`VTS_nn_0` ↔ `VTS_nn_1`), which was primed at
   mount, so the lookup is cached and free;
2. a **fresh** key at the scrambled sector itself, whose crack starts inside scrambled data.

⛔ **A candidate is never trusted, only proven.** A wrong non-zero key also clears the
bits, and would turn a muted `CSS ENCRYPTED` into unmuted noise, which is strictly worse.
The proof is to decrypt a 64-sector window and count MPEG start codes (`00 00 01`) in the
decrypted part (0x80 onwards) of the sectors that were scrambled. MEASURED on Panda:

| window | scrambled sectors | right key | wrong key |
|---|---|---|---|
| `VTS_14_1` (mostly AC-3) | 57 | 18 | **0** |
| `VTS_10_3` mid-feature | 80 | 120 | **0** |
| `VTS_02_1` | 47 | 131 | **0** |

Random bytes give ~1e-4 per sector, so `HEAL_MIN_SC = 2` cannot be reached by chance. On
success, every extent of the domain is repointed at the proven block, so re-entry is a
cached lookup. On failure, the domain's own verdict is restored, and a key block that gave
no key is **not** asked again, because each SEEK_KEY there would re-run the failed crack on
the thread that feeds the core. The outcome is logged either way (`key: VOB @…`).

⚠ **Residual.** Heal state is per session: a poisoned domain is re-healed after each mount.
A sibling heal is free. A fresh-sector heal costs one crack per mount, on the read-ahead
worker, and the core rides it out on the ring. Not cured: a VOB that no candidate proves,
which stays a muted `CSS ENCRYPTED` as before.

**The real cure is a region.** With one set, none of this path runs (`set_dvd_region.sh`,
below).

**HW round (2026-09-24, rig drive with no region set).** Each disc ran on the installed
Main first, then on the fixed one:

| disc / arm | installed Main | fixed Main |
|---|---|---|
| Hitch: Next Chapter until the reads land at LBA 802723 (`vob@764231`) | `CSS ENCRYPTED`, blocky picture | clean. Parts 3 and 4 also clean; audio −40.9 dBFS RMS |
| Hitch: linear play from 738005 until the drive read position reached 807557 | — | clean, no key activity |
| Hitch: part-1 key zeroed in the rig cache | — | `key: … from block 239944 is zero; the title set's other key from block 158392 decrypts it`, clean |
| Panda: `Title VTS = 14` (the MPAA rating card) | `CSS ENCRYPTED`, `no title key for VOB @3187367` | `key: … missing; the title set's other key from block 3187180 decrypts it`, clean |

The fixed Main primes 61 key blocks for Hitch's 66 VOBs, and 41 for Panda's 45. No new
cache entries were written on either disc. ⚠ Separately, Hitch has **unreadable sectors
near LBA 248138** (sense 03/11/00, ~30 s each), which black out the first minute of
playback from the start. That is a read problem, unrelated to keys.

★ **Instrument:** linear reads are not in the seek log. The Main's read position is the
drive fd's offset in `/proc/<pid>/fdinfo`, because libdvdcss reads with lseek+read.

**Gates.** `main/tests/dvd_css_test.cpp` [15]–[19] model the measured libdvdcss behaviour:
the 2000-block zero key, the uncrackable VOB, and noise under a wrong key. They score
what reaches the core. `run_tests.sh --red` adds 7 mutations, each caught by its own arm:
- per-part keying;
- priming every extent;
- no heal;
- no sibling candidate;
- a heal retried on every read;
- a scan on the DECRYPT path only;
- a candidate taken unverified.

## Every VOB must be in the table (issue #112)

✅ **FIXED and HW-CONFIRMED 2026-09-19** (branch `fix/css-vob-table`). **Field report:**
the physical *OZ: The Great and Powerful* DVD (Blu-ray combo pack) showed green garbage
and `CSS ENCRYPTED` right after the language menu. The MakeMKV ISO of the same disc
played cleanly.

**Cause.** `g_vobs[]` held **64** entries, and `collect_vobs()` dropped the rest silently.
A VOB missing from the table makes `vob_index()` return −1, so `dvd_css_read()` treats its
sectors as filesystem data and reads them **raw**. The core then really does receive
scrambled sectors, which makes the banner a true positive. The disc lists **91** `.VOB`
entries because it files **one 7-part feature extent under 11 title sets** (VTS_08..18
all point at the same LBAs, which is also why `dvdbackup` "copies more than the disc
holds" on it). The sneak peeks in VTS_20, played right after the language menu, sorted
past entry 64. `/tmp/dvdcss.log` read `64 VOBs, 64 title keys`.

**Fix.**
- Collapse identical `{start, nsec}` entries: an alias is the same sectors under the same
  key, so it adds nothing. 91 entries become 21 on this disc.
- Size the table for a spec-maximum disc: 99 title sets × (menu + 9 parts) + VMG = 991
  VOBs, so `MAX_VOBS 1024` (8 KB).
- Log any drop, never truncate silently.

Gate: `main/tests/run_tests.sh --red`, arms [9]–[11]. Arm [9] is the disc's real 91-entry
layout. The shipped table (`css-vob-table-shipped`) fails it on VTS_20 and nowhere
earlier.

⛔ **Ruled out by measurement; do not re-derive.** The first theory was that the title
key was taken inside the protection zone at the feature VOB's start, giving a zero key
(libdvdcss's cracker gives up on unencrypted or non-pack blocks and reports an
"unencrypted title"). But the cached feature key is non-zero (`c1:62:e1:44:3e`), and it
came out identical from all 7 part starts. And sectors decrypted through libdvdcss with a
key taken **at the VOB start** are **byte-identical** to the MakeMKV ISO, at cell 0 and
mid-film. Keying at the VOB start is correct here.

★ **The measurement recipe (reusable).**
1. Compare `/tmp/dvdcss.log`'s VOB count with the disc's `.VOB` entry count.
2. Read the per-disc key files under `/media/fat/dvdcss/cache/<disc>/` (file name = the
   key block in hex; content `00:00:00:00:00` = a zero key).
3. Decrypt a few hundred sectors on the MiSTer with python `ctypes` against the installed
   `libdvdcss.so.2`, pointing `DVDCSS_CACHE` at that cache, and `cmp` them against a
   known-good rip.

✅ **FIXED 2026-09-19, HW-CONFIRMED: the protection zone is never read.** On this disc, sectors from
about RBN 2000 of `VTS_08_1.VOB` are deliberately unreadable: each read returns
`03/11/00` after roughly 30 s of drive retries, with the Main blocked in state D. MakeMKV
fills them with `0xEF`, so an ISO never hangs. No real PGC cell starts before RBN 4112.
VTS_08's PGCN 1 is malformed: 72 cells, `cell_playback_offset = 0`, and 12 pre / 9 post
commands.
- **Disc Menus off:** Auto picks VTS_08 PGCN 1, and `S_PGC_CELLCHK` sends a cell-less
  title PGC to the `S_FINAL2` linear whole-VTS fallback, which streams from RBN 0 into the
  zone.
- **Disc Menus on:** the stub's own PRE bounces to a menu (`CallSS VMGM pgc 2`), yet it
  was still seen once (2026-09-19) by a road not yet identified.

**Fix (reader, not the Main):** Auto no longer falls to the linear whole-VTS stream
while another PGC exists, and it now plays the LONGEST PGC rather than PGCN 1. See
`docs/dvd_nav.md`. HW: the seek log goes straight from the IFO to RBN 4112, with zero
drive I/O errors.

★ **The diagnostic that traced it is kept:** `/tmp/dvd_seek.log`, every non-sequential
read logged BEFORE it is issued, armed by the HIL flag file (`/media/fat/dvd_hil`). When
the Main blocks in state D, screenshots and telemetry freeze with it, so this is the only
record of how the core got there.

## Every read window comes back full (2026-09-24, branch `feature/disc-readahead`)

**Status: host-proven RED/GREEN (`main/tests/run_tests.sh --red`, arms [8], [12] and [13],
plus three mutations each caught by its own arm), and ✅ REPRODUCED AND FIXED ON THE RIG
2026-09-24 with a physical *The Matrix Reloaded* Disc 1.**

★★ **On that disc the stale sectors land EXACTLY ON THE LAYER BREAK.** Measured on the
pressing (READ DVD STRUCTURE, and the disc's own ISO9660 directory):
- layer 0 ends at LBA 1,930,143;
- `VTS_01_5.VOB` starts at LBA 1,930,144;
- so does the 706-sector bridge cell 20 of the feature (RBN 1,926,105).

The authoring put the VOB boundary on the layer boundary, so the stale-sector defect fires
at the moment users see the layer change. That is very likely the reported "layer
transition hitch". Same script on both Mains (chapter 20, 22 fast-forward taps to land ~22 s
before the break, play through it):
- **Control (`main`):** the seek trace shows `read 1930146+8 vob@1930144 rbn 2`, a
  non-sequential read AT the break. The window before it was clamped at LBA 1,930,143,
  so Main served LBAs 1,930,144 and 1,930,145 from the previous window. Those are the
  bridge cell's NAV pack and first data pack, about 4 KB of already-played stream
  handed to the decoder at the layer change.
- **Fix:** no discontinuity at the break. The read runs straight into `VTS_01_5.VOB`.
- ⚠ The core's telemetry reads identically in both arms (0 audio re-arms, 0 picture
  stalls, VBUF minimum 32 × 8 KB). It cannot see four stale kilobytes, so the seek trace
  is the instrument here. The visible or audible effect of those bytes was not captured.
- ⚠ A rip of the same disc starts its title data 3,695 sectors earlier than the pressing
  (LBA 344 against 4039). RBNs agree, but LBAs taken from the rip do not, so read the
  disc's own directory before aiming a test at an LBA.

**The defect.** Main's `readA`/`readB` (integration steps 8/9) call
`dvd_css_read(buffer[disk], lba, buf_n)`, and on ANY positive return they set
`buffer_lba = lba`. The hit test then serves all `buf_n` (8) sectors of that window. But
`dvd_css_read` clamped every read at a VOB end, because one libdvdcss read must not span two
title keys, and returned **short**. Slots `[n..7]` of the window still held the *previous*
window's sectors, and the core received them as if they were the requested ones.

**Why it hit ordinary playback, not just seeks.** A title set's VOB parts are contiguous, and
each full part is 1,073,739,776 bytes = **524,287 sectors**, an odd number. An 8-sector window
therefore almost never lines up with a part boundary. Every linear crossing of a 1 GB
`VTS_xx_N.VOB` boundary (every 15–25 minutes of film) fed the decoder up to 7 stale sectors,
about 14 KB of already-played stream. That produces a visible and audible glitch, which is
easily mistaken for a dual-layer transition.

**Scope.** Physical discs and encrypted `.iso` images, which are served by `dvd_css_read`.
Decrypted `.iso` files use stock Main's file path, which never returns short, and are
unaffected. VCD and CD-DA already honoured the full-window contract.

**The fix.** `dvd_css_read()` is now a loop over `css_read_chunk()`, which is the old body,
unchanged:
- Each chunk stays inside one key domain.
- A read that crosses a VOB end continues into the next VOB, keyed at *that* VOB's start by
  the existing `vi != cur_vob` path. The "key at the VOB start, never at the read position"
  rule above is untouched; arm [12] asserts it for the straddling window.
- A sector that cannot be read is zero-filled. That leaves a hole, never a stale sector.
- A failure on the *first* sector still returns −1, so Main retries the window instead of
  caching a hole at its head.

**Slow-read trace (always on).** Any `dvd_css_read` call that takes more than 100 ms is logged
to `/tmp/dvdcss.log` with its LBA, VOB-relative RBN and chunk count. It is rate-limited to
200 lines. This is the instrument for the "hitch at the layer change" reports: it shows
whether the stall is the drive, where on the disc it happened, and whether it lines up with
the layer-0 end or with a VOB boundary. The layer break itself is logged once per mount, from
READ DVD STRUCTURE format 0: `layers: 2, opposite track path, layer 0 ends at LBA … (layer 1
from …)`.

## A plain .iso behind the ring (2026-11-01, ✅ HIL A/B on the rig, MERGED PR #184)

**Why.** The read-ahead below was built for drives, but it named network shares as its job
and plain images never reached it: `dvd_css_open_image()` returned 0 for anything not
scrambled, so the commonest setup of all, a decrypted `.iso` on a NAS, stayed on the
framework's synchronous direct path. A stall blocked the poll thread, then the core.

**What.** `dvd_css_open_image()` now claims every `.iso` it can open. A scrambled one stays on
libdvdcss. Anything else (`open_plain_image()`: decrypted rip, never-CSS, no libdvdcss,
`dvdcss_open` failed, no VIDEO_TS) is the file on the existing raw path, with a `pread64`
`raw_rd` (`file_read`) replacing SG_IO, and `dvd_css_close()` restoring it. That one seam
brings the ring, `css_src_read`'s full-window contract, slow-read logging and the IFO/BUP
mirror, with no new read path. `0` now means only "could not open it": the direct path remains
the fallback.

**Rejected:**
- A separate source and a new `SD_TYPE`: another integration step for each anchor to break,
  for the same behaviour.
- Claiming only when the file is on a network filesystem: the ring costs an SD card nothing
  measurable (no late, no ring-dry over 45 s), and two paths for one format is more to test.

**A surprise worth keeping: it fixes read-only shares for `.iso`.** The direct path opens
`O_RDWR|O_SYNC` (`docs/roadmap.md` "EACCES"); this one opens `O_RDONLY`.

**Measured (rig, MiB 7 GB over CIFS, same core, control = the Main without this):**

| | Control | With the ring |
|---|---|---|
| CIFS dropped 20 s (`iptables`, port 445) | Main frozen 13.5 s, 12.1 s of silence, 728 lates | no gap, no silence, 0 lates; `slow read 1721704+8: 13954 ms` |
| Read-only bind mount | black, 0 pictures | plays, 24 fps, 0 lates |
| Buffer refill after a chapter skip (median of ~5) | 1.25 s | 1.0-1.25 s |

Also on the ring, no control needed: SD card 45 s, 0 lates, no slow reads, no ring-dry;
`hil_suite` 14/14 PASS (Mad Dog's arms on time, no freeze, no silence); `sstate_stress` on MiB 8
loads, 0 fails.

⚠ **A stall under ~5 s proves nothing on this rig.** CIFS `rsize=4194304` gives the kernel its
own read-ahead, and a 5 s drop showed nothing on the control either. An A/B needs a longer one.

### What the ring costs a jump (2026-11-01, ✅ HIL A/B on the rig, MERGED PR #186)

PR #184's A/B measured a chapter skip on a film, which did not move. The v0.10.0 smoke test
then found what it had missed: on an interactive disc, where every move is a jump, the ring
doubled the time from a jump to video, while every `hil_suite` check stayed green. Two causes,
neither in the ring's logic:

1. **The kernel's read-ahead on top of ours.** A disc jumping every ~2 s never fills the ring,
   so the worker is always reading, and a CIFS mount (`rsize` 4 MB) is always mid-transfer on
   data the jump has just made useless. `open_plain_image()` now sets `POSIX_FADV_RANDOM`.
   Plain images only: a drive and libdvdcss do not go through this file descriptor.
2. **The worker on the poll thread's core.** `main()` pins itself to CPU 1 and the thread
   inherited that, but the poll loop never sleeps, so a finished read waited for a turn while
   CPU 0 sat idle. The worker now moves itself to CPU 0, as the stock offload thread does.
   This one applies to every ring source: drive, encrypted image and plain image.

**Measured (rig, CIFS, same `.rbf`, 3 runs per arm except where noted, NAS idle):**

| | No ring | Ring | Ring + 1 (2 runs) | Ring + 1 + 2 |
|---|---|---|---|---|
| Dragon's Lair 20th, median jump | 0.11-0.12 s | 0.25-0.29 s | 0.18-0.20 s | 0.16 s |
| Dragon's Lair 20th, worst jump | 0.17-0.32 s | 0.45-0.48 s | 0.32-0.46 s | 0.31-0.35 s |
| Weakest Link, median jump | 0.06 s | 0.14 s | 0.13-0.14 s | 0.08-0.09 s |
| Weakest Link, worst jump | 0.23-0.27 s | 0.39-0.50 s | 0.35-0.39 s | 0.21-0.36 s |
| Dragon's Lair lates per run | 252-368 | 445-533 | 284-304 | 221-394 |
| Weakest Link answers with no write | 0 | 1-3 | 0 | 0 |

The 20 s CIFS drop stays clean with both (0 lates, no gap). **Accepted, by the maintainer's
decision:** 20-40 ms per jump remain against no ring, the price of surviving a stall, most
likely the in-flight burst a jump must finish before its own read starts. Not pursued:
the fix would be cancelling a read, or dropping `RA_BURST`, which costs every other read.

⚠ **An open question, not a measured fact:** one Dragon's Lair run on the unfixed ring, with
`nav_offline --jobs 8` loading the same NAS, starved through a 2 s cell (28 lates, buffer near
empty) so its window's NAV pack arrived after the window opened; the window armed only by the
~1 s fallback, at the cell's end, and the move was lost. It did not recur in 4 idle runs on
that Main. So a heavily loaded share can still cost a move; the ring cannot help a share that
delivers below the video rate just after a jump, when it is empty.
Under the same load the fixed Main played 3 runs with no wrong move (113 right, lates 228-290,
median jump 0.26-0.32 s). That is a small sample, so the question stays open.

**Instrument:** `tools/hil_jumps.py`, on any two `hil_suite` output directories. The suite's
checks score where a jump lands, not how long it took.

**Known limitations:**
- `.iso` only: `.VOB`, `.mpg` and a VCD's `.bin` as plain files stay on the direct path, read-write
  and unbuffered. Nobody has asked; the same seam would take them.
- The custom Main only. Stock Main never runs this.
- A stall longer than the ring (~25 s at the DVD maximum rate, longer at real rates) still reaches
  the core, as `readahead: ring ran dry`.
- Closing the source waits for a read in flight (`dvd_ra_stop`), so a mount or eject during a dead
  share blocks until that read returns. The direct path blocked there too.
- The no-libdvdcss arm is host-tested only (`dvd_css_test` [30]); the rig has libdvdcss.

**Gates:** `main/tests/run_tests.sh --red` (`dvd_css_test` [30]-[36]; `iso-*` mutations).

A jump just past a full ring's head (fixed before v0.10.0 shipped). `classify_hit()` treats
a request up to `RA_SLACK` past the head, or a window straddling it, as "on its way" and
does not retarget. But only a served request frees room, and a full ring parks the worker
until room is freed, so the two waited for each other for ever. The core's read stayed in
flight, so `jump_go` could not fire and Menu and Title did nothing, though the VM did move.
The window is about 264 sectors at about the ring's 32 MB ahead of the consumer, so a forward
jump of that length can land in it. Field report: Ultimate T2, Next ~5.8 s into the DTS logo
clip (VTS 3), whose second program is a 4-sector cell at sector 19918. It looked like a
gamepad problem because the maintainer's press landed there every time and scripted presses
never did; a press sweep found the window, and the gamepad was cleared with presses at other
times. A/B, same core: ring Main froze 3/3 in the window, pre-ring Main 0/4, v0.9.1 0/8, fix 0/8.
The request itself now frees everything further behind than `RA_BEHIND`. Physical discs and
encrypted images have had this since the ring landed in v0.8.0; PR #184 added plain `.iso`.
Gate: `main/tests` readahead `[11]`, mutation `ra-full-ring-deadlock`. No rig check of a
physical disc or encrypted image yet.

## Read-ahead: a RAM ring between the drive and the core (2026-09-24, branch `feature/disc-readahead`)

**Status: host-proven (`main/tests/dvd_readahead_test.cpp`, 8 arms; 7 RED mutations,
each caught by its own arm), and ✅ RUN ON THE RIG 2026-09-24 (physical *Matrix Reloaded*,
same script as the control arm): the feature plays, chapter skips and fast-forward land
as before, the break is crossed with no discontinuity, and the layer log reads
`layers: 2, opposite track path, layer 0 ends at LBA 1930143`.**

★★ **THE JOSTLE TEST — THE REAL-WORLD CASE, run by the maintainer 2026-09-24 on a second
dual-layer film** (7906 MB, 19 VOBs, layer 0 ending at LBA 2,041,391). The same mid-film
scene was played on both Mains while the drive was physically jostled to knock it off
track. **The previous Main showed a noticeable pause before playback resumed. With the
read-ahead, the drive could be heard re-seeking and the film did not stop.** The new
Main's own log recorded what it absorbed:

```
slow read 496651+32: 1612 ms (vob@183343 rbn 313308, 1 chunk)
slow read 508003+8:   663 ms (vob@183343 rbn 324660, 1 chunk)
```

There was no `ring ran dry` line, so the core never waited. A 1.6 s drive stall is well
past the ~0.6 s of audio the core holds, so without the ring it reached the screen and the
speakers, as the maintainer saw.

**Audio CD unregressed** (same rig and day, a 12-track music CD, control Main first,
identical script). Both Mains: `TR 1/12` playing at mount, a track skip to `TR 2/12`,
and three fast-forward taps landing at 0:00:42–0:00:43. Level measured off the capture
card (PipeWire audio only) was **−21.1/−21.1 dBFS on the control, −21.3/−20.9 on the
read-ahead**. Eject then opened the tray (`CDROM_DRIVE_STATUS = 2`, TRAY_OPEN).
**VCD unregressed** (same rig and day, a 57-minute VCD, control Main first, identical
script, Display pressed so the status line stays up). Both Mains: native 240p, about 30
pictures/s (+90/+98 per 3 s sample, the spread being ssh sampling jitter), 0 audio
re-arms, level −42/−36 dBFS against −44/−35. Next-chapter is a no-op on a linear VCD in
both. Three fast-forward taps moved 0:00:44→0:01:25 on the control and 0:00:45→0:01:26
on the read-ahead. Eject opened the tray (`CDROM_DRIVE_STATUS = 2`).

**What the rig's drive actually does at the layer change: nothing measurable.** There was
no slow read (≥100 ms) anywhere near LBA 1,930,144, in either arm, and the control arm's
telemetry stayed clean without the ring. So on this drive the ring is insurance, not the
fix. The slow reads it did absorb were 100–313 ms each, at the mount and right after
seeks (drive spin-up). Other drives, scratched discs and network shares remain its job.

**Why.** Users report a hitch on physical discs and attribute it to the dual-layer
change. Whatever the cause, the shape made any source stall reach the core:
- Main served each 16 KB window synchronously on its only thread.
- The core's own cushion is short. The 32 KB audio ring backpressures the shared
  demux, so it caps the audio lead at ~0.58 s at 448 kbps AC-3, ~1.1 s at 192 kbps
  and ~0.2 s for LPCM. The VBUF holds ~1–1.6 s of video.
- Audio therefore runs out first. On an underrun `dvd_audio_decode` holds its last
  sample (a click at the stop and at the resume), and afterwards audio can sit
  50–300 ms late until the next seek, because catch-up only enters at 300 ms late.
- The same thread also runs the OSD, input and telemetry, so those froze with it.

**Shape** (`main/support/dvd/dvd_readahead.{h,cpp}`):
- One worker thread owns the source: libdvdcss or the raw drive fd for DVD-Video,
  the image for an encrypted `.iso`, the CD-DA or VCD drive fd.
- It keeps a ring of 16,384 sectors (32 MB, ~25 s at the 10.08 Mbps DVD maximum)
  filled ahead of the core, in 32-sector bursts.
- The poll thread only copies out of the ring. A request the ring cannot serve yet
  is deferred, not waited for: integration step 49 leaves it un-acked, and it is
  served on a later poll pass.
- Source I/O is done outside the lock, so the poll thread only ever contends for a
  memcpy.

**Seeks** (chapter skip, scrub, menu → title, the IFO reads of a PGC jump). A request
that is not in the ring, and not within 256 sectors ahead of the fill, retargets
the worker:
- The ring is emptied at the new LBA and `gen` is bumped.
- The burst already in flight for the old position has to finish first, since a
  drive command cannot be cancelled. Its data is then dropped by the `gen` check.
- The first burst at the new LBA is 8 sectors, the same as stock Main's window. The ring
  refills behind it. What a seek still costs: "What the ring costs a jump".
- ⚠ If that in-flight burst is stuck on a bad sector, the seek waits for it. The
  retry loop re-checks `gen` between attempts, so only the one read already in
  progress is waited out.

**Errors.**
- A failed burst is retried one sector at a time, because a raw `READ(10)` fails the
  whole command for one bad sector.
- A sector that keeps failing becomes a zero-filled hole. Playback continues from the
  ring meanwhile, so an `sr` retry costs buffer rather than a frozen machine.

**Eject, and the drive probe.**
- Teardown order is unchanged and still correct. The Eject button and a removed disc
  both unmount, then `dvd_css_close()`/`dvd_vcd_close()`, which stop and JOIN the
  worker before closing its handles. Only then does `CDROMEJECT` run, so the kernel
  never sees a busy device. The join waits out at most the one read in flight,
  because the retry loop re-checks for a stop between attempts.
- ⚠ **`dvd_phys_tick()`'s once-a-second readiness probe used to run between reads, on
  the same thread. Now it can collide with the worker.** A drive serialises commands,
  so a probe issued mid-read queues behind a layer refocus or a scratch retry. It
  then blocks the poll thread, which is the one serving the core FROM the ring, and
  the stall the ring absorbed would come straight back. So the probe skips while the
  worker is inside a read of the disc we mounted (`dvd_ra_source_busy()`,
  `dvd_phys_test` [13] plus mutation `phys-probes-busy-drive`).
- ⚠ **The first cut noticed the drive's OWN eject button ~8 s late** (maintainer
  report: pressing the drive's button "rode through the buffer" before the idle
  logo; the keyboard Eject was fine). With the tray open every read fails in ~90 ms
  (measured on the rig), and the worker retried each sector 4 times back to back.
  That kept the drive ~80 % busy, and a skipped probe also spent its whole 1–2 s scan
  slot. The log showed 19 sectors zero-filled before the probe got in, while the
  ring played on.
- **Fix, two halves:**
  - The worker leaves a 100 ms idle gap before every retry of a failed read
    (`dvd_readahead_test` [9]: idle within 300 ms of the tray opening; mutation
    `ra-retry-without-gap`).
  - A probe skipped for a busy drive no longer spends its scan slot: it retries on
    the next poll pass (`dvd_phys_test` [14]; mutation `phys-skip-spends-slot`).
  - A genuine scratch pays one 100 ms gap per retry, and the ring covers it.
  - ✅ **MEASURED ON THE RIG (2026-09-24, *Avatar*, control first).** The drive's
    button was reproduced from a separate process with SCSI START STOP UNIT (after
    PREVENT ALLOW MEDIUM REMOVAL = allow). That bypasses the kernel's single-opener
    check, as the physical button does. Each run played 25 s to fill the ring, then
    timed until the Main logged `disc removed while playing it`. The tray itself took
    3.6 s to open in both arms. From the tray being open:

    | arm | eject noticed | sectors zero-filled meanwhile |
    |---|---|---|
    | previous build | 5.2 s | 12 |
    | this fix | **1.3 s** | 2 |

    ⚠ This drive cannot CLOSE its tray by command (START STOP UNIT LoEj+Start is
    refused 05/24/00; `CDROMCLOSETRAY` gives EIO), so each arm needs a hand at the
    tray.

**libdvdcss's handle outlived the Main, and that is what blocked Eject (fixed
2026-09-24; pre-existing, not caused by the read-ahead).**
- libdvdcss opens the drive or image itself with plain `O_RDONLY`, with no
  `O_CLOEXEC`. A core switch re-execs the Main without closing the session, so every
  DVD session left one inheritable handle to the drive in every later Main.
- `cdrom_ioctl_eject()` refuses unless the ejecting fd is the last open handle, so the
  Eject button's tray half failed with EBUSY.
- MEASURED on the rig: after four DVD sessions, the running Main held four
  `O_RDONLY|O_LARGEFILE` handles (fdinfo flags `0400000`) to `/dev/sr1` that no code
  of ours opened. Every open of ours carries `O_CLOEXEC` or `O_NONBLOCK`.
- This is very probably also the "days of uptime" EBUSY that commit `ad257e3`
  attributed to USB re-enumeration: the stale `/dev/sr0 (deleted)` handles found then
  carry the same flags.
- **Fix:** `mark_cloexec_to()` marks every descriptor pointing at the opened
  device/image close-on-exec, right after `dvdcss_open()`. Because it matches by path,
  it also marks handles ALREADY leaked into the running Main's lineage, so the machine
  heals at the next core switch with no reboot.
- MEASURED: session 1 on the new Main had 5 `/dev/sr1` handles, all now `02400000`.
  After one core switch there was exactly 1 (ours). Eject logged
  `eject: tray opened on /dev/sr1`, and the drive reports `CDROM_DRIVE_STATUS = TRAY_OPEN`.
- Gate: `dvd_css_test` [14] plus mutation `css-lib-fd-inherited`.
- ⚠ Two eject log lines per press were seen (`optical disc unmounted`, then `image
  unmounted`) on both Mains. The second is harmless on an empty slot; not investigated.

**Instruments** (`/tmp/dvdcss.log`):
- `slow read …`: the source took over 100 ms. This is now measured in the worker, so
  it marks drive stalls whether or not they reached the core.
- `readahead: ring ran dry: the core waited N ms at LBA …`: a stall that DID reach
  the core. No such line during a reported hitch means the hitch is not data
  delivery. It is logged only after `RA_STEADY` (64) windows have streamed since
  the last (re)target. The first rig run logged it twice during the mount's
  scattered IFO reads, which are cold-start waits, not stalls (`dvd_readahead_test`
  [8], mutation `ra-logs-warmup`).

**Not covered yet.**
- Decrypted `.iso` files use stock Main's file path, not these hooks (phase 2b).
- Nothing yet softens an underrun that does reach the core: the de-click and a
  faster audio re-sync after an underrun (phase 3, RTL).
- DDR3 contention from a full-speed refill after a seek is unmeasured. Check the
  `lates`/`drops` telemetry on the rig.

## An unreadable IFO sector is served from its .BUP (audit item 8, 2026-10-06, ✅ MERGED PR #163)

**Status:** ✅ HW-CONFIRMED 2026-10-06 on a physical disc (below), and host-proven:
`main/tests/run_tests.sh --red` arms [21]–[29], 10 mutations each caught by its own arm.

**HW (2026-10-06, rig, physical THE_FORCE_AWAKENS, a dual-layer Disney disc, build
`DVD_bupfallback_20261006_1604.rbf` + this branch's Main, Disc Menus Off):**
- **Baseline, no faults:** `CH 2/51`, 2:17:57, flags `000`.
- **All 43 sectors of `VTS_05_0.IFO` (the feature) listed in `dvd_fault_lbas`:**
  `ifo: VTS_05_0.IFO sector 0 unreadable -- served from VTS_05_0.BUP`. The HUD is identical
  (`CH 2/51`, 2:17:57) and the flags are `000`, so the core never saw the hole. Every IFO
  sector was faulted, so the 51-chapter table could only have come from the BUP. The seek
  trace shows the single jump to `4011684` and then a sequential walk.
- **IFO sector 0 *and* its BUP twin listed:**
  1. `unreadable in BOTH`, and the read-ahead zero-fills 139309.
  2. The core's header gate tries the BUP; 4011684 is zero-filled.
  3. It reverts; 139309 is zero-filled again.
  4. Linear playback, 0:00:00, no chapters, as before the feature.
  5. `ifo_nogood=1`, and `dvd_report.log` says `an IFO header bad and no good .BUP -- parsed
     as is`.

  The two layers compose as designed.
- **Found in passing:** this pressing has REAL unreadable sectors. Sector 0 of the BUPs of
  VTS_02, VTS_06 and VTS_07 returns EIO from `/dev/sr0` (fast, not a 30 s timeout), while
  every IFO reads. Whether that is wear or Disney's structure protection is unknown. Either
  way it is the "one copy readable" case the mirror exists for. Here the IFOs are the good
  copies, so playback never touches the bad ones.


Every IFO has a byte-identical backup (`VIDEO_TS.BUP`, `VTS_nn_0.BUP`), written after the
title set's VOBs, on the other side of the disc from the IFO, so one scratch rarely takes
both. libdvdread re-opens the BUP when an IFO will not parse. The Main knows more than
libdvdread: it knows *the read failed*, and which sector. So:

- **Pair table.** `enumerate_vobs()` also records each IFO/BUP extent pair in `g_ifo[100]`:
  the VMG plus the spec's 99 title sets, any case, `;1` tolerated. A pair whose lengths
  differ, or whose two names alias one LBA, is logged and **not** mirrored, because the
  offset arithmetic would be wrong.
- **Walk on failure.** When a read touching a pair fails, `css_src_read` walks it a sector at
  a time. A bad sector is served from **the same offset of its twin**, IFO→BUP or BUP→IFO,
  and a `css_log` line says so once per pair.
- **Remembered for the mount** (`g_mir`, 256 entries):
  - A mirrored sector reads its twin first from then on, and windows stop short of it
    (`mir_clamp`), so the drive never goes back to it.
  - A sector dead on **both** sides is recorded on both sides and returns at once. Without
    that, the fabric's header gate (IFO → BUP → revert to IFO, `docs/dvd_nav.md`) would put
    the drive through each bad copy again: up to six slow reads, each with the read-ahead's
    retries.
  - A full table just re-probes, and logs that it did.
- **Unchanged cases.** VOB sectors never take part. A both-dead sector behaves exactly as
  before: the head of a window fails (the read-ahead retries it, then zero-fills), and a
  later sector zero-fills the tail.
- **No-libdvdcss drive.** It enumerates too now, because `css_raw_read` and `src_chunk`
  dispatch through a `raw_rd` seam, so an unencrypted disc on a Main without libdvdcss
  mirrors as well. ⚠ That path now issues READ(10)s at mount (the ISO9660 walk) that it
  never issued before. It is host-tested only (arm [29]) and has not been run on a real
  drive without libdvdcss.
- **Not reached by this layer:** a plain decrypted `.iso` takes stock Main's file path, so
  this layer never sees it. That case is the fabric gate's.

**Census** (`tools/bup_scan.py`): of 12,403 IFO/BUP pairs, none differ in length. 30 differ
in content, all on copy-protected or interactive discs (BUPs with a deliberately bad magic).
Their IFOs read fine, and the mirror only acts when an IFO sector does **not** read. In the
worst case it would hand over a protected BUP's sector where the alternative was a hole of
zeros.

**HIL fault hook**, never active on a normal install. With `/media/fat/dvd_hil` present,
`/media/fat/dvd_fault_lbas` (decimal LBAs, whitespace-separated, at most 64) is read at
mount, and any command covering a listed LBA fails as a drive error would. This proves the
mirror on a sound disc:
- list IFO sectors → the log line, and telemetry flags 000;
- list an IFO sector **and** its BUP twin → `ifo_nogood` and the old behaviour.

## Drive compatibility: the tray lock, the eject fallback, the identity line (2026-10-13/14, PR #177)

**Status:** ✅ MERGED PR #177. ✅ The reporter confirmed eject works on the original
slot-loading IDE drive + USB adapter (2026-10-14). Host-gated by `main/tests/run_tests.sh
--red` (`dvd_phys_test` [15]/[16]).
✅ **HW, two rigs, A/B vs the shipped v0.9.1 Main:**
- **Second rig (LG GUD1N behind an Initio INIC-1618L bridge, v0.9.1 core), 2026-10-14.**
  This is the reporter's case. udev's eject-request handling was paused
  (`udevadm control --stop-exec-queue`) so that, like a drive that cannot report eject
  requests, a button press got no answer. The drive was locked the way udev locks it.
  - **v0.9.1 Main:** the drive reported Lock State 1 during playback, and the drive's button
    did nothing (the maintainer pressed it).
  - **This branch:** the Main released the lock 6–8 s after the udev-style lock was applied,
    because this drive's slow readiness check had backed the scan off to 10 s. The button then
    opened the tray and the core went to idle (`disc removed while playing it`).
- **First rig (Dell DW316), 2026-10-13, the eject fallback.** With `sleep 120 < /dev/sr0`
  holding the drive during playback:
  - **Installed Main:** logged `tray would not open (errno 16)`, and the tray stayed shut.
  - **This branch:** logged `CDROMEJECT refused (errno 16)`, then
    `held open by pid ... (sleep), 1 handle(s)`, then `tray opened ... (direct SCSI eject)`,
    and the tray opened.
- Both identity lines were correct, for example `HL-DT-ST DVDRAM GUD1N rev 1.01, USB
  13fd:0840 "External" at 480 Mb/s, can open tray 1, can lock 1`.

**Field report:** a slot-loading IDE drive on a USB adapter could not be ejected once the core
was loaded, neither with the core's Eject nor with the drive's own button. No logs. Rather
than chase one drive, this removes three assumptions that held only because the rig's drive
happened to satisfy them. All three live in `main/support/dvd/dvd_phys.cpp`, so there is no
new `apply_integration.py` step.

### 1. udev locks the tray on every insertion, and only some drives can get past it

Two things lock the tray. The first one written down here was the minor one.

- **udev (what actually locks it on MiSTer).** The stock `/lib/udev/rules.d/60-cdrom_id.rules`
  (systemd 243 on the MiSTer image) runs `cdrom_id --lock-media` on every media change.
  `media_lock()` in `cdrom_id.c` first clears the kernel's `CDO_LOCK` ("disable the kernel's
  lock logic"), then locks the tray itself with `CDROM_LOCKDOOR(1)`. The rule says this is
  "to enable eject request events". A locked drive turns a button press into an eject
  REQUEST (GET EVENT STATUS NOTIFICATION, `/sys/block/srN/events` = `eject_request`), and
  the same rule answers it with `cdrom_id --eject-media`, which unlocks and sends START STOP
  UNIT LoEj. **A drive or bridge that does not report eject requests therefore has a dead
  button for as long as a disc is in it, on any core.** udev's lock outlives every handle,
  because `CDROM_LOCKDOOR(1)` sets `keeplocked` and `cdrom_release()` then leaves the tray
  locked.
- **The kernel.** `open_for_data()` in `drivers/cdrom/cdrom.c` (v5.15, the rig's
  `5.15.1-MiSTer`) sends PREVENT on any open without `O_NONBLOCK` while `CDO_LOCK` is set,
  which `register_cdrom()` takes from `dev.cdrom.lock` (default 1). libdvdcss, the raw
  fallback and the VCD source all open that way. Once udev has run on a drive this never
  fires, because udev cleared the flag (`.201` read options `0x5` before our Main ever ran
  there). It still applies to a system without the rule.

⚠ **Correction:** the first draft of this section said the first rig's Dell button worked
mid-play because "the drive ignores PREVENT". That was never measured. Both rigs run the same
udev rule and both drives report `eject_request`, so udev most likely answered the press. The
read-ahead's idle gaps (`dvd_readahead.cpp`) were tuned against that same path.

**Fix:** `drive_never_lock()` sends `CDROM_CLEAR_OPTIONS(CDO_LOCK)` (a flag write, no I/O) and
`CDROM_LOCKDOOR(0)` on **every ready scan**. That is root, so the multi-handle `EBUSY` is
waived, and it clears `keeplocked`. An unlocked drive's button ejects mechanically, whether
or not it can report a request. A disc that disappears mid-read takes the existing
teardown path, which has been tested on hardware.
- **Cost:** one ALLOW MEDIUM REMOVAL per scan, measured mid-playback on the second rig at
  1.3 ms median and 13 ms max over 20. The scan is already skipped while a read is in flight.
- **Latency:** after udev re-locks on an insertion, the Main releases it at its next scan,
  normally within 1 s. It takes up to `DVD_PHYS_SCAN_MAX_S` (10 s) on a drive whose readiness
  check is slow enough to back the scan off; the GUD1N's took 150–260 ms. For that long after
  insertion, the button is dead on a drive that cannot report eject requests.

**Rejected:**
- *Unlock once, at the insertion edge* (this branch's first version). It races udev, which
  locks on its own schedule after the media-change event and usually after our edge. The
  second rig showed udev's lock surviving the edge. Mutation arm `phys-unlock-once`.
- *Remove or override udev's `--lock-media` rule.* That edits a system file, changes every
  core, and needs an install step.
- *Write 0 to `/proc/sys/dev/cdrom/lock`.* It doesn't touch udev's lock at all, it is copied
  into a drive only at registration, and it changes the machine for every other core.
- *`CDROM_LOCKDOOR(0)` after each data open only.* That misses udev's lock, which can arrive
  at any time after a media change.

### 2. The core's Eject stopped at the kernel's refusal

`cdrom_ioctl_eject()` refuses BEFORE the drive is asked, in three cases that say nothing about
whether the drive can eject:

| errno | cause |
|---|---|
| `ENOSYS` (38) | `sr.c` masked `CDC_OPEN_TRAY` because mode page 2A's eject bit is clear. Slot-loaders and some bridges misreport the loading mechanism |
| `EBUSY` (16) | `use_count != 1`: some other handle is open (a leak of ours, or another program) |
| `EIO` and others | the kernel's own ALLOW MEDIUM REMOVAL, sent first, was rejected by the bridge |

**Fix:** on any `CDROMEJECT` failure, `eject_scsi()` sends three commands through `SG_IO`
(which `sr_block_ioctl()` routes to `scsi_ioctl()`, past the cdrom layer): ALLOW MEDIUM
REMOVAL, START STOP UNIT `start`, then START STOP UNIT `LoEj`. This is the same sequence and
order util-linux `eject(1)` falls back to when its own `CDROMEJECT` fails. Only the last
command decides the outcome. The first two are logged and ignored. On `EBUSY`, the holders are
named first (`log_drive_holders()` walks `/proc/*/fd`, the way `mark_cloexec_to()` walks
`/proc/self/fd`), and a handle of our own says `-- that is US`.

⚠ This deliberately bypasses `EBUSY`. The user pressed Eject, and our own teardown has already
released everything of ours. The kernel's refusal protects a mounted filesystem, which a
read-only video disc is not.

### 3. One log line per insertion names the drive

`log_drive_identity()` writes, to `/tmp/dvd_report.log`:
`DVD_PHYS: drive /dev/sr0: <vendor> <model> rev <fw>, USB <vid>:<pid> "<product>" at <speed>
Mb/s, can open tray N, can lock N`. The last two are the kernel's view
(`CDROM_GET_CAPABILITY`), which is exactly what decides between the cases above. USB speed is
there because an old USB 1.1 IDE adapter (12 Mb/s, roughly 8–9 Mb/s usable) is slower than a
DVD's 10.08 Mb/s peak mux rate.

### Known limitations / next step

- **The reporter's drive identity was not collected.** They confirmed eject works, but which
  of the causes it hit (udev's lock with no eject-request support, or a refused
  `CDROMEJECT`) is unrecorded. A future report's `DVD_PHYS: drive ...` line would say.
- **Up to ~10 s after insertion** the button can still be dead on such a drive (latency, above).
- With an image playing (not the drive's disc), Eject still does not touch the tray,
  unchanged.
- **Seen in both HIL arms, pre-existing:** one `mister.py key eject` press logs TWO eject
  events, the second as `(image)`, so `teardown_to_idle()` runs twice. It is harmless at
  idle. Not yet known whether it comes from the harness's key injection or from the
  `AF_EJECT_TGL` toggle in `dvd_remote.cpp`.
- The support bundle does not carry `/tmp/dvd_report.log`. A reporter has to copy it by hand.
- **The fallback blocks the poll thread** for as long as the drive takes to answer: three
  commands at a 10 s timeout each, so ~30 s worst case on a drive that hangs, with OSD and
  input dead meanwhile. The same timeout as util-linux. It runs only after a refused
  `CDROMEJECT`, when the core has already been reset to idle, so no playback is lost.
- The `EBUSY` holder walk skips the eject's own descriptor; any `-- that is US` line is a
  real leak.

## A busy drive: retry, hold, `DRIVE BUSY` (issue #205 follow-up, 2026-12-12)

Found with a CD-i CD-R closed in while the core ran: stock MiSTer's udev blkid rule reads
the new disc, every READ(10) fails (ASC 0x64), and a udevd worker holds `/dev/sr0` for
60-90 s. Our scans then take 1-17 s each. Three rules in `dvd_phys.cpp` apply to **every**
disc type, not just CD-i:

- A probe whose reads all failed for a reason other than ILLEGAL REQUEST is "could not
  tell", and the scan retries (up to 30) before latching `-- not mounting`.
- `CDS_DRIVE_NOT_READY` while a disc is mounted holds it for up to 180 s; tray open / no
  disc still unmounts at once.
- A mounted disc whose kernel media-change flag is set AND whose TOC fingerprint (first/last
  track + leadout) differs from the one taken at its insertion is a removal, so a quick swap
  that no scan saw as an open tray still unmounts. The flag alone is not trusted: on the
  rig it re-set after every audio CD mount and looped teardowns.
- Two scans of ≥ 1 s within 180 s of an insertion make the Main push EXT_BUS 0x7E bit 0
  (`dvd/host_flags.sv`); the core shows `DRIVE BUSY` and holds its `UNSUPPORTED IMAGE`
  watchdog. The bit decays in 12 s without a refresh, so stock Main = no change.

Full story, the rejected `InfoMessage`, gates and HW status: `docs/vcd_svcd.md` §3b
"The slow start was udev".

## Drive region tool (`main/Scripts/set_dvd_region.sh`)

A drive with **no region set** refuses the CSS title-key ioctl, so libdvdcss cracks every
key from the data — the multi-second wait `dvd_css.cpp` surfaces as
`No drive region: cracking`. Setting the drive's region removes that wait for physical
discs (an encrypted *ISO* always cracks, so it is unaffected). The tool reads the state and
optionally sets it, from the MiSTer itself.

**Why a script and not part of the Main:** it is a once-per-drive administrative act, not
part of playback, and it must be usable *before* deciding to buy into the `[DVD] main=`
setup at all. The Scripts menu is where MiSTer puts exactly this kind of thing, and it is
already how `install_dvdcss.sh` ships.

**Mechanism.** One ioctl, `DVD_AUTH` (`0x5392`, `linux/cdrom.h`), which the kernel turns
into the SCSI REPORT KEY / SEND KEY commands for RPC state:

| | value | struct |
|---|---|---|
| read  | `DVD_LU_SEND_RPC_STATE` = **10** | `{type:2, vra:3, ucca:3, region_mask, rpc_scheme}` — 3 bytes, bitfields packed from the low end |
| write | `DVD_HOST_SEND_RPC_STATE` = **11** | `{type, pdrc}` — ⚠ `pdrc` is a region **MASK with one bit CLEAR**, not the region number: region 1 is `0xfe`, region 2 `0xfd`. Same polarity as the `region_mask` the read returns |

`sizeof(dvd_authinfo)` is 16. `region_mask` has a **clear** bit per playable region, so
`0xff` = no region set (the same test `dvd_css.cpp:drive_region_set()` already makes over
SG_IO). The read also returns `ucca` (user changes remaining) and `vra` (vendor resets),
which is what lets the tool state the cost before spending it. `rpc_scheme == 0` means an
RPC-1 (region-free) drive — nothing to set.

No compiled helper is needed: `python3` is a stock MiSTer tool (`install_dvdcss.sh` already
depends on it) and `fcntl.ioctl` covers this.

**Why the UI is a cursor menu.** A Scripts-menu script is launched by handing its bare path
to `agetty` (`menu.cpp`, `MENU_SCRIPTS_FB`), so **it can never receive arguments** — an
argument interface only works over SSH. Input does work, though: the launcher calls
`video_fb_enable(1)` first, and MiSTer's `input.cpp` (`else if (video_fb_state())`) injects
real uinput **keyboard** events from a gamepad — D-pad → arrows, B1 → Enter, B2 → Esc,
B3 → Space, B4 → Tab, L/R → PgUp/PgDn. There are **no digits or letters** in that mapping,
which rules out any typed prompt; hence menus only. Consequences baked into the script:

- The python payload is written to a temp **file**, not fed to `python3` on stdin — stdin is
  the console the menu is read from, and a `python3 - <<EOF` heredoc would consume it.
- With `fb_terminal=0` in MiSTer.ini the Scripts menu uses the OSD runner instead
  (`popen(..., "r")`) — output only, **no stdin at all**. The script detects a non-tty stdin
  and degrades to printing status rather than blocking on input nobody can give.
- Esc needs a ~50 ms timeout to be told apart from the start of an arrow's CSI sequence.
- ★ **Every exit waits for a keypress, and it has to.** `MENU_SCRIPTS_FB2` ignores key
  events while the script's process lives, then tears the framebuffer terminal down on the
  first key **RELEASE** after it is reaped. A script that finishes inside the duration of
  the press that confirmed it therefore has its last screen erased *by that press* — which
  is issue #52's "spit out an error and exited faster than I could read it". Staying alive
  until a **fresh** press spends that release on the pause instead. The pause drains
  buffered input (auto-repeat included) for up to 2 s before waiting, or it dismisses
  itself. This applies to any Scripts tool that prints a verdict and returns, not just
  this one.

**Safety, because a region change is irreversible.** There is no un-set: MMC has no "clear
region" command, the code field is 1–8 with no none value, each set spends one of ~5 user
changes, and at zero the drive is locked to the last region. So the entry menu's cursor
starts on *Cancel*, selecting a region leads to a confirm screen whose cursor starts on
*No*, the last-change case gets an explicit "locked forever" warning, and a drive already at
`ucca == 0` is never offered the menu at all. Over SSH the same rules apply, with `--yes`
required to skip the confirm.

Only regions **1–6** are offered, in the menu and the argument form alike. 7 is unassigned
and 8 is international venues (aircraft, cruise ships), so no disc a user owns carries
either — offering them only creates a way to spend a permanent change for nothing. They
stay in the naming table so a drive that already reports one is still described correctly.

**More than one drive.** Only the first `/dev/srN` is ever touched. When others are
present the tool says so and lists every drive with its current region, marking the one it
will act on — reading the others is harmless, and "which drive am I about to change?" is
otherwise unanswerable for an act that cannot be undone. A picker was considered and not
built: the drives are told apart by device node, which says nothing about which physical
unit it is, so connecting only the target drive is the reliable habit and the warning
nudges toward it.

**Issue #52 (2026-09-04): the change command itself was malformed.** ★★ **`pdrc` is a
region MASK with one bit CLEAR, not the region number.** We sent the number, and as a mask
`0x01` claims *seven* playable regions — so a conforming drive rejects it. MEASURED on the
maintainer's RPC-2 drive with `sg_raw` sending the byte-identical command the kernel builds:

```
sudo sg_raw -v -s 8 -i /tmp/rpc.bin /dev/sr0 a3 00 00 00 00 00 00 00 00 08 06 00
  Sense key: Illegal Request / Additional sense: Invalid field in PARAMETER LIST  (05/26/00)
```

★ **The sense code is what localised it in one shot**: *parameter list*, not *CDB*, so the
command reached the drive and parsed — only byte 4 of the 8-byte payload was wrong. And
`regionset`, which has worked on Linux for twenty years, has always sent the mask:
`regionset.c` computes `~(1 << (n-1))` and `dvd_udf.c:UDFRPCSet()` assigns it straight to
`ai.hrpcs.pdrc`. `region_pdrc()` now does the same.

✅ **The corrected encoding is HW-PROVEN (2026-09-04):** the same `sg_raw` command with byte
4 = `0xfe` returned **Good status** on the drive that had just rejected `0x01`, and set it to
region 1 — one permanent change spent to learn it. ⏳ What that does NOT gate is the
script's own path: it reaches the drive through the `DVD_AUTH` ioctl rather than raw SG_IO,
and the kernel building the identical CDB from it is read from `cdrom.c` (`setup_send_key`
→ `cmd[10] = type | agid<<6`, `cmd[8:9] = buflen = 8`, `buf[1] = 6`, `buf[4] = pdrc`), not
measured. ⚠ **Do not spend the unset drive to close that gap** — it is the only local rig
for the `No drive region: cracking` path, and a set destroys it forever.

★ **Drives differ in what they accept here, which is why this survived so long.** Issue
#52's LG GS40N **took** the plain number — the reporter's change succeeded and a PC confirmed
the drive was regioned; what failed on that drive was only the read-back afterwards (below).
The TSSTcorp rejects the same byte outright. So the number worked by luck on tolerant
firmware, and the mask is the encoding that is actually correct — it is what `regionset` has
always sent, and what a strict drive demands.

**The write goes out over SG_IO, with `DVD_AUTH` as the fallback (2026-09-04).** Both
routes carry byte-identical commands — the kernel builds this exact one from the ioctl
(`cdrom.c`: `setup_send_key`, then `buf[1] = 6`, `buf[4] = pdrc`) — so this is not a
correctness change but an **observability** one: `sr_do_ioctl` funnels every drive refusal
into a bare **`EIO`** (Illegal Request *and* most Not Ready conditions alike), which is
useless when the operation is one-way and the user needs to know why. SG_IO hands the sense
data back, so a refusal now reads `sense 05/26/00 (invalid field in parameter list)` instead
of `Input/output error`. The ioctl remains the fallback for a python without `ctypes` or a
device that refuses SG_IO, so this can only add outcomes, never remove the one that worked.
A `SenseError` is never retried on the other route — the drive explained itself, and a
second send could spend a change.

★★ **AND IT PAID FOR ITSELF IN TWO RUNS. THE DRIVE TAKES ITS NEW REGION FROM THE DISC IN
THE TRAY.** Measured on a TSSTcorp TS-L633C, drive at region 1:

| tray | asked for | answer |
|---|---|---|
| region-1 disc | region 1 | **Good** (this was the PC success) |
| region-1 disc | region 2 | `05/6f/04` media region code is mismatched to logical unit region |
| empty | region 2 | `02/3a/01` medium not present, tray closed |
| disc with RMI `40` (allows 1-6, 8) | region 2 | **Good** — ✅ and this is the end-to-end gate |

That is the Windows model — insert a foreign disc and the OS offers to switch the drive to
match. ★ **The exact rule is that the loaded disc must ALLOW the target region, not that it
name exactly that region**: the fourth row is a multi-region disc (`RMI 40` = every region
but 7) and it satisfied a switch to region 2. Neither "with a disc" nor "without a disc" is
the rule, and neither is "a disc of that region" — *allows* is.

★ **The diagnostic lesson is bigger than the bug, and it bit twice.** The evidence was
"accepted on a PC over SG_IO, refused on the MiSTer over the ioctl", and both variables that
framing offers — route and machine — were **wrong**; the real one was a third nobody had
written down, the disc in the tray. Then the first correction was wrong TOO ("take the disc
out"), because a single new data point (`6f/04`) was read as the whole rule when it was one
row of a table that needed three. ⚠ When a comparison has two obvious differences, the cause
can still be a third — and one measurement that refutes a hypothesis does not establish its
opposite. Everything before the sense data was inference from `EIO`, which is all the ioctl
route can ever give you.

The script now reads the loaded disc's own region (`READ DVD STRUCTURE` format 1, byte 5 =
Region Management Information, a clear bit per allowed region), shows it beside the drive's
(`Disc in drive  : region 2`), says on the menu that the drive follows the disc, and warns on
the confirm screen when the chosen region is one the loaded disc cannot support — a warning,
not a block, since other drives may not care. `6f/04`, `3a/00`, `3a/01` and `3a/02` are all
named sense codes, so a refusal names which of the two mistakes it was.

⚠⚠ **`DRIVER_SENSE` (0x08) is in the LOW nibble of `driver_status` and means the drive
ANSWERED — sense attached — not that the transport failed.** Reading it as a transport error
cost a hardware round: the board logged `SG_IO status 02 host 00 driver 08 sb_len 18`, i.e.
a Check Condition with 18 bytes of sense sitting right there, and the guard threw it away
and fell back to the ioctl, which could then only say `EIO` — the exact information the
SG_IO route existed to recover. Classification now lives in a pure `sg_check()` precisely so
it can be tested: a synthetic `(status 02, host 00, driver 08, sense 05/26/00)` must decode,
and the mutation that reinstates the bug is caught by it.

`sg_io_hdr` is built with `ctypes`, so it lays itself out for whatever ABI it runs on (88
bytes on x86-64, 64 on the MiSTer's armv7). Both were checked against the C ABI rather than
assumed — the field list reproduces `sizeof`/`offsetof` exactly on x86-64, and the armv7
sizes come from a `_Static_assert` compiled with the MiSTer toolchain's own headers.

**Reporting a change — the defect issue #52 actually hit.** On a drive that accepts the
change, these two are what turn a success into an apparent failure. Both share one durable
rule — **a failure to read the region back is not a failure to set it**: the SEND KEY
either succeeded or it did not, and everything after it is reporting.

- `apply_region()` re-read the drive with no `try` at all. A drive answers the command after
  SEND KEY with a unit attention (its RPC state just changed), so that read raising is
  *normal*, and it produced an uncaught Python traceback.
- Even when it answered, `region_mask` can lag the change, so the old code's
  `region == want` test printed "the drive did not take the change" about a drive that had.

Now: the change is issued once and only once; verification re-opens the device (cheapest way
to clear the unit attention) and retries 6 × 0.5 s, swallowing `OSError` between tries; a
confirmed read says "Done"; an unconfirmed one says the change was **accepted but not yet
reported**, tells the user not to repeat it, and exits **3** (distinct from the usage code 2
and the genuine rejection code 1). Only `set_region()` itself raising is reported as a
failure. A top-level handler turns any other exception into one line plus a logged
traceback, because a traceback on a television scrolls the useful part off the screen.

Also added for the next second-hand report: the status screen shows the **raw 3 RPC bytes**
and decodes `rpc_scheme`/`type` (`RPC state : b0 ff 01   (RPC-2, region not set)`), and every
printed line is appended to `/media/fat/DVD_reports/set_dvd_region.log` (or `/tmp` if that
directory does not exist). `type` is a second, independent "is a region set" signal that does
not depend on the mask having refreshed.

**Testing.** The ioctl itself cannot be tested without a drive; everything guarding it can,
and that is where the damage would be. `tools/test_set_dvd_region.py` fakes the drive
(`DVD_REGION_FAKE=<region>:<changes>:<resets>:<scheme>[:<fault>]`, honoured by the script)
and drives the menus through a pty using the exact key sequences MiSTer sends for a gamepad —
21 scenarios, including "a stray B1 on entry changes nothing" and "the confirm defaults to
No". The `<fault>` field reproduces what a real drive does around a change: `rbfail` (every
read after the change raises), `stale` (the mask keeps reporting the old region) and
`setfail` (the change itself refuses) — of which **only the last may be reported as a
failure**. `SET_DVD_REGION_SH=<path>` points the suite at another copy of the script, which
is how the issue-52 checks were proven RED against the pre-fix version. The suite is
**mutation-checked**: five targeted mutations (unguarded read-back, no pause, unconfirmed
called a failure, raw bytes dropped, RPC-1 treated as unset) are each caught by their own
scenario — these are string assertions on console output, exactly the shape that passes
without proving anything.

✅ **THE WHOLE TOOL IS NOW HW-CONFIRMED (2026-09-04), READ AND WRITE.** The read ioctl and
the gamepad-driven console were confirmed 2026-08-31 and again on the rewritten script; the
**write** closed the same day on a TSSTcorp TS-L633C — `route: SG_IO, accepted`,
`verify 0: 51 fd 01`, `Done. The drive is now region 2, with 2 changes left`, `ucca` 3 → 2.
★ Two details worth keeping from that log: the drive answered the read-back **on the first
attempt** (`verify 0`), so the 6 × 0.5 s retry is insurance rather than a routine need; and
`disc_regions()` ran on real iron for the first time, reading `RMI 40` correctly.

## HW status / open items

**HW CONFIRMED (2026-08-29):** on the DE10-Nano — physical disc (no-region-drive cracking +
progress, cached keys, unencrypted playback) **and encrypted ISOs** (crack + play; keys
cached). Two bugs were fixed between first test and success: the storage-relative mount
path (`getFullPath`) and the scramble gate (trust `dvdcss_is_scrambled`) — see above.
Note: an encrypted **ISO** cracks noticeably FASTER than a no-region physical disc — CSS
cracking is seek-heavy and an image's random I/O beats optical seek latency — so the ISO
message is "Decrypting ISO" (no "slow"; the drive path keeps "No drive region: cracking").

Remaining:

1. **Region-mismatch cracking message (Q2):** a regioned drive playing a disc from a
   *different* region cracks (the drive refuses the title-key ioctl, libdvdcss falls back)
   — but the message still says "Preparing disc" because a region *is* set. To warn
   correctly, compare the disc's region-management byte (`READ DVD STRUCTURE` copyright RMI)
   against the drive's set region (`REPORT KEY` RPC state) and show the cracking text on a
   mismatch. Needs a region-mismatched disc to verify — a second drive set to a region the
   local library does **not** match is the practical rig (see item 2).
2. **`set_dvd_region.sh` on hardware — ✅ READ HW-CONFIRMED, ⏳ SET STILL UNGATED.** Read:
   run from the Scripts menu and driven with a **gamepad**, with one drive connected and
   with two — regions read correctly (an unset drive and a region-1 drive each identified),
   the multi-drive warning listed both, and (2026-09-04) the rewritten script reads and
   pauses correctly on the board. That confirms the `DVD_AUTH` read, drive enumeration, and
   the uinput key injection on tty2, which was the design's riskiest assumption.
   **Write: ✅ HW-CONFIRMED 2026-09-04** — the script set a TSSTcorp TS-L633C from region 1
   to region 2 with a disc loaded that allowed region 2, read the new region back on the
   first attempt, and the change counter went 3 → 2. Issue #52's LG GS40N had already set its
   region successfully on the pre-fix script (tolerant firmware, plain number accepted); the
   corrected encoding is what makes strict drives work too.
   A **set is one-way and spends one of the drive's ~5 permanent changes**. Bench plan for
   the Q2 rig is still three drives — one left unset (keeps the `No drive region: cracking`
   path testable, which a set would destroy forever), one matching the local library, one
   deliberately mismatched. `DVDCSS_METHOD=title` forces the crack path on any drive if the
   physical unset state is not available.
3. **RPC-1 message arm ungated (2026-09-04):** `drive_region_set()` now treats
   `rpc_scheme == 0` as "no region needed", but no local drive is RPC-1, so the arm has never
   run. Needs a region-free drive — or a user's report, since `set_dvd_region.sh` now prints
   the scheme byte. Expected on such a drive: `Preparing disc` instead of
   `No drive region: cracking`, no "RPC-II with NO region set" line in `/tmp/dvdcss.log`, and
   — the falsifiable part — keys actually arriving fast with the cache cleared. If it still
   crawls VOB by VOB, key the message on measured key-fetch behaviour rather than the RPC
   bits.
4. **Eject → idle reset (just added):** confirm the `status[0]` pulse returns to the idle
   logo cleanly and a subsequent insert plays.
5. **Drive lifecycle across re-exec:** confirm `/dev/srN` is free for our Main to re-open.
6. **libdvdcss-absent fallback:** confirm `CSS ENCRYPTED` still triggers (disc **and** ISO)
   when libdvdcss is missing.
7. **Then** fold physical-disc + encrypted-ISO + libdvdcss into the top-level `README.md`
   "What works" and drop the "CSS is not handled in-core" limitation — only once HW-confirmed.
