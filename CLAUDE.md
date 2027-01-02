# MiSTer DVD Player Core — Claude Code Context

## Project Overview

This project is a **DVD player core for the MiSTer FPGA platform (DE10-Nano / Cyclone V)**,
built as a fork of [`mrchrisster/MiSTer_MPEG2`](https://github.com/mrchrisster/MiSTer_MPEG2).

The goal is to extend the existing working MPEG-2 video decoder into a full DVD player,
adding Program Stream demuxing, UDF/IFO navigation, AC-3 and DTS audio passthrough/decode,
and CSS decryption — all while keeping the proven FPGA video pipeline intact.

See `docs/` for detailed reference on architecture, audio, and implementation roadmap.

---

## Documentation Discipline (read before starting work)

Every non-trivial design decision **must** be written down — either in this `CLAUDE.md`
or in the `docs/` folder. Code without recorded rationale is treated as incomplete.

- **Where to put it:**
  - `CLAUDE.md` — durable, project-wide rules, conventions, and high-level decisions an
    agent needs *before* touching code (architecture choices, toolchain pins, workflow).
  - `docs/architecture.md`, `docs/audio.md`, `docs/roadmap.md`, `docs/references.md` —
    detailed, subject-specific design notes, data flows, FSM descriptions, and rationale.
  - `docs/status_log.md` — the per-feature engineering record (field report, root cause,
    measurements, refuted theories, HW evidence), newest first. `CLAUDE.md` holds only a
    **one-row index** per feature ("Feature status index").

- **★ Size budget: keep `CLAUDE.md` under ~60 KB** (~53 KB after the 2026-09-25
  cleanup). It is loaded into EVERY session, and by 2026-09-25 it had grown to 512 KB
  (~125K tokens) because each feature pasted a 50–200 line write-up into it. Anything longer than about three lines about one feature belongs
  in `docs/`. A lesson that changes how *every* change is made goes in "Cross-cutting
  lessons" as one line. A lesson specific to one feature stays with that feature's entry.

- **When to write it:** at the same time as the code, not "later." Commit docs together
  with the change that motivated them.

- **What to record:** the *why* behind each decision, known limitations / TODOs, design
  alternatives that were rejected (and why), and anything that surprised you or wasn't
  obvious from reading the code.

### Leave a trail to resume work in a new session

Sessions are stateless — after a feature branch merges, the next session starts cold and
has only the committed markdown to go on. Before finishing any feature, ensure the docs
leave enough hints to pick up cleanly:

- Add or update the feature's **entry at the top of `docs/status_log.md`** (what's
  implemented, what's wired in, what isn't) and its **one row** in `CLAUDE.md`'s
  "Feature status index" (or its "Known gaps" list).
- Record the **next concrete step** so the following session knows where to start
  (e.g. "Not yet wired into `emu.sv`" tells you the wiring is the next task).
- List **known limitations** explicitly (e.g. `length == 0` PES not handled) so they
  aren't rediscovered the hard way.
- Cross-reference: point from `CLAUDE.md` summaries to the detailed `docs/` section, and
  name the relevant files/modules/testbenches so they're easy to locate.
- Keep `docs/roadmap.md` current — it's the canonical "what's next" across sessions.

### ★ Keep the user-facing docs current (mandatory — README.md + `site/` are the contract)

There are now **three** documentation surfaces with three different jobs. Putting text in
the wrong one is itself a documentation bug:

- **`README.md`** — the landing page. What the core is, honest status, how this was built,
  a 3-step quick start, licensing, and where to read more. Deliberately short (~155 lines).
  **It is not the manual — do not grow it back.**
- **`site/content/`** — the **user manual**, published to
  <https://owenb321.github.io/MiSTer_DVD/> by `.github/workflows/docs.yml`, **only when a
  release is published**, and built from that release's own tagged commit. A push to `main`
  or a PR touching `site/**`, `mkdocs.yml`, `tools/docs_check.py` or `dvd/emu.sv` still
  *builds* the manual as a CI check — it just does not deploy it. ⚠ **So a doc fix merged
  to `main` does not reach users until the next release**; to push one out sooner, dispatch
  the workflow **with the release tag as the ref** (`gh workflow run docs.yml --ref
  v0.4.0`), never from `main`. Every user-visible detail lives here: controls, every OSD setting, on-screen messages,
  analog/CRT modes, closed captions, audio passthrough, VCD/SVCD, physical discs,
  compatibility, troubleshooting.
- **`docs/`** — engineering design notes. **NOT published, NOT user documentation.** Never
  send a user from README or the manual into `docs/` as if it were a manual page. When a
  `docs/` note contains genuinely user-facing material, *harvest* those sentences into
  `site/content/` — the note keeps its own copy for the engineering context.

**Whenever a change invalidates or adds to a user-visible statement, update the manual page
in the SAME change** — and the README too if it touches something the README still states
(the feature list, the six headline limitations, the install steps). A page that lists a
shipped feature as a limitation, or vice versa, misleads every user and evaluator who reads
it: treat it exactly like a stale status marker — a documentation bug, fix on sight.

| Change | Update |
|---|---|
| New codec / format / resolution | `reference/compatibility.md`, `audio/formats.md`; README "What works" if headline |
| Limitation removed or discovered | `reference/compatibility.md`; README bullet if headline |
| New or changed OSD option | `playback/settings.md` — **enforced by `tools/docs_check.py`** |
| New gamepad button | `playback/controls.md` — **enforced** |
| New accepted file extension | `getting-started/loading.md` — **enforced** |
| New on-screen message string | `playback/on-screen-messages.md` **and** `reference/troubleshooting.md` |
| New user-facing tool in `tools/` or `main/Scripts/` | its owning page (e.g. `customising/idle-logo.md`, `formats/physical-discs.md`) |
| New install step or release asset | `getting-started/install.md`, `getting-started/what-you-need.md`, README quick start |
| New external reference worth crediting | `about/acknowledgements.md` |

**Two checks, run both before committing anything under `site/content/` or touching
`CONF_STR`:**

```bash
python3 tools/docs_check.py     # OSD options/buttons/extensions <-> manual parity
mkdocs build --strict           # broken cross-link = build failure
```

CI runs exactly these. `dvd/emu.sv` is in the workflow's `paths:` filter precisely so that
adding an OSD option without documenting it fails **even when no doc file was touched**.

⚠ `tools/docs_check.py` parses the `CONF_STR` block by walking to its matching brace and
stripping comments. Do **not** "simplify" it to a grep: `emu.sv` carries commented-out
CONF_STR history further down the file (a retired `Direct Video` row among others), and a
loose grep invents options that do not exist. That mistake was made by hand while writing
the manual and nearly shipped three fictional OSD settings.

**Unreleased features no longer need marking** (2026-09-09, by user decision): the manual
deploys only on a release publish, from the tagged commit, so write pages in the present tense
as a feature lands. Keep `extra.released_version` in `mkdocs.yml` (`package.yml` checks it).
The reasoning is in `site/README.md`.

**Authoring rules** (full set in `site/README.md`): keep `.md` extensions on cross-links so
pages resolve in MkDocs *and* natively on GitHub; links to repo files must be absolute
`https://github.com/owenb321/MiSTer_DVD/blob/main/…` URLs, because `strict` rejects
anything escaping `docs_dir`; prose must never depend on an image.

(Instituted 2026-08-24 after the MPEG-1/MP2 feature landed while the README still said
"MPEG-1 video is not supported". Extended 2026-09-01 when the manual moved to `site/` and
the parity check made the OSD surface mechanically enforced.)

### ★ Update status markers when a feature completes (mandatory — a stale marker is a bug)

The docs went stale once (2026-07-09 reconciliation, PR after fj#93) because status wording
was written at branch-creation time and never updated when the PR merged — so a whole batch
of shipped, HW-confirmed menu work (PR fj#84–fj#90) still read "sim-verified, HW gate pending"
and misdirected a "what's next?" session. To prevent recurrence:

- **When you complete or merge a feature, update its status markers in the SAME change**:
  its row in `CLAUDE.md`'s index, its `docs/status_log.md` entry, `docs/roadmap.md`, and
  any per-feature status header in `docs/` (e.g. section headers in
  `docs/dvd_menu_refinements.md`, `docs/dvd_nav.md`, `docs/dvd_vm.md`).
- Flip the marker to reality: `🔧`/`❌`/`[ ]`/"sim-verified, HW gate pending" →
  `✅ MERGED (PR #206)` and, once the board test passes, `✅ HW-CONFIRMED`. If merged but not
  yet hardware-tested, say exactly that (`⏳ HW-confirm pending`) — don't leave it reading "gate pending".
- **Retire dead branch names.** A merged feature must not still point at a live `feature/*`
  branch in prose — replace it with the PR number.
- Treat a lingering `🔧`/"HW gate pending"/`feature/*` reference on shipped work as a
  documentation bug: fix it on sight. When in doubt about true status, reconcile against
  `gh pr list --state merged` (what actually merged), not the branch name.

---

## ★ Before adding a feature: read `docs/hw_budget_and_lessons.md`

A post-mortem of the abandoned Stage B deinterlacer (2026-09-21), kept because almost
none of what it taught is about deinterlacing. Three things in it change how the next
feature should be designed:

- ★ **A 64-bit DDR3 port (`ram2`) was free** (ALSA compiled out, no `MISTER_FB`); since
  2026-10-03 it carries the DTS codebooks, and since 2026-12-25 the firmware's cold code
  through `dvd/ram2_arb.sv`: a new master joins that arbiter. ⛔ NOT ascal's `vbuf`, which is the busiest port.
- ★★ **The scarce memory resource is ARBITRATION OCCUPANCY, not bandwidth.** Measured
  three ways, most sharply: the same traffic cost 2.7 dropped frames/s sharing `ram1`
  with the decoder and **exactly zero** on its own port. So when a new master hurts the
  decoder, give it a port before shrinking its data.
- ★★★ **How a feature with 42 green arms and a favourable offline model still shipped as
  a visible regression** — the bit-exact cosim never exercised it, and a bench scored
  `!=` on X so a third of its pixels passed vacuously. The rules earned are in §4 and
  apply to every bench in this tree.

Also: fabric headroom: **32,951 / 41,910 ALMs "needed" (79 %), 529 / 553 M10K, 80 / 112 DSP**
(`dev-leanfifo`, SEED 7, 2027-01-01; v0.12.0 was 99 %). M10K is now the tight one. "Needed" includes
packing slack, so compare per-entity ALMs across fits. ★ **Headroom floor** (maintainer, 2026-12-23):
≤ 90 % ALMs needed and ≥ 20 M10K free; a feature that crosses it needs a reclaim first. The player's
control functions are C on a soft CPU (`dvd/fw/`, `docs/firmware_model.md`): put new decisions there. What a DDR3 line pump
costs (~190 ALM + 6 M10K), and the retime trick that took a build from two failed seed
sweeps to a first-fit pass.

---

## ★ Design to the DVD spec maximum (mandatory, instituted 2026-09-19)

Every table, counter, index width and loop bound that holds a DVD-Video structure must be
sized for **the maximum the format allows**, not for what a measured sample of discs
happened to contain. Size to the spec unless there is a **hard limitation**, such as
M10K/ALM budget, timing, or a register the hardware cannot widen. When that happens,
**discuss the pros and cons with the user before deciding**, and record the decision, the
limit chosen and what breaks past it beside the code and in `docs/`. A smaller bound
must never be picked silently.

**Why.** This mistake has shipped twice, and both times the smaller number looked safe
when it was written:
- **issue #112 (2026-09-19):** `dvd_css.cpp` held 64 VOBs. "OZ: The Great and Powerful"
  lists 91, because it files one feature extent under 11 title sets. The VOBs past entry
  64 were silently read without decryption, so the disc showed green garbage and
  `CSS ENCRYPTED`.
- **the >128-cell seek alias (2026-09-17):** 7-bit cell indices in the seek tables, which
  a "measured unreachable" note justified. The measurement had sampled the wrong
  population, and 47 PGCs across 12 discs exceeded it.

A library sweep says what is *common*. It cannot say what is *possible*: authoring tools
and copy-protection schemes deliberately produce structures no sample predicts.

**And never truncate silently.** If a bound is ever hit, whether a hard-limited one or
input that violates the spec, make it visible: a log line in the Main, or a counter/flag
in the RTL that a bench or telemetry can see. Whatever falls past the bound must not
quietly turn into wrong output.

Reference maxima (DVD-Video; confirm the field width in the IFO parse before relying on
one):

| Structure | Max |
|---|---|
| Video title sets (VTS) | 99 |
| Titles (`TT_SRPT`) | 99 |
| Title VOB parts per VTS | 9 (plus one menu VOB) → 991 `.VOB` files per disc |
| Cells per PGC | 255 (`nr_of_cells` is one byte) |
| Programs (chapters) per PGC | 99 |
| Angles | 9 |
| Audio / subpicture streams | 8 / 32 |
| Buttons per HLI | 36 |
| GPRM / SPRM | 16 / 24 |

---

## Repository Structure

```
MiSTer_DVD/
├── CLAUDE.md                  ← you are here
├── docs/                      ← ENGINEERING NOTES — not published, NOT the manual
│   ├── README.md              ← says exactly that, for anyone who browses in
│   ├── status_log.md          ← per-feature record behind CLAUDE.md's status index
│   ├── architecture.md        ← full system design & data flow
│   ├── audio.md               ← AC-3, DTS, LPCM audio strategy
│   ├── roadmap.md             ← phased implementation plan
│   ├── references.md          ← key repos, specs, libraries
│   └── hw_budget_and_lessons.md  ← ★ READ BEFORE ANY DDR3 OR NEW-FEATURE WORK:
│                                   the ram2 port (now the DTS codebooks), headroom, and the
│                                   verification rules a failed feature earned
├── mkdocs.yml                 ← docs_dir=site/content, site_dir=.site-build
├── site/                      ← USER MANUAL (source, not build output)
│   ├── content/               ← the manual's markdown — published to GitHub Pages
│   │   ├── getting-started/   ← install, what-you-need (tier matrix), images, loading
│   │   ├── playback/          ← controls, settings, on-screen messages
│   │   ├── video/             ← film 24p, analog/CRT, interlaced, closed captions
│   │   ├── audio/             ← formats, bitstream passthrough
│   │   ├── formats/           ← VCD/SVCD, physical discs
│   │   ├── customising/       ← idle logo (boot.rom)
│   │   ├── reference/         ← compatibility, troubleshooting
│   │   ├── about/             ← building from source, acknowledgements
│   │   └── assets/img/        ← screenshots (drop-in; pages carry placeholders)
│   ├── overrides/             ← Material partials: announce bar, 404
│   ├── requirements.txt       ← pinned mkdocs-material
│   └── README.md              ← local preview + authoring rules
├── .github/
│   └── workflows/docs.yml     ← check the manual on push/PR; deploy it on a release
├── rtl/                       ← UPSTREAM mpeg2fpga decoder (fork edits allowed, see below)
├── sys/                       ← UPSTREAM: MiSTer framework (edit only when unavoidable)
├── dvd/                       ← this fork's RTL: emu.sv (top), reader, demux, audio,
│                                 nav/VM, HUD, overlays, ac3/, mp2/, nav/ (the VM's
│                                 microcode, now an oracle: the VM runs from dvd/fw/)
├── hps/                       ← RETIRED. The HPS audio daemon's C sources were deleted in
│                                 the pre-release cleanup; only two stale compiled ARM
│                                 binaries remain tracked (~1.7 MB). Nothing builds or
│                                 uses them — candidates for deletion.
├── main/                      ← MiSTer_DVDcss overlay (custom Main: physical disc + CSS)
│   ├── support/dvd/           ← drive probe, CSS via libdvdcss, encrypted-image source
│   ├── Scripts/               ← install_dvdcss.sh, set_dvd_region.sh (ship in releases)
│   └── build_main.sh          ← fetch stock Main, apply overlay, cross-compile
├── tools/                     ← golden models, disc sweeps, wiring checkers, HIL harness
├── bench/
│   ├── ac3/                   ← AC-3 decoder unit + cosim suites
│   └── dvd/                   ← testbenches and run_*.sh gates (`--red` = mutation arms)
└── .vscode/
    └── settings.json
```

> **`docs/` and `site/` are not the same thing and must not be merged.** `docs/` is the
> engineering record and **keeps its name permanently** — it is referenced ~593 times across
> 109 files, 194 of those inside RTL and `.qsf` comments, so renaming it would smear a
> documentation move across the whole hardware tree. `site/` is the user manual. Note that
> MkDocs' *default* output directory is also called `site/`, which is why `mkdocs.yml` sets
> `site_dir: .site-build` — never let a build write into `site/`, and **never add a bare
> `site/` line to `.gitignore`** (the stock MkDocs snippet does exactly that, and it would
> silently untrack the manual).

**rtl/ may now be modified directly (rule relaxed 2026-06-24, by user decision).**
The earlier "never modify `rtl/`" rule was dropped: chasing the 256-line strobe needs
debug ports and fixes threaded through deep upstream modules (`resample_addrgen`,
`resample`, `mpeg2video`, `mixer`, `syncgen`), and `dvd/` copies of 1700-line files are a
worse maintenance burden than targeted in-place edits. So:
- Editing `rtl/mpeg2/*` is allowed. Mark debug-only additions clearly (e.g. `// DVD-FORK
  DEBUG`) and functional fixes with `// DVD-FORK FIX`, and write down the rationale (docs).
- `sys/` still edited only when unavoidable (see the SDRAM exception below); prefer additive.
- The `dvd/mem_override/` include-shadow mechanism and existing `dvd/` copies (e.g.
  `dvd/resample_addrgen.v`, swapped in the `.qsf`) remain valid and are fine to keep using.
- Mergeability with upstream `mrchrisster/MiSTer_MPEG2` is no longer a hard constraint.

> **SDRAM port: retired.** Memory runs entirely on the HPS f2sdram (DDRAM) burst bridge
> (`dvd/mem_shim_burst.sv`); the SDRAM controller and every `SDRAM_*` port and pin were removed
> on 2026-07-01, taking `sys/` back toward stock. The history is in `docs/history.md` §1 and §6.

---

## Toolchain

- **Quartus:** 17.0.2 exactly — newer versions break MiSTer project compatibility. A native
  install, or the pinned Docker image `raetro/quartus:mister` (17.0.2 Build 602): prefix any
  build command with `USE_DOCKER=1` (`tools/docker_reexec.sh` documents the mounts and
  `QUARTUS_DOCKER_IMAGE`). Fitter SEEDs are tied to the exact Quartus version's netlist: the
  image is the same build as the native install, so seeds reproduce; another version would
  need a seed re-sweep.
- **Device:** Intel Cyclone V (5CSEBA6U23I7) — the DE10-Nano FPGA
- **HDL:** SystemVerilog (`.sv`) for new modules; upstream uses a mix of Verilog + VHDL
- **Simulation:** Icarus Verilog (`iverilog -g2012`) for module-level testbenches
- **HPS compiler:** ARM cross-compiler for the Cortex-A9 (or native compile on MiSTer)
- **IDE:** VS Code with `mshr-h.verilog` and `TerosHDL` extensions

---

## Feature status index

**One row per shipped or in-flight feature. The full write-up of each one — the field
report, the root cause, the measurements, what was refuted, the HW-round evidence — is in
[`docs/status_log.md`](docs/status_log.md)** (newest first, moved there verbatim on
2026-09-25 when this file had grown to 512 KB). Read the log entry before touching a
feature: most of them record a wrong theory that cost a hardware round, so it doesn't get
re-derived.

**Code comments across `dvd/`, `bench/`, `tools/` and `DVD.qsf` that say "see CLAUDE.md"
for a story or measurement usually mean that story's entry in `docs/status_log.md`**
(they were written before the move). The rules they cite, such as versioning and the spec
maximum, are still here.

Markers: ✅ = HW-confirmed · 🔧 = merged/sim-proven, HW partial · ⏳ = named open item.
`docs/` is the design note, and "gate" is the regression runner (`bench/dvd/` unless it says
otherwise; `--red` runs its mutation arms).

### Discs, navigation and menus

| Feature | Status | Detail | Gate |
|---|---|---|---|
| ★ Firmware model: disc navigation, VM, menus, transport and HUD decisions are C on a soft CPU (`dvd/fw/`); watchdog recovery (`fw_guard.sv`). Older rows naming retired RTL modules describe behaviour the C keeps | ✅ HW vs v0.12.0 (soak, library sweep, discs in the drive), MERGED PR #216–#222 | `firmware_model.md` | `run_fw_*.sh --red`, `check_fw_*_wiring.py`, `check_fw_stack.py` |
| In-fabric ISO9660/IFO navigation, largest-VTS/longest-PGC pick | ✅ | `dvd_nav.md` | `iso_reader_*_tb` |
| Disc menus: VM interpreter, HLI highlights, menu domain, VBUF hold (Phases 2–5) | ✅ | `dvd_vm.md`, `dvd_nav.md`, `dvd_menu_refinements.md` | `dvd_vm_tb`, `nav_pci_tb` |
| Boot-chain menu shortcut (the one deliberate libdvdnav deviation) | ✅ | `dvd_vm.md` | `dvd_vm_tb` [S21] |
| POST-only PGC dispatch; forced select on a new HLI | ✅ | `dvd_vm.md`, `dvd_nav.md` | `dvd_vm_tb` [S23] |
| Link-button field survives the flush (`hl_btnn`) | ✅ | `dvd_nav.md` | `run_link_button.sh`, `check_hl_btnn_wiring.py` |
| HLI window sequence (Scooby whac-a-mole) | ✅ ⏳ first-window fallback timing | `dvd_nav.md` | `run_hli_window.sh` |
| Failed menu link re-enters the menu | 🔧 ⏳ positive case (Blade Runner) | `dvd_vm.md` | `dvd_vm_tb` [S22] |
| Select during a menu transition is a no-op | ✅ | `dvd_nav.md`, `dvd_vm.md` | `run_select_noop.sh`, `check_select_noop.py` |
| Menu slideshow first slide (natural drain in every domain) | ✅ | `dvd_menu_refinements.md` §9 | `run_menudrain.sh`, `run_menu_junction.sh` |
| Quantiser matrix across flushes: soft reset on domain crossing, `es_stuff` zeros | ✅ | `quant_matrix.md` | `run_quant_matrix.sh`, `run_es_stuff.sh`, `check_es_stuff_wiring.py` |
| Soft reset keeps sync at the pins (`hard_rst` on the sync delay line) | ✅ | `quant_matrix.md` | `run_sync_integrity.sh` |
| Picbuf display-slot alias (pixelated stills) | ✅ | `dvd_menu_refinements.md` §5, `decoder_audit.md` | `motcomp_picbuf_tb` |
| Natural transition waits for audio (`aud_drain`) | ✅ | `dvd_nav.md` | `run_auddrain.sh` |
| Seek anchor: pre-flush picture untagged | ✅ | `dvd_nav.md` | `picbuf_tag_flush_tb`, `disp_sched_tb` [14e] |
| Auto mode: skip unusable PGCs, longest-duration PGC | ✅ | `dvd_nav.md`, `physical_disc.md` | `iso_reader_pgc_tb` |
| Auto mode: chapter table of the PGC it plays (issue #132, PR #134) | ✅ (HIL) | `dvd_nav.md` | `run_auto_ptt.sh` |
| Angles: `next_vobu` without `sml_agli`, SPRM3 from the VM, PRE before resolve | ✅ | `dvd_nav.md`, `track_selection.md` | `run_angle.sh`, `check_angle_wiring.py` |
| Adjacent angle blocks (count stops at the block edge) | ✅ | `dvd_nav.md` | `iso_reader_angle_tb` C |
| Seeking inside an angle block (timeline, arm, VOB_ID snap) | ✅ | `dvd_nav.md` | `iso_reader_angle_tb` D/E/G |
| Seamless-branch seek (issue #49) | ✅ | `dvd_nav.md` §2e | `run_branch_seek.sh` |
| >128-cell PGCs (8-bit cell index end to end) | ✅ | `dvd_nav.md` §2g | `seek_time_tb` T12 |
| Program order ≠ physical order (title span, notches, preview) | ✅ | `dvd_nav.md` §2f | `run_title_span.sh` |
| Time-map (TMAP) seek (issue #127) | ✅ | `dvd_nav.md` §2h | `run_tmap_seek.sh`, `check_tmap_seek_wiring.py` |
| Subpicture logical→physical map, domain gate (issue #81) | 🔧 ⏳ HW | `track_selection.md` | `run_subpic.sh`, `check_subp_map_wiring.py` |
| Audio logical→physical stream map | ✅ | `track_selection.md` | `aud_stream_map_tb` |
| Seamless-junction audio, SPU display-order window, undeclared-stream guard | ✅ | `stc_freerun.md` §12 | `run_seamless_audio.sh`, `run_spu_window.sh` |
| SPU re-send guard per cell, `hl_mask` | ✅ | `subpicture.md` | `run_spu_newcell.sh` |
| Highlight colours replace every class (flashlight) | ✅ | `subpicture.md` | `run_flashlight.sh` |
| Highlight promotion model v2 | ✅ | `dvd/nav_pci.sv` header | `nav_pci_tb` |
| 32 subtitle tracks (spec max); Subtitle button steps over declared streams (`subp_decl`) | ✅ HW, MERGED PR #152 (Naked Gun 11, MOST 19; −192 ALM) | `track_selection.md` "32 subtitle tracks" | `run_subp32.sh --red`, `check_subp32_wiring.py` |
| Forced subtitles: FSTA_DSP units shown with subtitles off (SPRM2 stream, else first declared; libdvdnav) | ✅ HW, MERGED PR #151 (BHD vs `main`) | `subpicture.md` "Forced subtitles" | `run_forced_subs.sh --red`, `check_forced_subs_wiring.py` |
| An armed in-title button with SUB OFF takes the forced route, not the user's whole stream (issue #178, Dinosaur SDH) | ✅ HW A/B vs `main` (Dinosaur SUB OFF: SDH 11/12 → 0/12), white rabbit by the maintainer; MERGED PR #192 | `subpicture.md` "An armed in-title button" | `run_forced_subs.sh --red`, `check_forced_subs_wiring.py` (3b) |
| Button-chosen subtitles raw again: the SPRM2 write-back no longer re-claims the stream (v0.10.0 drew them mapped: ¾ tall, nearest-line under Letterbox; 1.36× wide under Crop); the user's stream stays raw under an armed HLI | ✅ HW on the rig (Matrix: Letterbox ¾ → 1:1, Crop 1.36× → 1:1; fit = `main`) + maintainer's CRT look, every aspect mode; MERGED PR #193 | `crt_anamorphic.md` §9c | `run_subpic.sh --red`, `check_subp_ctx_wiring.py` |
| Player parameters: SPRM20 = disc's first allowed region, SPRM14 from output/Analog Aspect, SPRM15 with DTS (`player_regs`) | ✅ HW (HARTSWAR_169 VTS 4→3 on HDMI vs `main`), MERGED PR #154 | `dvd_vm.md` "Player parameters" | `run_player_regs.sh --red`, `check_player_regs_wiring.py` |
| Chapter skip at the title's edges: Next → POST, Prev → `prev_pgcn` (audit 7) | ✅ HW (vs libdvdnav), MERGED PR #158 | `dvd_nav.md` | `run_chap_edge.sh --red`, `check_chap_edge_wiring.py` |
| `.BUP` fallback (audit 8): fabric IFO header gate; Main mirrors unreadable IFO sectors | ✅ HW (fabric A/B vs `main`; Main mirror on a physical disc), MERGED PR #163 | `dvd_nav.md` "IFO header gate" | `run_bup.sh --red`, `main/tests` [21]–[29] |
| Library sweep vs libdvdnav found SPRM6/7 frozen + no-FP-PGC boot: both fixed (+ 0xFF still holds before a non-loop cell command) | ✅ HW, MERGED PR #169 | `nav_engine.md` §5a | `run_sprm67.sh --red` |
| Every 0xFF still holds before its cell command (the pre-VM "loop first" exception had a false MiB/Matrix premise; 40 images change) | ✅ HW A/B vs `main` (Muppets, Marley & Me, Tomb Raider; MiB unchanged) + by ear, MERGED PR #174 | `dvd_nav.md` "An indefinite still and its cell command" | `run_still_off.sh --red`, `run_sprm67.sh --red` |
| Title key on a disc with no Title menu is a no-op (audit 10b): mount-time VMGM probe, `emu.sv` key gate | ✅ HW A/B vs `main` (SPIDER-MAN_2, PANIC_ROOM; T2 positive control), MERGED PR #173 | `dvd_vm.md` "Title key on a disc with no Title menu" | `run_title_probe.sh --red`, `check_title_key_wiring.py` |
| A title cell command with buttons up runs at the displayed cell end (issue #176), angle blocks included; windows arm at their authored start; in-title menus hide expired SPU units (purple blip) | ✅ HIL suite vs `main` (10 fixed, 0 regressions) + maintainer's play-test, MERGED PR #179 | `dvd_nav.md` "A cell command with buttons up", `subpicture.md` | `run_cmd_hold.sh --red`, `run_spu_window.sh --red`, `check_cmd_hold_wiring.py`, `check_spu_title_menu_wiring.py` |
| HIL play harness + `hil_suite` regression gate (nav event FIFO `dvd/nav_trace.sv`, PR #179) | ✅ HW-proven (5 games, control arms), MERGED PR #180 | `hil_play_harness.md` | `run_nav_trace.sh --red`, `tools/hil_suite.py` |
| Save states: VM snapshot + restore (`vm_snap.sv` 0x7D, `E_SNAP`/`E_RST`), OSD `Slot` (8 + Autosave) / `Save to Slot` / `Load Slot` → `savestates/DVD/<disc id>_N.ss` (`dvd_sstate.cpp`); exact film landing, armed → cell start, title restore keeps its PGC/cell | ✅ HW (T2, Scooby-Doo 2, Mad Dog; `sstate_stress.py` 75 loads / 0 fail), MERGED PR #181 + #182 | `nav_engine.md` §8-§11h | `run_vm_snap.sh --red`, `run_vm_ab.sh --red`, `run_restore_land.sh --red`, `main/tests/run_tests.sh --red` |
| Autosave: `<id>_auto.ss` written at a mount/eject and a core switch (integration step 60), loaded by `Slot`=Autosave + `Load Slot` | ✅ HW (rig: mount swap, core exit, Load; maintainer's play-test), MERGED | `nav_engine.md` §11i | `main/tests/run_tests.sh --red` ([16]/[17]), `run_vm_snap.sh --red` |

### Transport, HUD and input

| Feature | Status | Detail | Gate |
|---|---|---|---|
| Cell seek, pause, hold-to-scrub (VOBU-snapped) | ✅ | `dvd_nav.md` §2a | `iso_reader_seek_tb`, `scrub_ctrl_tb` |
| Scrub tiers: content-rate ladder shared by DVD and linear | ✅ | `dvd_nav.md`, `transport_hud.md` | `run_scrub_tiers.sh` |
| D-pad fixed-time seek (`O[45]`), linear-file rate from PTS | ✅ | `dvd_nav.md` §2b, `vcd_svcd.md` §3a | `run_dpad_seek.sh` |
| Transport HUD + seek bar + seek-preview clock | ✅ | `transport_hud.md` | `transport_hud_tb`, `seek_bar_tb`, `seek_time_tb` |
| HUD authored for the DE window, not the raster | ✅ | `transport_hud.md` | `run_ov_geom.sh`, `check_ov_geom_wiring.py` |
| Keyboard / CEC / IR-receiver transport (`kbd_map`) | ✅ ⏳ CEC unsupported on the rig | `dvd_nav.md` | `run_kbd.sh` |
| IR / media-remote keys work unmapped (Main-side remap, `DVD_IR_REMAP`; PR #124) | ✅ | `ir_remote.md` | `main/tests/run_tests.sh`, `test_ir_integration.py`, `check_ir_remap.py` |
| Show-first Audio/Subtitle: first press shows, a press while shown steps; popup shows the effective (menu-chosen) track (PR #145) | ✅ HW (v0.9.0 smoke, 2026-10-07: T2 3/4→4/4→1/4, Naked Gun to `SUB 11/11`), MERGED PR #145 | `track_selection.md` "Show-first" | `run_track_show.sh --red`, `check_track_step_wiring.py` |
| Remote buttons: Stop, Aspect, Chapter Menu, A-B, Frame Step, Eject, Volume | ✅ | `dvd_nav.md`, `screensaver.md` | `run_frame_step.sh`, `check_frame_step_wiring.py` |
| Still off (UOP18): Play/Pause or Select ends a still with no buttons armed or pending (audit 5); a jump no longer leaves a stale still timer | ✅ HW (timed stills, Play + Select, A/B vs `main`; SEED 7), MERGED PR #159 | `dvd_nav.md` "Still off" | `run_still_off.sh --red`, `check_still_off_wiring.py`, `check_select_noop.py` |
| Frame step as a pause route; unbounded steps; clock follows the step | ✅ | `dvd_nav.md` | `run_frame_step.sh` |
| Trick play: hold FF/REW in a DVD film = 16×/40×/120×/480×, one I-frame per 250 ms (`trick_ctrl`, reader walk, `trick_es_filter`); tap = 10 s; OSD `Trick Play`; release resumes at the HUD clock's time | ✅ HW (image + drive, angles, CRT field still, edges; maintainer's hands-on), MERGED PR #206; ⚠ fit 97 % ALM, not re-swept | `trick_play.md`, `status_log.md` | `run_trick_*.sh --red`, `run_pause_still.sh --red`, `run_field_phase.sh --red`, `check_trick_wiring.py --red` |
| Screensaver, and overlays blanked with the picture | ✅ | `screensaver.md` | `run_screensaver.sh`, `check_saver_overlay_wiring.py` |
| Launch feedback: config versioning, startup OSD, idle logo | ✅ | `idle_screen.md` | — |
| MGL launch (issue #48) and the drive's slot ownership | 🔧 mostly ✅ | `mgl_launch.md` | `run_mgl.sh`, `main/tests/run_tests.sh` |

### Video and output

| Feature | Status | Detail | Gate |
|---|---|---|---|
| Single-raster analog output (N64 half-line model) | ✅ | `single_raster_analog.md` | `modeline_boot_tb` |
| SMPTE 170M / BT.470 composite sync, `FIELD1_VPOS` | ✅ ⏳ original reporters' sets | `single_raster_analog.md` §3.10–3.12 | `run_csync_field.sh`, `run_csync_pipe.sh` |
| Video Output = Auto/Interlaced/Progressive | ✅ | `field_parity.md` | `run_field_parity.sh` |
| Field-parity corrector (stable-error gate, hold arm), `VGA_F1` polarity | ✅ | `field_parity.md` | `run_field_phase.sh` |
| Strict first field (starts land on their slot; word 31) | ✅ HW, MERGED PR #170 (HIL heals 5→0) | `field_parity.md` | `run_field_phase.sh --red`, `check_field_start_wiring.py` |
| Field-coded MPEG-2 display order (`first_field_top`) | ✅ | `field_parity.md` | `run_field_order.sh`, `check_field_order_wiring.py` |
| Pause holds one field (field still) | ✅ | `field_parity.md` | `run_pause_still.sh` |
| Deinterlace = Weave/Bob/Blend (`O[51:50]`) | ✅ | `field_blend.md` | `run_field_blend.sh`, `check_field_blend_wiring.py` |
| ascal Bob resync: Bob switched on over a running 480i raster no longer stays combed on HDMI (`sys/ascal.vhd`, one line; from the HDHR core) | ✅ HW, MERGED PR #204, fit PASS; ✅ HIL A/B (control 7/8 combed, fix 8/8 bobbed); ⏳ by eye at 1080p | `field_blend.md` "ascal Bob resync" | `check_ascal_bob_resync.py --red` (in `run_field_blend.sh`) |
| Black, not the old picture at the new line stride, when a stream's width changes (`geom_stale`; SVCD film → menu was sheared and green below) | ✅ HW (48 shots, 0 green), MERGED PR #223 | `vcd_svcd.md` §3d | `run_geom_stale.sh --red`, `check_geom_stale_wiring.py --red` |
| Mode-switch re-align + switch blank; `pal_detect` hardening | ✅ | `single_raster_analog.md` §6 | `run_mode_realign.sh` |
| Mount window: a raster edge before a mount's first picture no longer re-aligns (it cut the CD-i intro card, issue #205) | ✅ HW, MERGED PR #212 | `vcd_svcd.md` §3b | `run_mode_realign.sh --red` |
| Post-seek reference re-align (issue #45) | ✅ | `seek_realign.md` | `run_seek_realign.sh` |
| Film 24p evidence gate (no flapping) | ✅ | `film_24p_plan.md` §14 | `run_film_evidence.sh` |
| Standard Convert: PAL → NTSC by speed change (`O[53]`, HDMI/scaler path and CRT; To PAL removed 2026-11-10: no display needs it) | 🔧 scaler path HIL vs v0.10.0; To NTSC on a CRT: rates, 3:2, colour and OSD confirmed on the rig; +216 ALM / +0 M10K / +3 DSP vs v0.10.0 (SEED 7); ✅ MERGED PR #191, maintainer's check on the final build (PAL→NTSC and NTSC unchanged on a CRT, passthrough back, transport); ⏳ by eye over a long session on a CRT | `standard_convert.md` | `run_std_rate.sh --red`, `run_vscale_frame.sh --red`, `run_sub_anchor.sh --red`, `run_field_phase.sh --red`, `run_p240.sh --red`, `check_std_convert_wiring.py` |
| PAL/NTSC runtime modeline | ✅ | `roadmap.md` | — |
| Native 240p/288p for SIF, 352→720 horizontal fill | ✅ ⏳ PAL 288p, long VCD | `mpeg1.md` §B.3b | `run_p240.sh`, `check_p240_wiring.py` |
| Line-21 closed captions (`cc_vbi`, pickup-paced) | ✅ | `closed_captions.md` | `cc_extract_tb`, `cc_line21_tb` |
| Line-21 caption field = entry position, `extra_field` read (framing B: 161/847 discs, issue #166) | ✅ HW by eye on a TV (I_ROBOT, CASTLE fixed; MiB, Matrix unchanged), MERGED PR #175 | `closed_captions.md` §8 | `run_cc_extract.sh --red` |
| 16:9 menu `permitted_df` overrides Analog Aspect Letterbox↔Crop (menus only) | ✅ | `crt_anamorphic.md` §12 | `run_menu_panscan.sh`, `check_menu_panscan_wiring.py` |
| Explicit Analog Aspect Letterbox/Crop on Progressive (`aa_live`; Auto/Fit unchanged); `disp_vscale` frame-path fix | ✅ HW (vs playerregs control; 0 lates; analog path via RetroTINK), MERGED PR #155 | `crt_anamorphic.md` §13, §11 | `run_prog_aspect.sh --red`, `run_vscale_frame.sh --red`, `check_prog_aspect_wiring.py` |
| Widescreen Zoom: `Aspect Ratio = Zoom` (`O[20:19]` = 3) cuts the top and bottom eighth of a 4:3 picture, so a letterboxed film fills a 16:9 display (HDMI, Progressive); off in menus and for 20 s after in-title buttons | ✅ HW over HDMI and by eye, fit PASS SEED 7 (+291 ALM), MERGED PR #230 | `wide_zoom.md` | `run_zoom.sh --red` |
| Untagged video decodes BT.601, not 709 (~60% of features); the matrix commits per picture, never inherited across sequences/MPEG-1 | ✅ HW A/B (tagged-6 null bit-identical; untagged = exact 709→601 re-encode), MERGED PR #156 | `status_log.md` "BT.601 default colour matrix" | `run_colour_matrix.sh --red`, `tools/colour_scan.py` |
| Overscan: H/V Overscan Off/1–15 % (`O[67:64]`, `O[79:76]`) shrink the picture inside a black border on the native analog raster; V Position ±7 inside it (`O[75:72]`; the H Position row, `O[71:68]`, is retired: H Offset, next row); analog rigs only; `dvd/ovs_geom.sv` table | ✅ HIL (raster-exact, overlays follow, HDMI-only inert, `hil_suite` 0 regressions) + maintainer's CRT check; ~+200 ALM, SEED 9; MERGED PR #209 | `overscan.md` | `run_ovs_geom.sh --red`, `run_hstretch.sh --red`, `run_vscale_ab.sh --red`, `check_overscan_wiring.py --red` |
| Analog H Offset: hsync moved ±7 × 2 px against the active window (`O[83:80]`; `syncgen_intf.hs_adj`, `dvd/hoff_ctl.sv`: captions compensated, PAL Right 7 overlap blanked); replaces the in-border H Position (`O[71:68]` unused) | ✅ HIL (analog pins via RetroTINK, YPbPr + RGBS (SMPTE/2H): ±14/+2 px on all 6 rasters; raster byte-identical, HDMI unmoved, `hil_suite` FAIL 0) + maintainer's CRT check; fit SEED 7 −58 ALM; MERGED PR #214 | `overscan.md` §16 | `run_hoffset.sh --red`, `run_csync_field.sh`, `check_hoffset_wiring.py --red` |
| Exact colour subcarrier for an external encoder (`vga_mode=subcarrier`, SuperStation One composite): two PLLs at 8 x Fsc, no fine lines | ✅ HW NTSC by eye, MERGED PR #225; ⏳ PAL | `status_log.md` | `run_yc_subc.sh --red` |
| Direct Video 480p (RetroTINK-4K): 31 kHz rasters sent pixel-doubled at 54 MHz (`dvd/dv_clkfwd.sv`); analog, OSD and ascal stay at 27 MHz | ✅ HW on a capture card (control fails), MERGED PR #224; ⏳ RT4K, 576p, 24p, analog | `direct_video.md` | `run_dv_clkfwd.sh --red` |
| Analog Dither: 4×4 ordered dither (inverted per vs) ahead of the I/O board's 6-bit VGA DAC (`O[8]`, Off by default; HDMI bit-exact) | ✅ HW (CRT by eye, S-Video 480i; RGB capture: staircase 1.00 → 0.50, Off = `main`), MERGED PR #161 | `single_raster_analog.md` §8 | `run_dac_dither.sh --red`, `check_dac_dither_wiring.py` |
| Dither matrix: Latin square, every line/column exact (was Bayer top bits = 2×2, line texture); PWM cores evaluated and rejected | ✅ HW (CRT by eye vs PR #161: less crosshatching, blue no worse; capture: 480i line texture 0.26 → 0.055), MERGED PR #164 | `single_raster_analog.md` §8 "The matrix" | `run_dac_dither.sh --red` |
| mem_shim tag/LRU store in M10K | ✅ | `history.md` §11 | `run_mem_shim.sh` |
| `clock_check`: every clock's intra-domain setup/hold/recovery/removal at all four corners (`fmax_check` reads summaries that mix in crossings); `clk_hdmi`'s −2.5 ns is stock `ascal` | ✅ MERGED PR #167; v0.9.0 fit PASS | `timing.md` | `clock_check.py --selftest` |
| clk_mem closes 90 MHz: victim invalidate deferred a cycle (82.2 → 93.2 worst corner, SEED 9); `fmax_check` WARNs on clk_mem | ✅ sim cycle-exact; HW smoke = `main` (THE_OFFICE Prog: same 1 late, 0 drops); MERGED PR #157 | `status_log.md` "clk_mem timing" | `run_mem_shim.sh --red` (LOCKSTEP arm) |
| clk_mem retime: speculative pop off the stage-A verdict + `mem_req_prefetch` on the request FIFO's read side (7/7 seeds clear 90, ≥ 94.2; SEED 17); `fmax_check` now FAILs clk_mem < 90 | ✅ sim cycle-exact + HW A/B = `main` (HIL); MERGED PR #171 | `status_log.md` "clk_mem retime" | `run_mem_shim.sh --red`, `run_mem_prefetch.sh --red` |
| Logic reclaim (AC-3, nav/VM, reader ×2; debug overlay retired) | ✅ (D HW-confirmed 2026-09-26) | `logic_reclaim.md` §8 | `bench/ac3` suites, `run_reader_regress.sh` |
| Logic reclaim E: VM GPRMs in an M10K (−1,129 ALUTs) | ✅ | `logic_reclaim.md` §9 | `run_gprm_ram.sh`, `check_gprm_ram.py` |
| Logic reclaim F: `mult22x16` as one DSP; the AC-3 IMDCT as audio-engine op 25 (`imdct_512` retired; PCM bit-identical): −2,702 ALUTs, M10K 533→520, DSP 91→84 | ✅ HW (`hil_suite` 17/17 = control, every audio format); MERGED PR #182; ⏳ by ear | `logic_reclaim.md` §11, `imdct_engine.md` | `run_idct_mult.sh --red`, `run_imdct_eng.sh --red`, `run_ac3_ab.sh`, `run_ac3.sh --red` |
| Lean decoder FIFOs: `xfifo_sc`'s `dout` holds, the fwft readers use it as a stage (control outputs cycle-identical): −1,825 ALM, M10K unchanged | ✅ HW vs `main` (0 lates on the census discs, `hil_suite` 0 regressions); fit PASS SEED 7; MERGED PR #228 | `logic_reclaim.md` §12 | `run_lean_fifo.sh --red` |
| DVD VM as microcode (`nav_seq` running `dvd/nav/vm.uasm`, §10b pilot): `dvd_vm` −498 ALM in the core, +4 M10K; transaction-equal to the old FSM (kept as `bench/dvd/ref/dvd_vm_hw.sv`); offline libdvdnav diff | ✅ HW (`nav_diff` = control + maintainer's hand check, 2026-10-08), MERGED PR #168 | `nav_engine.md` | `run_vm_ab.sh --red`, `run_gprm_ram.sh --red`, `tools/nav_offline.py` |
| Decode pacing × output mode: Progressive lates = display re-read contention; `dec_duty` telemetry (PR #137) | ✅ fixed by F1 + F2 (whole census 0; §6c resolved) | `decode_pacing.md` | `run_telem.sh`, `check_decode_duty_wiring.py` |
| F1: no OSD display reads (8 → 6 words per MB-line, bit-exact; Prog lates ROGER 9.2→3.8, Office 8.2→1.0, Thayer 7.3→0.1; PR #138) | ✅ HW-measured | `decode_pacing.md` §7 | `run_osd_read.sh`, `check_osd_read_wiring.py` |
| Per-picture decode-time instrument: telemetry words 21–24 (`pic_max`, `pic_n`, `pic_over`); settled §6c, F4 not justified; PR #140 | ✅ HW data | `decode_pacing.md` §7 "Instrument" | `run_telem.sh` (M5–M8), `check_decode_duty_wiring.py` |
| F2: chroma row reuse (6 → 3 words per MB-line on Progressive, bit-exact; Prog lates ROGER 3.6→0, Office 1.0→0; PR #139) | ✅ HW-measured | `decode_pacing.md` §7 F2 | `run_chroma_reuse.sh`, `check_chroma_reuse_wiring.py` |
| Chroma rows: the upstream lower-row offset fix (±1 row / same-field ±1), reuse cache banked by row parity (Interlaced 4 → 3 words) | ✅ HW-measured, accepted: 1 late per ROGER playthrough at one spot on Prog; Office/Thayer 0 (✅ MERGED PR #142) | `decode_pacing.md` §7 "F2 follow-up" | `run_chroma_reuse.sh` [4] (`+rowref`), `check_chroma_reuse_wiring.py` |

### Audio and A/V sync

| Feature | Status | Detail | Gate |
|---|---|---|---|
| In-fabric AC-3 (acmod 1–7) + LPCM decode | ✅ | `fabric_audio.md`, `ac3_decoder_architecture.md` | `bench/ac3/*`, `dvd_audio_decode_tb` |
| MP2 + MPEG-1 video | ✅ | `mpeg1.md` | `run_mp2.sh` |
| Free-running STC + PTS-scheduled display (PR #63) | ✅ | `stc_freerun.md` | `run_stc_freerun.sh`, `run_pts_assoc.sh`, `disp_sched_tb` |
| A/V Sync toggle (`O[13]`, diagnostic arm) | ✅ | `fabric_audio.md` | — |
| Audio-track switch realign + output de-click | ✅ ⏳ MiB menu loop burst | `fabric_audio.md` | `run_aud_switch.sh` |
| AC-3 reframer (whole-frame drops) | ✅ | `fabric_audio.md` | `ac3_reframer_tb` |
| IEC 61937 passthrough: optical and HDMI, lock-flap fix | ✅ | `iec61937.md`, `hdmi_bitstream.md` | `run_hdmi_bitstream.sh` |
| Optical passthrough follows the HDMI post-reset hold | ✅ | `iec61937.md` | `check_spdif_bs_hold_wiring.py` |
| HDMI passthrough teardown (ADV7513 back to PCM) | ✅ | `hdmi_bitstream.md` §5a | `run_passthru_pcm.sh`, `main/tests` |
| Audio Off silences Passthru too (`pass_mode = pass_sel & aud_on`; SPRM15 keeps the selection; `af_bs_session` gated so Main releases the ADV7513), issue #197; manual: MiSTer volume cannot reach a bitstream, nor optical in Passthru (issue #196) | ✅ MERGED PR #200; HIL A/B on the HDMI wire: control keeps sending bursts at Audio Off, fix = digital silence (`tools/iec61937_check.py`); ⏳ reporter | `hdmi_bitstream.md` §7, `status_log.md` | `check_audio_off_wiring.py --red` (in `run_hdmi_bitstream.sh`), `check_player_regs_wiring.py --red` |
| DTS decoded to PCM for an HDMI sink that lists AC-3 only (`cfg[15]` from the Main's EDID scan → `aud_route .dts_dec`; optical gets the PCM too, by user decision; force mode unchanged), issue #201 | ✅ MERGED PR #202; fit PASS SEED 7 (+56 ALM / +0 M10K / +0 DSP); ✅ HW A/B by ear (Insignia TV, AC-3-only EDID: DTS silent → plays; receiver on .236: DTS still bitstreamed); ⏳ the reporter. The SuperStation One failure was the `mcp_en` guard (next row) | `hdmi_bitstream.md` §8 | `run_passthru_pcm.sh --red`, `check_dts_sink_wiring.py --red`, `main/tests/run_tests.sh --red` |
| HDMI passthrough on MCP23009 boards (SuperStation One): `sys_top`'s `mcp_en` guard removed; the I2S DAC reads the PCM serializer | ✅ HW, MERGED PR #203, fit PASS; ✅ HW A/B by ear (SuperStation → receiver: control decoder off, fix Dolby Digital ×2); ✅ DE10-Nano regression (.236, Hagibis); ✅ with #201 into the AC-3-only TV: AC-3 bitstream + DTS→PCM both play | `hdmi_bitstream.md` §9 | `check_hdmi_bs_dac_wiring.py --red` (in `run_hdmi_bitstream.sh`) |
| Mid-play load: full flush trio + decoder soft reset | ✅ | `av_sync.md` | `flush_ctl_tb` |
| CSS-encrypted detect/warn/mute, density bucket (issue #59) | ✅ | `fabric_audio.md` | `run_css.sh` |
| Non-seamless cell-join audio: in-band re-time (no display-time flush), seamless stamp, second-field PTS (PR #141) | ✅ | `nonseamless_audio.md` | `run_aud_retime.sh --red`, `run_pts_assoc.sh`, `check_aud_rephase_wiring.py` |
| In-fabric DTS core decode (stereo, `Decode PCM`): the shared audio engine, codebooks in three FIFOs' power-up contents copied to DDR3 (`ram2`) | ✅ HW (T2's DTS track plays, 0.922 correlation with its AC-3 track; clean by ear on T2); ✅ MERGED (P0/P1 PR #148, P2/P3 PR #149); ⏳ by ear on more DTS discs | `dts_decoder.md` "P2 + P3 result" | `run_dts_dec.sh --red`, `run_cb_copy.sh --red`, `run_dts_seq.sh --red`, `run_dts.sh --red`, `check_dts_wiring.py` |
| AC-3 parse on the shared audio engine (scenario E): the DTS engine running a second program | ✅ W1 wired in (`dvd/audio_engine.sv` replaces `ac3_front`): bit-identical block for block on 30 streams; in core −290 ALM for the front end; AC-3 audible and clean by ear on the rig; ✅ MERGED (PR #149) | `ac3_engine.md` | `run_ac3_ab.sh`, `run_ac3.sh --red`, `run_ac3_seq.sh --red`, `tools/test_ac3_isa.py` |
| MP2 on the shared audio engine (the rest of scenario E): `mp2_decode`'s work as a third program | ✅ HW (VCD + 2 DVD MP2 tracks, correlation ≥ 0.9986 with `mp2_decode`; by ear every codec, no issues); −825 ALM by entity; ✅ MERGED (PR #150) | `mp2_engine.md` | `run_mp2_eng.sh --red`, `run_mp2_ab.sh --red`, `run_mp2_model.sh`, `tools/test_mp2_isa.py`, `run_mp2.sh`, `run_vcd.sh` |
| Every DVD-Video LPCM form (48/96 kHz, 16/20/24-bit, 1–8 ch downmixed; 96k native on `hdmi_audio_96k`); AC-3 1+1 dual mono | ✅ HW (captured A/B vs `main`; receiver: PCM 96 kHz, DD passthrough fine on a 96k link), MERGED PR #162 | `lpcm_full.md` | `run_lpcm_full.sh --red`, `check_lpcm_wiring.py`, `ac3_dualmono.py --check` |
| Dynamic Range = Normal/Full/Night (`O[62:61]`): AC-3 DRC as authored / off / squared (capped at ×15.75); DTS DYNF counted, telemetry word 26 [3]/[4] (issue #189) | ✅ HW capture A/B vs `main` (Normal = `main`; Night doubles the dB, slope 1.001) + by ear (no gap on a live switch; Night lifts quiet sections); fit +67 ALM / +0 M10K / +0 DSP, timing PASS; MERGED PR #199 | `status_log.md` "Dynamic Range", `imdct_engine.md` | `run_drc_mode.sh --red`, `run_imdct_eng.sh --red`, `run_dts.sh` V20, `check_drc_wiring.py` |
| Pause no longer loses audio: the AC-3/engine stall watchdog is held while paused (it dumped ~1 frame per 0.65 s, so audio resumed early) | ✅ HW A/B (10 s pause: +525 ms → +7 ms vs `main`), MERGED PR #172 | `status_log.md` "Pause loses audio" | `run_pause_wdog.sh --red` |
| Hard flush resets the audio reframers and realigns the demux: no stale PTS (~1.2 s hold, ~2.5 s silence) after a backward jump, no stray-sync click at the landing; pre-existing, not a regression | ✅ HW (0/68 vs 7/78), MERGED PR #143 | `dvd_nav.md` §2h "The stale audio PTS" | `run_seek_rf_pts.sh --red`, `check_rf_flush_wiring.py` |

### Formats and physical media (mostly the custom Main, `main/`)

| Feature | Status | Detail | Gate |
|---|---|---|---|
| Physical DVD + CSS (libdvdcss) in `MiSTer_DVDcss` | ✅ | `physical_disc.md` | `main/tests/run_tests.sh` |
| Title key per VOB start; one key per title set; heal (issue #122) | ✅ on the rig | `physical_disc.md` | `main/tests/run_tests.sh --red` |
| VOB table sized to the spec (issue #112) | ✅ | `physical_disc.md` | `main/tests` |
| A raw (IFO) read stops at the next VOB start: read-ahead burst no longer hands a VOB's head out scrambled (issue #147) | ✅ HW (Horrible Bosses: v0.8.0 CSS ENCRYPTED, fix clean), MERGED PR #153 | `status_log.md` | `main/tests/run_tests.sh --red` ([20]/[20b]) |
| Read-ahead ring; full read windows at VOB ends; eject EBUSY | ✅ ⏳ audio underrun is phase 3 | `physical_disc.md` | `main/tests` |
| Plain `.iso` behind the ring: rides out a share's stall (20 s CIFS drop: 0 lates vs 13.5 s frozen), plays from a read-only share; jump latency fixed (kernel read-ahead off, worker on CPU 0); a jump past a full ring's head no longer deadlocks | ✅ HIL A/B on the rig, MERGED PR #184 + #186 + #187 | `physical_disc.md` "A plain .iso behind the ring" | `main/tests/run_tests.sh --red` ([30]-[36]) |
| Drive compatibility: udev's tray lock released every scan (drive button works on drives that can't report eject requests), SG_IO eject fallback, drive identity line (PR #177) | ✅ MERGED PR #177; HW A/B on two rigs vs v0.9.1 Main + reporter confirmed (slot-loading IDE drive, USB adapter) | `physical_disc.md` "Drive compatibility" | `main/tests/run_tests.sh --red` ([15]/[16]) |
| Stock Main base `fed03e5` (2026-11-14; was `7317947`): the newer `MiSTer.ini` options (`fb_terminal=2` …), issue #198; last commit before upstream's core-dispatch refactor | 🔧 builds, `main/tests --red` green; HIL: MGL, playback, bitstream, save states, physical disc + CSS (TFA) OK; ⏳ IR | `physical_disc.md` "The stock Main base" | `main/tests/run_tests.sh --red`, `check_ir_remap.py --require-stock` |
| VCD/SVCD from `.bin`, and from a physical disc | ✅ | `vcd_svcd.md`, `physical_disc.md` | `run_vcd.sh`, `main/tests` |
| VCD/SVCD as a player: PBC menus, stills, entry points, 2 audio streams × stereo/left/right, OGT/CVD subtitles, `SEARCH.DAT` clock, Auto Pause, FF/REW at speed, in the firmware (`rd_vcd.h`, `pbc.h`, `pbsub.h`, `dvd/cd_sub.sv`) | ✅ HW from images (all of it) and a physical VCD (menu, seeks, FF), audio CD unchanged; fit PASS SEED 7 (83 % ALM); ⏳ a real disc with subtitles; MERGED PR #223 | `vcd_svcd.md` §3d, §3e, `firmware_model.md` §4s | `run_vcd_fw.sh --red`, `run_vcd_player.sh --red`, `run_vcd_trick.sh --red`, `run_vcd_sub.sh --red`, `run_item.sh --red`, `check_vcd_wiring.py --red` |
| DVD-VR recorder discs (UDF + `VR_MANGR.IFO` in Main, served as a flat stream behind the read-ahead ring); provisional clock anchor on the first I after a flush (`dvd/prov_scan.sv`: seek audio was +190..+440 ms late on per-picture-PTS streams) | ✅ MERGED PR #213 (SEED 7); ✅ real −RW recorder disc (Sparable UDF); ✅ HIL 2026-12-21: joins, 480↔240 modes, captions, seek A/V −9..+7 ms, DVD = `main`, `hil_suite` 0 regressions; ✅ D2 in the drive = image, TFA control = `main`, by ear; HUD clock on mixed-mode discs → VR timeline (next row) | `dvd_vr.md` | `main/tests/run_tests.sh --red`, `tools/check_vr_oracles.py`, `run_prov_scan.sh --red`, `check_prov_scan_wiring.py` |
| VR timeline: track table v2 (`cdda_toc` 1024 entries + per-recording rate): DVD-VR per-recording clock/bar, Next/Prev at recordings + chapter marks, HUD counts titles (`TT n/N`) and pops `TITLE n/N` per new recording; VCD multi-track stops (`TR`); exact flat `.mpg`/`.VOB` total from PTS (step 72) | ✅ MERGED PR #215; sim + host + real IFOs; rebased on PR #214, fit PASS SEED 7 (41,451 ALM, 528 M10K); ✅ HIL 2026-12-23 vs `main` (D2/D3, SVCD `.cue`, `.mpg`, `hil_suite` 0 regressions, audio CD) | `dvd_vr.md` §8, `vcd_svcd.md` §3c | `run_lin_toc.sh --red`, `check_lin_toc_wiring.py --red`, `main/tests/run_tests.sh --red` |
| Physical CD-i Digital Video discs (issue #205): label + sampled-MPEG probe, film starts past the player program; drive-busy handling (`DRIVE BUSY` via EXT_BUS 0x7E, NOT READY hold, unseen swap, blank-sector respin) | ✅ HW (CD-R of HFRO), MERGED PR #212; ⏳ reporter's Top Gun | `vcd_svcd.md` §3b, `status_log.md` | `main/tests/run_tests.sh --red`, `run_drive_busy.sh --red` |
| Linear-stream junction: a `0xB9` parks the demux, the old stream drains, aud+seek flush (no load flush), next stream starts cold (CD-i Digital Video intro→movie PTS restart, issue #188); MP2 release waits for the engine's rate; `.cue` `CDI/2352` | ✅ HW on the rig (both HFRO discs; VCD/SVCD/DVD = `main`), MERGED PR #195; ⏳ reporter's disc | `vcd_svcd.md` §3b | `run_lin_junction.sh --red`, `check_lin_junction_wiring.py`, `main/tests` |
| WAV / CD-DA raw PCM; physical audio CD | ✅ | `cdda.md` | `run_wav.sh`, `cdda_toc_tb` |
| Audio CD names on screen: title / artist / album above the status line, from CD-Text, the `.cue`, a user file or an opt-in MusicBrainz lookup (`CD Lookup`, `O[86]`, Off); text on ioctl 249 into `toc_store` entries 128+ | ✅ HW (CD-Text from a burned CD-R, 4 CDs by lookup, `.cue`, 480i/480p, `hil_suite` 0 regressions), MERGED PR #227 | `cdda.md` "Names on screen" | `run_cdtext.sh --red`, `main/tests/run_tests.sh --red`, `tools/test_cd_lookup.py` |
| `.cue` sheets (audio CD and VCD) | ✅ | `cdda.md` | `main/tests/run_tests.sh --red` |
| `.chd` images: DVD, audio CD, VCD/SVCD/CD-i, through `libchdr` (not CSS-decrypted, no DVD-VR) | ✅ HW vs the originals (DVD zstd/LZMA 0 lates, audio CD, SVCD, save states), MERGED PR #229 | `cdda.md` "`.chd` images" | `main/tests/run_tests.sh --red` (`chd-*`) |
| Drive region tool (`set_dvd_region.sh`) | ✅ ⏳ RPC-1 arm | `physical_disc.md` | `tools/test_set_dvd_region.py` |
| Support bundle: `dvd_report.py` + the Audio+Subtitle chord | ✅ | `bug_reports.md`, `support_bundle_hps.md` | `main/tests` |
| `Load Video` row names what is mounted (stock `2dd3662` left it blank for the drive, `.iso`, `.cue`): file name, or disc icon + volume label | ✅ HW (maintainer: drive, `.iso`, `.VOB`, audio CD, eject), MERGED PR #207 | `main/integration/INTEGRATION.md` "Steps 63-65" | `main/tests/run_tests.sh --red` |

### Known gaps

- ❌ HD output (720p/1080p): fixed 27 MHz SD dot clock.
- ⏳ Audio dead until a reboot after ~25 core loads in one boot, v0.10.0 too (`dts_ok` 0, cause unknown; `standard_convert.md`). `dts_ok` 0 voids a HIL run.
- ❌ Parental control.
- ⏳ 3rd-ed. audit tail (1–8 and 10b shipped): `docs/roadmap.md` "2026-10-01 spec-audit".
- ⚠ `lates` counts one per refresh while a PGC still is held, so boot/menu windows
  over-report (`docs/decode_pacing.md` §2c). Real lates are 0 on the census set since F1 +
  F2, bar one accepted ROGER late on Progressive from PR #142 (F3 is its structural fix).

`docs/roadmap.md` is the canonical "what's next".

---

## Cross-cutting lessons (apply to every change)

Each of these cost at least one hardware round. The story is in `docs/status_log.md`.

- **A new RTL input floats Z in every bench that doesn't connect it**, and `!=` against X
  passes silently. Sweep the tie-offs and score with `!==`. **A new `dvd/*.sv` is invisible
  to Quartus and to `tools/lint_undriven.sh` until `DVD.qsf` names it.**
- **`dvd/emu.sv` has no bench.** Any seam between modules there is gated by a
  `tools/check_*_wiring.py` that reads the connection out of the file. `strip_comments()` is
  mandatory, because comments quote the pre-fix code. A module bench is handed the value and
  cannot see a wrong wire.
- **Quartus 17 can miscompile silently:** `N'(expr)` size casts and recently added
  `function`s. When sim says correct and silicon says broken, A/B against an older build of
  our own. After any edit near a memory's write sites, grep `DVD.map.rpt` for its
  "Inferred altsyncram" line. It also rejects default port values (error 10231), and a
  module parameter named `INIT_FILE` leaks into the module's OTHER inferred RAMs. It ignores a power-up
  value on an ANSI `output reg x = 1'b0`: a set-only flag becomes a constant 1
  (`tools/check_port_init.py`).
- **Benches:** `$fatal`, not `$finish` (vvp exits 0 otherwise); runners require the PASS
  marker; assert against the *consumer's* contract, not the producer's belief; every claim
  gets a mutation that must fail *exactly* its own arm. Don't run many `--red` gates at once:
  runners `timeout` their mutants, and under load a cut-off run drops its last arms' FAILs
  (2026-10-27: a false `run_cmd_hold` regression, bisected for nothing).
- **An instrument derived from its subject reports health when the subject is absent.**
  Prefer counters that can say "nothing real happened".
- **A disc field is a claim an authoring tool wrote, not a measurement**
  (`progressive_frame`, IFO channel counts, declared tables). Measure the bitstream, and
  sweep the library (`$DVD_ISO_DIR`) before sizing or scoping, including every VTS/PGC and
  not just the default one.
- **`user_io_poll()` is the core's data pump.** Blocking I/O there is a video artefact.
  Never raise `InfoMessage` while `mgl_get()->done == 0`.
- **One-cycle pulses ANDed with a level that settles later never fire.** Latch the event.
- **Derive a predicate from what it selects, not from the case it was written for**
  (`~keep_vbuf` vs a domain crossing; a menu context vs a menu domain).
- **Telemetry that says rates and cadence are right says nothing about the picture.** A new
  raster or output path also needs Main's reported resolution and a look at the output
  (Standard Convert's 480i shipped with DE high through vsync, 2026-11-09).
- **HIL:** run the control arm (old build) first; ssh latency is part of the instrument;
  one behavioural change per flash; a build is not testable until its artefact is on the
  board. See `.claude/skills/hil-testing/`.
- **`watchdog_rst` is active-LOW** (high = healthy, a one-cycle low = expired). Check
  the polarity before concluding a decoder is hanging.
- **Stale premises in comments ship bugs.** When a feature changes what a mechanism
  guards, re-read the comments that justified the old behaviour.

---

## Architecture in brief

- **Video:** SD card sectors → `dvd/dvd_iso_reader.sv` (ISO/IFO nav, raw CD deblock, WAV) →
  `ps_stream_fifo` → `dvd/ps_demux.sv` (PS/PES, MPEG-1 packs, raw-ES passthrough) →
  upstream `rtl/mpeg2` decoder (fork-edited, marked `DVD-FORK`) → DDR3 via
  `dvd/mem_shim_burst.sv` → `resample_addrgen` / mixer → one raster that serves HDMI (via
  ascal) and the analog pins.
- **Audio:** `ps_demux` → reframers → `dvd/audio_ring.sv` (backpressure with a drain
  watchdog) → `dvd/dvd_audio_decode.sv` (AC-3, LPCM, MP2 in fabric) → `AUDIO_L/R`, or
  `iec61937_wrap` for passthrough. **There is no HPS audio daemon** (`hps/` is retired).
- **Clock:** a free-running 90 kHz STC (`dvd/disp_sched.sv`) off the same crystal as the
  raster and the audio NCO; video and audio are presented at their PTS.
- **HPS side:** the custom Main `MiSTer_DVDcss` (`main/`) provides physical discs, CSS
  (libdvdcss), CD-DA, `.cue`, read-ahead, telemetry and the support bundle. The core
  still plays decrypted `.iso`/`.VOB`/`.mpg`/`.bin`/`.wav` on stock Main.
- **HIL:** a real MiSTer is reachable. Use `.claude/skills/hil-testing/` rather than asking
  the maintainer to test (`docs/hil_harness.md`).
- **Bug reports:** sparse-sector nav bundles from `tools/dvd_report.py`, never payload. Its
  `audit()` must never be relaxed to accept VOB content (`docs/bug_reports.md`).
- **Test ISOs:** `$DVD_ISO_DIR` (decrypted rips); never hardcode a local path.

## VS Code Settings

`.vscode/settings.json` (iverilog `-g2012` linting, file associations). Recommended extensions:
`mshr-h.verilog`, `teros-technology.teroshdl`, `ms-vscode.cpptools`, `eamodio.gitlens`.

---

## Simulation Quick Reference

```bash
# One module (most gates are a bench/dvd/run_*.sh that does this, plus --red mutation arms)
iverilog -g2012 -o bench/dvd/ps_demux_sim dvd/ps_demux.sv bench/dvd/ps_demux_tb.sv
vvp bench/dvd/ps_demux_sim

# Refactoring dvd/dvd_iso_reader.sv? Prove it bit-identical: baseline from a worktree of
# main, then compare (traces every kept port of all 41 reader benches; docs/logic_reclaim.md §8)
bench/dvd/run_reader_regress.sh --baseline <dir-from-a-main-worktree-run>

# Full Quartus compile (from project root). The Quartus revision is `DVD`,
# so the output is output_files/DVD.sof
quartus_sh --flow compile DVD
```

---

## Building a MiSTer-loadable core (`.sof` → `.rbf`)

**Use `./build_release.sh` — do not call `quartus_cpf` bare.** MiSTer's HPS FPGA
loader requires a **compressed** Raw Binary File. A plain
`quartus_cpf -c x.sof x.rbf` produces an **uncompressed** bitstream (~7 MB) that
silently fails to configure the FPGA: the core "loads" but gives **no video on
either HDMI or the analog board** (no signal at all, not garbled — a dead
giveaway for a bad pack). A correct compressed `.rbf` for this device is
*4.2 MB**.

```bash
./build_release.sh                 # pack existing .sof -> releases/<name>_<date>.rbf
./build_release.sh --compile       # run the full Quartus compile first, then pack
./build_release.sh --name DVD_foo  # override the release base name
```

**★ Builds name themselves (`--name` is now optional).** A dev build's name defaults to
the `dev-<slug>` in `` `CORE_VERSION `` — `dev-seekrealign` gives
`releases/DVD_seekrealign_<date>_<time>.rbf` — so the OSD line, the `.rbf` and the zip all
name the same thing without anyone remembering a flag. (This replaces the old "always pass
`--name`" rule and the meaningless `DVD_ps_demux` default it existed to work around.) Pass
`--name` only to override.

The script always passes `-o bitstream_compression=on` and warns if the output
exceeds ~4 MB. Copy the resulting `releases/*.rbf` to the SD card to load it.

### Versioning and publishing releases

The rules, in brief. The reasoning, the measurements behind the limits, and the retired rules
(and why they must not come back) are in **[`docs/versioning.md`](docs/versioning.md)**: read it
before changing anything here or in `build_release.sh`'s version gate.

- **`` `CORE_VERSION `` (`dvd/emu.sv`) is shown in the OSD as `` `CORE_VERSION` `BUILD_DATE` ``.**
  A bare semver lives in **exactly one commit per release**: the release commit.
- **★ Set `dev-<slug>` as the FIRST commit of every feature branch, named after the feature.
  Mandatory.** Nothing resets `` `CORE_VERSION `` after a merge or a release (both resets
  retired 2026-09-08, by user decision), so `main` carries whatever the last merge or release
  left. `build_release.sh` refuses a bare semver on a dev build and a `dev-` string on a
  `--release` build, and warns when the slug does not resemble the branch name.
  ⛔ Never reinstate the retired "bump to the speculated next semver" rule.
- **The string:** ≤ 18 characters (the About screen truncates at 30), and no `,` `;` `"`
  (`CONF_STR` parsing silently truncates at them).
- **How far to bump** (by user decision, 2026-08-31): **patch** = fixes, docs, internal
  rework; **minor** = any new user-visible capability (a format, an output path, an OSD
  option, content that used to be broken now working); **major** reserved. Judge against the
  WHOLE unreleased delta on `main`.
- **The saved-settings `"v,N;"` config version is a separate counter:** bump it only on an
  incompatible `O[..]` relayout (`docs/idle_screen.md`).
- **`BUILD_DATE`** (`yymmdd`, per compile, generated in UTC inside the Quartus container):
  never extend it with a time or a SHA. A second same-day build sent to testers appends a
  digit to the slug (`dev-seekrealign2`).
- **⚠ Both are inside `CONF_STR`, so inside the netlist:** changing either re-rolls the pinned
  fitter `SEED`. `` `CORE_VERSION `` changes once per branch, never per commit, and neither is
  ever derived from a git SHA, a branch name or a timestamp.
- **Publishing:** `.claude/skills/release/SKILL.md` is the single source of truth (tag
  format, assets, draft → smoke test → publish).

### Sending a build to testers

Pre-release builds go to testers directly (Discord), not as GitHub releases:

```bash
USE_DOCKER=1 ./build_release.sh --compile     # --name defaults to the dev-<slug>
USE_DOCKER=1 ./main/build_main.sh             # only if the Main also changed
./tools/package_release.sh                    # -> MiSTer_DVD_dev-<slug>_<date>.zip
```

The OSD line, the `.rbf` name, the zip and the `dvd_report` manifest all carry the same slug
and date. `main/build_main.sh` writes `MiSTer_DVDcss.json` beside the binary: commit, branch,
a **dirty flag with the file list** (the load-bearing field), and the sha256, whose first 8
hex are the `MiSTer_DVDcss_hil_<...>` name `tools/mister.py` deploys under. Each `.rbf` has
an `.rbf.json` with its commit, seed and timing. Full table and details: `docs/versioning.md`.

> **Always build after completing a requested feature.** When an RTL/feature change is
> finished (committed, PR opened), run `./build_release.sh --compile` to produce a fresh
> loadable `.rbf` so it's ready to flash and HW-test — don't leave the user to trigger the
> build. (Long-running Quartus compile: kick it off in the background and report the result.)

**Timing note:** this baseline does not formally close timing — large negative
slack appears on Altera PLL-reconfig / HPS-bridge paths (`~PLL_OUTPUT_COUNTER|divclk`,
`h2f_*`, `pll_audio`). These are infrastructure paths every MiSTer core reports
and are shared with the known-working `releases/*.rbf`; they are not the
functional video datapath. Validate empirically (does video play?), not by
chasing TimeQuest to zero.

---

## References

See `docs/references.md` for full list. Key links:
- Upstream repo: https://github.com/mrchrisster/MiSTer_MPEG2
- MiSTer Template: https://github.com/MiSTer-devel/Template_MiSTer
- MiSTer hps_io docs: https://mister-devel.github.io/MkDocs_MiSTer/developer/hps_io/
- libdvdcss API: https://www.videolan.org/developers/libdvdcss/doc/html/dvdcss_8h.html
- MiSTer forum DVD thread: https://misterfpga.org/viewtopic.php?t=2146

Audio (in-fabric AC-3 + LPCM): `docs/fabric_audio.md`. The AC-3 decoder (`dvd/ac3/*`,
ported from the now-archived `MiSTer_AC3` repo) has its own scope/verification/decisions
reference in `docs/ac3_decoder.md` and module/interface/fixed-point contract in
`docs/ac3_decoder_architecture.md`.


## Source control

**This repository is PUBLIC.** Everything pushed — code, comments, docs, commit messages,
PR titles and descriptions — is visible to anyone, permanently, and is not meaningfully
undone by a later commit. The publishing rules below exist because of that, and they
override the default instinct to push early and open a PR as soon as a branch exists.

- **Never commit directly to `main`.** If `main` is checked out when a feature is requested, automatically create a feature branch (e.g. `feature/<short-description>`) before writing any code.
- **Set `` `CORE_VERSION `` to `dev-<slug>` in that branch's FIRST commit** (`dvd/emu.sv`),
  named after the feature. Nothing resets it any more, so `main` carries the last feature's
  slug or the last release's semver — and after a release `build_release.sh` will REFUSE to
  build until the branch sets its own slug. Details and the reasoning: "Versioning and
  publishing releases".
- **Never push a branch or open a PR until explicitly asked to.** Work locally and commit
  freely; a feature branch is a private workspace until its author decides otherwise.
  Experimental and dead-end branches must not reach the public remote at all. Do not
  "helpfully" push at the end of a task, and do not treat finishing the work, a green
  build, or a passing test as permission. Say the branch is ready and stop.
- **If asked to merge a branch that has not been published, do the missing steps first**,
  in order: push the branch, open the PR, then merge it. A merge request is authorisation
  to publish that branch; it is not retroactive authorisation for anything else.
- Use PRs to merge feature branches into `main`.
- Commit often — after each logical, self-contained change (not just at the end of a task).
- Write clear, descriptive commit messages that explain *what* changed and *why*.

### ★ Never publish personal or workstation-specific information

Applies to **everything that lands in the repository or on the remote**: RTL, scripts,
docs, `.gitignore`, commit messages, and PR text alike.

Never write:

- **Absolute paths from a development machine** — `/home/<user>/...`, `C:\Users\...`,
  `/Users/...`, or any path that only resolves on one workstation.
- **Host, user, or account identifiers** — usernames, hostnames, e-mail addresses,
  self-hosted service URLs, VPN or LAN addresses, SMB/NFS share names, serial numbers.
- **Private infrastructure detail** — internal repo URLs, CI endpoints, home-network
  layout, or anything describing where a machine sits rather than how the code works.

Write instead:

- **Paths relative to the repository root** — `tools/css_scan.py`, `docs/dvd_nav.md`,
  `bench/dvd/test_vobs/`. Scripts resolve their own location rather than assuming a cwd
  (see `build_release.sh` and `tools/seed_sweep.sh` for the pattern).
- **Environment variables with generic fallbacks** for anything outside the repository —
  disc images, external checkouts, capture files. `${DVD_ISO_DIR:-~/dvd-isos}`, not one
  person's library path. Document the variable; do not hardcode a default that only works
  on one machine.
- **Generic placeholders** in examples — `/dev/sr0`, `<disc>.iso`, `<user>/<repo>`.

Two failure modes worth naming, because both happened here:

1. A hardcoded `cd` to one developer's checkout in `tools/seed_sweep.sh` made the script
   fail immediately for everyone else — a functional break, not cosmetic, and it sat in
   the one script a contributor reaches for when a fit comes in marginal.
2. Absolute media paths spread into ten files as *documentation*, where they read as
   authoritative and quietly told every reader to look somewhere that does not exist.

When a real local path is genuinely needed to reproduce a past result, describe it
generically ("the local ISO library") rather than reproducing it.

### Opening a PR after every feature branch

**Only when explicitly asked** (see the rule above — finishing the work is not a cue).
Push the branch first, then open the PR. The remote is **GitHub** — use the `gh` CLI
(authenticated):

```bash
gh pr create --title "<title>" --base main --head <branch> --body-file /tmp/pr_body.md
```

Include a short summary and a markdown test plan checklist in the body. Present the
returned PR URL to the user. Write the body to a file rather than passing `--body` inline —
long markdown with backticks and checklists does not survive shell quoting reliably.

### Merging a PR

```bash
gh pr merge <number> --merge        # or --squash / --rebase
```

**⛔ Do NOT open a follow-up commit or PR to reset `` `CORE_VERSION `` after a merge**
(rule retired 2026-09-08, by user decision — it used to say "reset it to `dev-main` on
`main`"). The post-release reset is retired too, so `main` simply keeps whatever the last
merged feature **or release** left there, and the next feature branch overwrites it with
its own `dev-<slug>` in its first commit — which is now mandatory, see "Versioning and
publishing releases".
Accepted consequence: a dev build cut from `main` between features advertises the
last-merged slug while containing more than that feature — which is why a build for testing
should come from a named feature branch, not from `main`. The release invariant is
unaffected: a bare semver still lives in exactly one commit per release, and
`build_release.sh` still refuses a `dev-` string on a `--release` build.

### Updating a PR description

```bash
gh pr edit <number> --body-file /tmp/pr_body.md
```

To read a PR's current body back (e.g. to tick test-plan checkboxes):

```bash
gh pr view <number> --json body -q .body
```

### ⚠ Historical `fj#NN` references — do not "fix" them

This project developed in a private **Forgejo** repository before moving to GitHub, and
`docs/` cites those PRs heavily. GitHub numbering restarts at 1, so a bare
`#84` would eventually point at an unrelated GitHub PR — a reference that looks right and
is wrong, which is exactly the class of documentation bug the rules above exist to prevent.

Every historical reference is therefore written **`fj#NN`** (and `issue fj#NN`). These are
Forgejo numbers and have no GitHub equivalent. Leave them alone; do not renumber them, and
do not strip the prefix. New PRs opened on GitHub use plain `#NN` as normal — the two
namespaces are distinguishable on sight and that is the whole point.

The Forgejo history was not migrated: the public repository starts from an upstream-import
commit plus the accumulated work. Commit SHAs quoted in `docs/` likewise refer to the
pre-migration history and will not resolve here.
