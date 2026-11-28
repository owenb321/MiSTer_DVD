# Overscan compensation (analog rigs) — design note

**Status:** 🔧 in progress on `feature/overscan` (2026-11-28). Phase 1 done: the geometry unit
exists and is gated, nothing is wired into the core yet. **Next: Phase 2, `disp_hstretch`
downscale + padding, tied off and A/B'd against a frozen copy of `main`'s module.**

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
2. `disp_hstretch`: downscale (adv 0/1/2, owed pop) + left/right pad, tied off; ref A/B vs `main`.
3. `disp_vscale`: exact (N, D) walk with a per-line serial weight divider; ref A/B; **fit checkpoint**.
4. `crt_ov_map` + `sub_anchor` generalised, legacy-fed.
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
