# DVD-VR recorder discs — design record

> **2026-12-26:** an *image* is now read by the core's own firmware too (`dvd/fw/rd_udf.h`, `rd_vr.h`;
> `firmware_model.md` §4q), so it plays on stock Main. `MiSTer_DVDcss` still claims it first when it runs, and
> physical discs still need it. This page's findings about the format are the specification of both.

Status: ✅ **MERGED (PR #213, 2026-12-22; rebased onto `main` 2026-12-01, the original
Sept 2026 `feature/dvd-vr` was never pushed). Host-proven RED/GREEN against two independent
oracles and two real recorder discs' files; ✅ HIL on rig 236 with an image (2026-12-01,
§7); ✅ the D2 −RW in the rig's drive, TFA as the DVD-Video control (2026-12-21, §7);
✅ by ear (the maintainer, D2 from the drive: every mode change and the 240p switch);
✅ the clock on mixed-mode discs: the VR timeline (§8), MERGED PR #215, ✅ HIL
2026-12-23.** One RTL change, generic to per-picture-PTS streams:
`dvd/prov_scan.sv` (§6 "A/V after a seek").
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
(the mount job's probes, `dvd/fw/rd_mount.h`). Linear playback, pause, PTS-rate
seek (`dvd/lin_rate.sv`), scrub and the HUD clock all come for free.

**No RTL change and no seed re-roll.** Existing core releases work with the new Main.
This is why `` `CORE_VERSION `` was deliberately left alone on this branch (no netlist
change, no core build), on the rebase too: `docs/versioning.md`'s "`dev-<slug>` first"
rule exists because the string is in the netlist, and setting it here would only re-roll
a seed for a core nobody builds. The Main carries its own provenance
(`MiSTer_DVDcss.json`: commit, branch, dirty flag). The HIL round ran on `main`'s core.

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
- Scope: a single Type-1 **or Sparable** partition map and 2048-byte blocks. Short and
  long allocation descriptors, File Entry and Extended File Entry, and in-ICB data are all
  handled.
- **Beyond libudfread** (both are fixture variants with RED mutations):
  - **Deleted directory entries** (FID characteristic `0x04`) are skipped. libudfread's
    `_parse_dir` skips only parent entries. The oracle run showed it: `udfls` listed a
    deleted `VR_MOVIE.VRO` and resolved the name to it, reporting the IFO's size for the
    movie.
  - **Allocation-extent continuations** (extent type 3 → an AED, tag 258) are followed,
    and extent types 1/2 read as zeros. A heavily edited DVD-RAM VRO can outgrow the
    ~230 short_ads that fit in its File Entry.
- **Refused by name, never misread:** Virtual/VAT (sequentially written DVD-R VR) and
  Metadata (UDF 2.50) partition maps. A misread serves garbage to the decoder, which is
  worse than a line in `/tmp/dvd_report.log`.
- **★ Sparable: MEASURED on a real −RW recorder disc (2026-12-20), then supported.** The
  old open question ("−RW recorders are believed to be Type-1 in restricted-overwrite
  mode") was wrong. A Sylvania DVR90DEA writes its −RW VR discs as **UDF 2.00 with a
  Sparable map**: packet length **16** (UDF 2.01 says 32; a DVD ECC block is 16, so the
  reader takes whatever the map says), two 512-entry sparing tables (LBA 288 and 8544),
  nothing remapped on a fresh disc. Unfinalized and finalized discs are laid out the same.
  Until this change the reader refused the disc, so **no −RW disc from this recorder
  would have played.**
  - A Sparable map is Type-1 plus a sparing table moving whole packets to spare blocks.
    `dvd_udf.cpp` loads the table (the valid copy with the highest sequence number;
    entries ≥ `0xFFFFFFF0` are free or defective spares), sorts it, and maps every
    partition block through it (`part_abs`): metadata reads, and file extents, which are
    **split** where they cross a remapped packet so each run stays contiguous on disc.
  - No valid table copy → **refused**: the remaps are unknown, and a spared packet read in
    place would be stale data served as video. A remapped packet count is logged at the
    claim (`sparable partition, packet 16, N packet(s) remapped`), so a report from a worn
    disc shows the path was taken.
  - Also on that disc, and already handled: the VRO's ICB file type is **249** (UDF 2.01
    "real-time file"), not 5; and **allocated-but-unrecorded extents are listed after the
    recorded ones, past the file's information length** (they read as zeros and fall
    outside the size). The partition is **grown to fit the recordings** (231,360 blocks for
    D1's 448 MB), and the drive cannot read the disc beyond it: ddrescue's read errors on
    a recorder disc there are not damage.
  - ⚠ libudfread refuses Sparable, so it cannot be this path's oracle. The real disc is:
    see §7.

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
  MPEG-2 (IFO compression = 1), and **only inside a video PES payload** (`fix_aspect`
  walks the pack). ⚠ The first version scanned the whole sector, and the real −RW disc
  (§7) caught it: a video PES header ending `… 81 00 00` (header length 0) followed by a
  payload that opens `01 B3` mid-slice reads as a sequence header. That rewrote one byte
  of slice data 8 times in D1's 448 MB, a corrupt macroblock until the next I-picture each
  time. dvd-vr walks PES headers and does not do this. A start code straddling two packets
  is now missed, which costs one header's Auto aspect. ⛔ dvd-vr also rewrites MPEG-1, where those four bits
  are a *pixel* aspect ratio. That is a dvd-vr bug we do not copy, and the oracle check
  asserts the deviation rather than hiding it. The display-extension sizes dvd-vr also
  rewrites are not needed: the core never clips to them (`VID_MODE`'s clip bit is 0).
- A disc carrying **both** `VIDEO_TS` and `DVD_RTAV` is DVD-Video and is refused here,
  because its menus live in `VIDEO_TS`.

## 5. Integration

| Where | What |
|---|---|
| `main/integration/apply_integration.py` steps 66–71 (43–48 before the rebase) | include; `SD_TYPE_DVDVR 6` (5 is the physical VCD's); close on remount; mount arms **ahead of** step 6's CSS arms, so a UDF-only image never `dlopen`s libdvdcss on the way past; read arms A/B; tick |
| steps 49 and 64 | `SD_TYPE_DVDVR` added to the read-ahead defer arm and to the load row's "our source" test |
| `dvd_phys.cpp` | probe order DVD-Video → **DVD-VR** → VCD/SVCD → audio CD; mount via `DVD_PHYS_VR_SENTINEL` (in `dvd_phys.h` with the other two), which `dvd_phys_note_mount` treats as ours. The load row reads "DVD-VR disc in drive" with the disc glyph: a UDF-only disc has no ISO9660 label to read |
| read-ahead ring | the virtual stream is the ring's source; see below |
| Image extensions | `.iso` and `.img`. `.img` also goes through the VCD raw-sector test in the core, but a VR image is claimed by Main first |

**★ Decision (rebase, 2026-12-01): the VR stream sits behind the read-ahead ring like
any image.** Since the branch was written, `main` put every slot-0 source behind
`dvd_readahead` (`docs/physical_disc.md` "A plain .iso behind the ring"): one worker thread
owns the source and the poll thread only copies out of a ~32 MB ring, so a share's stall or a
drive's re-spin no longer freezes the core's data and the OSD. A VR image is a file on the
same shares and a VR disc is the same drive, so it gets the same treatment, at the
cheapest layer: the virtual stream, AFTER the IFO map and the aspect rewrite, is the ring's
source (`vr_src_read`), so the ring holds exactly what the core is served.
- `vr_src_read` keeps the ring's contract: a full window, unreadable sectors zero-filled,
  and -1 only when the FIRST sector fails (it used to fail the whole window on any error).
- The image is opened `POSIX_FADV_RANDOM`, as `open_plain_image()` does: the ring is the
  read-ahead, and the kernel's own is a transfer a jump has to wait out.
- `dvd_vr_close()` stops the ring **only if it started it** (`g_ra`). Every DVD-Video `.iso`
  passes a failed VR claim first (step 69 runs ahead of the CSS arms), and a blind
  `dvd_ra_stop()` there is harmless today only because nothing is running yet; it would
  not be if the order ever changed. RED arm `vr-stops-foreign-ring`.
- If the worker cannot start, `dvd_vr_read()` reads synchronously, as before.
- Rejected: ring-in-the-UDF-layer (caching raw image sectors under `udf_file_read`). It
  would cache IFO and allocation-descriptor reads the stream never revisits, and the
  aspect rewrite would run on every copy-out.

## 6. Limits and next steps

- ~~No chapter or next-recording buttons; the HUD clock wrong on a mixed-mode disc
  (maintainer, D2 from the drive, 2026-12-21).~~ **Addressed by the VR timeline, §8**
  (PR #215): a per-recording clock and bar from the IFO's own start/end PTM,
  and Next/Prev at every recording and every chapter mark; the HUD counts and announces
  titles (`TT n/N`, `TITLE n/N`). The cause, kept for the record:
  the flat path's clock was `dvd/lin_rate.sv`'s single measured rate (elapsed = position
  ÷ rate), which a disc running from ~10 Mbps (XP) to ~1.5 Mbps (SEP) breaks; the
  Sylvania also restarts PTS near 0 at every recording.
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
  - **★ Another recorder does (2026-12-20).** The Sylvania DVR90DEA (a Funai: its RDI
    packs carry `$$ FUNAI ELECTRIC CO., LTD. $$`) writes line-21 captions as DVD-Video
    `"CC" 01 F8` user_data, **one block per GOP**: D1 has 1,348 blocks (one per RDI pack,
    0 `GA94`), 4,077 non-null field-1 pairs, and readable caption text (the source was a
    captioned programme played out of the MiSTer at 480i). The recorder's own playback
    shows them on a CRT with CC1 on (the maintainer, by eye). That is the format
    `vld.v` already snoops, so the core should show them with no change.
    ✅ **HW (2026-12-21): the core shows them.** D1 on rig 236 at 480i with `Line-21 CC`
    on: captions on the CRT with CC1 (the maintainer, by eye). So "will generally NOT
    appear" depends on the recorder: the MTV disc's recorder used RDI only.
- **The join between recordings.** On the MTV disc the PTS **jumps forward** between
  recordings (+13.5 s, +117.6 s); on the Sylvania's discs every recording **restarts**
  its SCR and PTS near 0. Either way it is a discontinuity, and ✅ **HW (2026-12-21, D2,
  five joins): clean** — 0 lates, 0 drops, one audio re-arm per join, `av_drift` back
  within ±50 ms of its pre-join value inside a second. The one bad join was the raster
  switch, below.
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

  ✅ **HW (2026-12-21, D2: XP, SP, LP, EP, SLP, SEP on one disc).** Width changes
  (720→352) and the 480→240 height change both play with 0 lates and 0 drops; the
  picture switches to the native 240-line raster for the 352×240 recordings (screenshots
  720×240) and fills the width. **But the height change cost lip-sync**: its re-align is
  a seek, and every seek on a VR stream left the audio late — see "A/V after a seek"
  below. Over HDMI the same join reports the new size and nothing else.
- ~~A `00 00 01 B3` emulated inside a non-video payload would have one byte rewritten by
  the aspect fix (~5e-7 per sector, same as dvd-vr).~~ Wrong on both counts, measured
  2026-12-20: the false match straddles a **video** PES header and its payload, it
  happened 8 times in 229,804 sectors (3.5e-5), and dvd-vr does not do it. Fixed (§4,
  "Aspect"); the fixture's recording B now carries that sector's bytes.

### A/V after a seek (the provisional anchor, 2026-12-21)

**Field result.** D2's LP→EP join (480→240 lines) left the audio **~115–135 ms late**
for the whole EP recording; it came right at the next join. Telemetry: `play_err` held
at +442 ms, `av_drift` ≈ −115 ms, the anchor counters reset at the join (a flush), and
the same numbers on three runs. The HDMI capture agreed: against the disc's own decoded
audio and video (cross-correlated), the LP recording before the join read +140..+185 ms
audio-ahead and the EP recording +5..+55 ms, a ~135 ms shift on one capture chain.

**It was not the raster switch.** A plain Fast Fwd / Rewind inside one recording did the
same (`play_err` +306 / +193 ms, `av_drift` −290 / −180 ms). A DVD `.VOB` seeked the same
way on the same build: +33 ms. The raster switch only mattered because
`dvd/mode_realign.sv` turns it into a seek to the playhead (§6).

**Root cause** (10 ms telemetry around a seek, VR vs VOB):

| after the flush | VR | VOB |
|---|---|---|
| provisional anchor (`prov_seen`) | 22 ms | 138 ms |
| audio frames stale-skipped | 4 | 14 |
| `video_live` (first pickup) | 111 ms | 254 ms |
| first TAGGED pickup re-anchors | 446 ms, audio then +236 ms late | 714 ms, +33 ms |

`disp_sched` anchors the STC *provisionally* on the first video PTS after a flush; audio
is stale-skipped, primed and latched against that clock, and the first tagged pickup
re-anchors it to the picture actually on screen. A DVD carries a video PTS once per
VOBU, on the I-frame, so that first PTS is the picture shown first. **This recorder tags
almost every picture** (787 video PTS in 15,000 packs, against 59 in a DVD VOB), and a
flat-file seek lands mid-GOP, so the first PTS after the flush belongs to a P or B that
the vld's realign then drops (`rtl/mpeg2/vld.v`: nothing until the first I) — up to a
GOP earlier than the I shown first. The re-anchor then moved the clock *forward* past
audio that was already latched, and nothing pulls a latched start back. A second effect
made it worse: `pts_assoc` accepts one stamp per 64 KB, the first stamp after the flush
went to a dropped picture, and the landing I's own stamp was refused, so the first
picture shown was untagged and the re-anchor came ~335 ms later still.

The mux was ruled out first: video PTS−SCR leads 224 vs 297 ms, audio 63 vs 63 ms, and
every AC-3 `first_access_unit_pointer` hits `0B77`.

**The fix** (`dvd/prov_scan.sv`, wired in `rtl/mpeg2/mpeg2video.v`): anchor on the PTS of
the first picture the vld will *accept*, the first I, found on the bytes entering the
VBUF; and waive `pts_assoc`'s rate limit until that anchor is decided, so the I keeps its
tag. Fallbacks land late, never early, because a late provisional clock only makes the
audio wait for its PTS.
- ⛔ **Not from the decoder.** The first accepted picture's tag at `motcomp_picbuf`'s
  update was the first design and it deadlocks: emu's display pickup-hold opens on
  `aud_caught`, which needs the STC anchored, and a picbuf still holding a pre-flush
  picture cannot reach the new I's update until a pickup. Every seek would have waited
  for the 1.24 s fallback. The scanner reads only the byte stream, like the old anchor.
- **Generic, not VR-specific:** any per-picture-PTS stream (an ffmpeg `.mpg`, likely
  some VCDs) had the same late audio after a seek. On a DVD the value is unchanged.
- Gates: `bench/dvd/run_prov_scan.sh --red`, `tools/check_prov_scan_wiring.py --red`.
- ✅ **HW, rig 236 (2026-12-21), `dev-dvdvr2` (9cea3393, SEED 9, timing PASS, 99 % ALM)
  against `main`'s core (`dev-overscan3`):**

  | | before | after |
  |---|---|---|
  | VR seek, 10 ms telemetry: audio at the re-anchor | +236 ms late | −9 ms |
  | VR Fast Fwd: `av_drift` / `play_err` | −290 / +306 ms | +7 / +3 ms |
  | VR Rewind | −180 / +193 ms | −31 / +49 ms |
  | D2 straight through, the EP recording after LP→EP | −115 / +442 ms | −11 / 0 ms |
  | `BBB_NTSC.VOB` seeks (control) | −5 / +32 ms | −3 / +32 ms |
  | `ULTIMATE_T2` title seeks, Disc Menus off | −26 / +54, −12 / +40 | identical to 0.1 ms |

  D2's other recordings, joins and pacing are unchanged (0 lates, 0 drops).
  `tools/hil_suite.py` against the control: 14 checks, **0 regressions** (the two "fixed"
  were NODATA alignments on the control). `run_pts_assoc.sh` green on all three disc
  fixtures. The Rewind case still reads ~+49 ms: the stale-skip's own 50 ms grain
  (`STALE_TICKS`), not this defect.

## 7. Verification

- **Fixture:** `tools/vr_fixture.py` builds a UDF 2.01 image plus loose IFO/VRO plus
  `expected.bin`, with the traps described in its header: program order ≠ physical order,
  a deleted recording's space, a CPRM recording, a 16:9-in-IFO/4:3-in-stream recording,
  an MPEG-1 recording, the `0x80` and time-info skips, a VOBU size with a high bit, and a
  3-fragment VRO with poisoned gaps. Variants: `basic longad efe aed anchor_end deleted
  videots sparable spared vat allcprm`. `sparable` mirrors the Sylvania's layout (packet
  16, two tables, file type 249, unrecorded extents past EOF); `spared` remaps the packet
  holding every file entry and one crossing two VRO extents, poisons their in-place
  copies, and makes the first table copy a stale, older sequence. Six RED arms cover it
  (`udf-refuses-sparable`, `-ignores-remaps`, `-no-extent-split`, `-first-table-wins`,
  `-unsorted-remaps`, `-sparable-without-table`), plus `vr-aspect-scans-headers`.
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
  - **18 RED mutations**, each caught by its own assertion (13 on the original branch,
    plus the rebase's ring arms `vr-no-ring` / `vr-stops-foreign-ring`, the drive's
    `phys-vr-wrong-sentinel` / `phys-vr-not-closed` and the load row's `mn-vr-not-drive`;
    `vr-stale-tail` now scores the source directly, since the ring zero-fills past the
    end on its own and masked it).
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

- **★ Real recorder disc (2026-12-20):** the maintainer's own Sylvania DVR90DEA, Maxell
  DVD-RW, VR mode, 3 SP recordings from the MiSTer's S-Video out (D1 of the recorder test
  plan; the images stay local). Imaged unfinalized and finalized with ddrescue.
  - First result: **refused** (Sparable, §3). After the change both images are claimed:
    3 recordings, 3 playable, 0 CPRM, 448 MB, 0 remapped packets.
  - **Oracle:** the VRO extracted by an independent Python UDF walk (no code shared with
    `dvd_udf.cpp`), and pixelbeat dvd-vr's 3 recordings from it, concatenated.
  - The first comparison failed on **8 bytes**: the whole-sector aspect scan (§4). After
    the fix, the served stream is **byte-identical to the raw VRO and to dvd-vr's
    recordings** (470,638,592 bytes), through the image path and the drive path, for both
    images.
  - The IFO marks all 3 recordings 4:3. The recorder recorded the 16:9 test as 4:3, so a
    16:9 VR recording from a real recorder is still untested.
  - Before this disc there was no image of a real VR disc with the recorder's own UDF.
    The two earlier real samples were loose `DVD_RTAV` files laid out by genisoimage.
  - **D2 (record modes, unfinalized):** 6 recordings, one per mode. XP and SP are
    720×480, LP is **352×480**, and EP, SLP and SEP are **352×240** (all MPEG-2, AC-3
    2.0, 4:3). VRO 371 MB in 6 recorded extents (11 with the unrecorded tail), Sparable,
    0 remapped. Served stream = the raw VRO byte for byte (all 6 recordings are
    contiguous). Against dvd-vr, 949 bytes differ, **every one byte 9 of a sequence
    display extension** in the 352-wide recordings: dvd-vr's SDE rewrite, the deviation
    above, which the core does not need (it never reads the display size).
    ⏳ HW question: the joins XP→SP→**LP→EP** change the coded size 720→352 wide and
    480→240 lines mid-stream. That is the core's sub-720 fill and its SIF (240p) path,
    and possibly a mode switch at a join. Only the board can say.
    **Finalized:** the IFO and VRO are byte-identical to the unfinalized disc's, and so
    is the served stream (image and drive paths). Finalizing a VR −RW on this recorder
    changes neither file. Unlike D1's, this image read with no errors to the end of the
    disc.
  - **D3 (edits + a 20 min XP recording, unfinalized):** 5 recordings (4 SP after the
    edits, 1 XP). VRO **1.83 GiB**, 7 recorded extents, the largest **1,073,739,776 B =
    2³⁰ − 2048, the UDF extent maximum**, so the reader's join across one file's
    successive ≤ 1 GiB extents is now proven on a real disc. Served stream = dvd-vr's
    recordings byte for byte, image and drive paths.
- **Build:** `USE_DOCKER=1 ./main/build_main.sh` applies every step and compiles with no
  warnings under Main's `-Wall -Wextra`.
- **★ Second real disc (2026-12-01):** a user's own recorder disc's `DVD_RTAV` files (private,
  never committed or named; one ~104 s recording, NTSC 704×480 4:3 MPEG-2, LPCM stereo,
  CPRM *supported* but not used). dvd-vr reads one program, VOB offset 0, 115,138,560
  bytes. genisoimage built a UDF image in the scratchpad; the shipped open/read path,
  **through the read-ahead ring**, claimed it (1 recording, 1 playable, 0 CPRM) and served
  a stream **byte-identical to the VRO's recording range** (sha256 equal). The CPRM
  sampler ran and correctly found nothing scrambled.
- **✅ HIL, rig 236 (2026-12-01):** that image on the rebased Main (`feature/dvd-vr2`,
  clean build) and `main`'s core (`dev-overscan3`, ba21814f, SEED 9):
  - mount OK, `size` = the recording; the picture decodes (704-wide 4:3, sub-720 fill);
  - HUD clock runs; **pause** holds one frame (two shots 6 s apart identical, clock
    frozen) and resumes; **seek** forward and back moves the clock (+16 s / −10 s taps,
    the linear PTS-rate step);
  - pacing over a 45 s window inside the recording: **0 lates, 0 drops**, audio clock
    47,999.33 Hz, `play_err` +46.6 ms, `av_drift` +30 ms — against the flat-LPCM control
    `bbb_ntsc_lpcm_60s.vob` on the same build, 0 / 0, 47,999.30 Hz, +45.2 / +44 ms. So
    LPCM is decoded and presented at the flat-stream baseline;
  - the HUD's total read 3:00 → 2:36 → 2:08 → 1:49 against a true ~1:45: `lin_rate`'s
    estimate, low early because the recording opens on ~10 s of still screen. Generic
    to flat streams, not VR; noted in the manual;
  - past the end of the stream the core holds the last picture, and `lates` counts one
    per refresh (the documented still over-report), so pacing windows must stay inside
    the recording;
  - regression: `ULTIMATE_T2.iso` on the new Main mounts (the VR claim declines it
    silently) and plays its title at 0 lates / 48 kHz / +12 ms.
  - ⚠ **Not measured:** audibility. The capture card had no signal that day (rig 236's
    capture chain is re-cabled between sessions), and the plain-ISO control read the same
    −91 dB, so it was the instrument, not the core; `dts_ok` was 1. The evidence for
    audio is the core's own counters above, not a capture. ⏳ by ear.
  - ⚠ **Not measured:** a physical disc (the drive was empty), so neither the VR drive
    path nor the DVD-Video drive regression ran on hardware. Both are host-tested
    (`dvd_phys_test` [V1]/[V2], `dvd_vr_test` drive arms).
- **✅ HIL, rig 236 (2026-12-21): the Sylvania discs**, D1 and D2 images on the
  Sparable Main (`5d9ebefc`) and `main`'s core, 480i, Line-21 CC on:
  - D1: claimed through the Sparable path; picture correct; 30 s window 0 lates, 0
    drops, audio 47,999.54 Hz, `av_drift` +27.9 ms; audible on the HDMI capture (mean
    −39 dB); **captions on the CRT** (CC1, by eye).
  - D2 straight through (13:20, 6 recordings, 840 s telemetry at 4 Hz, 42 shots): 0 lates,
    0 drops across all five joins; shots 0–19 720×480, 20–41 720×240 (the 240-line raster
    for 352×240); the end of the disc holds the last picture (the still over-count, not
    lates). The LP→EP A/V defect and its fix: §6 "A/V after a seek".
- **✅ HIL, rig 236 (2026-12-21): D2 in the drive** (Dell DW316 USB), `dev-dvdvr2`
  core (9cea3393) and the Sparable Main, against the `dev-overscan3` core as control:
  - the Main's probe claims it ("DVD-VR recorder disc on /dev/sr0"): 6 recordings, 6
    playable, sparable partition, 0 packets remapped, 354 MB, the image's size;
  - straight through (10:20 at 4 Hz, Interlaced, CC on): **segment for segment the
    image's numbers** (`play_err` 3 → 0 → 0 → 0 → 0 across the four joins, `av_drift`
    within ±25 ms), 0 lates, 0 drops;
  - seeks: 14 FF/REW taps over 6 runs, 13 landed at `av_drift` −33..+25 ms with 0 lates;
    on 4 captured runs the HDMI A/V offset after FF and REW = the pre-seek offset within
    10 ms. ⚠ One FF landing (run 1 of the uncaptured pair) read `av_drift` −173 /
    `play_err` +217 until the next seek and did not recur; most likely a drive seek stall
    reaching the core (below), not measured on a capture;
  - **start hitch after the drive idles** (pre-existing, not VR's): loading the core from
    the menu after ~150 s idle stalls delivery ~0.5 s just after the clock starts (VBUF
    and audio empty from ~0.6 to ~1.15 s), then ~60–75 lates over ~7 s while the drive
    ramps; 4/4 such starts, 0/8 with the drive already spinning. `play_err` latches the
    stall (+150..+880) but the HDMI capture shows A/V intact (+95 ms vs +130 ms on a good
    start, inside the capture chain's per-session spread). The control core does exactly
    the same (2/2: 67 and 75 lates). This is `docs/physical_disc.md`'s "phase 3" gap (an
    underrun that reaches the core is not softened); a VR disc meets it at every cold
    start because, unlike a DVD-Video disc, nothing reads the disc between the mount and
    the first picture;
  - cosmetic: `dvd_sstate` logs "cannot open `*DVD_PHYS_VR*` for identity" on the drive
    mount. A VR disc has no `VIDEO_TS.IFO`, so it gets no save slots by either route;
  - **DVD-Video control, TFA (CSS) in the drive,** Disc Menus off, Next / Next / FF /
    REW / Prev over 150 s, fixed core twice and control once: every segment's
    `play_err` identical across all three runs, `av_drift` within noise, 0 lates, 0
    drops. `prov_scan` changes nothing on DVD-Video from a drive.
- **✅ By ear (2026-12-21):** the maintainer listened to D2 from the drive on the
  `dev-dvdvr2` core: sound fine across every recording and through the 240p switch.
  Found while listening: the HUD clock on a mixed-mode disc (§6), pre-existing and
  generic to the flat path's rate model.
- Nothing left on hardware for this branch.


## 8. The VR timeline: per-recording clock, bar and skip stops

Status: ✅ **MERGED PR #215.** Bench + mutation, host tests + mutation,
real IFOs from four discs, fit PASS (SEED 7 after the rebase onto `main` with Analog H Offset; thin, clk_dec 86.86 vs 86). ✅ HIL on rig 236 (2026-12-23, below), audio CD included.

### Decisions (the maintainer, 2026-12-22)

- The bar and the clock cover the **current recording**, as an audio CD's cover its
  track. Elapsed and total restart at each recording.
- Next/Prev stop at **recordings and chapter marks** (the recorder's automatic 10-minute
  marks and any the user placed).
- The same table also serves **multi-track VCD spans** (`.cue` or drive) and an exact
  **flat `.mpg`/`.VOB` total** (`docs/vcd_svcd.md` "Track stops", `main/integration/
  INTEGRATION.md` step 72).
- **1024 entries**, past which the Main truncates and logs it (CLAUDE.md "never truncate
  silently"). DVD-VR's own maxima are 99 programs and, per cell, a 16-bit entry-point
  count, so 1024 covers every recorder disc seen by a wide margin while staying one M10K
  pair. (The table's natural maximum is 99 + 99 × 65535; that is not a real disc.)

**Titles, not stops (the maintainer, 2026-12-22, second round).** The first cut counted
skip stops across the disc (`CH n/N`, recordings + marks). That told you nothing about how
many titles the disc holds. Two richer options were costed and turned down at the 99 %
ALM budget: chapter notches on the bar (~100–200 ALM: a replay of the current recording's
marks into `seek_bar`'s tick port) and a second counter beside the first (~50–150 ALM, and
the status line has 2 free cells of 32). What shipped instead costs a few dozen ALMs:

- **The n/N field counts recordings: `TT 2/6`.** `cdda_toc`'s `cur_track`/`n_tracks` now
  count start-flag entries in the same sweep that finds the recording's bounds. Marks
  stay skip stops but are not numbered. On CD and VCD every entry is a start, so their
  `TR n/N` is unchanged.
- **A new recording announces itself.** When the recording number changes on a disc
  with 2+ titles (by a skip, FF, a seek, or playing through), `emu.sv` pulses
  `hud_user_evt` (status line + bar up), and on VR also `ttl_evt`: popup type 14,
  `TITLE 3/6`, on the HUD's generic popup row ("TITLE" is exactly its 5-letter label).
  The 0 → n resolution after a mount counts, so a multi-title disc says `TITLE 1/6` as
  it starts. A multi-movie VCD gets the status-line show but no TITLE popup.
- **The burst preview is off on VR.** It projects "current + presses", which counts stops
  while the field counts titles. The landing popup gives the result instead. CD and VCD
  keep the preview (every stop is a title there).
- **No seek-bar notches** for marks.

Accepted: the number (and so the popup) changes from the fetch front, ~1–2 s before the
join is on screen; the clock has the same lead.

### Shape: the audio CD's track table, generalised (format v2)

The fabric is at 99 % ALM, so the Main does the parsing and the arithmetic, as for audio
CDs, and the core reuses `dvd/cdda_toc.sv` (ioctl index 250). It already provided the M10K
walk, stacked Next/Prev, the per-track bar and clock, the FF/REW clamp at track edges and
`TR n/N`; all of it was gated on `cdda_mode`. Format v2 (magic `CDTC`, version 2;
`main/support/dvd/dvd_lin_toc.h`, independently `tools/lin_toc_ref.py`):

```
0..3 "CDTC"  4 version=2  5 kind (0 CD-DA, 1 DVD-VR, 2 VCD, 3 flat)
6..7 n_entries (1..1024)  8..11 total_blocks  12..15 0
16.. entry: start_blk u32 | blk10 u16 (0 = none) | flags u8 (b0 = recording start) | 0
```

- **Core:** `ent_ram` is 1024 × 49 (start, blk10, flag) behind ONE synchronous read port
  (the header's fit-failure rule). The walk works at two levels in the same sweep:
  - entry level: skip stops and stacked bursts, unchanged;
  - recording level: the nearest start-flag entries around the playhead, committed at
    the end of each sweep as `cur_start`/`cur_end`/`cur_blk10`.

  `lin_rate.host_blk10` outranks the fixed CD rates and the PTS measurement. `past_start`'s
  "~3 s into the track" window scales with the rate (`blk10 × 5/16`), since 258 blocks
  meant 3 s only at the CD rate.
- **`emu.sv`:** `toc_nav_on` (valid && kind ≠ flat) replaced `cdda_tracks_on` at every
  generic site: span, skip request, burst projection, chapter event, `lin_rate` re-base,
  `prev_rbn`, seek-bar edges. `trk_mode` (the `TR` label) excludes VR. Wiring gate:
  `tools/check_lin_toc_wiring.py --red`.
- **Fit:** 41,511 ALM / 528 M10K, against `dev-dvdvr2`'s 41,417–41,422 / 524. That is about
  +90 ALM and +4 M10K, inside the plan's estimate; `fmax_check` PASS on both clocks.
- **Backward compatibility:** the audio CD still sends **v1**, so a new Main with an older
  core keeps CD track skips; an older core refuses v2 on the version byte and simply
  ignores a VR/VCD/flat table.

### The IFO, decoded from four real discs (the field widths that matter)

The 2026-09 notes guessed some of these widths; these are measured.

- **Original PGC:** VMGI offset 260 → an 8-byte header; at `def_psi_sa` (VMGI 304):
  `PG_Ns[2]`, `CI_SRP_Ns[2]`, the PGIs (142 bytes each), cell search pointers (4 bytes,
  relative to `def_psi_sa`), then the cells.
- **Cell:** `[0..1]` type, `[2..3]` VOB number (1-based, so a cell names its recording,
  and cells need not be in program order), `[4..5]` entry-point count, `[6..11]`
  `C_V_S_PTM`, `[12..17]` `C_V_E_PTM`, then the entry points, **7 bytes each** (type +
  6-byte PTM: a be32 90 kHz value and a 16-bit extension). The earlier note said 8. A
  cell whose length a next pointer gives uses its own stride; a cell whose length fits
  none is skipped with a log line. Only marks depend on this structure.
- **Recording duration:** the VVOB's `vob_v_e_ptm − vob_v_s_ptm` (VVOB + 9, + 15, be32).
  It equals the VOBU map's field total × 1501.5 ticks exactly, on all 16 recordings
  checked.
- **VOBU info word:** the top 6 bits are the VOBU's length in fields (30, or 36 on the
  SEP recordings); the low 10 bits are its size in sectors.
- **A mark's sector:** the VOBU whose field position, scaled to the duration, is the last
  one ≤ the mark's time. That needs neither the TV system nor the time-info entries, and
  it lands on the VOBU's RDI pack, a clean seek point. A mark in the first VOBU
  duplicates the recording start (the Sylvania writes one at 0:00.2 on every recording)
  and is dropped.
- **Rate:** `blk10 = round(sectors × 900000 / ticks)`; outside `[100, 12000]` it becomes 0
  (the core's measurement then runs, logged).
- **Evidence:** D3's XP recording carries marks at 0:00.23 (dropped), 10:00.83 and
  20:01.43. They map to sectors 342491 and 679205, exactly the recorder's own time-info
  entries for VOBUs 1201 and 2401. Rates on D1–D3 come out 728–5762 blocks per 10 s,
  each matching its record mode; on the MTV disc 6 recordings at ~5650–5986.

### Limits (recorded, not fixed)

- **The clock is a per-recording rate model:** exact at each recording's start and end,
  approximate inside a VBR recording, because elapsed = (position − start) ÷ that
  recording's mean rate. A per-VOBU timeline would be exact but would need a table the
  fabric cannot afford.
- **The clock leads the picture by the VBUF.** It reads `lin_blk`, the fetch front, so
  the recording number and the clock's reset flip about 1–2 s before the join is seen.
  This was already true of CD tracks.
- **The HUD prints two digits.** `cur_track`/`n_tracks` (titles) saturate at 99 for
  display; skips use the 10-bit entry index, so every stop is still reached.
- No seek-bar notches for marks; playlists (`UD_PGCIT`) not followed; a table past 1024
  entries truncated with a log line.

### Verification

- **Core:** `bench/dvd/run_lin_toc.sh --red` (`lin_toc_tb` arms 1–8 against
  `tools/lin_toc_ref.py`'s blobs and probes: VR probes with the title number, the 1024th
  entry reachable, refusals, v1, flat, scaled `past_start`, stacking across marks, VCD;
  mutations R1–R11 + L1; `transport_hud_tb` T25e–h for `TT` and `TITLE`, mutations
  H1–H3), plus `cdda_toc_tb` and `lin_rate_tb` TEST 15. `tools/check_lin_toc_wiring.py
  --red` (the title seams: `toc_vr`, `ttl_mode`/`ttl_evt`, `toc_rec_chg` in
  `hud_user_evt` and limited to 2+ titles, the preview gate).
- **Main:** `main/tests/run_tests.sh --red`. `dvd_vr_test` scores the table against
  `tools/vr_fixture.py`'s manifest (an original PGC with cells out of program order; marks
  on a VOBU boundary, a few ticks in, past the end, on the CPRM recording, and in the
  last cell's SECOND entry, so a wrong stride is seen). Arms `vr-mark-*`, `vr-ep-stride-8`,
  `vr-rate-from-end-ptm`, `vr-clears-foreign-table`, `lt-*`.
- **Real IFOs** (local only, never committed): D1–D3, the MTV disc and the shared sample
  through `parse_ifo`, as above.
- **✅ HIL, rig 236 (2026-12-23)**, `DVD_vrtimeline_20261223_0513` (SEED 7) + the branch's
  Main, against `main`'s core (`dev-hoffset`) + `main`'s Main, images on the share:

  | | control | this branch |
  |---|---|---|
  | D2 (6 recordings) | total drifts 7:05 → 5:20; Next/Prev do nothing | per-recording clock and total (2:15, 2:23, 2:04, 2:11, 2:10, 2:13), `TT n/6`; Next/Prev step recordings |
  | D3 (5 recordings, 2 marks) | total drifts 43:54 → 42:45 | `TT n/5`; Next stops at both marks inside the 23:10 recording |
  | 8-track SVCD `.cue` | one 58:58 span; Next/Prev do nothing | `TR n/8`; per-track totals = the CUE's index gaps (1:57, 9:11, 8:26) |
  | flat SVCD `.mpg` ×2 | total drifts 4:48 → 4:31 | 4:07 and 3:32 from the start (ffprobe 247.2 / 212.2 s) |

  - `TITLE n/N` comes up with the HUD when a skip lands and at a join with no press
    (rig-side screenshot bursts); a skip in flight shows `TT` + the current title.
  - Marks land exact: STC 10:02.9 and 20:03.4, ~3 s after each press (marks 10:00.8,
    20:01.4). The clock leads the picture by up to ~17 s mid-way through D3's 23-min XP
    recording and converges at its end (HUD 23:09, STC 23:08.9): the per-recording rate
    model on a VBR recording, the limit above.
  - D-pad ±10 s works on VR (with `D-Pad Seek` on). Prev past ~3 s restarts the
    recording/track. The end of the disc wraps to recording 1 with `TITLE 1/N`.
  - Regression: T2 title unchanged (`CH n/81`, previewing popup, no `TT`). `hil_suite`:
    14 checks, **0 regressions** (capture checks NODATA on both arms).
  - Audio CD in the drive (12 tracks), three arms: `main`'s core on the shipped Main, this
    core on the shipped Main (v1 table), this core on the branch's Main: identical
    `TR 2/12` 0:03:08 and `TR 3/12` 0:04:42 after Next. On the branch build, Prev past
    ~3 s restarts the track, a double Prev reaches the previous track, D-pad +10 s.
  - Pre-existing, both arms: the SVCD's first-movie clock reads ~30 s ahead 12 s in.
