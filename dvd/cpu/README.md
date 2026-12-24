# dvd/cpu: the player CPU (firmware model, phase 1 spike)

`VexRiscv_Lite.v` is **VexRiscv** (SpinalHDL contributors, MIT licence, `LICENSE.VexRiscv`),
as generated Verilog. It is committed so a Quartus build needs neither SpinalHDL nor sbt.
Do not edit it by hand: regenerate it and record the new provenance here.

| | |
|---|---|
| Taken from | `litex-hub/pythondata-cpu-vexriscv`, commit `642ecfed1c84460555d6d803d660cc60cfc1ecb6` (2026-06-02), `pythondata_cpu_vexriscv/verilog/VexRiscv_Lite.v` |
| VexRiscv source | submodule `ext/VexRiscv` at `b6118e5cc2a33323425df6455697139021d50c72`; the file header says SpinalHDL v1.9.4, VexRiscv git `8542a578` |
| Generator | `sbt "runMain vexriscv.GenCoreDefault --iCacheSize 2048 --dCacheSize 0 --mulDiv true --singleCycleShift false --singleCycleMulDiv false --outputFile VexRiscv_Lite"` |
| Configuration | RV32IM, 5-stage, 2 KiB instruction cache (32-byte lines), no data cache, iterative multiply/divide and shifts, machine-mode CSRs and interrupts, Wishbone instruction and data buses |
| Licence | MIT, compatible with this core's GPL-3.0 |

Standalone synthesis (Quartus 17.0.2, `quartus_map`, 2026-12-24): **1,435 ALUTs, 1,084
registers, 19,904 block-memory bits** (register file ×2, cache data and tags: about 5 M10K),
0 DSP. The `Min` variant (RV32I, no cache) is 875 ALUTs; `docs/firmware_model.md` §4 has the
comparison and why Lite was chosen.

The spike's memory map and firmware are in `dvd/fw/`; the bench is `bench/dvd/run_fw_cpu.sh`.
