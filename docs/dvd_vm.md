# DVD-VM interpreter (`dvd/dvd_vm.sv`) — Phase 4 disc menus

> **★ Since 2026-10-07 the VM is MICROCODE: `docs/nav_engine.md`.**
> - `dvd/dvd_vm.sv` is a hardwired wrapper around a sequencer running `dvd/nav/vm.uasm`.
> - Every semantic below still holds, transaction for transaction: the hardwired FSM
>   this note describes is kept as the A/B oracle, `bench/dvd/ref/dvd_vm_hw.sv`.
> - Read "Execution model" as the meaning of the microcode. Its labels name the old
>   states (`IDLE`, `WAIT`, `FETCH`, `PMRD`, ...).

**Status: HW ROUND 1 PASSED core acceptance (2026-07-07, branch `feature/dvd-vm`);
round-2 fixes shipped, re-test pending.** Sim: unit tb (`bench/dvd/dvd_vm_tb.sv`: 27
golden-model vectors bit-exact + 9 dispatch scenarios) + reader+VM end-to-end
(`bench/dvd/iso_reader_vm_tb.sv`) + PTT resolve (`bench/dvd/iso_reader_ptt_tb.sv`).

**HW status (3 rounds): CORE ACCEPTED — merged as PR fj#82.** BBB/MiB/Matrix all
navigate menus and play the correct titles/features. Remaining items are per-disc
nav_pci highlight rendering + transition polish, tracked in
**`docs/dvd_menu_refinements.md`** (a follow-up track, not a phase gate). `O[1]` Disc
Menus defaults **On** (index 0, `menus_on = ~status[1]` in `emu.sv`); Off gives Phase-3
playback. This note said "defaults Off" until 2026-10-07. T2 Ultimate — an extreme case
(GPRM timeline state machine) — surfaced highlight fill/offset/visibility +
transition-freeze issues recorded there.

### HW round 1 (what the user confirmed on the DE10-Nano)

**Accepted:** BBB boots the FP chain → menu → **selecting Play runs the correct main
movie** (the headline largest-VTS failure — fixed). POST kicks back to the menu at
feature end (BBB). Menus-Off = clean Phase-3 regression. MiB/Matrix menus navigate.

**Round-2 fixes (HW-confirmed):**
- **OSD track controls stopped working after a disc-menu track pick** ✅ fixed + HW-
  confirmed. The SetSTN→SPRM mux preferred the disc's SPRM permanently. Now most-
  recently-touched wins (`vm_owns_aud`/`vm_owns_sp` clear the instant the OSD control
  moves). See emu.

**Round-3 fix (re-test pending) — Matrix special features all played the main movie:**
Two causes, both needed:
- `JumpVTS_TT`/`JumpTT` used an entry-scan heuristic that falls through to SRP[0] = the
  feature when title PGCs carry no entry markers → added the real **VTS_PTT_SRPT**
  `vts_ttn→pgcn` resolve (reader S_PTT_MAT/OFF/PGC; `iso_reader_ptt_tb`). *(Phase-6
  mechanism pulled forward for the title-jump case; chapter/PTT skip UI still Phase 6.)*
- **The real blocker:** Matrix has **no VMGM VOB** but routes menus through VMGM PGCs
  used as **0-cell command-only dispatchers** (a GPRM state machine — a VTSM Root's
  `pre = JumpSS VMGM pgc 19` reads `g[15]` and jumps to the chosen special's title).
  The reader **rejected any VMGM/VTSM jump when the menu VOB was absent** → `pgc_error`
  → the VM fallback played the feature. Fixed: gate on the VMGI / VTSI only; the menu
  VOB is optional (a 0-cell PGC is a command stub the VM runs; `iso_reader_vmgm_tb`).
  Decoded from the real disc with `tools/nav_extract.py` + `iso_nav_check.py`.

**Open follow-ups (need HW to diagnose; not blocking):**
- *Matrix main-menu highlight arrives one menu-loop late when the intro is skipped*
  (returning from a movie/submenu). The highlight is correct once it appears — this is
  a nav_pci HLI arm-window-vs-re-anchored-STC timing issue after a jump (the Phase-3
  "stream-lead" family), self-heals on the menu's next PCI re-send. Deferred.
- ~~*MiB "Play" cuts the menu's transition animation short with a brief black frame
  before the feature.*~~ **✅ RESOLVED — HW-CONFIRMED 2026-07-14.** MiB "Play" now plays the
  authored menu→feature transition through (the FBI / copyright warning clips) instead of
  cutting out early and jumping straight to the movie. The earlier "VBUF flush discards the
  animation tail" framing was incomplete — the real symptom was the menu→title Play dispatch
  chain (`LinkPGN 5` → `LinkTailPGC` → POST → `JumpSS`/`JumpTT`) landing past the authored
  transition cells; the recent VM navigation corrections fixed the landing (most likely the
  Scene It `JumpVTS_TT`/`JumpVTS_PTT` `jump_vts <= cur_vts` fix, PR fj#120, and/or the
  `V_PGSCAN` program-map fix, PR fj#122). User-confirmed on hardware.
- *Selecting a commentary track silences the menu's own audio* — expected when the
  menu VOB has no such substream; low priority.

## What it is

The DVD Virtual Machine: executes the disc's 8-byte navigation commands (PGC
pre/post/cell command tables, menu button commands) so authored discs behave like
they do in a standalone player / VLC:

- **Boot**: mounting an ISO with `O[1] Disc Menus = On` runs the **First Play PGC**
  instead of auto-playing a heuristic title. BBB's `JumpTT 4` warning-clip chain,
  MiB's logo → conditional menu route — all just work off the disc's own program.
- **Menus route correctly**: MiB's 0-cell **JumpSS trampoline** (root stub →
  `g14=0x3500` → VMGM dispatcher PGC → `JumpSS VTSM vts 2` → `LinkPGCN 5`) executes
  for real — the Phase-2 `best_menu_vts` heuristic becomes a fallback only.
- **Buttons execute**: the Phase-3 micro-bridge (LinkPGCN/LinkTailPGC only) is
  deleted; a button's command runs through the same interpreter (SetGPRM dispatch,
  JumpTT to any title, CallSS, SetSTN...).
- **Titles end properly**: POST commands run when a PGC finishes (after the video
  drains), typically jumping back to a menu.
- **Stream selection**: `SetSTN` writes SPRM1/2 and drives the demux audio/subpicture
  track selects (the disc's audio/subtitle menus now actually switch streams).

## Semantics (frozen decode)

A faithful port of **libdvdnav `src/vm/decoder.c` `eval_command`**:

- Compare ops: 1 `&` (bitwise AND ≠ 0), 2 `==`, 3 `!=`, 4 `>=`, 5 `>`, 6 `<=`, 7 `<`;
  op 0 = always true.
- Set ops: mov, swap (`reg2` gets old `reg`), add/mul **clamp to 0xFFFF**, sub
  **clamps to 0**, div/mod **by zero → 0xFFFF**, rnd = 1..data, and/or/xor.
- `Goto` lines are 1-based within the current block; `Break` ends the block and is
  identical to falling off the end (pre → play, post → authored next_pgcn, cell →
  advance).
- Per-type ordering: types 1/2/3/5 evaluate the compare **before** the set
  (`link_cond_l` latched in V_EXEC); **type 4 sets first and compares after**
  (V_LINKEV uses the live `cond_v4`) — this is the `g9 += 1, if (g9 >= 3) LinkTailPGC`
  loop-counter idiom.
- **Deviation**: command types 5/6 use the **vmcmd.c bit layout** (if_version_5 /
  set_version_3). decoder.c marks its own type-5/6 handling "FIXME wrong" (it reads
  bits 51:48 as both compare and set register); our `decode_vmcmd` (a vmcmd.c port)
  validated MiB/Matrix/T2 with zero unknown-bit warnings, so vmcmd.c wins.
- `eval_reg`: bit7 = SPRM (index & 0x1F), else GPRM (& 0x0F). Link-subinstruction op
  = **low 5 bits** of byte 7 (decoder.c `getbits(4,5)`).
- **JumpSS vs CallSS share `lnk_op` 6/8 but DECODE DIFFERENTLY** (decoder.c). For the
  VTSM sub-destination (`getbits(23,2)==2`): **JumpSS_VTSM** = `vtsN getbits(31,8)`,
  `VTS_TTN(SPRM5) getbits(39,8)`, `menu getbits(19,4)` → *opens a new VTSI (changes VTS)*.
  **CallSS_VTSM** = `menu getbits(19,4)`, `rsm_cell getbits(31,8)` → *no vts field; STAYS
  in the current VTS* (vm.c: "Must be called before the domain is changed"). Sharing one
  handler (applying JumpSS's vts field to CallSS) was the **Matrix "Follow the White
  Rabbit" boot bug**: the bumper's `CallSS VTSM (menu 3, rsm_cell 1)` was read as "jump to
  VTS 1", and VTS1's VTSM Root command-stub trampolined `JumpSS VMGM PGC19 → JumpTT 6` =
  the rabbit branch PGCN 6, so the rabbit played for the whole feature. Fixed by splitting
  the VTSM branch on `lnk_op` (CallSS → `jump_vts = cur_vts`, no SPRM5 write). Regression:
  `dvd_vm_tb` [S10]. See [[matrix-white-rabbit-always-on]].
- **In-title `LinkPGCN` must carry `cur_vts`, not `vm_vts`** (the multi-PGC GAME-title VTS
  bug — Tomb Raider "return to a previous choice freezes"; ✅ **HW-CONFIRMED + MERGED PR fj#145**,
  2026-07-29). A title is entered via `JumpTT`,
  which deliberately sets `vm_vts=0` (the title→VTS resolution lives in the reader). An
  in-domain PGC link (`LinkPGCN` / `LinkTopPGC` / `LinkNext/Prev/GoUpPGC`) shipped
  `jump_vts <= vm_vts = 0`, so the reader tried to load "VTS 0" instead of staying in the
  current title → mis-resolve → `S_DONE` dead-end → video freeze. Movies never do a
  cross-PGC in-title `LinkPGCN` (single-PGC titles), so only multi-PGC game titles hit it;
  TR's choices return to earlier PGCs via `LinkPGCN`. Same class as the `JumpVTS_TT` "Scene
  It boot bug". Fix: `link_jump_vts = (vm_dom==DOM_TT) ? cur_vts : vm_vts` at all three
  in-domain PGC-link sites (menu domains keep `vm_vts`, authoritative). Pinned on HW with
  the reach-history overlay (rows 21-26: reader dead-ended `menu_dom=0`, `cur_vts` fell 5→0
  across the PGC chain). Regression: `iso_reader_intitle_link_tb`. NB this also DISPROVES the
  old "VMGM PGC4 1-cell PRE-dispatcher" theory — the freeze is TITLE-domain, and
  `iso_reader_predispatch_tb` shows 1-cell dispatchers already work.
- **Menu-domain `JumpVTS_TT`/`JumpVTS_PTT` must carry `vm_vts`, not `cur_vts`**
  (the **Hobbit boot-loop bug**, `feature/zero-cell-robustness`, 2026-08-19 —
  the mirror image of the two entries above). The Scene It boot fix hardcoded
  `jump_vts <= cur_vts` in both ops; correct *in a title*, but from a MENU the
  "current VTS" is the menu's VTS (`vm_vts`, kept exact by `JumpSS/CallSS_VTSM`)
  and `cur_vts` is the STALE last-played-title VTS. THE_HOBBIT_UNEXPECTED_JOURNEY
  boots FP → `JumpTT 4` (a VTS_03 warning) → … → VTS_01 VTSM pre `JumpVTS_TT 3`,
  which dispatched with vts=3 and reloaded the warning instead of VTS_01's
  settings-trampoline title 3 — so the trampoline POST's `g[6]=1` menu-entry flag
  never set and the boot ping-ponged VMGM ⇄ VTSM ⇄ warning forever (the HW black
  screen with Disc Menus On). Most discs never expose it: their boot never plays
  a title from a *different* VTS before the menu. Fix: both ops now use
  `link_jump_vts` (the domain-dependent rule above) — in-title behaviour is
  bit-identical by construction. Same change retires the documented
  `JumpSS_VTSM` vts==0 quirk (its `vm_vts` fallback → `link_jump_vts`, so a
  title POST's "stay in current VTS" resolves via `cur_vts` instead of shipping
  0 → `pgc_error` → a fallback title replay). Regressions: `dvd_vm_tb` S19/S20
  (the disc's real 34-command trampoline POST + 11-command VTSM pre, golden-model
  register-exact), `bench/dvd/iso_reader_zerocell_tb.sv` (the full boot chain
  over a synthetic ISO with the disc's real command bytes AND its zero-backed
  cells — which the pipeline handles fine; the wedge was never the zeros), and
  the `iso_reader_vm_tb` fixture grew an honest 4-sector title (its old 2-sector
  title relied on the quirk's fallback replay for T2's menu-key timing).
- **Cross-PGC `LinkPTTN` + SPRM5-after-JumpTT** (the Tomb Raider "choice → clip →
  return to the same choice **freezes**" *residual*, after the `LinkPGCN` fix
  above; ✅ **HW-CONFIRMED + MERGED PR fj#145**, 2026-07-29 — open-door + look no
  longer freeze). Pinned on HW with the row-22 last-jump overlay: both freeze spots
  reached title PGCs (VTS5 PGC4, PGC11) whose POST is a `LinkPTT` (LinkPTTN),
  vts correct — so the dead-end was the `LinkPTTN` itself. Our VM only followed a
  `LinkPTT` whose part is a program of the *current* PGC (light `V_PMRD` walk); on
  multi-PGC game titles the part lives in a *different* PGC, so `pg_tgt > nr_pgms`
  overflowed → benign `vm_adv` → `S_DONE` → freeze. **Fix (two coupled parts):**
  (1) `dvd_vm.sv` — on that `V_PMRD` overflow (cross-PGC), fall back to the EXACT
  `VTS_PTT_SRPT` resolve (`jump_ptt`, like `JumpVTS_PTT`), staying in the current
  title (`jump_ttn = SPRM5`), PRE skipped (libdvdnav LinkPTTN); same-PGC /
  single-PGC-movie `LinkPTT` still uses the light `V_PMRD` path, unchanged.
  (2) `dvd_iso_reader.sv` — `res_ttn` (→ SPRM5 = VTS_TTN) was `= want_ttn`, which
  the PTT resolve clears in `S_PTT_PGC` *before* `pgc_loaded`, so on any disc with
  a `VTS_PTT_SRPT` a `JumpTT` left **SPRM5=0** → (1)'s `jump_ttn=SPRM5` resolved
  part N of title 0 = garbage. `res_ttn` now = `cur_ttn` (the persistent
  loaded-title vts_ttn latched in `S_PTTLD_MAT`) — a real latent bug beyond Tomb
  Raider. Regression: `iso_reader_linkptt_tb`. See [[tr-intitle-linkpgcn-vts-freeze]].
- The **golden model is `tools/dvd_vm_ref.py`** (same eval + a vm.c-level dispatcher);
  `dvd_vm_tb` checks the RTL against its emitted vectors **bit-exactly, including the
  rnd LFSR16** (taps 0/2/3/5, seed 0xACE1, stepped once per rnd op).

## Registers

- **GPRM[16]** × 16 bit; `gprm_mode` stores SetGPRMMD's counter bit (the mode bit is
  written even when the guard fails, per decoder.c). Counter-mode GPRMs **tick at 1 Hz**
  (see "DVD-game entropy" below).
  ★ **The GPRMs are an M10K, not flops** (2026-09-26, `docs/logic_reclaim.md` §9):
  operands are loaded in `V_OPRD` before `V_EXEC`, writes go through one registered
  request with forwarding into the compare operands, and reset/mount clear the array by
  a 16-cycle walk. Touch `gprm[]` only in its port block (`tools/check_gprm_ram.py`).
- **SPRMs implemented**: 1 ASTN (init 15 = none), 2 SPSTN (init 62), 3 AGLN, 4 TTN,
  5 VTS_TTN, 6 TT_PGCN, 7 PTTN, 8 HL_BTNN (init 0x400), 9/10 NVTMR (stored, never
  fires), 13 PML. **6 and 7 follow a title as it plays** (2026-10-08,
  `docs/nav_engine.md` §5a), as libdvdnav's `set_PGCN` / `set_PGN` do:
  - SPRM6 = the PGCN of every title-domain PGC load, before its PRE;
  - SPRM7 = the reader's global part of the playing cell (`ptt_upd`), held until the VM
    is at rest.

  Before that, both were set only at a jump. Constants per libdvdnav `vm_reset`: SPRM0/16/18 = 'en' (the OSD
  Player Language), 12 = 'US'. **SPRM14 / 15 / 20 are NOT constants** since
  PR #154: they come from `dvd/player_regs.sv` (see "Player parameters
  SPRM14/15/20" below). The old values were 0x100 / 0x7CFC / 1, and 1 is region 1,
  not "region free" as this line used to say.
- **SPRM8 shadows nav_pci's live selection** while buttons are armed (D-pad moves
  change it outside the VM); `SetHL_BTNN` / link button fields write both `sprm8`
  and nav_pci (via the new `sel_force` port).
- Reset domain: **`reset_n`, NOT `pipe_rst_n`** — GPRM/RSM state must survive seeks
  and jumps (the pgc-palette seek-reset lesson). A mount (`start`) runs `vm_reset`.

## Player parameters SPRM14/15/20 — ✅ HW-CONFIRMED (2026-10-05), MERGED (PR #154)

**What.** A disc's commands can *read* three player parameters: SPRM14 (the TV the
player drives), SPRM15 (the audio it can play) and SPRM20 (its region). They used to be
libdvdnav's constants (`0x0100` / `0x7CFC` / `0x0001`). `dvd/player_regs.sv` now computes
them, and `dvd_vm`'s `sprm_read` returns its `cfg_sprm14/15/20` ports. The block is
combinational, with no functions and no casts (the Quartus 17 lessons).

**Why (measured in the 2026-10-01 *DVD Demystified* 3rd-edition audit):**
- **SPRM20:** 507 of 1,430 library discs read it.
  - `0x0001` is **region 1**, not "region free". The bit is one-hot, so no value means
    "every region".
  - In `dvd_vm_ref` boot, 65 of 120 region-reading discs take another path when the region
    changes. That path is usually a single-cell PGC with an indefinite still and no
    commands: the "wrong region" screen.
  - So a region-2 or region-4 disc would show its dead end on this core.
- **SPRM14:** 30 discs read it. MGM-style discs pick a 4:3 or a 16:9 copy of their intro
  from it, and the constant said "4:3 TV, pan&scan" on every setup.
- **SPRM15:** read by 6 discs. The constant claimed SDDS and every karaoke mode.

**The mapping:**

| Register | Value | Source |
|---|---|---|
| SPRM20 | one-hot of the **lowest region the disc allows** | VMGI `vmg_category` byte 0x23. Bit n set = region n+1 **prohibited**. A mask of 0 reads region 1 (the old value). |
| SPRM20, all prohibited | `0x0001`, plus `rmask_all_prohibited` | The anti-autoswitch trap. It is visible on telemetry word 14 bit 9 and Main's `flags.rgn_allp`, never silent. |
| SPRM14 | Progressive, Auto or Fit: `0x0C00` (16:9, wide) | `aa_live` low |
| | Progressive, Letterbox: `0x0200` (4:3, letterbox) | `aa_live` high (explicit Letterbox), `aa_sel` 2 |
| | Progressive, Crop: `0x0100` (4:3, pan&scan) | `aa_live` high (explicit Crop), `aa_sel` 3 |
| | Interlaced, Auto or Letterbox: `0x0200` (4:3, letterbox) | `aa_live` high, `aa_sel` 0/2 |
| | Interlaced, Crop: `0x0100` (4:3, pan&scan) | `aa_sel` 3 |
| | Interlaced, Fit: `0x0C00` (16:9) | `aa_sel` 1. Fit applies no correction, which is only right on a widescreen set. |
| SPRM15 | `0x5800`: AC-3 + MPEG + DTS | b11 DTS = `pass_mode \| cb_tables_ok`. Without Passthru and without the DTS codebooks: `0x5000`. SDDS and karaoke stay clear. |

**Decisions:**
- **SPRM20 = the first region the disc allows** (user, 2026-10-01). This is the 3rd
  edition's "autoswitching player" (p. 5-21), and there is no OSD option.
  - **Rejected: an OSD region setting.** It just moves the dead end to a menu.
  - **Rejected: refusing discs.** The core never refuses a disc for its region
    (`conformance.md` "Region enforcement" ⛔).
- **SPRM14 follows Analog Aspect** (user, 2026-10-04, "Analog Aspect decides").
  - `aa_sel` is `aa_osd_sel`, so the B15 Aspect button counts.
  - `aa_live` is the SAME net that gates `analog_letterbox`/`analog_crop`.
    `tools/check_player_regs_wiring.py` and `tools/check_prog_aspect_wiring.py` [5]
    enforce it.
  - ★ Since PR #155 that net is `interlaced_eff | sel==Letterbox |
    sel==Crop` (`docs/crt_anamorphic.md` §13): an explicit Letterbox/Crop now corrects the
    Progressive picture, and SPRM14 follows it there. Auto and Fit on Progressive still read
    `0x0C00`. The old note here said SPRM14 would follow "without new wiring"; that was
    only half true. It follows automatically only because `aa_live` became one named
    net with an evaluated definition. Under the roadmap's first sketch (Auto letterboxing
    on `analog_want` rigs), a raster-level `aa_live` would have made Auto report a 4:3 TV
    while not letterboxing.
- **SPRM15 claims DTS whenever the core can play it.** Passthru always carries it, and
  Decode needs the codebook copy to have passed. A disc that picks its DTS track for a
  DTS-capable player then gets sound.

**When the mask is read (reader).** The VMGI is first read on the First Play or VMGM
jump. Its 45-byte `S_FETCH` window at @132 or @200 does not reach byte 0x23, so both jump
paths now fetch @32 first.
- New state `S_VMG_CAT` (code 14, which was free) latches `vmg_rmask <= rbuf[3]`, then
  re-arms the original fetch from the same resident sector. No new sector is read.
- So the disc's mask is in place when First Play's `pgc_loaded` pulses, before its PRE
  commands run.
- `vmg_rmask` resets to 0 on `rst_n` **and on every mount** (`start`), so a previous
  disc's mask cannot leak into the next disc's region check.

**Known limitations:**
- **No physical region-2 or region-4 disc exists in the library.** The region path is
  proven offline (synthetic masks in `dvd_vm_ref`) and in benches only.
- **On Progressive under Auto or Fit, SPRM14 says 16:9**, even on a 4:3 HDMI display.
  ascal letterboxes 16:9 content there anyway, so a disc's 16:9 choice still looks right. A
  user who picks Letterbox or Crop on Progressive now gets the 4:3 answer
  (PR #155). `disp_wide_q` (emu) already knows the HDMI display shape,
  if Auto should ever follow it.
- **libdvdnav is no longer an oracle for the discs that read SPRM14.** It still answers
  `0x0100`/`0x7CFC`/`1`, so `tools/nav_diff.py` reports a boot divergence on HARTSWAR_169,
  SPECIES2 and the 21 others in the status log entry on an HDMI setup. That divergence is
  by design, not a regression. Compare under the analog Crop profile, whose SPRM14 matches
  libdvdnav's, or use `dvd_vm_ref.py --player`.
- **The SPRMs are read live.** A disc that reads one, and then sees the user change
  Analog Aspect mid-session, keeps whatever branch it already took. That is the same
  as a set-top player whose TV setting is changed mid-disc.

**Verification:**
- `bench/dvd/run_player_regs.sh --red`:
  - `player_regs_tb` [P1–P4]: all 256 masks, every output path × aspect, the
    DTS/Passthru combinations, and the decided spot values.
  - `dvd_vm_tb` [S26]: a region-check block (`if (SPRM20 & 4) Goto`) and live reads.
  - `iso_reader_vm_tb` T1/T10: the mask held at First Play's `pgc_loaded`, the FP PRE
    reading SPRM20 through `player_regs`, and the remount clear.
  - Six mutations, each caught by its own arm.
- `tools/check_player_regs_wiring.py --red`: the emu seam, with eight mutations. It is
  RED on `main`.
- `tools/dvd_vm_ref.py --player hdmi|analog-auto|analog-fit|analog-lb|analog-crop
  [--rmask HEX]` mirrors `player_regs` for offline boots.
- **Offline (library boot diff):** see the status log entry.
- **HW (2026-10-05, `DVD_playerregs_20261004_2358`, control arm `DVD_subp32_20261004_1603`,
  Debug Overlay `{PGCN, VTS}`):** HARTSWAR_169 on Progressive boots VTS 3 (16:9 MGM intro)
  where `main` boots VTS 4; under Interlaced + Letterbox both boot VTS 4; 13_CONVERSATION
  (mask 0x00, reads SPRM20 -- a broken region loop would land on its VTS 6 dead end) parks
  at the same `5/0` on both. Build: `clk_dec` 90.87 / 86.9 MHz, +142 ALM vs the control.

## DVD-game entropy (Scene It et al.) — ✅ HW-CONFIRMED (PR fj#119)

**HW (2026-07-13, `DVD_gameentropy_20260713_1839.rbf`, O[1] Disc Menus ON):** Scene It plays
a **different question on each disc load** (the old build always replayed the same clip). The
"Optreve reset / re-shuffle" screen is Optreve's normal behaviour (→ main menu). Separate,
still-open Scene It nav bugs (NOT entropy): boots to a question before the Optreve-reshuffle →
main menu (boot-path ordering); HP Menu re-plays the logo instead of parking on the authored
indefinite-still menu. Trace with `tools/bin/trace_boot` / `trace_menukey`.

**The only entropy on a real DVD player is wall-clock time.** Game discs (Scene It,
DVD trivia titles) randomize question order from it. libdvdnav's analogues:
`srand(time.tv_usec)` at init (`dvdnav.c:200`) seeds `rand()` for the `rnd` set-op, and
counter-mode GPRMs return wall-clock elapsed seconds (`decoder.c:69 get_GPRM`). **Before
this feature both were deterministic in our core** (fixed LFSR seed 0xACE1 reset each mount;
counter never ticked) → Scene It asked *identical questions in identical order every play*.

Verified mechanism (SCENEIT_JR, traced with `tools/dvd_vm_ref.py` + `decode_vmcmd`):
```
PGCN 1: SetMode Counter g[13] = 0x79   ; g13 becomes a wall-clock-seconds counter
PGCN 3: g[13] = 0                       ; re-seed the counter (still counting)
PGCN 8: g[14] += g[13]                  ; HARVEST elapsed seconds (entropy)
        SetMode Register g[13] = 0x400  ; done sampling; g13 back to a register
        g[2] += g[14] ; g[2] %= 0x27    ; time-entropy picks the question index
```

The core now injects real entropy (emu drives a **free-running `clk_sys` counter** —
session-lifetime, not reset by mount/seek — into `dvd_vm`):

1. **`rnd_seed`** — the entropy counter, latched into the LFSR at mount (`start`),
   forced nonzero (an all-zero LFSR locks at 0). Our `srand(usec)` analogue.
2. **`entropy_stir` / `entropy_val`** — any gamepad edge folds the counter into the LFSR
   (`lfsr ^= entropy_val`, idle-gated) so `rnd` varies per play from **user-navigation
   timing** even for discs (e.g. Scene It HP) that seed only from `rnd`.
3. **`sec_tick`** — a 1 Hz pulse; counter-mode GPRMs `+1` per elapsed second, applied
   **only in `V_IDLE`** (never while a command is writing a GPRM, so it can't race). One
   pending flag is enough — commands finish in ≪ 1 s.

Bit-exactness: the golden model and `dvd_vm_tb` PART 1/2 drive the fixed 0xACE1 seed with
no ticks/stir, so all existing vectors are unchanged. `dvd_vm_tb` PART 3 + `dvd_vm_ref.py
Regs.tick()` cover the tick, seed variation, stir, and the zero-seed guard.

### Seed hardening — the wall clock (2026-08-25), and what it is NOT

**Status: 🔧 shipped as HARDENING, unverified. It fixes no known symptom.**

`rnd_seed` was `entropy_ctr[15:0]` alone, sampled when `dvd_vm` sees `start` (the mount) —
entropy only if that instant is user-timed. `hps_io`'s **`TIMESTAMP`** (seconds since the
epoch, sent by Main once at core load, before any mount — `user_io.cpp` `send_rtc(3)` just
before reset release) is now XORed in, both halves so a 16-bit seed still moves with the
high word:

```verilog
wire [15:0] vm_rnd_seed = entropy_ctr[15:0] ^ hps_timestamp[15:0] ^ hps_timestamp[31:16];
```

That is the source libdvdnav uses (`srand(time.tv_usec)`), it costs nothing, and it
degrades to the old counter-only value if a framework never sends it. **But it was
written for a diagnosis that turned out to be wrong** — see the retraction in
`docs/disc_sweep.md` "Round-8": Weakest Link's repeated question came from the disc's own
seeding commands being SKIPPED, not from a stale seed. Do not cite this as the fix for
anything until some symptom actually confirms it.

**Also shipped, and this one stands on its own: an LFSR zero-lockup guard.**
`entropy_stir` did `lfsr <= lfsr ^ entropy_val` unguarded, and `entropy_val` is a
free-running counter — it lands on the LFSR's own value roughly once in 65,536 stirs. Zero
is absorbing for this LFSR (`lfsr_next` of 0 is 0), so every later `rnd` would return 1
forever. The stir now falls back to `0xACE1`, the same guard `lfsr_seed` already had.
Test: `dvd_vm_tb` PART 3 **T5**.

### Menu over a boot chain — why a skipped intro can break a game disc

Game discs put **setup** in their boot chain, and their Root-menu trampoline jumps past
it. Weakest Link is the worked example (full command dumps in `docs/disc_sweep.md`
"Round-8"): `rnd`-seeded question state is written by VTS21 PGC24/PGC28, while
`VTSM(21) Root → VMGM 4 → JumpTT 21 → PGC1 dispatcher` lands straight on the menu (PGC30).
Press Menu during the intro and the game plays unseeded — the same question for every
player. **libdvdnav does the identical jump** (`tools/bin/trace_menuearly`), so this is
what a real player does too.

Two things were checked before considering any change, and both are worth remembering:

- **UOPs cannot help here.** WL sets **no** prohibition bits: 4,257 title PGCs with
  `prohibited_ops == 0`, and every NAV pack in the boot clip with `vobu_uop_ctl == 0`
  (`tools/` scan, 2026-08-25). Same as Atmosfear. Enforcing UOPs is still a legitimate
  spec feature we have punted, but it would be a no-op on these discs — do not adopt it
  expecting to fix them.
- **The boot-chain menu shortcut is inert on WL**, because it only retargets when
  `best_menu_vts != cur_vts` and both are VTS 21 here.

Deviations that WOULD change it, all rejected so far as worse than the problem: ignoring
Menu until the disc reaches a menu (breaks Atmosfear, which needs Menu during the boot
chain), or "skip the clip, keep the VM" — ending the playing PGC and letting the authored
chain run at speed instead of jumping (on a movie disc that runs the FP chain straight
into the feature instead of showing a menu). Current answer: stay faithful, document the
workaround (let the intro play).

## Execution model

Events, serviced one at a time from V_IDLE (all latched):

| event | action |
|---|---|
| `nav_ready` rise | jump FP (boot); FP absent/broken → auto title (`auto_vts`) |
| `pgc_loaded` | run the PRE block (skipped after an RSM resume — `skip_pre`) |
| `vm_pgc_end` | run the POST block (the reader has already **drained** — its stream cache AND, for a title-domain PGC, the decoder VBUF via the tail-drain wait; see `docs/dvd_nav.md` "Natural-transition tail drain") |
| `vm_cell_cmd` | run that one cell command |
| `btn_cmd_valid` | run the button's command (directly from the 64-bit register) |
| `key_menu` | title: synthesized `CallSS VTSM Root` (sets `came_via_menukey`); menu: `LinkRSM` **only if `came_via_menukey`** (the movie menu↔title toggle), else re-invoke `CallSS VTSM Root`. The **first** menu invocation of a mount retargets to `best_menu_vts` — see "Boot-chain menu shortcut" below |
| ~~`key_resume`~~ | **RETIRED 2026-09-17.** Select with no buttons armed is a strict no-op and the port is gone; `key_menu` owns the resume toggle. See "Select during a menu transition" below |
| `key_title` | B12 "Title" (the real-remote **Top Menu** key) — **✅ HW-CONFIRMED 2026-07-31 (PR fj#152)**: jump to the **VMGM Title menu** (entry 2) from anywhere. From a playing title also saves RSM + sets `came_via_menukey` (Menu/Select toggle back, like `key_menu`); from a menu it jumps **without touching RSM or the toggle** — a disc-driven menu's RSM is the boot trampoline and must not be re-blessed. `fb=FB_VMGM` (the jump fails outright: no VMGI / PGCI_UT → resume/auto-title). **On a disc with no VMGM entry 2 the key never reaches the VM** (audit 10b): see "Title key on a disc with no Title menu" below. Tests: `dvd_vm_tb` [S17], `iso_reader_cluedo_menu_tb` [B], `run_title_probe.sh` |
| `key_return` | B13 "Return" (**GoUp**, libdvdnav `dvdnav_go_up`) — **✅ HW-CONFIRMED 2026-07-31 (PR fj#152)**: in-domain jump to the loaded PGC's authored `goup_pgcn` — the menu hierarchy's "one level up" pointer; mirrors the `LinkGoUpPGC` command exec (`fb=FB_NONE`). `goup_pgcn==0` (no authored parent — most discs, 16/22 in the library census) = strict no-op. HW: Atmosfear submenus return properly; Akira's goup targets its Root DISPATCHER whose fall-through is `RSM`, so Return there resumes the title (mid-film) or replays the boot warning (post-boot) — **authored**, identical under libdvdnav. Test: `dvd_vm_tb` [S18] |
| `key_chedge` | The reader's **title-edge** chapter key (audit item 7, ✅ HW-CONFIRMED 2026-10-05 against libdvdnav). Pulsed only with Disc Menus on, in a title, when a chapter burst has nowhere left to go. **Next** (`key_chedge_dir`=1): run this PGC's POST as a **user** chain, shaped like a button's LinkTailPGC (`nat_src=0`, so the jump is immediate). A fall-through, or no POST, follows `next_pgcn` (`play_PGC_post`); a chain ending with no jump (Exit, `next_pgcn` 0) is a strict no-op. **Prev** (0): jump to `prev_pgcn` at its **last** program (`jump_pgn` 0xFF), `vm_jump_prev_pg`. `usr_edge` masks `vm_adv` for the chain, so a no-op can't answer a cell-command wait. Ignored while a menu is up. A natural `ev_pgcend`, or a new PGC's load, drops a pending press. See `docs/dvd_nav.md` "Chapter skip at the title's edges". Test: `dvd_vm_tb` [S27] |

### Boot-chain menu shortcut — ⚠ DELIBERATE DEVIATION from libdvdnav (2026-08-25)

**Symptom (user report, Atmosfear).** Press Menu while the copyright/warning screen the
disc's First Play chain puts up is on screen, and instead of the main menu you get a clip
that looks like it came from the end of the game.

**It is the disc, not us — and that is exactly why we had to deviate.** Traced on the real
ISO:

```
FP: g5=0x2000; g5=1; g3=0x44; JumpTT 68        <- VTS_68 = the FBI warning card (5 s)
Menu -> menu_call(Root) on the PLAYING VTS, per spec
VTSM(68) PGC1 pre:  ... g2 = 7 ; JumpSS VMGM 6
VMGM  PGC6  pre:    g2 < 0x2c -> JumpSS VTSM(1, Root)
VTSM(1)  PGC1 pre:  g2 != 0 -> LinkPGCN 5 -> (dispatch on g2==7) -> LinkPGCN 48
VTSM(1)  PGC48 pre: g15 = rnd 6 ; g5 = g15 ; g3 = 1 ; JumpSS VMGM 2  -> JumpTT 1
TT(1) plays program g5 = a random ~35 s Gatekeeper clip in the lava cavern
  ...then its cell command (CallSS VMGM 9) finally reaches the main menu.
```

Every VTS's VTSM Root on this disc sets `g[2] = 7` — that PGC is **not a menu**, it is a
dispatcher that records *"the player pressed Menu inside a VTS"* and routes on it. The
disc's own VMGM Title entry (0x82) does the same thing, so `key_title` lands there too.
**libdvdnav behaves identically** — verified by building its `examples/trace_menuearly.c`
against the real ISO: `[CELL #1] Title=68` → `menu_call(Root)` → `[CELL #2] Title=1` → menu
domain. There are **no UOP bits** to lean on either: the PGC `prohibited_ops` word and every
PCI `vobu_uop_ctl` on this disc are zero, so nothing tells a player to refuse the key. A
faithful VM cannot help the user here; only a deviation can.

**The deviation, and how its blast radius is bounded.** While **no menu-domain PGC has
loaded since the mount** (`menu_seen == 0` — the disc has never yet shown the user a menu),
the Menu key skips the playing title's VTSM Root and jumps straight to the Root menu of
**`best_menu_vts`** (the VTS holding the largest menu VOB — the same heuristic the error
fallback chain has always trusted). Because the current VTS's Root PGC never runs, `g[2]`
stays 0 and Atmosfear's `VTSM(1)` Root takes its `g1==0 && g2==0` path → `LinkPGCN 7` = the
real main menu. Four things keep this safe:

- **Self-limiting.** That very press loads a menu, which latches `menu_seen`, so every
  subsequent Menu press for the rest of the mount is the unmodified spec path.
- **Fallback preserves the spec path.** New `fb = FB_BOOTM`: if the shortcut's target has
  no Root menu, the chain tries **this title's own VTSM Root** *before* widening to VMGM.
  A bad `best_menu_vts` guess cannot cost a menu that used to work.
- **Inert where it cannot help.** `best_menu_vts == 0` (no menu VOB) or
  `best_menu_vts == cur_vts` (the common movie disc, menus in the VTS already playing)
  → unchanged behaviour.
- **`menu_seen` latches on the LOAD EVENT** (`pgc_loaded && vm_dom` in a menu domain), not
  on the bare `menu_active` level — a level still stale from the previous disc for a cycle
  after a mount would otherwise disable the shortcut for a whole session, silently.

**Library sweep (141 discs, `tools/dvd_vm_ref.py`, old vs new landing).** 135 unchanged;
**6 changed, all in the same direction** — the old spec path landed the Menu key in the
**title** domain (the disc bounced it into content), the new one lands in a **menu**:

| disc | old landing | new landing |
|---|---|---|
| `ATMOSFEAR_NTSC` | TT vts=1 pgcn=1 (Gatekeeper clip) | VTSM vts=1 pgcn=7 (main menu) |
| `A_Good_Man` | TT vts=9 pgcn=1 | VTSM vts=1 pgcn=7 |
| `GMEN_FROM_HELL` | TT vts=2 pgcn=1 | VTSM vts=1 pgcn=8 |
| `RETURN_OF_THE_LIVING_DEAD` (both rips) | TT vts=8/9 pgcn=1 | VTSM vts=1 pgcn=7 |
| `STARWARP` | TT vts=3 pgcn=1 | VTSM vts=1 pgcn=9 |

Tests: `dvd_vm_tb` [S2] (first press retargets, `fb == FB_BOOTM`) and **[S21]** (target /
`FB_BOOTM`→own-VTS fallback → VMGM / self-limiting after a menu load). Mirrored in
`tools/dvd_vm_ref.py` (`menu_seen`, `_menu_call_root`) so the golden model stays in
lockstep. **✅ HW-CONFIRMED 2026-08-25** (user report: Menu over Atmosfear's
copyright screen now reaches the main menu).

### Failed-menu-link re-enter (`link_fail`) — 2026-08-27, `fix/menu-link-audio-map`

**The bug (field report, Blade Runner):** a language-menu "next page" arrow started the
MOVIE. Mechanism: every menu-class link waits with `fb = FB_NONE`, and on `pgc_error`
the fallback chain's final `else` ran the **auto-title** (largest VTS) — deliberate and
right for BOOT failures, catastrophic for a user's menu press whose `LinkPGCN` simply
didn't resolve (e.g. a page-2 PGCN valid in one PGCI_UT language unit but out of range
in the one Player Language picked — overlay row 26 reason 2 is exactly this signature).

**The fix — a new arm ABOVE the auto-title `else`:** when `fb == FB_NONE`, the failed
jump's DESTINATION was menu-domain (`vm_dom` ∈ {VMGM, VTSM}), and a menu has loaded
before (`last_menu_v`), the VM **re-enters the last successfully loaded menu PGC**
(`last_menu_{dom,vts,pgcn}`, latched on every menu-domain `pgc_loaded`) with
LinkTopPGC semantics — same page comes back, `nav_pci` re-arms its buttons — and pulses
**`link_fail`/`link_fail_pgcn`** (→ the transport-HUD `LINK FAIL nn` popup, menu-exempt).
Why re-enter instead of "stay put": by `pgc_error` time the jump service has already
torn the stream down (`wr_ptr`, `cell_mode`) and the buttons are gone — staying put is
a dead menu. Why `last_menu_*` and not the reader's live `cur_vts`: the jump service
moves `play_vtsn` to the FAILED target before the range check runs. `fb` advances to
`FB_VTSM`, so a second failure walks the existing recovery chain — bounded, no loop.
Untouched: boot/FP failures (`last_menu_v`=0 pre-first-menu; FP/TT destinations skip
the arm) and title-destination failures (a menu button's `JumpTT` that fails still
auto-titles, no popup).

Also in this change: **`nav_pci`'s foac forced-ACTIVATE arm deleted** (libdvdnav
doesn't implement foac at all — only fosl; 18 NAV packs library-wide author it, and it
was the one nav path that could start playback with no keypress). The forced-SELECT
hop stays, now one-shot with an unconditional `h_foac` clear.

Tests: `dvd_vm_tb` **[S22]** (a: re-enter + `link_fail` pulse, not auto-title; b:
second failure walks the FB_VTSM chain; c: title-destination failure keeps the
auto-title, no pulse), `transport_hud_tb` T21 (popup text/menu-visibility/clamp),
`nav_pci_tb` compile-clean. Golden model: `_jump()` in `tools/dvd_vm_ref.py` mirrors
the arm (`last_menu` + "LINK FAIL" trace lines).

**Menu key `came_via_menukey` gate (Trivial Pursuit Star Wars).** The Menu key used to
`LinkRSM` unconditionally from any menu. On a **single-VTS game disc whose VTS1/title1 IS the
First-Play copyright+intro** (TP Star Wars: FP `JumpTT 1` → intro → menu, and boot's
`CallSS_VMGM_PGC` leaves RSM = that intro), pressing Menu inside one of the game's *authored*
menus (which you did **not** reach via the Menu key) resumed RSM = the intro → "hitting Menu in
a question replays the copyright." Fix: `came_via_menukey` is set only when the Menu key is
pressed **from a playing title** (title → `CallSS VTSM Root`) and cleared whenever a title
plays again (the `ev_loaded` handlers in both `V_IDLE` and `V_WAIT`, gated on `vm_dom==DOM_TT`).
A Menu press in a menu resumes (toggles back to the title) only while `came_via_menukey` holds;
otherwise it re-invokes the Root menu. Movies keep the menu↔title toggle; the game menus go to
a real menu instead of the copyright. Test: `dvd_vm_tb` [S13]; mirrored in
`tools/dvd_vm_ref.py` `menu_key`/`_menu_call_root`.

**Select-resume `came_via_menukey` gate (Cluedo "Please Wait, Processing" park, 2026-07-31)
— ✅ HW-CONFIRMED same day (Select during the intro is a no-op; plays through to the menu).**
The same class of bug through the *other* resume entry point: `key_resume` (emu's "Select with
no buttons armed" convenience) used to `LinkRSM` whenever `rsm_vts != 0`. Cluedo (AUS PAL)
boots FP → `JumpTT 1` → VTS1 PGC1, whose PRE is a GPRM5 game-state dispatch ending in
`CallSS VMGM pgc2` — that disc-driven CallSS **saves RSM = VTS1 PGC1 cell 1** and starts the
copyright → logos → intro chain (VMGM PGC2–5, which arm **zero** HLI buttons). Pressing Select
during the intro therefore fired `key_resume` and RSM'd into VTS1 PGC1: `skip_pre` (correct
RSM semantics) skips the dispatch PRE, so its lone 3 s cell plays — literally the disc's
"Please Wait, Processing" card — and the PGC has **no POST commands and no next_pgcn**, so the
VM parked forever (only the Menu key escaped, restarting the disc). A real player treats Enter
with no armed buttons as a **no-op**; RSM is only a valid *user* destination when the *user*
created it (Menu from a playing title). Fix: `ev_resume` takes the same `came_via_menukey`
gate as `ev_menu` — Select in a disc-driven menu chain now does nothing, while the
Menu-then-Select resume toggle for user-entered menus is unchanged. (Side effect: the
*accidental* "Select skips the intro" behaviour on some movie discs — really an RSM into the
boot trampoline's saved position — is gone; that skip was never authored and parked any disc
whose trampoline title is a non-resumable stub, e.g. TP Star Wars class discs too.)
Test: `dvd_vm_tb` [S16] (gated no-op + user-toggle-still-resumes).

### Select during a menu transition — the gate above was not narrow enough (2026-09-17)

**⛔ SUPERSEDED: `key_resume`/`ev_resume` are DELETED.** Read the section above as history.

`came_via_menukey` closes the DISC-driven route (a `CallSS` filling RSM) and nothing else.
It is a **session-sticky** flag — set by any Menu/Title/ChapterMenu press from a title,
cleared only by a `DOM_TT` load — so once the user has pressed Menu even once, every later
Select-with-nothing-armed was live again, nine menus deep. And *"with nothing armed"* is
not a rare state: it is **the whole of every menu transition**, because a cell seek or VM
jump resets `nav_pci` through `pipe_rst_n` and a transition cell's NAV packs carry
`hli_ss = 0`.

Worse, `ev_resume` was the only user event `ev_loaded` did **not** clear (compare `ev_btn`
at both `V_WAIT`/`V_IDLE` exits), so an impatient press survived the transition and fired
into the menu that had just arrived. Reported as *"hit Select during a transition and it
kicks me back to the boot chain"* — and it did, because the Menu press used to skip the
boot logos is what put the FP title in `rsm_*`.

**Deleting it is lossless, and that is checkable rather than a judgement call:**
`ev_resume`'s condition and all 14 body assignments were character-for-character identical
to `ev_menu` case (a). The only divergence was the *failing* branch — `ev_menu` re-invokes
Root, `ev_resume` did nothing — so removal takes a destination away and adds none.

Full analysis, the UOP measurement that rules out an authored fix, the maintainer's control
arm, and the `menu_seen` gate that was tried and reverted: **`docs/dvd_nav.md`** "Select
during a menu transition". Gate: `bench/dvd/run_select_noop.sh --red`.

**Cluedo Menu-key follow-up (2026-07-31): the copyright replay on Menu is AUTHORED — do not
"fix" it.** After the S16 fix, HW showed Menu during the intro (or at the game menu)
restarting from the copyright. Real-data sim (`bench/dvd/iso_reader_cluedo_menu_tb.sv`,
fixture `tools/cluedo_fixture.py`) proved this **matches the disc's own commands**: Cluedo's
VTSM **Root entry (0x83) exists** and its PRE is `{g5 = 0; JumpVTS_TT 1}` — the authored root
menu *clears the game state and restarts the presentation* (title 1 PRE → `CallSS VMGM pgc2`
→ copyright → logos → intro → menu). libdvdnav's `menu_call(Root)` runs the identical chain.
(⚠️ An earlier analysis claimed the VTSM had no Root entry and blamed our SRP[0] scan
fallback — WRONG, the 0x82 entry it cited is the **VMGM's** Title entry; a reader
scan-exhaust→`pgc_error` change was written and then REVERTED, no motivating case.) The
user-facing remedy is the **Title key** (above): VMGM Title (PGC1) → `LinkPGCN 12` → the
PGC12 GPRM dispatcher → `LinkPGCN 6` = the game menu **directly**, no copyright.

> **Symptom 1 (question completes → copyright, then menu) is NOT fixed here** — it is a
> reader-side (`dvd_iso_reader.sv` FSM / sector-load) failure at one of the return-chain links
> (reveal `CallSS_VTSM` → VTSM Root → result menu → `LinkPGCN` → 0-cell VTSM stub → `JumpSS_VMGM`
> → wheel). The **VM logic is correct** — `tools/dvd_vm_ref.py` walks that whole chain to the
> wheel with no error — so when a link fails the VM's `ev_error` fallback lands on
> `auto_vts`/title-1 = the intro (single-VTS ⇒ copyright→menu). A blind `ev_error` "menu-domain
> error → menu chain" promotion was tried and **reverted**: it hijacked the reader's normal,
> relied-upon auto-title recovery (regressed `iso_reader_vm_tb` T2/T4). Pinning the exact failing
> link needs the on-HW reader diagnostic (freeze-diagnostic overlay: `rd_state` + `{cur_vts,cur_pgcn}`).
| `pgc_error` | fallback chain (below) |

Fetch: the command table is 512 commands (4096 bytes, reader-written). The button slot
bypasses the table.
- **The old FSM:** 8 sync-BRAM reads, 1-cycle simple ops, a serial 16-cycle mul
  (MSB-first shift-add) and a restoring div/mod/rnd.
- **The microcode** (`docs/nav_engine.md`): 4 word reads from two byte banks, the same
  arithmetic as loops (multiply saturating per step, restoring divide), ~270 cycles for
  the slowest command.

Program-map links scan and read the pm BRAM.

**Reader-wait contract**: every `vm_cell_cmd` / `vm_pgc_end` is answered with exactly
one of `vm_adv` (continue authored behaviour), `vm_replay` (replay the current cell,
**no flush** — the menu loop), `seek_pulse`, or `jump_pulse`. The reader also has a
~0.62 s watchdog that treats a missing verdict as `vm_adv`.

> **`V_PGSCAN` timing (2026-07-14 fix):** the program-map scan resolves `cur_pg` by reading
> `pmem_q`, a **registered** BRAM read, so `pg_hit` needs a settle cycle — three phases per
> entry (`pg_ph`: set-addr / settle / evaluate). An earlier two-phase loop compared the
> PREVIOUS entry (`pm[pg_i-1]`) and over-counted `pg_final` by 1 whenever a program follows
> the current cell's program, so `LinkTopPG` on the last cell of a program SEEKED to the next
> cell instead of replaying — the MiB root-menu montage (`cell 2 LinkTopPG`) advanced to the
> cell-3 still and went black. `LinkCN`-based loops (Matrix/T2) never hit the scan and were
> unaffected. See `docs/dvd_menu_refinements.md` §5e; regression tests
> `bench/dvd/iso_reader_montage_tb.sv` + `dvd_vm_tb` S4b.

**Link dispatch** (vm.c `process_command` parity):

- LinkTopC → `vm_replay`; LinkNextC/PrevC → cell seek (past the last cell → POST);
  LinkCN n → replay if n-1 == cur_cell else seek.
- LinkTopPG/NextPG/PrevPG → program-map scan for cur_pg, then pm[pg−1]−1 seek
  (NextPG past the last program → POST); no program map → cell approximations.
- LinkPGN → pm lookup. LinkPTTN → pm lookup when the part is a program of this PGC;
  otherwise the exact `VTS_PTT_SRPT` resolve (a cross-PGC part: `jump_ttn` = SPRM5,
  `jump_ptt` = the part, PRE skipped — the Tomb Raider "return to a previous choice" fix).
- LinkTopPGC → re-enter the current PGC (pre re-runs); LinkNext/Prev/GoUpPGC → jump
  to the authored next/prev/goup PGCN (0 → hold).
- LinkTailPGC → chain into the POST block **now** (MiB Play buttons).
- LinkRSM → restore SPRM4-8 + jump {TT, rsm} with `skip_pre`.
- JumpTT n → reader resolves via TT_SRPT (`jump_ttn`, `jump_vts=0`); SPRM4=n,
  SPRM5=resolved vts_ttn (`res_ttn` latched at load), SPRM7=1 (then the reader's part as
  the title plays).
- JumpVTS_TT / JumpVTS_PTT → title-entry scan in the current VTS (+ start program).
- JumpSS FP / VMGM menu / VTSM (vts,title,menu) / VMGM pgc → the four reader domains.
- CallSS_* → save RSM {cur_vts, cur_pgcn, cell (command's rsm_cell field − 1, else
  cur_cell), SPRM4-8} first, then like JumpSS.
- Exit / LinkNoLink → `vm_adv`, which the reader treats as a fall-through: a POST Exit follows `next_pgcn` (else holds: menu → still, title → done), a cell Exit plays the next cell, a PRE Exit lets the PGC play. libdvdnav stops on Exit; the measured exposure is small (`docs/conformance.md` "Pre-VM rules still active" A1).
- Any link's button field ≠ 0 → SPRM8 = btn<<10 + nav_pci `sel_force`.

**Guards**: 4096-instruction fuse per activation; 63-jump chain guard (authored
jump loops stop chaining, playback continues); V_WAIT timeout ~0.62 s (a jump the
reader never latched).

**Fallback chain** (ported from the Phase-2/3 emu glue): a failed menu jump walks
own VTSM → `best_menu_vts` VTSM Root → VMGM Title → RSM resume / auto title; a
failed FP or title jump goes to the auto title once (`FB_GAVEUP` stops error loops).

### POST-only PGC dispatch — a 0-cell PGC runs its POST (2026-08-30, `feature/postonly-pgc-and-fosl`)

**The bug (user-submitted discs: The Residents Commercial DVD, Dinosaur Disc 1):**
three symptoms with one cause — *"doesn't currently allow you to enter the maze"*,
*"will choose the Play All option regardless of what option you choose"*, and
*"Link Fails on two titles"*.

**Mechanism.** These discs do not encode the destination in the button. Every button
on the Residents main menu (VTSM vts1 PGCN 9, 4 buttons) carries the **identical**
command `20 04 00 00 00 00 00 51` = `LinkPGCN 81`. PGC 81 has **0 cells, 0 pre-commands
and a 20-command POST**:

```
POST[0]  g[3] = 0
POST[1]  g[0] = HL_BTNN          <- the ONLY carrier of the user's choice
POST[2]  g[0] /= 0x400
POST[3]  if (g[0] != 1) Goto 8
POST[4]     LinkPGCN 82          (button 1)
POST[7]  if (g[0] != 2) Goto 12
POST[8]     LinkPGCN 83          (button 2)   ... 3 -> 84, 4 -> 85
```

So the *dispatcher is the PGC*, and SPRM8 is the only thing that distinguishes one
button press from another. We treated every 0-cell PGC as a dead end, which killed
PGC 81 outright: `pgc_error` → `LINK FAIL` → the fallback chain → the same
destination for all four buttons. Dinosaur authors **26** PGCs of the identical shape
(same authoring house: `g[3]=0; g[0]=HL_BTNN; g[0]/=0x400; if (g[0]!=k) Goto ...`).

**Why we were wrong.** libdvdnav's `play_PGC()` does the opposite — a PGC with
`nr_of_programs == 0` falls straight through to `play_PGC_post()`. A 0-cell PGC is a
perfectly ordinary command carrier; only a 0-cell PGC with **no POST at all** is a
genuine dead end.

**The fix.** Three sites in `dvd_vm.sv` shared the "0 cells ⇒ dead end" shape — the
`ev_loaded` `nr_pre == 0` branch, the `V_NEXT` `BLK_PRE` fall-through, and the second
`pgc_loaded` path. Each now enters `BLK_POST` when `nr_post != 0`, and keeps the
existing `fb = FB_VTSM` dead-end recovery when `nr_post == 0` (the TP_SW
selector-with-no-matching-case path — see "Menu over a boot chain" — is untouched).

`dvd_iso_reader.sv` needed the matching half: `S_PGC_CELLCHK` only reported a 0-cell
PGC as a runnable command stub when `cmd_nr_pre != 0`, and its LinkPGCN-follow
heuristic scans **PRE commands only** (`walk_idx[12:3] < nr_pre16`), so a POST-only
stub fell through to `pgc_error`. The gate is now
`cmd_nr_pre != 0 || cmd_nr_post != 0`.

⚠ **`tools/dvd_vm_ref.py` encoded the SAME wrong assumption** (`_run_pre`: *"0-cell PGC
whose pre fell through: dead end (RTL: pgc_error)"*), so the golden model could never
have caught this — it agreed with the RTL because it was written from it. Fixed in
lockstep. Worth remembering: a golden model derived from the implementation only
catches drift, not a shared misreading of the spec. libdvdnav (`tools/bin/trace_boot`)
is the independent oracle here, and it is what settled it.

**Measured scope (505-disc sweep, 491 parseable).** ⚠ An earlier "15/122 discs (12%)"
figure — quoted in commit dbe5d57 — was measured with a NON-RECURSIVE glob that missed
every subdirectory, including the 20-disc `interactive/` folder (DVD games, the exact
population that uses dispatcher PGCs). Corrected numbers:

- **70 discs (14.3%)** contain a 0-cell/**0-pre**/has-POST PGC — the strict dispatcher
  shape — Residents ×1 (the one every main-menu button routes through) and Dinosaur ×26
  among the submitted discs; usage is heavily skewed, the heaviest single disc carrying
  **171** and the top six 171/33/26/25/21/17.
- **178 discs (36.3%)** contain a 0-cell PGC with **any** POST block — the full
  population this change can affect, since the `V_NEXT` `BLK_PRE` fall-through site
  covers 0-cell PGCs that DO have pre-commands. A third of the library touches this
  path, which is why the sweep below matters more than the prevalence number.

**Regression evidence.** A full boot sweep of all **505** discs through the golden
model, pre-fix vs post-fix: **499 landings unchanged, 6 changed — and all six went from
a HARD BOOT FAILURE to a healthy menu**:

| # | pre-fix | post-fix | verified by |
|---|---|---|---|
| 1 | `pgc_error` → LINK FAIL → `post error` | VTSM vts1 PGCN 1 (97-cell menu, indefinite still) | libdvdnav |
| 2 | LINK FAIL → `post error` | VTSM vts1 PGCN 6 cell 1 | libdvdnav |
| 3 | LINK FAIL → `post error` | VTSM vts1 PGCN 20 cell 1 — **matches `trace_boot` exactly** | libdvdnav |
| 4 | VTSM vts1 PGCN 8 (dead) | VTSM vts1 PGCN 6 | ✅ HW 2026-08-31 |
| 5 | VTSM vts1 PGCN 11 (dead) | VTSM vts1 PGCN 6 cell 1 | ✅ HW 2026-08-31 |
| 6 | VMGM PGCN 2 (dead) | VMGM PGCN 6 | ✅ HW 2026-08-31 |

**Zero regressions across 505 discs.** Four of the six were silently broken at boot and
had never been reported. (Library discs are left unnamed here by maintainer preference;
the per-disc rows are reproducible from the sweep in `tools/`.)

**Independent confirmation from a disc outside the swept set.** A TV box set that showed
*"link failure on every menu option"* matches exactly: each of its three discs carries
**6** of these dispatchers, byte-identical in template, and the boot landing is UNCHANGED
by the fix (`VTSM/1/8/0`) — which is why the menu drew fine and then every option failed.
Pre-fix every dispatcher answers `pgc_error` for every button; post-fix PGCN 33 btn1/btn2
→ PGCN 29/30, PGCN 35 btn1 → PGCN 1, PGCN 37 btn1 → PGCN 12.

**Test:** `dvd_vm_tb` **[S23]** drives the REAL Residents PGCN 81 POST bytes and
requires buttons 1–4 to dispatch to PGCN 82/83/84/85, plus a negative case that a
no-POST 0-cell stub still takes the dead-end chain. **Proven RED against the pre-fix
RTL** (4 failures, one per button). `iso_reader_zerocell_tb` (the Hobbit 0-cell-stub
boot chain) stays green, which is the guard on the reader-gate half.

✅ **HW-CONFIRMED 2026-08-31** (user report, build `DVD_navfix_20260831_0029`): the
Residents maze is enterable; Dinosaur's bonus-feature navigation, other menus and a
minigame all work; three of the six recovered discs confirmed booting. Expected to fix
the box set's menu failures (sim-verified above, not yet run on hardware).

## Title key on a disc with no Title menu — audit 10b (2026-10-09) — ✅ HW A/B vs `main`, ✅ MERGED (PR #173)

**The defect.** On 88 of 1,521 library discs (5.8 %) the VMGM PGCI_UT exists but has no
entry-2 (Title) PGC; the Sony/Columbia authoring of SPIDER-MAN_2, PANIC_ROOM_SUPERBIT and
TOKYO_GODFATHERS writes every VMGM entry id as 0x00. The Title key jumps `VMGM entry 2`;
the reader's entry scan missed and fell back to SRP[0], VMGM PGC 1. That is the boot chain
on 84 of the 88, so Title replayed the opening logos (14 s typical, up to 28 s) before the
main menu; on 20 of them PGC 1 has no cells and Title acted like Menu.

**What a player does.** The key is a no-op. libdvdnav's `vm_jump_menu` returns 0 and
restores the domain when `get_PGCIT && set_MENU` fails, and also when the VMGM has no
PGCI_UT at all; the book (3rd ed. p. 9-26, quoting the spec) says the transition "is not
actually executed".

**Why it is decided at mount, not at the press.** Any jump cuts the stream the cycle it
executes (`jump_ack` → load_flush + vbuf_flush), before the reader's IFO walk can see the
miss. A "miss → `pgc_error` → resume RSM" would flush and restart at the saved *cell*
start, a visible jump back. So:

- **The reader probes once per mount** (`S_FINALIZE`; since the firmware model's phase 3, `sl_mounted` in
  `dvd/fw/rd_sel.h`; Disc Menus on, VMGI present). It runs
  the `DOM_VMGM` jump's own walk at entry 2 with `probe` set: the region-mask capture, the
  .BUP header gate, VMGI@200, the PGCI_UT, the SPRM0 language-unit pick, the PGCIT and the
  entry scan, so the probe and a real jump can never disagree about which unit they read.
  The probe arms: `S_JMP_VMGI` skips `S_MENU_VATR` (it writes the live menu-aspect
  outputs); `S_SRP_EVAL` takes the verdict first (match → `vmgm_title_ok`, exhaustion →
  done, never the SRP[0] fallback); the error exits do not raise `pgc_error`; `dom` stays
  `DOM_TT` so `menu_active` never rises, with `|| probe` on the one empty-PGCIT test that
  would otherwise take the linear-title fallback. Every exit lands in `S_DONE`, the one
  finish point, which sets `vmgm_probed` and raises `nav_ready`, so the VM boots exactly as
  before, a few sector reads later.
- **`emu.sv` drops the key** unless `vmgm_title_ok`. The VM never sees the press, so
  `TITLE_RSM` saves no resume point and arms no Menu toggle: a true no-op. No microcode
  change; `run_vm_ab.sh` still compares against the old FSM unchanged.
- **Telemetry word 14** bit 13 = `vmgm_probed`, bit 14 = `vmgm_title_ok` (`flags.title_probed`
  / `flags.title_menu` in the Main's JSON, `mister.py telem` → `title`, a `DVD_CTL` log line
  per mount). Two bits so "the probe never ran" reads differently from "no Title menu".

**Decisions and boundaries.**
- An entry-2 SRP with a malformed `pgc_start` counts as a Title menu (libdvdnav's `get_ID`
  needs only the entry); the real jump then fails into `FB_VMGM` as it always has.
- A disc with **no VMGI, or no VMGM PGCI_UT**, also gets `title_ok` 0, so Title is a strict
  no-op there too. Before, the jump failed and `FB_VMGM` resumed the title from its cell
  start (or booted the auto title). That matches `vm_jump_menu`'s `vmgi == NULL` /
  `pgci_ut == NULL` return; it is not a lost fallback.
- **VM-command jumps keep the SRP[0] fallback** (a disc's own `JumpSS`/`CallSS VMGM` entry 2
  is unchanged; bench arm G). Only the user key is gated.
- **The Chapter Menu key keeps its fallback** to the main menu (HW-measured, in the manual;
  1,387 discs author no chapter menu, so the strict no-op would make the key dead on most
  discs). The Menu key's miss case is 0 discs in the library.
- Title from the **First Play domain** (during the boot logos) still jumps; libdvdnav ignores
  it there (`vm_jump_menu`'s FP case is a FIXME). Not changed: it is how users skip logos.
- Side effect: the probe leaves the reader's PGCIT cursor (`pit_sec`/`pit_off`/`nr_srp_l`)
  on the VMGM PGCIT instead of the previous disc's leftovers (they are not reset at mount).
  Only an FP-domain LinkPGCN reads it, which the spec does not allow; it now resolves
  through the VMGM PGCIT, as libdvdnav's `get_PGCIT` does for First Play.
- Cost: the VMGI sector 0, the PGCI_UT and the PGCIT (often one sector) read before First
  Play, tens of ms on SD, ≲ 100 ms on a physical drive.

**Gates.** `bench/dvd/run_title_probe.sh --red` (`iso_reader_titleprobe_tb` arms A–H plus the
reader benches that mount with a VMGI; 16 mutations, each failing exactly its arms);
`tools/check_title_key_wiring.py --red` (the key gate, the port, word 14, the Main's reads).

## Reader coupling (`dvd_iso_reader.sv`, `vm_mode` input = O[1])

- **Mount**: after the VIDEO_TS walk the reader **idles in S_DONE** (no auto-play);
  the VM boots FP. With menus Off everything behaves exactly as Phase 3. With a VMGI,
  the reader first runs the **Title-entry probe** (audit 10b, below) and raises
  `nav_ready` only when it ends.
- **S_VM_WAIT**: cell end with `cell_cmd_nr != 0` → pulse + wait (the Phase-3
  armed-button cell-loop heuristic is bypassed — the VM executes the real command);
  PGC end → **drain the cache first, and (title domain) wait for the decoder VBUF
  to empty** (`vbuf_empty`, ~5 s `DRAIN_WD` watchdog — the natural-transition tail
  drain, `docs/dvd_nav.md`), then pulse + wait (POST runs against the genuinely
  played-out picture — the menu-still lesson in the other direction). `vm_replay`
  re-enters S_CELL_LOAD with no flush (gapless, the HW-proven Phase-3 loop path).
- **0-cell PGCs with commands** report `pgc_loaded` as command stubs (the VM runs
  the pre); the Phase-2 LinkPGCN-follow heuristic remains for vm_mode-off only.
- **JumpTT service** (`jump_ttn` + `jump_vts==0`): re-reads VMGI@196 → TT_SRPT entry
  (12 B each from @8; `title_set_nr`@+6, `vts_ttn`@+7) → group scan → **title-entry
  scan** (PGCIT SRP `entry_id` bit7 + low7 == ttn; miss → SRP[0]).
- **P_PMAP walk phase**: the PGC walker also streams the program map (@230,
  `nr_of_programs`@2 clamped to 99) to the VM's pm BRAM, latching `jump_pgn`'s
  start cell in passing (JumpVTS_PTT). `wphase` widened 2→3 bits.
- New read-backs: `nav_ready_o`, `auto_vts`, `cell_count_o`, `res_ttn`, `cmd_nr_pgm`.

## emu.sv

The ~220-line proto-nav/micro-bridge always block is deleted. emu keeps gamepad
decode only: pause + title cell seeks (D-pad, unchanged), Phase-3 button-nav pulses,
and Menu/Select key pulses into the VM. The VM owns the reader's jump port; its cell
seeks mux onto the seek port. `jump_ack` clears pause. Stream mux:
`aud_sel = (menus_on && vm_owns_aud && SPRM1 < 8) ? SPRM1 : aud_cur` (SPRM1 = 15
"none" keeps the gamepad in control until the disc selects; Phase 10 replaced the
old O[8:6] OSD selector with the Audio button). **Since 2026-08-27
(`fix/menu-link-audio-map`) that pick is a LOGICAL stream number** — it is
count-clamped then resolved to the physical substream through the PGC's
`audio_control` table by `dvd/aud_stream_map.sv` (libdvdnav `vm_get_audio_stream`;
menus force logical 0; see `docs/track_selection.md`). `sp_track/sp display` from
SPRM2 (bit6), with `O[15]` still forcing subtitles on.

## Punted (documented, not planned soon)

Karaoke/audio-mix modes, parental enforcement (SetTmpPML stores the level), NVTMR expiry
(un-referenced — see "DVD-game entropy"), UOP enforcement (⛔ by decision, 2026-10-01,
`docs/conformance.md` §1.5), TTN reverse-lookup on JumpSS_VTSM (SPRM4 kept).
The open items from the 2026-10-01 3rd-edition audit are random PGC playback, the
second-Title-press resume (10a) and `auto_action`. They are ranked in `docs/roadmap.md`
"2026-10-01 spec-audit".
*(Since shipped and removed from this list: angle blocks with SPRM3 from the VM, PTT
exactness via `VTS_PTT_SRPT` (PR fj#127), and language-unit selection by SPRM0 (PR fj#176).)*

## Verification

```
python3 tools/dvd_vm_ref.py selftest            # 27/27 golden eval vectors
python3 tools/dvd_vm_ref.py boot  <disc.iso>    # trace the FP boot chain
python3 tools/dvd_vm_ref.py menu  <disc.iso> N  # trace a Menu-key press
# library sweep (old vs new Menu-key landing): force vm.menu_seen = True for the
# pre-shortcut path and compare -- how the 141-disc table above was produced.
iverilog -g2012 -o /tmp/v dvd/dvd_vm.sv bench/dvd/dvd_vm_tb.sv && vvp /tmp/v
# the microcoded VM (docs/nav_engine.md)
python3 tools/nav_isa.py --asm --check          # ROM + generated files current
bench/dvd/run_vm_ab.sh --red                    # old FSM = Python VM = new RTL; arms bite
tools/nav_offline.py <disc.iso> --auto 3        # the microcode vs libdvdnav, no rig
iverilog -g2012 -o /tmp/r dvd/dvd_iso_reader.sv dvd/dvd_vm.sv \
    bench/dvd/iso_reader_vm_tb.sv && vvp /tmp/r
```

Real-disc golden traces (2026-07-07): **BBB** FP = `JumpTT 4` (5 s clip; post
`CallSS_VMGM_PGC 2` dispatcher chains onward — the old memory "FP=JumpVTS_TT 4" was
the pre-rewrite decoder's op-code bug). **MiB** Menu key executes the full trampoline
to VTS_02 PGCN 5 (the real 6-cell menu), with the VMGM dispatcher PGC branching
differently on the two visits because g14 changes — GPRM state observably working.
**Matrix** root menu pre ends `LinkCN 1`.

## HW gate (Phase-4 acceptance)

- BBB: boot plays the authored FP chain (warning clip(s) → menu); picking the
  feature from the disc's menu plays the CORRECT title (the documented largest-VTS
  failure case).
- MiB: boot → logo chain; Menu mid-title → root menu (via the real trampoline, watch
  for `best_menu_vts` fallback NOT firing); Play button launches the feature through
  SetGPRM+LinkTailPGC+post dispatch; Menu again resumes at the saved cell.
- Matrix: menus/pagination/chapter buttons as in Phase 3, now via real execution.
- Titles: POST commands at feature end return to a menu instead of parking.
- Audio/subtitle menus switch streams (SetSTN → track mux).
- Menus Off (O[1] = Off): behaviour identical to Phase 3 (regression).
