`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_uvts_tb.sv -- mounts one image (+IMG) with title set +TSEL chosen (0 Auto) and logs
// every sector the reader asks for ("RD n") until the title has played out. run_uvts.sh compares
// the logs of tools/udf_dvd_fixture.py's images, which are one disc with and without its ISO9660
// (docs/firmware_model.md 4q, dvd/fw/rd_uvts.h). Every byte streamed must be its sector's own
// pattern, in the order the title's sectors were read.
`timescale 1ns/1ps
module iso_reader_uvts_tb;
    localparam integer MAXB = 1 << 21;
    reg clk = 0, rst_n = 0, start = 0;
    always #5 clk = ~clk;
    reg [7:0] img [0:MAXB-1];  reg [31:0] img_n = 0;  reg [6:0] tsel = 0;
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;
    reg  [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire [7:0]  stream_data;  wire stream_valid;
    `include "bench/dvd/reader_fw.svh"
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size({32'd0, img_n}),
        .title_sel(tsel), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(1'b0), .seek_tm_req(1'b0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0), .menu_btns_armed(1'b0),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(1'b0));
    integer m = 0, bc = 0, nr = 0, by = 0, bad = 0, i, f;  reg [31:0] rlba = 0, seen [0:4095];
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; m <= 1;
               $display("RD %0d", sd_lba); if (dut.state === 6'd10) begin seen[nr] = sd_lba; nr = nr + 1; end end end
        1: begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rlba * 2048 + bc < img_n ? img[rlba * 2048 + bc] : 8'h00;
               bc <= bc + 1; if (bc == 2047) m <= 2; end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
        if (stream_valid) begin
            if (by / 2048 >= nr || stream_data !== seen[by / 2048][8 * (3 - by % 4) +: 8]) bad = bad + 1;
            by = by + 1;
        end
    end
    reg [1023:0] img_f;
    initial begin
        if (!$value$plusargs("IMG=%s", img_f) || !$value$plusargs("TSEL=%d", tsel)) $fatal(1, "+IMG and +TSEL");
        f = $fopen(img_f, "rb"); img_n = $fread(img, f); $fclose(f);
        if (img_n < 32'd800000) $fatal(1, "bench invalid: no image");
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        @(negedge clk); start = 1; @(negedge clk); start = 0;
        i = 0; while (dut.state !== 6'd11 && i < 1_500_000) begin @(posedge clk); i = i + 1; end
        repeat (200) @(posedge clk);
        $display("done %b iso_mode %b fault %b title sectors %0d bytes %0d bad %0d", dut.state === 6'd11, dut.iso_mode, rfw_bad, nr, by, bad);
        if (dut.state !== 6'd11 || !dut.iso_mode || dut.iso_error || rfw_bad !== 1'b0 || bad != 0 || by == 0 || by != nr * 2048)
            $fatal(1, "iso_reader_uvts_tb: FAIL");
        $display("ISO_READER_UVTS_TB: PASS"); $finish;
    end
endmodule
