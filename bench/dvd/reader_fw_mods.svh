// reader_fw_mods.svh -- the module definitions behind reader_fw.svh's CPU box (phase 3 of
// the firmware model, docs/firmware_model.md 4d). Every reader bench includes this on its
// FIRST line, before its own `timescale, so a runner that lists a reader bench's
// sources explicitly needs no change to run the player CPU beside the reader. Paths are
// from the repo root, which is where every runner compiles from.
//
// First, and ending in `resetall, on purpose: VexRiscv_Lite.v carries a `timescale. After
// `resetall the bench's own `timescale (or none) is again the last directive, so the bench,
// reader_trace.sv and the library modules (-y dvd) see what they saw before the CPU came.
// At the END of the file it broke reader_trace.sv, which inherits the bench's timescale.
`ifndef READER_FW_MODS
`define READER_FW_MODS
`include "dvd/fw_io.sv"
`include "dvd/fw_cpu_sys.sv"
`include "bench/dvd/reader_fwbox.sv"
`include "dvd/cpu/VexRiscv_Lite.v"
`resetall
`endif
