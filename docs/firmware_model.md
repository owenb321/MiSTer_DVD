# The firmware model: a soft CPU for the player, dedicated logic for the decoders

## 0. Status

**✅ MERGED (PR #216 to #222, 2026-12-31): all six phases, the overlays and the watchdog; the merge gate is closed (§7b).** `feature/fw-spike` below is the development branch they were cut from. Phases 0 to 2 are done: the bench
instrument and baselines (§6), the spike (§4a), and eight transport blocks as firmware (§4b). Phase 3
moves the reader's IFO side to C, one job at a time (§4d is the contract, §4e to §4l the jobs).
Phase 4 did the same to the DVD VM (§4m) and the menu buttons (§4n), and phase 5 moved copies into RAM (§4o):

| Jobs | What left the reader | State |
|---|---|---|
| 1–3 | the mount walk, the PGC walker, the PGC lookup | fit and HIL done |
| 4–9 | the title chain, a jump's hops, the PGC chain, the time-map seek, the title sets and header gate, the byte-0 probe | fit (§4p) and HIL (§7b) done |
| phase 4, 1 | the DVD VM's sequencer (`nav_seq`) | fit (§4p) and HIL (§7b) done |
| phase 4, 2 | the menu buttons' decisions (`nav_pci`, §4n) | fit (§4p) and HIL (§7b) done |
| phase 5 | telemetry's and the snapshot's register copies (§4o) | fit (§4p) and HIL (§7b) done |
| phase 6, 1 | (new) writable DDR3 for the CPU, and all 891 title VOBs in it (§4q) | fit (§4p) and HIL (§7b) done |
| phase 6, 2 | (new) DVD-VR images read by the core itself: UDF, the VR index, a mapped linear stream (§4q) | HIL on stock Main done; timing-clean fit done (§4p) |
| phase 6, 3 | (new) DVD-Video images with no ISO9660 file system (§4q) | HIL on stock Main done; timing-clean fit done (§4p) |
| phase 6, 4 | (new) a plain `.mpg`/`.VOB`'s exact running time, worked out by the core (§4q) | fit and HIL done (§7b) |
| §7d | the overlays' decisions (seek bar, status line, logo, palette); slow timers on one tick | ✅ fit (82 % ALMs) and HIL |

With job 9, no parsing is left in the reader's RTL: what remains is the pump. The maintainer approved phase 3 on
2026-12-25 after phase 2's numbers (40,925 ALMs, 548 M10K). The plan was written 2026-12-23 at the
maintainer's request, and the §10 decisions were answered the same day; none is open. Benchmark: **v0.12.0** (tag `v0.12.0`, release commit `2f9d0750`).

Decided with the maintainer before writing (2026-12-23):

- **Any regression against v0.12.0 blocks a merge**, defined against a measured noise floor
  (§6). For latency, "worse" means a p95 or max shift larger than max(v0.12.0's own spread,
  one display frame). Correctness and throughput are strict: zero new diffs, zero new lates or
  drops.
- **Port our own RTL behaviour to C**: `dvd/nav/vm.uasm` and the reader's parse states,
  keeping every recorded deviation (the boot-chain menu shortcut, the 0xFF still rules, the
  auto-mode picks, and the rest). The current RTL is the first oracle and libdvdnav the second.
  A port of libdvdnav/libdvdread is not the plan.
- **CPU clock: a spike decides** (§7 phase 1). Start on `clk_sys` (27 MHz). Move to a faster
  clock with a register bridge only if the measured cycle budget fails the §6 gate.

## 1. Why

The device is full, and every reclaim so far has been spent within weeks:

- **v0.12.0 fit (SEED 9):** 41,337 / 41,910 ALMs (99 %), **528 / 553 M10K (25 free)**, 86 / 112 DSP
  (`DVD.qsf` seed ledger).
- The core has been at 98–99 % ALMs four times: July, September, October and December 2026.
  Most of the growth was navigation: `dvd_iso_reader` went from 4,352 to 5,072 ALMs after the
  October survey (`logic_reclaim.md` §10b).
- The fitter adds only ~418 ALUTs over synthesis (`logic_reclaim.md` §1), so reclaim has to
  come from the RTL. Tool settings won't provide it.

Real DVD players put a control CPU running player firmware next to the AV decoder. The N501
Nuon player is an example. Here, `nav_seq` (PR #168) is already a small custom CPU and saved
498 ALMs. This plan takes the same step for the whole control plane, with a general-purpose
ISA running C.

**Where the area is** (per entity, ALMs needed (own), M10K; the 2026-12-22 fit, SEED 7, one
commit before the VR timeline merged):

| Entity | ALMs | M10K | In this plan |
|---|---|---|---|
| `mpeg2video` | 11,730 | 82 | stays |
| `dvd_iso_reader` | 5,072 (5,048 own) | 35 | parse → firmware, pump stays |
| `dvd_audio_decode` (`audio_engine` 3,003) | 4,084 | 100 | stays |
| `mem_shim_burst` | 1,293 | 16 | stays |
| `seek_bar` | 1,026 | 3 | stays (renderer, register-driven) |
| `dvd_vm` (`nav_seq` 591) | 933 | 11 | → firmware |
| `scrub_ctrl` | 734 | 0 | → firmware |
| `spu_decode` | 704 | 154 | stays; `spubuf` hosts the image (§4) |
| `nav_pci` | 562 | 4 | decisions → firmware, HLI capture stays |
| `dvd_telem` | 505 | 0 | → firmware |
| `transport_hud` | 405 | 3 | stays (renderer) |
| `lin_rate` | 370 | 0 | → firmware |
| `nav_trace` | 328 | 2 | → firmware ring buffer |
| `seek_time` | 325 | 4 | → firmware |
| `vm_snap` | 317 | 1 | → firmware RAM dump |
| `dpad_seek` | 252 | 0 | → firmware |
| `cdda_toc` | 210 | 1 | → firmware |
| `secs_bcd` | 110 | 0 | → firmware |
| `trick_ctrl` | 100 | 0 | → firmware |
| `ab_repeat` | 81 | 0 | → firmware |

The candidates add up to about 9,900 ALMs, an upper bound, because the reader's pump and
`nav_pci`'s capture stay. The estimate is 8–9k ALMs of control replaced by an RV32IM core plus
bus and peripherals at ~1.5–2.5k, so **net −4k to −6k ALMs**. **None of this is measured.**
Phases 0 and 1 measure it, and the stop rule in §7 acts on the result.

**What the headroom would enable:** on-screen EIA-608 captions on HDMI (`closed_captions.md`
§5 dropped them on fit grounds, not in principle); full VCD/SVCD (PBC, stills, OGT/CVD subtitles
transcoded to SPU, karaoke channel select); UDF-only images; zoom and pan; persistent resume;
an on-screen VM debugger; user `.srt` subtitles through the SPU transcode path. Temporal
deinterlacing stays rejected (`hw_budget_and_lessons.md`: on quality and audience, not memory).

## 2. Revisiting "don't import a soft CPU"

`vcd_svcd_mpeg_reuse.md` and `experiments.md` reject the CD-i core's VexiiRiscv: it would cost
~2K ALMs + ~30 M10K + a firmware toolchain, "against this project's pure-HDL grain". That was
right for its question. The CPU would have *added* area to decode one codec that an HDL decoder
could do. This plan asks something different:

- The CPU **replaces** ~8–9k ALMs of control rather than adding area beside it.
- The "pure-HDL grain" has already given way to three microcode programs on two sequencers
  (the audio engine runs DTS, AC-3 and MP2; `nav_seq` runs the VM). Each was a step toward
  firmware with a custom ISA and a custom toolchain (`uasm`, `tools/*_isa.py`).
- The firmware handles control. No codec moves onto the CPU, so the reasoning that rejected
  CD-i's codec firmware still holds for codecs.

Phase 1 must still confirm the cost (§7 stop rule). If the CPU costs what the 2025 note says
and the net saving is small, the old decision stands.

## 3. The split

**Into firmware:**
- the reader's parse/nav states: ISO9660, IFO, PGC, title and chapter resolution, the time map,
  the angle scan, attributes, WAV/raw sniffing (46 of the state case's 58 arms; measured in
  §7 phase 0: −4,285 of the reader's 8,655 ALUTs);
- `dvd_vm` and `nav_seq` (the VM semantics, §7 phase 4);
- `nav_pci`'s button decisions: navigation, activation, forced select, the promotion model;
- the transport math: `scrub_ctrl`, `dpad_seek`, `lin_rate`, `seek_time`, `cdda_toc`,
  `trick_ctrl`, `ab_repeat`, `secs_bcd`;
- `vm_snap`, `dvd_telem` and `nav_trace`, as firmware RAM dumps and ring buffers read over the
  existing EXT_BUS commands.

**Stays logic:**
- the sector pump, extents, the NAV probe, read-ahead, straddle refills and seamless junctions;
- `ps_demux`, every decoder and the audio engine;
- the HUD, seek-bar and highlight renderers (register-driven from firmware);
- HLI capture and the rect registers; button arming against the STC.

**Rules:**
- **No firmware in the per-sector path.** Seamless angle blocks need up to ~2,800 sectors/s. The
  firmware hands the pump extent lists. It never moves sectors.
- **Write a firmware↔hardware contract before any code** for each moved block: the registers,
  the handshakes, and which side flushes. The costliest bugs in this tree were races between a
  decision and the real-time path (`logic_reclaim.md` §8's `fetch_cross`; PR #143's stale audio
  PTS). A CPU adds a boundary where races like those can happen, and neither an ISS nor a host
  test models that timing. Each contract gets a `check_*_wiring.py` gate and a bench at the
  boundary.

## 4. CPU and memory

- **Core:** an RV32IM VexRiscv-class core, GPLv3-compatible. Generate its Verilog once and
  commit it, so Quartus builds don't need the generator. The spike names the candidates and picks
  one.
- **On chip:** ~8 KB of I-cache or ITCM plus 8–16 KB of DTCM or D-cache, about 16–24 M10K.
  Measured (§4a): VexRiscv_Lite + a 16 KiB shared TCM = 21 M10K, 1,022 ALMs.
  ⚠ **Only 25 M10K are free.** The budget closes only as retired blocks give theirs back. Keep
  this ledger per phase in this doc:

  | Returned when retired (upper bound) | M10K |
  |---|---|
  | `dvd_vm` (microcode ROM, GPRM RAM, …) | 11 |
  | `nav_pci` | 4 |
  | `seek_time` | 4 |
  | `nav_trace` | 2 |
  | `vm_snap`, `cdda_toc` | 2 |
  | `dvd_iso_reader` parse side (some of its 35 stay with the pump) | ? |

  Phase 1 adds the CPU **before** anything is retired, so it may need a reduced build or a
  temporarily dropped feature to fit (§10).
- **Firmware image:** ⏸ on hold by the 2026-12-24 "on-chip first" decision (§4a): this applies
  only if the firmware outgrows on-chip RAM. Follow `dts_decoder.md` D4. Store the image as the power-up contents of a
  RAM that is always written before it is read, and copy it once over `ram2` to a reserved DDR3
  region (~1 ms for 64 KB).
  - Host candidate: `spu_decode`'s `spubuf` (`SPU_CAP = 53248`, `dvd/spu_decode.sv`). A bench
    must prove it is never read before it is written, malformed SPU sizes included.
  - **Never** the full-frame bitmap `bmp`: rendering an unwritten area would show the firmware
    bytes as garbage.
  - D4's five rules apply. Add a sixth: **hold the CPU in reset until the copy finishes and the
    checksum passes; on a failure, refuse navigation and show a visible flag** (telemetry plus an
    on-screen message). Never silent (CLAUDE.md "Design to the DVD spec maximum").
- **`ram2` gains a second user** (cache refills next to the DTS codebook fetches). Add an arbiter
  (`hw_budget_and_lessons.md`: share `ram2`, never touch `vbuf`), and measure DTS's worst-frame
  engine load with nav misses injected.
- **Pin hot code on chip:** the input path, VM dispatch and button handling. Cold parse code runs
  from DDR3 through the cache.
- **Stock Main keeps working**, because the firmware lives in fabric. Rejected: parsing on the
  HPS. It would make the custom Main mandatory and add SPI poll latency to every jump.
- **Firmware updates without a refit** (decided, §10): the image stays in the bitstream, and a
  firmware-only change is applied to the fitted design with `quartus_cdb --update_mif` +
  `quartus_asm`, so it needs no new place-and-route, seed or timing round. ✅ **Proven on
  17.0.2 (2026-12-24, §4a)** for an inferred RAM whose initial contents come from an external
  file named by the `ram_init_file` attribute: the updated `.rbf` is bit-identical to a full
  compile of the new image. A `$readmemh`-initialised RAM would not work: Quartus turns that
  into its own MIF at synthesis and `--update_mif` never re-reads the source. ⏳ Still to see on
  the board: ✅ done 2026-12-25 on the full design (`DVD_fwspike_20261225_0503`: the `[seam]`
  fix applied to the dpad fit with `quartus_cdb DVD -c DVD --update_mif` + `quartus_asm DVD -c
  DVD` in the pinned image, then `build_release.sh` to pack; it booted and ran the new image).
  With the boot copy the image moves to its host RAM, and the same attribute applies there. An ioctl dev-firmware override
  for HIL stays optional and was not chosen.

### 4a. Phase 1 spike results (2026-12-24, `feature/fw-spike`, local)

**The core: VexRiscv_Lite** (`dvd/cpu/`, generated Verilog from
`litex-hub/pythondata-cpu-vexriscv` `642ecfed`, MIT; provenance in `dvd/cpu/README.md`):
RV32IM, 5 stages, a 2 KiB instruction cache, no data cache, iterative multiply/divide,
Wishbone buses. `Min` (RV32I, no cache) synthesizes to 875 ALUTs against Lite's 1,435, but
Lite's cache is what lets one single-port TCM serve both buses (below), and RV32IM keeps
multiplies out of libgcc.

**The subsystem** (`dvd/fw_cpu_sys.sv`): the CPU, a 16 KiB TCM whose power-up contents are the
image (`FW_HEX`), and an `io_*` port for everything outside it. Fitted standalone (Quartus
17.0.2, 27 MHz constraint): **1,022 ALMs, 21 M10K (16 TCM + 5 CPU), 0 DSP, Fmax 80 MHz** at the
slow corner.
- ⚠ The TCM had to be **single-port, shared**: a per-lane byte-enable write was not inferred as
  RAM at all (132k registers), and the template-correct true dual-port version was inferred as
  two copies (32 M10K). One port with data-first arbitration costs 8 cycles on the spec-max parse
  (229,151 vs 229,143), because the I-cache absorbs fetches.

**Toolchain** (`tools/fw/Dockerfile`, `tools/fw_build.sh`): Debian bookworm pinned by digest,
its packaged `riscv64-unknown-elf` gcc 12.2 and picolibc 1.8, plus native gcc for the host
build, each pinned by version. The image rebuilds bit-identically; the `.hex` images are
committed, so Quartus builds never need it.

**Gate** (`bench/dvd/run_fw_cpu.sh`, `--red`): one image run three ways must agree: the RTL CPU,
`tools/rv32_iss.py` (a reference RV32IM ISS written from the spec: every TRACE word and every
RAM store, in order), and the same C compiled natively. Arms: `rtl_iss`, `rtl_host`, `ackwait`
(3 bus wait states change nothing), `iss` (hand-assembled encodings), `pgc` (the spec-max parse
inside one field), `sys` (the real subsystem with io wait states). 10 mutations, each failing
exactly its own arms. Two things the red arms caught on the way: the selftest's C `/` let gcc
branch around divide-by-zero, so the hardware never ran it (the M ops are now inline asm), and
main's prologue stored never-written registers (start.S now zeroes all 31).

**Cycle budget at 27 MHz** (`dvd/fw/bench_pgc.c`: everything the reader's PGC states extract,
into spec-maximum structures; the IFO from a read-only window, as the sector buffer would be):

| PGC | instructions | cycles | at 27 MHz |
|---|---|---|---|
| real discs, worst of 6 title sets (I, Robot VTS 3, 56 cells) | 19,831 | 56,269 | 2.1 ms |
| spec maximum (`fw_ifo.py --specmax`: 255 cells, 99 programs, 128 commands) | 82,032 | 229,151 | **8.5 ms** |

About 2.8 cycles per instruction: data loads wait on the registered M10K read. **Clock
decision: 27 MHz `clk_sys` is enough for parsing.** The spec maximum fits in one field (the
gate's one-frame floor), and a menu entry's ~10 small PGCs add a few ms to I, Robot's ~86 ms
`parse` baseline. The subsystem closes at 80 MHz, so a 2× clock stays available if the VM's
handlers (phase 4) or a title jump that parses several tables need it.

**Update-MIF without a refit: proven.** Three standalone compiles of the subsystem: A with the
selftest image, C with the PGC image, and B = A's fit with `dvd/fw/tcm.mif` swapped for C's,
then `quartus_cdb s --update_mif` + `quartus_asm s`. B's `.rbf` is **bit-identical** to C's; the
`.sof` files differ only in header bytes (timestamps) and the trailing checksum, and B differs
from A in 2,121 bytes (the RAM contents). The recipe is now in `dvd/fw_cpu_sys.sv`:
`(* ram_init_file = "dvd/fw/tcm.mif" *)` on the inferred array (synthesis reports it as the
RAM's `INIT_FILE`), `$readmemh(FW_HEX)` inside `translate_off` for simulation, and
`tools/fw_mif.py` / `make -C dvd/fw tcm.mif` to write the file.

**Decision (maintainer, 2026-12-24): on-chip first.** All firmware stays in on-chip RAM. The
TCM grows as code arrives, paid for by the M10K that retired blocks give back (§4's ledger:
the reader and the VM alone return 50 or more). Code size is tracked every phase
(`run_fw_cpu.sh` prints each image's size against the TCM). The DDR3 path (the image in a host
RAM, the boot copy and checksum, a `ram2` arbiter shared with the DTS codebooks, cache-miss
stalls on cold code) is built **only if the firmware outgrows what fits on chip**. Why: it is
the simplest option, its timing is deterministic, and it puts nothing at risk on `ram2`, which
DTS depends on. The full firmware's size isn't known until phases 3–4 port the reader and the
VM. So §4's "Firmware image" and "`ram2` gains a second user" bullets are on hold, not dropped.

**The condition is met (2026-12-25, at the end of phase 2).** `player` is ~9.8 KB in the
16 KiB TCM. Phase 3 (the reader's parse states: ISO9660, the VMG/VTS tables, every PGC field
`bench_pgc` extracts and the rest) and phase 4 (the VM) together are estimated at ~30 KB, i.e. a
32 KiB TCM: **+16 M10K**. The fit has **5 free** (548 / 553), and phase 3 returns about 3 (the
reader keeps its sector buffers; the parse states hold little RAM). 561 of 553 does not fit,
and no later phase returns 16 before the code arrives. So phase 3 starts by building the DDR3
path (§4c), as the decision provides: hot code stays in the TCM, cold parse code runs from DDR3.

⏳ **Still open in phase 1:** a VM-handler budget (phase 4 ports the VM; its commands are tens
of instructions each against the PGC parse's 82k, so it is not expected to move the clock).

### 4b. Phase 2: the integration pattern and the first fit (2026-12-24)

**The pilot: `dvd/secs_bcd.sv` → C.** It is the smallest transport module (four seconds → BCD
slots) and the one every clock goes through. It sets the pattern each later module follows:

- **`dvd/fw_io.sv`**, the firmware's register block on `fw_cpu_sys`'s io port:
  `IN[k]` at `0x3000_0000 + 4k` (core → firmware, read only), `OUT[k]` at `0x3000_0100 + 4k`
  (firmware → core, registered, byte selects, reset 0), `TIME_US` / `CYCLES`, `EVENTS` (sticky
  bits from one-cycle pulses, write 1 to clear; a pulse in the clearing cycle survives), and
  `IO_ERR` (sticky, set by any access outside the map, which is acked and reads 0, so a bad
  pointer cannot hang the bus). `IO_ERR` goes to telemetry word 26 [5] (Main JSON `fw_io_err`):
  never silent.
- **`dvd/fw/io.h`** is the one place the slot map lives. **`dvd/fw/xform.h`** holds the pure
  functions, each naming the RTL module whose behaviour (clamps included) is its specification,
  tested exhaustively on the host (`test_xform.c`). **`dvd/fw/player.c`** is the main loop: every
  pass services every job once, and each `OUT` word is written with one full-word store, so a
  consumer never sees a torn value.
- **The retired RTL stays as the oracle.** `bench/dvd/fw_xform_tb.sv` runs the CPU with the
  player image beside `secs_bcd.sv` on the same inputs: `[conv]` (the settled word `!==` the
  oracle's and a third, bench-side copy), `[glitch]` (each output changes at most once per input
  change), `[latency]` (worst measured 1,923 cycles = 71 µs against a 2,700-cycle bound; the HUD
  reads every ~1.2 ms), `[ioerr]`. `run_fw_xform.sh --red`: 7 mutations, firmware ones rebuilt in
  the pinned image (`tools/fw_build.sh` with `FW_DIR`), each failing only its own arms.
- **`tools/check_fw_io_wiring.py`** reads `emu.sv` against `io.h`: which signal feeds each `IN`
  slot, which wire each `OUT` slot drives, the bus and reset nets, `NIN`/`NOUT`, the `.mif` in
  `DVD.qsf`, the image `emu.sv` simulates against the one the Makefile puts in the `.mif`, and
  `IO_ERR` at word 26 [5]. 10 mutations.
- **Reset:** a 2-FF synchronous copy of `reset_n`. The CPU restarts but the TCM keeps its
  contents (it is only loaded at configuration), so `link.ld` refuses any initialized mutable
  data: a `.data` variable would restart from its last value. Use `const` or initialize at run
  time.

**The first full fit fails** (SEED 9, CORE_VERSION `dev-fwspike`): **42,344 / 41,910 ALMs needed
(101 %)**; the fitter needs 4,271 LABs and the device has 4,191. In the core, `fw_cpu_sys` is
923 ALMs (`VexRiscv` 910 of it); `secs_bcd` gave back ~108. This is the transition cost §9
predicted. Decision 2 allows a reduced build, but the phase 2 modules that are still RTL hold
~2,300 ALMs (scrub_ctrl 756, cdda_toc 403, seek_time 376, lin_rate 350, dpad_seek ~250,
trick_ctrl ~100, ab_repeat ~80). Moving them is the job anyway, so **the plan is to move modules
until the full core fits, starting with `scrub_ctrl`, rather than drop a feature.**

**Second module: `dvd/scrub_ctrl.sv` → `dvd/fw/scrub.h`** (hold-to-seek, 756 ALMs). It is the
first module whose behaviour is counted in cycles: a tick every `TICK+1` cycles from the
hold's rise or a direction flip, a tier from how long the hold has lasted, a linger from the
release, one-cycle seek pulses. How it moved:

- **Exact values, late outputs.** `emu.sv` keeps the `want` vector (`{want_bwd, want_fwd}`,
  so `hold_freeze` still pauses at once). `fw_io` gains an **edge capture**: it latches each
  change of that vector with the `CYCLES` value of the cycle it happened (`CAP_STAMP`). The
  firmware counts ticks and tiers from the stamps, so its targets, times and tiers are the
  RTL's bit for bit. Only the outputs are late, by up to one loop pass. A second edge inside
  one pass is an overrun and is captured late; at the real scale a pass is ~100 µs and a tick
  60 ms, so a button cannot cause one.
- **Strobes:** `fw_io` gains a **PULSE** register (a write gives one-cycle strobes):
  `scrub_seek_pulse` and `scrub_tm_req`, written after every OUT word, so the seek path sees
  the target and `scrub_tgt_secs` already updated. `jmp_fire` (D-pad, A-B, audio-CD jumps) is
  an EVENTS bit.
- **Two seams that assumed the RTL's timing**, found by reading the consumers:
  `jmp_dir/base/off` are a mux keyed on the one-cycle fire flags, so they are now latched
  at the fire (`scrub_jump_*`), because the firmware reads them a pass later. The audio-CD
  disc-span window (a track skip must not see the track-narrowed clamp) was a fixed 3-cycle
  count, sized for the RTL's next-cycle resolve. It is now held until the firmware
  acknowledges the jump (`PULSE_JUMP_ACK`, sent for every jump event, taken or refused).
- **The third clock slot** shows the held scrub's time target while it is valid. The firmware
  now chooses that internally (since lin_rate moved too, the slot's other source,
  `prev_secs`, is internal as well).
- **Gate** (`bench/dvd/run_fw_scrub.sh`): `fw_scrub_tb.sv` runs the CPU (bench image
  `player_b1000.hex`: every scrub time constant ÷ 1000) beside `scrub_ctrl.sv` with the same
  constants ÷ 1000, on random gestures: every tier, flips, leaving the title mid-hold, jumps
  (including one refused outside a title), span-1 titles, program order ≠ physical order,
  playheads outside the program, linear rates, odd duration buckets. Arms:
  - `[seek]`: every RTL seek is matched with the same target, time qualifier and time target,
    in order, within LAG.
  - `[outputs]`: each firmware output value is one the RTL held within the last LAG cycles.
  - `[bcd]`, `[ack]`, `[ioerr]`.
  - `[constants]` (`tools/fw_scrub_consts.py`) compares the full-scale constants with
    `scrub_ctrl.sv`'s defaults, which the scaled bench cannot see.

  40 gestures, 46 seeks identical; worst seek lag 4,313 cycles (160 µs). Not covered at this
  scale: a hold shorter than one tick (`scrub_ctrl_tb` covers it in RTL).
- **Checkers moved with it:** `check_tmap_seek_wiring`, `check_trick_wiring` and
  `check_lin_toc_wiring` read `scrub_ctrl`'s ports off its instance. They now read the
  `scrub_<port>` wires that replaced those ports (`check_fw_io_wiring.scrub_wire()`), and
  `check_fw_io_wiring` proves each wire reaches its `io.h` slot. ⚠ The pilot commit had
  already broken `check_tmap_seek_wiring` (it read `secs_bcd`'s `.secs2`): **run every
  `tools/check_*_wiring.py` after retiring a module**, not only the new one.
- `fw_io`'s OUT words became write-only: a read is an IO_ERR, because a `|=` would silently
  read 0. That saves a read-back mux.

**The fit after `scrub_ctrl`** (SEED 9): 41,539 ALMs needed (99 %), 4,196 LABs of 4,191, so it
missed by 5 LABs. A 4-seed sweep: SEEDs 7 and 11 do not route. **SEED 13 routes**: clk_dec
83.75 MHz at 100 °C (the sweep's dev target is 81), clk_mem 93.85, 41,479 ALMs. It packs
`MARGINAL`, because `fmax_check`'s release threshold for clk_dec is 86 MHz (the chroma-fringe
lottery), so it is a testing build only. ⚠ **M10K: 549 / 553.** The CPU costs ~21 M10K (the
16 KiB TCM plus VexRiscv's instruction cache) against `main`'s 528. §4's ledger said M10K only
come back as blocks retire. Right now the core is below the ≥ 20-free floor in M10K as well as ALMs,
so a phase 3 module must give M10K back before it may take any.

**Third module: `dvd/lin_rate.sv` → `dvd/fw/linrate.h`** (the linear-stream rate and clock,
350 ALMs). Its inputs are events, not edges: a video PTS paired with the reader position in
that cycle, a mount, a flush, the 1 Hz tick. Its serial multiply-divide engine runs one job at
a time, RATE first, then the preview, the clock and the total. The order of those events
decides the result: a flush just before a PTS anchors the next window at that PTS, and a flush
just after it does not. A tick before a PTS converts with the old rate, a tick after it with the
new one. So:

- **`fw_io` gains stamped events and an event data latch.** Events `0..NEVS-1` latch the
  `CYCLES` value when they are *taken* (their bit was clear, or cleared in that very cycle),
  at `EV_STAMP[k]` (`0x380 + 4k`). Event 0 also latches `NDAT` words of `ev_dat` at
  `EV_DAT[k]` (`0x3C0 + 4k`). Stamp and data hold until the firmware clears the bit, so what it
  reads belongs to that event. A pulse on a bit that is still set raises `EV_OVR[k]`
  (`0x30C`, W1C) instead of overwriting them. `emu.sv` wires `EV_PTS` (event 0:
  `ps_vid_pts_valid`, with `{lin_pos_blk, pts[32], pts[31:0]}`), `EV_MOUNT`, `EV_FLUSH`,
  `EV_SEC` (stamped) and `EV_JUMP`.
- **The firmware takes them in stamp order**, and same-cycle ties in lin_rate's priority
  (mount, flush, PTS, tick). It runs the jobs each one queues before taking the next, so a
  job that the RTL ran 60 cycles after its event sees the same state here. Ages are measured
  from a `CYCLES` read taken *after* `EVENTS`, so no taken stamp is later than it.
- **Position inputs** (`lin_pos_blk`, `lin_tot_blk`, `lin_prev_rbn`: the audio-CD track
  re-base and the preview mux stay in `emu.sv`) and a control word (`IN_LIN_CTL`: host rate,
  en, raw, CD-DA, fs, prev_req) replace the three seconds slots. lin_rate's cur/prev seconds
  never leave the firmware, and neither does the scrub's rate and live time.
- **Accepted differences, documented in `linrate.h`:** the clock, total and preview jobs read
  their position when the firmware runs them, up to a pass after the tick, where the RTL read it
  a cycle or a job later (a second boundary can land one tick apart). `en` is read once per
  pass. A RATE job started < 60 cycles before a mount publishes after it in the RTL, so a stale
  rate survives there; here the mount wins.
- **An RTL bug the port found:** `lin_rate.sv` lost a preview re-request when the target
  changed in the very cycle its engine started the PREV job. The start's `req <= 0` came after
  the re-request in the same block and won. A jump raises `bar_active` one cycle before it moves
  the target, so the preview clock kept the *old* target's time until the target moved again.
  `fw_scrub_tb`'s `[bcd]` arm caught the firmware disagreeing (4:09, correct, against 4:15). The
  oracle is fixed (`DVD-FORK FIX` in `lin_rate.sv`, which is no longer compiled), and
  `fw_linrate_tb` now moves the target twice on consecutive cycles. In v0.12.0 the stale time
  was mostly hidden: a D-pad gesture's HUD shows seek_time's answer instead.
- **Arithmetic:** the RATE quotient is the one 64-bit divide (`__udivdi3`, once per window).
  The seconds conversions fit in 32 bits, since the position is ≤ 24 bits × 10.

**The pass budget.** VexRiscv_Lite's multiply and divide are iterative (~34 cycles each), so
each `secs_bcd` costs ~400 cycles. Converting all four clock words every pass had made an idle
pass 3,054 cycles once lin_rate joined (PC-sampled: 53 % in `secs_bcd`). Now each word is
converted only when its seconds change (OUT resets to 0 = `secs_bcd(0)`, so the zeroed cache
starts in step), and `lin_events` returns at once when no event is pending. **An idle pass is
1,539 cycles (57 µs); one with a conversion is 2,365.** The update bound in `fw_xform_tb` is
now 5,400 cycles (200 µs), a sixth of the HUD's ~1.2 ms reload. The old 2,700 bound (100 µs)
had no consumer behind it, and every module ported into the loop lengthens the pass. The rule
for the next modules is the same: do work when an input changed, never every pass. **One exception (2026-12-28):** while a
VCD/SVCD subtitle is on its way a pass may reach ~10,000 cycles, 15,500 with an overlay drawn in it: still half the HUD's
reload, and shorter visits lose their time to I-cache reloads (`vcd_svcd.md` §3e).

**The fit after `lin_rate`** (SEED 13, the seed the scrub sweep left pinned, no sweep; first
recorded here as SEED 9 by mistake, corrected from the build's `.rbf.json`): **41,382 ALMs needed (99 %),
clk_dec 89.67 MHz, clk_mem 94.45: timing-clean**, the first full-core fit with the CPU that
passes `fmax_check`'s release thresholds. M10K is unchanged at 549 / 553. The net saving is
smaller than lin_rate's 350 ALMs because `fw_io` grew from 289 to 471 ALMs (four 32-bit
stamps, the 96-bit data latch, the wider read mux). `fw_cpu_sys` is 908. ⏳ `fw_io` is now
worth a look itself: the `IN` read mux (15 words) and the per-event stamps are most of it.

**Gate** (`bench/dvd/run_fw_linrate.sh`): `fw_linrate_tb.sv` runs the **real** `player.hex`.
lin_rate's constants are PTS units, which the bench drives, so nothing is scaled. It runs
beside `lin_rate.sv` + `secs_bcd.sv`, wired as `emu.sv` is, over segments that each mount in a
mode (host rate, raw, CD-DA 44.1/48, en off then on, measured), then stream pictures at a random
rate. The streams include PTS going backwards, PTS jumping past 20 s, the reader going
backwards or past 256 MB in a window, flushes a few cycles either side of a picture, ticks in
the same cycle as one, positions and totals past 24 bits, PTS near the 33-bit wrap, and a
moving preview. The position changes only in a PTS cycle, and a tick lands in a picture's cycle,
one cycle before it, or ≥ LAG clear, so the accepted sampling skew stays out of the
comparison. Arms:
- `[order]`: a directed opening with a flush 5 cycles before a PTS, inside one pass, then a
  tick one cycle before a window-completing PTS.
- `[outputs]`: blk10, blk10_ok, time_ok, prev_ok and total_secs, by the same ring check as
  the scrub.
- `[bcd]`: the three clock words.
- `[ioerr]`.
- `[constants]` (`tools/fw_linrate_consts.py`): 11 constants against `lin_rate.sv`.

Bench validity: `EV_OVR` never set, and every mode and outcome reached. The result: 10
segments, 14 rates published, 14 rejected, time_ok reached 11 times, 46 previews. `fw_scrub_tb`
now takes the scrub's rate, live time and `live_ok` from an oracle lin_rate (host-rate mode),
because the firmware gets them from its own. `fw_xform_tb` keeps the conversion test on the one
seconds slot still read from the core (`seek_prev_secs`; since the fifth module, the seek
preview's chapter arm) and requires the three lin_rate words to hold `0:00:00` while lin_rate
is idle.

**HIL, rig .149, against the phase 0 build** (v0.12.0 + the bench event; 2026-12-24): a
scripted pass over a DVD-VR image (Next/Prev across recordings, a scrub), an SVCD `.cue`
(scrub), a WAV, a flat `.mpg` (rewind scrub) and I, Robot (a 6 s hold with Trick Play off,
then D-pad ±). The firmware build matches on every reading: per-recording totals 2:15 / 2:23 /
2:04, `TT n/6`, `TR 1/8`, WAV 3:00, D-pad +19 s / −10 s. A 6 s DVD hold, 5 reps per build:
content jump 8.4–10.2 s (control) against 9.3–10.3 s (firmware), the same within ssh
jitter on the hold.

**HIL suite** (`tools/hil_suite.py`, the same two builds, 2026-12-24): 14 checks over
Dragon's Lair 2 and 20th, Mad Dog (first shootout, VTS 15), Thayer's Quest, Time Traveler and
The Weakest Link: **0 regressions, 0 fixed**. These discs exercise none of the ported modules
directly; the run says the CPU and `fw_io` disturb nothing around them.

**Fourth module: `dvd/dpad_seek.sv` → `dvd/fw/dpad.h`** (the D-pad fixed-time seek,
~250 ALMs). Every seam keeps its wire. The press edges (still gated by O[45], the keyboard and
pad taps not), the cancel (`jump_ack | chap_pulse`) and `dsi_commit` are `fw_io` events; a
mount is `EV_MOUNT` and a held scrub the firmware's own want, which together were dpad_seek's
`cancel`. The levels are `IN_SCR_FLAGS` bits, the DSI scalars and nav_dsi's one table read
port are IN slots (`IN_DSI_*`) and `OUT_DSI_ADDR`. The outputs come back as the same
`dpad_*` wires (`OUT_DPAD`, `OUT_DPAD_BASE/OFF`, `PULSE_DPAD_*`), so the jmp mux, the HUD,
`seek_time` and the time-seek latch are unchanged; the fire returns to the firmware as
`EV_JUMP` a pass later. No RAM window was needed: nav_dsi's RAM answers one cycle after the
address, and the firmware's next bus access is later than that (a dummy read is kept as
margin against a register added on either wire).

- **The resolve is whole, in one pass.** The RTL walked the ladder one read per state and
  restarted on any DSI byte, commit or flush. The firmware reads the base, the rungs and the
  fallback scalars in one go, then trusts the result only if **`dsi_busy`** is low and no
  commit or flush is pending. `dsi_busy` is one register in `emu.sv`: set at a packet's first
  byte, cleared at its commit or a flush. One check, after the reads, is enough: a resolve that
  began inside a packet ends with it still busy, or with its commit pending. A plain sampled
  level of `ps_dsi_valid` would not do: it is a byte strobe, low between bytes. Each table
  entry is read at most once; the RTL re-read a rung on every greedy term, 128 reads for a
  70-press gesture past an END_OF_CELL 120 s rung.
- **An RTL hole it closes:** `dpad_seek` could enter a resolve in any cycle between two DSI
  byte strobes, with `dsi_fresh` still set by the previous commit, and so read a new packet's
  base (nav_dsi rewrites it at byte 7) against the old table.
- **Accepted differences** (in `dpad.h`): windows timed from the pass that saw the press; a
  flush and a commit in one pass leave the table not fresh (the next VOBU's commit, ≤ 1 s, makes
  it fresh); a cancel and a press in one pass drop the press; the MM:SS readout is exact at once.
- **A regression the port found, from the scrub port.** `emu.sv` pairs a fired gesture's TIME
  with the seek pulse it causes (`dpad_tm_v`, issue #127's time-map seek) in a window that
  closed two clocks after the fire, which was `scrub_ctrl`'s latency. With the scrub in the
  firmware the seek comes a pass later, so the window had always closed by then, and every D-pad
  gesture in a DVD title took its sector fallback (~1 s coarser). Never shipped: it existed on
  this branch from 91d17090. The window now closes on `fw_jump_ack`, which the firmware sends
  in the same store as the seek; `tools/check_tmap_seek_wiring.py` requires it (R13, R14).

**Gate** (`bench/dvd/run_fw_dpad.sh`): `fw_dpad_tb.sv` runs `player_b1000.hex` beside
`dpad_seek.sv`, both reading **real `nav_dsi.sv` instances** fed the same synthesized DSI
packets (one table port each), so the base changes at byte 7, the table at 0xEE..0x18D and the
commit fires at 0x191, as on the board. Directed: one tap on a known table, exactly 120 s, a
Left (the mirror), each cancel route, L+R cancelling out, the descent to a fine rung both
ways, the ±1-VOBU fallback, a flush with no packet (the 2 s timeout) and with a late one, a
70-press gesture past MAXTERMS, a linear file with and without a rate, 2^24 offsets. Then
random gestures. Arms: `[outcome]` (every jump's dir, base and offset, or failure, in order),
`[evt]`, `[hud]` (ring), `[retry]` (continuous DSI traffic with no oracle: every jump pairs a
packet's base with that packet's table), `[ioerr]`, `[constants]`
(`tools/fw_dpad_consts.py`). ⚠ The bench's packet serializer first took each byte's lane
from `i % 4`, which rotated every entry of the non-aligned table by 16 bits; the compare
passed anyway (both sides read the same rotated table) and only the `[retry]` arm, which
knows the values, caught it. It now checks each commit's scalars against what was sent.

**The dpad fit and its HIL (2026-12-25).** Timing-clean at SEED 13; by entity `dpad_seek`
−252, `fw_io` +71 (542). On the board every DVD D-pad seek took the sector fallback
(`flags.tmap 0`; v0.12.0's baseline reads 1): `player.c` wrote the HUD word, pend clear,
before the fire strobe, and emu's time-seek latch reads seek_time's `prev_ok` at the fire, a
cycle behind pend. ⚠ **The lesson for every port: a seam's contract includes the ORDER of the
words the firmware writes, not only their values.** The bench scored the HUD and the outcomes
as separate streams and could not see it; `[seam]` now scores the order the consumer depends
on. Look for the same shape in each later port: any RTL consumer that samples one output at
another output's strobe.

**Fifth module: `dvd/seek_time.sv` → `dvd/fw/seek.h`** (the seek-preview clock, 321 ALMs and
4 M10K in the f79a118e fit). Two arms were live: a D-pad gesture (the live clock ± the request,
floored at 0 and capped at the title) and a chapter burst (program map → entry cell → that
cell's authored start). The bar arm, tied off for issue #127, was not ported; its three sector
shadows were dead but still synthesised. Only the tables stay in logic, as **`dvd/seek_map.sv`**:
one 256 × 24 RAM, `[23:16]` the program map and `[15:0]` the cell start. The reader's two
streams arrive at parse speed, far faster than a pass, so they cannot be firmware events. The
firmware reads the RAM through a window (`OUT_SMAP_ADDR` → `IN_SMAP` a cycle later, the
nav_dsi pattern), and the counts ride in `IN_CHAP` beside the chapter question. The two
streams write different fields at different indexes in one port, so the RAM has byte lanes. A
program-map write that meets a cell write waits a cycle in a one-entry hold, and one that would
have to wait behind it sets a sticky **`ovr`** (telemetry word 26 bit 6, `smap_ovr` in the
Main's JSON). The reader never produces that: its cell pulses never run on consecutive cycles.
The bench asserts `ovr` stays low.

- **The answer goes out on `OUT_SEEK_PREV`, written after the strobe.** It is the fourth
  module's lesson again: emu's time-seek latch takes `prev_ok`/`prev_secs` at
  `dpad_jump_fire`, so a fired gesture's answer must still be up then. The preview runs in
  `seek_pass()`, called after the post-strobe HUD write. `check_tmap_seek_wiring.py` requires
  both the call order and that `OUT_SEEK_PREV` is written nowhere else (R4, R16), and
  `fw_dpad_tb [seam]` requires the firmware's word at each fire to be the RTL's at its fire.
- **The DVD playhead comes in as packed BCD** (`IN_LIVE_BCD` = `whole_eltm_w`) and is decoded
  in the firmware, memoised because it changes about once a second. The scrub's live base,
  seek_time's `live_secs_o` until now, is that decode too.
- **Kept from the RTL:** an answer is worked out only when the question changes (a map
  rewritten under an unchanged question is not re-read); no question clears ok and keeps the
  seconds; a failed chapter lookup does the same. Accepted differences: the answer is ready in
  the pass that saw the change (the RTL took 2–5 cycles, so a press inside its chapter lookup
  pre-empted the chapter answer, which a pass-per-question firmware cannot mirror). A press
  and a clock tick in the same pass can pair the new second with the request before that
  press, for one pass.
- **The pass budget, again.** The port put linrate's worst pass over budget (6,197 against
  5,400). That was not the preview's own work, which is gated off outside a question; it was
  the I-cache. Inlined, `seek_pass` grew `main` by ~500 bytes and pushed the hot loop out of
  the cache. Fixes, measured one at a time: `seek_pass` is `FW_COLD` and called only when a
  question is up (5,505); the live decode is memoised; `lin_secs` is `noinline`, because `-Os`
  had hoisted its two multiplies into `lin_jobs`' preamble, so every call paid ~70 cycles for
  them (5,418). Three more were measured and **reverted**, because each made it worse:
  straight-line reciprocal BCD digits (6,110: larger code), forcing `lin_blk10_ok` inline
  (5,690) and `-falign-functions=32` (5,495). ⏳ **linrate's worst pass is 5,418, 0.3 % over
  the budget: a decision for the maintainer** (see the I-cache below).

**Gates** (2026-12-25): `run_fw_dpad.sh` gained `seek_time.sv` as an oracle beside the
firmware, fed by the RTL D-pad's pend fields and the same map streams as the firmware's
`seek_map`. The stimulus adds random PGC loads (some writes of the two streams in one cycle),
chapter bursts (chapters past the map, entry cells past the count, chapter 0), a chapter
question under a D-pad gesture, and a playhead and title that move between and during
gestures, near 0 and near the title. `[prev]` checks `OUT_SEEK_PREV` and `OUT_SEC3` (then `OUT_BCD3`) against the
RTL's values held within LAG; `[seam]` also checks the preview at each fire. Green: 18 map loads,
14 chapter answers (9 failed lookups), 159 D-pad answers (9 capped, 8 floored). ⚠ Press
spacing in the bench is now 5,500–9,000 cycles, longer than the pass **budget**. It had been
3,000–8,000 ("each > a pass"), and D6's 3,500 sat 300 cycles above the measured worst pass, so
the preview's work made two presses land in one pass (`EV_OVR`). `fw_xform_tb`'s slot 3 now
goes through the chapter arm and a real `seek_map` (program 1 → cell 3, program 2 → cell 1,
cells 2 and 4 decoys, so an off-by-one index reads a wrong number, never an unwritten word). The bench waits until the firmware has read `IN_CHAP` twice since each
flip, because two flips unseen look like none. Once was not enough: the firmware's map reads
come ~500 cycles after its `IN_CHAP` read, so the bench rewrote the map under them and the
firmware answered the old chapter from the new map. Cells 1 and 3 holding the same value hid
it, and two mutants exposed it. `fw_scrub_tb` drives `IN_LIVE_BCD` as BCD.

**The seek fit (SEED 13, 2026-12-25, `DVD_fwspike_20261225_0623`): timing-clean** (clk_dec
90.63, clk_mem 97.07), 41,274 ALMs needed (−136), **546 M10K (−3)**, 86 DSP. By entity:
`seek_time` (321 ALM, 4 M10K) is gone, `seek_map` is 18.6 ALM and 1 M10K (inferred as one
256 × 24 simple-dual-port RAM), and `fw_io` is +42 (584: two IN and two OUT words). Net
≈ −260 ALM by entity.

**The seek HIL (.149, 2026-12-25)**, against the control build `DVD_fwspike_20261225_0503`
(the same script on both, Black Hawk Down, Disc Menus Off): D-pad Right ×1/×3 and Left previews
and landings, Next ×2/×3 and Prev ×2 chapter-burst previews (`CH n/28` at the entry cell's
authored start) and their landings all match the control to the second, with `flags.tmap 1`
after every seek. On a linear `.MPG` the D-pad previews and landings match the control within
a second. The late SEEK BACK preview on `.mpg` shows on both builds (pre-existing).

**Sixth module (parallel port): `dvd/cdda_toc.sv` → `dvd/fw/toc.h`** (the linear-stream track
table's walk and skip resolver, 420 ALMs and 5 M10K in the 4 KiB fit; branch `fw/toc-port`,
local). What moved: the sweep (current entry, the recording's bounds, rate, count and number,
Previous's past-3 s test) and the skip resolver. What stays in logic, as **`dvd/toc_store.sv`**:
the ioctl capture, the 1024 × 49 entry RAM (still 5 M10K), the commit checks copied verbatim,
and one synchronous read port the firmware reads through a window (`OUT_TOC_ADDR` → `IN_TOC_LO`
/ `IN_TOC_HI`, the nav_dsi pattern). The RTL walked all n entries every n + 1 cycles; a pass
cannot read 1,024 entries, so the firmware **scans** each new table once (16 entries a pass,
~70 passes at 1,024, a few ms), lists the recording starts in a 2 KiB `.bss` array and checks
the starts ascend, then compares the playhead only with the cached entry interval. Leaving
it costs one binary search (≤ 11 reads) plus ≤ 3 reads for the recording.
- **The skip target never crosses the bus.** The firmware points the window at the target
  entry and pulses `PULSE_TOC_FIRE` (or `PULSE_TOC_FIRE_END` for the image end), and the store
  takes the start from its own read port that cycle. The pulse rides the **same `FW_PULSE`
  store as a jump ack**: emu's `cdda_skip_hold` is set by the fire and cleared by
  `fw_jump_ack`, the fire winning a tie, so a fire in a store of its own after the ack would
  leave the hold up, and one before it would see it cleared.
- **Order and latency.** `OUT_TOC_START` and `OUT_TOC_END` are written before `OUT_TOC_TRK`
  (recording number, count, rate, past flag), because emu's `toc_rec_chg` is registered off
  `cur_track`. The store masks every number (not `past_start`) until the firmware echoes the
  table's 4-bit commit generation in `OUT_TOC_ADDR`, written last. A crossing is published
  within 2 passes of the reader's block moving (~0.4 ms; the RTL took ≤ ~2,050 cycles); a
  skip resolves in the pass that takes `EV_TOC_SKIP`; a commit is served after the scan
  (bench worst 154,086 cycles, ~5.7 ms at 1,024 entries; the RTL took one sweep).
- **Never silent:** a skip that cannot fire (no table, a table refused or replaced under
  it, or one taken in the pass that first sees a new table or the next, when the firmware
  cannot tell which table it was pressed on) sets a sticky **`toc_err`**, telemetry word 26
  bit 7 (`toc_err` in the Main's JSON). So does a table whose starts do not ascend, which is
  refused (the RTL gave it a defined but meaningless walk); the Main sorts, so it never sends
  one. The RTL's pend timeout has no counterpart: nothing waits.
- **The pass budget.** The hot path is one interval compare and a `trk` write; the scan,
  lookup and resolver are `FW_COLD` in `toc_slow`. A 64-entry scan chunk measured 7,482 cycles;
  register locals and 16 entries a pass fixed it. `main`'s hot run grew 164 bytes.
  Worst passes before → after (green, Verilator): linrate 4,394 → 4,432, dpad 2,963 → 3,361,
  scrub 2,639 → 3,424, xform's worst update 2,258 → 2,472; `fw_toc` 4,413. The other benches'
  `fw_io` gained the new slots (the table's IN words read 0: no table) and the wider vectors;
  with the old map the firmware's `IN_TOC_*` reads were unmapped and `[ioerr]` failed.

**Gates:** `run_fw_toc.sh` runs `cdda_toc.sv` as the oracle beside the CPU, `fw_io` and
`toc_store`, on the same downloads and playhead: directed tables (rated VR, 1,024 entries,
v1, flat, refused) and 40 random segments. Arms: `[store]` (the commit and its checks),
`[outputs]` (every number against the oracle's, delayed 2,300 cycles), `[skip]` (each fire's
target, queued either side), `[seam]` (bounds at each `cur_track` change were the oracle's;
`cdda_skip_hold` is never cleared before the skip's jump is taken), `[settle]`, `[err]`,
`[ioerr]`, `[pass]`, plus an Icarus X run on the directed cases. `--red`: 23 mutants, each
must fail exactly its arms. Two windows are not exercisable and have no mutant: a table
changing between a skip's resolution and its strobe (`toc_recheck`), and a fire landing on an
invalid store. `check_fw_io_wiring.py` gains the slot map, the store's port map, the order
checks in `toc.h` and `player.c`, and `cdda_toc` in `[retired]`; `check_lin_toc_wiring.py`
now reads `toc_store` and requires the skip request to be an event.

**The toc fit and HIL.** Merged after trick (conflicts only at the reserved join points: the
`io.h` definitions, one `FW_PULSE` store carrying both ports' strobes, `emu.sv`'s CPU wiring,
the bench maps, the checker tables). SEED 13, `DVD_fwspike_20261225_1755`: timing-clean
(clk_dec 92.07 / 90.63, clk_mem 95.21 / 95.4), 41,150 ALMs, 548 M10K; by entity `cdda_toc`
(403) gone, `toc_store` 155, `fw_io` 611 → 681, net ≈ −178 (−46 in the total, fitter
noise). HIL on .149 against the trick build: DVD-VR D2/D3 recordings, an SVCD `.cue`'s
tracks, a `.mpg` total and DVD chapters give the same HUD line for line; the one difference,
a two-press Prev landing on the 3 s restart point, the control reproduces on a timed repeat.
The merged pass moved two bench results that were timing luck, not faults (a preview move a
cycle after a PTS in `fw_linrate`, a lucky random tick in `fw_dpad`'s `prev_key`); both
benches now place those cases on purpose.

**The fw_io trim (2026-12-25, efca77fe).** What costs LUTs in `fw_io` is not its slot count
(synthesis prunes constant bits, so packing zero-padded slots saves nothing) but the live
bits into the read mux, about 776 from the IN words plus about 320 from the timers, stamps
and event data. The trim removed live bits and the `emu.sv` logic that formed them:
- **TIME_US** (a 32-bit microsecond counter, its divider and its mux input): no firmware read
  it; CYCLES serves every timing need. `0x3000_0200` is now an unmapped IO_ERR.
- **IN 0 / IN 1** (`lin_pos_blk`, `lin_tot_blk`) and the subtract-and-floor of IN 2
  (`cdda_prev_rel`): three 32-bit subtractors, a compare and their muxes, formed in fabric
  from values the firmware already had. `read_lin_in` now forms them from IN_TOC_LIN,
  IN_T_LAST + 1 and the raw IN_PREV_RBN, re-based under `toc_bounds()`: `toc_store`'s
  `fresh ? fw_start/fw_end : 0` rule, read from shadows of what was actually written
  (`r_lo`/`r_hi` are reset without a write, so they are not the hardware's bounds). The
  header gains `TOC_H_NAV` (bit 22, `toc_nav_w`) for the one fact the firmware lacked, the
  table's kind. IN 0 and IN 1 are tied 0, returned.
- **Kept in hardware:** `lin_pos_blk` for EV_DAT 2. It is latched in the PTS's own cycle, with
  the bounds live in that cycle; re-forming it in firmware means knowing which bounds were up
  at the stamp, the decision-vs-real-time race §3 warns about, for ~32 ALUTs.
- **Not done:** IN 28 (`dsi_nv_pck_lbn`) duplicates IN 5 only while `cell_ready`; trick's exit
  target must not become the linear block when it falls, so it stays.

`fw_toc_tb` gained `[lin]`: `lin_rate.sv` on `emu.sv`'s old expressions over the store's
outputs, scored against the firmware's preview clock. The preview job is level-tracked on
both sides (re-run on any change of its input, the track start included), so with the request
held on and the fixed CD rate no tick placement is needed. Mutants on the floor, the fresh
gate and the nav gate each fail exactly `[lin]`; the store's `mask` mutant now fails it too.
The bench's clock running beside the table scan raised its worst pass to 5,037 cycles (of
5,400): that is an audio CD's real load, and the thinnest margin in the suite.

Fit (SEED 13, `DVD_fwspike_20261225_1947`): timing-clean (clk_dec 92.37 / 89.47, clk_mem
97.51 / 99.63), **40,908 ALMs (−242)**, 548 M10K; `fw_io` 681 → 611 (823 → 781 registers),
the rest out of `emu.sv`'s own logic. HIL on .149 against the toc build: D2/D3, the SVCD
`.cue`, `.mpg` and DVD chapters as before; two `.cue` totals read the old track's length 1.2 s
after a skip (the 1 Hz tick not yet come), and a repeat at 2.5 s gave every track its own
length 9/9. ⏳ The scrub preview on hardware: a scrub is a gamepad hold and the rig's key
daemon sends keyboard keys only, so only `[lin]` covers it.

**Seventh module (parallel port): `dvd/trick_ctrl.sv` → `dvd/fw/trick.h`** (branch
`fw/trick-port`, merged 2026-12-25; fitted and HIL-tested, below). Trick play's controller: the
state machine (idle, a session, waiting for the release), the hold timer and the
16×/40×/120×/480× ladder, the 250 ms `go`, the entry and exit seeks and their targets, and the
tail's TAIL_MAX bound. It uses trick's reserved ranges: IN 26–28, OUT 20–21, PULSE 8–11,
EVENT 14; IN 29, OUT 22–23, EVENT 15–17 and both CAP bits went back unused, and IN 20–25 are
tied to 0 for `cdda_toc`. What stayed in logic is decided by what each consumer tolerates, a
firmware pass being up to 5,400 cycles (200 µs):

- **`trick_active` and `trick_tail` stay flops, but the firmware drives them.**
  `PULSE_TRK_ENTER` sets `active`, `PULSE_TRK_EXIT` clears it and sets `tail`, and `seek_ack`
  (or `PULSE_TRK_TAILEND`, the firmware's TAIL_MAX) clears `tail`. So both change in the seek
  strobe's own cycle, as `trick_ctrl`'s registers did. An OUT bit cannot: the firmware writes
  OUT words a few cycles before the strobe, so the reader would see `trick_en` without its
  seek, and if `tail` (a flop set by the strobe) and `active` (an OUT bit cleared before it)
  came from different sources, `trick_hold` would dip for those cycles, and two flops carry it
  into `clk_dec`'s cadence. The tail must also end in the RTL's cycle: ended a pass after
  `seek_ack`, the ES filter, the audio drop and the cadence would run over the landing's first
  pictures, the leak "The tail" in `trick_play.md` exists to stop.
- **`tier`, `rev` and `need_rel` are OUT bits (`OUT_TRICK`), written before the strobe.**
  The reader reads `tier` at each NAV arm and the HUD shows it, both on a 250 ms rhythm, so a
  pass of latency is invisible. `rev` and tier 0 must already be up when the entry strobe
  raises `trick_active`. **`need_rel` must be up when the exit strobe drops it**:
  `trick_owns = trick_active | need_rel` gates the scrub's want vector, so a dip of a few
  cycles while `allowed` is low and the button is held would start a scrub (this port's
  instance of the dpad lesson). `need_rel` clears up to a pass after the release, which only
  keeps the claim 200 µs longer, after both buttons are already up.
- **`go` is a PULSE.** The reader keeps a credit, and the firmware schedules each `go` from
  the session's start, not from the pass that sent the last one, so the pacing does not drift.
- **A break is an event, `EV_TRK_BRK`.** `trick_ctrl` exited on any single cycle in which the
  held direction stopped being a clean allowed hold. The firmware samples levels once a pass,
  so `emu.sv` latches the falling edge of that condition, gated by `trick_active` so a pending
  break always belongs to the session the firmware is running.
- **No event for the reader's arms.** `trick_ctrl` kept `nav_last` and exited at the edge on
  `ex_last = trick_vobu ? trick_nav : nav_last`. The reader's `trick_nav` is that value: it
  changes only with `trick_vobu`, in the same clock, only while `trick_en`, and holds once
  `trick_edge` is up. So the firmware reads `IN_TRK_NAV` after the edge flag. The release
  target is `IN_TRK_CUR` = `dsi_nv_pck_lbn`, not `IN_CUR_RBN`, which becomes the linear block
  once `cell_ready` falls (one of the exits).
- **Accepted differences** (in `trick.h`): entry, release exit and `need_rel`'s clear happen a
  pass late, and the tiers and `go` follow from the entry pass; a `go` due in the exit's own
  pass is not sent. Two gestures differ in outcome, both inside one pass of a press: if
  `allowed` falls within a pass of a press, the RTL entered and left at once (two seeks, then
  waited for the release) where the firmware never enters, and a held button not owned by
  trick play then goes to the scrub; and a dip of `allowed` in the pass before the firmware's
  entry is unseen, so it enters where the RTL entered, exited and waited.

The pass cost: `tk_pass` inlined into `main` grew it by ~430 bytes. It is out of line behind
an inline idle test (`tk_busy`: a session, its release wait or tail bound, or a button held),
so an idle pass reads one IN slot. `main` is now 1,676 bytes (1,520 before) and the hot run
0x99c–0x1bf8. **Worst pass per bench, before → after:** `fw_linrate` 4,394 → 4,497,
`fw_dpad` 2,963 → 3,049, `fw_scrub` 2,639 → 2,974 (worst seek lag 3,672 → 4,003),
`fw_xform` update 2,258 → 2,159, `fw_trick` 2,544 (new).

**Gate** (`bench/dvd/run_fw_trick.sh`): `fw_trick_tb.sv` runs `player_b1000.hex` (trick play's
constants ÷ 100, `-DTRICK_SCALE=100u`: at ÷ 1000 the 250 ms `go` would be about one pass, so
pulses would merge) beside `trick_ctrl.sv` ÷ 100, with `emu.sv`'s flops and break event copied
in. The reader is a script (arms, the edge held until both sides have left the session); the
reader's `seek_ack` answers the firmware side's seeks, or never (TAIL_MAX). Directed gestures
first (tier 3, both edge forms, the other button, `allowed` falling, one-cycle dips of
`allowed` and of the button, both buttons, a hold through `allowed` rising, no flush), then
random ones. Arms: `[seek]` (kind and target at the strobe, in order), `[go]` (paired, within
LAG either way), `[levels]` (the ring check), `[tail]` (an end the flush caused in the SAME
cycle as the RTL's, a TAIL_MAX end within LAG), `[seam]` (the claim never low where the RTL's
is high, cycle for cycle; `rev` and tier 0 at the entry strobe; `need_rel` at the exit strobe;
`trick_hold` rises only with an entry strobe), `[ioerr]`, `[pass]`, `[constants]`
(`tools/fw_trick_consts.py`). Green: 34 sessions, 68 seeks, 309 gos, 32 tails ended by the
flush and 2 by TAIL_MAX, every exit cause; worst seek lag 2,678 cycles, worst `go` lag 2,861, no `go` lead. Red: 13 firmware mutants, each failing exactly its own arms (a tier dwell below the bench's resolution → `[constants]` only; the tier-1 dwell → `[levels]`; no `go`, a drifting `go` → `[go]`; either exit target, the target written after the strobe → `[seek]`; no EV_TRK_BRK → `[seek] [go] [levels]`; no release wait → `[seek] [levels] [tail] [seam]`; entry while not allowed → `[seek] [go] [levels] [tail]`; both buttons → `[seek] [levels] [tail]`; no TAIL_MAX → `[levels] [tail]`; OUT_TRICK after the strobe → `[levels] [seam]`). The validity counters are scored after the arms, so a broken firmware reports its arms instead of voiding the run. The script keeps the accepted differences out of the
comparison (no exit within LAG of a `go` boundary, no playhead move near an entry or exit, no
`allowed` change near an entry). `run_trick_ctrl.sh` still gates the oracle itself, and
`check_trick_wiring.py` now reads the strobe-driven flops (R30/R34–R38) instead of the old
instance's ports.

**The trick fit and HIL (2026-12-25).** The merge's first Quartus run stopped in elaboration:
the port had raised fw_io's `NOUT` to 22 and `NPULSE` to 12 but not the vectors on them
(`fw_out_flat [511:0]`, `fw_pulse [5:0]`). `emu.sv` has no bench, so no simulation could see it;
`check_fw_io_wiring.py [map]` now checks both widths (mutants `outw`, `pulw`). The refit
(SEED 13, `DVD_fwspike_20261225_1506`) is timing-clean (clk_dec 88.75/90.88, clk_mem
99.99/103.22), 41,196 ALMs needed (−143), 548 M10K; by entity `trick_ctrl` (97) is gone and
`fw_io` is +23 (610.7). HIL on .149 against `DVD_fwspike_20261225_1147`, the same script
(keyboard holds through the key daemon, Black Hawk Down): FF 10 s 0:45 → 22:48 (control 0:40
→ 22:50), REW 6 s 23:01 → 18:47 (23:07 → 18:48), FF 3 s, a tap, and a 25 s REW that reaches
the title's start and plays on, all matching; audio dropped through each hold, 0 drops.

**Eighth module: `dvd/ab_repeat.sv` → `dvd/fw/ab.h`** (2026-12-25, on `feature/fw-spike`).
A-B repeat (B17): press for A, again for B, again to clear; the playhead reaching B loops back
to A through the scrub's jump port. It is the D-pad's neighbour in every respect, so it takes
the D-pad's resources instead of new ones:
- **The jump words are the D-pad's** (`OUT_DPAD_BASE/OFF`, the direction in `OUT_DPAD` [14]).
  The old `jmp` mux gave A-B priority over the D-pad in a cycle both fired (A-B's jump is
  automatic, the D-pad's a press the user repeats); the firmware keeps it by writing A-B's
  operands, and direction 0, in a pass where both fire. `emu.sv`'s mux shrinks to "the CD's
  skip or the D-pad words", and `jmp_fire` still ORs A-B's own pulse.
- **The freshness is the D-pad's `dp.fresh`** (set by EV_DSI, cleared by EV_FLUSH, the flush
  winning a pass with both). `ab_repeat.sv` kept its own copy of that flop; the stale-table
  trap its header records (every seek zeroes `dsi_nv_pck_lbn` while the tables keep the old
  VOBU, and A-B seeks by construction) is the same rule.
- **The state is two bits of `OUT_DPAD`** ([16:15]), written in the HUD word before the
  strobe, so at `PULSE_AB_EVT` the HUD already reads the new state, as it read
  `state_o` beside `evt` in one cycle.
- **New:** EV_AB (`ab_edge`) and EV_AB_CXL (`chap_pulse | stop_restart`; the third cancel,
  `start_streaming`, is EV_MOUNT), the two event bits trick's port returned, and
  PULSE_AB_FIRE / PULSE_AB_EVT (`NPULSE` 12 → 14). `in_title` needs no slot: `ab_repeat`'s
  `cell_ready && !menu_active && !in_title_menu && !menu_nav` is IN_SCR_FLAGS' `in_title &&
  tm_title && !menu_nav`, term for term. The playhead is IN_TRK_CUR (`dsi_nv_pck_lbn`).
- **Accepted differences** (in `ab.h`; none moves a mark or a landing): everything is a pass
  late, against a playhead that moves once a VOBU; a flush and a commit in one pass leave the
  table stale until the next commit; a press and a cancel in one pass resolve as the cancel,
  which the RTL did only when they shared a cycle.

The pass cost: inlined whole, `ab_pass` grew `main` by 348 bytes (1,820 → 2,168), so it is
split by the `FW_COLD` rule: the press is `ab_press` (cold), the armed compare `ab_armed`
(out of line, hot only while a loop is set), and `main` keeps two tests (`main` 2,032 bytes).
IN_SCR_FLAGS is read once for the D-pad and A-B; IN_TRK_CUR only when a press or the compare
uses it. ⚠ The hot run (`main` onward) is ~5.3 KB against the 4 KiB I-cache: not every
function in it runs every pass, but the margin the 4 KiB cache bought is used up.

**Gate** (`bench/dvd/run_fw_ab.sh`): `fw_ab_tb.sv` runs `player_b1000.hex` beside
`ab_repeat.sv` on a scripted title: VOBU commits, presses, every cancel source (chapter/stop,
mount, and `in_title` dropping on each of its three terms), user seeks (a flush, a press on the
stale table, a landing), commits behind A (re-marks). The reader answers the ORACLE's loop-back
(sometimes one more commit past B before the seek lands, the lockout case; then the flush and a
landing near A), so a broken firmware cannot steer the script. Stimulus events sit ≥ LAG apart.
Arms: `[jump]` (each loop-back matched in order within LAG, base and offset at the strobe),
`[state]` (the ring check), `[evt]` (matched in order), `[seam]` (the new state already up at
PULSE_AB_EVT; direction 0 at PULSE_AB_FIRE), `[ioerr]`, `[pass]`. Green: 30 loop-backs, 79
state changes, 12 re-marks, 5 clears while armed, 12 stale-table presses, 9 lockout commits;
worst jump lag 5,894 cycles, worst pass 3,621. Red: 7 firmware mutants, each failing exactly
its own arms (no freshness → `[jump] [state] [evt]`; no lockout → `[jump]`; no re-mark →
`[jump] [state] [seam]`; the mount not cancelling → `[jump] [state] [seam]`; `menu_nav`
ignored → `[jump] [state] [evt]`; the operands after the strobe → `[jump]`; the state after
the strobe → `[state] [seam]`). `check_fw_io_wiring.py` gains the A-B events, pulses and state
field, `ab_repeat` in `[retired]`, the reduced operand mux, and the C side of the priority and
direction (`[seam]`), with mutants for each. A direction bit left at the D-pad's last value
would pass the bench (no D-pad gesture precedes a loop-back there); the checker's `ab_jdir`
mutant covers it. `bench/dvd/ab_repeat_tb.sv` still gates the oracle.

**Two `[pass]` findings on the way (2026-12-25).** The first red run after the port moved two
results with no logic change: dpad's `prev_key` survived and four toc mutants also failed
`[pass]`. A per-PC profile of the worst pass (a local bench include charging each cycle to the
last retired PC, kept for the worst pass, attributed through `player.map`) found two things:
- **The four toc overruns were a bench artefact.** `fw_pass.svh` did not restart its
  measurement on a CPU reset, so the first pass after `fw_toc_tb`'s `[err]` resets was measured
  from the last read before the reset and counted the boot (the register and `.bss` clears,
  ~3.3k cycles). All four "overran" at that one bench moment; their margin was layout luck. A
  reset now restarts the measurement.
- **The real worst pass was a stack-up**: the scan's last chunk and the first lookup in one pass
  (`toc_scan` 723 + `toc_slow` 582 + `toc_lookup` 871 + `toc_put_addr` 665 cycles, with `main`
  and the clock: 5,085 of 5,400). The pass that ends a scan now does nothing else; the lookup,
  the track word and the echo follow a pass later (~200 µs). Worst pass 5,085 → 4,675, now the
  first pass after a reset with a cold cache.
- **`prev_key`'s directed case raced the pass.** D0t ticked the playhead a fixed 2,750 cycles
  after the press; once the pass grew, the press's own pass came after the tick and answered it,
  hiding the stale key. The tick now waits for the firmware's preview to come up.

**The A-B fit and HIL (2026-12-25).** SEED 13, `DVD_fwspike_20261225_2115`: timing-clean
(clk_dec 93.53 / 92.41, clk_mem 100.07 / 99.68), 40,925 ALMs (+17 against the trim's 40,908:
fitter noise; `ab_repeat` was small), registers 55,299 → 55,170 (−129, about `ab_repeat`'s 135
flops), 548 M10K; `fw_io` 611 → 614. HIL on .149 against the trim build, one script (Black Hawk
Down, keyboard L = B17): A at 0:50, B 25 s later, the clock sampled every ~13 s through three
loops: both builds play the same 25 s loop (the samples land at different phases of it: the
port's caught landings at 0:50–0:56, the control's the B side up to 1:15); A-B OFF plays
straight on; armed again, Next Chapter cancels and chapter 2 runs on. Popups (`A SET`, `ON`,
`OFF`) identical.
The split, the toc deferral and the bench fixes changed only the image, so they went into that
fit by update-MIF (`DVD_fwspike_20261225_2243`, no refit). On it, the A-B script again matches
the control, and the track-table script matches the trim build bar the known 1 Hz tick race: one
SVCD track total read 1.2 s after a skip was stale on the CONTROL this time, and the 2.5 s total
script gives every track its own length on the new build.

#### Parallel ports (2026-12-25)

`cdda_toc` and `trick_ctrl` are ported in two worktrees at once (maintainer's request): the
C, its bench and its checker are most of a port's time, and they do not touch each other.
What stays serial is the fit, the HIL and the merge, done one branch at a time on
`feature/fw-spike`. Each port owns a range of `fw_io` IN/OUT slots and PULSE/EVENT/CAP bits,
listed at the top of `dvd/fw/io.h`, so the second merge has no numbering to resolve, only
the textual joins in `player.c`'s loop, `emu.sv`'s `in_flat` and the checker. The pass budget
is shared, so it is re-measured after each merge, not trusted from either branch alone.

#### The I-cache

The CPU's I-cache was 2 KiB (4 KiB since 2026-12-25, below), direct-mapped, 32-byte lines, refilled from the single-port TCM
it shares with data. Once `dpad.h` landed, `-Os` inlined every helper into `main`
(3,332 bytes), and the main loop's own lines evicted each other on every pass. The first sign
was `fw_scrub_tb` failing `[bcd]` (a seconds digit written one pass late), with the worst seek
lag up from 4,439 to 6,204 cycles. Nothing in the logic had changed. The fix is layout, not code:

- Code that runs on an event, not every pass (`dp_press`, `dp_ladder`, `dp_fire`, `scr_edge`,
  `scr_jump`, `lin_mount`, `lin_pts`), is marked `FW_COLD` (`noinline, cold`) and so lands in
  `.text.unlikely.*`. `dpad_pass` and `lin_events` are `noinline`, so their early returns
  touch few lines.
- `link.ld` places `.text.unlikely*` ahead of the hot text (as GNU ld's default script does),
  so the hot path is one contiguous run after it: `main` is now 1,432 bytes.

All four gates pass again. The worst seek lag is 6,117 cycles (bound 8,000), against 4,439
before dpad. The rest of the difference is real per-pass work (`dpad_pass` every pass), not
thrash. The hot span (`main` plus the per-pass helpers) is ~3.9 KB, still over 2 KiB, so
each new module adds to it. ⚠ **Rule for each later port:** mark event-only code `FW_COLD`,
check `player.map` for what landed in the hot run, and watch the scrub gate's lag figure: it
is the most cache-sensitive measurement on the bench. If the hot run outgrows the cache for
good, the option is a larger I-cache (~1 M10K per doubling, against the M10K ledger). Decide by
measurement.
**The measurement (seek_time port, 2026-12-25).** A per-PC profile of linrate's worst pass:
`lin_jobs` took 2,131 cycles, of which its 13 multiplies and divides account for ~750. Most
of the rest are refill stalls (~10 cycles per instruction on lines just fetched). The pass
executes ~3.6 KB of code against a 2 KiB direct-mapped cache, so nearly every line is
refilled every pass, and the worst pass is decided by where functions land. Each port moves
the worst pass by ±400 cycles, and adding or removing code moves it either way. ⏳ The options
for the maintainer:
- **(a)** a 4 KiB I-cache: about +2 M10K (the seek port frees 3 net), and regenerating
  VexRiscv (SpinalHDL + sbt, not installed here) with its gates and a fit;
- **(b)** a budget that reflects the requirement: 5,400 is a sixth of the HUD's ~1.2 ms
  reload, so it has a 6× margin;
- **(c)** keep shaving per port, accepting that layout makes it a lottery.

**Decided (maintainer, 2026-12-25): (a), a 4 KiB I-cache.** VexRiscv was regenerated with
`--iCacheSize 4096` and nothing else changed (`dvd/cpu/README.md` has the provenance and the
reproduction check: the same command at 2048 rebuilds the committed 2 KiB core byte for
byte). The diff is the cache alone: data bank 512 → 1,024 words, tags 64 → 128 lines, one
more flush-counter bit (the boot-time flush takes 128 cycles, was 64). With the firmware
unchanged, the worst pass per bench:

| Bench | 2 KiB | 4 KiB |
|---|---|---|
| `fw_linrate` | 5,418 | 4,394 |
| `fw_dpad` | 3,792 | 2,963 |
| `fw_scrub` | 3,840 | 2,639 |
| `fw_xform` (update) | 3,092 | 2,258 |

**The 4 KiB fit (SEED 13, `DVD_fwspike_20261225_1147`): timing-clean** (clk_dec 94.3/91.48,
clk_mem 94.88/97.13), 41,339 ALMs needed, **548 M10K (+2)**, 86 DSP; `fw_cpu_sys` 898.8 ALMs
(902.5 before: the cache costs memory, not logic). The seek HIL script on .149 reads the same
previews, landings and `tmap 1` as the 2 KiB build, within the screenshot's ~1 s.

The hot span (~3.6 KB) now fits, so the layout lottery is gone for now. The `FW_COLD` rule
above still holds: each port adds to the hot span, and 4 KiB is the new ceiling.

### 4c. Phase 3, step 1: cold code in DDR3 (XMEM)

Built because §4a's condition was met (above). The pieces, each with its own bench:

- **`dvd/ram2_arb.sv`** (`bench/dvd/run_ram2_arb.sh --red`): `ram2` gets a second master. A =
  `dts_cb_mem` (single-beat reads and writes, one read in flight), B = the firmware. Round robin
  when both ask; the grant is held while the slave stalls a command (Avalon: the command must
  not change under `busy`). Responses are routed by a 4-deep owner FIFO of {owner, beats},
  because f2sdram returns reads in order; `own_ovr` is a sticky overflow flag, never silent.
  Writes are single-beat only. Bench: a dts-like A (single beats, write runs of 2–8 back to back,
  which is what made fixed priority visible) against a firmware-like B (4-beat reads); 6
  mutations.
- **`dvd/fw_xmem.sv`** (`bench/dvd/run_fw_xmem.sh --red`): the image follows
  `dts_decoder.md` D4. It is the power-up contents of `spu_decode`'s `spubuf` (53,248 bytes,
  written before it is read in normal use). At configuration, pass 1 reads it through the
  host's own read port (one byte per three cycles, ~6 ms: the host read has two edges of
  latency, the first build assumed one and shifted every byte), writes it to DDR3 at byte
  `0x3081_0000` (the retired HPS audio ring's region, after the DTS codebooks' 64 KB) and sums
  it as little-endian words. Pass 2 writes zeros back over the host, so `spubuf` ends exactly
  as before this feature: `spu_decode` bounds its reads by `SPU_CAP`, not by a unit's size, so
  a malformed unit can read bytes it never wrote and must not find code there.
  `copied`/`scrubbed` have no reset term (D4 rule 1): a reset mid-copy restarts the copy (it is
  non-destructive); a reset mid-scrub resumes the scrub; nothing ever copies twice. The CPU is
  held in reset until `copied`, `spu_decode` until `scrubbed`. **Never silent:** the image's
  last word balances the sum to `0xF1A5C0DE` (non-zero, so a dropped init file that reads all
  zeros fails it); `xok` and `sum` go to telemetry, and the firmware checks `xok` before it calls
  anything in the window.
  The CPU side is a one-line buffer (32 bytes = a 4-beat burst) that acks each word as soon as
  its beat arrives, so an I-cache refill streams. The image is read-only; the line is never
  invalidated.
  **Two hosts since 2026-12-28** (`feature/vcd-player`): the image is the window's whole
  read-only part, 80 KiB (64 KiB on the first day). Its first 53,248 bytes are `spubuf` (`xmem.mif`);
  the last 28,672 are the first 114,688 entries of `spu_decode`'s 2-bit bitmap (`xmem2.mif`, four entries a byte, low
  bits first), which had no contents to lose and costs no block RAM. The two share the
  `h_raddr`/`h_waddr` nets, with their own data (`h_q2`) and scrub enable (`h_we2`); the copy
  takes ~19 ms (twelve cycles a byte there). Zeroed after it like `spubuf`: the bitmap also
  powered up as zeros. Quartus 17 infers both init files (`Inferred altsyncram`, `DVD.map.rpt`).
  The bitmap has 414,720 entries, so the image can grow by another ~72 KB without a new block:
  widen `XBYTES`, the `h_*addr` nets, `i_x`/`d_xro` in `fw_cpu_sys` and `link.ld`, each held to
  the others by `check_fw_xmem_wiring.py` [const]. What it costs is XDATA, which starts right
  after the image (`0x4001_4000`, 880 KiB since then). The bench's `-DFULL` mode runs the real
  sizes: the small one cannot see an address one bit short.
  Bench modes: normal, host all zeros, reset mid-copy, reset mid-scrub, one corrupt byte; arms
  `copy` (DDR3 = image, byte for byte), `sum`, `scrub` (host zero; CPU held; no ack before the
  copy, including a read posted from reset), `read` (I-cache-like refills and scattered reads),
  `dts` (A's traffic stays correct throughout); 10 mutations.

- **A core reset does not reach f2sdram**, so nothing already out on `ram2` may be cleared by
  one: `ram2_arb`'s grant hold and owner FIFO, and `fw_xmem`'s pending command and line fill,
  have power-up values only (a mid-copy reset in the bench lost a DTS read's owner). `fw_xmem`'s
  passes take a synchronised reset. Bench mode 5 resets during fills and stalled commands,
  and a `[cmd]` arm holds B's command still under busy across them.
- **The host** (`spu_decode`): `h_own` gives the copier spubuf's read port and a zeroing write
  port, and holds the decode FSM in reset; spubuf's `ram_init_file` is `dvd/fw/xmem.mif`. The
  xmem bench runs once more with the real `spu_decode` as host (`-DSPU_HOST`), its decoder fed
  garbage while it is owned.
- **The CPU's window** (`fw_cpu_sys`): byte `0x4000_0000`, 80 KiB (`0x1000_0000` is the spike
  images' MMIO). Instruction refills and data reads share one outstanding request into
  `fw_xmem`'s port, data first, owner held to its ack; a write there is acked and dropped.
- **Toolchain** (`dvd/fw/xmem.h`, `link.ld`, `tools/fw_mif.py --xhex/--xmem`): `FW_XMEM` puts a
  function in `.xtext`, linked at the window (81,916 bytes: the image less the balancing word).
- **`gp` points at the VCD player's structs** (`FW_XGP`, `.xdata.gp`, `__global_pointer$` in `link.ld`; 2026-12-28). `pb`, `sb` and `vc` are
  in DDR3 and used all through the player's code, a `lui` and an access each time; within 2 KB of `gp` the linker drops the `lui`. That gave
  276 bytes of a full image back. gcc never uses `gp` itself, and `start.S` sets it at every reset. Use it for more state before cutting code.
- **`FW_LINE`** (`xdata.h`) starts `ov_col`, `hud_popup2` and the `ov_txt*` turns on a cache line. Code that only shrank elsewhere had moved the overlays against
  the main loop in the 4 KB cache and taken the worst HUD pass from under 5,400 to 5,661 cycles. After any change of size run `run_fw_hud.sh`;
  a pass just over budget is this first, not new work. (Again 2026-12-31: `cdtext.h` took seed 2 from 5,357 to 5,654 in a DVD's
  HUD, where none of its code runs; aligned, the worst of ten seeds is 5,209.)
  objcopy splits each ELF into the TCM `.hex` and the `.xtext` image; `fw_mif.py` pads it,
  appends the word that balances the sum, and writes `xmem.mif` byte-wide with zero runs
  compressed (144 bytes). TCM↔XMEM calls are auipc+jalr. The benches get the image's XMEM half
  automatically (`fw_sim.sh` passes `+XHEX` for the bench's `FW_HEX`) through a behavioural
  line model (`bench/dvd/fw_xmem_bm.svh`, 10-cycle miss latency).
- **Measured** (`run_fw_cpu.sh` [xmem]: `bench_pgc` with `parse_pgc`/`fold` and fold's constants
  in XMEM, on the spec-maximum PGC, in the same subsystem bench): **220,468 cycles from DDR3
  against 234,678 from the TCM**, 45 line misses (the 1.4 KB of code, once each); 221,308 at a
  40-cycle miss latency. Cold code from DDR3 is *faster* here: the single-port TCM made
  instruction refills queue behind data, and the window takes them off it.
- **The pilot:** A-B's `ab_press` (116 bytes) runs from DDR3, called only while `fw_xok()`
  (IN_SYS [0] = `fw_xmem.xok`). `fw_ab_tb` [xmem]: the window really misses, and with xok low a
  press does nothing (the oracle's press is masked too, so [state]/[evt] hold it to that).
- **Never silent:** telemetry is full (32 words, word 26 all assigned), so word 26 [5] became
  "firmware fault": `fw_io_err | (copied & ~xok) | ram2_arb.own_ovr` (`fw_fault` in emu.sv; the
  Main's JSON key stays `fw_io_err`). The sum itself is not exported.
- **Wiring:** `tools/check_fw_xmem_wiring.py --red` (16 mutations): the arbiter's two masters and
  the pins, the host ports, the CPU hold and window, the constants that live in four languages
  (window, host size, magic, DDR3 region clear of the codebooks), and the fault's terms.
  `check_dts_wiring.py` follows dts_cb_mem to the pins through master A.

**Fit** (`DVD_fwspike_20261226_0104`, SEED 13): timing-clean (clk_dec 90.78 / 92.42 MHz,
clk_mem 98.44 / 99.5; `clock_check` PASS), **41,024 ALMs (+99 against the A-B build), 548 M10K
(+0)**, 86 DSP. By entity `fw_xmem` 226.8 ALMs (its line buffer is in registers: an MLAB would
take most of that back), `ram2_arb` 59.4. The map report infers spubuf as one 53,248 × 8
simple-dual-port M10K group with `INIT_FILE dvd/fw/xmem.mif`.

**HIL** (.149, the branch's Main `MiSTer_DVDcss_hil_6063dff8`, which exports word 26 [5] as
`fw_io_err`): the A-B script on Black Hawk Down runs identically to the control (A SET → ON →
a 12 s loop, Clear plays on, Next Chapter cancels), so the copy, the checksum and the window
work in silicon, with `ab_press` fetched from DDR3. *Ultimate T2* through `audio_check`: the DTS
track plays at −33.2 dBFS RMS (−32 when DTS was first verified), the AC-3 tracks audible;
telemetry `dts_copied 1, dts_ok 1, dts_sum 6e6f7b8d` (the codebook checksum unchanged beside
the new master), `fw_io_err 0`, 0 refused, 0 lates / drops.

⏳ Next: the reader's parse states (phase 3 proper), cold code in XMEM, against the contract
in §4d.

### 4d. Phase 3: the firmware↔reader contract (written before any code, §3's rule)

The reader's parse states move to C as **jobs**. The reader keeps the sector pump (`S_SECREAD`,
the IFO header gate, `S_STREAM`, the extents, the junctions) and every register a later state
reads. The firmware takes the decisions a parse arm made, and writes their results back into
those registers. This section is the contract both sides are written and gated against.

**The job handoff.** A state that used to start a parse now enters **`S_FW`** with a job code
(`fw_job`), opens the job (`fw_on`) and increments an 8-bit job sequence number (`fw_seq`). The
reader does nothing in `S_FW`. It waits for the firmware, which polls `JOB` once per loop pass:

- `CLAIM(seq)` makes the firmware the job's owner (`fw_wseq <= seq`). **Every write is dropped
  unless `fw_on & fw_wseq == fw_seq`.** A `start` (a new mount or eject) or reset closes the job
  and the next job gets a new number. So a firmware pass that was still working on an aborted
  job cannot write into its successor, however late its writes land.
- `READ(lba)` (only in `S_FW`): the reader reads one whole sector through the unchanged
  `S_SECREAD` (`sec_base = lba`, `sec_off = 0`, `pb_skip`, `fetch_ret = S_FW`) and returns to
  `S_FW` with the sector resident in `parse_buf`. `JOB.busy` is high until then. The firmware
  waits for it inside the pass's slice and yields when the slice is spent (amended
  2026-12-26, §4f: yielding at every READ cost a main-loop pass per sector). What the
  other modules wait is still bounded by `RD_SLICE`, whether the job computes or waits.
- `GO(code)` closes the job and moves the reader to the state the code names. Each job has a
  short list of legal codes. **Any other code goes to `S_ERROR` and sets `fw_bad`, a term of
  telemetry word 26 [5] (`fw_fault`).** It is never silent.
- Register writes (only while the job is owned) set the reader registers the job owns. The list
  for each job is below. `ext_mem` and `gmem` are written through staged words and a strobe
  with an index, which is the same single write port each memory has today (`ext_mem`'s note:
  one write site, or Quartus 17 stops inferring the M10K).

**The window** (CPU bytes `0x2000_0000`–`0x2000_3FFF`, word accesses only; served by `fw_io` as
an external window with a variable-latency ack, so the reader answers in its own time):

| Address | R/W | |
|---|---|---|
| `0x2000_0000 + 4i`, i < 2048 | R | `parse_buf[i..i+3]` (wrapping at 2048), byte i in bits [7:0]: an unaligned word, so a shadow fetch at any offset is one load per 4 bytes. Valid only while the job is owned and the reader is in `S_FW`, where the read port is otherwise idle: four sync reads back to back, 5 cycles. Otherwise it reads 0; while the job is owned but a read is in flight, it also sets `fw_bad` (a stale slice of an aborted job reads 0 legally) |
| `0x2000_2000` `JOB` | R | `{on, busy, 14'd0, seq[7:0], job[7:0]}` |
| `0x2000_2004` `CLAIM` | W | the job sequence number being claimed |
| `0x2000_2008` `READ` | W | an LBA (owned, in `S_FW`) |
| `0x2000_200C` `GO` | W | the next-state code (owned) |
| `0x2000_2010` `PBSEC` | R | the sector resident in `parse_buf` (`pb_sec`) |
| `0x2000_2020 + 4k` | R | the job's inputs (`total_blocks`, `{title_sel, vm_mode}`) |
| `0x2000_3000 + 4k` | W | the job's register writes |

**Who flushes.** No job touches the stream. Flushes, the seek/jump pipeline and the junctions
stay in logic, and a job is only entered from a state that is already past them (the mount
probe today; for later jobs, a jump's parse after `jump_go` has cut the stream). The firmware
never sees a flush in the middle of a job. (Job 7 is the exception, §4j.) A `start` aborts the job, and the seq rule above
handles the race.

**Exactness.** The firmware reproduces the reader's sector reads exactly: the same LBAs in the
same order, including the reads that the reader's 45-byte shadow fetch (`S_FETCH`) makes when it
runs past a sector's end (`fetch_cross`: the shadow refills `parse_buf` with `pb_sec + 1`, and
later fetches read the new sector). The C fetch helper mirrors that rule byte for byte, quirks
included. The reads are on the reader's output ports, so the trace gate below sees them.

**Pass budget.** A job step returns before `CYCLES` has advanced by its slice (8,100 cycles, 300 µs),
so one pass still fits `fw_pass.svh`'s budget. A directory sector of ~60 records takes several
passes. Job code is `FW_XMEM` (it runs at mount and on a jump, never per sector). Without the
image (`!fw_xok()`), a job goes straight to its error code (the mount: `iso_error`), and
`fw_fault` is already set.

**Verification.** The old reader stays as the oracle: `run_reader_regress.sh`'s 53 arms, the
`main` baseline traces, and every per-feature gate. The CPU cannot be cycle-identical to the
FSM, so the trace comparison becomes **untimed** (`tools/reader_trace_cmp.py`). The sequence of
whole-vector output states must match, time stamps dropped. One relaxation is allowed: a
transition that the RTL made in one cycle may arrive as several partial steps, provided each
intermediate state holds every bit at either its old or its new value. Reordered transitions,
a missing or extra value on any port, and a different sector read all still fail. The reader
benches run the real player image on the CPU in the loop (`bench/dvd/reader_fw.svh`). Its clock
runs only while a job is open, because Icarus simulates VexRiscv at ~18k cycles/s and a reader
bench runs up to ~8 M cycles. That gating is the bench's only liberty. Each reader bench
includes `bench/dvd/reader_fw_mods.svh` (the module definitions, ending in `` `resetall `` so
VexRiscv's `` `timescale `` reaches nothing) on its first line and `bench/dvd/reader_fw.svh`
before the reader, with repo-root paths, so the 26 per-feature runners
that compile reader benches needed no edit.

**Job 1 result (2026-12-25).** All 53 arms: every verdict matches the `d0599750` baseline and
every trace is untimed-equivalent. The mount walk takes ~95k CPU cycles on `iso_reader_real`'s
image (~3.5 ms at 27 MHz). The RTL walk took a few thousand, which is invisible next to a
disc's spin-up but not to a bench. Nine arms first differed, and every one was the bench, not
the reader. Both trees were fixed the same way, and the fixes are bench-only:
- **A fixed cycle count that assumed the mount's length** (`iso_reader_angle` D/G,
  `iso_reader_branch`, `iso_reader_mount` [2], `iso_reader_cluedo_menu`'s first settle). The
  angle bench scrubbed a reader that was still mounting, which made 3 real-looking FAILs. These
  waits now trigger on stream progress (bytes, served reads, the first PGC load), at the point
  where the old count landed.
- **A posedge poll that races a posedge `always` block** (`iso_reader_autoptt`'s `cap_n`,
  `iso_reader_mount` [3]'s `sd_ack`). The stimulus after the poll moved a cycle with the
  simulator's process order, which the CPU box's extra processes changed. These now poll on
  the negedge.

Speed lessons from getting the walk from ~10× the budget down to this, all from VexRiscv_Lite's
costs: read the window a word at a time (unaligned, 5 cycles), never byte by byte; compare
names a word at a time; no shifts or multiplies in a loop (1 bit per cycle, ~34 cycles); and
`always_inline` the small helpers that XMEM code calls, because a TCM helper and its XMEM
caller can collide in the direct-mapped I-cache.

Fit (SEED 13, timing-clean): 40,908 ALMs, −116 against the XMEM fit. `dvd_iso_reader` is
4,870 ALMs (5,072 in v0.12.0), and `fw_io` gained the window. M10K is unchanged at 548.
The mount walk was one of the reader's smaller groups, and the window is paid once, so later
jobs save more per job. HIL A/B against the XMEM build gave the same result on seven mounts
across every format the walk touches (DVD ×3, DVD-VR, SVCD, a flat `.vob`, a `.wav`), with
the firmware fault bit at 0.

**Job 1: the mount walk** (`JOB_MOUNT`, from `S_CHK_RAW`'s ISO branch; replaces `S_CHK_VD0`,
`S_CHK_VD1`, `S_WALK_ROOT`, `S_WALK_VTS` and the group close at the top of `S_FINALIZE`):

- Reads volume descriptors 16..32, the PVD's root record at 156, the root directory for
  `VIDEO_TS`, and `VIDEO_TS` itself. The LBAs are exactly the RTL's.
- Writes `iso_mode`/`iso_error`; `vmgi_lba` + `vmgi_found`, `vmgm_vob_lba/blk`, `vmgi_bup_lba`;
  each extent (`ext_mem[all_n]`) and `all_n`; each closed group (`gmem[grp_count]`) and
  `grp_count`; `best_base/cnt/ifo_lba/bup_lba/vtsn`, `best_mnu_blk/vts`. The writes are made at
  the record where the RTL made them, so the output trace sees the same values in the same order.
  `best_total`, the open group (`grp_*`), the pending VTSI/BUP/menu records, `dir_*` and `vd_lba`
  become firmware variables, and the reader loses them.
- `GO`: `FINALIZE` (the rest of `S_FINALIZE`: `nav_ready`, the title-entry probe, the title
  pick), `FLAT` (not ISO9660: `S_FLAT_INIT`), `ERROR` (`S_ERROR`).
- ✅ Closed by phase 6 job 1 (§4q). A known gap, unchanged by the port: `ext_mem` held 100 title VOBs (`MAXEXT`), and a VOB past
  the 100th is skipped silently. The table's comment says that covers the spec maximum, but it
  confuses 99 VTS with up to 891 title VOBs. Recorded in "Design to the DVD spec maximum" terms:
  the fix (a firmware-side table or a wider M10K, and a visible flag) is a decision for after
  the port, not hidden inside it. **Decided (maintainer, 2026-12-26): plan for the spec maximum (891
  title VOBs), not a priority.** It is scheduled after the phase 3 jobs. Since the mount walk is
  firmware now, the likely shape is a firmware-side extent table in XMEM-backed DDR3 with the
  pump fed one extent at a time, and a telemetry flag if a disc ever exceeds even that.

### 4e. Phase 3 job 2: the PGC walker's three walks (contract, written before any code)

The byte walker (`S_WALK_RD`/`S_WALK_CAP`, about 250 lines plus the cell-walk side block) is
entered from three places, and each becomes one job on §4d's protocol: same window, same
claim/READ/GO, same ownership rule, same `fw_bad`. The RTL keeps every state on either side
of the walker. What moves is the walk itself, plus the arithmetic that exists only for it.

| Job | Opened where the RTL set | GO (legal codes) | Firmware writes (reader outputs in **bold**) |
|---|---|---|---|
| 2 `JOB_PGCHDR` | `wphase <= P_ACTL` (after `pgc_ctl_valid <= 0`) | `CELLCHK` → `S_PGC_CELLCHK` | **`pgc_ctl_*`** strobes (32 audio + 32 subpicture words), **`next/prev/goup_pgcn`**, `pgc_still_time`, `cmd_tbl_off`, `prog_map_off16`, `cell_pb_off16`, **`pal_*`** strobes (not in First Play), **`cmd_nr_pre/post/cell`**, `cc_first`, **`cmd_*`** strobes, `fx_mem`, `link_pgcn_u/c`, **`pm_*`** strobes, `jcell_l` |
| 3 `JOB_CELLS` | `wphase <= P_CELL` | `DONE` → `S_PGC_DONE` (the RTL sets `cell_count <= nr_cells` on the GO, as the last byte did) | `cell_first/last/lv/start/meta/cat_mem[i]`, **`cellf_we/idx/rbn/secs`**, **`cellf_lwe/last`**, **`title_first/start/last/end_rbn`**, `run_secs` (= **`title_secs_o`**) |
| 4 `JOB_PTT` | `wphase <= P_PTT` | `DONE` → `S_PTTLD_DONE` | `ptt_mem[i]`, `ptt_hit` |

**Inputs** are read from new read-only window registers (`0x2000_2014`+): `pgc_sec`,
`pgc_off`, `dom`, `nr_cells`, `cmd_nr_pgm`, `use_jcell`, `jpgn_l`, `want_pgcn`, and for job 4
`ptt_srpt_lba`, the `ttu0` offset and `cnt_c` (the RTL still computes those in `S_PTTLD_OFF`;
moving that arithmetic is a later step). The firmware computes every walk address itself
(`pgc_wsum`, `walk_sec_w`, the shared walk adder) and reads sectors with READ.

**Output order is the contract.** These walks drive reader output ports, so the trace sees
every write. The rules:
- **A strobe is one register write.** A table strobe's label carries address and data in one
  word, and the reader sets address, data and `*_we` in the same cycle and clears `*_we` on the
  next, exactly as `S_WALK_CAP` did. `pgc_ctl` and `cmd` addresses plus data fit in 32 bits,
  so one write each.
- **A field the RTL wrote byte by byte is written byte by byte.** `next/prev/goup_pgcn` took
  their high byte and low byte on different cycles, so the trace holds the half-written value.
  The firmware writes them through byte labels in the same order. Untimed comparison allows a
  one-cycle transition to arrive in parts, but it does not allow two transitions to merge.
- **Writes the RTL made in one cycle may land in any order inside that step** (e.g. byte 11 of
  a cell record: the `cellf_*` strobe, `title_first/start_rbn` and `run_secs`). Each bit
  changes once, which the comparator's partial-step rule accepts. The strobe goes last, so a
  consumer that latches on `cellf_we` sees the finished values, as it did.
- `fx_mem`, `link_pgcn_*`, `jcell_l`, `cc_first`, the offsets and the cell memories are not
  ports. They are written before the GO, with no order beyond that.

**What leaves the reader:** the walker states and `wphase`, `walk_sec/off/idx/left`, `wacc`,
`cell_bi/wi`, `cmd_b0/b1/b6`, `nr_*16`, the `*_c` capture registers, `pt_c`, `run_eltm`,
`blk_eltm/secs`, the BCD adder `run_eltm_add`, `cmd_fixed_w`, the still heuristic
(`heur_*`, `eff_still_w`, the 30× compare), `pb_dur_w` and its frame round-up, and the
walk-only terms of the shared `pgc_woff` adder. `bcd_secs_w`'s multipliers stay while
`dur_scan` still uses them. The firmware has one C implementation of the BCD sum and the
round-up, checked against `tools/` models in a host unit test before any bench.

**Spec maxima** carry over unchanged: 255 cells (`MAXCELL`), 511 commands with the
255-per-class clamp the RTL applies, 32 subpicture and 8 audio streams, the program map's
99 programs, `PTT_CAP` chapters. The firmware's loop bounds are those constants, and a value
past one is clamped exactly where the RTL clamped it (the trace proves it).

**Budget.** A spec-maximum PGC (255 cells × 24 B, 511 commands × 8 B) is ~10 KB of walked
bytes. At word reads that is ~2.5k window reads, with the pass slice (§4d) bounding each pass.
The cell walk is the hot loop: one record per iteration, word-aligned where the record is.

**Verification:** the same as job 1. All 53 `run_reader_regress.sh` arms must be verdict-equal
and untimed-trace-equivalent to `d0599750`, plus the per-feature runners, a mutation arm per
new label in `check_fw_reader_wiring.py`, then the fit, then HIL (menus, angles, a
seamless-branch disc, chapter skips).

#### Job 2 result (2026-12-26, sim)

- **As built** (`dvd/fw/rd_walk.h`): the byte walk is an exact port of the walker, a phase
  per table, firing each byte's writes where `S_WALK_CAP` did. Records are kept byte-swapped
  (`rb.b[i ^ 3]`), so a BE u32 field is `rb.w[]` and a BE u16 `rb.h[]`, with no shifts. Two
  contract details changed in the writing: `cmd_tbl_off`, `prog_map_off16` and `cc_first`
  stay in the firmware (nothing in the RTL reads them any more), and `cell_count` lands with
  the last cell's strobe (label 43C bit 17), not with the GO. The first regression showed it
  one step late on all 43 arms that load a PGC.
- **Equivalence:** all 53 arms verdict-equal and untimed-trace-equivalent to `d0599750`, before
  and after the prune and the record paths below. The two differences on the way were the
  benches', fixed in both trees: `iso_reader_menudrain`'s sink, a free-running 64-in-512
  window whose phase against the stream moved with the boot's cycle count (it now counts only
  offered bytes), and `iso_reader_vm`'s `wait_bytes`, one more posedge poll of a blocking
  posedge count (§4d's race rule), which the record paths' new event order exposed.
  A 54th arm, `iso_reader_pgcmax` (below), compares the spec-maximum PGC against the RTL
  walker. Its command and cell tables straddle five sector ends, so it is the arm that
  exercises the byte walk and the record paths together.
- **Pruned from the reader:** the walker states (codes 23 and 31 are free), `wphase`,
  `walk_*`, `wacc`, the cell capture registers, the command-byte latches and `cmd_fixed_w`, the
  still heuristic, the prefix-sum adder (`run_eltm_add`), the frame round-up, and the walk
  address adders. Verilator's unused-signal list is back to the baseline's own, plus job 1's
  `all_n` and `best_mnu_blk`: the firmware still writes them, and nothing reads them. The
  rationale comments (angle-block siblings, Weakest Link's frame rounding, libdvdnav's still
  heuristic) moved into `rd_walk.h` beside the code.
- **Speed.** `bench/dvd/iso_reader_pgcmax_tb.sv` walks a PGC at the reader's bounds: 255
  cells, 511 commands, 99 programs, the full control tables. It checks every write count and
  the derived values. Cycles at 27 MHz, against the RTL walker's ~2 cycles a byte (~21k):

  | firmware | header + commands | 255 cells | total |
  |---|---|---|---|
  | first port (byte walk) | 394k | 1,056k | 54.5 ms |
  | + shift-free BCD, record paths, hot section, whole header | 235k | 441k | **25.7 ms** |
  | same, slice unbounded (for scale) | 175k | 280k | 17.6 ms |

  A small PGC's header job went 22.8k → 5.2k cycles (0.85 → 0.19 ms), which is what a menu's
  chain of PGC hops pays per hop. A 60-cell feature PGC is ~3–4 ms. What made the difference,
  in order:
  1. **Shifts.** The BCD prefix sum spent ~700 cycles a cell on shifts by 8–28. It is now
     byte-wise with the carry kept apart, and `bcd_secs` uses digit tables instead of five
     ~33-cycle multiplies. A union kept in registers is packed with shift pairs, so the meta
     and strobe words are built in a `volatile` buffer. All three are host-tested against the
     word versions they replace (2M sums, every hh:mm:ss, every frames byte: 0 differences).
  2. **Whole records.** A cell record, a command, PGC@12..233 or the program map that lies
     inside the resident sector is taken at once, since no READ can fall inside it. The byte
     walk keeps the records that straddle a sector end.
  3. **The I-cache.** With `wk_byte` inlined, `wk_step` was 4,124 bytes, bigger than the
     cache. The hot set (`FW_XHOT`, `.xtext.hot`, linked first) is now ~2.8 KB contiguous.
  4. **The slice.** What remains is the main loop and the walk evicting each other at every
     300 µs slice (2,642 XMEM misses at 8,100 cycles; 1,069 at 27,000, which would give
     19.5 ms; 612 unbounded). The slice stays at 300 µs (maintainer, 2026-12-26): the gain is
     real only near the spec maximum (real PGCs measured ≤ 56 cells walk in a few ms either
     way), and the change is one firmware constant (no refit). Revisit if a real disc's walk
     passes a frame, or if a later job chains several walks per jump.
- **The gate:** the spec-maximum case is over a frame (25.7 ms), but the gate is measured on
  discs, below.

**Job 2 fit and HIL (2026-12-26).** SEED 13 came in MARGINAL (clk_dec 84.37, clk_mem 80.9);
SEED 7, the sweep's first, is timing-clean: clk_dec 89.75/88.99, clk_mem 98.97/102.32
(@100C / @-40C), `clock_check` PASS (0 fail, 0 warn). 39,086 / 41,910 ALMs (93 %) on SEED 7,
548 M10K. By entity `dvd_iso_reader` is 4,409 ALMs (4,870 after job 1, 5,072 in v0.12.0):
−461 for the walker; `fw_io` 610, `fw_xmem` 191, the CPU 907, all flat. The device total
moves ±2k between seeds (40,683 on SEED 13 for the same netlist), so the per-entity figure
is the one to compare. `releases/DVD_fwspike_20261226_0824.rbf`.

HIL on .149:

- **Seven mounts** (the job 1 script, DVD ×3, DVD-VR, SVCD `.cue`, a flat `.vob`, a `.wav`):
  identical to the job 1 build's run, rates, lates, flags and screenshots.
- **Latency, `fw_bench`, same day:** the job 1 build (control), then job 2, on Castle in the
  Sky (angles), I, Robot and AVP (seamless branch), plus a fresh v0.12.0 set on Castle. Every
  `parse` row, the firmware's share, is inside v0.12.0's own spread: Castle's first Menu
  (~10 hops) 190.8 / 195.6 ms p50/max against 183.8 / 190.9 (control 192.0 max), Menu again
  6.4 against 5.7, the button jump 10.7 / 44.8 against 39.8 / 44.4, the mount 60.3 against
  58.0; I, Robot's Menu chain 74.0 / 101.7 against the control's 84.1 / 98.1; AVP's mount
  254.6 against 258.8. One 214 ms first-Menu rep in 25 did not recur in a further 10.
- ★ **The gate's floor needs pooling.** v0.12.0 scored against itself fails the one-frame
  gate on 12–19 rows per disc: `pic1` moves 20–140 ms between two baseline sets, and Castle's
  button `parse` has a ~42 ms mode (6 of 9 reps today) that the first baseline's 4 reps never
  hit. With one floor set of 5–10 reps, `fw_bench compare` flags `pic1` rows in both
  directions on probes the change does not touch (time seeks, chapter skips).
  **Pooled floor (built):** `fw_bench compare --floor B2 --floor B3 ...` takes the threshold
  from the largest spread between any two base sets (selftest: a third set's slow mode is
  absorbed; a pool that used only its first floor fails the arm). On Castle with three
  v0.12.0 sets it clears most rows, and what is left is a **rare slow mode**, not a shift:
  time-seek `pic1` bodies sit at ~556–598 ms on every build, with occasional reps +80–130 ms
  (v0.12.0 on `ts0`/`ts1`: 670–718, 626–635). On `ts2` v0.12.0 missed it in 15 reps and the
  firmware builds hit it 4 times in 35 (the job 1 control too, so not job 2's; p ≈ 0.3 at a
  shared rate). Castle's button `parse` has the same shape (a ~42 ms mode, 6 of 9 v0.12.0 reps
  today, 0 of 4 two days earlier). ⏳ Before the merge gate: score a bimodal measure by its
  slow-mode rate over 30+ pooled reps per side, not by `max` of 10.
- ★ **Baselines go stale, and reps cluster (2026-12-27).** The 5-rep sets of the build with phases 3 and 4 in failed the
  gate mostly on the mount. v0.12.0 re-measured the same day was as slow (AVP's mount parse: median 320 ms, against
  251 three days before), so **a base set counts only if it was taken interleaved with the build it judges**. Done that
  way with a mount-only scenario (`fw_bench run --scenario mount`): AVP, 32 reps a side, parse 320 against 326 ms and
  first picture 351 against 362, inside the gate; I, Robot's directory walk, 72 against 40 reps, 79.1 against 78.8 ms.
  At 32 reps I, Robot had shown +28 ms, which was two runs of slow reps landing on one side: reps come in clusters, so
  swap the builds every few. The firmware's own cost is about 1 ms a PGC hop, 5 ms over a whole mount.
  The chapter-skip and time-seek first-picture rows (+20–40 ms at 5 reps) got the same treatment: AVP, 24 reps a side,
  swapped every 4, medians in ms, v0.12.0 against the firmware (`23378be5`). Chapter skips 702/710, 660/666, 619/619,
  619/619; time seeks 721/729, 585/575, 577/576, 655/646. **No shift**: the 5-rep rows were clustering.
- ★ **Menus and buttons (2026-12-27).** Interleaved, 24 reps a side, three discs, against v0.12.0 with the bench
  events. First picture, median / upper quartile in ms, base then build: Castle's first Menu 200 / 202 and 202 / 206,
  Menu again 96 / 98 and 95 / 108, its button jump 23 / 69 and 14 / 24; I, Robot's first Menu 212 / 220 and 212 / 225,
  its button jump 19 / 31 and 18 / 34; Thayer's Quest's four jumps 13–100 and 9–97. A highlight moves inside the
  bench's 1 ms resolution on both. Thayer's mount, 40 reps a side over two sets, has the
  same median (249–254 ms on both) but 5 firmware reps over 370 ms against none. The extra is one step, the last
  PGC to the first stream PTS (166 ms instead of 10), a read stall of the share: over the three discs' mounts it
  exceeds 150 ms in 18 of 88 base reps and 17 of 88 firmware reps, so it is not the build's.
- **Again on the final build (2026-12-27), because the stream hold (§4n) touches menus.** Castle, I, Robot and Thayer's Quest,
  12 reps a side: level, except I, Robot's first Menu at 197 against 218 ms median. A fresh 32 a side, order swapped each round:
  208 against 214, p95 235 against 239, max 244 against 266. Inside the gate: v0.12.0's own three sets differ by 34 ms in
  max. A small real cost is likely all the same: `parse` is ~9 ms up in the mean over the 44 reps, ~1 ms for each of the chain's hops.
- **`hil_suite` quick tier** against the job 1 build: 14 checks, 0 regressions (Dragon's Lair
  2 and 20th, Mad Dog ×2, Thayer's Quest, Time Traveler, The Weakest Link; no picture-dead
  gaps on either arm).

### 4f. Phase 3 job 3: the PGC lookup (contract, written before any code)

Every PGC the reader plays is found the same way: a PGCIT (a title's `VTS_PGCIT`, or a menu
language unit's), then an SRP (taken by number, or scanned for an entry), then the PGC header
sector. Menu jumps reach the PGCIT through the PGCI_UT and its language units. Auto's
longest-PGC scan (`dur_scan`) and the chapter-table reload (`dur_pick`/`ttn_pick`) run inside
the same loop. These states move: `S_UT_HDR`, `S_LU_EVAL`, `S_PGCIT_HDR`'s decision,
`S_SRP_FETCH`'s read, `S_SRP_EVAL`, and `S_PGC_HDR`'s `dur_scan` arm.

**The seam is the three states every caller already enters**, so no caller changes:

| Job | Opened where the RTL entered | It starts with |
|---|---|---|
| 5 `JOB_UT` | `S_UT_HDR` (after the PGCI_UT read: `S_MENU_VATR`, the probe's `S_JMP_VMGI`) | the UT sector resident; header and LU list read from `parse_buf` (offset ≤ 800, never crosses) |
| 6 `JOB_PGCIT` | `S_PGCIT_HDR` (after `S_PGC_MAT`'s read) | `nr_pgci_srp` from the shadow, as an input (the shadow may have crossed a sector end) |
| 7 `JOB_SRP` | `S_SRP_FETCH` (six callers: `S_PGC_CELLCHK` ×2, the stream's `next_pgcn` advance, `S_VM_WAIT`'s POST fall-through, `S_PTTLD_DONE`'s return) | `srp_i`, `want_pgcn`, `scan_mode = 0` |

`JOB_UT` runs on into the PGCIT and the SRP loop, and `JOB_PGCIT` into the SRP loop, inside
the same job. `scan_mode`/`scan_title` become firmware locals. Every outside entry clears
them except `S_PTTLD_DONE`'s, and that one re-evaluates the SRP the scan had just matched,
which a take with `scan_mode = 0` decides identically.

**Reads.** The firmware issues each sector read the RTL issued: one READ per SRP (the pump has
no resident-sector skip), one per PGCIT (`jmp_ut_lba + start>>11`), one per `dur_scan` header.
Shadow fetches at an offset within 45 bytes of a sector end make the crossing read of
`pb_sec + 1` through `rd_fetch`, exactly as `S_FETCH` did. The LU walk re-shadows the resident
sector and reads nothing.

**Exits.** Each exit that the RTL followed with a shadow fetch for the next state hands that
fetch back to the pump, so the next state finds `rbuf` filled, including a crossing:

| GO | Reader does | Replaces |
|---|---|---|
| `DONE` | `S_DONE` | probe miss, the probe's end |
| `DONE_ERR` | `pgc_error <= 1`, `S_DONE` (same cycle, as the RTL: emu consumes the pulse) | a menu-domain failure |
| `DONE_TOK` | `vmgm_title_ok <= 1`, `S_DONE` | the probe's Title-entry hit |
| `FINAL2` | `S_FINAL2` | the title-domain linear fallbacks |
| `PTTLD` | `fetch_base <= 200`, `S_FETCH` → `S_PTTLD_MAT` (the firmware has READ `eff_ifo_lba`) | the chapter-table reload |
| `HDR` | `fetch_base <= pgc_off`, `S_FETCH` → `S_PGC_HDR` (the firmware has READ `pgc_sec`) | the take, which opens `JOB_PGCHDR` as before |

**Inputs** (window reads `0x2000_2034`+): `{probe, vm_mode, menu_dom, ptt_res_tt, dur_pick,
ttn_pick, ptt_hit, want_entry, want_ttn, cur_ttn}`, `{nr_srp_l, srp_i}`, `pit_sec`,
`{nr_pgci_srp, pit_off}`, `eff_ifo_lba`, `jmp_ut_lba`, `lu_lang_pref`; `dom` and `want_pgcn`
from job 2's words.

**Writes** (labels `0x450`+), each where the RTL made it:
- the take, once per take (each `dur_scan` header too, because `cur_pgcn_o` is a port):
  `cur_pgcn`, `link_pgcn_u`/`_c` ← 0 (job 2's label), `pgc_sec`, `pgc_off`;
- `pit_sec`, `pit_off` (the UT path), `nr_srp_l`, `srp_i`, `want_pgcn` (`dur_scan`'s winner,
  the probe's and the scan's final cursor);
- the reload: `ptt_reld <= 1`, `ptt_hit <= 0`, `reld_ttn`; and `dur_pick`, `ttn_pick` ← 0 at
  every exit where the RTL cleared them.

`srp_i`, `nr_srp_l`, `pit_*` and `pgc_*` stay reader registers, because the next `JOB_SRP`
and `JOB_PGCHDR` read them back as inputs. `dur_scan`, `dur_best_*`, `lu_*`, `scan_*`, the SRP
and LU address adders and the BCD seconds converter (`bcd_secs_w`, whose six constant
multipliers served only `dur_scan`) leave the reader. The firmware uses rd_walk.h's
`bcd_secs`, clamped at 35,999 as the RTL clamped.

**Bounds kept as they are:** `DUR_SCAN_MAX` = 128 PGCs (Auto's heuristic, not a spec
structure; a PGCIT can hold more, and the scan stops there as the RTL did); 99 LUs; `srp_i`
16 bits; `pgc_start` < 2 MB (else the malformed exit).

**Verification:** the same as jobs 1–2. All 54 `run_reader_regress.sh` arms equivalent to the
job 2 tree. The arms that reach this code: `iso_reader_lu` (language units),
`iso_reader_pgc`/`autoptt` (`dur_scan`, the reload, the OZ path), `title_probe` (the probe),
`vm`/`menudrain`/`menu_*` (menu jumps, `next_pgcn`, POST fall-through), `sprm67` (First Play
with no FP PGC). Then a mutation arm per new label and GO, the feature runners, the fit, and
HIL.

**What the first regress run found (2026-12-26).** Two arms failed, and both were the
firmware's speed against a bench's fixed window. Neither was a wrong result:

- **A READ cost a whole main-loop pass.** `iso_reader_atmos`'s menu jump scans 84 SRPs
  (want_pgcn 0, a scan for the entry), one sector READ each. The FSM took 185k cycles. The
  firmware took 418k: a step that issued a READ returned, and the next step ran only on the
  next main-loop pass, after ~2.5k cycles of the other modules' work. Fixed in `rd_pass`
  (`dvd/fw/rd.h`). After a step returns with a READ in flight, the pass spins on `JOB_BUSY`
  until the sector is in or the slice (`RD_SLICE`, 300 µs) is spent. The slice still bounds
  what the other modules wait, so §4d's contract holds. 418k → 266k. The rest is the sim's
  fast sector model, ~2.1k cycles a read, plus ~570 cycles of firmware per SRP. On hardware a
  sector read takes far longer, so the firmware's share is smaller there. Placing the loop in
  `.xtext.hot` (`FW_XHOT`) made it slower (303k), so it stays `FW_XMEM`. The change speeds up
  every reader job (mount, walker, lookup).
- **Two benches had fixed-cycle phases** (the race rule in `hw_budget_and_lessons.md` §4).
  `iso_reader_cluedo_menu`'s `settle()` counted 80,000 quiet cycles from the last PGC load, and
  a jump chain's lookup can take longer than that between two loads. It now holds the count
  while a jump is in flight (`jump_ack` → `pgc_loaded`/`pgc_error`). `iso_reader_atmos`'s
  menu phase waited a flat 200,000 cycles, and the FSM finished in 185k. It now ends when PGC13
  latches, on an error, or once a PGC has loaded and the reader is parked in `S_DONE`.
  `iso_reader_zerocell` ended a flat 300,000 cycles into a looping menu stream, so the faster
  firmware cut its trace one byte later ("one trace ends first"). Its last stage now runs 48
  sectors of the loop cell, sampled at the negedge, and the run ends there. All three benches
  changed identically in the baseline tree too, and the RTL's verdicts there are unchanged.
  Result: all 54 arms untimed-equivalent to `d0599750`.

**Job 3 fit (2026-12-26, SEED 7, `DVD_fwspike_20261226_1629.rbf`).** Timing-clean: clk_dec
91.73 MHz, clk_mem 100.65 MHz at the worst corner, `clock_check` PASS. 39,054 ALMs (−32 vs
job 2), 548 M10K (unchanged). `dvd_iso_reader` is 4,336 ALMs (−73). The lookup's logic was
small: two adders, the LU walk and the BCD converter. The reader's area is in the states still
to move (`S_SELECT`, `S_JMP_*`, `S_TT_RES*`, `S_PTT_*`, TMAP).

**Job 3 HIL (2026-12-26, rig .149, against the job 2 build `DVD_fwspike_20261226_0824.rbf`).**
- **Seven mounts** (T2, The Matrix, a DVD-VR image, an SVCD `.cue`, a flat `.vob`, a `.wav`,
  Terminator 3): the same mode, flags and raster as job 2, 0 lates or drops, display rates
  within sampling noise.
- **`fw_bench`, five reps each against today's job 2 sets, floors pooled from the v0.12.0
  sets.** Thayer's Quest PASS, button jumps included. Castle's first set flagged mount
  `parse` (p50 58.7 → 84.3 ms), but v0.12.0's own reps are bimodal (~58 and ~80–95 ms). A
  10-rep repeat (`job3b`) PASSES, with p50 ~60 ms. One rep in 15, at 125.9 ms, is slower than
  all 25 of v0.12.0's, so it is a watch item for the slow-mode rate test. I, Robot and AVP
  flag only time-seek `pic1`, pointing both ways (one seek slower, another faster), which is
  the known slow mode. A time seek inside a title never enters the PGC lookup.
- **`hil_suite` quick tier:** 14 checks, build FAIL 0, 0 regressions. The two "fixed" rows
  are the control's NODATA alignment. There are no picture-dead gaps in either arm.
- ⏳ **A pre-existing lead the atmos fix uncovered.** Its JumpSS VMGM PGC2 check read
  `n_loaded == 0`, which counted from the start of the run, so the menu phase's load had
  always satisfied it. Counted from the jump, the RTL baseline (d0599750, the FSM) pulses
  `pgc_error` on that jump. Job 3 does the same, and the trace is equivalent. Whether
  Atmosfear's real JumpSS chain fails on hardware is not known: the bench issues the jump
  straight after a menu jump it already gets wrong (PGC13 → `cur_pgcn` 1, its long-standing
  first error). Next step: reproduce on the rig with `nav_diff`, Disc Menus on.

### 4g. Phase 3 job 4: the title chain (contract, written before any code)

Every title mount and title jump runs one straight chain after `S_PGC_BEGIN` has read the
title VTS's `VTSI_MAT`: sweep the stream attributes, load the title's chapter table, resolve
the jump's part, find the `VTS_PGCIT`, then job 3's lookup. The last link is firmware already,
and so is the chapter table's inner walk (job 2's `JOB_PTT`), so the chain crossed the window
four times. It becomes **one job, `JOB_VTSI` (8)**, which runs on into the lookup.

**States that leave:** `S_ATTR_RD`, `S_ATTR_CAP`, `S_PTT_MAT`, `S_PTT_OFF`, `S_PTT_PGC`,
`S_PTTLD_MAT`, `S_PTTLD_HDR`, `S_PTTLD_OFF`, `S_PTTLD_DONE`, `S_PGC_MAT`, `S_PGCIT_HDR`.
**Jobs that leave:** `JOB_PTT` (4) and `JOB_PGCIT` (6), whose only callers were in the chain,
and `GO_PTTLD` (5). Auto's chapter-table reload (issue #132) is now a call inside the job, from
`JOB_SRP` as well. The retired numbers are not reused.

**Entry.** `S_PGC_BEGIN` still issues the read itself, because it is an IFO sector-0 read and the
header gate (`.BUP` fallback) belongs to the pump. The gate may move `eff_ifo_lba` to the
`.BUP` when that read completes, so the job opens after the read (`S_VTSI`), never with it.

**Reads**, exactly the RTL's, in its order, repeats included (`I` = `eff_ifo_lba`):

| Step | READ | Shadow |
|---|---|---|
| attribute sweep | none (`VTSI_MAT` resident) | |
| chapter table | `I + vts_ptt_srpt`; the same sector again for the offsets; then the walk's own | @0; @`4·ttn+4` |
| resume | `I` | @200 (a part to resolve) or @204 |
| part resolve | `I + vts_ptt_srpt`; `srpt + eff>>11` (`eff = ttu + 4·(part−1)`, 21 bits); `I` | @`4·ttn+4`; @`eff[10:0]`, may cross; @204 |
| PGCIT | `I + vts_pgcit` | @0 |
| reload (from the lookup) | `I`, then "chapter table" | @200 |

**Decisions kept as they are:** a bad `vts_ptt_srpt` pointer (0 or > 1,048,575) publishes no
table and sends a part resolve to the title-entry scan with `want_ttn` intact; `ttn` beyond
`nr_of_srpts` publishes no table; a title's span is `ttu[n+1]−ttu[n]`, or `last_byte+1` for
the last title, clamped to `PTT_CAP`; a restore's TTN hint keeps the jump's PGCN and start
program; PGCN 0 in a part entry means PGCN 1; a reloaded table that does not name the
winner publishes `nr_ptt = 0`.

**Inputs:** `0x05` becomes `{jhint_l[31], jptt_l[10:0]}`. `0x06` and `0x07` go, and so do the
`ptt_hit` bit of `0x0D` and the `nr_pgci_srp` half of `0x10`. The jump registers are read where the
RTL read them, not at the claim.

**Writes** (labels `0x460`+): `title_ar_wide`; a stream count (audio 1–8, subpicture 1–32,
clamped by the firmware); one audio attribute byte (format, language high, language low: three
writes, because the RTL made three transitions on a port); one subpicture language word;
`{ptt_res_tt, cur_ttn}` with `nr_ptt <= 0` in the same cycle; `nr_ptt`; the resolve's
consumption (`want_ttn <= 0`, `jptt_l <= 0`); `jpgn_l`. `W_PTT_HIT` (0x42) and `W_RELOAD`
(0x58) go.

**Registers that leave the reader:** the sweep's cursor (`attr_*`, `s_lang_hi`), `ptt_nr_srpt`,
`ptt_last_byte`, `ptt_srpt_lba`, `ptt_reld`, `ptt_hit`, `reld_ttn`, `ld_ptt`, `ld_pit`, and
the part-offset adder. `dur_pick`, `ttn_pick`, `ptt_res_tt` and `want_ttn` stay: pump states set them.

**Exits:** the lookup's (`DONE`, `DONE_ERR`, `FINAL2`, `HDR`), unchanged. A bad `vts_pgcit`
pointer is `FINAL2`.

**Verification:** all 54 regress arms. The ones that reach this code: `attr`, `ptt`, `linkptt`,
`autoptt`, `restore`, `chapedge`, `pgc`, `bup`, and every arm that mounts a title. Then the
`--red` arms of `run_auto_ptt`, `run_restore_land` and the wiring check, the fit, and HIL.

**Job 4 result (2026-12-26, sim).** All 54 arms untimed-equivalent. `iso_reader_attr` sampled the
attribute sweep a fixed 800 cycles after it began, so it now waits for the last entry's write and
holds the mock drive while it checks (the same change in the baseline tree). Porting the
runners found **stale mutations from job 2**: `run_subp32` red-walk16, `run_chap_edge` R7 and
`run_cmd_hold` R8/R10/R11 still edited RTL that had become firmware. They now mutate `dvd/fw`
through `bench/dvd/fw_mut.sh`, in parallel (`bench/dvd/par_arms.sh`). ★ When a state leaves the
reader, grep every runner's `sed` for its text: a `--red` arm that matches nothing fails, but
only when somebody runs `--red`.

### 4h. Phase 3 job 5: the jump's IFO hops (contract, written before any code)

A VM jump leaves `jump_go` with one gated IFO sector-0 read in flight: the VMGI for First Play,
a VMGM menu, the Title-entry probe and JumpTT, or (after `S_SELECT`) a title set's VTSI for a
VTSM menu. What follows only parses. It becomes **one job, `JOB_JUMP` (9)**, opened by one state
(`S_JMP`) once that read has completed, and it runs on into job 3's lookup where the hop
ends in a PGCI_UT.

**States that leave:** `S_VMG_CAT`, `S_JMP_VMGI`, `S_JMP_VTSM`, `S_MENU_VATR`, `S_UT_HDR`,
`S_TT_RES`, `S_TT_RES2`, with `vmgcat_base`. **Job that leaves:** `JOB_UT` (5), whose only
callers were these states. `S_SELECT` stays: it scans the group table and arms the gated read.

`{probe, dom}` says which hop it is, so the callers pass nothing new:

| `probe`, `dom` | Resident | Steps |
|---|---|---|
| probe (dom TT) | VMGI | region mask @35; `vmgm_pgci_ut` @200; 0 or > 1,048,575 → `DONE`; `jmp_ut_lba`, READ it, lookup. The menu aspect is not written |
| FP | VMGI | region mask; First Play PGC byte offset @132. 0 → the no-First-Play rule (below); > 1,048,575 → `DONE_ERR`; else `cur_pgcn` and `link_pgcn_*` ← 0, `pgc_sec`/`pgc_off`, READ, `HDR` |
| VMGM | VMGI | region mask; @200; bad → `DONE_ERR`; `jmp_ut_lba`; menu aspect @256; READ the UT, lookup |
| VTSM | VTSI | `vtsm_pgci_ut` @208; bad → `DONE_ERR`; `jmp_ut_lba = jmp_ifo_lba + ptr`; menu aspect; READ, lookup |
| TT (JumpTT) | VMGI | `tt_srpt` @196; 0, > 65,535 or title 0 → `DONE_ERR`; READ `vmgi_lba + ptr`; entry @`12·ttn−4` (≤ 1,520: never crosses): title set 0 or > 99, or VTS title 0 → `DONE_ERR`; else the title registers, `SELECT` |

**The no-First-Play rule stays one write** (`W_FPNONE`), because the RTL changed all of it in
one cycle and `dom` drives ports: `fp_none <= 1`, `dom <= VMGM`, the VMGM VOB's base and length,
`want_pgcn` (the jump's, 0 → 1), `want_entry <= 0`, `use_jcell`. The hop then continues as VMGM,
with @200 read from the sector already resident. No region mask is written a second time.

**Inputs:** `vmgi_lba` (0x06), `jmp_ifo_lba` (0x07), `jttn_l` (0x05 [22:16]). The gate may have
moved either LBA to the `.BUP`, so they are read in the job.

**Writes** (0x470+): `vmg_rmask`; `W_FPNONE`; `jmp_ut_lba`; `{menu_ar_wide, menu_ar_df}`; the
JumpTT result `{want_ttn, title_set}`, which sets `want_ttn`, `target_vtsn`, `play_vtsn` and
`want_pgcn <= 0` in one cycle.

**New exit:** `SELECT` (7): `sel_i <= 0`, `sel_ret <= 0`, then the `S_LAT` → `S_SELECT` pair.

**Verification:** the 54 regress arms (`vm`, `vmgm`, `menu*`, `lu`, `fpnone`, `intitle_link`,
`atmos`, `cluedo_menu`, `callss_return` reach this code), then `run_sprm67`, `run_title_probe`,
`run_player_regs` and `run_menu_panscan` with `--red`, the wiring check, the fit, and HIL.

**Job 5 result (2026-12-26, sim).** All 54 arms untimed-equivalent.

★ **A bug it uncovered: a mount could be judged on the old disc's bytes.** A firmware `READ` sets
`pb_skip` (no shadow fetch at its end). A mount that landed while one was in flight left the flag
set, so the new disc's byte-0 read skipped its fetch and the format probe looked at the previous
disc's shadow: a VCD `.bin` played as a flat file. The byte walker had the same hole for the few
cycles of its own refills; firmware jobs widened it to every parse. `start`, `jump_go` and the
seek branch now clear `pb_skip` and `fetch_cross`. `iso_reader_remount_tb` (in `run_mgl.sh`) fails
its arm [B] without the fix.

### 4i. Phase 3 job 6: the PGC chain (contract, written before any code)

After the lookup finds a PGC, four pieces remained: `S_PGC_HDR` (the shadowed header bytes),
job 2's header walk, `S_PGC_CELLCHK` (what to do with a PGC that has no cells) and job 2's cell
walk. Three window crossings for one parse, with reader registers in between that only carried
values from one firmware job to the next. It becomes **the tail of whichever job found the PGC**
(`JOB_JUMP`, `JOB_VTSI`, `JOB_SRP`): `dvd/fw/rd_pgc.h`.

**States that leave:** `S_PGC_HDR`, `S_PGC_CELLCHK`. **Jobs and codes that leave:** `JOB_PGCHDR`
(2), `JOB_CELLS` (3), `GO_NEXT`, `GO_HDR` (6). `S_PGC_DONE` stays: it starts the pump.

**Reads:** the RTL's, in its order: the PGC's sector (and the next, when PGC@0..44 crosses), then
the walks'. The follow and the Auto fallthrough re-read the SRP, as `JOB_SRP` did.

**The decision, in order** (after the header walk):

| Condition | Result |
|---|---|
| First Play domain | loaded, no cells (`GO_FP`; `cell_mode` untouched) |
| cells and a cell table | the cell walk, then `GO_PLAY` → `S_PGC_DONE` |
| VM on and PRE or POST commands | a stub: loaded, `cell_mode <= 0` (`GO_STUB`) |
| menu | follow the last unconditional LinkPGCN in PRE, else the last conditional one, at most twice a job; none, or beyond the PGCIT → `DONE_ERR` |
| Auto, another PGC exists | the next PGCN, with its chapter table reloaded unless a jump named the title |
| otherwise | `FINAL2` (the title linearly) |

`GO_FP` and `GO_STUB` pulse `pgc_loaded` in the GO's cycle, as `S_PGC_CELLCHK` did on its way to
`S_DONE` (the `fw_go_err` pattern).

**Writes** (0x480+): `pgc_playback_time`; then `W_HDR`: `cmd_nr_pgm` (> 99 → 0), with the old
PGC's still time and links cleared and `pgc_ctl_valid` dropped. The RTL did all of it in one
cycle; the trace comparison allows the split. `W_HDR` also carries `nr_cells` and `pgc_off`,
which the reader ignores: benches read them off the bus.

**State that moves into the firmware:** `pgc_sec`/`pgc_off`, `pit_sec`/`pit_off`, `srp_i`,
`nr_cells`, `cell_pb_off16`, `link_pgcn_u`/`_c`, `follow_cnt`, `dur_pick`: ~170 flip-flops and the
window reads that returned them. ★ The active PGCIT now **persists in `rd_t` between jobs**: the
next `JOB_SRP` (a `next_pgcn` advance) takes a PGCN from it with no IFO walk. Only a new
PGCIT may write it.

**Verification:** the 54 regress arms; the wiring check; `run_auto_ptt` M6 (the Auto
fallthrough's reload, now an `rd_pgc.h` mutation); then the feature runners, the fit and HIL.

**Job 6 result (2026-12-26, sim).** All 54 arms untimed-equivalent. Four benches read the header
fields off registers that no longer exist, in a state that no longer exists; they now read them off
the `W_HDR` bus write. `iso_reader_atmos` had sampled state 23, which stopped being the
cell-check state long ago, so its `nr_cells` check could not pass. It now checks PGC13's real
value. `iso_reader_straddle` ends on PGC-B's load, in the baseline tree too.

### 4j. Phase 3 job 7: the time-map seek (contract, written with the code)

A time seek inside a DVD title resolves its sector through `VTS_TMAPT` (`dvd_nav.md` §2h). The
RTL did it in one state with 12 phases, ~275 flip-flops, a 40-bit shift-add multiply, two
divides and three address adders. It becomes **`JOB_TMAP` (10)**, `dvd/fw/rd_tmap.h`.

**★ The first job in cell mode.** `seek_jump` opens it after the flush and the ack, where it
used to enter `S_TMAP`. So it is also the first job that a **newer seek can land on**, which the
other jobs cannot see (they run with `cell_mode` low, and a seek is only latched with it high).
Two rules follow:

- **`seek_jump` closes any open job** (`fw_on <= 0`), then opens its own if the new seek is a time
  seek. A `READ` in flight finishes first, because `seek_jump` waits for `blk_inflight`. The stale
  pass's later writes are dropped by the seq rule (§4d).
- **The result does not overwrite a newer request.** `seek_rbn_l` is both the caller's estimate and
  the answer, and a new seek latches its own target there a cycle or more before `seek_jump`
  runs. The result write is dropped while `seek_pending` is high.

A VM jump still waits for the job to end, as it waited for `S_TMAP`: `jump_go` needs a settled state.

**Reads:** the RTL's, in its order: `VTSI_MAT` (@212); `VTS_TMAPT` (@0); the sector of
`tmap_offset[pgcn−1]`; the map's header; the entry pair. With the header cached, only the last.

**The cache** (`sec`, `off`, `tmu`, `nent`) lives in the firmware and is dropped when a PGC's cell walk
ends in `GO_PLAY`. The RTL also dropped it at a mount. That is covered: a cell-mode seek can
only follow a `GO_PLAY`.

**Decisions kept as they are:** no map, PGCN 0 or beyond `nr_of_tmaps`, `tmu` or `nr_of_entries` 0, a
bracket that runs backward or leaves the title's sectors → the caller's sector (`tmap_fell`); `t <
tmu` brackets from the title's first program; past the map → its last entry; bit 31 masked.
`(hi − lo)·r / tmu` needs 40 bits, so the C computes `(d / tmu)·r + (d % tmu)·r / tmu`, which is
the same integer. The title's span comes from the cell walk's own copies.

**Inputs:** `seek_tm_s` (0x09) and `cur_pgcn` (0x0A). **Write:** `seek_rbn_l` (0x490, guarded).
**Exits:** `GO_TM` and `GO_TMFAIL`: `tmap_used`/`tmap_fell`, then the probe (`S_NAV_SEEK`) from
`seek_rbn_l`, the same in both.

**Verification:** `run_tmap_seek.sh --red`: M1–M8 on the C, and arm G, a second seek at 30 points
inside an open lookup, six of them with the result write held back to meet the new seek, with M9 (the guard removed) and M10 (the abort removed). Then
the regress, the wiring check, and HIL (`fw_bench`'s time-seek probes).

**Job 7 result (2026-12-26, sim).** 53 of 54 arms untimed-equivalent, and `run_tmap_seek.sh --red`
passes with M1–M10 and S1–S5 each failing its own arm. The 54th, `iso_reader_atmos`, exposed a speed
regression with a cause outside the job: its mount walk of 75 title sets went from 260k cycles (job
5) to 454k. No mount code had changed. Job 7's own code had moved `mount_step` onto the I-cache lines
of `mount_vts_rec`, so the two evicted each other at every directory record. ★ **Rule: the functions
of one loop are linked as one contiguous run** (`FW_XHOT`, `FW_XMNT`, `FW_XFET`, `FW_XLK` in `xmem.h`,
ordered in `link.ld`). A run of up to 4 KiB cannot alias itself, wherever later code moves it. Fixed in
job 8's commit.

### 4k. Phase 3 job 8: the title sets and the IFO header gate (contract, written before any code)

What is left of the IFO side in the reader is the glue between jobs: `S_FINALIZE` (probe or title
pick), `S_SELECT` (the scan of the per-VTS group table), `S_PGC_BEGIN`, `S_JMP`/`S_VTSI` (open the
next job), the IFO header gate with its `.BUP` retry (`hdr_*`), and the table and LBA registers
those pass around. It all moves, because the firmware is the only reader of any of it.

**A job now starts with nothing read.** `jump_go` opens `JOB_JUMP` in every domain, and
`JOB_MOUNT` runs on past the directory walk into the Title probe or the title pick. The firmware
makes the IFO sector 0 read itself. `dvd/fw/rd_sel.h` holds the table, the selection and the gate.

**States that leave:** `S_FINALIZE`, `S_SELECT`, `S_PGC_BEGIN`, `S_JMP`, `S_VTSI`. **Jobs and codes
that leave:** `JOB_VTSI` (8), `GO_SELECT`, `GO_FINALIZE`, `GO_DONE_TOK`. **GO codes become one global
list**, no longer decoded per job: `JOB_MOUNT` can end in any of the title chain's exits, and three
of its codes had the same numbers as three of the lookup's.

**Registers that leave:** `gmem` (150 bits × 100, 4 M10K) and its read register, the staged group,
`grp_count`, `sel_*`, `best_base/cnt/ifo/bup/mnu_blk`, `vmgi_lba`, `vmgi_bup_lba`, `vmgm_vob_*`,
`jmp_ifo/bup/ut_lba`, `target_vtsn`, `probe`, `all_n`, `hdr_*`. **What stays**, because the pump or
an output uses it: `eff_base`/`eff_cnt` (the playing title's extents, now plain registers),
`menu_base_blk`/`menu_blocks`, `play_vtsn`, `best_vtsn`, `best_mnu_vts`, `vmgi_found`, `nav_ready`,
the probe's two verdict bits and the gate's three flags.

**The table** is indexed by VTS number (0..99, two digits in the file name), 18 bytes a row,
1,800 bytes of TCM: no scan and no bound below the format's. The first group of a number wins, as
the scan's first match did. A `VTS_xx` name whose `xx` is not two digits is not a title set and is
skipped; the RTL gave it a garbage number.

**The gate, decision for decision** (`dvd_nav.md` "IFO header gate"):

| Sector 0 of the IFO | Then |
|---|---|
| has its magic (`DVDVIDEO-VMG` / `-VTS`) | go on |
| bad, a `.BUP` exists and is not already in use | read the `.BUP`'s sector 0 |
| bad, no `.BUP` | `ifo_nogood`, parse it as it is |
| the `.BUP` is good | it becomes the IFO's LBA for every later read; `ifo_bup_vmg`/`_vts` |
| the `.BUP` is bad too | `ifo_nogood`, re-read the IFO, parse it as it is |

A title's `.BUP` replaces the LBA of the *playing selection* only, not the table's row, and a
menu jump's only that jump's. Both are as the RTL had them.

**The selection, quirks kept.** A title set that is not on the disc leaves the current selection
in place (the largest VTS until a pick has succeeded); `play_vtsn` then names the requested set if a
pick ever succeeded, else the largest. For a menu jump it is `DONE_ERR`.

**Reads:** the RTL's, in its order. **Inputs:** `R_JVTS` (0x06) `{title_sel, jvts_l}`; 0x07, 0x11,
0x12 and `R_LKF`'s probe bit retire. **Writes:** 0x402/0x403 are now the menu VOB (`menu_base_blk`,
`menu_blocks`), 0x410 the playing title `{vtsn, base, cnt}`, 0x411 the largest VTS, 0x415
`{title_ok, probed, nav_ready}`, 0x416 the gate's flags (each bit sets one).

**Cost accepted:** a jump's first read waits for the main loop to pick the job up (up to one pass,
~0.1 ms). `BUP_EN`, a parameter only the pre-gate comparison used, goes.

**Verification:** the 54 regress arms; `run_bup.sh --red` and `run_title_probe.sh --red` with their
arms ported to the C; the wiring check; the stack budget (a link-time assertion); then the fit and HIL.

**Job 8 result (2026-12-26, sim).** 54 of 54 arms equivalent, eight of them only after the comparison
learned one named reorder: `cur_pgm`, the HUD's chapter number, which the reader clears by itself a few
cycles after a jump, now changes *before* the jump's first read instead of after it, because the read
waits for the firmware ("Cost accepted" above). `tools/reader_trace_cmp.py` allows that pair and no
other: it compares the trace once without `cur_pgm` and once without `sd_lba`/`sd_rd`, so each keeps
its own sequence and its order against every other port. `run_bup.sh --red` and
`run_title_probe.sh --red` pass with their mutations ported. Two expectations changed with the design:
a title jump and the mount's pick share one IFO address, so breaking its `.BUP` commit fails arm I too;
and a jump that lands mid-probe waits for the probe instead of being lost, so an early `nav_ready` no
longer fails arm G.

### 4l. Phase 3 job 9: the byte-0 probe (contract, written with the code)

The reader's last parse: which kind of image is it, from file byte 0. `S_CHK_RAW` (a raw MODE2/2352
image, a RIFF/CDXA `.DAT`, a RIFF/WAVE, or a file too small for an ISO) and `S_WAV_HDR` (the RIFF chunk
walk) become the first step of `JOB_MOUNT`, in `dvd/fw/rd_mount.h`. `S_INIT` opens the job at once.

**What leaves:** the two states, the signature comparators, the chunk field taps, the 32-bit chunk
cursor sum and the 35-bit payload-window arithmetic, `wav_off`, `wav_fmt_seen`, `wfmt_*`. ★ And
**the sector-crossing shadow fetch** (`fetch_xw`, `fetch_cross`, `fi_save`): the pump fetches only at
offsets 0 and 0x40F of a sector (the NAV-pack test and its DSI window), which never cross.

**What stays**, because the pump uses it per byte: `raw_mode`/`raw_pos` (the deblocker) and
`cdda_mode`/`cdda_fs`/`wav_doff`/`wav_dend`/`cdda_astart` (the payload window).

**Inputs:** `file_size` (0x07 low, 0x0C high). **Writes:** 0x408 raw mode and its start phase (0, or
2308 for a CDXA header, which counts as a sector's tail); 0x409 the payload end (staged); 0x40A the WAV
mode, its rate and its start; 0x40B `wav_bad`. **Exits:** `GO_FLAT`, or `GO_ERROR` after `wav_bad`.
**Reads:** LBA 0, then the mount walk's from LBA 16, as before. An image under 17 blocks is never asked
for LBA 16.

**Two defects not ported.** Both are fixed because the natural C cannot have them:

- A chunk whose size is `0xFFFFFFF8` advanced the 32-bit cursor by exactly 2³², back onto itself: the
  reader hung. It is now refused as `wav_bad`, as the golden model always said.
- A streaming writer's `0xFFFFFFFF` in a file over 4 GB wrapped the payload end to a few bytes, so
  almost nothing played. The end now stops at 2³²−1. ⚠ The pump's byte position is 32 bits, so past 4 GB
  (6.2 h at 48 kHz) the window is not defined; nobody has such a file, and Main's audio CD view is
  under 1 GB.

**Consequence:** a flat file now needs the firmware too. If the XMEM image failed its check, a `.VOB`
or a `.wav` ends in the same visible mount error an ISO does (§4c).

**Verification:** the regress; `run_wav.sh` and its `--red` (nine firmware mutants, each failing exactly
its cases); `run_vcd.sh`, with two new cases (a RIFF/CDXA `.DAT` and a mode-1 sync, neither covered
before); the wiring check.

**Result in sim (2026-12-26).** Regress 54/54 equivalent against the job 0 baseline. `run_wav --red`
9/9 and `run_title_probe` green. ★ One trap in the benches: a case that will never complete now ends
after 60,000 idle cycles, and the mount must clear that count. The reader's outputs are X before the
first reset, an X count never compares below the limit, and the first version ended every case before
it began.

### 4m. Phase 4 job 1: the DVD VM (contract)

`nav_seq` (594 ALM and 6 M10K in the job 3 fit) and its program `dvd/nav/vm.uasm` become C, in
`dvd/fw/vm.h`. **The wrapper around it does not change**: the event latches and their priority, the
wait timer, the pulses, the SPRM1/2/3/6/7/8 rules, `pre_done`, the LFSR and the snapshot/restore
requests all act in a given cycle, so they stay logic (`nav_engine.md` §1). The firmware sees the
VM through the same numbered input and output ports the microcode used.

**What replaces `nav_seq`:** `vm_fw_port`, a bus adapter in `dvd/dvd_vm.sv`.

**The window** is `fw_io`'s second range, 0x2000_4000 to 0x2000_7FFF, passed to `dvd_vm`'s `vw_*`
port as the reader's is to `rw_*`:

| Address | | |
|---|---|---|
| 0x2000_4000 + 4k | R | input port k (k < 64; 32..63 the live-SPRM window) |
| 0x2000_4100 | R | EV: `{own[31], mode[5], valid[4], index[3:0]}`. A valid read TAKES the event and unparks |
| 0x2000_4200 + 4k | R | program-map byte k (k < 128) |
| 0x2000_5000 + 4k | W | output port k (k < 32) |
| 0x2000_5080 | W | PARK: wait for an event, bit 0 = mode (0 idle, 1 a jump's verdict) |
| 0x2000_5084 | W | CLAIM: `own` = 1 |
| 0x2000_50C0 + 4k | W | a copy of GPRM k (k < 16), for `nav_trace` |
| 0x2000_6000 + 4k | R | command-table word k (k < 2048), 16 bits: a command is 4 |

**Ownership.** Reset and every mount (`start`) clear `own` and the park. Until the firmware CLAIMs
again, its writes are dropped: a handler the mount interrupted cannot leak a jump into the new
disc. An EV read with `own` clear tells the firmware to CLAIM and run RESET, which is what the
microcode's `restart` did. An event that arrives meanwhile stays latched in the wrapper.

**The pass.** `vm_pass()` runs from the main loop, before the reader's jobs and again after them, so a
jump the VM issues is claimed in the same pass and a finished load is acted on without waiting for
the next one. Idle, each is one read. A command block yields at a command boundary once its slice
(`RD_SLICE`) is spent: the 4,096-command fuse at C speed would otherwise hold the main loop ~100 ms.

**State** is a struct at a fixed address, the top 96 bytes of the TCM (`.vmstate`, link.ld), not
zeroed by the C runtime. ★ Fixed, so benches can read and set it by name whatever the image
(`bench/dvd/dvd_vm_peek.svh`), mutants included. The snapshot's words, their order and their format
id (`USNAP_FMT` 0x3f84) are unchanged, so save states written by a microcode build still load.

**Verification**, in this order:
1. **Host:** the same `vm.h` compiled natively runs in `tools/nav_shell.py` in place of the
   microcode emulator, against the old FSM over the generated corpus (`vm_ab.py`), and against the
   microcode for what the FSM lacks (snapshot, restore). The `;MUT` arms become mutations of `vm.h`.
2. **RTL:** the CPU runs the real image against the wrapper and the adapter, on the same corpus.
3. Every bench with a `dvd_vm`, through the one CPU that also runs the reader's jobs.
4. `nav_offline` over the disc library, C against microcode: no difference allowed.

**Retired to the bench:** `vm.uasm` and its emulator stay as the oracle (`tools/nav_isa.py`); the ROM
images, the generated RTL blocks they fed and `nav_seq` go.

**Not a cycle match.** The microcode took ~20 to 60 cycles a command; C from DDR3 takes several
hundred. The gate is §6's: a menu's button to its first picture, and a boot chain's hops.

**Result in sim (2026-12-26).**

- **Host:** 300 scripts × 120 steps, 67,707 pulses: old FSM = microcode = C, and 1,444 restores
  against the microcode. A yield at every command boundary (`YIELD=1`) changes nothing.
- **Size:** the cold image grew from 19,296 to 25,476 of 53,244 bytes. The TCM has 816 bytes left
  for the stack (the link fails under 640). ★ The build now passes `-fno-jump-tables
  -fno-tree-switch-conversion`: GCC put the VM's `switch` tables in `.rodata`, which is TCM, and the
  image did not link without the flags.
- **Latency in the reader bench:** Menu key to the title resuming, 3,518 cycles (130 µs). A pass of
  the main loop is ~2,300 cycles; a SetGPRM is ~250.

**★ What only the CPU in the loop found:** the verdict wait's timer was "expired" for exactly one
clock. The sequencer looked every clock and never missed it. The firmware looks once a pass, the
counter had wrapped to 0 by then, and the give-up after a jump with no verdict (~0.6 s) never came.
The host model could not show it, since its timer is a level. The timer now stops at its end
(`run_vm_ab.sh` W14). **A polled consumer needs levels: when a block's reader moves to firmware,
look for every one-cycle match on its inputs.**

**A mount in mid-handler** has its own arm (`dvd_vm_tb` S29: 40 mounts across a running block, 35 of
them inside it; with `own` left set by a mount, the old block's jump escapes), because the A/B
mounts only at rest.

**★ The first cell waits for PRE (`S_PRE_WAIT`, 2026-12-26).** The reader loaded a PGC's first cell
while the VM was still running the PGC's PRE commands, and only an angle block waited for them. The
microcode finished in microseconds and nearly always won that race. The C takes ~130 µs, and loses:

- a one-cell dispatcher whose PRE links away (Tomb Raider's VMGM PGC 4) streamed a sector of the
  cell it was leaving;
- a PRE that links to the first cell of its own PGC is a free replay only while the reader is still
  on that cell. Once a sector had gone, it was a seek, which flushes.

Now `S_PGC_DONE` goes to `S_PRE_WAIT`, which is `S_ANGLE_PRE` widened to every PGC, and no cell loads
until `pre_done`. That is libdvdnav's order (`play_PGC`, PRE, `play_Cell`). The wait is bounded by the
same ~0.25 s watchdog, for a VM that never answers, and a jump can leave from it. Gate:
`iso_reader_predispatch_tb` fails if any byte of the dispatcher's cell streams (`run_angle.sh`, M6
removes the hold).

**Reader regression with the hold:** the baseline is the old reader and the microcode VM *with the same
hold patched in*, so that only the firmware differs. No verdict changes in any bench. The untimed traces
of eight benches (auddrain, auddrain_noaudio, celldur, cmdhold, menudrain, montage, vm, zerocell)
still differ, and were read by hand: how many bytes stream, and how often a loop turns, while the VM
thinks. Accepted. Since phase 6 job 4 `iso_reader_mount` and `iso_reader_raw` differ too: each mounts a plain program
stream, and the running-time probe (§4q) reads it before it plays. Ten in all.

### 4n. Phase 4 job 2: the HLI store and the buttons (contract, written before any code)

`dvd/nav_pci.sv` (498 ALMs and 4 M10K in the job 3 fit) decides which authored menu is on screen and which
button is selected. The decisions become C, in `dvd/fw/hli.h`. §3 kept "arming against the STC" in
logic; that is changed here, because arming is a compare against a 90 kHz clock whose result
matters at a frame's scale (16 ms), and the firmware looks every ~0.1 ms.

**What stays logic** (`nav_pci.sv` keeps its name and every port `emu.sv` uses):

- **The capture.** PCI bytes 0x60..0x315 and `vobu_s_ptm` go into a bank as they arrive. The store becomes
  four byte lanes of 1K (still 4 M10K) read a word at a time, and **five banks of 768 bytes** instead of
  four of 1,024: the screen, two pending windows, one waiting for the firmware, and one filling.
- **The commit latch:** at byte 0x315 the bank, and the STC of that cycle, wait for the firmware. The
  STC is latched because "committed before its window" (`nxt_pre`) is a fact about that cycle; a
  re-anchor after it is recorded as *after*.
- **The early answers.** `hli_seen` opens the subpicture gate for a packet that can be the very next
  sector (76 us at full rate, less than a pass), and `btns_pend` vetoes a user's Still off. Both also
  look at the waiting commit, in logic.
- **One-cycle inputs, latched:** the five keys, the numpad press, the VM's forced button, the
  re-anchor, and `menu_settled` (a level that can fall between two looks).
- **The outputs:** the rectangle, colour, command, selection and status registers.

**What leaves:** both pending slots, the disarm slot, every STC comparison, the coherence and re-judge
state, the promotion timer, the fetch FSM, the button and colour registers it filled, the activation
flash timer, and the group choice.

**The window** is `fw_io`'s third range, 0x2000_8000 to 0x2000_BFFF (`hw_*`):

| Address | | |
|---|---|---|
| 0x2000_8000 + 4k | R | store word k, big-endian as the packet is (k < 960; bank b starts at word 192 b; PCI byte n is byte n, or n - 0x300 from 0x300 on; `vobu_s_ptm` at 0x4C) |
| 0x2000_A000 | R | STAT: `{own[31], fill[25:23], cm_bank[22:20], disp_mode, disp_wide, keep, fresh, live, commit[10], park[8], re-anchor[7], force, num, act, rt, lf, dn, up}`. Reading it clears nothing |
| 0x2000_A004 | R | STC [31:0], now |
| 0x2000_A008 | R | the waiting commit's STC |
| 0x2000_A00C | R | latched values: the forced button, the numpad's, `hl_btnn` |
| 0x2000_A000 | W | ACK: write 1 to clear latched inputs |
| 0x2000_A004 | W | TAKE: the waiting commit is done with; the value is the next spare bank |
| 0x2000_A008.. | W | the rectangle (2 words: the button record's bytes 0-3 and 2-5, raw; the wiring picks the fields), colour, command (2 words), the trace's PTS |
| 0x2000_A020 | W | STATE: `{seen, pend, armed, btn_ns, btn_sel}` and the pulses, in one store |
| 0x2000_A024 | W | CLAIM |
| 0x2000_A028 | W | `vobu_s_ptm` of the newest PCI |

**Ownership** is the VM's (§4m). The module's reset (every load, seek and jump) clears `own`, the latches
and the outputs at once, so a highlight goes dark in the RTL's cycle; the firmware sees `own` low,
forgets its state, re-seeds the selection from `hl_btnn`, and claims. Writes before that are dropped, so
a pass the reset interrupted cannot re-arm the old menu.

**The order** is the order things happened: keys first (they were pressed against the menu on screen),
then the VM's force, then a re-anchor or a park that came before the waiting commit, whatever was
due before that commit, the commit, whatever the commit itself made due, and only then a re-anchor or
park that came after it. The last two inputs are the shell's work: while a commit waits it holds a new
re-anchor or park back, and latches it at TAKE. STATE goes last, so a pulse always finds its command,
colour and PTS in place. TAKE follows STATE, so `hli_seen` and `btns_pend` never blink between the
commit and the slot it went to. The STC is read before STAT: a clock older than the flags is
harmless, but a newer one could promote on a timeline the firmware does not know about yet.

**One kind of work a pass.** All of that in one pass was 8,405 cycles, over the 5,400 budget. A pass now
does the first thing that waits and returns: the button of the last promotion, the keys, judging a
commit, filing it, or the clock. What it leaves is not acknowledged, so it is still there, in order,
on the next pass. The longest chain (seen, judged, filed, promoted, button loaded) is six passes, ~1.2 ms
at the budget and ~0.5 ms typically.

**Overrun: the stream waits (2026-12-27).** As first written, a second commit while one waited was dropped
and a sticky flag said so (telemetry word 26 [5]), on the claim that it needs two NAV packs within one
pass. That was wrong twice:
- **Taking a commit is two passes or more** (one kind of work a pass: judged, then filed), up to ~1.5 ms
  beside a reader job. Atmosfear's menus put NAV packs with buttons 14 to 16 sectors apart, ~1.1 ms at
  the demux's full rate, and lost one on every start. The RTL took each commit in its own cycle.
- **The flag could not say so.** Quartus 17 ignored `hli_ovr`'s power-up value (written in the ANSI port
  list), made it a constant 1, and with it removed the other four fault sources from the OR. Every
  build from phase 4 on read `fw_io_err` 1 from power-up on every disc, and nobody asked why until the
  merge gate. `tools/check_port_init.py` gates the form and reads the synthesis report.

Now `nav_pci.pci_hold` holds the demux's input at the byte that would commit (0x315) until TAKE. It gates
both halves of the handshake in `emu.sv` (`check_fw_reader_wiring.py` [hli]). The hold is bounded at
131,072 cycles (4.9 ms): a CPU that never answers costs a dropped commit, which the flag reports, and
never the picture. A deeper queue was the alternative; it needs more banks, and the store is 4 M10K
full at five. Bench: `fw_hli_tb` step kind 15 and [ovr], mutants `hold_dead` and `hold_ever`.
**On the rig (2026-12-27):** `fw_io_err` 0 a minute into 11 launches (Atmosfear three times, menus, DTS, a
recorder disc, a UDF-only image, an SVCD) and after the `nav_diff` runs; Atmosfear raised it on every start before.

**Not a cycle match.** The highlight, a press and a promotion are up to a pass late (~0.1 ms, 0.5 ms beside
a reader job's slice). Everything else must be the RTL's: which button, which window, which command, in
which order.

**Verification:** `bench/dvd/fw_hli_tb.sv` runs the real image beside the old RTL (kept as
`bench/dvd/ref/nav_pci_hw.sv`) on generated NAV streams and the discs' own; then the module's existing
suites (`nav_pci_tb`, `hli_window_tb`, `nav_pci_rejudge_tb`) with the CPU in the loop and their mutations
ported to the C; then the wiring checks.

**Result in sim (2026-12-26).** `bench/dvd/run_fw_hli.sh`: the firmware beside the old RTL on random NAV
packets, keys, parks and clock moves. The native build (the same C, a coroutine on the real window) runs
thousands of steps in seconds, and the real image on the real CPU runs at the board's timing. Events in
the same order, the same state after every step; the worst pass is 5,243 cycles.

**What the A/B found, in the order it was found.** Every one is an ordering inside one pass that the RTL
had a cycle apart:
1. A park trusts the clock only *after* the promotion it brings. The other way round, a disarm parked on the
   old timeline went first and the menu stayed dark.
2. A park behind a waiting commit was judged before it and promoted the window being replaced.
3. A commit already due, with a re-anchor behind it, was never acted on: the clock had left.
4. A park on a head window with no buttons retires it and must then bring up the one queued behind. The
   park was acknowledged between the two.
5. The fallback timer kept its count across a window that arrived and lost its clock within a pass.

★ Random steps spaced apart found only the first. The others needed **directed overlaps**: two inputs
inside one pass, on purpose, with a floor on how often each is driven. Six mutations had survived until
those steps existed. That is the arm to write first for the next block.

**Two limits of the RTL, not ported:**
- Two promotions within one button fetch (~40 cycles) left the second menu with the first one's rectangle
  and command. The C loads each menu's own button.
- A key landing inside a move's button fetch was dropped. The C honours it.

**Speed facts for the next port:** a missed line of DDR3 code (8 instructions) costs ~38 cycles, a shift one
cycle a bit, a multiply ~34. Fields come out by halfword reads or by the window's wiring, not by shifting.

**The old suites run the same C** (`bench/dvd/hli_sim.sh`), with their mutations moved into it:
`run_hli_window`, `run_link_button`, `run_cmd_hold`, `run_still_off`, `run_kbd`.

### 4o. Phase 5: telemetry, the snapshot, the event log (decided 2026-12-26)

The plan was to turn all three into firmware buffers. Read closely, two of them did not need the CPU:
their area was *copies*, not decisions, and the third is the instrument the firmware is judged by.

- **`dvd_telem` stays logic, with its reply in a RAM.** It held every word twice (the sampler's registers
  and the copy frozen at the command: 960 flops) and a 31-way mux. The sampler now writes word n to
  address n of a 32 × 16 MLAB and stops while a transaction is open, so the RAM is the frozen copy.
  Same words, same order, same CDC filter. As C it would have cost the main loop a pass's work every few
  milliseconds, to save nothing more. One new condition: a command within 3.6 µs of the last one's end
  can read words from before it. The host polls every 20 ms or slower.
  Gate: `run_telem.sh` (M9 lets the sampler run on, M10 drops the CDC agreement: the bench's header
  claimed that arm, but nothing tested it until now).
- **`vm_snap` stays logic, with the position in its own buffer.** The 14 position words were 224 flops and
  a mux. They are copied, one a cycle, into the unused end of the snapshot's M10K when a snapshot completes;
  `busy` stays up until the last, and a NAV pack during the copy starts it again. The landing seek
  reads the applied load's target directly instead of a third copy. While a restore has the read port,
  the position words read 0. Gate: `run_vm_snap.sh --red` (S9, S9b to S9d).
- **`nav_trace` stays as it is until the merge gate.** Every latency in §6 is measured by its timestamps
  (0.356 ms, taken in the cycle of the event). Logged by the firmware, an event would carry the time the
  firmware got to it, so the very delay being measured would vanish from the measurement. Its 328 ALMs
  can be looked at again once v0.12.0 has been compared.

### 4p. The fit after phase 3 and phase 4 (2026-12-26)

`DVD_fwspike_20261227_0340.rbf` (commit `84bccd55`, SEED 7, first seed tried; `BUILD_DATE` is UTC): timing-clean
(clk_dec 90.50, clk_mem 101.45, `clock_check` PASS). It contains jobs 4 to 9, the VM and the buttons, not phase 5.

| | v0.12.0 | job 3 fit | this fit |
|---|---|---|---|
| ALMs needed | 41,337 (99 %) | 39,054 | **36,658 (87 %)** |
| M10K | 528 | 548 | 538 |
| DSP | 86 | 84 | 84 |
| `dvd_iso_reader` | 5,072 | 4,336 | **2,848** |
| `dvd_vm` | – | 923 | **377** |
| `nav_pci` | – | 498 | **110** |
| `fw_cpu_sys` / `fw_io` | – | 907 / 590 | 917 / 588 |

The ALM half of the headroom floor (≤ 90 %) is met. The M10K half (≥ 20 free) is not: 15 are free.

**Shallow memories.** An M10K is at most 40 bits wide, so a wide, shallow memory burns whole blocks. Two of them
are now MLABs: `xfifo_sc` at 16 words or fewer (the motion vector FIFO, 8 × 188, was 5 blocks for 1.5 kbit)
and `pts_assoc`'s ring (16 × 57, 2 blocks). Expected −7 M10K for about +130 ALMs, and the next fit agreed
(table below). Next candidates if more are needed: `idct_dta_ram` (32 × 72, 2) and `mem_req_prefetch`'s slots (4 × 88, 3), left
alone because the second sits on the `clk_mem` path that was retimed for speed (`timing.md`).

Later fits, all SEED 7, timing-clean unless marked ⛔. From phase 5 on, **both halves of the headroom floor are met**:

| Fit | ALMs needed | M10K (free) | DSP |
|---|---|---|---|
| phase 5 (`9d4d496f`) | 36,278 | 531 (22) | 84 |
| phase 6 job 1 (`77a25eb6`) | 36,406 | 529 (24) | 84 |
| ⛔ phase 6 jobs 2 and 3 (`23378be5`) | 36,544 | 529 (24) | 84 |
| phase 6, all four jobs (`a3fc52c9`) | 36,460 | 531 (22) | 84 |
| **the final build, with the parser fix** (`bc3dfb7c`) | 36,460 | 531 (22) | 84 |

The last row is the merge gate's build: `clock_check` 0 failures and 0 warnings; against v0.12.0 (41,337 ALMs, 528, 86)
that is −4,877 ALMs, and the device is at 87 %.

⛔ The jobs 2 and 3 fit **fails** `clock_check`: `pts_assoc`'s ring misses `clk_dec`'s hold by 73 ps at −40 °C. As an MLAB its write
address register is fed straight from `wr_ptr`, with no logic in between, and two earlier fits had only been lucky. It is
back in block RAM (+2 M10K). `xfifo_sc`'s shallow FIFO stays an MLAB; `clock_check` watches it.

⚠ The job 1 fit's `clock_check` passes with one warning: `clk_hdmi` at −3.386 ns, stock `ascal`'s own path, which moves
from fit to fit (`timing.md`) and is now past the −3.0 ns the check calls usual.

### 4q. Phase 6: what it needs first, and the DVD-VR job (contract, written before any code)

The goal is §7a item 1: a DVD-VR image plays on **stock** Main. Two shapes in the way: the CPU has no memory
for a disc's tables (736 bytes of TCM are left, and they are the stack), and the pump's linear path knows one
run of sectors from LBA 0. Three jobs:

**Job 1: writable DDR3 (XDATA), and the title VOBs' table in it.**

- **The window.** CPU bytes `0x4001_0000`–`0x4007_FFFF` (448 KiB; job 2 made it 896 KiB, to `0x400E_FFFF`; since 2026-12-28 it starts at `0x4001_4000`, 880 KiB) are read/write DDR3, straight after the code image's
  64 KiB in the same window, served by the same `fw_xmem` (ram2 bytes `0x3082_0000`–`0x3088_FFFF`, inside the
  retired audio window that ends at `0x3090_0000`). Code and data share the port and the line buffer.
  - A write is one 64-bit beat with the store's byte enables, acked when the command register takes it. One port, one
    master, commands in order: a later read sees it.
  - A write into the buffered line drops the line. (Patching it would be faster and one more thing to get wrong.)
  - The first 64 KiB stay read-only: a store there is acked and dropped, as before.
  - Contents are undefined after configuration **and survive a core reset**. Firmware initialises what it uses.
  - Cost of an access: ~2 µs worst (a miss behind a DTS read), so nothing in the per-pass path lives there.
- **`MAXEXT` goes to the spec maximum.** The walk writes all title VOBs (99 sets × 9 parts = 891) to a table in XDATA.
  The pump only ever reads the *playing* set's entries (at most 9, `eff_base..eff_base+eff_cnt`), so choosing a
  title set copies its entries to `ext_mem[0..8]`, which shrinks from 100 entries (2 M10K) to 16 (an MLAB), and
  `eff_base` leaves. A 10th part in one set cannot be named (`VTS_xx_1`–`9`); an 892nd VOB cannot exist.
  This closes the gap §4d recorded. The per-set rows (1,800 bytes of TCM) move to XDATA with it.

**Job 2: the mapped linear stream, UDF and the VR index.**

- **The pump gets a map, not a table.** In linear mode `strm_blk` stays the position in the *virtual* stream, so
  seeks, the playhead, the bar, the scrub clamp and the end of the stream do not change. New: `map_on`, and one
  run `{delta, end}`: virtual blocks below `end` are at disc sector `strm_blk + delta`. At `end`, and on every
  linear seek, `map_ok` drops and the pump stops *issuing* reads. The firmware polls for it once a pass, looks the
  block up in its run list (XDATA, binary search) and writes the run that holds it.
  - Nothing is flushed at a join. The 16 KB cache holds ~13 ms at 10 Mbit/s; the firmware answers in under 1 ms.
  - It is §3's rule kept: a run is up to 1 GiB. A disc has a few to a few hundred.
  - With `map_on` = 0 the path is today's, bit for bit.
  - (As built: no `{delta, end}` registers of its own. Extent 0 is the map; see the result below.)
- **The virtual size** replaces `total_blocks` while `map_on`.
- **UDF** (`dvd/fw/rd_udf.h`): the scope and the refusals of `dvd_udf.cpp`, which stays the reference: Type-1 or
  Sparable, short/long descriptors, continuations, unrecorded extents, deleted entries skipped. Entered from
  the mount walk where it now gives up: sector 16 is not `CD001`, or an ISO9660 root has no `VIDEO_TS`.
- **The index** (`dvd/fw/rd_vr.h`): `parse_ifo` and `parse_marks` of `dvd_vr.cpp`. It fills the run list and the track
  table (`toc_store` gains a firmware write port; the Main's download keeps priority).
- **Aspect:** Main rewrote the sequence header's aspect nibble in the bytes it served. In the core that is a patch
  on the video elementary stream entering the buffer, armed per recording by the firmware.
- **CPRM:** a scrambled recording is left out, as in Main, and the player says so.
- **On the custom Main nothing changes:** it claims the disc first and serves the flat stream, whose sector 16 is
  not a volume descriptor and whose sector 256 is not an anchor.

**Job 3: UDF-only DVD-Video images.** The same UDF lookup feeds `VIDEO_TS`'s entries to the existing walk.

**Job 1 result (2026-12-26, sim).** Built as written above.

- **What the CPU got:** `fw_xmem` takes stores (`c_we`/`c_sel`), `fw_cpu_sys` decodes the 512 KiB window, and
  `dvd/fw/xdata.h` names what lives there (`FW_XDATA`; the linker section is NOLOAD, so nothing zeroes it).
  Free TCM went from 736 to about 2,300 bytes.
- **What the pump lost:** `ext_mem` is 16 entries in an MLAB holding the playing set only, the indices are 4 bits,
  `eff_base` is gone.
- **Overflow is loud.** A directory that names VOBs twice can still pass 891 entries, or 15 in one set (the pump's
  4-bit count). What is over is left out and the firmware raises `rd_fw_bad` (reader window `W_FAULT`), which is
  the telemetry's firmware-fault bit.
- **Gates:** `run_maxvob.sh --red` (a 99-set, 891-VOB directory: the largest, first and last set each play exactly
  their nine VOBs in order; two overflow directories), `run_fw_xmem.sh --red` [xdata] (random byte lanes at both
  ends of the window, beside code refills, DTS traffic and resets), `run_fw_cpu.sh --red` [xmem] (the C side, a
  store to the image included), `check_fw_xmem_wiring.py --red`, and the reader regression with no output change.
- ⚠ A bench trap: a slave model smaller than the window aliases its top onto whatever sits at the bottom. The first
  run "failed" the DTS master for that reason.

**Job 2 result (2026-12-26, sim).** Built as written above, with these choices made on the way.

- **The parse is a coroutine** (`dvd/fw/coro.h`), not a state machine. The reader's other jobs keep an explicit state
  and return at each sector read. A filesystem walk is several calls deep when it needs a sector, so it runs on its
  own 1 KiB stack and yields there, and once per slice. There is one, it never nests, and nothing preempts it. A mark
  in the stack's last word is checked at every return: an overflow is a fault and ends the mount.
- **Tables** (XDATA, 896 KiB now): the index 512 KiB, 1,024 programs, 4,096 marks, 8,192 runs, 8,192 extents of the
  open file, 4,096 spared packets. DVD-VR's own maxima are 99 programs and 999 marks a disc. The others have no stated
  maximum known to us; passing any of them raises the firmware fault or refuses the disc, never a shorter disc in silence.
- **The pump.** `ext_mem[0]` is the map: its start is the run's *offset* and its length the *virtual stream's*, so the
  read address and every end-of-stream test stay the ones the linear path had. New are `map_on`, `map_ok` and `map_end`.
  JOB bit 29 asks for a run while no job is open. The firmware's last write names the block it looked up, and the pump
  takes the run only if that is still the block it wants: a seek can land between the two.
- **Aspect.** The run carries the aspect, the reader hands it out as `lin_asp` when the cache has given out the last
  byte of the run before, and `dvd/seq_aspect.sv` puts it into `00 00 01 B3`'s fourth byte after `ps_demux`.
  It can lead by the 16 bytes of `ps_stream_fifo`. That is exact in effect, because a recording never ends within 16
  bytes of a sequence header.
- **The track table** goes through `toc_store`'s download registers, one strobe a word. A download in progress wins.
- **What a refusal does.** UDF alone and not a recorder's disc: the image streams flat, as it always did. An ISO9660
  disc with no `VIDEO_TS`: an error, as it always was. All recordings protected: an error and `PROTECTED nn` for as long
  as the disc is in. Some protected: `PROTECTED nn` once, and the rest plays.
- **Cost:** a mount of the fixture disc takes 11 ms of parse. A flat file never pays a read for this. Cold code +9 KB
  (38.6 of 53.2 KB used); TCM +1.1 KB, which is the coroutine's stack.
- **Gates:** `run_vr_fw.sh --red` (the parse on the host against the Main's own code *and* the fixtures' manifests;
  11 fixtures, a bridge disc, two real recorder images; 19 mutants), `run_vr_map.sh --red` (the reader, the CPU, the
  demux, the patch and the table together: played end to end, and 48 seeks a disc, a third of them cut short),
  `check_vr_map_wiring.py --red`, `transport_hud_tb` T25i–k.
- ⚠ A bench trap: the CPU's clock in the reader benches runs only while a job is open, so the first run stalled at the
  first join. `fw_open` now also covers a wanted run.

**Job 3 result (2026-12-26, sim).** `dvd/fw/rd_uvts.h`: `VIDEO_TS` read from UDF, for an image without ISO9660 or one
whose ISO9660 leaves the directory out.

- The mount's walk depends on name order (a set's IFO and menu come before its titles), which ISO9660 guarantees and
  UDF does not. So the names go into a table with one place per possible file (12 a set, 1,200), and the files are
  opened in that order. No sort.
- Each file goes into the same tables the walk fills (`mount_title` was split out of it), and the rest of the mount
  is the same code.
- DVD-Video wants every file in one piece. A title VOB in several is taken piece by piece. Any other file in several, or
  one that cannot be read, is left out and raises the firmware fault.
- Behaviour change: an ISO9660 disc with no `VIDEO_TS` used to be an error at once. It is now one only after UDF has none
  either.
- Cost: a UDF mount of the fixture (28 files) takes 24 ms of simulated time against 7 ms through ISO9660, because UDF
  needs a read per file.
- **Gate:** `run_uvts.sh --red`: one disc written by `genisoimage` with both file systems, then with the ISO9660 removed
  or hidden, the UDF directory reversed, and a VOB in two pieces. After the directory walk, every sector read must be the
  one the ISO9660 mount reads.
- **Library sweep** (`tools/udf_vts_sweep.py`, 2026-12-27): the firmware's UDF file list against each image's own ISO9660
  directory, 1,582 images with both. 1,578 agree to the block. The four that do not are the discs' doing: one has junk
  UDF entries (100 GB files, a copy-protection trick), one names its files differently in the two, one gives
  its IFOs one block less, and one has no UDF at all. The sweep found two faults in the first version, both fixed and in the fixture:
  a VOB of exactly 1 GiB (two pressed discs), whose length spills into the type bits, read as empty; and an empty file raised the fault.
- No commercial or library image is UDF-only (0 of the library census), so the rig test is a converted disc.

**A bound lost in the port (2026-12-27, found by reading the parsers against hostile input).** `dvd_vr.cpp` checks a chapter cell's
length as a 64-bit product; the C did it in 32, so a damaged table whose entry count times stride passes 2^32 was
accepted and read outside the index. The bound is a division now. `tools/vr_fixture.py --variant wrapmark`,
`run_vr_fw.sh --red` R20. The gate's HIL ran on `a3fc52c9`, without it; the final build (`bc3dfb7c`) has it, with the same RTL and the same fit (36,460 ALMs, `clock_check` 0 fail, 0 warn). No undamaged disc takes that path.

**HIL of jobs 2 and 3 on stock Main (2026-12-27, `DVD_fwspike_20261227_0506.rbf`, functional only: see the fit above).** Two recorder images
(6 and 5 recordings, 480- and 240-line) through one key script (Next ×4, Prev, a D-pad seek) on stock Main, then on the
custom Main, which does the parsing itself: every recording count, total, popup, raster and seek the same, with sound. The
UDF-only movie disc boots through its First Play to its animated menus and plays from them, on both Mains. Control:
v0.12.0 on stock Main streams both images as raw bytes, with a clock that means nothing.

**Job 4: the exact running time of a plain `.mpg`/`.VOB`** (§7a item 2; `dvd/fw/rd_flat.h`).

- **The spec** is `main/support/dvd/dvd_flat.cpp`: the earliest PTS at the head and the latest at the tail give the running
  time, three samples inside must agree with it to a quarter, and the rate goes out as a one-entry track table of
  kind 3. The other tables of item 2 have no stock-Main form: a VCD's track stops come from a drive's TOC or a `.cue`,
  and a single `.bin` carries neither.
- **When:** at the mount, once the image is known to be a flat stream and byte 0 is a pack header. Main went by the
  file's name, which the core does not have.
- **Reads:** each end stops after six stamps, a sample at its first, and a packet's payload is stepped over by its length.
  A mount reads 55 to 120 sectors where Main reads 700 KB, for the same number on every file tried.
- **Whose table:** Main's, always. `toc_store` refuses the firmware's words once a download is good for this mount
  (`dl_own`), and a later download replaces the firmware's table. The probe also stops at the first sector read
  after Main's table arrives, so a mount on the custom Main pays one or two reads.
- **Not timed**, as with Main: no video PTS at an end, a clock that restarts, a rate outside 100–12,000 blocks per
  10 s. The clock then measures as it plays, as it always did.

**Job 4 result (2026-12-27, sim).** The firmware gives the Main's rate exactly on ten made streams and 14 real files (SVCD
rips, MPEG-1 and PAL VOBs, a 55-minute VOB, and four VOBs that cannot be timed). Cost at the mount: about 9 ms
of CPU for 25 reads. The first version looked at every byte and took 27 ms. +2.4 KB of cold code, one flip-flop of logic.
**Gate:** `run_flat.sh --red`. When Main's own probe goes (it is the oracle until then), the custom Main mounts such a file with
fewer reads than today.

**Oracles:** `tools/vr_fixture.py`'s images and `expected.bin`; `dvd_udf.cpp`/`dvd_vr.cpp` compiled for the host beside the
firmware C over the same images; the real D1–D3 images. **Gate:** on the custom Main no change against v0.12.0,
and a new stock-Main arm on the rig.

### 4r. When the CPU stops: the watchdog, the trap vector, the stack (2026-12-29)

**Why.** Before this branch each control function was its own logic, so a fault in one left the others
working. Now one CPU runs the menus, the seeks, the transport and the status line. If it stops, the
disc plays on and nothing answers the remote. A review before the merge asked what restarts it. Nothing did.

**What was found.** A CPU exception did not even stop it. VexRiscv's `mtvec` has no reset and no initial
value, so the FPGA powers it up as 0, which is the firmware's own `_start`. An illegal instruction or a bad jump
restarted the player with its state wiped, under a disc still playing, and raised no fault.

**What there is now.**

- **`dvd/fw_guard.sv`.** The main loop writes `OUT_SEC0` once a pass (~100 us). After 0.5 s without that
  write the guard resets the core through `user_rst_q`, the OSD Reset's own path, waits for 0.2 s of running
  firmware, and mounts the image again (`fwg_remount` joins `start_streaming`). The disc starts over by itself.
- **It cannot loop.** A second stop within 30 s resets without mounting again, because the disc may be what
  stops it. After a third the guard gives up. 30 s of running clears the count.
- **It is never silent.** `fwg_bitten` is telemetry word 14 [15], set until the FPGA is configured again.
- **`mtvec` points at `_trap`** (`dvd/fw/start.S`), a loop the guard sees.
- **The code half of the TCM refuses stores** (`fw_cpu_sys.sv` `TCM_RO` = 0x2800, link.ld's lowest `.bss`). A reset
  does not reload the TCM, so a stray store into the code would survive every recovery. The store is dropped
  and `ro_err` raises `fw_fault`.
- **The stack is measured.** `tools/check_fw_stack.py` walks the built image's call graph and fails the build within
  128 bytes of the end; it refuses recursion, unknown pointer calls and computed frames. Today: the main stack
  400 of 592 bytes, the coroutine 400 of 956 (with the VCD player 464 of 672 and 496 of 956). At run time `stack_ok()` reads a 16-byte guard below the
  stack once a pass and stops the CPU when it has changed. It was one word first, and in another image of this
  firmware a frame's padding fell on it and the overflow stepped across (2026-12-30). 16 bytes can still be
  stepped over, so the build check is the proof and the guard is the second line.
- ⚠ **`stack_ok()` runs from the TCM.** From XMEM its cache misses made the longest pass up to 240 cycles longer, and since
  the overlays give way to a long pass (`OV_BUSY`), the seek bar's worst lag went from ~65,000 cycles to 110,000. To make room, the
  linker's stack floor went from 640 to 576 bytes; the measured need is 400, and the check wants 128 more.
- **The first build with the VCD player failed the check:** `pb_goto`, `pb_start` and `pb_ended` called each other. One turn at most in
  fact, but nothing proved it; `pb_over` is the half that cannot jump, and the ring is gone.

**What it does not cover.**

- A loop that still runs but decides wrongly keeps kicking.
- Corrupted data in the DDR3 half of the image is not repaired: the copy runs once, at configuration.
- An audio CD, or a VCD whose track table is the Main's, is reset but not mounted again (`no_remount`): the
  Main sends the table once, at its own mount, and without it the disc plays wrong. It ends at the logo. A VCD whose own
  tables parsed is mounted again: the firmware builds its table from the disc (`toc_store.from_main` tells the two apart).
- The place in the film is lost.

**Gate:** `bench/dvd/run_fw_guard.sh` (`--red`: ten mutants). It builds the player with `HANG=1..5`, runs each on
the real CPU and stops it with the A-B Repeat key: a loop, an illegal instruction, a stack overflow, a store into
the code, a jump to nowhere. The first, second, third and fifth are bitten once and come back; the fourth is dropped,
flagged, and the CPU runs on; the shipped image is never bitten. `tools/check_fw_guard_wiring.py --red` holds emu.sv
and the constants. ⚠ The bench sets `mtvec` to 0 by hand: the simulator randomises it, and with a random vector
the missing-trap mutant hangs and passes.

**On the board (✅ 2026-12-30, `DVD_fwspike_20261230_0437`: 34,258 ALMs, one more than without the guard).**
`tools/fw_hang_rbf.sh` swaps a `HANG` image into the fitted core with `quartus_cdb --update_mif` (§4a), so no
shipped build carries the trigger, and `tools/hil_recover.py` presses the key and judges 20 ms telemetry. 12 stops
(a loop, an illegal instruction, a stack overflow; playing, in a menu, while loading; from the drive and
from an image): the reset came 0.52 to 0.56 s after the press, a picture 0.3 to 0.8 s after that, and Next Chapter or
the menu's highlight worked again. An image that stops at every mount (`HANG=6`) is reset twice and stays at the
logo. The Main logs "the player CPU stopped; the core reset itself" and sets `flags.fw_restart`.
The final build (`DVD_fwspike_20261230_0642`, the 16-byte stack guard) repeats it from the drive: 8 stops, reset after 0.52 to
0.54 s (1.01 s for `HANG=6`), a picture 0.8 to 1.3 s after the press.

### 4s. VCD and SVCD as a player (contract, written before any firmware code)

The disc's own tables (`INFO`, `ENTRIES`, `PSD`) are read by the firmware, which decides what plays next; the reader learns
one new thing, a **play item**: start at this sector, stop exactly after that one, say so. White Book playback control is
then firmware only (`dvd/fw/rd_vcd.h` reads the tables, `dvd/fw/pbc.h` runs them).

**Positions stay physical.** `strm_blk` is the 2,048-byte block of the file, as before, so the bar, the clock, scrubbing and
the track table do not change. Only raw (2,352-byte) images have items.

**The reader** (window words, `raw_mode` only, written *between* jobs, no claim needed):

| Word | Name | Meaning |
|---|---|---|
| 0x40C | `W_IT_END` | the block after the one that holds the item's last byte; 0: no end (the file's) |
| 0x40F | `W_IT_POS` | `raw_pos` at the first block's first byte: 0, or 2352 less the distance to the first sector |
| 0x404 | `W_IT_GO` | the first block. Written last: it raises the same seek a user's scrub does |
| JOB bit 28 | `JOB_ITEM` | parked: the item's (or the file's) last byte has left the pump, and no seek is pending |

- **The end is a block, not a sector.** A sector is longer than a block, so at most one sector starts inside the item's last
  block, and that one is never the item's: the pump drops it. No second counter is needed.
- **The start is exact.** A user's seek uses the reader's approximate block-to-sector sum and drops the partial head sector;
  an item brings its own `raw_pos`.
- A user's seek inside an item keeps the item's end. A mount clears it. A user's seek in the same moment outranks a start.
- `it_start_o` pulses with the `seek_ack` that starts an item. `mode_realign` opens its mount window on it, because a
  704x480 still followed by a 352x240 film changes the raster exactly as a mount does (the issue #205 cut).

**The demux.** At an item's end the input runs dry; the demux then feeds one `00 00 01 B7` and the still-frame filler, so the
decoder puts out the last picture it holds. Once per item. While parked, the decoder's watchdog is held off as in a
DVD still. `vid_sid` picks the video stream, 0xE0 plus it: film is 0xE0, a White Book still 0xE1 (352 wide) or 0xE2 (704
wide), and one segment interleaves both. The other streams are stepped over by their length.

**What the firmware must do.** On its own initiative it starts the next item only once JOB_ITEM is set *and* the audio and
the video buffer have been dry (`SCR_F_AUD_DRY`, `SCR_F_VBUF_EMPTY`) for 0.3 s, or 5 s at the latest: the rule and the
numbers of `dvd/lin_junction.sv`, and for the same reason. The start flushes everything, so starting early cuts the end off. A
viewer's choice starts at once.

**An SVCD's clock (`SEARCH.DAT`; written before its code).** An SVCD's stream is variable-rate, so a sector does not give a time. Its
`SVCD/SEARCH.DAT` does: the address of the picture nearest every `f` half seconds, `f` from the file (the specification fixes 1; a real
disc has 4), over all the films one after another, 32,767 points at most.
- **Kept** as file sectors, three bytes each, in `xd_fx` (a UDF file's runs, which no raw disc has; the most points fit it exactly).
- **Refused whole** when a field is out of range, an address falls, or it needs more than 170 sectors a second (a CD at double speed gives
  150). Then, and on every VCD, the clock is the constant 75 sectors a second, which is exact for a VCD.
- **`sr_time(sector)`** is in 1/16 s, straight between two points; past the last, at the average rate. `sr_sect(time)` is its inverse.
- **Everything the viewer sees goes through these two** once a table is there (`sr_on`): elapsed, total and preview (`lin_secs`), a D-pad
  jump, and a held scrub, whose cursor is then placed by the time counted and not by a rate. Times count from the film's start, because
  the table's own total slips by about a second a film. `blk10` stays the constant, as the flag that a rate is known.
- Before the first film (stills) the constant holds.

**Auto Pause (the contract, written before its code).** A sector whose submode has the trigger bit (0x10) asks the player to pause on the picture it
belongs to: in a play list for the time in the list's byte 13 (coded as the wait is; 255 for ever), in a selection list with no time given,
so for ever. A byte of 0 is no pause. Play goes on at once; the other keys do what they always do, and a digit's second still runs out. Without
lists there is no rule, and no pause.
- **The bit's way to the picture.** The reader sees the submode when the sector goes *into* its cache, far ahead of the screen. It keeps the
  cache address (one at a time; a second trigger before the first has left is the same moment) and pulses `trig_o` when that byte leaves.
  `dvd/cd_trig.sv` gives it the next video PTS out of the demux. The FIFO between them can make that one picture early; the
  specification allows ten.
- **`IN_TRICK [20:4]`**: `{count[3:0], pts[23:11]}`, on the scale of `VCD_I_STC` (22.8 ms). The count goes up once a trigger. (The slot had
  room; a slot of its own would touch every bench.)
- **The firmware** keeps up to 8 of them (more: `W_FAULT`), the same time once, dropped at every item start and seek. The first in line
  fires when the clock reaches it, *having been seen before it*, or 0.7 s after it came: right after a flush the clock is still the old one.
  An item does not end while one waits. Those that arrive during a pause wait too; the viewer's own pause holds them all.
- **`OUT_VCD [10]` `VCD_O_PAUSE`**: its rising edge sets `pause_q`, its falling edge clears it. The viewer's Play (or a jump) clears `pause_q`
  itself, and the firmware, seeing no `OVG_PAUSE`, drops the bit. The status line does not come up for a pause of the disc's own.

**Fast forward and rewind (likewise).** Trick play as on a DVD (`trick.h`: the same entry, speeds, cadence and exit), over a
stream that has no VOBUs to walk. Measured: every I picture of the sampled discs follows a sequence header, at most 41 sectors apart on a VCD
and 89 on an SVCD. So a **segment** is: start at a sector, stream until one I picture has passed `trick_es_filter`, stop.
- **Start**: `W_IT_POS`, `W_IT_GO` as for an item, but while `trick_en` is up. The reader then pulses `seg_ack` instead of `seek_ack` and
  `it_start_o`: everything in front of the decoder is emptied (cache, FIFO, demux, filter), the decoder and its buffer are not. The splice is
  clean, because the last picture has already gone through the filter whole.
- **Stop**: the filter's `cut` pulse. The reader asks for no more blocks, the filter (`once`) lets nothing more through.
- **`JOB_SEG`** (JOB bit 27): stopped so. The firmware starts the next segment once that or `JOB_ITEM` is up *and* 250 ms have gone, or
  after 3 s. `it_end_o` stays low in trick play: a segment that meets the file's end must not feed the end-of-item filler.
- **Where**: 4, 10, 30 or 120 s from the last segment by `sr_off` or the constant rate, kept inside the film (in a list) or the disc's films.
  At the film's edge trick play ends there, as at a DVD's.
- **Who may**: `OUT_VCD [11]` `VCD_O_TRICK`: a film is playing, no menu, no still, no pause of the disc's own. `emu.sv` ORs it into
  `trick_allowed`. A key that starts another item first drops the bit, waits for the exit, then acts: a start while `trick_en` is up
  would be a segment. Meanwhile the event stays pending and is hidden from `toc.h`, which would answer it with a seek of its own.
- **The clock** is of the place trick play is going to, not the reader's: with a block still on its way the reader is a step behind.
- The exit is the ordinary seek to the last segment. A lone track without tables has it too. A flat `.mpg` does not: nothing says
  where its sectors start.

## 5. Firmware structure and responsiveness

Users praise how responsive the player is. Firmware adds microseconds to milliseconds (estimates:
a highlight move ~5 µs at 27 MHz; a worst-case command list ~1–2 ms; a jump +1–5 ms of parse,
mostly overlapped with sector fetches) against operations that take ~100 ms or more. The real
risks are design mistakes, so these are rules:

- **One serial CPU:** hardware latches inputs (edge registers plus an IRQ), and the main loop
  services them at the top of every pass, with bounded work per pass.
- **Long parses are resumable state machines.** A sector wait spins only inside the job's
  slice (`RD_SLICE`, §4d), and the job yields once the slice is spent.
- **No sleeps or settle delays, and no polling loop that is not bounded by a slice.**
- **A cycle budget per handler**, checked in the ISS: highlight move, worst-case command list, a
  jump's parse, a seek's arithmetic. Hot handlers must not depend on DDR3 cache misses.

## 6. The v0.12.0 benchmark (phase 0, before any firmware RTL)

**Instrument (built 2026-12-24, `feature/fw-baseline`).** `tools/fw_bench.py` scores each
probe press from the nav event FIFO (`dvd/nav_trace.sv`, `hil_play_harness.md` "Nav event
FIFO"), whose timestamps resolve 0.356 ms on the board's clock. Each measure runs from **JOY**,
the key arriving in the fabric, so the ssh / key daemon / Main path (2–13 ms, not the core's)
stays outside it. That path is still recorded as `key_path` so a harness change shows up.

- **Why not the capture or telemetry.** The capture resolves 16.7 ms. The fast telemetry rows
  come every ~21 ms with up to 150 ms of jitter (measured on .149). Either alone would put the
  noise floor at about the one-frame gate.
- **Two new events** (`dvd/fw_bench_ev.sv`, nav_trace X2, code 16). Neither existed:
  - **SEL**: nav_pci's selected button changed. In a firmware build the CPU writes the same
    register for the highlight renderer, so the event means the same thing in both builds.
  - **PIC1**: the first picture picked up after a load/seek/mount/soft flush ends. The
    decoder stays hardware in every build.
  - Gates: `bench/dvd/run_fw_bench_ev.sh --red`, `tools/check_fw_bench_wiring.py --red`.
- **The baseline build** is v0.12.0 plus this event only (`dev-fwbaseline`). It is A/B'd
  against plain v0.12.0 (`hil_suite.py`, and the latencies the old events can already see:
  JOY → FLUSH, JOY → BTN_ACT) to show the instrument is inert.
- **Scenarios** are `"bench"` scenarios in the disc profiles (`tools/hil_discs/`), whose steps
  carry `"probe": "<kind>"`. The first is `i_robot.json`: Menu from the studio intro, four
  highlight moves, Select, three chapter skips, three D-pad seeks, Menu.
- **What v0.12.0 already shows** (one run, 2026-12-24): a chapter skip flushes 500 ms after
  the key and a D-pad seek 400 ms after. Both are deliberate coalesce windows (`dpad_seek.sv`
  `COALESCE`, ~400 ms; the chapter burst likewise), and a firmware port must keep them.
  Menu flushes in the same 0.36 ms tick as the key, then runs about ten VM/reader PGC hops in
  ~60 ms before the picture returns at ~150 ms. That chain is what firmware would slow.
- **Capture end-to-end** (press → new picture on the wire) is not scored yet. PIC1 is the
  core's own "first picture", and display after it is unchanged hardware.

**Latency measures:**
- key → highlight;
- button activation → jump → first picture;
- chapter skip → first picture;
- time seek → first picture;
- menu entry; title start;
- mount → First Play.

**Discs:** the menu-heavy and interactive `hil_suite.py` profiles (Dragon's Lair, Thayer's Quest,
The Weakest Link, Scooby-Doo), a seamless-branch title, a multi-angle title, a TMAP-seek disc,
VCD/SVCD, a DVD-VR image.

**Noise floor = the gate's definition.** Run v0.12.0 against itself N times. Record p50, p95 and
max per measure per disc in a baseline table here. A firmware build regresses a measure when its
p95 or max moves by more than max(v0.12.0's own spread, one display frame: 16.7 ms NTSC, 20 ms
PAL). Score the tails, not the mean. `fw_bench compare` also gates p50 on the same threshold
(a median shift that leaves the tails alone is still a regression).

**Baseline, first disc (2026-12-24, rig .149, I, Robot `bench` scenario, 2 × 10 reps).**
Recorded on `dev-fwbaseline` (v0.12.0 + the X2 event), which is inert: `hil_suite` quick tier
against plain v0.12.0, 14 checks, 0 regressions. Runs: `tools/streams/fw_bench/base_a`,
`base_b` (gitignored). Each cell is set A / set B, ms, timed from the key's JOY event:

| measure | p50 | p95 | max |
|---|---|---|---|
| highlight move → `sel` (4 moves) | 0.0 / 0.0 | 0.0 / 0.0 | 0.0 / 0.0 |
| button → BTN_ACT | 0.0 / 0.0 | 0.0 / 0.0 | 0.0 / 0.0 |
| button → flush | 1.1 / 0.4 | 1.1 / 1.1 | 1.1 / 1.1 |
| button flush → cell (`parse`) | 4.4 / 4.6 | 4.9 / 8.7 | 5.0 / 9.2 |
| button → first picture | 16.2 / 26.7 | 35.5 / 40.3 | 39.8 / 43.4 |
| Menu (from the film) → flush | 1.1 / 1.2 | 2.0 / 2.0 | 2.1 / 2.1 |
| Menu flush → cell (`parse`, ~10 PGC hops) | 84.8 / 87.7 | 92.0 / 98.3 | 92.5 / 99.9 |
| Menu → first picture | 207.5 / 226.3 | 218.2 / 240.5 | 221.5 / 245.3 |
| Menu again (from the feature) → `parse` | 11.0 / 11.7 | 12.6 / 32.2 | 12.8 / 42.3 |
| Menu again → first picture | 97.4 / 99.4 | 102.8 / 240.3 | 104.9 / 252.1 |
| chapter skip → flush (×3) | 499.9–500.1 | ≤ 501.0 | ≤ 501.0 |
| chapter skip → first picture (×3) | 659–695 / 666–692 | 672–733 / 682–709 | 673–749 / 682–709 |
| time seek → flush (×3) | 400.0–400.4 | ≤ 401.1 | ≤ 401.4 |
| time seek → first picture (×3) | 578–603 | 629–658 | 641–669 |
| mount flush → cell (`parse`) | 77.3 / 77.3 | 133.7 / 97.9 | 154.7 / 108.8 |
| mount flush → first picture | 448.9 / 464.0 | 585.8 / 521.6 | 625.8 / 531.6 |

What the baseline says about the gate:
- **Decisions are tight; pictures are noisy.** Every key → decision measure (sel, BTN_ACT,
  flush) is within ~1 ms across all 20 reps; the 400/500 ms are `dpad_seek`'s and the chapter
  coalesce windows, by design. First-picture times spread by 50–300 ms, and set B's Menu-again
  has 4 of 10 reps at 141–252 ms against ~97. That spread is share I/O and decoding, which the
  firmware does not touch.
- **`parse` isolates the firmware's part** (`fw_bench.py` `parse_time`: flush → the last CELL or
  PGC event before the first picture). Chapter skips and time seeks have no CELL/PGC event in
  that window, so for them flush → first picture stays the measure. ⏳ An X2 bit for "the
  reader's first stream sector after a flush" would isolate it there too (18 payload bits free).
- **There is session drift, not just rep noise.** Menu → first picture's p50 moved +19 ms from
  set A to set B, with the same build on the same rig. Two sets underestimate that. So the gate
  run for a firmware build should **interleave** the two builds (v0.12.0, candidate,
  v0.12.0, … one flash per rep), so that drift lands on both arms equally, and take the floor
  from the v0.12.0 reps within that same session.

**Baseline, five more discs (2026-12-24, same rig and build, 5 reps each).** `bench` scenarios
in `tools/hil_discs/`; runs `tools/streams/fw_bench/base_<profile>`. ms from the key's JOY event
(mount: from the mount flush); a range spans a measure's repeated probes:

| disc (profile) | covers | measure | p50 | p95 | max |
|---|---|---|---|---|---|
| Castle in the Sky (`castle_in_the_sky`) | angle film | Menu → flush → `parse` / first picture | 0.0 → 185.6 / 199.8 | 1.4 → 190.4 / 204.4 | 1.4 → 190.9 / 205.2 |
| | | Menu again → `parse` / first picture | 5.5 / 93.3 | 6.9 / 107.6 | 7.1 / 109.5 |
| | | button → first picture | 8.9 | 19.6 | 21.7 |
| | | chapter skip / time seek → first picture | 652–689 / 572–666 | 660–712 / 577–688 | 661–715 / 578–691 |
| | | mount → `parse` / first picture | 58.7 / 251.0 | 59.5 / 254.7 | 59.7 / 255.3 |
| Thayer's Quest (`thayers_quest`) | interactive stills | button → first picture (4 jumps) | 9.6–95.3 | 22.3–139.6 | 22.4–147.2 |
| | | mount → `parse` / first picture | 208.4 / 251.0 | 212.6 / 323.3 | 213.3 / 340.3 |
| AVP SE disc 1 (`avp_branch`) | seamless branch, auto mode | chapter skip → first picture (4) | 617–698 | 629–731 | 632–738 |
| | | time seek → first picture (4) | 574–722 | 592–751 | 594–754 |
| | | mount → `parse` / first picture | 251.4 / 289.1 | 277.5 / 301.7 | 283.7 / 304.0 |
| DVD-VR D2 (`dvd_vr_d2`) | recorder disc, Main-parsed | recording skip → first picture (3) | 612–661 | 623–677 | 625–680 |
| | | time seek → first picture (3) | 493–496 | 500–505 | 500–505 |
| | | mount → first picture | 145.1 | 154.5 | 155.0 |
| SVCD `.cue` (`svcd_cue`) | raw-sector linear | time seek → first picture (3) | 541–548 | 552–572 | 554–577 |
| | | mount → first picture | 1,651.6 | 1,678.4 | 1,683.2 |

Every key → decision measure (sel, BTN_ACT, flush) on these discs is within ~2 ms, as on
I, Robot. The firmware-sensitive `parse` numbers worth watching are Castle's first Menu
(~186 ms of a ~200 ms response), Thayer's and AVP's mounts (~210 / ~250 ms) and I, Robot's
Menu (~86 ms): those are where a slow firmware parse would show first.

⚠ **One Castle rep (of 5) did not finish.** In `run_004`, Select reached the feature (VTS 2,
51.2 s, identical to the other reps), then nav events and `video_live` stopped 0.6 s later and
the 90 s wait timed out. No CIFS errors on the rig. Unexplained, on v0.12.0 behaviour (the
inert bench build). Six more reps the same day all finished (so 1 in 11), but recorded no
picture: `fw_bench --capture` did not override the scenario's `capture_s: 0` then (fixed:
`hil_play --capture-s`). ⏳ If it recurs: `fw_bench run --disc castle_in_the_sky --capture`
to tell a frozen picture from a stopped event drain. Since then `fw_bench` counts such runs (`incomplete`) and `compare` fails a candidate
that has more of them than the baseline, because a rep that stops early only lowered `n`.

**Also compared, strict:**
- **Throughput:** sustained sector rate, lates and drops, the arbitration-occupancy telemetry,
  AC-3 and DTS worst-frame engine load with nav misses on `ram2`.
- **Correctness:** `bench/dvd/run_reader_regress.sh` (where traces still apply),
  `tools/nav_diff.py`, `tools/nav_offline.py` over `$DVD_ISO_DIR`, `tools/hil_suite.py`, the
  save-state round trips (`sstate_stress.py`), `main/tests/run_tests.sh --red`, and every
  per-feature `--red` gate whose module is touched.
- **Resources:** ALMs and M10K by entity, and `clock_check.py` at all four corners.

## 7. Phases

Each phase can ship and can be reverted on its own. Each one goes through the §6 gate and records
its fit by entity here.

0. **Baseline and the reader split.** Record the §6 baseline and its noise floor. Then do
   `logic_reclaim.md` §10b's first step: classify every reader `S_*` state as pump (drives `sd_*`
   or the stream FIFO) or parse (only reads the sector buffer), and measure the two sides'
   ALUTs. ✅ **Measured 2026-12-24** (below): parse is half to three-fifths of the reader.

   **The reader split, measured** (`tools/reader_parse_measure.py`). Only two of the state
   case's 58 arms drive the pump: `S_SECREAD` and `S_STREAM` (524 of 2,922 arm lines). The
   tool synthesizes the reader alone (`quartus_map`, the reader as top) as it is, then with
   the parse arms replaced by one firmware-style write port: every register a parse arm
   wrote becomes writable from an input, and the next state comes from one. So the pump's
   logic stays alive, the port's own cost is paid, and registers only parse logic read
   drop out (they become firmware variables).

   | reader (standalone synthesis, Quartus 17.0.2) | ALUTs | regs | M10K bits |
   |---|---|---|---|
   | as is | 8,655 | 5,093 | 237,809 |
   | junction kept (46 arms → port): also keeps the cell junction, NAV probe, angle pick | 4,370 (**−4,285, −50 %**) | 2,931 | 208,528 |
   | pump only (56 arms → port) | 3,567 (**−5,088, −59 %**) | 2,586 | 208,528 |

   In the core the reader is 8,144 ALUTs ≈ 5,072 ALMs (some inputs are tied there), so the
   saving is about **−2,650 ALMs** with the junction kept in logic, as §3 plans, and about
   −3,150 if it moved too. That is the top of `logic_reclaim.md` §10b's −2,000…−3,000 guess,
   before the CPU's cost. ⚠ An estimate: a stub synthesis, not a fit, and the real firmware
   port will be narrower than 255 registers (fewer ALUTs) but needs handshakes the stub has
   not got (more).

   Why a stub and not the bit-identical module split this phase first planned: the two
   sides share one `always` block and ~250 registers, so a physical split would be a large
   refactor whose only product is this number, and phase 3 deletes the parse arms anyway.
   `run_reader_regress.sh` stays the gate for whatever phase 3 changes.
1. **Spike.** The CPU core in sim with ISS lockstep benches; the boot copy and checksum; the
   `ram2` arbiter; the C toolchain (a pinned riscv gcc, reproducible and runnable in Docker like
   Quartus; commit the built image so a Quartus build doesn't need gcc). Measure each handler's
   cycle budget at 27 MHz, which decides the clock. Fit a CPU-only build for its real ALM and
   M10K cost.
2. **Transport math into C** (low risk: no disc-library behaviour to preserve). Retire those
   modules.
3. **The reader's parse states into C.** Check equivalence against the split reader's traces at
   the firmware↔pump boundary, and with `nav_offline` over the library.
4. **The VM into C.** `tools/nav_isa.py` and `vm.uasm` are the executable reference. Check
   against the microcode emulator over the library, then against libdvdnav. Retire `nav_seq`.
   `nav_pci`'s decisions move here too.
5. **Telemetry, nav_trace and vm_snap** become firmware ring buffers and RAM dumps. Keep the UIO
   command numbers (0x7C, 0x7D) and their wire formats, so Main and the tools don't change.
6. **Main → firmware moves (§7a)**, in this refactor (maintainer, 2026-12-23). Builds on phase
   3's sector-read API and parsers. DVD-VR images on stock Main come first.

**Stop rule:** if phase 1's measured CPU cost, or phase 2's net saving, falls outside the
estimate band (net −4k to −6k ALMs overall), stop and report before phase 3.

### 7a. Main → firmware (phase 6, part of this refactor)

Once the firmware has a sector-read API and a parser framework, some of the custom Main's work
can move into it. **Rule:** move only what is in `main/support/dvd/` because the fabric was full,
never what needs Linux, the drive or HPS hardware. In order of how much each adds on stock Main:

1. **DVD-VR images:** `dvd_vr.cpp` + `dvd_udf.cpp` (~1,350 lines; `dvd_vr.md` says it's in the
   Main because the fabric is at 99 %). The firmware hands the pump extents, so images no longer
   need `dvd_flat`. This also closes the "UDF-only images" known gap. Physical recorder discs
   keep the drive path in Main, but the parse is shared.
2. **Track tables:** the `CDTC` v2 builder (`dvd_lin_toc.cpp`, the VCD tables in `dvd_vcd.cpp`,
   the exact flat `.mpg`/`.VOB` total from a PTS scan of the file's tail). That gives the VR
   timeline, VCD track stops and the exact clock on stock Main. `cdda_toc.sv`'s walk becomes
   data.
3. **The full `.BUP` fallback for images:** re-open from the `.BUP` when an IFO fails its checks,
   as libdvdnav does. It replaces the fabric header gate. Main keeps mirroring sectors for drive
   read errors. **Done with phase 3's job 8:** libdvdnav re-opens on a bad header only, and so does `rd_sel.h`.
4. **Image format detection:** `dvd_vcd_detect.cpp`, the CD-i label and sampled-MPEG probe. The
   drive side stays in Main. **Nothing to move (2026-12-27):** what `dvd_vcd_detect.cpp` probes is a drive. For an image
   the byte-0 probe (job 9), UDF and the flat probe already decide.
5. **Save-state contents:** `dvd_vmsnap.cpp`'s snapshot becomes a firmware RAM dump, and Main
   only does the file I/O. **Rejected (2026-12-27):** stock Main's own save states (`process_ss`, a DDR3 region
   it polls) are armed by a loaded ROM file, an arcade XML or an Apple II disk, never by an image
   mounted on a slot, so a disc would have no file. With our Main, the snapshot already streams from the VM's state.
6. **IR remap: rejected (2026-12-27).** Stock Main sends codes of 256 and up to its joystick handler and has no scancode for
   most media keys (`ir_remote.md` §1), so the core never sees them.
7. **Support-bundle navigation dumps:** the firmware dumps its own state, and Main writes the
   file.

7 is done as far as it goes: `vm_snap` and the telemetry reply already carry the state, and the bundle has them.

**Stays in Main (rejected moves):**
- drive access, SG_IO, tray and eject, drive busy, CD-DA from a drive (`dvd_phys`, `dvd_detect`);
- CSS: drive authentication, and title-key cracking, which is impractical at ~25 MIPS. Putting
  CSS in the bitstream would also change how it is distributed, which is the maintainer's call;
- the read-ahead ring (HPS RAM, riding out CIFS stalls);
- ADV7513 I2C and the EDID scan (`dvd_hdmi_audio`);
- MGL launch, the OSD mount name, and all file saving and loading;
- `.cue`: stock Main mounts one file per slot, so the HPS has to find the `.bin`.

**Gate for each move:** the feature A/B'd on custom Main against v0.12.0 (no regression), plus a
new stock-Main arm proving it now works there. Keep the `main/tests` arms until the Main code is
deleted. `tools/check_vr_oracles.py` and `tools/lin_toc_ref.py` become the firmware's oracles.

### 7b. The merge gate: what must be true before this branch is merged

| Check | State |
|---|---|
| A timing-clean fit of the final tree, headroom floor met (≤ 90 % ALMs, ≥ 20 M10K free) | ✅ (§7d: 82 %, 25 free) |
| Every bench gate and its `--red` arm on the final tree, the four that timed out under load included | ✅ 2026-12-27: 139 gates in the sweep, plus `run_field_order --red` and `run_field_parity` (its `--red` only replays a historical build), and every `tools/check_*.py`. Nine gates had a stale arm and were fixed (tests, not the core), one of them blind: `vm_ab --mutate` set a global that Python 3.14's forkserver workers never see |
| `hil_suite` quick and full tiers against v0.12.0 | ✅ 2026-12-27, on the final tree: 17 checks, build FAIL 0. Mad Dog's two capture checks read NODATA in one run of each build and PASS in the others: the aligner swaps cells 1 and 22, whose pictures match, so a "REGRESSION" there needed a rerun until 2026-12-30, when the check learned about such twins (`docs/hil_play_harness.md`) |
| `fw_bench` latency, interleaved with v0.12.0: mount | ✅ (§4e) |
| `fw_bench` latency, interleaved: chapter skip, time seek | ✅ (§4e) |
| `fw_bench` latency, interleaved: menu entry, button jump | ✅ (§4e) |
| Save states: `sstate_stress.py`, and a state saved by v0.12.0 loaded here | ✅ 2026-12-27: Toy Story 2 (40 ops, 9 loads) and Scooby-Doo 2 (30 ops, 12 loads), 0 fails; states cross both ways, every register equal |
| `nav_offline --library` against libdvdnav | ✅ 2026-12-27: 1,597 images, **0 differences**: 1,535 agree (541 of them only boot, their script finds nothing to press), 31 use random numbers, 22 libdvdnav cannot navigate, 3 stop at the search cap or without a landing. The other 6 have no table the tool can read: 4 without ISO9660, one bad test image, and Vantage Point (an incomplete rip whose menu table points past the image; it plays the same on both builds, `ifo_nogood` set on both) |
| `nav_offline --library --ab`, the C against the microcode | ✅ 1,597 images, 0 differences (2026-12-28; 1,591 compared, 6 the tool cannot read: a truncated rip, a bad test image, four without ISO 9660) |
| `nav_diff` on the rig | ✅ 2026-12-27: 30 button landings on 13 discs, all libdvdnav's. Not compared: Toy Story 2 (a button there plays trailers, no menu to land on; the path is v0.12.0's) and Simpsons Christmas 2 (no confirmed menu in 300 s) |
| Stock Main: recorder disc, UDF-only disc | ✅ (§4q) |
| A stopped CPU recovers by itself: playing, in a menu, while a disc loads (§4r) | ✅ 2026-12-30, 13 stops, from the drive and from an image; 8 more on the final build |
| Physical discs in the drive against v0.12.0 (`tools/hil_drive.py`) | ✅ an encrypted DVD, a VCD and an audio CD (2026-12-30, below) |
| Hours of unattended play, menus and seeking, both builds (`tools/hil_soak.py`) | ✅ 2026-12-30, 6.7 h (below) |
| Everyday use by the maintainer | ✅ 2026-12-31: the maintainer tried the combined build (this plus PR #223 to #225) and accepted it |
| Stock Main: a flat file's total | ✅ two SVCD `.mpg` files: 3:32 and 4:07 from the first frame, as on the custom Main; v0.12.0 there starts at 3:41 and 4:16 and drifts down |
| Release smoke's format matrix (`.claude/skills/release-smoke`) | ✅ 2026-12-27: `tools/smoke_matrix.py`, 20 entries against v0.12.0, all pass. One Progressive film run had 2 lates and 1 drop; v0.12.0 does the same (see "Lates at the midpoint" below) |

The overlays and slow timers (§7d) came after these rows. The rig checks they touch were repeated on the 2026-12-28 build, all
passing (§7d); `nav_offline`, `nav_diff` and the stock-Main rows were not, because no navigation decision changed
(the reader's walk only gained two stores, the palette and the seek bar's cell starts).

`nav_trace` stays in logic (§7d).

**An encrypted DVD in the drive (2026-12-30).** The Force Awakens, three interleaved rounds a build (the 2026-12-28
build and v0.12.0): the seven jumps of each round took 0.57 to 0.90 s on the firmware build and 0.56 to 0.81 s on v0.12.0, medians
0.68 on both; 45 s of plain play after them had 0 lates, 0 drops, 48,000 Hz and no drive errors in every round. The menu
came up on both. The final build's round is the same (0.55 to 0.72 s against 0.60 to 0.85 s, 0 lates, 0 drops).

**Hours of play (2026-12-30).** `tools/hil_soak.py` on `DVD_fwspike_20261230_0437`, the build before the narrower stack guard:
10 images, 16 blocks of 12 minutes a build, the same seeded walk on each. Firmware: 1,001 steps, 0 findings, 0 drops, no CPU restart;
v0.12.0: 1,000 steps, 0 findings, 0 drops. Lates were 1,536 and 1,553, all but one a build in The Weakest Link's single 45 s
watch, which counts the same on both; probably the held-still count of `decode_pacing.md` §2c, not confirmed.

**A VCD in the drive (2026-12-30).** A one-track film VCD, two alternating rounds a build and one of time seeks: 0 lates, 0 drops, 44,100 Hz,
no drive errors on either; pause holds; four time seeks took 0.47 to 0.59 s on the firmware build and 0.46 to 0.58 s on v0.12.0. Next and Previous
do nothing on either, since the disc has one track, so track jumps from the drive are untested. The first picture comes about 18 s after the
load on both: the Main spends about 15 s re-reading blank sectors 0 to 15 of the track (`DVD_VCD: sector N still blank`), in v0.12.0's logic too.

**An audio CD in the drive (2026-12-30).** 18 tracks, one round of track jumps and one of time seeks a build. After Next, Next, Previous, pause and
resume both show track 3 at 0:26; after five time seeks both show track 1 at 1:02. 44,100 Hz, sound on both at the same level, and sound 5.38 s
after the load against 5.39 s (the very first run after the disc went in took 16.4 s, with the drive still spinning up).

**First picture from the drive: 2.36 s against 2.63 s** (medians of 8 alternating starts, final build and v0.12.0). Now and then a start
takes 2.4 s longer (5.33 s on the 2026-12-28 build, 4.99 s on v0.12.0, 4.88 and 4.94 s on this branch's last two): the Main's first word
to the core comes at 3.5 s instead of 1.6 s, before the core has a disc. It is not the core's; what delays the Main is not known.

**The rig resets by itself now and then, on v0.12.0's logic too.** 2026-12-30 04:32 UTC, during a drive run on the firmware
build, and earlier on 2026-12-27 12:22 UTC in the middle of a `DVD_fwbaseline` run, which has no CPU in it (telemetry
normal until about 2 s before the new boot, so not a hang: the armed watchdog takes over 10 s). The likely cause is the USB supply it
shares: on 2026-12-30 plugging another device into that supply restarted the rig, though nobody did so during those two runs. `tools/hil_soak.py` and `dvd_explore.py` now report a reboot, a restart and a fault flag as findings.

**Lates at the midpoint (2026-12-27): v0.12.0 has them too.** THE_OFFICE on Progressive showed
2 lates and 1 drop on a start whose pictures fell due exactly halfway between two refreshes
(`disp_lag_ms` alternating −8.36/+8.18). There a one-tick wobble moves a pickup by a whole
refresh, so some pictures get one refresh less to decode, and a slow one is late. The phase is set
at the start of play, about 1 start in 400 lands there, and seeking does not change it (1,350
seeks, no hit). Pause does: it freezes the STC and not the raster, so each pause/resume gives a
new phase in about 2 s. Windows of ~6,550 refreshes at the midpoint:

| Build | Sign flips between samples | Lates | Drops |
|---|---|---|---|
| firmware (a3fc52c9) | 260 | 3 | 1 |
| v0.12.0 | 241 | 3 | 1 |
| v0.12.0 | 305 | 2 | 1 |
| v0.12.0 | 36 (barely touching it) | 0 | 0 |

An earlier firmware window, reached by relaunching, had 5 lates and 2 drops in 7,868 refreshes.
With one to three windows a side this shows the same behaviour, not an exact rate.
`disp_sched.sv` and `resample_addrgen.v` are unchanged since v0.12.0. A hysteresis on the due
compare would remove it in both; that is a separate change.

### 7c. What else can shrink (survey 2026-12-27; built or decided, §7d)

Where the final build's 36,528 ALMs are: `mpeg2video` 10,480, the MiSTer framework 6,496 (`sys_top` less `emu`), audio decode
4,235, the reader 2,932, the CPU with its registers and DDR3 port 1,712, `mem_shim_burst` 1,462, `emu.sv`'s own glue 1,234,
`seek_bar` 1,160. The decoder, framework, audio, cache and `hps_io` are about 23,500 (56 %) of real-time or stock logic.

**The overlays are the find.** They stayed in logic as "renderers", but most of each one is event-rate work. `seek_bar`
holds a 512-bit notch register with its read and write muxes and a serial divider; `transport_hud` a string formatter and
the popup arbiter. Prototypes with firmware-written registers, fitted alone (virtual pins, which inflate a standalone fit:
`seek_bar` is 1,317 alone against 1,160 in the core). "Saving" is the in-core size less the inflated prototype:

| Block | In the core | Prototype, alone | Saving |
|---|---|---|---|
| `seek_bar` + `transport_hud` as one renderer | 1,628 | 220 | ~1,400 ALMs, 3 M10K |
| `idle_logo` | 339 | 114 | ~225 |
| `pgc_palette` (firmware converts; one MLAB table) | 178 | 50 | ~125 |
| `ovs_geom` (firmware computes the table) | 141 | 114 | ~30 ALMs, 3 M10K |

The prototypes are area sketches: not simulated, and the CPU-side write port is not in them.

**Estimates, not measured:** `nav_trace` + `vm_snap` + `dvd_telem` (750) behind one RAM mailbox, 350 to 500 ALMs and 2 M10K;
`emu.sv`'s event-rate timers (chapter debounce, popup and watchdog timers), 200 to 300; `toc_store`'s table in XDATA, ~100
ALMs and 5 M10K. Riskier: LPCM as a fourth audio-engine program, 250 to 300 ALMs and up to 16 M10K; `fw_xmem`'s line
buffer and the 188-bit `mvec` skid buffer in MLABs, 150 to 250 (the second is on `clk_dec`); the reader's remaining
event-rate states (cell load, angle pick, seek scan, stills), 400 to 900, where the decision-against-real-time races are.

**Limits:** 22 M10K are free against a floor of 20, so nothing here may cost block RAM. TCM is nearly full, so the new code goes to XMEM.

### 7d. The overlays: decisions in firmware, drawing in logic (2026-12-28)

**The split.** `dvd/ov_draw.sv` holds what a pixel needs: box compares, a 32 × 16 notch memory, the text plane, the font ROM
and the two pipelines at their old depths. `dvd/fw/ov.h` decides everything else and writes it through a write-only window,
`0x2000_C000 + 4k` (k < 128; the map is in `ov_draw.sv`'s header). A write takes one cycle and never waits; a read, or a
partial write, is an `IO_ERR`. The old modules stay in the tree as bench oracles. The status line
and popups use the same block, their decisions in `dvd/fw/hud.h`.

**The seek bar** (`dvd/seek_bar.sv` retired from the core). Inputs: `IN_OV_GEO` (the box, and the menu / pause / force / no-notch
levels that were its ports), `IN_OV` (the chapter count), `EV_SHOW` (`hud_user_evt`), `EV_PGC` (`pgc_loaded`). The rest the
firmware already had: the scrub's base and target, the playhead, the track's bounds, the program map in `seek_map`. The cells'
first sectors were write-only to it, so `rd_walk.h` now also stores each one in XDATA (`xd_cfirst`, fixed at XDATA's start).

What differs from `seek_bar`, deliberately:
- **a cell past 128 is marked at its own start.** `seek_bar` read its cell table with a 7-bit index, so a program in cell 130
  got cell 2's notch. The spec's maximum is 255 cells;
- a new PGC's notches replace the old ones when all are ready (~30 ms for 100); `seek_bar` blanked them first;
- updates are up to ~1.5 ms late, under a tenth of a video frame.

**★ The pass budget shaped it.** Done in one go, a notch set made a 10,013-cycle pass against the 5,400 budget. So:
- one small piece of work a turn (control, fill, cursor, or one notch step), and only in a pass still under `OV_BUSY`
  (3,950 cycles; 3,700 since the text rows, 3,500 since 2026-12-29: the longest turn had grown to 1,850); after 8 refusals it goes anyway. Its events are sticky, so waiting loses nothing;
- **no turn at all while hidden and unchanged** (`ov_wanted`). A turn's DDR3 code pushes the main loop's lines out of the
  4 KiB I-cache, so an idle overlay still lengthened every pass;
- the call from `main` passes nothing: `ov_run` re-reads its inputs. Values `main` keeps alive for a call cost `main` lines;
- `rd_pass`'s open-job half moved out of line (`rd_job`, `FW_COLD`). It was ~90 instructions inlined among the ones every idle
  pass runs. `fw_linrate`'s worst pass went 5,343 → 5,156 with the bar in, and its median 2,156 → 2,088.

⚠ **For the next port:** `main` and its helpers span more than the cache, so growth in `main` moves the worst pass by hundreds
of cycles. Before adding to it, look for event-only code still inlined there.

**Bench image.** `player_ov.hex` scales the popup by 1,000 and the scrub by only 100. In `player_b1000` a scrub tick lands in
every pass, which no real pass sees, and the overlays starve.

**Gates.** `bench/dvd/run_fw_ov.sh --red` (six seeds beside `seek_bar`, every pixel compared, 12 mutants);
`bench/dvd/reader_fwbox.sv` checks `xd_cfirst` against the reader's own cell strobe in every reader bench;
`tools/check_fw_io_wiring.py` `[ov]` and `ov_geo()`, which the checkers that used to read `seek_bar`'s ports now share.

**The status line and popups** (`dvd/transport_hud.sv` retired from the core). `hud.h` owns the visibility rules, the popup
slot with its 2.5 s and its ranking, the text, and the show-first rule: `PULSE_AUD_STEP` / `PULSE_SUB_STEP` leave only when a
press finds its own popup up. Eleven new events (`EV_LINK` .. `EV_AB`, plus Display and persist) and five input words
(`IN_HUD_LV`, `_NUM`, `_TOT`, `_AUD`, `_SUB`) replace its 40 ports. The playhead's clock mux (`IN_LIVE_BCD` against the
firmware's own seconds) and the scrub and trick-play arrows moved into C with it.

- **`OUT_SEC0..3` are plain seconds.** They were BCD for the logic's formatter, and `main` converted four times a second or per
  scrub tick. Now `secs_bcd` runs in the turn that prints. Nothing in the core reads those words; the benches do.
- **A round of turns, by table.** Control, geometry, slot, hide, popup (label, values, emit), bar fill, cursor, status line
  (icon, clock, chapter, length, emit), flags. A turn with nothing to do is left out, a notch step goes between any two, and an
  event restarts the round. A chain of tests as the dispatcher cost ~500 cycles a turn; the `ov_turn` table does not.
- **A row is formatted in RAM and written in one turn,** so a string is never seen half changed.
- **Warnings are levels, popups are events.** Of two popup events in one turn the higher-ranked wins, whatever their order;
  `transport_hud` compared only events of the same cycle. The window is under 3 ms.
- Updates reach the screen in under 2.8 ms (worst of eight seeds), a sixth of a frame. `transport_hud` refreshed every 1.2 ms.

⚠ **A bench's time scale can hide a whole arm.** `player_ov` first ran the popup at 67,500 cycles, shorter than the bench's own
settling bound, so no popup's text was ever compared, and every arm was green. Only the mutants for it (a language code outside
A–Z, a warning that ignores its order) showed that. The popup is 350,000 cycles there now: an interval under test must
outlast the lag allowed before the comparison.

**Gate:** `bench/dvd/run_fw_hud.sh --red` (eight seeds beside `transport_hud`: visibility, every text cell, the step pulses, every
pixel of both rows; 12 mutants; floors on every popup type). The checkers that read `transport_hud`'s ports now read the same
facts out of `IN_HUD_*` through `check_fw_io_wiring.with_hud()`.

**The idle logo and the palette** (`dvd/idle_logo.sv`, `dvd/pgc_palette.sv` retired from the core).

- `dvd/logo_draw.sv` keeps the bitmap, the `boot.rom` receiver and the three pixel stages. It hands the header over as it came
  (`IN_LOGO`, `IN_LOGO_COL`); `dvd/fw/logo.h` judges it, moves the logo, bounces it and picks its colours, once a refresh.
- The refresh reaches the firmware as a level, `OVG_TICK`, that flips while the logo may show. A hidden logo costs the CPU nothing.
  `logo_base` also blanks the pixels directly, so a mount hides the logo in the same cycle.
- It is **two turns** (where it goes, then colours and registers). As one it made a 5,458-cycle pass; worst is now ~4,900.
- `dvd/fw/pal.h` converts each palette entry once, as the PGC walk loads it, and `ov_draw` holds the 16 results in one MLAB.
  A mount writes the grey ramp. Nothing else clears it: subtitles after a seek went white once, when a flush did.

What differs from `idle_logo`, deliberately:
- **★ a file's speeds are used.** `idle_logo` decoded `tools/idle_logo.py --speed`'s byte and never read it, so the option only
  stopped the re-roll at the walls. The manual always described what happens now;
- the logo stands still while hidden, instead of moving unseen;
- a second download with a bad header gives the default logo; `idle_logo` kept the previous one. Main sends one file, at core load;
- the 1.2 s before the first show counts from the reset alone, not again from a download.

**Gate:** `bench/dvd/run_fw_logo.sh --red` (four seeds beside `idle_logo`, every pixel; `pal_rgb` compiled for the host against
`pgc_palette` on 57,600 entries; 13 mutants; floors on walls, corners, presses, files). `reader_fwbox.sv` checks each palette entry
the firmware writes in every reader bench. `check_fw_io_wiring.py` `[logo]` has the emu.sv side.

**Left in logic: the overscan table** (`dvd/ovs_geom.sv`). It would save ~30 ALMs. Every video-mode change would then show at least
one frame drawn with the old geometry until the firmware caught up, and the table is combinational today.

**The slow timers** (2026-12-28, logic, no firmware). §7c counted `emu.sv`'s event-rate timers as firmware work. Read closely, their
area was width: a dozen counters of 24 to 30 bits stepping at 27 MHz to time tenths of a second. They count one shared 10 ms
tick now (`tick10`), 5 to 13 bits each, and cost the CPU nothing: the start-up OSD pulse, the chapter debounce and its display
hold, the one-second tick, the track-switch window, the menu audio and ring watchdogs, the image watchdog, the start-up video
hold, the re-phase cooldown; and inside `kbd_hold` (two), `host_flags`, `aspect_ctl`, `mode_realign` and `vm_snap`.
- A wait of N ticks lasts N-1 to N of them. The old values were round figures, so no wait changed by more than 10 ms, except the
  start-up video hold's ceiling (1.24 → 1.27 s).
- Left alone: timers in the decoder's clock (`pal_detect`), and those in `dvd_iso_reader`, `dvd_vm`, `spu_decode` and `cc_line21`,
  where a new port would touch many benches for ~10 ALMs each.
- **Gate:** `tools/check_tick10_wiring.py --red` (every user is on the tick; `emu.sv` has no bench) and the modules' own benches,
  which run several clocks per tick, so a counter that ignored the tick fails.

**Trace, save state, telemetry behind one memory: not built.** §7c's 350 to 500 ALMs assumed their area was three copies of one
mailbox. It is not:
- `nav_trace` (319) is event detectors, payload latches and an 80-bit timestamped entry. As firmware it would log the time the CPU
  got to an event, and it is the instrument the firmware's latency is measured with (§4o). It stays;
- `dvd_telem` (179) is a 32-way input selector for signals that exist only as wires; its reply is in a RAM already. Moving it
  would build the same selector in front of the CPU;
- `vm_snap` (253) did hold copies. A load's format, length, sum and target were staged in 96 flops and the target copied again.
  They are judged as the words arrive. One rule changed: **another load, even one that is refused, abandons the previous
  load's pending exact landing** (up to ~3 s after it). Wire format unchanged. Gate: `run_vm_snap.sh --red`, S40 to S42 new.

**The track table in DDR3: not built.** After the fit below it would buy 5 M10K (25 free, floor 20) and ~100 ALMs (0.2 %).
`toc_store`'s RAM exists because Main sends a table faster than a firmware pass can take it, up to 8 KB in one download. Moving
it means a byte FIFO that holds `ioctl_wait` when full. That line stalls Main itself, so a CPU held in reset or stuck would
hang the whole machine, not just the core. A safe version needs a timeout and a refused-table path, which spends part of
the saving. If M10K ever runs short, this is a known 5.

**The fit (2026-12-28, `DVD_fwspike_20261228_0909`, SEED 7, `clock_check` PASS):**

| | v0.12.0 | Before §7d (build 2137) | After |
|---|---|---|---|
| ALMs needed (of 41,910) | 41,337 (99 %) | 36,528 (87 %) | **34,257 (82 %)** |
| M10K (of 553) | 528 | 531 | 528 |
| DSP (of 112) | 86 | 84 | 80 |
| `clk_mem` worst corner | | | 103.4 MHz (needs 90) |

By entity, in ALMs:

| Change | Before | After |
|---|---|---|
| seek bar, status line, logo, palette | 2,145 | `ov_draw` 165 + `logo_draw` 89 |
| `fw_io` (the new inputs and events) | 587 | 725 |
| `emu.sv`'s own glue (timers, retired wiring) | 1,234 | 903 |
| `kbd_hold` ×2, `mode_realign`, `aspect_ctl`, `host_flags` | 277 | 127 |
| `vm_snap` | 253 | 240 |

**On the rig, against v0.12.0 (2026-12-28):** the same key walk on both builds, a shot per state (Progressive, Interlaced with 8 %
overscan, PAL, a menu, subtitles on, Stop): bar, notches, clock, every popup, subtitle and highlight colours, and the logo
match. ⚠ A 480i screenshot can pair two fields from different frames: the moving logo then combs by ~5 px. Both builds do it
(1 shot in 10, 2 in 10), so judge a moving overlay on several shots.

The merge checks these changes touch, repeated on that build (2026-12-28): `hil_suite` quick tier 14 of 14, no regression; firmware
fault 0; `sstate_stress.py` 21 loads on two discs, 0 fails; trick play held and tapped lands within 3 s of v0.12.0 at every step,
the disc's start included; the smoke matrix as before (`test_pal.vob` and `test_mpeg1.vob` last 60 s and need `--seconds 20`:
at the default they have ended before the second shot, on either build); the two recorder images, the UDF-only image and the
SVCD `.cue`, 0 lates and 0 drops each.

**Menu latency on that build** (12 reps a side, interleaved with v0.12.0 plus the bench events; median / max, ms, base then build):

| first picture after | Castle in the Sky | I, Robot | Thayer's Quest |
|---|---|---|---|
| mount | 220 / 244, 221 / 255 | 443 / 600, 449 / 553 | 252 / 521, 262 / 481 |
| the first Menu | 200 / 207, 186 / 218 | 218 / 247, 211 / 261 | |
| Menu again | 97 / 134, 96 / 142 | 98 / 164, 100 / 155 | |
| a button jump | 17 / 112, 23 / 76 | 23 / 40, 16 / 27 | 4 jumps, 18-131 / 145, 9-105 / 125 |

A highlight move and a button's action stay inside the 1 ms resolution. Inside the gate everywhere. The one row that looked
worse, Thayer's mount `parse` (max 248 against 306), is the disc's own spread: over all 48 mounts a side in the three
interleaved sets the median is 211 against 216 and the max 354 against 367, and a permutation test finds no shift (p ≥ 0.13).

## 8. Verification method

The bench rules in `hw_budget_and_lessons.md` §4 and CLAUDE.md's cross-cutting lessons apply:
score with `!==`, `$fatal`, a mutation arm for every claim, and a `check_*_wiring.py` gate for
every new `emu.sv` seam. Added for firmware:
- an ISS-vs-RTL lockstep bench for the CPU;
- host unit tests: the same C compiled natively and diffed against `tools/nav_isa.py` and the
  reader oracles;
- a boot-path bench: the image copy, the checksum, a failure arm that must raise the flag.

**Simulators (2026-12-24).** The CPU-in-the-loop benches (`fw_scrub_tb`, `fw_dpad_tb`,
`fw_linrate_tb`) simulate VexRiscv running the real image for millions of cycles. Under
Icarus a run took 5–10 minutes and a module's `--red` suite 15–25, which made the bench the
slowest step of each port. `bench/dvd/fw_sim.sh` (sourced by the runners) now builds them under
**Verilator** by default: `fw_scrub_tb`'s 40 gestures run in 3.7 s, and each `--red` suite runs
its mutants at full size, `FW_JOBS` (default 4) at once, in about a minute.
- **What Verilator cannot see:** it is two-state, so a bench's `!==` against X is vacuous
  under it. The green run therefore also builds the bench under Icarus at a small size
  (`NGEST_X`/`NSEG_X`) with `+xrun`, which skips the coverage floors (the main run owns them)
  and keeps the X checks. `FW_SIM=iverilog` runs everything under Icarus.
- **Directed, not random, coverage.** Verilator's random stream differs from Icarus's. Two
  coverage floors had silently depended on Icarus's (linrate's out-of-range rates; scrub's
  taken jump at the red size), and they are directed cases now. Rule: a claim's coverage must
  not depend on the seed or the simulator.
- `FW_JOBS` is capped for memory, not cores: a Quartus fit takes 6–8 GB, so a fit and a
  parallel `--red` should not share a workstation that is already busy.
- `fw_xform_tb` is short under Icarus (6 s) and stays there; only its mutants run in parallel.

**The pass budget is a gate (`[pass]`, `bench/dvd/fw_pass.svh`).** No main-loop pass may
exceed 5,400 cycles (200 µs), measured between the loop's reads of `CAP_STAT`. The ring
benches' `LAG` is derived from it: 2 × 5,400, because a value the firmware times itself trails
by the pass that saw its cause plus the pass that posts it. A fixed `LAG = 8000`, picked when
passes were 2–3k, failed spuriously at 8,013 once the D-pad port lengthened them. Once the
budget was measured instead of assumed, it showed the firmware over it in two places, both
fixed without changing results:
- `dp_ladder` walked a MAXTERMS gesture's 64 terms one per loop trip (7,151 cycles). It now
  takes k terms of one rung at once (one multiply, one saturating add; exact, because a rung
  above the current one is either too big or known unusable). Worst D-pad pass: 3,155.
- linrate passes ran ~1,100 instructions in ~5,800 cycles: stalls in `secs_bcd`'s four
  divides and four multiplies (the core's MUL/DIV are iterative, ~34 cycles each), up to four
  conversions a pass, and libgcc's 64-bit divide in `lin_rate_q` (~600 cycles). `secs_bcd`
  now uses subtraction loops (the RTL's own method; host test exhaustive), and `lin_rate_q`
  uses two 32-bit divides (`x*100/d = (x/d)*100 + (x%d)*100/d`, exact; 10.5 M host checks).
  Worst linrate pass: 5,181, **96 % of the budget** and the closest of the four. The seek_time
  port then took it to 5,418 through layout alone, and the profile showed the I-cache, not
  compute, sets the worst pass (§4b "The I-cache": the measurement and the open decision).
- A PC profile is how both were found: sample `cpu.cpu.lastStagePc` per cycle in a long pass
  and attribute it through `player.map`. Do that before guessing.

## 9. Risks

- **The M10K ledger** (§4): 25 free against 16–24 for the CPU before anything is retired.
- **Timing on a 99 % device during the transition:** phase 1 adds before it removes.
- **Losing recorded fixes in the rewrite:** the reader, VM and `nav_pci` carry fixes from
  `status_log.md`. The per-feature `--red` gates and `hil_suite.py` stay the acceptance suite,
  and `nav_offline` over the library is the wide net.
- **Serialising three blocks that run in parallel today** (reader, VM, `nav_pci`): §5's rules,
  and the event-rate argument (about two events a second, `logic_reclaim.md` §10b).
- **A firmware toolchain as a contributor dependency:** commit the built image; Docker for the
  compiler.

## 10. Decisions (maintainer, 2026-12-23)

1. **Headroom floor: accepted.** ≤ 90 % ALMs needed and ≥ 20 M10K free, written into CLAUDE.md
   ("Before adding a feature"). The device is above it today, so it binds once this refactor
   brings the fit under it: from then on, a feature that would cross it needs a reclaim first.
2. **Phase 1 may use a reduced build**, or drop a feature temporarily, so the CPU fits before
   anything is retired. The reduced build is for measuring only; nothing ships from it, and the
   §6 gate runs on full builds.
3. **The firmware toolchain is accepted as a dependency**, with the built image committed so a
   Quartus build does not need gcc.
4. **Firmware updates without a refit** (update-MIF, §4). Phase 1 verifies it on 17.0.2.
5. **CPU core: VexRiscv proposed** (the maintainer had no preference; confirm in the spike).
   - VexRiscv (SpinalHDL; MIT, compatible with GPLv3). Configurable RV32IM with I/D caches; the
     "small + cache" configs are about 1–1.5k LUTs and close well above 27 MHz on Cyclone V.
     CPI is near 1, so ~20–25 MIPS on `clk_sys`. The generator needs Scala/SBT once; the
     generated Verilog is committed, so builds need nothing new. It is widely used on Cyclone V
     (LiteX), and a MiSTer core already ships its successor (CD-i's VexiiRiscv).
   - Rejected: PicoRV32 (ISC, small, but CPI ~4, so ~7 MIPS at 27 MHz, too slow for the §5
     budgets); SERV (bit-serial, far too slow); NEORV32 (BSD, VHDL, well documented, but larger
     for the same performance). VexiiRiscv is newer and larger than this job needs.
   - The spike fits VexRiscv alone and reports its real ALMs, M10K and fmax before phase 2.
6. **DVD-VR is part of v0.12.0** (PR #213 and #215), so it is in the §6 baseline and its gates
   are in the acceptance suite. **The §7a Main → firmware moves are part of this refactor**, as
   phase 6, with DVD-VR images on stock Main first.
