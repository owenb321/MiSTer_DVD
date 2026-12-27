// reader_fw.svh -- the player CPU beside a reader bench's dvd_iso_reader (phase 3,
// docs/firmware_model.md 4d). Include it just before the reader's instantiation, and put
// `READER_FW_PORTS in the reader's port list; the bench must have `clk` and `rst_n`.
// Include it as "bench/dvd/reader_fw.svh", and bench/dvd/reader_fw_mods.svh (the module
// definitions) on the bench file's first line: no runner then lists any extra source.
//
// `VM_FW_PORTS is the same for a dvd_vm (4m): one CPU serves both, as in emu.sv. A bench
// with only one of them leaves the other's nets to the pulls below, which read as "no job
// open" from the reader's window and "claimed, no event" from the VM's.
    wire        rfw_stb, rfw_we, rfw_vstb;
    tri1        rfw_ack, rfw_vack, rfw_v31;
    tri0        rfw_open, rfw_bad, rfw_vwant;
    wire [13:2] rfw_addr;
    wire [31:0] rfw_wdata;
    tri0 [31:0] rfw_rdata;
    tri0 [30:0] rfw_vlo;
    tri0 [31:0] rfw_toc_hdr;
`ifndef RFW_HEX
  `define RFW_HEX "dvd/fw/player.hex"   // -DRFW_HEX=... runs another image (a mutant)
`endif
    reader_fwbox #(.FW_HEX(`RFW_HEX)) rfw_box (.bclk(clk), .rst_n(rst_n),
        .rw_stb(rfw_stb), .rw_we(rfw_we), .rw_addr(rfw_addr), .rw_wdata(rfw_wdata),
        .rw_ack(rfw_ack), .rw_rdata(rfw_rdata), .fw_open(rfw_open), .fw_bad(rfw_bad),
        .vw_stb(rfw_vstb), .vw_ack(rfw_vack), .vw_rdata({rfw_v31, rfw_vlo}),
        .vw_want(rfw_vwant), .toc_hdr(rfw_toc_hdr));
`define VM_FW_PORTS .vw_stb(rfw_vstb), .vw_we(rfw_we), .vw_addr(rfw_addr), \
        .vw_wdata(rfw_wdata), .vw_ack(rfw_vack), .vw_rdata({rfw_v31, rfw_vlo}), \
        .vw_want(rfw_vwant),
`define READER_FW_PORTS .rw_stb(rfw_stb), .rw_we(rfw_we), .rw_addr(rfw_addr), \
        .rw_wdata(rfw_wdata), .rw_ack(rfw_ack), .rw_rdata(rfw_rdata), \
        .fw_open(rfw_open), .fw_bad(rfw_bad),
