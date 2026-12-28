# DVD Subpicture (subtitles) — design notes & format reference

**Status: v1 ✅ HW-CONFIRMED 2026-07-06 (PR fj#71, `DVD_subpic_rel`).** Subtitles decode and
composite over the video on real hardware; playback is stable. The decode + alpha-blend
overlay layer is the reusable base for transport popups / disc menus. Read alongside
`docs/roadmap.md` ("UX / interface strategy" before Phase 7, and Phase 10 subtitle half),
`docs/architecture.md` (ps_demux), and the memory `dvd-iso-navigator`.

## ⚠️ Bring-up gotchas that cost several HW rounds (read before touching this)

1. **CONF_STR bit form:** `"O15,..."` parses as the RANGE `O[1:5]` (two base-36 chars), NOT
   bit 15 — subtitles never enabled AND it stomped Audio/CRT-Aspect/Debug-Overlay. Use the
   bracket form `"O[15]"`. (Bit ≥10 without brackets is always wrong.)
2. **Congestion:** the subpicture renderer lands in the routing-marginal display hotspot and
   pushed the fit over the edge → playback wedged / constant resync (a fit/timing failure, not
   a logic bug — a good placement existed but the pinned seed was tied to the old netlist). Two
   fixes made it stable: (a) the blend is **combinational before the existing output register**
   (no added pipeline stage / no CE_PIXEL change → video/sync timing byte-identical to the
   proven pre-subpicture core; subtitle ends up 1px-shifted, invisible); (b) **`debug_overlay`
   is compiled out** for the release build (`` `ifdef DEBUG_OVERLAY ``, default off) to free the
   corner. **The shipped release build has NO O2 overlay** — define `DEBUG_OVERLAY` in DVD.qsf
   to bring it back (may re-tighten the fit / need a seed re-sweep).

## v1 — what shipped (sim-verified)

| Piece | File | Notes |
|---|---|---|
| Transport | `dvd/ps_demux.sv` | New `sp_track`/`sp_enable` in, `sp_byte/valid/frame_start/pts` out. Subpicture (0x20–0x3F) is intercepted in `S_SUBSTREAM_ID` BEFORE the audio-track filter → `S_SP_DATA` (no sub-header). `sp_pts` reuses the existing `aud_pts` assembler. |
| Decode + render | `dvd/spu_decode.sv` | Sync-BRAM SPU buffer + DCSQ parser + nibble-RLE decoder → full-frame **720×576 2-bpp** bitmap BRAM. Show/hide vs `av_sync.stc`. Per-pixel `q_idx`/`q_inside` query (1-cyc registered read). |
| Blend | `dvd/subpic_blend.sv` | Standalone reusable RGB alpha compositor. Caller supplies the resolved 24-bit overlay colour (`ov_r/g/b`) + SET_CONTR alpha; the block just alpha-mixes. **This is the layer transport UI / disc menus reuse.** `ov_force` (menu-highlight, 2026-07-08): blend on alpha alone, bypassing the idx0 transparent key, so a button-highlight coli can light the **background class (idx 0)** — the idx0 key stays right for subtitles (`ov_force` low). ⚠ `ov_on` low is passthrough **whatever else is asserted, `ov_force` included** — emu hides the whole subpicture layer behind Stop and the screensaver by clearing `ov_on` alone (`docs/screensaver.md`), so that is a property of this module, gated by `subpic_blend_tb`'s on/off sweep, not an assumption about it. |
| Palette | `dvd/fw/pal.h` + a 16-entry table in `dvd/ov_draw.sv` (since 2026-12-28, `docs/firmware_model.md` §7d); `dvd/pgc_palette.sv` is the bench oracle and described here | **Phase-1 disc menus.** Captures the 16-entry PGC palette (IFO @164, `{0,Y,Cr,Cb}`) streamed by `dvd_iso_reader` at PGC load and converts YCbCr→RGB (BT.601 studio-swing, sequential round-robin — one small shared datapath, not per-pixel). `spu_decode.col0..3` (SET_COLOR) index it; the lookup is registered one stage before the blend to keep the output-hotspot path a flat mux. |
| OSD | `dvd/emu.sv` CONF_STR | `O15,Subtitle,Off,On` + `O[26:24],Subtitle Track,0..7`. |
| Wiring | `dvd/emu.sv` | `spu_decode` fed by `core_h_pos/core_v_pos/av_stc` — since 2026-09-02 the query coordinates are **context-selected**: menu/highlight contexts go through the `crt_ov_map` Letterbox/Crop inverse, plain subtitles query raw raster space (`docs/crt_anamorphic.md` §9a); `subpic_blend` at the debug-overlay tap (overlay on top). One alignment register matches the 1-cyc read latency; `CE_PIXEL` delay bumped 2→3 to keep the CRT gated CE aligned. |
| Golden model | `tools/spu_ref.py` | VOB→SPU extractor + reference RLE/DCSQ decoder (PGM + memh + params). |
| Sim | `bench/dvd/{ps_demux_subpic,subpic_blend,spu_decode}_tb.sv`, `run_subpic.sh` | `spu_decode_tb` matches all 14726 DAREA pixels of the real Matrix subtitle plus timing/gating. Fixture `bench/dvd/test_vobs/matrix_spu0.{bin,idx.hex,params}`. |

**Corrections to the original notes below:** the full-frame bitmap is **~68 M10K (720×480) /
~81 M10K (720×576)**, NOT the ~9 M10K estimate that appears further down — still within the
259/553-block budget, but budget the real figure. Also: the "bake in settled A/B toggles"
congestion lever in `docs/roadmap.md` was already spent (O14/O15/O18 baked in; O14 repurposed
to CRT 480i).

**v1 decisions (write-down):**
- ~~**HDMI progressive render only.**~~ **CRT-480i field-aware render — DONE**
  (branch `feature/subpic-crt480i`, sim-verified; see "CRT 480i render" below). HDMI
  progressive was v1; CRT 480i now renders correctly too.
- **✅ REAL IFO COLOURS (2026-07-06, Phase-1 disc menus, `feature/spu-palette`).** SET_COLOR is
  now captured (`spu_decode.col0..3`) and looked up in the PGC palette (`dvd/pgc_palette.sv`, fed
  the IFO @164 palette by `dvd_iso_reader`). `dvd_iso_reader` streams the 16 `{0,Y,Cr,Cb}` entries
  at PGC load (two rbuf windows out of the already-resident PGC sector — no extra sd reads; skipped
  only if the palette straddles the sector, `pgc_off>1820`, in which case the ramp default shows).
  YCbCr→RGB is BT.601 studio-swing. Subtitles now render in their authored colours. Sim:
  `pgc_palette_tb`, `subpic_blend_tb` (full-RGB iface), `spu_decode_tb` (SET_COLOR `08 90`→col
  `0,9,8,0`), `iso_reader_pgc_tb` (16 palette words streamed byte-exact). `tools/iso_nav_check.py`
  prints PGCN-1's palette as `#RRGGBB` (HW colour predictor). The paragraph below is HISTORICAL:
- **(HISTORICAL) Fixed palette, IFO colours deferred.** SET_COLOR is ignored (needs the IFO PGC palette we
  don't parse yet); the fixed mapping is idx0 transparent / idx1 white / idx2,3 black, with
  SET_CONTR alpha honoured. Real colours are a follow-up coupled to the deferred nav/IFO work.
- **Single decode buffer / one SPU on screen** (correct for DVD subtitles). A new SPU overwrites
  the previous once its SPDSZ completes; params commit atomically at end of RLE.
- **PAL bitmap sized in (720×576)** — PAL subtitles render without a follow-up.
- **Out of scope:** CHG_COLCON (karaoke wipes), FSTA_DSP menu highlights, IFO palette, CRT-480i.

**Follow-ups:** ~~CRT-480i field render~~ (DONE) · HDMI-480i (O9) subtitle (needs the pixrep
`q_x` halving, see below) · IFO PGC palette (real colours) · CHG_COLCON · a per-disc
subtitle-track enumeration (needs IFO) · optional 2-tap render AA.

## CRT 480i render (branch `feature/subpic-crt480i`, PR fj#73 — ✅ HW-CONFIRMED 2026-07-06)

The full-frame bitmap and DAREA are **already** in absolute frame-line coordinates
(the RLE decoder writes top field → even abs lines, bottom → odd; the `in_y` check uses
absolute `q_y`), so 480i needed only a render **addressing** fix, not a decode change.

- **Why it broke:** in interlaced output `rtl/mpeg2/syncgen.v` sets
  `v_pos = {v_cntr, ~odd_field}`, so `core_v_pos` **already IS the absolute frame line**
  (`field_line*2 + parity`, with `odd_field=1` → even `v_pos` → TOP content, matching the
  bitmap's top=even convention). But within a field `core_v_pos` advances by **2** (bit 0 =
  constant field parity). `spu_decode`'s render row-base accumulator assumed a progressive
  `+1` raster: its `q_y==0` reset never fired on the odd field (which starts at 1) and the
  `+1` increment never fired at all → `q_row_base` mis-addressed the bitmap.
- **The fix (`dvd/spu_decode.sv`, `input interlaced`):** when high, the accumulator re-bases
  at the field top (`q_y<=1` → `q_y[0] ? STRIDE : 0`, uniquely picking each field's first
  line + its parity offset) and steps by `2*STRIDE` on `q_y == q_y_d + 2`. Progressive path
  byte-identical. No write-side / DAREA / blend change → no CE_PIXEL or pipeline change
  (fit unaffected).
- **Wiring:** `dvd/emu.sv` drives `.interlaced(crt_eff)` — **CRT-480i only**. CRT is
  native-width (720, `dot_ce` 13.5 MHz) so `q_x = core_h_pos` maps 1:1. **HDMI-480i (O9)**
  also interlaces `core_v_pos` but pixel-repeats `core_h_pos` to **1440 wide**, so its
  subtitle would additionally need a `q_x` halving (or 1440-wide read) — deferred as a
  separate follow-up; O9 subtitle is unchanged (still v1-progressive-broken there).
- **Sim:** `bench/dvd/spu_decode_480i_tb.sv` feeds the golden Matrix SPU with `interlaced=1`
  and raster-scans in interlaced order (even field 0,2,..; odd field 1,3,..), asserting the
  two fields **reassemble the identical golden bitmap** the progressive test matches. In
  `run_subpic.sh`; progressive tbs tie `.interlaced(1'b0)`.
- **HW test:** O[14] CRT 480i Out + O[15] Subtitle on, `MiSTer.ini` `vga_scaler=0`,
  `composite_sync=1`, on a subtitle disc/VOB on the analog board. Sanity-check HDMI
  progressive subtitle still correct.

Subpicture is the **load-bearing visual feature**: the alpha-blend layer it introduces is
reused by transport popups and (later) disc-menu highlights. Audio-track selection is
already done (`O68 Audio Track` → `ps_demux.aud_track`); subpicture is genuinely new RTL.

---

## Where it sits in the pipeline

```
mpg_streamer/iso_reader → ps_stream_fifo → ps_demux ─┬─ video → mpeg2video → display path ──┐
                                                     ├─ audio (0xBD 0x80–0x8F,0xA0–0xA7)     │
                                                     └─ SUBPICTURE (0xBD 0x20–0x3F) ──► SPU  │
                                                        (NEW: route selected substream)      │
                                                                                             ▼
   SPU decode (RLE + DCSQ) ──► overlay bitmap + timing ──► ALPHA BLEND over video ──► mixer/out
```

Two clean parts, split deliberately:
1. **Decode** — reassemble the SPU, parse it, produce a 2-bit-per-pixel overlay bitmap +
   palette/alpha + on-screen rectangle + show/hide times.
2. **Blend** — alpha-composite that overlay onto the decoded frame in the display path.
   **This blend is the reusable piece** (transport UI, disc menus). Keep it a standalone
   module. `dvd/debug_overlay.sv` shows how an overlay currently taps the video/raster path
   — a reference for pipeline position, not the final renderer.

---

## Transport: getting subpicture out of ps_demux

- DVD subpicture rides in **`private_stream_1`** (PES `stream_id = 0xBD`), **substream IDs
  `0x20–0x3F`** (up to 32 subpicture streams). ps_demux already inspects the
  private_stream_1 sub-header to route audio (0x80–0x8F AC-3/DTS, 0xA0–0xA7 LPCM) and
  strips it. **First task: confirm exactly what ps_demux does with 0x20–0x3F today**
  (almost certainly skipped) and add a *selected-subpicture* output, mirroring the
  `aud_track` filter pattern (`dvd/ps_demux.sv` ~line 361) with a new `sp_track` /
  `sp_enable` select.
- An **SPU spans multiple PES packets** — concatenate substream payloads until you have a
  complete unit (length is the first field of the SPU header, below).
- Subpicture PES carries a **PTS** → the SPU's presentation time. Route it out like the
  audio frame PTS so display timing can sync to the video STC (`dvd/av_sync.sv`).

---

## SPU (Sub-Picture Unit) format

All multi-byte fields are big-endian. Offsets are from the start of the SPU.

**Header (4 bytes):**
| off | size | field | meaning |
|----|----|----|----|
| 0 | 2 | `SPDSZ`       | total SPU size in bytes (use to know when the unit is complete) |
| 2 | 2 | `SP_DCSQT_SA` | offset to the first DCSQ (start of the display-control table) |

Between the header and `SP_DCSQT_SA` is the **RLE pixel data** (two fields, top & bottom,
whose start offsets come from `SET_DSPXA` in the DCSQ).

**Pixel data — 2 bits/pixel (4 colours), nibble-based RLE**, decoded per line:
- Read 4-bit nibbles (MSB first). For a run value:
  - 1 nibble `n`: if `n >= 0x4` → `count = n >> 2` (1–3), `colour = n & 3`.
  - else read another nibble → value `v` (0x04–0x0F): `count = v >> 2` (4–15), `colour = v & 3`.
  - else 3-nibble (count 16–63), else 4-nibble (count 64–255).
  - a 4-nibble code with `count == 0` = "**fill to end of line**" with `colour`.
- Byte-align (to a nibble boundary) at the **end of each line**.
- **Interlaced:** top field = even lines, bottom field = odd lines; `SET_DSPXA` gives both
  field data offsets. Rebuild the progressive 2-bpp bitmap from the two fields.

**Colours are indices 0–3**, mapped by the DCSQ (below) to a 16-entry palette. Colour 0 is
conventionally the transparent background; the others are pattern / outline / anti-alias.

---

## DCSQT — Display Control Sequence Table

A linked list of **DCSQ**s. Each DCSQ:
| off | size | field |
|----|----|----|
| 0 | 2 | `delay` — start time relative to the SPU PTS, in units of `delay * 1024 / 90000` s |
| 2 | 2 | offset to the **next** DCSQ (if it equals this DCSQ's own offset → last one) |
| 4 | … | commands, each 1 opcode byte + params, terminated by `0xFF` |

**Commands:**
| opcode | name | params | meaning |
|----|----|----|----|
| `0x00` | FSTA_DSP | — | **forced** start display: shown even with subtitles off — see "Forced subtitles" below (also used by menu and in-title button graphics) |
| `0x01` | STA_DSP  | — | **start** display |
| `0x02` | STP_DSP  | — | **stop** display |
| `0x03` | SET_COLOR | 2 B | 4× 4-bit palette indices for the 4 subpicture colours |
| `0x04` | SET_CONTR | 2 B | 4× 4-bit **contrast/alpha** (0 = transparent, 15 = opaque) |
| `0x05` | SET_DAREA | 6 B | display rect: start_x, end_x, start_y, end_y (12 bits each) |
| `0x06` | SET_DSPXA | 4 B | offsets to top-field & bottom-field RLE data (from SPU start) |
| `0x07` | CHG_COLCON | var | change colour/contrast mid-display (karaoke wipes) — skip in v1 |
| `0xFF` | END | — | end of this DCSQ's commands |

A typical subtitle = **one SPU with two DCSQs**: DCSQ0 (delay ≈ 0) issues STA_DSP +
SET_COLOR/CONTR/DAREA/DSPXA (show it); DCSQ1 (delay = duration) issues STP_DSP (hide it).
**Sync the delays to the video STC** (`av_sync`), the same clock the governor/audio use.

---

## The COMMIT contract — display order, not parse order (2026-09-08)

A subpicture unit is **decoded when it arrives** but must **become visible when it is
due**, and those are not the same moment. `spu_decode` has ONE full-frame bitmap, so the
RLE decode is destructive: decoding an arriving unit replaces whatever is on screen.

Until PR #63 that was invisible. `stc` was anchored on the demux parse front and LED the
displayed picture by the VBUF depth, so a unit arriving at the parse front was already due
(`stc >= c_show`) at the moment it committed. PR #63 put `stc` on the displayed picture
(`disp_lag ≈ 0`), and the same commit now installs a window **~a VBUF depth in the future**
— blanking the outgoing unit and showing nothing until the clock catches up.

Two symptoms, one bug:

- **A re-sent button graphic blinks.** The Matrix's white-rabbit icon is re-sent
  byte-identically every 1.001 s (measured), so it blanked once per re-send.
- **Every ordinary subtitle is truncated** by up to a VBUF depth when the next line
  arrives early. Less visible only because dialogue gaps usually exceed the lead.

**The contract now enforced:**

1. **Hold** — between `DCSQ_END` (where `w_show`/`w_hide`/DAREA/palette are all known) and
   `RLE_LINE` (the destructive step), defer while a unit is committed and this one is not
   yet due. Leave on due, on a new genuine unit start, or on a bounded cap.
2. **Never open a hole the author did not write** — at `COMMIT`, if the outgoing unit's
   window abuts or contains this one's start (`w_show <= c_hide`, or the outgoing unit is
   persistent), commit as already-due. If the author DID write a gap, keep the authored
   time and let the outgoing unit hide on its own schedule.
3. **Resume at a unit boundary** — `S_IDLE` requires `sp_frame_start && sp_pts_valid` (the
   rule `S_DRAIN` already used). `spu_decode` does not backpressure `ps_demux`, so bytes
   arriving while it is busy are dropped; the hold lengthens that window, and resuming at
   an arbitrary byte would read a continuation byte as an `SPDSZ` header.

⛔ **Double-buffering the bitmap is not an option** and should not be re-proposed without
new numbers: 720×576 at 2 bpp = 829,440 bits, and at ×2 width an M10K holds 4,096 entries
⇒ ~102 M10Ks for a second copy, against 55 free (498/553). RAM is the binding constraint
here, not ALMs — 498/553 has held in every build since v0.4.0, and the build carrying this
fix measures 39,113/41,910 ALMs (93 %) with SEED 5 and clk_dec 95.57/92.68 vs the 86.0 gate.

★ **The hold's bound is measured, not chosen.** Cutting the hold short costs nothing (rule
2 stops it opening a hole), but being *in* the hold when the next unit arrives costs that
unit its head bytes. On a real subtitle stream consecutive units are **never closer than
1034 ms** (n=36, p10 1335 ms, median 2369 ms; the mux lead itself is ≈0, median −50 ms), so
a bound below that minimum can never be why a line was lost. Re-measure before retuning it.

⚠ **`menu_mode` is excluded from the hold and unchanged.** It bypasses the window entirely
and has its own re-send discriminator; menus stay bit-identical. ⚠ Note the menu re-send
discriminator (`sp_pts <= c_pts`) does **not** catch the white-rabbit chain — those
re-sends carry *increasing* PTS — so "just reuse the menu skip" is not a fix.

Gate: `bench/dvd/run_spu_window.sh` (+ `--red`); design history in `docs/stc_freerun.md`
§12.1.

### An early decode shows nothing until it commits (2026-10-23, issue #176 follow-up) — ✅ HIL (`dev-cellcmdhold12`: 0/9 blips, Mad Dog and Scene It highlights intact), MERGED PR #179

**The report.** A one-picture "purple blip" just before Mad Dog McCree's first shootout: the
whole 7×5 reticle grid visible under a blue-purple wash, ~1 s before the shootout's window
(maintainer's HDMI screenshot at 0:00:34; the HIL harness found it in ~half its HDMI
captures, on `main`'s nav too, so it predates issue #176).

**The cause, from the disc.** Cell 1's unit (the intro) is a full-screen wash: palette
[11, 15, 0, 8], contrast [0, 0, 7, 7], every pixel non-zero, shown 0.181–33.18 s. Cell 2's
unit (the shootout) is the reticle grid with contrast [0, 0, 0, 0] (fully transparent: only
the HLI's selected-button colours ever show a reticle), shown from 35.549 s. The reader
delivers cell 2's unit ~1.2 s ahead of the picture, at STC ~32.1, while the wash is still in
its window. The display-order hold waits for it to be due, but its HOLD_CYCLES bound (~700
ms) expires at ~32.8, still inside the wash's window, so the reticle grid RLE-decodes into
the ONE bitmap under the wash's committed params (the COMMIT contract above: the decode is
the destructive step). For the ~10 ms of the decode every reticle is drawn in the wash's
contrast; COMMIT then installs contrast 0 and they vanish. It is intermittent because both
the hold's expiry and the frame scan-out have to fall inside that window.

**The fix (`spu_decode.sv`, `bm_dirty`).** At the decode's first line, if the incoming unit
is NOT due and NOT contiguous with the outgoing one (an authored gap: the hold was cut short
by its bound), the layer is hidden until COMMIT, in the title domain only. The outgoing
graphic is being destroyed at that moment anyway, so hiding it is the honest picture. A due
or contiguous decode keeps showing: the outgoing window is ending on schedule, and a
persistent re-send redraws the same graphic (The Matrix's white rabbit; blanking every
decode made it blink at each re-send, arm [A]). `menu_mode` is untouched (bit-identical):
its highlight case is `hl_mask`'s, and a menu decode lands at a transition that is meant to
replace the old graphic.

**Gate.** `bench/dvd/run_spu_window.sh --red`, arm [E]: unit A visible (class 0 and 3
opaque), unit B (class 3, contrast 0) arrives 1.5 s before its show time; a probe pixel
must never show B's class-3 pixels opaque before B is due. `red-dirty` (no guard) fails
[E] (42 cycles of B in A's colours); `red-always` (every decode blanks) fails [A]. The
other subpicture gates (`run_spu_newcell`, `run_forced_subs`, `run_subpic`,
`run_flashlight`) are unchanged.

**⚠ HIL REFUTED THE FIRST VERSION (`dev-cellcmdhold11`: 4 blips in 9 junction passes).**
The harness pinned every blip to the SAME picture, cell 2 PTS 33.81–33.85: ~0.65 s AFTER
the wash's authored stop (33.18), so the wash was not inside its window and the hold-expiry
story above cannot be the mechanism. The grid's subpicture sits in the VOBU starting at
35.149 s, so it ARRIVES at ~33.8 display time, a few sectors after that VOBU's NAV pack,
which carries the shootout's 35-button HLI. Parsing a multi-button in-title HLI raises
emu's `sp_menu_early`, which drives `spu_decode.menu_mode`: WINDOWLESS display (show the
committed unit regardless of its window; set when the clock still led the picture, before
PR #63), no display-order hold, and the guard above excluded. So at ~33.8 the expired wash
came back (windowless), the grid decoded at once into the bitmap under the wash's params,
and the whole grid showed in the wash's colours until COMMIT installed contrast 0.

**The fix (`dev-cellcmdhold12`): a `title_menu` input** (emu: `sp_menu_early &&
!force_43_subp`; `tools/check_spu_title_menu_wiring.py --red`). With it, an in-title menu
keeps the windowless START (a unit shows at commit: Scene It, Harry Potter's Player Mode),
the re-send guard and the hold exclusion, but (1) a unit past its STP_DSP stays hidden, and
(2) the early-decode guard applies. Menu-domain menus and Force 4:3 Subpics are untouched.
Gate: `run_spu_window.sh --red` arm [F]: F1 an expired unit stays hidden when the mode
rises (`red-tm-expired`), F2 no early decode in old colours (`red-tm-dirty`; `red-dirty`
now fails E and F2), F3 the windowless start is kept (`red-tm-window`).

**Known limit.** The outgoing unit still loses the rest of its window from the decode on
(single bitmap; a second one costs ~102 M10K, see the COMMIT contract). That was already
true before: the commit replaced its window. Only the garbage frame is gone.

## Highlight colours replace every class (2026-09-18)

✅ **Branch `fix/spu-flashlight`: sim-proven, mutation-checked, HW-CONFIRMED 2026-09-18**
(build `DVD_flashlight_20260918_2317.rbf`). The museum is dark with the selected exhibit lit;
T2/MiB/Matrix menus are unregressed; and *Die Another Day*'s pop-up-fact subtitle track looks
right, as it also did on v0.6.1.
Field report on Scooby-Doo 2's museum: *"you are supposed to 'shine a flashlight' on
different exhibits, which should brighten the exhibit with a highlight, instead, all
highlight locations are visible as dark circles and the current highlight selection shows
up as a dark square."*

★ **Settled from the disc's bytes before any RTL was read.** VTS_02 PGCN 11 (title VOB RBN
72606…98618; buttons located by scanning every NAV pack for the screenshot's rectangle):
- **SPU:** a full-screen DAREA with `SET_COLOR [c0..c3] = [7,0,7,0]` and
  `SET_CONTR = [12,0,12,0]`. Palette 7 is black (Y 0x10), so **class 0 (the whole screen)
  and class 2 (the exhibit circles) are both black at contrast 12**: the museum is dark.
- **Selected coli:** `0x0507000c`. Class 0 stays black at 12, and **class 2 gets contrast
  0**. The selected exhibit is cut out of the darkness, which is the flashlight.

**Two shortcuts inverted it:**
1. **`subpic_blend` keyed class 0 out as "transparent by convention".** That was a Phase-1
   relic from before `SET_CONTR` and the PGC palette were parsed. The spec has no such
   rule, and it is why the darkness never drew.
2. **`emu.sv` kept a contrast-0 class's SUBPICTURE pixel inside the rect**
   (`hl_use = hl_hit_q && (hl_a != 0)`). It was written for T2 (below), and it is why the
   lit circle drew black.

**The rule now** (new **`dvd/hl_compose.sv`**, extracted from `emu.sv` so it has a bench;
combinational, so the hotspot timing is unchanged):
- **A LIVE coli** (any contrast nibble nonzero) replaces the colour AND contrast of all four
  classes inside the rect. **Contrast 0 is transparent there.** This is the spec, and it is
  what VLC's dvdnav `ButtonUpdate` does.
- **An ALL-ZERO coli is a hotspot and keeps the subpicture pixel.** This is a deliberate
  deviation for T2's root menu (`0x44440000`, HW-confirmed look, PR fj#83,
  `docs/dvd_menu_refinements.md` §1). It is keyed on the whole coli, so no disc that
  recolours is affected.
- **`subpic_blend` composites on contrast alone.** `ov_force` is now inert and was kept only
  to avoid churn in the screensaver gate.

★★ **Blast radius MEASURED, not argued** (1215 discs, 16124 SPUs, menu VOBs plus the head
of the main title):
- **The idx-0 key.** 0 menu discs and 11 title discs give class 0 a nonzero contrast. In
  the ones inspected class 0 carries **visible pixels**: *Last Ounce of Courage* and *Die
  Another Day* give it contrast 15, with the background on class 3. ⚠ On hardware *Die
  Another Day*'s pop-up-fact track looked right on v0.6.1 too, so the key's visible cost
  there is unconfirmed. *Silent Steel 2* authors a full-screen class 0 at contrast 3, and now shows
  that faint tint, as a real player does.
- **The highlight rule.** An upper bound of 22 discs have a live coli with a contrast-0
  class that the SPU draws. On the one inspected (*Big Trouble in Little China*) the SPU
  carries the normal-state text in that class and the highlighted-state text in the
  recoloured ones. The old rule drew both on top of each other; the spec rule shows only
  the highlighted state.

**Gate: `bench/dvd/run_flashlight.sh --red`.** `flashlight_tb` runs the real `hl_compose`
→ palette → `subpic_blend` chain over the disc's measured values and scores the pixel that
is drawn: lit, dimmed, or unchanged against video. Arms:
- **S1–S4:** the museum;
- **T1:** the T2 hotspot;
- **R1:** a recolour;
- **U1:** a subtitle without a box.

Mutations M1 (the old rule), M2 (no hotspot exception) and M3 (the key restored) each fail
exactly their own arm. `subpic_blend_tb`'s reference model was updated to the no-key rule,
and the screensaver, subpicture and HUD-geometry suites are green.

✅ **HW gate passed** (see the status line at the top of this section).

## The re-send guard is per cell (2026-09-18)

✅ **Branch `fix/spu-newcell`: sim-proven on the disc's real subpicture units, mutation-checked,
HW-CONFIRMED 2026-09-19** (build `DVD_spunewcell_20260919_0510.rbf`, after the two transition
rounds below). Player Mode's wand follows the selection with no blip, Scene It's Play-game
highlight works, and Matrix/MiB/T2 menus are unregressed.

**Symptom:** Harry Potter Interactive's **Player Mode** screen (Single / Multi-Player) showed no
highlight. This was PRE-EXISTING: it failed the same way on pre-STC `main`
(`docs/stc_freerun.md` §10).

★ **Measured on the board first** (current `main`, O[2] blocks): armed, video live, subpicture
shown, SPU bytes arriving, **fetched** and recolour firing were all GREEN. This retires the old
"`blk7` red, fetch never completes" reading, which was taken on a much older `nav_pci`. D-pad
navigation moves the rect. Yet between Single-selected and Multi-selected screenshots **zero
pixels change** in either graphic's region.

★ **The disc** (VTS_05 PGCN 14, five cells, **one VOB each**, `vob_idn` 12/13/14…):
- **Every cell's subpicture unit has PTS 0.333 s**, because each cell restarts its PTS.
- **Cell 1's unit is empty.** Cells 2 and 3 carry a 460-pixel graphic (x 272–464, y 315–374)
  at contrast 0, split between the two button rects (231 / 229 px). **That graphic IS the
  highlight:** coli `2220f840` recolours classes 1–3.

**The defect:** `spu_decode`'s **menu re-send guard** skips a unit whose PTS is `<=` the
committed one's. It exists for real reasons:
- a looping menu re-sends its unit every VOBU;
- Matrix's root cell sends a transparent dummy (PTS A) before the real overlay (PTS B > A).

But PTS order only means anything **within one timeline**, so cells 2 and 3's units were
skipped as "re-sends" of cell 1's empty one. **Reproduced with the disc's own units** through
the real `spu_decode`: `menu_mode=1` gives 0 non-background pixels; `menu_mode=0` gives 460.

**Fix:** a `new_cell` pulse into `spu_decode` opens the guard until the next unit COMMITS.
`emu.sv` raises it when a committed DSI's `{vob_idn, c_idn}` differs from the previous one.
- ★ **Delivery order, not read order.** The NAV pack leads its VOBU, so its DSI commits
  before that VOBU's subpicture bytes arrive. A reader-side cell pulse would run up to the
  16 KB cache ahead, and a stale re-send delivered after it could re-arm the guard against
  the new cell's unit.
- ★ **A replayed cell keeps its ids,** so a looping menu (the Matrix dummy/overlay pair the
  guard exists for) is untouched.
- ⚠ The guard re-closes at the COMMIT, not at acceptance, so an accepted-then-dropped
  (over-cap) unit does not close it early.

**Gates: `bench/dvd/run_spu_newcell.sh --red`.** `spu_newcell_tb` scores the non-background
pixels on screen:
- **[N1]:** a same-PTS unit across a cell change is shown.
- **[N2]:** the control; without a cell change it is still a re-send.
- **[N3]:** after the commit an older re-send is skipped again.

M1 (ignore `new_cell`) fails N1 only, and M2 (never re-close) fails N3 only.
`run_spu_window.sh` and `run_subpic.sh` are unchanged-green. The real-unit probe with the
fix gives 460 px (231 in the Single Player rect) in cells 2 and 3.

★★ **The first board round found a transition artefact, and it is a second mechanism.**
The maintainer reported: *"both options show highlights during the transition before the
multi-player option disappears."*
- **Why:** a menu subpicture is shown the moment it commits (`menu_mode` is windowless),
  and it commits at the PARSE front, about a VBUF depth before the display reaches its
  cell. The HLI is promoted on the DISPLAY's schedule. So for that window the new cell's
  graphic sat under the PREVIOUS cell's HLI. That HLI is the intro's single **full-screen**
  "skip" button (x 50–694, y 2–477) with the same `2220f840` colours, so it recoloured
  both wands.
- **Fix: new `dvd/hl_mask.sv`.** When `spu_decode` pulses `newcell_load` (a unit is
  ACCEPTED across a cell change, before its first pixel is written) and no HLI has armed since that cell
  began, the highlight is masked until `nav_pci`'s new `hli_arm` pulse (the next HLI
  promoted, which is the new cell's). It gates `hl_hit_q`.
- ⚠ **The race it must not lose:** if the new cell's HLI arms BEFORE its unit commits,
  masking at the commit would hide the correct highlight, possibly for good on a still
  menu whose later HLIs are continuations. `armed_since` is what prevents that.
- ⚠⚠ **HW round 2: a BLIP of both wands, then gone, then Single.** The pulse first
  fired at COMMIT. But there is ONE bitmap, and the new unit's RLE decodes straight into
  it under the OLD unit's committed params, so the graphic was on the layer, under the
  intro's full-screen highlight, for the whole decode. The pulse now fires at
  ACCEPTANCE, the cycle the unit enters `S_FILL`, before any bitmap write.
  `spu_newcell_tb` [N4] asserts exactly that ordering.
- **Gate:** `hl_mask_tb` [K1]–[K4] in the same runner. M3 (ignore `armed_since`) fails K2;
  M4 (never mask) fails K1.

✅ **HW gate passed** (status line at the top of this section).

## Forced subtitles (2026-10-03, PR #151; ✅ HW-CONFIRMED 2026-10-04)

**What it is.** A DVD marks a subtitle unit *forced* by starting it with `0x00` FSTA_DSP
instead of `0x01` STA_DSP. A set-top player with subtitles **off** still decodes the
title's subpicture stream and shows the forced units: typically a translated line of
foreign-language dialogue that the film's own audience was meant to read. Before this,
`spu_decode` treated `0x00` exactly like `0x01`, and with subtitles off `emu.sv` routed no
subpicture stream at all, so those lines never appeared. Found by the 2026-10-01
*DVD Demystified* 3rd-edition audit (3rd ed. Table 9.13 SPRM2, Table 9.3 "forced caption").

**Reference.** libdvdnav `vm_get_subp_active_stream`: in the title domain, with SPRM2's
display bit (bit 6) clear, it still resolves SPRM2's stream number through
`subp_control`. When that number names no declared stream (the default SPRM2 is 62,
"none"), it falls back to the **first declared** stream. It returns the result with
bit 7 set, meaning "only let Forced display show". VLC's `spudec` honours that as
`b_forcedonly`: it keeps the units whose parse saw `0x00`.

**What the core does.**
- `spu_decode`: `0x00` sets a per-unit `w_forced`, committed as `c_forced`. The new
  `forced_only` input gates `visible` to forced units. Every unit is still decoded and
  committed, so pressing Subtitle while a non-forced line is up shows it at once.
- `emu.sv`: `sp_disp_on` names the display-ON routing terms (five until issue #178) that `sp_route_en`
  already listed:
  - `sub_on`;
  - a menu domain;
  - a SetSTN display-on;
  - ~~`in_title_hli` (the white rabbit)~~ — removed by issue #178, see below;
  - `sp_menu_early` (Scene It).
- `fs_route = ~sp_disp_on & pgc_ctl_valid & pgc_dom_tt & (|subp_declared)` is the forced
  route. It routes `fs_log`, which is SPRM2's stream when it names a declared stream 0..15,
  else the first declared stream. It resolves through `subp_stream_map` like SPRM2, and
  drives `spu_decode.forced_only`. Because `fs_route` is the complement of the display-ON
  terms, it cannot change anything a display-on path shows.
- **Disc Menus off** works too: there is no VM, SPRM2 stays 62, and the fallback takes the
  first declared stream, which is libdvdnav's default.
- **Stream choice after the user turns subtitles off (B8):** SPRM2's stream (the disc's
  choice), not the stream the user was last on. This matches libdvdnav, and was **decided by
  the maintainer 2026-10-04**. `SUB OFF` is reached by stepping past the last track, so "the
  user's last track" would be the disc's final language.

### An armed in-title button is not a display-on path (issue #178, 2026-11-10)

**Field report (HIL, Dinosaur Disc 1).** With `SUB OFF` the film showed the English SDH
track (`Dad?`, `[ Low Rumbling ]`) — after playing without the disc's subtitle setup, and
again after stepping the Subtitle button to OFF. The disc's own "None" hid them. 30 visible
0x20 units in a 3-minute span, **none** forced, so it was not PR #151's fallback.

**Cause.** `in_title_hli` (any armed HLI outside a menu domain) was one of the
`sp_disp_on` terms, added for The Matrix's white rabbit. Dinosaur's feature carries a
single-button HLI almost throughout (124 `hli_ss=1` windows + 551 continuations, all
`e_ptm = 0xFFFFFFFF`). While it is armed and the VM does not own the route, the route was
the user's stream, `sp_user_log` = logical 0 = 0x20, decoded with every unit visible.

**Fix.** `in_title_hli` is out of `sp_disp_on`. With subtitles off, an armed in-title
button now falls into `fs_route`: SPRM2's stream (else the first declared) with
`forced_only`. That is libdvdnav: `vm_get_subp_active_stream` returns bit 7 (forced only)
whenever SPRM2's display bit is clear in the title domain, and it has no button exception.
- The button graphics are FSTA_DSP units: The Matrix's 146 white-rabbit units are all FSTA,
  all in HLI VOBUs (measured for PR #151), and Dinosaur's button windows start exactly at
  its 124 forced units. They still show.
- The Matrix with the rabbit up still routes through `vm_owns_route` (its PGC pre-command
  `SetSTN` is display-on), so nothing changes until the user steps Subtitle to OFF; then
  `fs_log` = SPRM2's stream 1 = the rabbit stream, forced only.
- Multi-button in-title menus (Scene It, motion menus) keep `sp_menu_early`, a display-on
  path. `in_title_hli` still gates in-title Select and, via `hl_btns_armed`, the mapped
  overlay space; only its routing term went.

**Known limitations.**
- A disc whose single in-title button graphic is authored with STA_DSP (not forced) and
  that never `SetSTN`s display-on will now show no button art with subtitles off. None is
  known; libdvdnav shows nothing there too.
- Dinosaur with no subtitle setup (SPRM2 = 62): the fallback is logical 0 = 0x20, and the
  forced units on that stream still show. That is PR #151's libdvdnav-equivalent fallback,
  unchanged here; a set-top player that treats 62 as "no stream" would show nothing. Not
  decided as part of #178.

**HW (2026-11-11).** Dinosaur, menu Play, Subtitle stepped to `SUB OFF`, both builds restored
to one VM snapshot: SDH in 11/12 screenshots on `main`, 0/12 on the fix; `SUB 1/3 EN` still
shows them. The Matrix's white rabbit: checked on the board by the maintainer, "looks good".
(On `main`, the rabbit with `SUB OFF` was blank: `sp_user_absent`, since the rabbit PGC
declares logical 1 only. The fix routes it through `fs_log` = SPRM2 stream 1.)

**Gates.** `tools/check_forced_subs_wiring.py` item 3b: `sp_disp_on` must not contain
`in_title_hli`, `hl_btns_armed` or `in_title_menu` (RED on the pre-fix `emu.sv`, exactly
3b). `bench/dvd/run_forced_subs.sh --red` adds three `emu.sv` mutations: re-adding the term
by name or by its definition trips exactly 3b; dropping `sp_menu_early` trips exactly 3.

**Measured** (`tools/spec_audit.py --deep`, which now reassembles each SPU unit and walks its
DCSQ table):
- A `0x00` unit is classed as an **in-title button graphic** when the VOBU it starts in has
  a live HLI (`hli_ss` with `btn_ns > 0`), and as a **forced subtitle** otherwise. The Matrix
  validates the split: 146 FSTA units in its white-rabbit title set, all in HLI VOBUs; 0
  forced subtitles in the feature.
- **Three authoring styles seen:**
  - *Forced lines inside every normal stream.* Black Hawk Down: 12/1,410 units in English
    0x20 are forced (the first at 255.5 s), with 65–67 in each other language. SPRM2 is
    never set, so only the fallback shows them. **This is the HIL vehicle.**
  - *A dedicated forced stream.* Babel: logical 2/3 map to physical 0x24–0x27, which are
    ~95 % forced (e.g. 497/521), while 0x20–0x23 have none. Its menus SetSTN `0x43`
    (display ON, logical 3), so it already worked through the display-on path.
  - *A handful in some languages only.* Casino Royale: 0x21 has 3, 0x22 has 1, 0x20 has 0.
- **Prevalence** (2026-10-03, 46 discs: 6 picked for foreign-language dialogue plus 40 at
  random, seed 20261003; 0 scan errors):
  - **8 of the 40 random discs (20 %)** carry forced-subtitle units in a title domain:
    Tomb Raider, R.I.P.D., Winn-Dixie, French1, Salt, Air Bud, Dodgeball, blast.
  - 3 of the 6 picked do (Babel, Black Hawk Down, Casino Royale).
  - This is a common authoring feature, not an edge case.
- No sampled disc marks *every* unit of a normal stream forced, the case that would put
  all subtitles on screen with subtitles off.

**Caveat, recorded and not fixed (needs a rebuild):** the COMMIT contract's contiguity
clamp (`spu_contig`) treats any committed unit as on screen. Under `forced_only`, a
committed-but-HIDDEN non-forced unit therefore still counts as the predecessor. A forced
unit that follows it, if the display-order hold is cut short, is shown at `stc` instead of
its authored time. This is bounded by the existing ~700 ms hold bound, and the HW timing
matched the subtitles-on arm. The precise predecessor would be
`c_valid && (!forced_only || c_forced)`.

**Known bound — RESOLVED by `PR #152` (2026-10-04): all 32 streams, see
`docs/track_selection.md` "32 subtitle tracks".** The note below is the pre-32 record: the reader keeps **16 of the PGC's 32** `subp_control`
entries (`subp_ctl_mem`), and the user track index is 3 bits.
- SPRM2 values 16–31 are treated as undeclared and fall back. They do not alias onto
  0–15, which the old `[3:0]` truncation would have done.
- Widening costs +16×32 flops plus a 32:1 read at ~3 % ALM headroom. Streams 16–31 are
  unreachable until then.

**Gates.**
- `bench/dvd/run_forced_subs.sh --red`:
  - `spu_forced_tb` arms F1–F6, on the real Matrix unit and its one-byte forced variant;
  - every other `spu_decode` bench;
  - four mutations, each tripping exactly its own arms.
- `tools/check_forced_subs_wiring.py`: reads the `emu.sv` seam. It is RED on `main` and on
  four mutations.
- `bench/dvd/run_subpic.sh`: unchanged, including the white-rabbit re-send chain.

## v1 scope & decisions to make (write them down as you go)

- **Palette (the main deferral):** the real 4 colours + alpha come from the **IFO PGC
  palette** (16 YCbCr entries) which we do NOT parse yet. For v1 pick a **fixed default /
  high-contrast palette** (e.g. transparent bg + white fill + black outline) and honor
  SET_CONTR alpha; note IFO-driven colours as a follow-up (couples to the deferred nav
  work). Do NOT block subpicture on IFO parsing.
- **Bitmap storage (DECIDED — full-frame):** a full 720×480 2-bpp buffer is **~68 M10K**
  (720×576 for PAL is **~81 M10K**) — the "~9 M10K" here was a mis-estimate; the real figure
  is ~68/81, still within the 259/553-block budget. Full-frame (not DAREA-bounded) was chosen
  so the render read address is a plain add (a per-line row-base accumulator, **no multiplier
  in the hot path**) — trading plentiful M10K for scarce ALMs/routing in the congested region.
- **Blend location & the routing hotspot:** the blend lands in the **congested
  decoder→overlay display region** (design is ~81% ALMs, routing-marginal). Keep the
  renderer minimal; consult `docs/roadmap.md` "FPGA congestion / resource cleanup" and be
  ready to bake in a settled A/B toggle or two to make room. Validate empirically (does it
  route? does the chroma fringe stay gone?).
- **OSD control:** add `CONF_STR` options — subtitle **on/off** + **track select** (static
  list like `O68 Audio Track`; smart per-disc enumeration needs IFO → follow-up).
- **CHG_COLCON** (karaoke wipes): out of v1 scope. *(FSTA_DSP forced subtitles: shipped
  2026-10-03, see "Forced subtitles" above.)*

## Verification discipline (repo rule)

1. **Sim first.** Extract a real subpicture SPU from a VOB (a disc with subtitles; e.g. via
   the `tools/iso_nav_check.py`-selected VTS, or ffmpeg `-map 0:s`), feed it to a testbench,
   and verify the RLE decode + DCSQ parse + blend in iverilog before building.
2. `./build_release.sh --compile` → confirm it **fits/routes** (watch the ALM % and the
   fringe — the ISO navigator's first build failed at 226% ALMs from a bad memory inference;
   see `dvd-iso-navigator` memory for the "sync-BRAM, shadow the window" lesson).
3. Branch (`feature/subpicture`), Forgejo PR via `tea`, keep this doc + roadmap Phase 10
   updated. HW-test on a subtitle disc.

## References
- DVD-Video subpicture: the SPU/DCSQ format above (public docs: dvddecrypter/dvdsub specs,
  the ffmpeg `dvdsubdec.c` and VLC `spudec` are good cross-checks for the RLE + DCSQ).
- `dvd/ps_demux.sv` (substream routing), `dvd/av_sync.sv` (STC for show/hide timing),
  `dvd/debug_overlay.sv` (existing video-path overlay tap), `dvd/mixer`/display path
  (where the blend composites).
