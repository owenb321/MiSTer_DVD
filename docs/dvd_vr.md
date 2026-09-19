# DVD-VR recorder discs — design record

Status: 🔧 **implemented on branch `feature/dvd-vr`; host-proven RED/GREEN against two
independent oracles and one real recorder IFO; ⏳ HW-confirm pending.** No RTL change.
User-facing page: `site/content/formats/dvd-vr.md`.

## 1. What and why

Set-top DVD recorders and DVD camcorders write DVD-RW / DVD-RAM (rarely DVD-R) in **VR
mode**:

```
DVD_RTAV/VR_MANGR.IFO   navigation (RTR_VMGI: recordings, VOBU maps, attributes)
DVD_RTAV/VR_MANGR.BUP   backup of the above
DVD_RTAV/VR_MOVIE.VRO   every recording, one MPEG-2 program stream file
DVD_RTAV/VR_STILL.VRO   stills (optional; not played)
DVD_RTAV/VR_AUDIO.VRO   audio-only recordings (optional; not played)
```

There is no `VIDEO_TS`, no VM and no menus, and the filesystem is **UDF-only**. The core's
reader is ISO9660-only, so on the core alone a VR image falls to whole-image linear
streaming, which would play every recording in physical order along with erased space and
the other VROs.

Not in scope, because they are already DVD-Video: +R/+RW recorder discs ("+VR" writes
`VIDEO_TS`) and finalized −R/−RW Video-mode discs.

## 2. The decision: navigate on the HPS, serve a virtual flat stream

`main/support/dvd/dvd_vr.*` works like `dvd_css.*`: open a source, report a size, serve
2048-byte LBAs. The virtual image is the playable recordings' VRO sector runs,
concatenated in program order. The core sees an ordinary flat `.mpg`. Sector 16 is not
`CD001` and byte 0 is a pack, not a raw-CD sync, so `dvd_iso_reader` takes `S_FLAT_INIT`
(`dvd/dvd_iso_reader.sv` `S_CHK_RAW` → `S_CHK_VD0`). Linear playback, pause, PTS-rate
seek (`dvd/lin_rate.sv`), scrub and the HUD clock all come for free.

**No RTL change and no seed re-roll.** Existing core releases work with the new Main.
This is why `` `CORE_VERSION `` was deliberately left alone on this branch (no netlist
change, no core build).

⛔ **In-fabric navigation was rejected.** It would have needed a UDF parser, a
fragmented-extent map, an RTR_VMGI + TMAP walk, and an RDI-pack variant of the seek-snap
`nav_sig_hit`, all added to the ~5,300-line reader at ~90 % ALM, re-rolling the pinned
seed on every change. The only thing it buys is chapter buttons, and those have a cheaper
v2 route (§6).

## 3. Filesystem: our own UDF reader (`dvd_udf.*`)

- **MiSTer's kernel has no UDF driver.** `CONFIG_UDF_FS` is absent from
  `MiSTer_defconfig` (`LOOP`, `BLK_DEV_SR` and `CDROM` are `=y`), so a loop mount is not
  an option. Checked 2026-09-19 against `MiSTer-devel/Linux-Kernel_MiSTer`.
- **libudfread was not vendored.** Stock Main's Makefile compiles only
  `support/*/*.cpp`, so its `.c` sources would need a Makefile edit. It also lacks two
  things a real recorder disc can need (below). It is the **test oracle** instead.
- Scope: a single Type-1 partition map and 2048-byte blocks. Short and long allocation
  descriptors, File Entry and Extended File Entry, and in-ICB data are all handled.
- **Beyond libudfread** (both are fixture variants with RED mutations):
  - **Deleted directory entries** (FID characteristic `0x04`) are skipped. libudfread's
    `_parse_dir` skips only parent entries. The oracle run showed it: `udfls` listed a
    deleted `VR_MOVIE.VRO` and resolved the name to it, reporting the IFO's size for the
    movie.
  - **Allocation-extent continuations** (extent type 3 → an AED, tag 258) are followed,
    and extent types 1/2 read as zeros. A heavily edited DVD-RAM VRO can outgrow the
    ~230 short_ads that fit in its File Entry.
- **Refused by name, never misread:** Sparable (packet-written DVD-RW), Virtual/VAT
  (sequentially written DVD-R VR) and Metadata (UDF 2.50) partition maps. A misread
  serves garbage to the decoder, which is worse than a line in `/tmp/dvd_report.log`.
  **Open question:** how many real VR discs use these. DVD-RAM is Type-1; −RW recorders
  are believed to be Type-1 in restricted-overwrite mode, but that is unmeasured.

## 4. Navigation (`dvd_vr.cpp`) — dvd-vr parity

The DVD-VR specification is not public, and **DVD Demystified 3rd ed.** (in the workspace
since 2026-09-19, text at `$DVD_REPOS/DVD_Demystified_3rd.txt`) describes the format but
no byte offsets — `VR_MANGR`/`RTAV` appear nowhere in it. So the layout below is still
pixelbeat **dvd-vr**'s (`dvd-vr.c`, GPL-2.0+, compatible with Main's GPL-3.0). ★ What the
book DOES give is independent confirmation of the model, from outside the reverse
engineering:

> "DVD-VR defines a new VOBU map that stores timestamps along with the size of the video
> recorded since the last timestamp. **The player can then calculate access points by
> adding up sizes.**" (9-64)

— which is exactly what `parse_ifo` does. It also confirms the **title key status field
lives in the `VMGI_MAT` of a DVD-VR disc** (5-13), i.e. dvd-vr's `cprm` struct at offset
267 that we read; that **navigation data, RDI packs included, is left unencrypted**
(5-12), which is why a CPRM disc's index still parses and only its recordings are skipped;
and that VR adds the resolutions **544×480 and 480×480** for NTSC (9-65), which dvd-vr's
table carries as a guess ("a google inspired guess" for 544) and which the sub-720 fill
already covers. PCM recording is "limited to one or two channels" (9-65), matching the
LPCM path.

- The RTR_VMGI header is 512 bytes, **big-endian** (UDF underneath is little-endian):
  - `"DVD_RTR_VMG0"` at 0;
  - `pgit_sa` at 256;
  - the `cprm.supported` byte at 267;
  - `def_psi_sa` at 304.
- The PGIT, at `pgit_sa`:
  - an 8-byte header holding `nr_of_pgi` and `nr_of_vob_formats`;
  - 60-byte VOB formats (video_attr: compression bits 14–15, aspect bits 10–11);
  - `nr_of_programs`;
  - `vvobi_sa[]`, relative to the PGIT.
- Each VVOB is 21 bytes, then 12 more if `vob_attr & 0x80` ("adjacent VOB"), then 2
  unknown bytes. After that comes the VOBU map:
  - `nr_time`, `nr_vobu`, `time_offset`, `vob_offset` (sectors into the VRO);
  - 7-byte time infos;
  - 3-byte VOBU infos, with size = `be16 & 0x3FF`.
- A recording is the contiguous run `[vob_offset, vob_offset + Σ sizes)`. Programs are
  played in table order, which is recording order.
- **CPRM, and why decrypting it is not a libdvdcss-shaped problem** (DVD Demystified 3rd
  ed. 5-12/5-13, which is the reference for all of this): the content is encrypted with a
  single per-disc title key, itself encrypted with a *media unique key* derived from two
  values the recorder reads off the physical disc — the **64-bit media ID etched in the
  BCA** and the **media key block in the embossed control data of the lead-in** (sectors
  4–15) — using the device's **16 licensed device keys**. Each pack's last 1,920 bytes
  are encrypted. Three consequences worth keeping: an **image can never be decrypted**,
  because the BCA and lead-in are outside the user data an image copies; there is nothing
  to crack from the data, unlike CSS title keys; and **navigation data is left
  unencrypted**, which is what lets us parse the index of a protected disc and skip only
  the affected recordings.
- **CPRM detection:** the IFO flag only says the disc *supports* CPRM. Whether a recording is
  scrambled is read from its first 8 sectors' PES scrambling bits (E0/BD), as dvd-vr's
  `check_mpeg_encryption` does. It is sampled only when the flag is set, because a
  per-recording random read is expensive on a drive. A scrambled recording is **left out
  of the map**; serving it would trip the core's `CSS ENCRYPTED` detector, which would
  name the wrong scheme and mute the disc. A deferred Main notice
  (`dvd_vr_tick`, gated on `dvd_launch_ui_busy()`) reports how many were skipped.
- **Aspect:** dvd-vr's `fix_mpeg2_aspect`. Camcorders code a 16:9 recording's sequence
  header as 4:3 and put the truth only in the IFO. The core's Auto aspect follows the
  sequence header, so `dvd_vr_read` rewrites the nibble in flight. It does this only for
  MPEG-2 (IFO compression = 1). ⛔ dvd-vr also rewrites MPEG-1, where those four bits
  are a *pixel* aspect ratio. That is a dvd-vr bug we do not copy, and the oracle check
  asserts the deviation rather than hiding it. The display-extension sizes dvd-vr also
  rewrites are not needed: the core never clips to them (`VID_MODE`'s clip bit is 0).
- A disc carrying **both** `VIDEO_TS` and `DVD_RTAV` is DVD-Video and is refused here,
  because its menus live in `VIDEO_TS`.

## 5. Integration

| Where | What |
|---|---|
| `main/integration/apply_integration.py` steps 43–48 | include; `SD_TYPE_DVDVR 6` (5 is the shelved VCD-physical branch's); close on remount; mount arms **ahead of** step 6's CSS arms, so a UDF-only image never `dlopen`s libdvdcss on the way past; read arms A/B; tick |
| `dvd_phys.cpp` | when `dvd_video_probe` fails, `dvd_vr_probe`; mount via `DVD_PHYS_VR_SENTINEL`, which `dvd_phys_note_mount` treats as ours |
| Image extensions | `.iso` and `.img`. `.img` also goes through the VCD raw-sector test in the core, but a VR image is claimed by Main first |

⚠ **Merge hazard:** the shelved `feature/vcd-svcd-physical` branch patches the same step
6/8/9 anchors and would reuse step numbers 42–46. Re-read these steps if it is ever
revived.

## 6. Limits and next steps

- **No chapter or next-recording buttons.** The flat path has no chapter concept. The v2
  route is a small Main→core table of recording-start LBAs (the `boot.rom` ioctl
  channel), not in-fabric navigation.
- Playlists (`UD_PGCIT`) and merged programs are not followed. Neither is cell-level
  hiding inside a recording (dvd-vr parity).
- `VR_STILL` / `VR_AUDIO` are not played. The support-bundle chord does not handle a VR
  disc (`tools/dvd_report.py` is ISO9660).
- ⚠ **Closed captions on a VR disc will generally NOT appear, and this was found from the
  book, not from a bug report.** DVD Demystified 3rd ed. 9-65: VR records VBI signals —
  "NTSC Closed Captions, PAL Teletext, aspect ratio signals, APS, CGMS" — in the **RDI
  packs**, not in MPEG user_data. Our line-21 path snoops user_data for the DVD-Video
  `"CC" 0x01 0xF8` signature (`rtl/mpeg2/vld.v:1159`), and `ps_demux` discards RDI packs.
  MEASURED on the real disc's recording 1: 345 user_data blocks, **0 `GA94`**, and only
  2 stray `43 43 01` byte pairs in 13 MB (noise). 23 RDI packs, one per VOBU, exactly as
  the IFO says. ⚠ One disc, one recorder: another may also write user_data captions.
  Reading captions out of RDI would be new work in `ps_demux` (the substream is already
  routed to `S_DISCARD`) plus a VBI-line decoder — not attempted.
- **The join between recordings.** Measured on a real recorder disc (§7), the PTS **jumps
  forward** between recordings (+13.5 s, +117.6 s); it does not restart. `disp_sched`
  re-anchors on a tagged picture more than 0.5 s ahead, so the join should be a clean
  discontinuity. HW is the gate.
- **Mixed record modes on one disc (SP / LP / EP), read out of the RTL, not assumed.**
  A recorder changes resolution and bitrate per recording, and the IFO carries a VOB
  FORMAT per recording — which this module already reads (the aspect fix is per segment,
  and the fixture mixes three formats). Main is otherwise indifferent: it joins byte
  ranges. What meets the change is the core, and the three axes behave differently:
  - **Bitrate: a non-issue.** The virtual stream is a byte stream; nothing here or in the
    reader assumes a rate, and the VBUF absorbs the change.
  - **Width only (720 / 704 / 352 at the same height): no raster change.** `pal_detect`
    and the 240p verdict key on HEIGHT, so a width change moves only the decoded size:
    `syncgen`'s DE window follows `h_size`, and the analog sub-720 fill is a `< 720`
    predicate. Expect at most a glitched picture until the next I-frame, because the
    in-flight references are the old size and nothing flushes.
  - **Height change (480 ↔ 240, an EP/SIF recording next to a full-D1 one): the real
    case to watch.** A sustained new height flips `pal_detect`'s debounced verdict, and
    on the analog raster `p240_eff` with it, which is a mid-title raster switch. ★ It is
    NOT the in-place-flush fallback: `dvd/mode_realign.sv`'s `base_ok` takes
    `lin_mode` (`:176`, `base = lin_blk`), so a flat stream re-aligns by seeking to its
    own playhead and the reader's post-seek pack hunt re-locks at a pack boundary — the
    same treatment a `.mpg` gets. Over HDMI there is no raster switch at all, just a new
    resolution reported to Main.
  - **Audio format change (AC-3 ↔ MP2 ↔ LPCM) should follow by itself**: the selection is
    by TRACK NUMBER (`ps_demux` filters on the low 3 bits of the substream/stream id,
    `:344`), not by format, and the type is decoded per PES — so a recorder's single
    track stays track 0 across a change of codec.

  ⏳ All of this is structural reasoning plus one HW round; the shopping list's row #16
  asks specifically for a disc with **mixed record modes** for that reason.
- A `00 00 01 B3` emulated inside a non-video payload would have one byte rewritten by
  the aspect fix (~5e-7 per sector, same as dvd-vr).

## 7. Verification

- **Fixture:** `tools/vr_fixture.py` builds a UDF 2.01 image plus loose IFO/VRO plus
  `expected.bin`, with the traps described in its header: program order ≠ physical order,
  a deleted recording's space, a CPRM recording, a 16:9-in-IFO/4:3-in-stream recording,
  an MPEG-1 recording, the `0x80` and time-info skips, a VOBU size with a high bit, and a
  3-fragment VRO with poisoned gaps. Variants: `basic longad efe aed anchor_end deleted
  videots sparable vat allcprm`.
- **Oracles** (`tools/build_vr_oracles.sh`, then `tools/check_vr_oracles.py`):
  - libudfread 1.1.2's `udfcat` extracts files byte-identical to the loose ones on every
    variant it supports;
  - dvd-vr's extracted recordings concatenate to exactly `expected.bin`, modulo the
    MPEG-1 deviation, which is asserted.

  **The fixture is therefore not checked only by the reader it was written for.**
- **Host tests** (`main/tests/run_tests.sh`, `--red`):
  - `dvd_udf_test` covers the allocation forms, deleted entries, continuations, refusals
    by name, tag checksum, and zero-fill;
  - `dvd_vr_test` scores the bytes served against `expected.bin`, reading in the caller's
    8-sector shape at all 8 alignments, and covers aspect, zero-fill past the end, the
    refusals, CPRM notices, the probe and the drive path;
  - `dvd_phys_test` arms [11]/[12];
  - **13 RED mutations**, each caught by its own assertion.
- **A third-party UDF image.** `run_tests.sh` also lays the fixture's two files out with
  **genisoimage** and runs the whole open/read path over that image, when the tool is
  present. Every other image in the suite was written by our own generator; this is the
  arm that says an ISO from a real tool is read. (genisoimage writes a UDF 1.02 +
  ISO9660 bridge, and the reader claims it on `DVD_RTAV` + no `VIDEO_TS`, exactly as
  intended.)
- **Real data:** `MTV - 1984.12.00 - 1 Hour with VJ Mark Goodman` on archive.org is a
  real `DVD_RTAV` zip (2019 recorder, NTSC 704×480, AC-3, 6 recordings).
  - `parse_ifo` reproduces dvd-vr's offsets and sizes for all 6 **exactly**.
  - Its VRO opens with an RDI pack (`00 00 01 BF`, substream `0x50`), which `ps_demux`
    already discards (`S_PS2_SUB` → `S_DISCARD`).
  - ffprobe reads each extracted recording as 704×480 MPEG-2 + AC-3.
  - **End to end on a real ISO:** genisoimage built an image from the real IFO + the
    real VRO truncated to recording 1, and the shipped open/read path claimed it, skipped
    recordings 2–6 by the bounds check (they point past the truncated VRO, each logged),
    and served a stream **byte-identical to the VRO's own bytes**. Against dvd-vr's
    extraction of the same recording, 23 bytes differ, **all of them dvd-vr's
    sequence-display-extension rewrites** — the deviation recorded in §4, confirmed on
    real data rather than argued.

  ⚠ There is still no image of a real VR **disc** (with the recorder's own UDF) in hand.
  The UDF half rests on the synthetic fixtures, the libudfread oracle and genisoimage.
- **Build:** `USE_DOCKER=1 ./main/build_main.sh` applies every step and compiles with no
  warnings under Main's `-Wall -Wextra`.
- **⏳ HW round, still to do:**
  1. the archive.org `VR_MOVIE.VRO` renamed `.mpg` on the pre-change Main (the control:
     stream layer + joins);
  2. a VR image on the new Main: recordings in order, erased recordings absent, seek /
     pause / scrub, no stall at a join (telemetry `reanchors`, `disp_lag`, `av_drift`);
  3. DVD-Video ISO + CSS disc unregressed;
  4. a physical VR disc if one turns up.
