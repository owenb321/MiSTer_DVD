# VCD / SVCD Playback (bin/cue raw-2352 images)

**Status: ✅ HW-CONFIRMED 2026-08-24 (user report, branch
`feature/vcd-svcd-playback`): VCD and SVCD look good on both analog and HDMI, and
seeking works as expected.** Select the rip's **data-track `.bin`** in the OSD and the
movie plays with A/V sync, correct 44.1 kHz audio pitch, seek + pause. Menus, chapters,
second audio streams and subtitles came on 2026-12-28 (§3d, §3e). The confirming build was the `DVD_vcdsvcd_MARGINAL` rbf (clk_dec 85.46 MHz at
the −40 °C corner, 0.54 under the 86 gate — the release rbf comes from the seed
sweep); sub-items not specifically re-verified stay open in §6 below.

Companion docs: `docs/mpeg1.md` (the MPEG-1 video + MP2 decoders this feature rides on),
`docs/experiments.md` §"VCD / SVCD playback" (the original delta list, now largely
delivered), `docs/hps_handoff_cd_precedent.md` (why bin/cue had to be done in fabric),
`docs/physical_disc.md` "Video CD / Super Video CD" (a real disc in the drive, not
just a `.bin` rip — **sim/host-proven, ⏳ HW-confirm pending**). Everything on this
page (the two RTL deltas, the transport, and every limitation in §5) applies
identically to a physical disc: the whole reason that feature needed no RTL change is
that `dvd_iso_reader.sv`'s raw-sector detector never knew or cared where the bytes
came from — a `.bin` file and a live drive present the same byte stream.

## 1. Disc/image format (ground truth from a real PAL VCD)

- VCD and SVCD are both **CD-ROM XA** discs; rips are bin/cue with `TRACK MODE2/2352`.
  Split-bin rips: Track 1 = ISO9660 filesystem (~2 MB), Track 2+ = MPEG data (the bulk).
  Single-bin whole-disc images also exist. `.img` raw dumps are byte-identical to
  `.bin`; `.cue`/`.ccd`/`.mds` sidecars are text/metadata the fabric cannot parse (the
  framework mounts exactly one file and the extension never reaches fabric).
  ✅ **Since 2026-09-25 the MAIN parses `.cue`** (`main/support/dvd/dvd_cue.h`, design in
  `docs/cdda.md` "`.cue` sheets"): it serves the consecutive Mode 2 tracks as one raw
  span through `dvd_vcd_open_source()` — the physical-VCD path — so the fabric still
  never sees the sheet. `.ccd`/`.mds` remain unsupported.
- Raw sector = 12-byte sync (`00 FF×10 00`) + 3-byte MSF + mode byte (@15) + 8-byte XA
  subheader (submode @18; **bit5 = Form 2**) + payload @24 (Form 2 = 2324 B, Form 1 =
  2048 B). MPEG sectors are Form 2, **one MPEG pack per sector, `00 00 01 BA` at payload
  offset 0** — so every sector is a clean pack boundary (seek snap relies on this).
  Submodes seen on a real VCD: 0x20 pregap (zero payload), 0x60 data, 0x62 video,
  0x64 audio.
- **VCD** payload = **MPEG-1 system stream** (ISO 11172-1): 12-byte pack (marker nibble
  `0010`, no stuffing-length byte); PES optional header = `0xFF` stuffing* → optional
  2-byte STD buffer field (`01......`) → `0x2X`+PTS(5) / `0x3X`+PTS(5)+DTS(5) / one
  no-timestamp byte (`0x0F`). Video 352×240@29.97 / 352×288@25, MP2 44.1 kHz.
- **SVCD** payload = MPEG-2 PS (the existing demux path), video 480×480 NTSC /
  480×576 PAL ("2/3 D1"), MP2 44.1 kHz, real DAR codes (4:3 or 16:9 anamorphic) in the
  sequence header. OGT subtitles ride 0xBD substreams 0x00-0x03 → existing
  skip-by-length discard.

## 2. The four deltas (where each lives)

### 2a. Raw-2352 detect + in-fabric deblock — `dvd/dvd_iso_reader.sv`

The mount job (`dvd/fw/rd_mount.h` since 2026-12-26, `firmware_model.md` §4l) probes **file byte 0 first** (block-aligned, free): the 12-byte sync + mode-2
signature or a `RIFF….CDXA` tag (extracted `.DAT`; its 44-byte
header is skipped by pre-loading `raw_pos` so the header reads as the tail of a phantom
sector). Not raw → the unchanged LBA-16 `CD001` probe. A DVD ISO has zeros at LBA 0 —
no false fire.

Raw mode streams the whole file linearly (flat-fallback extent setup) through an
in-line deblocker:

- `raw_pos` = free-running **mod-2352 byte position**. Blocks are requested strictly
  in order on the linear path, so it just accumulates across 2048-byte blocks — the
  2352>2048 sector/block straddle needs no special case.
- Per sector: `raw_m2` latched @15, `raw_sec_pass` (= m2 && submode bit5) @18; the
  cache write port passes **only Form-2 payload bytes [24, 2348)**, compacted via
  `raw_wcnt`; `wr_ptr` advances by the counted `raw_wcnt` instead of `+BLK`.
- `raw_sec_pass` **clears at every sector wrap** → a stream entered mid-sector (seek /
  CDXA skip) drops the partial sector and starts clean at the next boundary.
- **Form-1 sectors are skipped entirely** (deviation from `tools/vcd_to_vob.sh`, which
  passes their 2048 bytes): they are ISO-filesystem data (single-bin images) that could
  false-sync the demux hunter; skipping them also makes single-bin whole-disc images
  play (the ISO track is silently dropped). Zero-payload Form-2 pregap sectors pass as
  zeros — harmless to the start-code hunter.

Golden model: **`tools/cd_deblock_ref.py`** (byte-exact contract, incl. `start_pos`
preload semantics). TB: `bench/dvd/iso_reader_raw_tb.sv`.

### 2b. MPEG-1 system-stream demux — `dvd/ps_demux.sv`

Per-pack flavour latch `mpeg1_ps` from the marker after `0xBA` (`0010`=MPEG-1 12-byte
pack, `01`=MPEG-2 — disjoint, re-latched every pack). MPEG-1 PES headers get two new
states (`S_M1_HDR`/`S_M1_STD`); the 5-byte timestamp packing is identical to MPEG-2's,
so the existing `S_PTS` assembler is reused (entered with `pts_buf[0]` preloaded:
PTS-only lands on the header-done dispatch, PTS+DTS falls into `S_PES_HDR_SKIP` with
exactly the 5 DTS bytes left). `vid_pts`/`aud_frame_pts` arrive identically → av_sync
needs nothing. `pes_scrambled` (CSS) is never touched on the MPEG-1 path; ES
passthrough and all MPEG-2/DVD behaviour bit-identical (all demux TBs green).
Golden model: **`tools/mpeg1_ps_ref.py`**. TB: `bench/dvd/ps_demux_m1_tb.sv`
(real VCD packs, byte-exact ES + PTS sequences, no scramble pulses).

SVCD needs **zero demux work** (MPEG-2 PS; MP2 on 0xC0 already routed).

### 2c. 44.1/32 kHz audio clock — `dvd/mp2/mp2_decode.sv` + `dvd/dvd_audio_decode.sv`

`mp2_decode.fs_o` exports the header sampling rate (0=44.1, 1=48, 2=32; valid while
`synced`). `dvd_audio_decode` muxes the NCO increment on it whenever the active codec
is MP2 (44.1 k = 7014363, 32 k = 5085177 at 27 MHz; AC-3/DTS/LPCM stay 48 k), latched
**only while the drain gate is closed** (`!draining`) so a swap lands at a (re)start
event — load / seek / underrun re-arm — never mid-drain (no phase kick). The framework
needs nothing: `sys/audio_out.v` zero-order-holds `AUDIO_L/R` at its own fixed 48 kHz,
so a 44.1 kHz core tick gives correct pitch (nearest-neighbour resample artifacts only,
same as any non-48 k core). The `dbg_play_err` tracker slope is now rate-exact
(1+7/8 / 2+2/49 / 2+13/16 ticks/sample). This closes docs/mpeg1.md's
"44.1 kHz plays ~8.8 % fast" limitation. av_sync is rate-agnostic (90 kHz-tick
arithmetic); its `TRIM_CLAMP` `AUD_HZ` param is inert (nco_trim retired, tied 0).
TB: `bench/dvd/vcd_chain_tb.sv` — real VCD slice through the FULL chain, PCM
bit-exact vs `tools/mp2_ref.py`, measured tick cadence exact (±1 % assertion,
actual within 1 tick over a 16.9 M-cycle window), and the no-swap-while-draining
contract asserted in `+SCHED` (real drain gate) mode.

### 2d. Display — one predicate (analog); HDMI needed nothing

- **HDMI**: ascal scales the DE rectangle (= decoded size) into `VIDEO_ARX/ARY`;
  SVCD's real MPEG-2 DAR codes drive the existing `ar_wide_auto` latch (16:9
  anamorphic SVCDs included). VCD (MPEG-1 pixel-AR codes never match) holds the 4:3
  default — also correct. Zero work.
- **Analog**: `emu.sv` `sif_h_dec` widened `<=360` → `< 720` (user decision
  2026-08-24, reversing the earlier SIF-only scope): ANY sub-720 width now fills via
  the fractional `disp_hstretch` — SVCD 480→720 is an exact 2:3, and DVD sub-D1
  704/544 content fills too. 720-wide stays un-stretched (hsrc<hdst contract).
  SVCD vertical (480/576) is raster-native — `sif_v_dec` (≤288, the v2x line repeat)
  untouched. Modeline auto-detect already correct (SVCD 480→NTSC, 576→PAL, VCD
  288→PAL). TBs: `crt_ov_map_tb` T1d grew 480/544/704→720 exactness cases;
  `resample_chain_tb` grew `+hfill=1` (480×480 h-fill-only, composes with `+hgrad`
  blend proof and `+crt`).

## 3. Transport (seek + pause)

Pause already worked (decoder-side, not cell-gated). Seek: the reader accepts the
gamepad RBN scrub in linear modes (`lin_seek_ok` = raw mode always; a plain flat file
only once `ps_demux.saw_pack` proves the stream has packs). A `!cell_mode` seek_jump
branch restarts the single-extent stream at the target:

- **Raw**: block → containing sector (`r·128/147` by shift-subtract, −0.07 % early
  bias), stream restarts at that byte's block with `raw_pos` pre-loaded and the pass
  latch cleared → emission resumes at the next sector = **a clean MPEG pack boundary**
  (the raw analogue of the DVD NAV-pack snap).
- **Flat PS** (`.mpg`, directly-selected `.VOB`): restart at the raw block + a
  **post-seek pack hunt** in the output pipeline (drop until `00 00 01 BA`, then
  re-emit the consumed preamble from constants — the ps_demux `S_ES_EMIT` trick).
  Why it's required: ps_demux resets per-jump, and if the first start code it saw
  were a video slice/picture code it would mis-latch into raw-ES passthrough
  (video-only, no audio, wedged until the next load). MPEG start codes cannot be
  emulated in-stream, so hunting `000001BA` is reliable.
- **Raw ES** (`.m2v` — no packs, no audio): stays linear-only by the `saw_pack` gate.

emu: transport gates widened `cell_ready` → `(cell_ready || lin_seek_ok)`; the
scrub/seek-bar playhead muxes to the reader's linear block; the linear title span
(0..total_blocks−1) publishes on `title_first/last_rbn`. Chapters/angles stay
DVD-only. HUD time used to show 0:00 here — **it no longer does; see §3a**.

**D-Pad Seek (`O[45]`, 2026-08-27)** works on **raw** images without any DSI: a CD is
a fixed **75 sectors/s** of 2352 B and the reader's linear `seek_rbn` unit is a
2048-byte **file block**, so `75·2352/2048 = 86.13 blk/s` → **10 s = 861 blocks**,
60 s = 6×861. Exact for VCD's CBR mux; approximate on VBR SVCD. `lin_blk` is the base.
It used to be **inert on a flat `.mpg`/`.VOB`** for want of a derivable byte rate —
**that was issue #39, and §3a is the fix.** See also `docs/dvd_nav.md` §2b.

## 3a. Linear rate estimate + HUD clock — `dvd/lin_rate.sv` (2026-09-03, issue #39)

Two products from one measurement, for every linear source:

1. **`blk10`** — blocks per 10 s of file, the step `dvd/dpad_seek.sv` takes on its
   `lin_blk10` port to turn "+10 s" into a raw-RBN target. `LIN_10S` is gone from
   that module; 861 has exactly one home now.
2. **`cur_time` / `total_time` / `prev_time`** — the elapsed, total and seek-preview
   clock the transport HUD reads. Before this, `.mpg`, `.VOB` and VCD/SVCD all showed
   `0:00:00/0:00:00`.

**Raw VCD/SVCD is a combinational bypass, not a measurement.** `raw_mode` routes the
`BLK10_RAW = 861` constant straight out with no FSM and no reset dependency, so
`dpad_seek` sees the identical value with the identical timing it saw when 861 was a
parameter inside it. That is deliberate: it makes the module a *structural* no-op on
the one linear path that already worked, which is the whole VCD/SVCD regression story.

**Why PTS against blocks, and not a wall clock.** A flat file has no seek tables and
no fixed geometry, so its rate must be measured. Both `lin_blk` (the reader's fetch
front) and `ps_demux.vid_pts` (the demux's parse front) are *stream positions*, and
the reader's cache is 16 KB = 8 blocks, so they never separate by more than that.
Buffer fill, pause, STD backpressure and governor drops therefore move the two fronts
**together**, and their ratio stays the true file rate through every one of them — no
gating needed, and the estimate arms in far less wall time than its window suggests
because a startup burst advances PTS fast. A `sec_tick` block count would need
explicit gating against each of those and would inherit the display governor's own
rate error.

**Windows.** `WIN_ARM = 45_000` ticks (0.5 s) so the D-pad is usable almost
immediately after a load, then `WIN_REF = 720_000` (8 s) for stability, smoothed by a
shift-only EMA (`x - x>>2 + m>>2`). A window is rejected — and the estimate kept — if
the PTS goes backwards, jumps more than `PTS_MAX` (20 s), the playhead goes backwards,
or the block delta exceeds `DBLK_MAX`; a published figure must also land inside
`[BLK10_MIN, BLK10_MAX]` (~20 KB/s … ~2.4 MB/s).

**The ratio is divided, not scaled by a shift.** A window closes on the first
`vid_pts` sample at or past its length, and samples are one picture apart (~3003
ticks), so `d_pts` *overshoots* — by up to 6.7 % of the 0.5 s arm window. Scaling
`d_blk` by a fixed factor would bake that in as a **systematic** over-estimate of the
rate. Dividing by the measured `d_pts` costs one pass of a serial engine the clock
needs anyway, and is exact. That engine (multiply by a 20-bit constant, then a
restoring divide, then seconds→BCD by repeated subtraction) serves all four jobs; the
module holds no arrays and uses no `*`, `/` or `%` operator.

⚠ **Reset domain: `reset_n`, never `pipe_rst_n`.** `pipe_rst_n` pulses on
`load_flush`, which is exactly what a D-pad seek causes — on that domain the estimate
would be wiped by every jump and the next tap refused, the same trap `dpad_seek`'s own
`reset_n` comment exists to avoid. `flush` restarts only the measurement *window*
(the position jumped; the file's rate did not); only `mount` clears the estimate.

⚠ **The first-arm trigger must be an EDGE.** As a level (`blk10_ok && !tot_seen`) it
re-raised the elapsed-time request every cycle until the total resolved, and since
elapsed outranks total the total never reached the engine — so `time_ok` never rose
and the clock simply never appeared. Gated by `lin_rate_tb` T8.

⛔ **Rejected, so nobody re-proposes them:** `program_mux_rate` from the pack header
(needs surgery in `ps_demux`, the module every DVD, VCD and flat path runs through; it
is the *peak* rate on VBR so every jump would undershoot; MPEG-1 and MPEG-2 packs put
it at different offsets and widths); SCR (same objection, buys nothing); a `sec_tick`
wall clock (above); PTS-derived *elapsed* for the clock (exact even on VBR, but it
would disagree with a rate-derived seek bar and a rate-derived ±10 s jump — on a VBR
file a "+10 s" would move the clock by something other than 10 s, which reads as
broken; one model keeps clock, bar and D-pad coherent, and coherence is worth more
here than absolute accuracy).

**Accuracy, stated honestly.** The clock is a rate *model*, not a decoded timecode. On
a bursty VBR file the elapsed reading drifts against real time within the file, and a
"+10 s" can land ±20 % out; it always agrees with the seek bar and with a D-pad jump,
by construction. It also **leads the picture by the decoder VBUF (~1–3 s)** because
`lin_blk` is the reader's fetch front — the same characteristic the DVD `c_eltm`
readout has. A stream whose video is not `stream_id 0xE0` never asserts
`vid_pts_valid`, so it never arms: the D-pad stays inert and the clock stays 0, i.e.
exactly the old behaviour. An `aud_pts` fallback is cheap but deliberately not built
(area, and mixing two PTS timelines into one window adds error). `total_time` on a raw
CD image is file-length based, so a single-bin image with a leading ISO track reads
slightly long.

Gate: `bench/dvd/lin_rate_tb.sv` (13 tests, stimulus is a stream model, mutation-proven
against nine targeted RTL faults) under `bench/dvd/run_dpad_seek.sh`.

## 3b. CD-i Digital Video discs and stream junctions (issue #188, 2026-11-12)

**Status: ✅ HW-confirmed on the rig (build `DVD_vcdrestart_20261112_0549`, SCR trigger),
✅ MERGED PR #195; ⏳ the reporter's Italian disc.** HFRO disc 1
and disc 2: the intro plays in full (all 383 MP2 frames), one junction at ~19.3 s, the movie
in sync (`av_drift` -12..+90 ms, `disp_lag` ~-20 ms, control: -3.8 s / -2.5 s); seeks both
ways keep sync. Unchanged against the control: dinosaur (PAL VCD), QG0012 (NTSC VCD), an
SVCD `.mpg`, and Apollo 13 (DVD; last 30 s identical: 31.24 AC-3 frames/s, drift ±47 ms).

**The report.** An original Philips/Paramount PAL "Video CD" of *Hunt for Red October*
(Italian edition, catalogue 815 1023, "Compact Disc Digital Video") played 4-5 s out of
sync on v0.10.0, from the physical disc and its `.bin` alike. The maintainer's rip of the
English edition reproduces it.

**What the disc is.** It is a CD-i Digital Video disc (Philips' pre-White-Book movie
format), not a White Book VCD: the cue says `TRACK 01 CDI/2352`, and the CD-i disc label
at sector 16 reads volume set `Philips_Movie_Video_1993`, application `CDI/CDI_FLM1.APP`.
`tools/vcd_timeline.py` (header-only, safe to ask a reporter to run) shows the stream the
core sees:

| sectors | what |
|---|---|
| 0-4248 | CD-i application data (Form 2 images etc.); a few stray start codes, skipped by length |
| 4249-5015 | **segment A**: a ~10 s intro. ONE still picture (video PTS 0.00/0.04) under 10 s of **mono** MP2 192k, ending in a program end code `0xB9` |
| 5016-5217 | Form 1 CD-i data, which the deblocker drops |
| 5218- | **segment B**: the movie, a fresh pack + system + sequence header; 368x272@25, **stereo** MP2 192k; **audio PTS restarts at 0.028** while the video PTS runs on forward (0.04 -> 0.16) |

Disc 2 is built the same way. Inside each segment the mux is ordinary (PTS-SCR 0.1 s audio,
0.3 s video, as on the HW-confirmed VCDs).

**The mechanism (rig telemetry, v0.10.0 code).** At the junction the movie's first picture
was ~10 s late on the clock, so the late leg (`LATE_MAX`) re-anchored the STC onto it while
~0.8 s of the intro's audio was still queued. The movie's audio head was then already late
on the new clock: the in-band re-time (`retime`, `RETIME_WIN`) would not release it, the
~1 s ring filled, the full ring stopped the shared demux, video starved (`vbuf_fill` 0,
pickups frozen ~2.5 s), and the `arm_timer` fallback released audio free-running. Steady
state: `disp_lag` -2.5 s (just inside `LATE_MAX`, so never re-anchored), `av_drift` -3.8 s
against a -0.43 s baseline. A seek cleared it (`av_drift` 0-70 ms after), which is why it
looked like a constant offset rather than a drift; the reporter's "survives a skip" was a
chapter skip, which does not move a linear stream.

**The fix: play junctions in turn.** A standalone player ends one play item before starting
the next; the DVD path does the same at a natural cell transition (`docs/dvd_nav.md` "A
natural transition waits for the AUDIO too"). On a LINEAR stream only (`lin_mode_w` =
`lin_seek_ok_w && !cell_ready`; DVD cell mode, where the navigation owns every junction, is
untouched):

1. `ps_demux` (`jn_en`) arms on a `0xB9` and judges the NEXT pack's SCR (MPEG-1 and
   MPEG-2 layouts, modulo 2^33): only a step BACK of more than 0.1 s is a junction. It then
   emits the still-frame filler (so the decoder finishes segment A's last picture) and
   parks (`S_JN_WAIT`, `in_ready` low), holding segment B in `ps_stream_fifo` and the reader.
   ⚠ **A `0xB9` alone is not a junction** (the first build parked on every one, and the rig
   caught it): a CD-i stream ends each CHANNEL with one. The intro's video (one still) ends
   at sector 4255 while its audio plays on, on the same clock (SCR +13 ms), to the `0xB9`
   at 5015; parking on the first flushed the intro's sound 0.5 s in. Backward only, because
   a continuing time base also steps FORWARD across the sectors the deblocker drops.
2. `dvd/lin_junction.sv` waits for `aud_drain`'s `drained` AND `vbuf_empty`, continuously
   for ~0.31 s (pictures in flight), bounded by a ~5 s watchdog (`timeouts`, counted).
3. It pulses `lin_junction` into `flush_ctl` (row [12]): **aud_flush + seek_flush, NOT
   load_flush**. Nothing is buffered to lose; load_flush (`pipe_rst_n`) would reset the
   demux, its FIFO and the reader, which hold segment B. The STD video hold re-arms on it as
   on a load. The reframers ARE reset (`rf_flush_q`): segment A's last frame start can sit
   in their pipeline with A's PTS (the stale-PTS trap, `docs/dvd_nav.md` §2h).
4. After the flush and its CDC into clk_dec, it releases the demux: segment B starts like a
   cold load.

Cost: the intro's last ~26 ms audio frame (the ring never commits a final frame) and about
a third of a second holding segment A's last picture. The same path covers a `.cue` that
serves several VCD tracks as one span (each track restarts its PTS) and concatenated
`.mpg` files. A file's final `0xB9` parks at EOF and changes nothing visible.

**Bug A, found on the way: MP2 started at 48 kHz.** Started directly into segment B (a
trimmed rip), the engine decoded 41.7 MP2 frames/s against 38.3 and `av_drift` grew ~87 ms/s:
44.1 kHz audio on a 48 kHz NCO. `nco_fs` freezes when the drain gate opens, and a flush
resets the engine's `mp2_fs` to 48 kHz. The scheduled release now waits for the engine's
`mp2_fs_ok` (a header has reported the rate since reset) while MP2 is active; the
`arm_timer` fallback stays ungated so an engine that never reports cannot wedge the gate.
✅ **HW:** the movie-only slice now runs 38.27 MP2 frames/s with `av_drift` steady at
-30 ms (control: 41.70, drifting, two runs). ⚠ **No sim gate reproduces it:**
`vcd_chain_tb +SCHED +STC_LEAD=11880` (the clock started 132 ms past the first audio PTS,
as at the movie's start) PASSES on the pre-fix RTL, so the board's race involves ordering
that audio-only bench does not model (the codec switch's engine reset, the real video
start). The plusarg stays as a knob; it is not evidence.

**`.cue`:** `CDI/2352` and `CDI/2336` tracks now serve as a Video CD span (`main/tests`
[8l]-[8n]). A CD-i GAME image therefore reaches the core and plays black instead of being
refused.

**Gates:** `bench/dvd/run_lin_junction.sh --red` (9 arms; 10 mutations each fail exactly
their own arms, including a bare-`0xB9` park, a forward step counted, and MPEG-2 packs
read with the MPEG-1 layout; the RTL's SCR decode was also checked against independent
decoders on 37 HFRO packs and 1,805 SVCD packs), `flush_ctl_tb` [12]/[12b], `tools/check_lin_junction_wiring.py --red`
(11 miswirings), `main/tests/run_tests.sh --red` (`cue-cdi-not-served`).

**Physical CD-i discs (issue #205, 2026-12-06).** The drive refused them: `dvd_vcd_probe()`
needs `CD001` and a root `MPEGAV`/`MPEG2`, and a CD-i disc carries a **CD-i disc label**
(`\x01CD-I \x01`, the PVD's field offsets) at sector 16 and no such tree. A reporter's
*Top Gun* CD-i DV disc logged `not DVD-Video, VCD/SVCD or an audio CD -- not mounting` on
v0.11.0, while the White Book VCD of the same film played. `dvd_cdi_probe()`
(`main/support/dvd/dvd_vcd_detect.cpp`) now accepts the disc, and it mounts through
`DVD_PHYS_VCD_SENTINEL`, the source the `.cue` route has used since #188. No RTL change.
- **Label read with READ CD (0xBE, raw 2352), not READ(10).** A drive may refuse READ(10)
  on a disc whose TOC says CD-i, and READ(10) cannot return Form 2 sectors at all. The OSD
  name is taken from that same read (`dvd_mountname_from_pvd()` accepts `CD-I `), not from
  `dvd_volume_label()`'s READ(10).
- **The label is not enough: MPEG is required.** Every CD-i game carries the same label, and
  `docs/physical_disc.md`'s rule is that no console disc auto-mounts as a movie. The probe
  reads 16-sector runs at ¼, ½ and ¾ of the span `dvd_vcd_open()` will serve (same TOC
  walk: first data track up to a CD-DA track or the leadout). It accepts on the first Mode 2
  **Form 2** sector whose user data opens `00 00 01 BA`. HFRO's MPEG runs from sector 5,218
  of ~330,000 (table above), so all three points sit deep in the movie. A Form 1 sector with
  the same bytes does not count (application files can hold stray start codes, as HFRO's do).
  A game with Digital Video clips can pass, and then it has MPEG to play. Cost: 3 seeks and
  ≤ 50 READ CDs, once per insertion, only on a disc that already has the CD-i label.
- **Order:** DVD-Video, VCD/SVCD, CD-i, audio CD. A White Book VCD is never asked the CD-i
  question.
- Gates: `main/tests/dvd_cdi_test.cpp` (8 arms), `dvd_phys_test` [11b]/[18],
  `dvd_mountname_test` [1]; 8 `--red` mutations (`cdi-*`, `phys-cdi-*`, `mn-cdi-label`).
- ✅ **HW (rig, 2026-12-11):** a CD-R burned raw from HFRO disc 1 (cdrdao, `CD_I` +
  `TRACK MODE2_RAW`, `generic-mmc-raw`) in a Dell DW316. The control (v0.11.0 Main + core)
  logs `not DVD-Video, VCD/SVCD or an audio CD -- not mounting`, the reporter's exact line on
  a different drive. The fix logs `CD-i Digital Video on /dev/sr0 -- mounting`, then plays
  the intro card and the film, MP2 at 44.1 kHz, 0 lates / 0 drops, `av_drift` +15 ms. The
  kernel's own READ(10) of the disc fails with ASC 0x64 (illegal mode for this track), so
  reading the label with READ CD is not optional. Sample points: both HFRO images have
  16/16 MPEG sectors at all three points (an offline mirror of the probe). ⏳ The reporter's
  *Top Gun*, a second title's layout.
- **The slow start was udev, not the ring (2026-12-12).** In 3 of 4 early drive runs
  `UNSUPPORTED IMAGE` showed from ~23 s until the intro card at ~43-59 s; the `.cue` from SD
  reached the card in ~13 s, and raw READ CD of the preamble runs at 10.3x. **Cause:** a CD-i
  disc put in while the core runs triggers stock MiSTer's
  `/lib/udev/rules.d/60-persistent-storage.rules`, whose builtin blkid reads the disc with
  READ(10). Every one fails with ASC 0x64 (~37 kernel errors over 60-90 s) while a udevd
  worker sits in D state holding `/dev/sr0`. The drive serialises commands, so our scan's
  open + `CDROM_DRIVE_STATUS` took 1-17 s (each one stalls `user_io_poll()`, so the OSD lags
  too) and the ring got a trickle. A core reload with the disc already in sends no uevent:
  no errors, a normal start. Three changes:
  - **A busy drive is not a verdict.** `cdi_read_raw()` returns 1 only for sense key 0x05
    (ILLEGAL REQUEST, a real refusal) and -1 for anything else (NOT READY, a medium error);
    `dvd_cdi_probe()` returns -1 when no read answered. `dvd_phys.cpp` then retries the
    whole scan (`DVD_PHYS_UNREAD_RETRIES` = 30) instead of latching "not mounting". Without
    this, a disc inserted during the storm was refused for good.
  - **NOT READY mid-play is not a removal.** `CDS_DRIVE_NOT_READY` while mounted holds the
    mount for up to `DVD_PHYS_BUSY_HOLD_S` = 180 s; `CDS_TRAY_OPEN`/`NO_DISC` (a real eject)
    still tear down at once. With nothing mounted, a busy spell changes nothing, so it cannot
    re-arm the probe latches as a fresh insertion.
  - **`DRIVE BUSY` on screen, drawn by the core.** A second scan of ≥ 1 s within 180 s of an
    insertion (one slow scan is a spin-up) makes the Main send EXT_BUS command **0x7E**
    (`dvd/host_flags.sv`, bit 0 = drive busy) about once a second, until
    `DVD_PHYS_SCAN_MAX_S` + 8 s after the last slow scan, then a 0. `transport_hud` shows
    popup type 13 `DRIVE BUSY` (outranks and preempts `UNSUPPORTED IMAGE`, shows in menus),
    and `emu.sv` holds the `img_unplayable` watchdog while it is up. The flag decays in the
    core 12 s after the last refresh (3 s at first: on HW the popup blinked out
    while one 2-7 s probe blocked the Main's refresh), so a crashed or stock Main never leaves it stuck (stock
    Main never sends 0x7E). **Rejected:** a Main `InfoMessage` (built first, commit 8515e8eb):
    on HW later OSD updates clipped it to a corner box, and it pins MENU_INFO, the issue #48
    MGL-freeze hazard. **Not done:** stopping udev's blkid (a system rule outside the core's
    files; the Main cannot stop it without editing the user's rootfs).
  - Gates: `bench/dvd/run_drive_busy.sh --red` (`host_flags_tb`, `transport_hud_tb` T14x,
    `tools/check_drive_busy_wiring.py`; 11 mutations), `main/tests/run_tests.sh --red`
    (`dvd_cdi_test` [6]-[6c]/[9], `dvd_phys_test` [19]-[21d]).
  - ✅ HW (rig, 2026-12-12, Main only): a disc closed in while the core ran mounted after the
    storm (~10 s after the drive answered) where it was refused before; an eject still
    tears down at once.
  - ✅ HW (rig, 2026-12-12, `dev-cdiphys2`, SEED 9, 98 % ALM, timing PASS): **cold start**
    (disc in before the core) plays by 8 s, scans 21-61 ms, no `DRIVE BUSY`. **Insert with
    the core running:** udev's storm lasted ~95 s (37 ASC 0x64 errors); the Main logged
    `showing DRIVE BUSY` at 24 s and 76 s; screenshots every ~4 s show `DRIVE BUSY` from
    ~24 s until the film started as the storm ended, and **no `UNSUPPORTED IMAGE` in any
    frame** (the earlier runs showed it from ~23 s). Then steady play: 0 drops, `av_drift`
    within ±21 ms. `vid_err` 1024 and `lates` 514 were all accrued during the storm and
    stayed frozen in play.
  - **A swap nobody saw (found in the regression round, 2026-12-12).** A CD-i film swapped
    quickly for an audio CD: no scan saw the tray open (scans skip the drive while the
    read-ahead worker is mid-read, and the spin-up's NOT READY is now held), every scan saw
    "disc OK", and the 32 MB ring, **~3.5 min of a 1x CD** (25 s of DVD), kept playing the
    film, refilled from the audio CD's sectors. First fix: tear down when
    `CDROM_MEDIA_CHANGED` reads 1. **On HW that looped:** the flag was set again after
    every mount of the audio CD with nothing moved, so the disc was torn down and remounted
    every scan (the core reset each time). Final fix: the flag is a hint; the Main
    compares a **TOC fingerprint** (first/last track + leadout LBA, taken at the insertion
    edge) and tears down only a *different* disc. An unreadable TOC (busy drive) keeps the
    suspicion for the next scan. Gates: `dvd_phys_test` [22]-[22d], 4 red mutations
    (`phys-swap-*`). ✅ HW: CD-i film → audio CD swap logged `TOC differs`, one teardown,
    one mount, the CD played; the CD-i disc then sat mounted ~8 min with no teardown; the
    fingerprint reads the same twice per disc (CD-i CD-R 1/1/288,450; audio CD 1/12/198,790).
  - ✅ **Regression round (rig, 2026-12-12, Main `d49d4f1d`):** audio CD (cold start, and
    after the unseen swap) plays; audio CD → encrypted DVD (TFA) swap: `TOC differs`, one
    mount, menu decrypts and plays; DVD → CD-i with the tray seen open: `disc removed`, one
    mount, `DRIVE BUSY` from 31 s, film at ~87 s, 0 drops. ⚠ That run showed `DRIVE BUSY`
    **blinking** (3 of 12 frames missing): a 2-7 s probe blocks the Main's 1 Hz refresh, and
    the core's decay was 3 s. Raised to 12 s (`host_flags_tb` [H8], red R12;
    `dev-cdiphys3`). ⏳ HW for the 12 s hold. Not tested: a physical White Book VCD (no
    disc to hand; it shares the CD-i's VCD source and the probe order is unchanged). ⏳ Unreproduced:
    three early runs raced to block ~14,144 and played audio only (`vid_err`); not seen since.
  - **A drive that reads zeros (rig, 2026-12-12/13).** The rig's drive (Dell DW316, USB)
    with the CD-i CD-R answers READ CD with the right sync and header, **every byte after
    the header zero, and GOOD status**; READ(10) and `CDROMREADRAW` do the same. Not the
    build: the same film plays from the `.cue` on SD. **MEASURED (2026-12-13, scripts on
    the rig):**
    - **The stuck mode.** After a read far out on the disc then ~6 s idle (4 of 4
      trials), or right after the CD-i probe's own MPEG samples at ¼/½/¾, sectors near
      the **start** of the disc read blank and **stay** blank; far sectors still read.
      Reading continuously keeps it healthy (15 s polled at 0.5 s: clean). Waiting does
      not cure it (40 s), nor does a START UNIT alone, nor SET CD SPEED (refused, sense
      `02/04/01` "becoming ready"). **A STOP then START UNIT cures it, 4 of 4, ~3.2 s.**
      (The earlier reading, "ranges flip between blank and clean within seconds", was
      this mode seen through reads that happened to keep the drive busy or not.)
    - **The start-LBA mode.** A read that *starts* at LBA 16 is blank, one starting at
      15 is not.

    What it broke, and the fixes:
    - The probe refused the disc on a cold start (the label read blank), and once the
      first-frame check below existed, every cold start: the check reads LBA 0 right
      after the far samples, which is the trigger. `cdi_read_label()` re-reads a blank
      label from 15, then respins (`cdi_respin()`) and reads once more; the first-frame
      check respins once on a blank frame. Still blank = "could not read" (-1, retried
      next scan), never "not CD-i". Gates: `dvd_cdi_test` [10]/[10b], [11]/[11b],
      [12]-[12c]; red `cdi-stale16-*`, `cdi-first-*`, `cdi-label-no-respin`.
    - Cold starts ended in `UNSUPPORTED IMAGE` (`vid_err` 1792, pickups 0): the blank
      frames had GOOD status, so they went straight to the decoder. Now
      `vcd_src_read()` heals each blank frame (`heal_blank_frames()`): an immediate
      re-read starting **one sector early**, then **one respin per call** and a re-read,
      then served as read with a log line in `/tmp/dvd_report.log` (`DVD_VCD: sector N
      ...`; the Main's stdout is `/dev/console`, seen by no one). A respin that did not
      help switches respins off for 256 calls, so a disc that really is blank somewhere
      costs one respin, not ~3 s per window. ≤ 12 re-reads per call. Drive source only.
      ⚠ **Blank on the disc itself (HW, 2026-12-30).** This said it cost a good disc nothing, since a VCD's empty
      sectors were thought to be Form 2 with a non-zero subheader. The HFRO image has none in 288,450, but two of three
      White Book images here have sectors 0-15 blank in exactly this way, and one its last 150. On the first physical VCD
      every read of block 0 then cost a respin and ten 0.5 s waits: first picture 18 s after the core load, 29 s with
      the player firmware, which reads block 0 three times. A blank sector's content cannot tell the two apart, so
      `healthy()` reads one the disc never leaves empty, the span's 16th (`VCD_WITNESS`, the volume descriptor): the stuck mode
      blanks the whole start of the disc, so data there means the blank is the disc's own. It is then served at once, and so
      is the rest of its run (`VCD_RUN_MS`). First picture 9 to 11 s. A disc with a blank 16th goes the old way.
      Gates: `dvd_vcd_test` [19a]-[19e]; red `vcd-own-blank-*`, `vcd-witness-blank-ok`.
      Gates: `dvd_vcd_test` [14a]-[14j]; red `vcd-blank-*`, `vcd-respin-repeated`.
    - ⚠ **A first version broke a mid-core insert (HW, 2026-12-13).** It re-read with
      250 ms pauses (no respin) and took a frame the drive *refused* (zero-filled by
      `read_frames()`, sync and all) for blank, so in udev's storm each refusal drew 4
      more refused re-reads: the core waited **28 s** for one window. Worse, and older
      than the re-read: the label read in a gap in the storm, the disc mounted, its
      **first frame** was refused, and the core, which decides raw-CD vs flat file from
      block 0 alone (`raw2352`, `dvd_iso_reader.sv`), sat at the idle logo for good with
      no message. Now "blank" requires the CD sync, a refused re-read ends that call's
      re-reads ([14g]/[14h]), `dvd_cdi_probe()` waits (-1) until the span's first frame
      reads ([11]/[11b]), and the source re-reads the span's first frame, refused or
      blank, up to 10 × 500 ms (respinning once if blank) before serving it
      (`first_frame_guard()`, [15a]-[15c]); red `vcd-first-*`.
    - HW, respin build (Main `b5b24321`): 5 cold starts mount at 1.2 s and play, no
      blank frame logged; first picture at 15.3 s, **the same as the control Main
      `8e2a6488`** (15.3 s, A/B on the same drive state; the morning's 7.5 s starts were
      a faster drive state, both builds). ⏳ The mid-core insert on the respin build. DVD reads (READ(10) through libdvdcss) never showed
      this and are not covered. Whether other drives have the stuck mode is unknown; the
      fix only acts on GOOD-status blank frames, which a working drive never returns.

  - **`DRIVE BUSY` blinked in the middle of a mid-core insert (rig, 2026-12-13).** It
    lapsed for under a second at ~27 s and came back at ~53 s. The message is raised by two
    slow scans (≥ 1 s), but the scan is skipped while the core waits on the read-ahead
    ring (`dvd_ra_source_busy()`), so nothing refreshed it. First fix: hold a message that
    is already up while `dvd_ra_wait_ms()` (new, `dvd_readahead.cpp`: how long the core's
    current request has waited on the ring) is ≥ `DVD_PHYS_BUSY_MSG_MS`. Superseded by the
    next bullet.
  - **★ `DRIVE BUSY` sat over a healthy film (rig, 2026-12-19, PAL RGB through a
    RetroTINK-6X).** A cold start a minute after the disc went in: the drive's scans stayed
    slow (3.7 s) AFTER the mount, two of them raised the message, and it stayed over the
    warning card and the film's opening for ~20 s at 25 fps, 0 lates, while the ring's
    waits were all 100-260 ms. The black start before the card, where the core had waited
    1.0-3.1 s at a time, showed nothing. **Rule now** (`dvd_phys.cpp`, commit 2b188f46):
    slow scans raise the message only while nothing is mounted (ours or the user's file,
    `foreign`); once mounted, the core waiting ≥ 1 s on the ring inside the 180 s insert
    window raises or holds it, and it clears `DVD_PHYS_RING_HOLD_S` = 3 s after the last
    such wait (a message raised before the mount is cut back to that too). Accepted: a cold
    start whose spin-up stalls the core ≥ 1 s shows it for that wait + 3 s, on a screen
    that is black anyway. Gates: `dvd_phys_test` [21]-[21i] (new [21g] mounted slow scans,
    [21i] the user's file); 12 red `phys-busy-*` mutations, each caught by its own case.
    **✅ HW** (Main 2b188f46, timestamped logger on the rig beside the capture): insert while
    the core idled, mount at +20 s, the first ≥ 1 s wait 4.5 s later raised it, it showed on
    the black screen and over the stalled card for ~20 s, cleared once the waits stopped,
    and the film played clean (25 fps, 0 lates). The same run showed the blank-sector
    re-read working: sectors 4249-4255 read back blank, clean after a respin or a re-read.
    ⚠ A capture lesson from the round: the core draws the popup relative to the active
    window, so on the idle raster it sits ~165 px (720p capture) lower than over a 288p
    picture. A detector cropped to one position reads "absent" at the other, and an untimed
    log can't place a raise before or after the first picture. One run was misread as "the
    core hides it before a picture" for exactly those two reasons; a throwaway Main that
    forced the flag on the idle screen disproved it.
  - **The film starts at its first file, past the player program (2026-12-13).** From a
    cold start the rig took ~18 s before the first picture: the disc opens with the
    CD-i player program and its audio (`CDI/ALL.RTF`), read at 1x and played as junk
    or silence. `dvd_cdi_probe()` now walks the Green Book file system and hands
    `dvd_vcd_open()` a start hint (`dvd_vcd_set_start()`, used once by the next open, then
    cleared, so no later mount inherits it): the extent of the **lowest-addressed file whose
    first sector is an MPEG pack** (`dvd_cdi_mpeg_sector()`), and the served span is
    shortened to begin there. The disc label has no root record: the path table size and
    address are at user-data bytes 136 and 148 (big-endian); directory records are ISO
    layout (extent BE at 6, size BE at 14, name length 32, name 33). HFRO disc 1: path table
    at 2268 (36 bytes); directories root 2269, `CDI` 2273, `MPEGAV` 5217; files
    `ALL.RTF` 2326, **`BUMPER.DAT` 4249 (the warning card, the first MPEG)**,
    `NINTRO`/`PINTRO` menus 5016-5216, `MPEGAV/MUSIC01.DAT` 5218 (the film). So playback
    starts at the card, as the CD-i player does. Every bound is the spec-sized walk's
    (path table ≤ 2048 bytes, 64 directories, 8 sectors per directory, 512 files), and
    hitting any of them, or any unreadable/malformed record, gives up **visibly** (a
    "film start not found (<why>)" line in `/tmp/dvd_report.log`) and plays from the
    disc's first sector, the old behaviour. The first-frame check reads the hinted
    sector. Drive route only: a `.cue`/`.bin` still plays the whole track (fast from SD).
    Gates: `dvd_cdi_test` [13]-[13m], `dvd_vcd_test` [7g]-[7i], `dvd_phys_test` [11b];
    red `cdi-start-*`, `cdi-*-truncated`, `phys-cdi-start-*`, `vcd-start-*`.
  - **★ The fast start showed the card cut off: a CORE bug, not the Main's
    (2026-12-13).** On the rig's Interlaced output the card froze after ~4 macroblock rows,
    green below, until the film. Same with a trimmed `.bin` starting at 4000 or 4249, so
    not the drive or the hint. What it was **not** (each measured): the demux (alone in
    sim on the real sectors: all 13,085 video bytes out); the decoder (the ES decodes at
    66 dB in `trick_decode_tb`); the 33-bit wrap (the intro's SCR is 2^33 − 33,596 and its
    PTS 0 / 3600, but a copy with every SCR/PTS shifted by 2^32 cut identically); the
    watchdog. **The tell:** the cut moved with the image's start offset and sat exactly at
    a 2048-byte read-block boundary of the raw stream (decoding the ES truncated there
    with ffmpeg matches the board to one macroblock). **The cause:** the intro is
    352×288, so on a 15 kHz raster the native-288p verdict (`pal_detect` `sif`,
    `p240_eff = interlaced_eff & sif`) flips on its first sequence header, a few ms after
    streaming starts. `dvd/mode_realign.sv` took that edge for a mid-title Video Output
    change: a reader re-align to `lin_blk` plus the flush trio. The decoder lost what it
    had not parsed and needed a new sequence header, and this intro has exactly one (an
    I and a P picture, then 760 audio-only sectors). `Video Output = Progressive` (no
    edge) showed the card whole on the same build. By the same mechanism every VCD on an
    interlaced rig loses the start of its first GOP, unseen (inferred, not measured on a VCD). `docs/mpeg1.md` had
    claimed the verdict "lands inside the mount flush window"; it never did. **Fix:** the
    *mount window* in `mode_realign` (its header): an edge between a mount and the first
    `video_live` HIGH at least `MOUNT_SETTLE` (~2.4 ms) after it raises no re-align and
    no fallback flush. The settle time skips the old content's stale HIGH and closes the
    window even if `video_live` never drops. Gate: `run_mode_realign.sh --red` (arms
    [18]-[20], mutations W1-W4, each failing exactly its arms). ✅ HW (rig, 2026-12-13,
    core `dev-cdiphys4` + Main `ee26a40c`, Interlaced): the CD-i CD-R from the drive, cold
    start: mounted at 9 s, film start 4249 logged, the card **whole** at 288p ~9 s later
    and held; t4000 `.bin` whole, then the film. Regressions vs the control core
    `dev-cdiphys3` on the same schedule: the HFRO `.cue` from its start (same `lates`,
    514 = 514, both pass the card and reach the film), a mid-film Video Output
    Interlaced → Progressive → Interlaced round trip keeps decoding (pickups climb through
    both edges, as on the control), and a DVD (BBB menu) on Interlaced plus the same round
    trip: 0 lates, 0 drops.
    At 240p, `mister.py shot` often returned a frame lit only in its top ~30 rows,
    black below (4 of 14 mid-film shots; the control core too). Explained by the
    maintainer: the rig's analog output was set to NTSC and HFRO is PAL. Not a
    defect of this change. The re-align edge comes from `p240_eff`
    (`interlaced_eff & sif`), not from PAL/NTSC, so a PAL analog run takes the same
    path through the mount window.

**Known limitations / next steps:**
- ⏳ A build to the reporter: their Italian disc may differ (e.g. a segment per chapter;
  the fix makes no assumption about the count). Ask them for `tools/vcd_timeline.py`'s output.
- `run_stc_freerun.sh` (untouched `disp_sched`): green; its mutation stage did not finish
  inside an hour on this run. `main/tests --red` failed once while Quartus was compiling
  (log not kept), then passed twice.
- No sim gate drives a two-segment stream through the whole audio chain + scheduler; the
  junction's timing is proven per module and on the rig.
- `jn_timeouts` is not in telemetry yet.

## 3c. Track stops and a flat file's exact total (2026-12-22, PR #215)

Two uses of the track table, format v2, that the DVD-VR timeline brought in
(`docs/dvd_vr.md` §8, `docs/cdda.md` "Track table format v2"). The first needs our Main. The
second is worked out by the core itself since the firmware model (`docs/firmware_model.md` §4q
"Job 4"), so it holds on stock Main too; Main's table wins when it sends one.

- **Track stops on a multi-track VCD span** (`main/support/dvd/dvd_vcd.cpp`). The span
  already joined every consecutive data track. Now its movies become stops: track 1, the
  short filesystem track, merges into the first movie, and tracks 3..N add a stop each at
  `sector × 2352 / 2048` (floored, as the audio CD's). Kind 2 and no rate, since the core's
  fixed CD geometry is exact. The core then gives Next/Prev between movies, a per-movie bar
  and clock, FF/REW clamped at the movie's edges and `TR n/N`, all the audio CD's rules.
  Sources: the drive's TOC walk, and a `.cue`'s layout, which now lists its VCD data tracks
  at INDEX 01 as it did an audio CD's (`dvd_vcd_set_tracks`). Not sent: one movie (nothing
  to skip between), and a CD-i film start (`dvd_vcd_set_start`), whose tracks are not
  movies. Tests: `dvd_vcd_test` [16]–[18], `dvd_cue_test` [4d2]–[4d4]/[8b2], arms `vcd-toc-*`,
  `vcd-phys-*`, `vcd-cdi-keeps-tracks`, `vcd-close-keeps-table`, `vcd-src-tracks-sticky`,
  `cue-vcd-*`.
- **A plain `.mpg`/`.VOB`'s exact running time** (`main/support/dvd/dvd_flat.cpp`,
  integration step 72). At mount, the earliest head PTS to the latest tail PTS (plus a
  frame), over the file's size, is the rate `lin_rate` uses from the first frame (kind 3,
  `host_blk10`) instead of measuring as it plays. Three samples inside the file must each
  agree within a quarter of the running time, so a concatenation whose clock restarts is
  not timed wrongly: it keeps the measured model, logged. Real SVCD files match ffprobe to
  within 0.1 s. Tests: `dvd_flat_test`, arms `flat-*`.

## 3d. Menus, chapters, audio streams (firmware, 2026-12-28)

The disc's own tables, read by the player firmware at the mount. The Main needs to know nothing, so a whole-disc `.bin`
has all of this on a stock Main; a lone "Track 2" `.bin` has no tables and stays linear. Contract with the reader and the
demux: `docs/firmware_model.md` §4s.

**Tables** (`dvd/fw/rd_vcd.h`): INFO at address 150, ENTRIES at 151, the menus' lists (PSD) from 184, and a VCD's extended lists
from `EXT/PSD_X.VCD` (an SVCD's PSD holds its button areas itself). Sized to the White Book's most: 98 films, 500 entry points, 1,980 segments, 512 KB of lists.
- **A sector's place in the file is not its address.** Rips in several files keep or drop pregaps, so each address is looked up by
  the sector's own header. One that cannot be found refuses the tables, and the disc plays end to end as before.
- **The entry points replace the Main's track table** (`TOC_FORCE`, `dvd/toc_store.sv`). The Main's has the films' starts only,
  and it may arrive after ours, so the firmware checks and writes its own again.
- **`TRACKS.SVD` is not used.** It exists in two layouts that nothing in the file tells apart (a real disc here has the older one).
  Which streams a film has comes from the demux instead: `ps_demux.strm_seen`, streams met since the last jump.

**Menus** (`dvd/fw/pbc.h`, the rules at its top). Up/Down steps a number, Select takes it, digits work directly (a second digit
within 1.5 s when the list has that many), Return and, in a selection list, Next/Prev follow the disc's links, Menu goes to the last selection list and Title to the
first. A key starts the list's wait again, so stepping through a menu never runs into its timeout.
**Next/Prev in a play list** go to the list's next (previous) item, and only from the last (first) one to the list's link; an SVCD first steps
over the entry points inside the item, and not back past the entry an item starts at (White Book A.III.3; SVCD A.3). The first version followed
the link at once and `tools/vcd_model.py` had the same misreading, so every random disc agreed; no real disc here has a list of two items to show it.
Where a list has no such link, the entry points are stepped instead of nothing (ours). A list's play time holds for each of its items.
A list with button areas (an extended list) gets its choice lit through the DVD highlight registers, and the arrows go by position:
the nearest box within two across for one along, else the numbers are stepped. The boxes of one row are seldom level to the line (QG0012's
differ by a line or two), so without that cone Up walked along the row. Two things the box needs that a DVD's does not:
- it draws with **no subpicture under it** (`sp_on_q` takes `hl_use_e & vcd_menu`). `subpic_blend` paints only where `ov_on` is high, which was
  the subpicture's area alone, so on a VCD the box was armed and never seen (first HW round);
- its corners are on **the overlay plane**: 704 across whatever the picture's width (§3e), and the decoded picture's own lines.
`Disc Menus` Off plays straight through; switched while a film plays, the film goes on. Three choices that are ours:
- a silent still is shown once however many loops the list asks for;
- a play list's own play time ends an item only when more than three seconds are left, because discs write the item's length there, rounded down;
- after a scrub into another film, the list's item follows the viewer.

**Audio.** The Audio button steps the stream as recorded, its left channel, its right, then the same of 0xC1 if the film has been
seen to carry one. Left and right are always offered: a disc with a language a side is as a rule marked plain stereo.
The channel is picked on the decoder's output in `emu.sv` (`vcd_ch`), ahead of every PCM consumer. A film without the chosen second
stream falls back to the first after 2 s.

**An SVCD's clock** (`SEARCH.DAT`; `rd_vcd.h` `sr_*`, contract `firmware_model.md` §4s). The clock was 75 sectors a second on every raw disc,
exact on a VCD and wrong on an SVCD, whose stream is variable-rate: on a real one (140 sectors a second) a film of 58 s read 1:47, and a 10 s
jump went 5. The disc's own table has the sector for every half second (two seconds on that disc, so the interval is read, not assumed).
Elapsed, total, preview, D-pad jumps and the held scrub all go by it.
- ✅ On the rig (2026-12-29): the intro reads 0:57 and Right moves it 10 s; a jump past its end goes on to the next film.
- Checked against that disc's timestamps, all eight films: within 1 s of the film's start everywhere. The table's *running* total loses
  about a second a film (9 s after eight), so times count from the film's start.
- **Not covered:** an SVCD without the file (the specification lets some leave it out) and a lone "Track 2" `.bin`, which has no tables: the constant rate,
  up to twice too long.
- The end-to-end bench found that a Main table with as many entries as ours went unnoticed; ours is now known by the store's table count.

**Auto Pause.** An author can mark a sector, and the player stops on its picture: a play list's film for a time the list gives, a selection list's
until Play. Slide shows and lessons use it. The mark is a bit of the sector's submode, which only the reader sees, so it travels: reader
(`trig_o`) → the next video time out of the demux (`dvd/cd_trig.sv`) → the firmware (`pb_trig`), which pauses when the clock gets there.
The status line stays down, for the pause is the film's.

**Fast forward and rewind** at the DVD's speeds and with its code (`trick.h`), on a VCD, an SVCD and a lone track. There is nothing to walk, so the
firmware jumps by time (`own_trick`: `SEARCH.DAT` or the constant rate) and the reader plays from there until the ES filter has let one whole I
picture through. Before this FF/REW held was a scrub there; it still is with `Trick Play` Off, in a menu's film and in a flat `.mpg`.
- **Gate:** `run_vcd_trick.sh --red`: both features over discs of real MPEG packs, with the reader, demux, filter and CPU. Every segment's
  bytes must be exactly the first I picture at or after its place. It found two faults nothing else could: Next pressed during a hold ended
  the hold and was then lost to the track table's code, and behind a slow disc the clock ran one step late.
- ✅ On the rig (2026-12-29): QG0012 held through all five speeds both ways, pictures clean; release goes on from there; REW runs into 0:00 and
  FF into the film's end (then the menu); Next during a hold follows the list. The SVCD through its intro. `Trick Play` Off: a held key is one 10 s jump.
- ✅ Auto Pause on the rig, a `vcdimager` disc of numbered frames: a mark at 5.0 s stops on frame 149 (4.97 s) for the list's 3 s; the
  selection list's mark at 4.0 s on frame 119 until Play, and Next leaves it too.

**Verified in simulation:** the C against `tools/vcd_model.py`, an independent reading of the format, over random discs of twelve kinds with
random keys, and over four real ones (`run_vcd_fw.sh --red`); reader, table store and CPU together (`run_vcd_player.sh --red`);
the `emu.sv` seams (`tools/check_vcd_wiring.py --red`, `check_fw_io_wiring.py`).

**A menu's still after a film** (`dvd/mode_realign.sv`, `dvd/pal_detect.sv`, `dvd/resample_addrgen.v`). QG0012's menu is 704x480 and its films
352x240, so each step between them changes the analog raster, and the change came late enough to flush the only picture a still has.
- After a jump the decoder is still blocked on the old item's pictures. They show first, so "the first picture" is the film's, and only then is the
  still's header read. The window that suppresses the re-align therefore runs 0.3 s (`ITEM_TAIL`) past it, under a 0.15 s blank.
- With the reader parked at an item's end a raster change never flushes: there is nothing to refill from.
- A held picture is repeated in the form the raster scans now, not the one it was first shown in (`held_raster_tb`).
- ⚠ A Video Output change within 0.3 s of a menu choice gets no re-align.

**The old picture at the new width** (found on the rig 2026-12-29, CSVCD: its intro is 480 wide, its menu 704). `mb_width` is the line stride
of every memory address and comes from the latest sequence header, which the decoder reads while the old picture is still on screen, for as long
as the new one takes to decode and come due. Until then the old one was shown sheared, and green from 480/704 of the height down. The
picture's own width now travels with it (`motcomp_picbuf.output_mbw`, the PTS tag's route); `resample_addrgen.geom_stale` compares it with the
stream's, and `emu.sv` shows black until a vsync after they agree. Any stream whose width changes had this, a DVD's too; one with a single width
never sees the signal. Showing the old picture at its own stride was the alternative: every size after the walker (raster width, crop,
overlay maps) follows the header too, so it would have meant a second copy of all of them. Gate: `run_geom_stale.sh --red`.

**✅ On hardware (2026-12-28, images, scored from screenshots and HDMI capture):** QG0012's menu by number, digits, arrows and Select, its
box lit and exactly inside the frames drawn on the picture, on 480i and Progressive; timeout, Return, Next, Menu; seeking inside a film; Disc Menus Off.
CSVCD (PAL SVCD): the 7-item menu and both streams. A PAL VCD 1.1: its 7 chapters. An authored SVCD with four tones: all six
Audio choices play the right channel of the right stream, and the popup names it. An authored disc of stills
(`vcdxbuild`): a menu that times out into a slideshow of both sizes, 4 s each; the slide with sound plays all 6.0 s of it, then waits its 4.
On a stock Main too: QG0012's menu, box and chapters, and CSVCD's menu and films.
⏳ A physical disc, and by eye on a CRT.

## 3e. Subtitles: SVCD (OGT) and CVD (firmware, 2026-12-28)

An SVCD can carry four subtitle streams, a CVD four of another kind. Both are 2-bit bitmaps in 0xBD packets, close to a DVD's but
coded differently. The firmware writes each one again as a DVD subtitle unit, so `spu_decode` and everything after it (palette, scaling,
overlay geometry) is the DVD's, unchanged.

```
ps_demux (0x70 + stream, or 0x00-0x03) -> cd_sub.sv, one byte -> pbsub.h: ring, convert, send -> cd_sub.sv -> spu_decode
```

- **The path is a one-byte mailbox** (`dvd/cd_sub.sv`), and the demux waits for it. No block RAM. The firmware takes about 70 cycles a
  byte, 250 KB/s when nothing else is converting, against the whole disc's 325 KB/s.
- **The Subtitle button** steps over the streams met so far (`strm_seen`), then off; off at every mount.
- **A unit is sent up to 91 ms ahead of its PTS and never before the one before it is due:** `spu_decode` holds one waiting unit, and a
  second one overwrote it (found by the end-to-end bench, two pictures 100 ms apart).
- **⚠ The overlay plane is 704 wide, not the picture's width.** An SVCD's subtitles are placed on 704x480 (704x576), which lies exactly over the
  480-wide picture; the first version took them for picture pixels, so a line of text came out half as wide again and ran off the right edge
  (VLC does the same). A CVD's text goes up to 704 over 352. `emu.sv` now gives `crt_ov_map` a source of 704 columns on every raw disc
  (`ov_src_mb`); the target stays the picture's window or the filled 720. On 480i the text keeps all its columns; on Progressive the window is
  480 wide, so a third of them goes. A menu's number box is placed on the same plane.
- **A page may have no picture (OGT).** One with the last picture's page number changes its colours, place, time or lit areas; any other takes the
  old picture away. A recoloured page is the same DVD bitmap sent again with new commands (`sb.end`), over itself, so nothing blinks. A page
  that changes only the areas sends nothing.
- **Lit areas (karaoke).** Up to two boxes inside the picture have four colours of their own. A DVD unit has no such thing that `spu_decode` reads, so
  the first is the DVD menu highlight (`nav_pci`'s rectangle, colours 12-15) and the second a rectangle of its own (`dvd/cd_hl2.sv`, colours 0-3,
  OUT words 25-27). They change at their page's time, to 23 ms. So on a raw disc an armed highlight is never a DVD button (`!raw_mode_w`).
- **Not done:** scrolling a page in (it is shown at once), which the specification leaves to the player, and CVD's highlight commands.
- **⚠ Visits are long on purpose.** The firmware's main loop evicts the converter from the 4 KB instruction cache, and loading it back
  costs ~1,000 cycles a visit. Visits of 5,000 cycles waste a fifth, visits of 1,000 half. So **while a unit is on its way a pass is
  up to ~10,000 cycles (0.4 ms), not 5,400** (`firmware_model.md` §4b). The limit comes from the overlays, which reload in 1.2 ms; an overlay
  drawn meanwhile makes one pass 15,500. With no unit on its way a visit costs ~500 cycles, once a millisecond.
  Three earlier shapes were too slow: state in DDR3 (36,000 to 64,000 cycles a visit), state copied to the stack each visit (one byte a visit),
  and a slice of 1,500 cycles (four pixels' codes a visit).
- **Cost:** 84 of the TCM's last 112 bytes, 150 KB of XDATA (a DVD-VR table's room is shared), and nearly all the code space:
  the 64 KB image was full with it (120 bytes left), so it is 80 KB since (`firmware_model.md` §4c).
- **Bounds.** Pictures up to 65,535 bytes and 720x576. ⚠ One that is longer than 52 KB as a DVD unit (`spu_decode`'s memory) is left out
  and raises the firmware fault. Only a screenful of noise is: 480x400 random pixels. Subtitles are a few KB.

⚠ **No real disc has been tried.** SVCD subtitles are described in the Super Video CD specification (1.0, V.5), and the converter and its test
model follow that. The first version had followed VLC's `svcdsub.c` and shared its mistakes, as did the tests built from it. CVD has no
description; that part still follows VLC's `cvdsub.c`.

⚠ **The colour order is a decision.** The specification has Y, Cb, Cr, opacity. VLC's notes on the format, taken from discs, agree (Y, U, V); VLC's
code reads Cr before Cb. We follow the specification. Grey text looks the same either way. If a real disc shows red where blue should be, it is this
(`sb_cal`, `dvd/fw/pbsub.h`).

**Verified in simulation** (`run_vcd_sub.sh --red`, 27 mutants): random pages of both kinds, whole, damaged, too big, without a picture and with lit areas, against
`tools/vcd_sub.py`'s own reading of the specification and `tools/spu_ref.py`; and reader, demux, mailbox, CPU and `spu_decode` together, bitmap for bitmap.

**On hardware (2026-12-28):** the first version, with an authored SVCD whose text was placed for a 480-wide plane. The version above:
✅ 2026-12-29, an authored SVCD (704 plane, two streams, a highlighted run of words, a red border on the edge): the border is at x 41 to 678
on 480i and 28 to 453 on the 480-wide Progressive raster, y 300 to 429, which is 40 to 663 of 704 exactly; colours, both streams and
the clearing on time. ⏳ A real disc with subtitles.

## 4. Tests

One entry point: **`bench/dvd/run_vcd.sh`** (raw reader TB + MPEG-1 demux TB + full
chain in free-run and `+SCHED` modes; generates the PCM golden from the committed
audio-ES fixture). Committed fixtures (`bench/dvd/test_vobs/vcd_*.hex`,
`svcd_slice*.hex`) are cut from a real PAL VCD + a synthetic ffmpeg NTSC-SVCD wrap by
**`tools/vcd_fixtures.py`** (`VCD_TRACK_BIN=<track2.bin>`), which cross-checks the ES
goldens against `ffmpeg -c copy` at generation time. Plus: `crt_ov_map_tb`,
`resample_chain_tb +hfill` variants, all existing demux/reader/MP2 regressions.

## 5. Known limitations (v1)

- ~~**No menus / PBC / segment stills**~~: done 2026-12-28, §3d, wherever the disc's tables are in the image.
- **Multi-track discs**: a physical disc or a `.cue` serves the first run of
  consecutive data tracks as one stream. With our Main, Next/Prev step between its movies
  (§3c), and so they do on any Main in a whole-disc `.bin` whose tables are read (§3d). Otherwise, pick a later movie's `.bin`
  directly. CD-DA audio tracks are not playable. ⚠ A **hybrid single-bin picked directly whose tables cannot be read** still
  streams its CD-DA tail (the deblocker drops
  all-zero sectors, but ~1 random PCM sector in 512 passes the Form-2 test and
  reaches `ps_demux`); its `.cue` excludes the tail.
- **2336-byte sector images** (Mode-2-without-sync rips) are not detected when picked
  directly. Through a `.cue` (`MODE2/2336`) the Main re-inserts the 16-byte
  sync + MSF + mode prefix, so they play.
- ~~**23.976-coded NTSC film VCDs play ~25 % fast**~~: out of date, measured on the rig 2026-12-28. A 23.976 fps VCD made with
  `vcdimager` shows 23.975 frames a second with no lates or drops, on the build before the menus too: the display schedule goes by
  PTS and the sequence's own rate, not by the film detector.
- ~~**HUD time blank/zero in linear modes**~~ — **FIXED 2026-09-03** by `dvd/lin_rate.sv`
  (§3a). It is an estimate from the file's measured rate, not a decoded timecode: on a
  bursty VBR file it drifts against real time within the file, and it leads the picture
  by the decoder VBUF (~1–3 s). An SVCD with its tables uses the disc's own times instead (§3d). With our Main, a `.mpg`/`.VOB`'s TOTAL is exact from the
  first frame (§3c); elapsed is still position over that mean rate.
- ~~**D-Pad Seek is inert on flat `.mpg`/`.VOB`**~~ — **FIXED 2026-09-03 (issue #39)**,
  same module. The residual caveat is accuracy, not availability: a 10 s jump on a
  bursty VBR file can land ±20 % out, and on a max-rate SVCD the fixed CD geometry can
  still fall short because the mux is VBR.
- ~~**No HUD at all on a VCD, and a HUD clipped at the right edge on an SVCD, with
  `Video Output = Progressive`**~~ — **FIXED and ✅ HW-CONFIRMED 2026-09-14**. The progressive (HDMI) path
  deliberately leaves the DE window at the decoded size and lets ascal scale it, so a VCD
  presents a 352×240 window and an SVCD a 480×480 one, while the HUD, the seek bar and the
  idle logo were all authored against a fixed 720×480. Interlaced was unaffected (the SIF
  fills restore a 720-wide line there). Consequence to know: below a 544-wide window the
  status line renders at the **1x glyph pitch**, so an SVCD's text is narrower than a DVD's
  (a VCD's has a DVD's shape: its rows are half as high too since 2026-12-28). Detail: `docs/transport_hud.md` "The window is not the raster",
  gate `bench/dvd/run_ov_geom.sh`.
- **Bare `.m2v` is still linear-only** — and structurally so, not by policy: no packs
  means `ps_demux.saw_pack` never asserts, so `lin_seek_ok` is 0 and neither the D-pad
  nor Fast Fwd/Rewind engage. See `docs/dvd_nav.md` §2b for what enabling it would take.
- **EOF tail**: the final partial 2048-block may emit a few stale in-window bytes —
  end-of-play junk, harmless.
- IEC 61937 MP2 bitstreaming unchanged (still not implemented). ⚠ STALE AS WRITTEN:
  passthrough mode no longer SILENCES MP2 — since PR #79 it decodes MP2 and sends PCM,
  as on DVD. See `docs/iec61937.md`.

## 6. HW gate checklist (✅ core gate passed 2026-08-24, user report)

- [x] Real VCD: plays with correct pitch and A/V sync; seeking works as expected.
- [x] SVCD: looks good on HDMI **and** analog (the 480→720 fill confirmed).
- [ ] NTSC VCD 29.97 cadence (the confirming discs' standards weren't itemised).
- [ ] 16:9 anamorphic SVCD DAR latch (no such disc tested yet).
- [ ] DVD regression pass on the RELEASE build: an ISO with menus + a flat
      `.VOB`/`.mpg` (now seekable) + a `.m2v` (still linear-only); DVD 704/544
      sub-D1 disc now fills on analog.
- [ ] CSS-encrypted ISO still warns (scramble detect untouched on the MPEG-2 path).
