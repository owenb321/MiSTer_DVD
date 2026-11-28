# Overscan compensation (analog rigs) — design note

**Status:** 🔧 in progress on `feature/overscan` (2026-11-28). Phases 1–4 done in sim: the
geometry unit, `disp_hstretch` (downscale + border), `disp_vscale` (exact (N, D) pairs),
`crt_ov_map` and `sub_anchor` generalised, all fed legacy values, nothing user-visible yet.
**Next: the fit checkpoint (ALM and clk_dec Fmax of the refactor alone), then Phase 5, the
wiring.**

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
| D1 | Levels Off / 2.5% / 5% / 7.5%, uniform | Exact, small geometry set; aspect correct by construction |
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
5. Wiring (`emu.sv`, `mpeg2video.v`), `tools/check_overscan_wiring.py`, OSD rows, manual.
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
