# Overscan compensation (analog rigs) — design note

**Status:** ✅ MERGED PR #209 (2026-11-30). Built
(`DVD_overscan_20261128_1535`, timing PASS on the pinned seed) and **✅ HIL on rig 236**: every
level, position, aspect mode, PAL, SIF and Progressive measured exact on the core's own raster;
subtitles, menus and the HUD follow the box; an HDMI-only ini leaves it inert; pacing clean.
✅ The maintainer's CRT check passed (2026-11-30, §15). ✅ MERGED PR #209. Open items in §12.

## 1. What it is

A CRT overscans the picture by a few percent per edge, and on most consumer sets the
geometry controls are in the service menu. `Overscan` (OSD, analog page) shrinks the
picture uniformly on both axes (so the aspect is kept), inside a black border, on the native
raster: 480i/576i, 240p/288p, and 31 kHz analog. `H Position` / `V Position` move the shrunk
picture **inside its border**.

Why not move the picture against sync instead: NTSC 480i has about 0 lines of room above the
picture (line 21 captions sit at line 261, directly before active line 0) and about 1 below
(pre-equalizing starts at 241). The front porch is 15 dots (12 PAL), and the back porch holds
the colour burst. A rigid sync-side shift has almost no range and collides with csync,
captions and the burst. Moving the picture inside its own border has none of those problems.
(A signal cannot make a CRT shrink its scan: deflection amplitude is the set's, not the
signal's. WSS/SCART pin 8 only switch between fixed aspect modes. See `docs/roadmap.md`.)

## 2. Decisions (user, 2026-11-27)

| # | Decision | Why |
|---|---|---|
| D1 | Levels Off + 1–15 % in 1 % steps, uniform (§14; was Off / 2.5 / 5 / 7.5 %) | Aspect correct by construction; 15 % fits every mode's 2:1 scaler limit |
| D2 | Active only when `analog_want` (MiSTer.ini says the output is analog) | An HDMI-only rig is bit-identical. On an analog rig the HDMI mirror shows the borders too, because the shrink happens before the HDMI/analog split (`emu.sv` single `VGA_*` stream). Letterbox and Crop already behave this way. |
| D3 | Position moves the picture inside the border only | See §1. No sync/csync/burst/line-21 change; no movement at Off |
| D4 | Zoom-ready datapath: scale + offset per axis, horizontal in either direction | A later set-top-style 2× zoom/pan reuses `disp_hstretch` and `crt_ov_map`. Vertical upscale stays out of scope (it needs `disp_vscale` output to outrun input; `docs/standard_convert.md` Phase 4). |
| D5 | Geometry computed (`ovs_geom`), not tabled | Spec-max rule: any decoded W×H must work, not just 480/576 |
| D6 | Plain dialogue subtitles stay raw (unscaled) and are re-anchored inside the picture | A nearest-tap mapped subtitle at 0.925–0.975 drops one line in 13–40: the §9 sawtooth class PR #193 removed (`docs/crt_anamorphic.md` §9a/§9c) |
| D7 | HUD, seek bar, idle logo boxed into the shrunk picture by translating their coordinates in `emu.sv` | No change to those modules; at Off the translation is 0 |

## 3. Geometry (`ovs_geom`, `clk_sys`)

Inputs: level `k` ∈ {1,2,3}, positions `hpos`/`vpos` ∈ −3..+3, `il` (interlaced raster),
`W` (line width), `H` (active lines), `C` (the existing content band: H, 3H/4 under Letterbox,
the Standard Convert bands) and `N` (source lines per frame scan).

```
u      = il ? 4 : 2                      each side pad even on 480i/576i (mixer parity)
P_v    = u * round(H*k / (40u))          H' = H - P_v
P_h    = round(W * P_v / H)              W' = W - P_h        (aspect within 1/2 px)
step_v = (u/2) * floor((P_v/2) / (3u/2))  step_h = floor(floor(P_h/2) / 3)
top    = P_v/2 + vpos*step_v             pad_l = floor(P_h/2) + hpos*step_h
D      = (u/2) * round(C*H' / (H*u/2))   content lines (even when il)
v_off  = top + (u/2)*floor((H'-D)/u)     the mixer's disp_v_offset
vscale = (N, D), 1 < N/D < 2
```

Round is half-up. Results (checked by hand 2026-11-28, to be reproduced by the golden model):

| Raster | k | H' | W' | top ± step_v | pad_l ± step_h | Letterbox D / v_off |
|---|---|---|---|---|---|---|
| 480i, 720 | 1 | 468 | 702 | 6 ± 2 | 9 ± 3 | 352 / 64 |
| | 2 | 456 | 684 | 12 ± 4 | 18 ± 6 | 342 / 68 |
| | 3 | 444 | 666 | 18 ± 6 | 27 ± 9 | 334 / 72 |
| 576i, 720 | 1 | 560 | 700 | 8 ± 2 | 10 ± 3 | 420 / 78 |
| | 2 | 548 | 685 | 14 ± 4 | 17 ± 5 | 412 / 82 |
| | 3 | 532 | 665 | 22 ± 6 | 27 ± 9 | 400 / 88 |
| 240p, 720 | 1/2/3 | 234/228/222 | 702/684/666 | 3/6/9 | 9/18/27 | — |

Guard `ovs_bad` (N ≥ 2D, W ≥ 2W', P_h > 255, H out of range) forces Overscan off and sets a
sticky telemetry bit. Nothing past a bound turns silently into wrong output.

## 4. Implementation phases

0. Branch + this note. ✅
1. `ovs_muldiv` + `ovs_geom` + golden model, not wired. ✅ (§5)
2. `disp_hstretch`: downscale (adv 0/1/2, owed pop) + left/right pad, tied off; ref A/B vs `main`. ✅ (§6)
3. `disp_vscale`: exact (N, D) walk with a per-line serial weight divider; ref A/B; **fit checkpoint**. ✅ sim (§7); fit ⏳
4. `crt_ov_map` + `sub_anchor` generalised, legacy-fed. ✅ sim (§8)
5. Wiring (`emu.sv`, `mpeg2video.v`), `tools/check_overscan_wiring.py`, OSD rows, manual. ✅ sim (§10)
6. Build + HIL.

The full plan, with every gate and mutation arm, is recorded as each phase lands in the
sections below.

## 5. Phase 1: the geometry unit (✅ 2026-11-28)

- `dvd/ovs_muldiv.sv`: serial `round(a*b/c)` / `floor(a*b/c)`, 12-cycle shift-add multiply then a
  26-step restoring divide. `ovf` (c = 0, or a quotient past 13 bits) saturates and is never
  silent: `ovs_geom` turns it into `bad`.
- `dvd/ovs_geom.sv`: snapshots its inputs, runs five divider operations (P_v, P_h, D, step_v,
  step_h), then commits every output in one cycle and flips `gen`. An input that changes
  mid-computation is caught when the FSM returns to idle and recomputes; the stale but
  self-consistent set it committed first is replaced on the next commit.
- Outputs when not `ok` are the pass-through values (W, H, C, zero pads), so a consumer that
  selects on `ok` and one that does not see the same picture.
- `tools/ovs_geom.py`: the golden model, bit-exact including the 12-bit wrap and the guards.
  `--selftest` checks it against §3's table; `--vectors` writes the bench's 6,108 vectors
  (every position at 480/576 × 720, sampled positions elsewhere, odd sizes, Standard
  Convert's 576-into-480, and 28 guard cases).
- Gate: `bench/dvd/run_ovs_geom.sh --red`. Arms `[geom]` `[bad]` `[even]` `[border]`
  `[aspect]` `[torn]` `[restart]`; eight mutations, each failing its own arms. R1 (u = 2 on
  interlaced) and R8 (no rounding) also fail `[bad]`, legitimately: both shrink P_v, so the
  P_h > 255 guard vector no longer reaches its bound. `[restart]` scores against the DUT's
  own result for the new inputs, not the model's, so a geometry bug does not leak into it.

## 6. Phase 2: `disp_hstretch` downscales and pads (✅ sim, 2026-11-28)

- New ports `hcon_width` (content outputs, W') and `hpad_l` (black outputs before them). A line
  is still exactly `hdst_width` outputs: left border, content, right border. The border is the
  mixer's own black (Y16/U128/V128, osd 0), injected at s1 with a = b and f = 0, so the
  multiply stage is untouched.
- The divider always runs 9 quotient bits (seeded with hsrc >> 1, the first step shifting in
  hsrc[0]): 256·hsrc/hcon < 512 while hsrc < 2·hcon. For an upscale this is main's 8-step
  result one cycle later, so the only cycle that can differ from main is the first line start
  after a geometry change. A separate 8-step legacy path was built first and dropped: its
  mutation (R7, "legacy takes the 9-step divider") could not fail any arm, i.e. the
  difference is unobservable, so it was logic for nothing.
- The walk advances 0, 1 or 2 source pixels per output. An advance of 2 pops the head into the
  low tap and sets `owed`; the next cycle is a pop with no output. Upscales never advance 2.
- The FLOOR contract with `crt_ov_map` holds at any ratio against the content column
  `j - hpad_l`.
- **Not built: the pan seam** (a first source column other than 0, for a later zoom). It would
  be an initial (k, f8, facc) at prime. Left out to save logic; nothing in overscan needs it.
- `clk_en` is tied to 1 by `mpeg2video`, and neither this module nor main's honours a low
  `clk_en` on its FIFO read side (a bench that toggled it lost pixels in both). Not a defect
  while it is tied; noted so a future reuse does not trip on it.
- Gate: `bench/dvd/run_hstretch.sh --red`, bench `bench/dvd/hstretch_tb.sv`. `[ab]`: eight legacy
  geometries (including the degenerate hsrc = hdst and the pass-through) cycle-exact against
  `bench/dvd/ref/disp_hstretch_ref.sv` under random back-pressure. `[len]` `[pos]` `[pad]` `[val]`
  `[flow]`: twelve overscan geometries (720→702/684/666 with the border at both extremes,
  Crop + overscan, SIF fill + overscan, and 720→361, which advances 2 constantly) scored
  against the exact walk. Six mutations, each failing its own arms.

## 7. Phase 3: `disp_vscale` takes exact (N, D) pairs (✅ sim, 2026-11-28)

- `vscale_ratio[1:0]` became `vs_num`, `vs_den`, `vs_bot`. `mpeg2video` maps the legacy index
  for now: 0 (and 3) → (4,3,0), 1 → (6,5,1), 2 → (8,5,1). The emu port is unchanged until
  Phase 5.
- Remainder in units of 1/(2D): per output r += 2(N−D), carry at 2D. Bottom-field phase N−D
  when `vs_bot`, M_LBH's half line D.
- Weight f = floor((256r + D)/2D) from a 9-step serial divider, restarted whenever (r, D)
  changes, then clamped to ≤ 127 when r < D. The clamp keeps **f ≥ 128 ⇔ r ≥ D** exactly, which
  is the nearest-tap identity `crt_ov_map` relies on. No real overscan pair reaches the clamp
  (their remainders are multiples of 24–36, far from D − D/256); the bench uses (517, 259),
  whose walk visits r = D − 1 where the unclamped f is 128, so the clamp has a mutation that
  fails. Legacy pairs have D ≤ 5: the clamp never acts and no remainder is a tie, so the weight
  is the old sixtieths table exactly.
- The pair rides a 2-deep side queue (pushed with each routed frame-top pixel, popped at the
  head's frame-top), so the FIFO went from 39 to 37 bits and stays one M10K wide. Sticky
  `f_late` (a line start found the divider busy) and `q_ovf` (a third pending scan) make the
  two "cannot happen" cases visible.
- Gates: `bench/dvd/run_vscale_ab.sh --red` (new; bench `bench/dvd/vscale_ab_tb.sv`: 120 random
  legacy scans cycle-exact against `bench/dvd/ref/disp_vscale_ref.sv`, then 15 overscan pairs
  golden-checked for line count, tags and values, frame and field, top and bottom; four
  mutations), `run_vscale_frame.sh --red` (M5–M9 re-expressed against the pair walk) and
  `run_pause_still.sh --red` (M7/M8 re-anchored).

## 8. Phase 4: the overlay inverses (✅ sim, 2026-11-28)

**`dvd/crt_ov_map.sv`**
- Vertical: `ratio` became `vs_num`/`vs_den`/`vs_bot`. The walk counts units of 1/(2D) exactly
  as `disp_vscale` does, and the nearest tap is k+1 at r ≥ D, the point where the forward
  clamped weight reaches 128.
- Horizontal: `hextra` (hdst − hsrc, which goes negative under a downscale) became `hcon_w`,
  `h_org` and `hdst_w_in`. The rounding Bresenham seeds at `h_org` and may step 2 per column.
  With a border (`h_ovs`), columns outside the content map to 0xFFF so a highlight or menu art
  cannot draw in the border; without one the legacy right-edge clamp is kept bit for bit.
- `raw_dx` shifts the raw (unmapped) query, so a raw subtitle follows H Position.
- A ratio change mid-walk: main's remainder (sixtieths) is reinterpreted at once, the new one
  (units of 1/(2D)) keeps the old pair's units until the next band start re-arms it. They
  differ only in that window, and neither matches the forward scaler there (it takes the new
  pair from the next scan). Not a regression.

**`dvd/sub_anchor.sv`**
- Generalised from Standard Convert's two ratios to an anchor: source rows 0..`a_n` onto
  `a_d` raster rows from `a_top`, the box kept above `pic_bot`, offset ceiled to even.
- The division moved onto an `ovs_muldiv` (about 40 clk_sys after the box or the anchor
  changes; both change when a subtitle unit commits, ahead of its display). This retires the
  54615 constant multiplier.
- Standard Convert is the anchors (576, 480, 0, 479) and (576, 360, 60, 479): round half up
  in both, so the offsets are main's for every row.

**`emu.sv` (legacy-fed).** The pair is the named `ovm_*_leg` wires beside the instance;
`crt_ov_map` gets `hcon_w = hdst_w_in = ov_hdst_w`, `h_org = 0`, `raw_dx = 0`; `sub_anchor`
gets `en = std_conv_an & ~sp_map_en` and Standard Convert's anchor. `ov_hextra` is retired.
`tools/check_std_convert_wiring.py` reads the new ports (arm `map_ratio` holds the pair,
`sub_ratio` the anchor), and `run_std_rate.sh` gains W26.

**Gates**
- `run_subpic.sh --red`: `crt_ov_map_tb` T12 (main's frozen module,
  `bench/dvd/ref/crt_ov_map_ref.sv`, shadows the fixed 3/4 instance through T1–T10, equal every
  cycle) and T13 (the real scalers on overscan geometry against the inverse: nine (N, D) pairs,
  frame and both fields; six horizontal geometries including near 2:1 and a Crop origin; the
  0xFFF border; `raw_dx`). R1–R3 re-expressed on the pair walk; R8–R11 new, each failing T13
  only. The ov_mut scorer now takes the exact set of tests a mutation must fail.
- `run_sub_anchor.sh --red`: the contract arms over twelve anchors (Standard Convert, overscan
  Fit and Letterbox at every level, NTSC and PAL, moved positions, en = 0), plus `[ab]`
  against main's module (`bench/dvd/ref/sub_anchor_ref.sv`) on Standard Convert's anchors.
  Six mutations.

## 9. Fit checkpoint after Phase 4 (2026-11-28)

Built from the Phase 2–4 commit (`d837237`, everything legacy-fed, SEED 9, `dev-overscan`),
against the trick-play build `dev-trickplay10` (SEED 9) as control.

| | trickplay10 | Phase 4 | Δ |
|---|---|---|---|
| "ALMs needed" | 40,771 | 40,841 | +70 (soft: packing) |
| M10K | 521 | 521 | 0 |
| DSP | 87 | 85 | −2 |
| clk_dec −40 °C / 100 °C | 88.84 / 91.87 MHz | 86.89 / 90.15 MHz | −1.95 / −1.72 |
| clk_mem −40 °C / 100 °C | 94.02 / 90.14 | 98.11 / 93.14 | |
| timing | PASS | PASS | |

Per entity (ALMs needed): `disp_vscale` 278 → 337 (+59: the weight divider and the pair
queue; −1 DSP for the retired r·273 multiply), `disp_hstretch` 260 → 271 (+11), `crt_ov_map`
137 → 165 (+29), `sub_anchor` 37 → 115 (+78, −1 DSP).

**Decision from it: `sub_anchor` went back to a multiply.** Its serial divider saved one DSP
for ~80 ALM, the wrong way round when ALMs bind and 27 DSPs are free. It now multiplies by a
Q0.16 reciprocal: Standard Convert keeps main's exact constants (54615 at 5/6, 40960 at 5/8,
identical offsets), and `ovs_geom` computes the overscan reciprocals once (`rcp_pic` =
round(2048·H'/H) << 5, `rcp_con` = round(2048·D/N) << 5; two more operations on its divider,
≤ 0.15 row off at sy = 576).

**Timing to watch.** `clk_dec` at −40 °C is 0.89 MHz above its 86 MHz floor. Phase 5 adds
muxes on the display path in that domain (the pair, the mixer offset, the border geometry),
all quasi-static and registered at the CDC capture, so they should not lengthen a path, but
expect to need a seed sweep (`tools/seed_sweep.sh`) for the final build.

## 10. Phase 5: the wiring (✅ sim, 2026-11-28)

**OSD.** `P2O[65:64] Overscan,Off,2.5%,5%,7.5%`, `H3P2O[68:66] H Position,Center,Right 1..3,Left
3..1`, `H3P2O[71:69] V Position,Center,Down 1..3,Up 3..1`. Menu-mask bit 3 = `(status[65:64] ==
0)`, so the positions are hidden at Off. These are the first status bits ≥ 64 this core uses
(never allocated: every saved config reads Off / Center, no `v,N` bump). ✅ Our Main saves and
restores them (OSD save, core reload; 2026-11-30); stock Main not checked by hand (§12).

**Request.** `ovs_lvl = analog_want ? status[65:64] : 0`. `ovs_ok` (committed by `ovs_geom`) is the
only select every consumer uses, so with Overscan off, or on an HDMI-only rig, each one is on its
legacy expression (kept as named `*_leg` wires where it was an inline expression before).

**Geometry inputs (`emu.sv`).** w = `ov_hdst_w` (the width `disp_hstretch` emits), h = `act_h_eff`,
il = `fields_eff`, n = 576 under Standard Convert else h, c = 480/360 under Standard Convert,
3h/4 under Letterbox, else h.

**Decoder (`mpeg2video.v`).** The bus is captured in clk_dec on the 2-FF-synchronised edge of
`ovs_gen`; `ovs_ok_c` and the values are registers from then on. `disp_vscale` gets
`disp_vscale_en | ovs_ok_c` and the captured pair (bottom phase on); `disp_hstretch` is enabled
by `ovs_ok_c` too, with `hcon_width`/`hpad_l` from the capture; the mixer's `disp_v_offset` is the
captured `voff` ahead of every legacy term.

**Overlays.** `crt_ov_map`: vertical enable, pair, bar and band from the geometry; crop enable,
`hcon_w`, `h_org`, `raw_dx`. `sub_anchor`: enabled for raw subtitles under Overscan too;
anchored to the picture box (`rcp_pic`, `top`) for plain Letterbox (whose raw subtitles may sit in
its bars) and to the content band (`rcp_con`, `voff`) otherwise; kept above the picture's last row.
HUD, seek bar and idle logo take `ov_hx/ov_vy/ov_aw/ov_ah`, the box when `ovs_ok`, the old nets
otherwise.

**Telemetry.** Word 26 `[15:13]` = {`ovs_bad`, disp_vscale's synchronised sticky `f_late`, `q_ovf`}.
All three should always read 0.

**Gates added or updated in this phase**
- `tools/check_overscan_wiring.py --red` (new): the request, `ovs_geom`'s inputs, the OSD rows, the
  decoder's ports, the capture, the three display stages, `crt_ov_map`'s box, the qsf. Twelve
  mutations.
- `check_ov_geom_wiring.py` / `check_p240_wiring.py`: the overlays take the box nets, whose legacy
  branch is the old net; `run_ov_geom.sh --red` gains M12–M14.
- `check_std_convert_wiring.py`: the inverse's pair/bar/band and `sub_anchor`'s anchor behind
  `ovs_ok`; `run_std_rate.sh` W18/W22/W26 re-anchored.
- `check_drc_wiring.py` (word 26), `check_vm_snap_wiring.py` (menu mask).
- `resample_chain_tb` `+ovs` arms: the real chain (addrgen → resample → disp_vscale →
  disp_hstretch → pixel_queue → mixer, against the real sync_gen) placing the shrunk picture,
  scored at the mixer output: first/last line, D lines (D/2 per field), no hole, the picture from
  `padl` for `hcon` pixels with black either side.

## 11. Phase 6: build and HIL (2026-11-28)

**Build** `DVD_overscan_20261128_1535` (commit `dfe3f56`, SEED 9, no sweep needed): "ALMs
needed" 41,006 (98 %), M10K 521, DSP 86; **clk_dec 90.27 MHz at −40 °C** (91.47 at 100 °C;
trick-play control 88.84), clk_mem 95.11 / 94.63; timing PASS. Per entity against
`dev-trickplay10`: `emu` +316 ALM in all: `ovs_geom` + `ovs_muldiv` 267 (new), `crt_ov_map` +115,
`disp_vscale` +87, `disp_hstretch` +80, `mpeg2video` own +45, `emu` own +80, `sub_anchor` −5.

**HIL** (rig 236, analog-want ini, control `dev-trickplay10` first). Instrument: the core's raw
raster screenshot (`mister.py shot`, upstream of the scaler), on `tools/make_overscan_pattern.py`'s
patterns (1-px white frame on the picture edges, grid, circle), measured by bounding box.

| Case | Picture | Borders L/T/R/B | Frame | Circle w/h |
|---|---|---|---|---|
| Control / new build Off, 480i | 720×480 | 0/0/0/0 | 4 edges | 323/323 |
| 2.5 %, 480i | 702×468 | 9/6/9/6 | 4 edges | 315/315 |
| 5 %, 480i | 684×456 | 18/12/18/12 | 4 edges | 307/307 |
| 7.5 %, 480i | 666×444 | 27/18/27/18 | 4 edges | 299/299 |
| 7.5 % Right 3 / Left 3 | 666×444 | 54/18/0/18, 0/18/54/18 | 4 edges | 1.0 |
| 7.5 % Down 3 / Up 3 | 666×444 | 27/36/27/0, 27/0/27/36 | 4 edges | 1.0 |
| 7.5 % Right 1 + Down 1 | 666×444 | 36/24/18/12 | 4 edges | 1.0 |
| 7.5 % + Letterbox | 666×334 at line 72 | 27/72/27/74 | 4 edges | 1.320 (Letterbox Off 1.329) |
| 7.5 % + Crop | 666×444 | 27/18/27/18 | top/bottom (sides cropped) | 1.361 |
| PAL 576i 5 % / 7.5 % | 685×548 / 665×532 | 17/14/18/14, 27/22/28/22 | 4 edges | 1.003 |
| SIF on native 240p, 5 % | 684×228 | 18/6/18/6 | 4 edges | (352→720 fill) |
| Progressive 480p 2.5/5/7.5 % | 702×468 / 684×456 / 666×444 | +1 px right of centre | 4 edges | 1.0 |

- **Off = control:** identical geometry; pixel difference ≤ 11 levels, inside the clip's own
  frame-to-frame noise (two shots of the same build differ by up to 15).
- **Progressive's one-pixel shift is pre-existing:** the control build on Progressive also starts
  the picture at x = 1 and loses the rightmost column. Overscan inherits it. Not fixed here
  (see §12).
- **HDMI-only gate:** `vga_scaler=1` (so `analog_want` = 0) with Overscan 7.5 %, Right 3, Down 3:
  the full, unshrunk frame, identical to the control.
- **Overlays (real discs):** The Naked Gun at 7.5 % (Auto → Letterbox, 16:9): dialogue subtitles
  sharp and centred on the picture, the second line in the letterbox bar as plain Letterbox
  allows; the HUD's bottom 18 lines higher than at Off; with Right 3 / Down 3 the picture,
  subtitle and HUD all moved +27 px / +18 lines. Men in Black 3's root menu at 7.5 %, Right 3,
  Down 3: the highlight on PLAY MOVIE, then on SPECIAL FEATURES after Down, on the shrunk art.
- **Pacing** (The Naked Gun, 480i, 7.5 %): 0 lates, 0 drops, 2.501 refreshes per frame, rates
  nominal; A/V figures identical at Off and 7.5 % (−89 ms drift / +116 ms play error, a property of
  the disc and session, not of Overscan).

## 12. Open items

- ✅ **The maintainer's look on a CRT** (2026-11-30, §15). Separately, the rig's analog capture path
  (RetroTINK-6X on YPbPr → Hagibis) read "No Signal" with `vga_mode=ypbpr`, with and without
  `vga_sog=1`, so HIL measured the border on the core's raster, not through the analog chain.
- **Word 26 [15:13] is not in the telemetry JSON:** Main's `dvd_ctl.cpp` decodes bits 0–12 only.
  A Main follow-up should add `ovs_bad`, `vs_f_late`, `vs_q_ovf`.
- **Status bits ≥ 64:** ✅ saved from the OSD and restored across a core reload on our Main
  (maintainer, 2026-11-30). Stock Main is not checked by hand. It shares the same generic
  `DVD_v3.CFG` save path (the file is 16 bytes = 128 status bits), so the risk is low.
- **Pre-existing, not this feature:** the Progressive raster's one-pixel horizontal shift (above).
- `hil_suite` was not run: the change does not touch the VM, reader or nav path.
- Zoom/pan: see `docs/roadmap.md`.
- **Signal-side alternatives (discussed 2026-11-28, after a Discord thread).** Porch or sync
  changes cannot shrink the picture. At the fixed 27 MHz dot clock the 720 active pixels always
  take 53.3 µs, and a CRT's width comes from its deflection, not its sync width, so a porch change
  only MOVES the picture. A resample-free horizontal shrink needs a faster dot clock, one PLL
  setting and raster per step. That is rejected: the whole pipeline (ascal/HDMI, captions,
  overlays, Standard Convert) assumes 27 MHz, and vertically there is no equivalent. A
  sync-relative position shift, however, is lossless and works at Off. It is queued as **Analog H
  Offset** in `docs/roadmap.md`, and it will replace the in-border `H Position` (decided 2026-11-30:
  for centring, the two are redundant). The border here is video black (Y 16) inside active video, not
  blanking: the timing is identical to Off.

## 13. The geometry is a table (2026-11-28, by user decision)

**Why.** The divider-based `ovs_geom` cost 267 ALM (its `ovs_muldiv` 98 of them), the largest
single item in the feature, at 98 % "ALMs needed". The spec-maximum rule (`CLAUDE.md`) sizes
DVD-Video *structures*; overscan geometry is not one, so it does not require computing any W×H.
What still applies is **never truncate silently**: a raster the table does not list gets Overscan
*off* with `bad` set (telemetry word 26 [15]), never a guessed geometry.

**What is listed.** The rasters the core produces: (H, interlaced) ∈ 480i, 480p, 576i, 576p, 240p,
288p; W ∈ 720, 704, 544, 480, 352 (the decoded `mb_width·16`, or 720 under the SIF fill); base
modes Fit, Letterbox 3/4, Standard Convert Fit (576 → 480) and Standard Convert Letterbox
(576 → 360, 480-line raster only). **In practice the width is always 720:** Overscan only runs on
an analog rig, where the core already fills every sub-720 line out to the 720 raster (the SIF /
SVCD horizontal fill), so a 640-wide file arrives as W = 720 and is shrunk normally (measured on
the rig, below). The other widths stay in the table for a path that does not fill. What falls
back to off is an unusual **height**: a raster that is not 480/576/240/288 (a 720×400 file plays
in a 400-line window), and a 576-line source on the NTSC raster without Standard Convert.

**The table.** One 256 × 40 M10K, `dvd/ovs_geom.mem`, generated by `tools/ovs_geom.py --rom` from
`geom()`, the same equations the divider computed (§3). A two-word vertical record per (level,
raster class, mode) — P_v, step_v, D, the letterbox slack term, the two subtitle reciprocals —
and a one-word horizontal record per (level, raster class, width) — P_h, step_h. 48 + 90 valid
records. The positions' shift-adds, the atomic commit and every consumer are unchanged.

**Proof that nothing listed moved.** `run_ovs_geom.sh` now (1) fails if the committed `.mem` is
not byte-identical to a fresh generation, (2) scores the RTL against `geom_rtl()` (a listed
geometry = `geom()`, the divider version's model, bit for bit; unlisted = off + bad) over **every
listed geometry × level × all 64 positions** (15,904 vectors), and (3) carries eight new mutations
(interlace class, step, the unlisted-width guard, torn commit, restart, the slack term, the
reciprocal words, the level stride). Because every listed result equals the divider version's,
the HIL measurements in §11 stand for every listed raster.

**Cost (refit, SEED 7 after a sweep: SEED 9 missed clk_mem at 88.37 MHz).** `ovs_geom` 267 →
**149 ALM** (−118; the raster-class comparators and the commit arithmetic remain), M10K 521 → 522,
DSP 86. Device: "ALMs needed" 41,002 (98 %). Timing: clk_dec 91.93 / 91.59 MHz, clk_mem 97.73 /
100.63 (@100 °C / @−40 °C), PASS. Build `DVD_overscan_20261128_1656`. Against `dev-trickplay10` the
whole feature is now about **+200 ALM** by entity, +1 M10K, −1 DSP.

**HIL smoke of the table build** (`DVD_overscan_20261128_1656`, SEED 7, rig 236): 480i 5 %
684×456 at 18/12/18/12; 7.5 % Right 3 666×444 at 54/18/0/18; PAL 5 % 685×548 at 17/14/18/14:
identical to the divider build (§11). A 640×480 file at 7.5 %: filled to 720, then 666×444 at
27/18 (listed, see above). A 720×400 file at 7.5 %: the full, unshrunk 720×400 picture (the
fallback), 0 lates. The rig was restored afterwards.

## 14. Range and positions widened (2026-11-28, maintainer's CRT test)

**Why.** On the maintainer's CRT 7.5 % still left overscan, and nudging the position showed the
picture edge: the range was too small and four steps too coarse for the spread of sets.

**Decisions (user, 2026-11-28).** Off + **1–15 % in 1 % steps** (one uniform size, aspect kept);
**positions in fixed steps, ±7**, 4 px horizontally and one field line vertically (4 frame lines
on 480i, which keeps each border even, 2 on progressive), **clamped** at the border, so at a small
size the picture stops at the raster edge before the last steps.

**Limits.** The scalers stop just under 2:1. The tightest mode is Standard Convert + Letterbox
(576 source lines into 360 before overscan): its ceiling is just under 20 %, so 15 % is inside
every mode, and `tools/ovs_geom.py --selftest` checks every listed geometry is usable at every
level. Vertical resolution on 480i is 4 frame lines, ~0.8 %, so 1 % steps are about as fine as
is useful (1 % and 2 % can round to the same border on a 480-line raster).

**Implementation.** Level = percent: P_v = u·round(H·p / 100u). The step_v/step_h terms are gone;
`ovs_geom` computes `top`/`pad_l` as side ± n·step clamped to [0, P_v] / [0, P_h], and `raw_dx` =
pad_l − side_h. The table splits in two (read in parallel): a 512 × 40 vertical ROM, one 2-word
record per (level, raster, mode) in 16 slots per level (240 valid), and a 512 × 9 horizontal ROM,
P_h per (level, raster, width) (450 valid): `dvd/ovs_geom_v.mem`, `dvd/ovs_geom_h.mem`. Status
bits relaid out (none of it shipped): Overscan `O[67:64]`, H Position `O[71:68]`, V Position
`O[75:72]`; menu-mask bit 3 = `status[67:64] == 0`. The manual states the three rows as ranges
(`tools/docs_check.py` `VALUES_DOCUMENTED_ELSEWHERE`, as for A/V Offset).

**Gates.** `run_ovs_geom.sh --red`: both images must equal a fresh generation; 25,184 vectors
(every listed geometry at every level, all 256 position pairs on 480i/576i × 720 Fit and
Letterbox, eight pairs elsewhere, unlisted rasters off); nine mutations including the clamp.
`check_overscan_wiring.py --red` and `check_vm_snap_wiring.py` follow the new bits.

**Build** `DVD_overscan2_20261128_1745` (`dev-overscan2`, commit `d8d65559`, SEED 7 held without a
sweep): clk_dec 93.12 / 89.48 MHz, clk_mem 98.42 / 100.04 (@100 °C / @−40 °C), PASS. "ALMs needed"
41,029 (98 %), M10K 524 / 553, DSP 86. `ovs_geom` 162 ALM, 3 M10K. Installed on rig 236 as
`_Other/DVD_overscan2_20261128_1745.rbf` for the maintainer's CRT test.

## 15. Separate H and V Overscan (2026-11-28, maintainer's CRT test)

**Why.** The maintainer's set has no width control in its service menu: the sides needed 10 %,
while its height, already set in the service menu, needed none. A uniform size shrank the height
for nothing.

**Decision (user).** Two rows, `H Overscan` (`O[67:64]`) and `V Overscan` (`O[79:76]`), each Off /
1–15 %. Equal values keep the aspect exactly; unequal values change the picture's shape on
purpose, to undo a set's own geometry.

**How equal stays exact.** The horizontal border is still derived from a vertical border: the one
the H level *would* give on this raster (u·round(H·p_h / 100u)), scaled by W/H. So with equal
levels P_h is the same number as before, and both ROM images are byte-identical to the uniform
version's; only the horizontal record is now addressed by the H level.

**Per-axis enables.** `ovs_geom` commits `ok_h` and `ok_v` (and `ok` = either), each axis
carrying its geometry only when shrunk and neutral values otherwise. Every consumer selects on its
own axis:
- vertical (`ok_v` / captured `ovs_okv_c`): `disp_vscale`'s enable and pair, the mixer offset,
  `crt_ov_map`'s vertical walk, `sub_anchor`, the overlay box's y / height;
- horizontal (`ok_h` / `ovs_okh_c`): `disp_hstretch`'s enable and border, `crt_ov_map`'s columns
  and `raw_dx`, the overlay box's x / width.

This is not cosmetic. With V at Off, engaging `disp_vscale` at a 1:1 pair would drop the last
line (it emits an output while receiving the next source line); with H at Off, enabling
`disp_hstretch` at hsrc = hdst takes its degenerate ~1:1 fallback. Neither may happen, and the
`R11` / `R14` mutations prove the gates catch it.

**Gates.** `run_ovs_geom.sh --red`: 29,792 vectors including every (H, V) level pair (one axis
off included) on 480i, 576i and 480p; R10 (the horizontal record read with the V level) and R11
(`ok_h` raised by V alone) added. `check_overscan_wiring.py --red`: both level wires, both
enables to the decoder, the capture, the per-axis muxes; R13 (levels swapped) and R14 (the
stretcher engaged by V alone). The overlay, p240, Standard Convert, VM-snap (menu mask: both rows
Off) checkers follow. Cost: a second 4-bit level, a split enable through the decoder and the
consumers' muxes; expected tens of ALM, no M10K.

**Build** `DVD_overscan3_20261128_1927` (`dev-overscan3`, commit `ba21814f`): SEED 7 missed clk_mem
(84.59 MHz @100 °C); SEED 9, first in the sweep: clk_dec 90.16 / 90.17 MHz, clk_mem 101.65 / 103.23
(@100 °C / @−40 °C), PASS. "ALMs needed" 40,926 (98 %), M10K 524 / 553, DSP 86. `ovs_geom` 167 ALM.
`run_trick_decode` (the decoder with the new ports) PASS against the local library.

**HIL on `dev-overscan3`** (rig 236, analog-want ini, 2026-11-28; control arm `trickplay11` = `main`
before this branch). Off/Off against the control: Progressive, Letterbox and SIF screenshots
bit-identical. 480i and 576i differ only inside the shot's own frame-to-frame MPEG noise:
consecutive shots of ONE build differ as much (576i max 13 on odd rows either way). A
single-shot hash is not an identity test for interlaced patterns, because the hash set is the
GOP × field pairings. H × V matrix, pattern picture rectangle and 1-px white frame scored against
`tools/ovs_geom.py`, 15/15 exact:
- 480i: H10/V0, H0/V10, H5/V12, H15/V15, H1/V1, H10 Left 7 (V position inert with V Off), V10
  Up 7 + Right 7 (H position inert with H Off), H12/V4 Right 3 Down 2.
- Letterbox: H10, V8.
- 576i: H10, V10, H7/V3 Left 2 Up 1.
- SIF 240p: H8, V8.

Progressive H10 and V10 land 1 px right of the model. That is the pre-existing Progressive 1-px
shift (§12); the control shows it at Off. Naked Gun at H10/V0 and H0/V10 (live OSD switch): every
border pixel black in 54 shots, subtitles sharp and inside the picture, the HUD boxed (it moved
up with V), 0 lates and 0 drops over 30 s. Not re-run on this build: HDMI-only inertness (the
`analog_want` gate did not change).

**Second HIL round on `dev-overscan3`** (same day):
- HDMI-only ini (`vga_scaler=1`): with H/V 10 % plus offsets, then H 15 %, the screenshot hash
  equals the control's Progressive Off shot. Inert.
- Standard Convert To NTSC on the 576i pattern: H10, V8 and H6/V6 Left 3 Down 2 are exact against
  the model (c = 480, n = 576).
- Pause at H10/V5 with offsets, on moving footage: 6/6 identical frames, no combing. The HUD and
  seek bar are boxed. 0 lates and 0 parity heals.
- MiB 3 disc menu, H10 Left 3 then V10 Down 3 switched live: the picture box is exact and the
  highlights land on the buttons.
- `hil_suite` against `trickplay11`: 14 checks, 0 regressions, 0 FAIL. The capture checks are
  NODATA on both arms: this rig's capture sees the analog chain.

Left for the maintainer: the CRT look, and OSD save → reboot → restore of the bits ≥ 64.

**The maintainer's CRT check** (2026-11-30, `dev-overscan3`, S-Video on a consumer CRT with no
service-menu width control):
- With the tube's V size set to match its horizontal overscan, 11 %/11 % keeps the aspect right.
- With V size recalibrated in the service menu to show the full height, H 11 % / V Off with
  H Position Left 1 shows the whole picture, aspect right. This is the unequal case the H/V
  split was made for.
- The settings were saved from the OSD and persisted across a core reload.

## 16. Analog H Offset replaces H Position (2026-12-22, `dev-hoffset`, ✅ MERGED PR #214)

**Why.** Agreed on 2026-11-28 and 30 (§12, `docs/roadmap.md`): centring a picture on a CRT by
moving hsync against the active window, as Jotego's cores do. It is lossless (no crop, no
resample) and works with Overscan Off. For centring it does the in-border `H Position`'s job, so
that row is **retired in the same change** (user decision 2026-11-30). In-border H Position only
won on displays that auto-centre (scalers, capture) and on range at 15 %, and neither is a CRT.
`V Position` stays until a vertical offset exists (deferred: csync's half-line structure, line 21
and field parity all key on raster line counts).

**Decisions (user, 2026-12-22).** `H Offset`, `P2O[83:80]`, Center / Right 1..7 / Left 7..1 (the
old row's code layout, code 15 unlisted = Center), **2 source px per step, ±14 px ≈ ±1.04 µs**.
Not `H3`-hidden. Fresh bits, not `O[71:68]`: a stale, hidden H Position value would otherwise
shift the picture for a user who runs Overscan Off. Removing a row needs no `v,N` bump.
`O[71:68]` stay unused.

**Mechanism.** `rtl/mpeg2/syncgen_intf.v` gains `hs_adj` (signed, source dots), added to
`horizontal_sync_start` / `_end` **before** the pixel-repetition 2x+1 doubling. So the pulse keeps
its width and moves 2·adj clocks on the 1716-dot raster, or adj on the 858-dot one.
- ⛔ **Not through the modeline walk.** Every modeline register write pulses `syncgen_rst`
  (`rtl/mpeg2/regfile.v`), which restarts the raster. An OSD click must not do that. The
  adjust bypasses the regfile and only moves the pulse, so at most one line glitches.
- syncgen runs on `dot_clk` = `clk_sys`, the same domain as `status`, so it needs no CDC.
- `dvd/hoff_ctl.sv` (a module because `emu.sv` has no bench) owns three things:
  - the decode: Right k → −2k (sync earlier, picture right), Left k → +2k;
  - the `analog_want` gate (an HDMI-only rig is bit-identical);
  - `cc_hpos` and the overlap `blank`.

**What follows the sync, and what had to be made to:**
- **The csync block** (`dvd/csync_smpte.sv`) locks to the emitted hsync edge, and the line wrap
  is far away (1471 of 1716). It follows automatically. `csync_field_tb` [G1]–[G8] hold at
  ±14 on both standards, SMPTE and 2H.
- **The colour burst** (`sys/yc_out.sv`) restarts its counter on hsync, so it follows
  automatically.
- **vsync does NOT move.** Its sample dots are 0 / halfline, and a HW round says never re-anchor
  them on hsync (`rtl/mpeg2/syncgen.v` comment). The hs↔vs phase therefore shifts by ≤ 1 µs, by
  the same amount on both fields, which preserves the half-line.
- **Line-21 captions had to be compensated.** `cc_line21` places the waveform in raster dots
  (`CC_START` = 16), and CEA-608 times it from the line's hsync (10.5 ± 0.25 µs). A ±1 µs sync
  move would push it out of tolerance. So cc_vbi takes `cc_hpos = h_pos − 2·adj`. The shift is
  even, so `h_pos[0]` (cc_line21's ce2) keeps its phase. The caption starts 139 dots
  (858 − 735 + 16 = 10.30 µs) after the previous hsync at every offset (`cc_e2e_tb`). It never
  wraps: 32 clocks of start against a 28-clock maximum shift.
- **Room.** The front porch is 15 dots on NTSC (720..734) and 12 on PAL (720..731). At PAL
  Right 7 the sync starts at 718, overlapping the last 2 of 720 px. Those pixels are forced
  black (`hs_blank` in the output stage, gated by a non-zero offset so Center is bit-identical),
  because sync-on-green, YPbPr and composite would otherwise carry picture inside the sync tip.
  Left: back porch 60/68 dots. On NTSC composite/S-Video the burst (about 20..54 dots after the
  sync ends) reaches the first active pixels from about Left 6. This is accepted and in the
  manual. Both effects sit at the picture's extreme edge, which a CRT hides.
- **HDMI.** ascal never reads `i_hs` (it frames on DE/VS), so HDMI is unaffected even on an
  analog rig. The one exception is the 2 blanked px at PAL Right 7, which HDMI's mirror shows
  too.
- `ovs_geom`'s `hpos_c` is tied to 0, so `raw_dx` is constant and the in-border position
  arithmetic is pruned. The `crt_ov_map` `raw_dx` path stays: it is bench-proven, and it is
  what a pan would drive.

**Gates.**
- `bench/dvd/run_hoffset.sh --red`:
  - `hoffset_tb`: [A] the decode table, every (analog_want, code). [B] on all 7 rasters,
    instances at −14/−2/0/+2/+14 against Center, clock by clock:
    - B1: h/v/DE/vsync bit-identical;
    - B2: the hsync equals the reference moved d clocks;
    - B3: DE overlap only at PAL Right 7;
    - B0: the reference is pinned to the modeline constants, with an X guard. The first draft
      compared X with X and passed: the `sync_reset` needs a falling `syncgen_rst`.
  - `cc_e2e_tb` at codes 0/7/8: the real `syncgen_intf` + `hoff_ctl` + `cc_vbi`, demodulated
    at the pins, with the start pinned to 139 dots after the hsync. This bench had **no
    runner** before this change.
  - Red arms: the sign, the `analog_want` gate, the blank, a start-only move (widens instead of
    moving), hs_adj unwired, the bench model's sign, the caption uncompensated.
- `run_csync_field.sh` gained ±14 arms (14 arms).
- `tools/check_hoffset_wiring.py --red` (R1–R10). `check_overscan_wiring.py` now pins
  `hpos_c = 4'd0` and the row's absence.

**Not done / limits.**
- No vertical offset.
- The range is ±14 px. A set off by more than about 2 % of the width needs its service menu.
- `vga_scaler=1` rigs get nothing (`analog_want` = 0), as with Overscan.
- The maintainer's set ran `H Position Left 1` (4 px in-border). The equivalent is now
  `H Offset Left 2`. Their saved value is simply ignored.

**Build** `DVD_hoffset_20261222_1858` (`dev-hoffset`, commit `c8c1ff32`, SEED 7, the pinned seed,
first try):
- clk_dec 91.37 / 90.65 MHz and clk_mem 96.15 / 98.55 MHz (@100 °C / @−40 °C): PASS.
- "ALMs needed" **41,359**, which is −58 vs `main`'s 41,417: the pruned in-border H Position
  paid for the feature. M10K 524, DSP 86 (unchanged).

**HIL** (rig 236, analog-want ini: `composite_sync=1`, `vga_scaler=0`; 2026-12-22), using the §11
patterns (`tools/make_overscan_pattern.py`), with H Offset switched live through the OSD:
- **NTSC 480i, paused** (one field held):
  - the core's raster (ascal's input) is byte-identical at Center, Right 3, Right 7, Left 1
    and Left 7: one md5 for all of them;
  - unpaused shots differ only by ≤ 3 levels around the circle's edges, which is the pattern
    loop's MPEG noise. Two Center shots differ just as much.
- **PAL 576i, paused:**
  - Right 6 and Left 7 are byte-identical to Center;
  - Right 7 blanks **exactly columns 718–719 on all 576 rows** (1,152 px) and nothing else.
    That is the designed overlap blank, and it takes the pattern's 1-px white frame on the
    right.
- **HDMI unaffected:** the Hagibis is cabled to HDMI on this rig (§12 records the analog path
  reading No Signal). At 1080p the picture's edges sit at capture columns 240 and 1679 at
  Center, Left 7 and Right 7. The one exception is PAL Right 7, whose right edge moves to 1675:
  the 2 blanked px, ×2 scaled. So ascal ignores the moved sync, as designed.
- **The maintainer's CRT check** (composite NTSC, 2026-12-22): the checklist run on a set, no
  issues reported. That covers the analog shift by eye, live switching and line-21 captions,
  which no capture can see (VBI is outside DE; `cc_e2e_tb` covers it in sim).
- **Analog pins, measured** (2026-12-22, second round): MiSTer VGA → RetroTINK-6X YPbPr input →
  Hagibis at 1080p, `vga_mode=ypbpr`, `vga_sog=1` (a fresh stock `MiSTer.ini`). The circle's
  right edge on the §11 pattern, scaled by the 40-px grid's period (2.045 capture px per output
  px), 3-frame bursts after a live OSD change:

  | Raster | Right 7 | Left 7 | Right 1 | Center again |
  |---|---|---|---|---|
  | 480i | +14.2 | −13.7 | +2.0 | 0 |
  | 480p | +14.2 | −13.7 | +2.0 | 0 |
  | 576i | +13.7 | −14.2 | +2.0 | 0 |
  | 576p | +14.2 | −14.2 | +2.0 | 0 |
  | 240p | +13.7 | −13.7 | +2.0 | 0 |
  | 288p | +13.2 | −14.2 | +2.0 | 0 |

  Expected ±14 / +2. The residue is the capture's half-pixel grid. The 6X held lock through
  every live change; frames inside each burst are identical. Control `DVD_dvdvr2_20261222_0452`
  at Center = this build at Center in all six rasters. The 6X crops a few px each side, so PAL
  Right 7's two blanked columns are outside its window here (seen on HDMI above).
- **RGB with composite sync** (same day, 6X on its RGBS input; `vga_mode=rgb`,
  `composite_sync=1`, `vga_sog=0`), so the core's own `csync_smpte` block is in the path:
  Analog CSync = SMPTE and = 2H each give the same table as YPbPr, all six rasters within
  ±0.3 px of ±14 / +2 (288p Right 7 +13.7), no lost frame after any live change. Control at
  Center locks on all six.
  - ⚠ Instrument traps on this chain: the analog I/O board's SOG switch sitting between
    positions gave a rolling, 240-line-tall picture on BOTH builds (it, not the ini, is why §12
    read "No Signal" on YPbPr); and the 6X's own menu, left open, overlays the picture's left
    third, so measure on the right side.
- **`hil_suite` against `DVD_dvdvr2_20261222_0452`** (8b6a839, the netlist merged as `main`):
  14 checks, build FAIL 0.
  - Two NODATA, both Mad Dog VTS 15 `no_freeze` / `no_silence`, reproduced 2 of 2 on the
    build. The control passed 2 of 2. **Not a regression.** The build's timing matches the
    control's junction for junction, and every frame in the disputed window matches a
    control frame at capture-noise level (MAD 2.2–2.7, the same 0.4 s offset). The aligner
    labelled cell 1's pictures as cell 22: Mad Dog reuses the footage, and which label wins
    depends on frame phase. It then found cells 1–2 "on screen for only 0.7 s".
  - The rest of the suite was at Center, where the change is equivalent by construction.
    The suite exercises the netlist, not the offset.
