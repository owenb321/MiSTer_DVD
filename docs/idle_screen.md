# Idle Screen — Bouncing Logo (+ startup OSD, config versioning)

**Status: ✅ HW-CONFIRMED 2026-08-26 (user report, after 5 HW rounds; PR #9 + the rounds-2-5 PR).** The three post-release feedback items land together:
config versioning (`v,1;`), the startup OSD popup (`BUTTONS[0]`), and this
idle screen.

## What it does

While no disc image has been mounted, the core renders a bouncing logo
(the DVD-screensaver trope) over the black idle raster: a 1-bpp mask drawn at
2× (up to 256×64 on screen), clamp-bouncing inside the active area, cycling
an 8-colour palette on every wall hit, flashing white for ~0.75 s on a true
corner hit. Users can replace the artwork by dropping a `boot.rom` file in
`/media/fat/games/DVD/`.

## Module map

| Piece | Where |
|---|---|
| RTL | `dvd/logo_draw.sv`: the bitmap, the `boot.rom` receiver, the pixels |
| Firmware | `dvd/fw/logo.h` (2026-12-28, `docs/firmware_model.md` §7d): the motion, the walls, the colours, the file check. `dvd/idle_logo.sv`, which did both jobs, is the bench oracle; the notes below that name it describe the behaviour both share |
| Default art + converter | `tools/idle_logo.py` → `dvd/idle_logo.mem`, `tools/idle_logo_preview.png` |
| emu glue | `dvd/emu.sv`: `logo_draw_inst`, `logo_base`, widened overlay priority mux |
| Shown over a mounted title | by the **screensaver** and **Stop** — which layers go dark with the picture is `docs/screensaver.md` |
| Tests | `bench/dvd/run_fw_logo.sh` (the firmware beside the RTL), `bench/dvd/idle_logo_tb.sv` (18 scenarios), `bench/dvd/idle_frame_tb.sv` (pixel-exact frames), fixture `bench/dvd/idle_logo_user.hex` |

## Design decisions

### ROM: four M10K, two banks — the never-garbage guarantee is structural

2048 × 16-bit (4 M10K in ×16 mode; **resolution ×4, 2026-08-26** — the
original 1-M10K/128×32 budget predated the reclaim pass, and post-reclaim
~55 M10K were free). Bank 0 (words 0-1023) is the built-in default, up to
256×64 px; bank 1 (words 1024-2047) is the user bitmap. Word address =
`{bank, row[5:0], col[7:4]}`, bit = `word[15 - col[3:0]]` — pure
concatenation + a 16:1 mux, zero arithmetic in the display hotspot (the
×10/×20 M10K modes would use all 10,240 bits but force a ÷10 into the pixel
path — rejected).

**Per-logo display scale** (fmt-1 flags bit1): 1× native (crisp, up to
256×64 on screen) or 2× classic chunky (up to 512×128). The bounce box is
the *displayed* size — **and, since 2026-09-14, the ACTIVE WINDOW rather
than a fixed 720×480** (`act_w_i`/`act_h_i` from `dvd/emu.sv`). That matters
because the logo is **not idle-only**: the screensaver and Stop both show it
over a mounted, playing title, so on a VCD in `Video Output = Progressive`
it was bouncing inside a 720-wide box on a 352-wide picture and wandering
hundreds of pixels off-screen. Both bounds clamp rather than underflow, and a
2× logo too large for the window (512×128 cannot fit 352×240) renders **native**
instead of hanging off the edge — a display decision, re-evaluated whenever the
window changes; the ROM's own scale flag is untouched. See
`docs/transport_hud.md` "The window is not the raster". The default art is authored native at 201×58 — the
same on-screen size as the old 103×29-at-2× default, at double the detail
(the disc edge no longer stair-steps; the wordmark uses 10×14 letterforms).
Legacy fmt-0 `boot.rom`s (the 128×32 / 16-byte-stride layout) still load
and display at 2×, exactly as before.

The file length is unknowable until a download ends (hps_io carries no size
up front), so a truncated good-header file *will* leave bank 1 part-written.
Robustness is therefore structural, not procedural: the ioctl write port is
hard-gated to `{1'b1, addr}` — bank 0 is physically unreachable — and the
commit rule demands an exact length match (`16 + 16·height`), so any failed
download just leaves `logo_valid=0` and bank 0 renders bit-identically to a
fresh boot. A bad-magic file produces **zero** writes (header validity
resolves at byte 6, ten bytes before the first pixel), so a stray
`boot.rom` can never brick an already-good user logo either.

`tools/idle_logo.py` initialises bank 1 as a copy of bank 0, so even a
stuck bank-select bit shows the default.

### 1 bpp, not 2 bpp

The HUD font needs outline/backing classes because it draws over arbitrary
video. The idle logo draws over guaranteed black, so the second bit would only
halve the mask to no benefit.

⚠ **That premise no longer rests on `!media_seen`, and it is worth knowing why it
still holds.** The "future pause-screensaver" this paragraph anticipated now exists
(`O[48:47] Screensaver`, and Stop), and it shows the logo over a *mounted, playing*
title — so the black is supplied by `pic_blank` blanking the decoded frame, not by
nothing having been decoded. As of 2026-09-15 `pic_blank` also blanks the
**subpicture layer** (a subtitle, a disc-menu button highlight), which until then
composited on top and left the logo bouncing through live overlay content. So the
ground really is black on every path the logo is shown on, and 1 bpp stays correct.
If some future caller draws it over live video, synthesise a halo from a second ROM
read at `x-1` — do not go to 2 bpp. Layer table: `docs/screensaver.md`.

### ⚠ Traps (also in the RTL header — keep them in sync)

1. **`$readmemh` contents reload at FPGA configuration, not at core reset.**
   Every register describing ROM contents (`logo_valid`, `u_w/u_h`, colour,
   speed) has **no reset term** — power-up init only. An OSD Reset must not
   desync geometry from bitmap.
2. **`(* ramstyle = "M10K, no_rw_check" *)` is load-bearing** — without it
   Quartus 17 can infer MLAB for a 512-deep memory and silently drop the
   init (`dvd/spu_decode.sv` precedent).
3. **`ioctl_addr` races the falling edge of `ioctl_download`** (hps_io
   updates both in one cycle) — the module tracks its own `last_addr`.
4. **`av_refresh_tick` is per-FIELD when interlaced** — the `fld_tog`
   divider halves it under `il_eff` or the two fields of a frame sample the
   logo `spy/16` px apart (edge combing on CRTs). It also runs at 23.976/25 Hz
   in the Film output modes; idle ⇒ no stream ⇒ film detect off, so that
   cannot fire in practice (documented, not compensated).
5. **`LOGO_QX_ADJ` needs no HW calibration** (unlike `SP_QX_ADJ`): the logo
   is free-floating; ±2 px is unobservable. Don't burn a hardware round on it.
6. **A CONF_STR entry would re-roll the fitter seed** — the logo ships with
   *no* OSD option; the `boot.rom` convention costs zero CONF_STR bytes.

### Verilog scheduling trap found during the reclaim pass (dvd_vm, relevant here)

A continuous assignment (and, in Icarus, even an `always @*`) that reads a
memory **word through a called function** is sensitive to the function's
arguments only — not the array. Any live re-read of a just-written array
word must be a **direct** `arr[idx]` expression. (`dvd/dvd_vm.sv`'s shared
operand reads document the full story.)

## User bitmap: `boot.rom`

Delivery is the framework's zero-CONF_STR **boot.rom convention**: Main
sends `/media/fat/games/DVD/boot.rom` (fallbacks `<rbf_dir>/DVD.ROM`,
`DVD.ROM`, `bootrom/DVD.ROM`) over `ioctl_download` with `ioctl_index==0`
at every core load. Caveat: Main skips boot.rom when the core is launched
with a **direct file path** (a file association) — the default logo shows in
that session's brief idle moments instead.

⚠ That caveat does **not** cover MGL, which was recorded here wrongly and read
as fact for months. An MGL launch leaves `path` empty in `user_io_init()`, so
`user_io_file_tx(path, …)` is never attempted and boot.rom **is** downloaded
normally; the MGL's own `<file>` mount arrives seconds later through
`user_io_file_mount()`, a different path entirely. See `docs/mgl_launch.md`
for the full launch timeline.

Format (max 528 bytes) — `tools/idle_logo.py` is the reference
implementation:

| Off | Size | Field |
|---|---|---|
| 0 | 4 | magic `"MDL1"` |
| 4 | 1 | width **minus one** (0..255 → 1..256) |
| 5 | 1 | height **minus one** (0..63 → 1..64) |
| 6 | 1 | format 0x01 (1 bpp packed, MSB-first, fixed 32-byte stride) |
| 7 | 1 | flags: bit0 = fixed colour (else palette cycling); bit1 = 1× display scale (else 2×) |
| 8 | 3 | R, G, B |
| 11 | 1 | speed: [3:0] x, [7:4] y, 1/16 px per frame; 0 = defaults |
| 12 | 4 | reserved (0) |
| 16 | 32·h | pixel rows, row 0 = top |

(Format 0x00 — dims stored as-is, 1..128 × 1..32, 16-byte stride, always
2× — is the original layout and remains accepted.)

Convert a PNG: `tools/idle_logo.py --png art.png --out boot.rom`
(`--fit` box-average downscale, `--invert`, `--colour RRGGBB`,
`--speed SX,SY`; `--verify boot.rom` round-trips + ASCII-previews).
A user-pinned speed disables the bounce re-roll.

**HW round 4 (converter rewrite):** the original `--fit` point-sampled every
Nth pixel and thresholded on luma>127 — a large colour-on-dark logo came out
all-blank, trimmed to a "valid" 1×1 rom, and the core dutifully bounced an
invisible 2×2-px dot ("the logo doesn't load"). Now: "on" = differs from the
background (alpha mask when the PNG uses transparency, else colour distance
from the median corner colour), `--fit` box-averages each cell (lit ≥30%
coverage, so thin strokes survive), and results smaller than 8×4 are refused
with a diagnostic instead of written.

Default artwork policy: **original only** — the oval-with-"DVD" mark is the
DVD Format/Logo Licensing Corp.'s trademark. Plain "DVD" letterforms are
descriptive and fine.

### Widescreen idle presentation (HW round 1 fix, 2026-08-26)

First hardware report: on a 16:9 display the logo bounced "confined to a 4:3
window". Cause: `VIDEO_ARX/ARY`'s Auto path follows the stream DAR — with no
stream it idled at 4:3 and ascal pillarboxed the raster. Fix (emu.sv, at the
`VIDEO_ARX` assigns): while `!media_seen`, present 16:9 whenever the DISPLAY
is widescreen — `HDMI_WIDTH/HEIGHT` (previously unused emu inputs) give the
scaler output mode, tested `W*2 >= H*3` (W/H ≥ 1.5: 1920×1080/1280×720/4K
wide; 640×480/1280×1024/4:3 modes not). The raster then fills the screen and
the logo bounces edge-to-edge. The mild anamorphic stretch of the logo is
accepted (same geometry as anamorphic DVD content). Independent of the
`O[20:19]` aspect option — that describes content; idle has none. The single
ARX flip at first mount coincides with the load's own scaler re-init
(stability rule respected); `HDMI_WIDTH==0` falls back to 4:3.

### Bounce-box trim (HW round 2 fix, 2026-08-26)

Second report: "the right side bounces well before the logo reaches the
border; the left overlaps a bit." Measured cause: the bounce box is the
DECLARED w×h, but the default artwork only occupied columns 3..105 of its
128-wide mask — a 22-column right margin = the box wall sitting **44 px**
past the visible art (and the near-flush left read as overlap against that
asymmetry). Fix is general, in the tool: `tools/idle_logo.py` now **trims
all artwork to its lit bounding box** — the default (now 103×29, matching
new `DEF_W/DEF_H` power-up values in the RTL) *and* user PNG conversions
(`--no-trim` keeps deliberate margins). `idle_logo_tb` T0 asserts the
`.mem`'s bank-0 bbox exactly fills the RTL's power-up dims, so the tool and
RTL cannot drift apart silently.

### OSD Reset → idle (HW round 5 request, 2026-08-26)

The `R0,Reset` OSD row toggled `status[0]`, which nothing consumed — a no-op
since the fork began. It now ORs (registered) into `reset_n`, the proven
core-load reset, which yields the requested semantics for free: playback
stops, `media_seen` clears (logo + widescreen idle presentation return), the
reader/demux/decoder and the DVD-VM (GPRMs included) restart, `css_scrambled`
clears. The two deliberately reset-less blocks survive by design: the user
boot.rom logo and the startup-OSD one-shot (Reset does not re-pop the file
picker; R-type options close the OSD as they fire, landing on the logo).

## Startup OSD popup (same branch)

`BUTTONS` was declared `input` since the fork's inception — the canonical
MiSTer direction is **output** (core→HPS virtual buttons; b[0] = OSD), so
the core could never pop the OSD at load. Now: wait-then-pulse — arm on the
falling edge of `status[0]` (end of `user_io_init`, i.e. after every
init-time auto-load), wait ~0.9 s watching for a mount, then a 100 ms pulse
(menu.cpp synthesises `KEY_F12|UPSTROKE` on the **release** edge — which is
why the console-core "hold for the window" idiom is wrong here: a mid-window
MGL mount would deassert = release = pop the OSD anyway; here it cancels).
One-shot per FPGA configuration; well under the 3 s Bluetooth-pairing hold.
Keyed on `img_mounted`, NOT `ioctl_download` — boot.rom is the *logo*, and
keying on ioctl would suppress the popup for exactly the users who
installed one.

## Config versioning (same branch)

`"v,1;"` in CONF_STR → settings persist to `config/DVD_v1.CFG`. On the
first boot after this change every option falls back to its index-0 label
(the old `DVD.CFG` is orphaned on disk, not migrated). Bump to `v,2;` on
any future incompatible O[..] relayout; range 1-99. This retires the
"delete DVD.cfg after updating" release-note workaround.

## HW gate

1. Bare core load → OSD opens by itself after ~1 s; logo bounces behind it;
   dismissing the OSD leaves the logo running; colours cycle on bounces.
2. Launch WITH a file (association/MGL) → no popup, no logo flash, playback
   normal.
3. Mount from the browser → logo gone at mount, never reappears mid-title;
   HUD/seek-bar/subtitles/menu highlights unregressed.
4. First boot after upgrade → defaults active, `DVD_v1.CFG` written on OSD
   exit, old `DVD.CFG` still on the card.
5. `boot.rom` present → custom logo, right size/colour; corrupt/truncated/
   absent → built-in logo, never garbage. `--verify` output matches screen.
6. Analog CRT 480i + PAL 576i: no inter-field combing on the logo edges;
   logo stays inside the active area under Analog Letterbox/Crop.
7. R0 Reset mid-session: no second OSD popup; user logo survives.
8. 16:9 display (e.g. 1080p out): idle logo bounces the FULL screen width;
   4:3 display modes keep the 4:3 idle frame; first mount still lands in the
   correct content aspect.
