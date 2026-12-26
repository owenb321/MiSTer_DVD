// reader_fw.svh -- the player CPU beside a reader bench's dvd_iso_reader (phase 3,
// docs/firmware_model.md 4d). Include it just before the reader's instantiation, and put
// `READER_FW_PORTS in the reader's port list; the bench must have `clk` and `rst_n`.
// Include it as "bench/dvd/reader_fw.svh", and bench/dvd/reader_fw_mods.svh (the module
// definitions) on the bench file's first line: no runner then lists any extra source.
    wire        rfw_stb, rfw_we, rfw_ack, rfw_open, rfw_bad;
    wire [13:2] rfw_addr;
    wire [31:0] rfw_wdata, rfw_rdata;
`ifndef RFW_HEX
  `define RFW_HEX "dvd/fw/player.hex"   // -DRFW_HEX=... runs another image (a mutant)
`endif
    reader_fwbox #(.FW_HEX(`RFW_HEX)) rfw_box (.bclk(clk), .rst_n(rst_n),
        .rw_stb(rfw_stb), .rw_we(rfw_we), .rw_addr(rfw_addr), .rw_wdata(rfw_wdata),
        .rw_ack(rfw_ack), .rw_rdata(rfw_rdata), .fw_open(rfw_open), .fw_bad(rfw_bad));
`define READER_FW_PORTS .rw_stb(rfw_stb), .rw_we(rfw_we), .rw_addr(rfw_addr), \
        .rw_wdata(rfw_wdata), .rw_ack(rfw_ack), .rw_rdata(rfw_rdata), \
        .fw_open(rfw_open), .fw_bad(rfw_bad),
