# dvd/cpu: the player CPU (firmware model, phase 1 spike)

`VexRiscv_Lite.v` is **VexRiscv** (SpinalHDL contributors, MIT licence, `LICENSE.VexRiscv`),
as generated Verilog. It is committed so a Quartus build needs neither SpinalHDL nor sbt.
Do not edit it by hand: regenerate it and record the new provenance here.

| | |
|---|---|
| Taken from | generated locally (2026-12-25) from `litex-hub/pythondata-cpu-vexriscv` commit `642ecfed1c84460555d6d803d660cc60cfc1ecb6` (2026-06-02), directory `pythondata_cpu_vexriscv/verilog`, which holds LiteX's `GenCoreDefault` |
| VexRiscv source | that repository's submodule `ext/VexRiscv` at `b6118e5cc2a33323425df6455697139021d50c72`, SpinalHDL v1.9.4 |
| Generator | `sbt "runMain vexriscv.GenCoreDefault --iCacheSize 4096 --dCacheSize 0 --mulDiv true --singleCycleShift false --singleCycleMulDiv false --outputFile VexRiscv_Lite"`, run in the Docker image `sbtscala/scala-sbt:eclipse-temurin-jammy-8u352-b08_1.8.2_2.12.17` (JDK 8, which Scala 2.11 supports; the host had only JDK 27) |
| Reproduction check | the same command with `--iCacheSize 2048` rebuilds the previous committed file (LiteX's own `VexRiscv_Lite.v`) byte for byte, bar the header's `Git hash` line |
| Configuration | RV32IM, 5-stage, **4 KiB instruction cache** (32-byte lines; was LiteX's stock 2 KiB until 2026-12-25), no data cache, iterative multiply/divide and shifts, machine-mode CSRs and interrupts, Wishbone instruction and data buses |
| Licence | MIT, compatible with this core's GPL-3.0 |

Standalone synthesis of the 2 KiB core (Quartus 17.0.2, `quartus_map`, 2026-12-24): **1,435 ALUTs, 1,084
registers, 19,904 block-memory bits** (register file ×2, cache data and tags: about 5 M10K),
0 DSP. The `Min` variant (RV32I, no cache) is 875 ALUTs; `docs/firmware_model.md` §4 has the
comparison and why Lite was chosen. The 4 KiB cache costs about 2 M10K more (data bank
512 → 1,024 words); why it was taken is `docs/firmware_model.md` §4b "The I-cache".

The spike's memory map and firmware are in `dvd/fw/`; the bench is `bench/dvd/run_fw_cpu.sh`.
