# DVD Audio / Subtitle Track Selection (Phase 10)

Status: **✅ HW-CONFIRMED (2026-07-10, PR fj#100)** — track switching + the audio-switch
A/V re-sync (round 3) both confirmed working on real hardware (MiB).

DVD track *routing* already worked before this phase — `ps_demux` filters to one
audio substream (`aud_track`) and one subpicture substream (`sp_track`), subtitles
decode and render with the disc's authored IFO palette (`spu_decode` +
`subpic_blend` + `pgc_palette`, HW-confirmed PR fj#71/#73). What was missing was
*enumeration*: the core had no idea how many audio/subpicture tracks a title
actually has, so the OSD offered a blind 0–7 and a pick past the real count fed
`ps_demux` a substream id that doesn't exist → the demux dropped everything →
silence / no subtitle.

Phase 10 parses each title's IFO stream attributes (count, codec, channels,
language), **bounds the selectors to the real track count**, and moves selection
onto **gamepad cycle buttons** (the authentic DVD-remote surface).

## Why gamepad buttons, not the OSD

The original plan (roadmap Phases 10/11) assumed the track list would live in the
MiSTer OSD "at near-zero fabric cost." That premise is **wrong**: MiSTer `CONF_STR`
value labels (`"O68,Audio Track,0,1,2,3…"`) are **compile-time static strings**.
`sys/hps_io.sv` offers `status_menumask` (hide whole items at runtime) and a
numeric `info` popup, but **no mechanism to inject per-disc language strings**
("English 5.1", "Français") into an item's value labels. So a dynamic,
disc-specific track list simply cannot be an OSD menu item.

The DVD-remote answer is a **cycle button**: press "Audio" to rotate through the
available audio tracks, "Subtitle" to rotate through subtitle tracks (and off).
This needs no dynamic OSD strings, matches how a real set-top player works, and the
on-screen "which track / what language" indicator becomes a Phase-11 in-video
overlay (reusing the subpicture blend), fed by the per-track metadata this phase
exposes.

Even without that indicator, Phase 10 is HW-testable: an audio switch is *audible*
(MiB: English 2.0 / English 5.1 / French / English commentary) and a subtitle
switch is *visible* (en/fr/es/en / off).

## IFO layout (verified against real MiB VTS_21)

All fields BIG-ENDIAN, within the VTS IFO's first sector (VTSI_MAT). Offsets from
libdvdread `ifo_types.h` `vtsi_mat_t`, confirmed byte-exact by
`tools/nav_extract.py --vts-attr`:

| Field | Offset | Size |
|---|---|---|
| `nr_of_vts_audio_streams` | **515** (0x203) | u8 |
| `vts_audio_attr[8]` (`audio_attr_t`) | **516** (0x204) | 8 B each |
| `nr_of_vts_subp_streams` | **597** (0x255) | u8 |
| `vts_subp_attr[32]` (`subp_attr_t`) | **598** (0x256) | 6 B each |

`audio_attr_t` (first bytes only):
- byte0 = `[audio_format:3][multichannel_ext:1][lang_type:2][application_mode:2]`
  (MSB→LSB). `audio_format`: 0 = AC-3, 2 = MPEG-1, 3 = MPEG-2 ext, 4 = LPCM, 6 = DTS.
- byte1 = `[quantization:2][sample_freq:2][unknown:1][channels:3]`. **Channel count
  = `channels + 1`.**
- bytes 2–3 = `lang_code` (2 ASCII chars, valid when `lang_type == 1`).
- byte5 = `code_extension`.

`subp_attr_t`:
- byte0 = `[code_mode:3][zero:3][type:2]`.
- bytes 2–3 = `lang_code` (2 ASCII chars).

MiB VTS_21 dump: audio = {AC3 2ch en, AC3 6ch en, AC3 2ch fr, AC3 2ch en};
subp = {en, fr, es, en}.

Only the low **8** substreams of each range (0x80–0x87 audio, 0x20–0x27 subp) are
routable — `ps_demux`'s `aud_track`/`sp_track` selects are 3-bit — so the parse
stores at most 8 of each even though the subpicture table has room for 32.

## RTL

### `dvd/dvd_iso_reader.sv` — the S_ATTR sweep

The reader already reads the title VTSI_MAT sector at `S_PGC_BEGIN` (to fetch
`vts_pgcit`@204 / `vts_ptt_srpt`@200). Both attribute tables live in that same
resident sector, so the parse is a small sweep hooked in **before** the PGC parse
resumes:

- `S_PGC_BEGIN` loads the VTSI_MAT sector as before, but sets `fetch_ret = S_ATTR_RD`
  and stashes the real next state in `attr_resume` (`S_PGC_MAT` or `S_PTT_MAT`). The
  `@200`/`@204` rbuf shadow fetch is untouched (the sweep reads `parse_buf`
  directly), so the resume state proceeds exactly as before.
- `S_ATTR_RD` / `S_ATTR_CAP` walk `parse_buf`: audio count @515 then
  `vts_audio_attr[8]` @516 (stride 8), then subp count @597 then `vts_subp_attr` @598
  (stride 6, first 8). Two cycles/byte (address then latch the 1-cycle-late
  `pb_rdata`), ~120 cycles total, one-off at the title mount. Then `→ attr_resume`.

**Fit discipline:** the sweep reads `parse_buf` (the sync-read M10K) through the
existing `pb_raddr` mux — a single registered read port, NOT an async multi-offset
register file (which blew ALMs to 226% in the ISO-navigator bring-up). The per-track
store is 8 audio + 8 subp small registers, read by emu through one indexed mux
(`attr_a_sel`/`attr_s_sel`) — again a single select, not 30 async offsets.

Outputs: `audio_ntracks`/`subp_ntracks` (1..8, **default 8** = unconstrained until a
real IFO parses, so non-ISO / linear playback is unchanged), and a selected-track
readout (`attr_a_fmt`/`attr_a_ch`/`attr_a_lang`, `attr_s_lang`) for the Phase-11
indicator. The counts reset only on `rst_n` (title-level state — must survive seeks;
cf. the `pgc-palette-seek-reset-bug` lesson) and are re-parsed at each title mount.

### `dvd/emu.sv` — gamepad selection + clamp

- New buttons **B7 "Audio"** (`joystick_0[10]`) and **B8 "Subtitle"**
  (`joystick_0[11]`), edges `audio_edge`/`sub_edge` (same idiom as the Angle button).
  `CONF_STR` `J1` gains `,Audio,Subtitle`.
- Internal state replaces the OSD selectors: `aud_cur` cycles `0..audio_ntracks-1`;
  the Subtitle button cycles `off → 0..subp_ntracks-1 → off` (`sub_on` + `sub_idx`).
  Both bounded by the parsed counts, so a cycle can never land on a missing stream.
  Reset to {track 0, subs off} on a fresh mount.
  ⚠ Since 2026-10-01 a press only *shows* the track, and the cycle happens on a press made
  while that popup is up. See "Show-first Audio/Subtitle" below.
- `aud_track_eff`/`sp_track_eff` clamp the effective select (including a VM `SetSTN`
  pick) to `min(sel, ntracks-1)`. The VM↔user last-writer-wins arbitration is kept;
  the "user moved" signal is now the button edge instead of an OSD status change.
- The old OSD items `O68` (Audio Track), `O[15]` (Subtitle on/off), `O[26:24]`
  (Subtitle Track) are **removed** from `CONF_STR`; those status bits are freed. The
  subtitle enable is now `sub_on`.

### Audio-switch A/V re-sync (HW round 1 follow-up)

HW round 1 (MiB) confirmed track switching works, but **switching the audio track
drifted A/V a little**, and a transport seek/chapter snapped it back. Root cause: a
switch changes which substream `ps_demux` forwards, so the audio pipeline restarts
at a new fill level while the video STC keeps running — the audio playback phase
(set at the PCM-FIFO exit, per the lip-sync saga) is established for the *old* track
and no longer matches. A seek fixes it because `seek_ack` pulses **`load_flush`**
(drain the audio pipeline + re-anchor `av_sync`'s STC).

**Round 1 (reverted — made it worse):** pulsing `load_flush` on the switch also
reset `ps_demux` — but `ps_demux` carries the **video** bitstream on the same byte
stream, and a mid-PES reset **corrupts the picture** (black-then-green frame) with no
vbuf re-lock to recover. The `keep_vbuf` comparison was wrong: a menu transition also
*seeks* to a clean pack boundary, so its demux restart is clean; a mid-stream audio
switch is not.

**Round 2 (right idea, didn't fit):** re-sync the audio chain — `ac3_reframer`,
`audio_ring`, `dvd_audio_decode`, `av_sync` — via a dedicated `aud_resync` reset,
leaving `ps_stream_fifo`/`ps_demux` (video) untouched. Functionally correct, but the
new **4-module high-fanout reset net** failed to route on this fit-congestion-marginal
design (~87% ALM): Quartus "Can't fit" / "Final fitting attempt was unsuccessful"
(Error 11802 / 170143) — **twice**. (Builds 1 & 2, without the net, fit fine.)

**Round 3 (the fix):** same idea, **minimal scope** — `aud_resync` (via
`aud_rst_n = pipe_rst_n & ~aud_resync`) resets only **`audio_ring` + `dvd_audio_decode`**
(2 modules), which is all the drift fix needs:
- the **ring** reset DISCARDS the old track's queued frames, so the first frame the
  decoder sees is a NEW-track frame with the correct PTS (a decoder reset *alone*
  would re-phase to the stale old-track PTS still in the ring = no fix);
- the **decoder** reset drains the PCM FIFO so its drain-gate re-establishes the
  playback phase against the (video-continuous, still-correct) `av_sync` STC.

`av_sync` is **not** reset — its STC never drifts across the switch (video is
continuous) and `nco_trim` is retired, so it's telemetry-only. `ac3_reframer` is
**not** reset — it self-heals on the next `0x0B77` boundary (the ring discards its
transient output during the reset window anyway). Cutting the new reset net from 4 to
2 modules is what lets it route. `ps_stream_fifo`/`ps_demux` still on `pipe_rst_n`
(video untouched — no green frame). Safe against a shared-stream stall because
`audio_ring.almost_full` (which gates `ps_demux.aud_ready`) is combinational from
`fill`, which resets to 0 → low. Subtitle switches do **not** trigger it (subpicture
timing is STC-referenced independently of audio).

## Tooling & tests

- `tools/nav_extract.py --vts-attr --vts N [--attr-hex FILE]` dumps a title's
  audio/subpicture attribute tables and writes the VTSI_MAT sector as a `$readmemh`
  fixture (with the expected counts/langs in the comment header).
- `bench/dvd/iso_reader_attr_tb.sv` serves the real MiB ISO metadata (so nav selects
  VTS_21) plus the real VTS_21_0.IFO VTSI_MAT sector, runs the sweep, and checks the
  parsed counts + per-track codec/channels/language **byte-exact** against the disc.
- Regression: all `iso_reader_*`, `ps_demux*`, `nav_*` suites stay green (the new
  reader ports are unconnected in the older tbs).

## HW gate (MiB, VTS_21)

- Press **Audio** during playback → audio cycles English 2.0 → English 5.1 → French
  → English commentary → back to English 2.0 (4 tracks, no silence, no garbage).
- Press **Subtitle** → off → English → French → Spanish → English → off (visible).
- A cycle never lands on a non-existent track (bounded by the parsed count = 4).

## Logical→physical audio mapping (`audio_control`) — ✅ HW-CONFIRMED 2026-08-27 (GET_SMART VTS 2: sound where it was silent; build `DVD_menulink_20260828_0153.rbf`)

Everything above this section treated a track NUMBER as a substream INDEX —
`aud_track_eff` went straight into `ps_demux`'s `substream_id[2:0]` compare. That
assumption is wrong on the DVD spec's own terms: SPRM1/SetSTN and the user's pick
are **logical stream numbers**, and the PGC's **`audio_control[8]` table**
(PGC+0x0C, u16 each: bit 15 = available, bits [10:8] = the **physical** stream
number) maps them to the substream actually muxed — libdvdnav
`vm_get_audio_stream` (`vmget.c:111`). The subpicture side has had exactly this
mapping since PR fj#115 (`subp_control`); audio was the missing sibling.

**The failure it fixes** (field report: language-select menu → movie plays with
NO audio; local repro: `GET_SMART` VTS 2, where **every** PGC maps its logical
streams to **physical 3** and the VOB carries only substream 0x83 — the old core
hunted 0x80 = silent from the first frame). A 431-ISO library scan found **31
discs** with non-identity maps and **49** with non-contiguous availability, so
this was latent everywhere, not one disc's quirk.

Mechanism:

- **`dvd_iso_reader`**: the PGC-load walk now starts at PGC+0x0C with a new
  `P_ACTL` phase (audio_control is contiguous with subp_control @0x1C, so a title
  PGC rolls straight into `P_SUBP` with no re-seek; menu/FP PGCs re-seek to the
  @156 header as before). The old `subp_ctl_*` bus is renamed **`pgc_ctl_*`**
  (waddr widened to 5 bits: 0–15 subp words, 16–23 audio words — ONE shared bus,
  net one new wire). audio_control is walked in **every** domain (menus resolve
  logical 0 through it, per vmget.c); **so is subp_control, as of issues
  #60/#61 — see "Logical→physical SUBPICTURE mapping" below, which also moved
  the `pgc_ctl_valid` rise to the last SUBP word.** New outputs
  `pgc_ctl_valid` (complete + consistent; rises one cycle after the last word
  lands) and `pgc_dom_tt` (the loaded PGC's domain — `menu_dom` is NOT a
  substitute: it reads 0 for First Play, which must take the non-title rule).
- **`dvd/aud_stream_map.sv`** (combinational, unit-tested): resolves
  `aud_log` (the count-clamped logical pick) → `aud_track_eff`. Rules, faithful
  to libdvdnav: menus/FP force logical 0; an available entry resolves to its
  phys; a non-title miss → 0; a title miss → **first available** stream
  (`vm_get_audio_active_stream`). **One documented deviation:** where libdvdnav
  returns −1 (title PGC authoring no available stream at all), we return the
  logical unchanged — identity = the pre-mapping core, so legacy behaviour is
  bit-identical. `map_valid=0` (no PGC parsed / linear `.VOB`/`.mpg`) is identity
  for the same reason. Storage is deliberately narrow: `avail[7:0]` + eight
  3-bit phys fields = **32 FFs**, not eight u16 words (a second 32-bit mux
  already failed to route on this design once — see the `subp_ctl_mem` note in
  emu).
- **`aud_switch` jump-window guard (emu)**: with the map in the path,
  `aud_track_eff` also changes at every PGC re-parse. Those changes must NOT
  pulse `aud_resync` (a ~keep_vbuf jump already did the full `aud_flush`; a
  keep_vbuf menu→menu hop deliberately keeps audio continuous — §5d). Every PGC
  parse is bracketed by `{start_streaming|seek_ack|jump_ack} … pgc_loaded`, so
  the pulse is suppressed in that window (0.62 s timeout for pgc_error/linear
  seeks where `pgc_loaded` never comes). `aud_track_eff_q` keeps tracking inside
  the window so its close can't manufacture a stale edge. User/SetSTN switches
  outside a load are untouched, including on linear files.

Golden model: `tools/dvd_vm_ref.py aud_stream_map()` (PGC-load traces print the
resolved physical stream); offline predictor `tools/nav_extract.py --audio-map
PGCN --vts N`. Tests: `bench/dvd/aud_stream_map_tb.sv` (2,026 vectors bit-exact
vs the golden model, fixture from `tools/gen_aud_map_vec.py`),
`bench/dvd/iso_reader_subpctl_tb.sv` (audio words byte-exact + ordering +
valid/dom_tt semantics), full reader + demux suites green.

HW gate: **GET_SMART, Debug Title VTS = 2 — silent before, audio after** (the
decisive A/B; backups `BATTLEFIELD_EARTH` VTS 4, `NATIONAL_LAMPOONS_VACATION`
VTS 2); MiB 4-track cycling unregressed; menu→title transitions keep audio
continuous.

### Logical→physical SUBPICTURE mapping — menus (issues #60/#61, #81)

**Status: ✅ MERGED (PR #68), sim-proven RED/GREEN + mutation-checked, ⏳ HW-confirm
pending.** Extended by **issue #81** (title-domain menus — see
"The domain gate asked the wrong question" below), ⏳ HW-confirm pending.

Two field reports, both PAL FR Region-2 physical discs on v0.4.0, both worded almost
identically: *"the disc is playable, but we can't see any highlighted cursor or any
indication on what we are selecting (blind selection)"* — Once Upon a Time in China
(#60) and Jin Roh (#61). Both filed `dvd_report.py` bundles, which is what made this
diagnosable at all: neither disc exists in the local library.

**The highlight is not a layer — it is a RECOLOUR of subpicture pixels.** `emu.sv`
gates the compositor with `sp_on_q <= ... | sp_q_inside` and `subpic_blend` requires
`ov_on`, so if no SPU is decoded then `nav_pci` can arm perfectly, fetch the button
record, compute the right rectangle and the right `coli` nibbles, and **nothing is
drawn**. That is exactly what "blind selection" means, and it is why the symptom
looks like a highlight bug while the cause is a demux filter.

**Root cause, measured from the bundles.** Every menu PGC on both discs authors

```
subp_control[0] = 0x80010200   available=1, 4:3=0, wide=1, letterbox=2, pan&scan=0
```

with 16:9 PAL menus. libdvdnav's `vm_get_subp_stream` (vmget.c) applies that
display-mode mapping in **every** domain, so the menu SPU rides physical substream
**0x21**. This core routed **0x20**, unconditionally, for two independent reasons:

- `emu.sv` short-circuited `sp_track_eff` to `3'd0` for any menu context, and
- `dvd_iso_reader` never even *walked* `subp_control` outside the title domain —
  `P_ACTL` rolled into `P_SUBP` only when `dom == DOM_TT`.

Both carried the same justification in a comment: *"menu buttons force subpicture
stream 0 anyway."* That was true of the NTSC R1 discs it was written against and is
false in general. ⚠ **A comment asserting an invariant is not evidence for it** — this
one had been read and left alone through several menu-subpicture rounds.

**Why it was never seen locally, quantified.** `tools/subp_route_sweep.py` computes
the OLD routing (constant 0) and the NEW routing for **every menu PGC of every menu
unit** (VMGM plus each VTS's VTSM, each resolved against *its own* V_ATR) across the
221-disc library: **12,515 menu PGCs, 219 readable discs, and exactly ONE disc whose
routing changes.** 205 discs author an available map that already resolves to 0, 4
have no menu subpicture, 2 are unreadable.

Most non-identity discs author `0x80000100` — 4:3=0, **wide=0**, letterbox=1 — so the
hardcoded 0 was *correct* for them in the wide presentation (T2, Akira, Tomb Raider
PAL, The Office PAL, Road to Perdition, BBB…). That is why a bug affecting a whole
class of European anamorphic discs never showed up here.

⚠ **A first pass at this census got it wrong and the sweep tool is what caught it.**
The disc aspect was read from the **VMGI** attribute and applied to every unit, which
classified `ATFIRSTSIGHT` as a 4:3 menu and concluded *zero* library discs were
affected. Its VMGM is 4:3 (`0x4300`) but its **VTS_01 VTSM is 16:9** (`0x4d00`), and
that unit authors `0x80010000` (wide=1). **Each menu unit carries its own V_ATR and
must be resolved against it** — a per-disc aspect is not a thing.

★ **That mistake turned into the best test arm available.** ATFIRSTSIGHT's menu VOB
was scanned and carries **both 0x20 and 0x21** (13 PESs each) — the 4:3 and the 16:9
wide variants of the same art. So the fix routes its anamorphic menu to the wide
variant, which demonstrably exists on the disc, where the core previously showed the
4:3 art on a 16:9 raster. **It is a locally-available, rig-testable disc whose routing
changes** — worth more than the crafted `_hwtest/` image it replaces, because nothing
about it is synthetic. Neither reporter's disc can be played locally (their bundles are
nav-only), so this is the only real disc on which the new path can be exercised here.

**Mechanism of the fix.**

- **`dvd_iso_reader`**: the `P_ACTL` tail now rolls into `P_SUBP` in **every** domain.
  The two tables are contiguous (0x0C..0x1B, 0x1C..0x5B), and the menu path's old
  re-seek to @156 is already `P_SUBP`'s own tail — so this is a *deletion*, and the
  netlist gets slightly smaller. Cost: 64 extra walk bytes per menu PGC load, at parse
  time.
- **`pgc_ctl_valid` moved from the last AUDIO word (addr 23) to the last SUBP word
  (addr 15).** ⚠ This was a **pre-existing latent bug in the title domain too**:
  `P_ACTL` emits addr 23 *before* `P_SUBP` runs, so `valid` rose while
  `subp_ctl_mem` still held the **previous** PGC's table. Harmless only while nothing
  read that table early; not harmless once menus do.
- **`dvd/subp_stream_map.sv`** (new, combinational, unit-tested) — sibling of
  `aud_stream_map.sv`. It takes the *already-muxed* `subp_control[logical]` word so the
  16:1 mux stays in `emu` (routing is tight at ~90% ALM and a second mux has already
  failed to fit once). Falls back to the logical index whenever the table is absent,
  mid-parse, or from the other domain.
- **`emu.sv`**: `menu_sp_ctx` picks *logical* 0 for menus and resolves it through the
  map instead of pinning *physical* 0.
- **`ps_demux.sp_track` widened 3→5 bits.** The subpicture branch is already guarded
  by `in_byte[7:5]==001`, so `in_byte[4:0]` **is** the subpicture index and the compare
  is now exact. The old 3-bit compare aliased mod 8 — stream 8 would have been served
  stream 0's art, routine on a multilingual R2 title, and newly reachable now that
  menus resolve to non-zero ids.

**⛔ The domain gate is NOT hygiene.** `subp_ctl_mem` is one store shared
by both domains and is never cleared. Without a domain match, (a) a menu jump raises
`menu_active` *before* `S_PGC_HDR` clears `pgc_ctl_valid`, so a menu would briefly
resolve through the **title's** table, and (b) a menu's table would leak into the
in-title HLI path (Matrix "Follow the White Rabbit", HW-confirmed PR fj#115). Both now
fall back to the logical index = the pre-fix behaviour.

**★ DELIBERATE DEVIATION FROM libdvdnav: a menu always resolves through the WIDE
field**, never letterbox or pan&scan (`sp_disp_mode_eff`). Three reasons, all already
established in this codebase:

1. This core composites the subpicture in **source space** and scales the composite, so
   selecting the disc's already-letterboxed variant and then applying `disp_vscale`
   would letterbox it **twice**.
2. `nav_pci.disp_mode` was already forced to wide for menus (the analog-overlay HW
   round-1 lesson: a non-group-1 button-group pick split T2's rects across two options).
   Both consumers now ride **one shared wire**, so the art and the rects can never come
   from different presentations.
3. The regression surface collapses to zero: the 16 `0x80000100` discs stay on 0x20 in
   *every* display mode, byte-identical to HW-confirmed behaviour.

Consequence to accept: the latent letterbox mis-route on those 16 discs is *not*
"fixed", because under source-space compositing it is not a bug. Reversible in one line
(`sp_disp_mode_eff = sp_disp_mode`) — but that moves `nav_pci.disp_mode` with it and
needs a T2-Letterbox HW round.

`sp_menu_early` (an in-title multi-button game menu, e.g. Scene It) joins the mapping:
it is a title-domain PGC, so `subp_ctl_mem` is already populated for it and
`ar_wide_auto_eff == ar_wide_auto` there. ⚠ **That sentence was written here and in
`emu.sv` when this shipped, and it was false until issue #81 — see the next
section.**

**Golden model** `tools/dvd_vm_ref.py subp_stream_map()`; **offline sweep**
`tools/subp_route_sweep.py` (old vs new routing for every menu PGC of every disc).
**Tests:** `bench/dvd/subp_stream_map_tb.sv` (2,071 vectors bit-exact vs the golden
model, directed cases taken from the real disc census, **5/5 targeted mutations
caught**, and it fails if fewer than 5 menu vectors resolve non-zero — i.e. it cannot
pass while agreeing with the old hardcoded 0);
`bench/dvd/iso_reader_subpctl_tb.sv` gained the probe that could see the early-`valid`
bug — it watched *audio* writes only, which is exactly why the bug survived (proven RED
on the pre-fix reader); `bench/dvd/iso_reader_menu_tb.sv` **TEST 10** proves the reader
streams a menu PGC's `subp_control` byte-exact with `pgc_dom_tt=0`, using the real
`0x80010200` word on a PGC that straddles a sector boundary (**RED: 0 menu subp words
pre-fix**); `bench/dvd/ps_demux_subpic_tb.sv` **case 4** proves the 5-bit compare drops
the `0x21` mod-8 alias when `sp_track=9` (**RED: the 3-bit compare forwards both**).
Full `run_subpic.sh` + a baseline-vs-fixed A/B of all 31 reader benches (27 unchanged,
3 pre-existing UNKNOWN in both arms, 1 changed = the new probe catching the latent bug).

⚠ **The `emu.sv` glue itself has NO sim gate** — there is no emu-level bench in this
project — so `menu_sp_ctx`, `sp_disp_mode_eff`, the `subp_stream_map` instantiation and
the widened `sp_track_eff` are **review-only plus Quartus elaboration**, the same standing
this codebase records for the keyboard feature's `joy_eff` substitution.
★★ **ISSUE #81 CAME THROUGH THAT GAP, AND IT WAS THE ONE CONNECTION NOBODY RE-READ.**
The paragraph below ("A chain bench was considered and dropped… it would have to
*replicate* emu's glue") is sound about a chain bench and was taken as covering the
glue. It did not: the defect was a single port connection carrying the wrong FACT, and
no amount of module-level testing can see that. `tools/check_subp_map_wiring.py` now
gates exactly that one connection by **reading it out of `dvd/emu.sv`** (the
`tools/acmod_scan.py` / `csync_pipe_tb` pattern — a gate that cannot go stale because
the thing it asserts is the source file), runs from `run_subpic.sh`, and is RED on the
pre-#81 file and on the plausible re-regression (`.menu_dom (menu_sp_ctx)`). The three links
either side of it are gated (reader streams the table; the map resolves it; the demux
filters on it), and `tools/lint_undriven.sh` passes, which is what catches the specific
failure mode of a declared-but-undriven wire. A chain bench was considered and dropped as
low-value: it would have to *replicate* emu's glue rather than instantiate it, which is a
bench agreeing with a copy of the thing it is meant to check.

**HW gate:** ATFIRSTSIGHT is the positive arm (its VTS_01 menu must still show a
highlight, now from the 16:9 wide art); every other disc is a regression arm and must be
byte-identical. Assert machine-readably with `Debug Overlay=On` and
`tools/hud_read.py blocks`, whose `hl_btns_armed / sp_seen / spb_seen / hl_on` booleans
are exactly the discriminator: pre-fix on an affected disc the highlight arms and
fetches while the SPU blocks read RED. The reporters remain the final word for
#60/#61 themselves.

#### The domain gate asked the wrong question (issue #81)

**Status: 🔧 fixed in fabric, sim-proven + mutation-checked, ⏳ HW-confirm pending.**

Field report on v0.5.0, *Aniki, mon Frère* (**BROTHER**) PAL FR Region 2, physical disc,
`Disc Menus` On: *"No visible selection on the main menus."* Repro bundle attached
(nav tables only — the reporter did not pass `--nav-packs`, so the HLI itself is not in
evidence and the diagnosis below is structural).

That is word-for-word the #60/#61 symptom, on a disc the #60/#61 fix could not reach.
Measured from the bundle:

```
FP PGC:  g[3] = 1 ; JumpTT 3        -> global title 3 -> VTS_02 vts_ttn 1
VTS_02:  VTS_PGCIT nr_srp=32, 22 titles of 30-41 s     <- the MENUS are TITLE-domain PGCs
         PGCN 4 post: if (g[0] == 0) JumpVTS_PTT 4:1   <- a looping motion menu
         PGCN 5/6/7/8/9 post: HL_BTNN = 0x400 / 0x800  <- SetHL_BTNN: it expects HIGHLIGHTS
VTS_02 V_ATTR@0x200 = 0x5E00                           <- MPEG-2, PAL, 16:9
VTS_02 subp_control[0] = 0x80010200 on EVERY PGC       <- avail, 4:3=0, wide=1, lbox=2
```

`0x80010200` is the exact word both #60/#61 discs author, so the menu highlight SPU
rides substream **0x21**. The core filtered **0x20**, decoded nothing, and a highlight
is a *recolour of subpicture pixels* — so nothing was drawn.

**Why the #60/#61 fix did not cover it.** The map's domain gate was
`dom_ok = ctx_menu ? ~dom_tt : dom_tt`, driven from `emu.sv`'s `menu_sp_ctx` — i.e.
*"a menu resolution requires a MENU-DOMAIN table"*. But `menu_sp_ctx` is deliberately
**wider than the menu domain**: it includes `sp_menu_early`, the in-title multi-button
HLI menu. A DVD-game or motion-menu disc authors its menus as title-domain PGCs, so the
gate demanded a menu-domain table, found the title's, and fell back to the logical
index — logical 0 → physical 0 → `0x20`.

★ **Menu CONTEXT and menu DOMAIN are not the same question, and the fix is to ask the
one the gate actually needs:** does the loaded table belong to the domain the player is
**in**? The input is now `menu_dom` (`emu`: `menus_on && menu_active`) and the test is
`dom_ok = (dom_tt != menu_dom)`.

⚠ **The module's truth table did not change.** `ctx_menu ? ~dom_tt : dom_tt` is the same
function of `(dom_tt, that bit)` as `dom_tt != menu_dom` (verified over 200,000 random
input points). What changed is which of `emu`'s signals is wired to it — which is why
`subp_stream_map_tb` cannot go RED for this, and why the wiring gate above exists.
Every previously-working combination is bit-identical, because for a menu-domain menu
and for every title-domain non-menu path `menu_dom` and the old `ctx_menu` carried the
same value. **Only the in-title MENU changes**, which is the whole fix.

**Scope, swept.** 958 local ISOs: **7** have a title-domain PGC whose logical 0 resolves
non-zero for the presented aspect, and **none of the 7 carries an in-title HLI** (scanned
with `nav_extract.py --title-vob`), so none is a repro — the same "cannot reproduce
locally" standing as #60/#61 itself. Those 7 are unaffected either way: with no HLI,
`menu_sp_ctx` never asserts and the user subtitle path resolves by raw index exactly as
before.

★ **And the one class this change actually touches is measured bit-identical, not argued
so.** Scene It is the in-title-menu reference disc, and its game VTS declares
`nr_of_vts_subp_streams = 0` with the **available bit clear on every PGC's
`subp_control[0]`** (`VTS_V_ATTR = 0x4300`, NTSC 4:3). `use_map = use_map_dom &&
ctl_sel[31]`, so the availability term keeps it on the identity fallback → physical 0,
exactly as before — the domain gate never gets to matter. Its highlight works today
because the disc sends an SPU on `0x20` regardless of what its IFO subp table says, and
that is untouched. So the set of discs this change can move is precisely: a title-domain
PGC with the available bit SET, a non-zero physical id for the presented aspect, **and**
an in-title HLI menu.

#### The second wrong fact: `wide` came from the sequence header

★★ **libdvdnav settles it, and it is the reason this half got done rather than
deferred.** `vm_get_subp_stream()` (vmget.c:138) has **no domain condition on the map at
all** — the domain only decides whether `subpN` is forced to 0 and whether a `-1` becomes
0 — so a conforming player applies `subp_control` in `DVD_DOMAIN_VTSTitle` exactly as in a
menu domain. For this disc it resolves `(0x80010200 >> 16) & 0x1f = 1` → `0x21`, which is
what the fix above now produces: the oracle agrees, independently of our RTL and of a
golden model derived from it.

But the aspect it feeds that lookup is `vm_get_video_aspect()` →
`vm_get_video_attr()` → **`vtsi_mat->vts_video_attr` in `DVD_DOMAIN_VTSTitle`**
(vmget.c:313) — the **IFO**, not the MPEG sequence header. This core used
`ar_wide_auto_eff`, which for an in-title path is the decoded sequence header. That is a
divergence, and a consequential one: a menu-domain menu already uses `VTSM_V_ATR`
*precisely because* "DVD menus are routinely authored 16:9 anamorphic with a 4:3
sequence-header code", and a title-domain menu is the same kind of authoring. A 4:3 code
would take the `[28:24]` field (0) and the symptom would survive the domain fix entirely.

So `dvd_iso_reader` gained **`title_ar_wide`** from `VTS_V_ATTR@0x200`. It costs **one
extra `attr_addr` step**: the Phase-10 `S_ATTR` sweep already runs with that VTSI_MAT
sector resident in `parse_buf`, so a new `attr_vatr` one-shot reads byte 512 before the
audio count and decodes bits 11:10 with the same `& 0x0C` test `S_MENU_VATR` uses.

`emu` consumes it through **one mux arm and nowhere else**:

```
sp_map_wide = sp_menu_early && !menu_dom_live ? title_ar_wide_w   // in-title menu
                                             : ar_wide_auto_eff;  // unchanged
```

⚠ **Scoped to the in-title MENU context on purpose.** The white-rabbit `SetSTN` path and
the user subtitle path are HW-confirmed on the sequence-header value, so they keep it;
`ar_wide_eff` (the DISPLAY aspect, `VIDEO_ARX/ARY`) is untouched, because titles' own
sequence headers do carry the true code and that path is proven. The resulting asymmetry
— in-title *menu* reads the IFO, in-title *white rabbit* reads the stream — is deliberate,
not an oversight: one of them has a working precedent to preserve and the other does not.

★ **This is not a second behavioural delta in the "one per HW round" sense.** Its blast
radius is the *same single case* as the domain fix — a menu context in the title domain —
which the Scene It measurement above shows is inert on every local disc. It completes one
change rather than adding another.

**Gate:** `iso_reader_attr_tb` gains an arm that reads `VTS_V_ATTR` **out of the fixture**
and checks `title_ar_wide` against it (MiB VTS_21 = `0x4E80`, aspect 3 = 16:9), plus a
guard that fails if the fixture ever stops being a 16:9 VTS — so the arm cannot become
vacuous. **3/3 targeted reader mutations caught** (never arm `attr_vatr`; read byte 513;
test the wrong aspect bits). `tools/check_subp_map_wiring.py` also gates `.wide`, and is
RED both on the pre-#81 file and on `.wide (ar_wide_auto_eff)`.

**Tests:** `bench/dvd/subp_stream_map_tb.sv` arms **[7]–[10]** (the reported word in the
title domain → 0x21; the pre-fix wiring reproduced, proving the gate still fires on a
genuine domain mismatch; the 4:3 field; and the 16-of-17 library word not moving) plus
6 new generated vectors; `bench/dvd/iso_reader_attr_tb.sv`'s `title_ar_wide` arm
(mutation-checked 3/3); `tools/check_subp_map_wiring.py` on both ports (RED on the
pre-#81 `emu.sv` and on 3 targeted re-regressions). `tools/lint_undriven.sh`,
`tools/netlist_canary.sh`, the whole `run_subpic.sh` suite, and every reader bench green
(`iso_reader_atmos_tb` fails identically on the pre-change reader — pre-existing).

**HW round, 2026-09-12** (build `DVD_subpmapdom_20260912_1328.rbf` on the maintainer's
rig). Regression only, since no local disc reproduces — the reporter is the final word on
the positive case. All arms read from the `O[2]` blocks via `tools/hud_read.py blocks`,
which is machine-readable rather than an impression:

| Arm | Why it is the right arm | Result |
|---|---|---|
| **ATFIRSTSIGHT** root menu | The ONLY local disc where the map returns NON-ZERO: menu-domain, `VTSM_V_ATTR` 16:9, `subp_control[0] = 0x80010000` ⇒ logical 0 → **0x21**. If the `dom_ok` change had broken the menu-domain path it would fall back to identity → 0x20 → no SPU bytes. | `hl_btns_armed / video_live / subpic_shown / spu_bytes_seen / still_active / hl_on / hl_recolour_fired` all **GREEN** and stable over 98 s; screenshot shows the highlight box around **play** |
| **SCENEIT_HP** game menu | The one class this change actually touches (in-title, `sp_menu_early`). | 5-button menu renders with the box on **PLAY THE GAME**; two D-pad presses walked the highlight down, MEASURED by its bounding rows (230..346 → 277..314 → 320..356) — so parse → arm → route → decode → recolour → walk all work |
| **MEN_IN_BLACK** track counts | The readout of the `S_ATTR` sweep the reader change edits (it now reads `VTS_V_ATTR@0x200` before the audio count at 515). The local RED mutation makes this read 8. | `AUDIO 4/4 EN`, `SUB 1/4 EN / 2/4 FR / 3/4 ES / 4/4 EN` — byte-exact against the disc, both tables and the languages |
| **MEN_IN_BLACK** soak | Incidental but worth recording: the reader streamed a 7.4 GB ISO over CIFS for **~87 minutes** (to 1:26:56 of 1:37:52) unattended after the arms above. | clean, still playing, `CH 1/21` |

⚠ **The ATFIRSTSIGHT arm is a regression arm and cannot be more than that.** For a
menu-domain menu `dom_ok` is algebraically identical before and after the fix
(`menu_dom=1, dom_tt=0` ≡ `ctx_menu=1, dom_tt=0`), so it can detect a breakage and can
never confirm the fix. Nothing local can: that is what "no local repro" means.

⚠ **The gamepad CHORD cannot be driven from the harness**, so the bundle-capture change is
measured by running the collector on the target instead. `dvd_report_joy()` is called from
`user_io_digital_joystick()`, and the harness's uinput device is a KEYBOARD — its presses
become joystick bits inside the FPGA (`kbd_map.sv`) and never pass through Main's `map`.
Worth knowing before designing any future test around a chord.

### Audio-substream observation tap (shipped) + the deferred watchdog

`ps_demux` now exports a PASSIVE tap beside the untouched FSM (the `aud_track`
compare deliberately stays ahead of the class `casez`): **`aud_ss_seen`** (pulse
per audio-class substream/stream id parsed — AC-3/DTS/LPCM 0xBD subids +
MP2 0xC0-C7; subpicture excluded), **`aud_ss_id`** (its track number, held),
**`aud_pes_hit`** (pulse when that PES matched `aud_track`). Per-codec sticky
seen-masks live inside ps_demux under `` `ifdef DEBUG_OVERLAY `` (32 FFs,
dead-stripped from release). This makes "the disc is carrying audio, just not
on our id" directly observable — the diagnostic a field report needs.
Tests: `ps_demux_substream_tb` (per-case seen counts 1/1/1, exactly one hit).

**Deferred by design — the self-healing watchdog.** With the `audio_control`
mapping above delivering libdvdnav's own first-available fallback, a second
net keyed on observed traffic would only cover a disc whose IFO table itself
is absent or wrong, at ~135 ALMs on a ~98 % design. Build it ONLY if a report
shows silence *with the mapping in place*. The vetted design, so it needn't be
re-derived: windowed (never sticky) — fire only when `video_live`, audio
unmuted, not `css_scrambled`, ≥8 foreign `aud_ss_seen` pulses and **zero**
`aud_pes_hit` for ~2.5 s (window cleared on any hit — a legitimately silent
passage still carries AC-3 PES, so it can never trip); on fire, override to
the first seen substream, rotate on repeat fire, stop after all seen bits
tried; clear on `start_streaming`/Audio-button. Reset the window on
`aud_switch` and inside the jump window.

## The camera angle is a stream selection too (SPRM3 / AGLN, 2026-09-15)

It belongs in this file for one reason: **the angle is picked exactly like the audio and
subpicture tracks, by the same two competing owners, and it was the one of the three that
had no wire.**

`dvd_vm` has latched **SPRM3 (`AGLN`)** from `SetSTN` since Phase 4 — the instruction that
sets SPRM1 and SPRM2 sets SPRM3 in the same 8 bytes — and exported only `sprm_astn` and
`sprm_spstn`. So the angle was written by the VM and read by nobody; the reader's
`cur_angle` came from the B6 button alone.

MEASURED on `CASTLE_IN_THE_SKY` (VTS_02 PGC1, the feature), the disc's own commands:

```
VMGM PGC2 post : g[12]=0  g[13]=0  g[14]=2
VTS02 PGC1 pre : SetSTN ASTN = g[12]  SPSTN = g[13]  AGLN = g[14]
VTS02M Audio menu buttons:
    SetSTN ASTN=0 AGLN=2   (English 5.1)
    SetSTN ASTN=1 AGLN=1   (Japanese 2.0)
    SetSTN ASTN=2 AGLN=2   (French 2.0)
```

One `SetSTN` carries the audio track **and** the angle, and the disc's Audio menu sets them
together — angle 1 is the Japanese title cards, angle 2 the English ones. Two thirds of that
instruction were honoured and one third was dropped on the floor.

**Mechanism, identical in shape to the audio side:** `dvd_vm.sprm_agln` → `emu.sv`'s
`vm_owns_angle` latch (claims on a `SetSTN` change while `menus_on`, released by the B6
`angle_edge`, cleared on `start_streaming` — the same last-writer-wins rule as
`vm_owns_aud`/`vm_owns_sp`) → the reader's `agl_vm` / `agl_vm_en`, clamped to the block's own
`angle_count`.

Two differences from audio and subpicture, both forced by what the angle *is*:

- **It selects a CELL, not a live mux.** Audio is a substream filter that can change at any
  byte; the angle picks which cell of the block to stream. So the value must be settled
  *before* the block is resolved, and the reader waits for `dvd_vm.pre_done` in
  `S_PRE_WAIT`, before a PGC's first cell. A late audio selection self-corrects on the next PES; a late angle plays
  the wrong cell for the whole block. See `docs/dvd_nav.md` "The disc picks the angle".
- **It needs a WRITE-BACK.** Nothing reads SPRM1/SPRM2 back on the discs measured so far,
  but Castle's VTSM PGCs 19/20/21/24 all execute `g[14] = AGLN` and the feature PGC
  re-applies `g[14]` on entry. Without `dvd_vm.agl_set` a B6 press would be silently undone
  at the next title start. libdvdnav keeps `AGL_REG` the single source of truth for exactly
  this reason.

⛔ **Not driven by `Player Language`.** A full decode of every PGC command on that disc finds
**zero** references to SPRM0/16/17/18/19/20 — the angle follows the disc's own audio-menu
choice, not the player's language register. Coupling the OSD option to it would invent
behaviour no disc asks for.

★ **Seam gate `tools/check_angle_wiring.py`**, for the reason this file already gives about
a chain bench: emu's glue has no bench, and each module bench is handed the other side's
value, so a missing or wrong port connection is invisible to both. It reads the connections
out of `dvd/emu.sv` rather than restating them.

## Show-first Audio/Subtitle (2026-10-01) — ✅ MERGED PR #145, ✅ HW-CONFIRMED 2026-10-07

**Behaviour.** The first press of **Audio** (B7) or **Subtitle** (B8) only *shows* the
current setting (`AUDIO 2/4 FR`, `SUB OFF`). Pressing the same button again **while that
popup is still on screen** changes it, and each further press inside the window steps
again. Once the popup times out (~2.5 s), the next press shows again. This is what a
set-top player does.

**Why.** The original Phase 10 design changed the track on every press. Users pressed Audio
to ask "which track is this?", which moved them off the track in use, and getting back
meant cycling all the way round (field report, the maintainer's own use).

**Where the decision lives.** `dvd/transport_hud.sv` already owns the single popup slot, so
it decides. Two new outputs:

```
aud_step_o = aud_evt && pop_vis && (pop_type == 0)
sub_step_o = sub_evt && pop_vis && (pop_type == 1)
```

`pop_tmr` and `pop_type` are registered, so the gate reads the popup state from *before* the
press. There is no loop: the raw press still re-arms the popup through `.aud_evt` and
`.sub_evt`, so every press either shows the popup or refreshes it. In `emu.sv` the change
pulse is `aud_step_w = hud_aud_step_w & ~hud_hidden_w` (and the same for `sub_step_w`).
`hud_hidden_w = saver_on_w | stop_full` covers the two masks applied to `hud_on_e` outside
the module: a popup under the screensaver or a stage-2 Stop is not on screen, so a press
there must not step the track either.

**Consequences, each deliberate:**

- **The menu `SetSTN` ownership (`vm_owns_aud` / `vm_owns_sp`) is released by the *step*,
  not by the press.** Releasing it on the raw edge would let a show-only press silently swap
  a menu-chosen track for `aud_cur`, a state change with no visible cue, which is exactly
  the complaint being fixed.
- **The popup shows the *effective* selection** (`aud_log`, `sp_sel`, and
  `sub_on_eff = sub_on | (menus_on && vm_owns_sp && vm_spstn[6])`), and the step advances
  *from* it. Before this change the popup showed `aud_cur`/`sub_idx`, which is wrong
  whenever a disc's language menu has set the track. That was harmless while every press
  cycled, but now that the first press is a query it has to answer truthfully. Stepping from
  `aud_cur` would turn the "AUDIO 2" the user just saw into "AUDIO 1".
- **The reader's attribute readout follows** (`attr_a_sel = aud_log`,
  `attr_s_sel = sp_sel`), so the popup's language belongs to the track its number names.
  `attr_a_fmt` feeds `aud_unsupported`, so the `AUDIO UNSUPPORTED` notice now judges the
  track that actually plays, not `aud_cur`. Edge case: inside a menu *domain* the stream map
  forces logical 0 while `aud_log` still names the title's selection, so the notice
  describes the track the title will play. A menu-preset format-3 track is the only way to
  reach that, and it is not worth gating.
- **In a disc menu the buttons change nothing.** `pop_vis` excludes types 0/1 while
  `menu_active`, so the popup is not drawn and no press steps. "No feedback, no change" is
  the right default. It also retires the old manual warning that changing audio inside a
  menu silenced the menu's own audio. A popup timer armed inside a menu shows for whatever
  is left of its window once the menu closes.
- **The support-bundle chord (Audio + Subtitle held 2 s)** normally changes nothing now.
  Both presses only show their popup, and on a same-cycle press `aud_evt` wins the slot. It
  steps the audio track once only if the audio popup was already up when the chord began.
- **A tap-repeating IR remote held on Audio**: the first tap shows and the rest step,
  about 9 per second, the same rate as before minus one step.

**Rejected alternatives.**

- Gating in `emu.sv` on `pop_tmr != 0 && pop_type == N`. That changes the track blind
  under a menu-hidden popup. Mutation H2 is this mistake.
- A separate "show window" timer in `emu.sv`. It duplicates HUD state and can disagree
  with what is actually on screen.

**Not changed:** the **Angle** button (B6) still changes on every press. Real players treat
it the same way as Audio and Subtitle, so it is a candidate follow-up with the same shape
(`ang_step_o`, `pop_type == 2`). It was left out because it was not asked for.

**Gate:** `bench/dvd/run_track_show.sh [--red]`.

- `transport_hud_tb` T26a–m covers the decision: first press shows only; a press while
  shown steps; the other button's popup, an expired popup, a chapter popup and a menu-hidden
  popup all count as "not shown"; no press means no step.
- `tools/check_track_step_wiring.py` A1–A9 covers the `emu.sv` seam: the step and the
  ownership release use the step pulse; the hide masks; raw presses go into the HUD; the
  popup and readout show the effective selection; the step advances from it; and
  `audio_edge`/`sub_edge` have no other consumer.
- `--red` has 14 mutations (M1–M10 in `emu.sv`, H1–H4 in the HUD), and each one fails its
  own assertion.

**Next step:** HW-confirm on the rig. Check four things:

- The first press shows the popup without changing the track, and the second press steps.
- After a language-menu pick, the first press shows the menu's choice.
- Presses inside a menu do nothing.
- The chord no longer steps the tracks.

## 32 subtitle tracks (2026-10-04, PR #152; ✅ HW-CONFIRMED: The Naked Gun 11 tracks, MOST 19)

**Why.** DVD-Video allows 32 subpicture streams. The core reached **8** with the Subtitle
button (3-bit `sub_idx`, and the reader clamped `subp_ntracks` to 8) and **16** through
the disc's own choice (`subp_ctl_mem` kept 16 of the PGC's 32 `subp_control` words).
- Measured over 1,431 title-PGC subtitle tables, **98 discs use slots 9–16**, mostly
  10–12 tracks (TV box sets, multi-language releases). The button could not reach those.
- The maintainer decided on 2026-10-04 to go to the spec maximum, falling back to 16 only
  if it did not fit.

**What changed.**
- **Reader:**
  - it walks all 32 `subp_control` words (PGC+0x1C..0x9B, ending exactly at the 156 header);
  - it streams them on a 6-bit `pgc_ctl` bus: 0..31 subtitle, 32..39 audio, with `valid`
    rising after word 31;
  - it sweeps all 32 subpicture attribute entries, holding the languages in a block RAM
    with a registered read;
  - it clamps the count to 1..32.
- **`emu.sv`:** every subtitle index is 5 bits. The 32 table words are in a block RAM
  (`subp_ctl_ram`), read once per cycle at `sp_sel_log`. `dvd/subp_decl.sv` keeps the 32
  *declared* bits, with first, last and next-above encoders.
- **HUD:** shows up to `SUB 32/32`.
- **Audio** stays at 8, which is already the spec maximum.

**The Subtitle button steps over DECLARED streams, not the IFO count.** The IFO's
`nr_of_vts_subp_streams` is an authoring-tool claim:
- **140/1,431 discs say 32** while their PGCs declare a handful.
- On three of the 19 discs whose PGC tables also declare all 32 (Furious 7, Jurassic
  World, Lucy), a deep scan found that the "32-stream" title set (VTS_01) holds **exactly
  one unit on each of 32 streams, every one forced**. That is a copy-protection decoy;
  their real features carry 3–5 streams.

Stepping by the count would walk a user through dozens of empty tracks, landing in decoys.
So the cycle is `OFF → first declared → next declared above the current → … → OFF`. The
IFO count is used only when there is no PGC table (a linear file), where the pre-32
default of 8 stays. The popup's total is the highest declared stream + 1, so gaps in the
declared set still show the stream's own number.

**Costs, in time.**
- **The table read lags by one cycle.** `subp_ctl_sel` is one cycle behind `sp_sel_log`,
  and `attr_s_lang` one cycle behind `attr_s_sel`. A track change is a key press or a
  SetSTN, and the HUD re-formats every ~1.2 ms, so neither is visible.
- **Each PGC load takes ~64 more cycles** (the longer walk). The reader regression
  (`run_reader_regress.sh`) keeps **all 51 verdicts identical to `main`**. With the fields
  this change legitimately alters masked (the subtitle count and language, and the
  `pgc_ctl` bus), **48/51 arms produce exactly the same output sequence** (only timing
  shifts). The other three:
  - two differ only in sector-read order and the later `pgc_ctl_valid` rise;
  - one, `iso_reader_menudrain`, is a closed-loop bench whose trace diverges just as
    early with `main`'s reader and a one-cycle-slower mock SD card.

**Gates.**
- `bench/dvd/run_subp32.sh --red`:
  - `subp_decl_tb`: 3000 random tables, edges, and the user's walk;
  - `subp_stream_map_tb`: 2109 vectors, 5-bit logical;
  - `iso_reader_subpctl_tb`: words 17 and 31 byte-exact, exactly 32 writes;
  - `iso_reader_attr_tb`: all 32 languages from the real MiB VTSI, plus opt-in patched
    entries 9/31 and counts 12, 40→32 and 0→1;
  - `transport_hud_tb` T10c: `SUB 12/32 JA`;
  - three mutations, each caught.
- `tools/check_subp32_wiring.py` is RED on the pre-32 code, with 31 findings.

**HW vehicle.** It needs a disc whose MAIN FEATURE PGC declares more than 8 tracks; a
VTS-wide count is not enough, since *27 Dresses* claims 12 but its feature declares 3.
- 11 library discs qualify, e.g. **The Naked Gun** (85 min, 11 tracks:
  en zh es fr ja ko zh th es fr ja), *Capote* (10), *Courageous* (10), and *MOST* (33 min,
  19 tracks, past 16).
- Expected: the Subtitle button walks `SUB 1/11 EN` … `SUB 11/11 JA`, then `SUB OFF`. The
  pre-32 core stops at 8.

## Follow-ups

- **Show-first Angle (B6)** — see "Show-first Audio/Subtitle" above.
- **Phase 11: on-screen track indicator** ("AUD 2/4 · fr") using the `attr_*` readout
  + the subpicture blend. This is the piece the OSD *cannot* do.
- ~~Menu-domain title entry (VM First Play path) currently leaves the counts at the
  default 8 if the title is reached without passing `S_PGC_BEGIN`~~ — **RETIRED
  2026-08-27**: with the `audio_control` mapping above, the MAP (parsed at every
  PGC load, every domain), not the count, decides what plays; a stale count only
  widens the clamp on the logical index, which the map then resolves or
  falls back from. Not worth fixing separately.
