`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_flat_tb.sv -- a plain program stream mounted by the reader and the player firmware:
// the running-time probe's table lands in toc_store, and the file then streams from its first
// byte as it always did (docs/firmware_model.md 4q, dvd/fw/rd_flat.h; run_flat.sh).
//   +IMG, +RATE   tools/flat_fixture.py's file and the rate its table must hold (0: no table)
//   +MAIN=n       the Main's own table (kind 1, rate 777) is downloaded n cycles after the mount
//   +DEAF         the firmware never sees that it arrived: toc_store alone must keep it
// With a download the Main's table must be the one left, whichever came first.
`timescale 1ns/1ps
module iso_reader_flat_tb;
    localparam integer MAXB = 1 << 21;
    reg clk = 0, rst_n = 0, start = 0;
    always #5 clk = ~clk;
    reg [7:0] img [0:MAXB-1];  reg [31:0] img_n = 0;
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;
    reg  [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire [7:0]  stream_data;  wire stream_valid, toc_w;  wire [2:0] toc_wk;
    `include "bench/dvd/reader_fw.svh"
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .toc_w(toc_w), .toc_wk(toc_wk),
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size({32'd0, img_n}),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(1'b0), .seek_tm_req(1'b0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0), .menu_btns_armed(1'b0),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(1'b0));

    reg dl = 0, dw = 0;  reg [26:0] da = 0;  reg [7:0] db = 0;
    wire tv;  wire [1:0] kind;  wire [10:0] n_ent;  wire [31:0] tot;  wire [48:0] ent;
    toc_store store (.clk(clk), .rst_n(rst_n), .ioctl_download(dl), .ioctl_wr(dw), .ioctl_addr(da),
        .ioctl_dout(db), .ioctl_index(16'd250), .fw_w(toc_w && !toc_wk[2]), .fw_wk(toc_wk[1:0]), .fw_wdata(rfw_wdata),
        .mount(start), .toc_valid(tv), .kind(kind), .n_ent(n_ent), .total_blk(tot), .raddr(10'd0), .rdata(ent),
        .fw_start(32'd0), .fw_end(32'd0), .fw_trk(32'd0), .fw_echo(4'd0), .fw_fire(1'b0), .fw_fire_end(1'b0));
    reg deaf = 0;
    assign rfw_toc_hdr = {20'd0, tv & ~deaf, n_ent};

    integer m = 0, bc = 0, reads = 0, after = 0, sp = 0, bad = 0, fws = 0, gos = 0, late = 0;  reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; m <= 1;
               if (sp == 0) begin reads = reads + 1; if (late && tv) after = after + 1; end end end
        1: begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rlba * 2048 + bc < img_n ? img[rlba * 2048 + bc] : 8'h00;
               bc <= bc + 1; if (bc == 2047) m <= 2; end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
        if (stream_valid) begin if (stream_data !== img[sp]) bad = bad + 1; sp = sp + 1; end
        if (toc_w && !toc_wk[2]) begin fws = fws + 1; if (toc_wk[1:0] == 2'd3) gos = gos + 1; end
    end
    // the Main's: v2, kind 1, one entry at 0 with rate 777, 5000 blocks
    reg [7:0] blob [0:23];
    integer i, f, k, mainat = 0;  reg [31:0] rate = 0;  reg [1023:0] img_f;
    initial begin
        for (k = 0; k < 24; k = k + 1) blob[k] = 0;
        blob[0] = "C"; blob[1] = "D"; blob[2] = "T"; blob[3] = "C"; blob[4] = 2; blob[5] = 1; blob[6] = 1;
        blob[8] = 8'h88; blob[9] = 8'h13; blob[20] = 8'h09; blob[21] = 8'h03; blob[22] = 1;
        if (!$value$plusargs("IMG=%s", img_f) || !$value$plusargs("RATE=%d", rate)) $fatal(1, "+IMG and +RATE");
        if ($value$plusargs("MAIN=%d", mainat)) ;
        deaf = $test$plusargs("DEAF");
        f = $fopen(img_f, "rb"); img_n = $fread(img, f); $fclose(f);
        if (img_n < 32'd100000) $fatal(1, "bench invalid: no image");
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        @(negedge clk); start = 1; @(negedge clk); start = 0;
        if (mainat != 0) begin
            repeat (mainat) @(posedge clk);
            @(negedge clk); dl = 1; repeat (3) @(negedge clk);
            for (k = 0; k < 24; k = k + 1) begin da = k; db = blob[k]; dw = 1; @(negedge clk); dw = 0; repeat (8) @(negedge clk); end
            dl = 0; repeat (4) @(posedge clk);
            if (!tv) $fatal(1, "bench invalid: the download did not commit");
            late = sp == 0;
        end
        i = 0; while (sp < 6144 && i < 6_000_000) begin @(posedge clk); i = i + 1; end
        repeat (200) @(posedge clk);
        $display("table %b kind %0d n %0d rate %0d total %0d; %0d reads first, %0d after the download, %0d fw commits, %0d bytes bad %0d, %0d cycles",
                 tv, kind, n_ent, ent[47:32], tot, reads, after, gos, sp, bad, i);
        if (sp < 6144 || bad != 0 || dut.iso_mode !== 1'b0 || dut.iso_error !== 1'b0) $fatal(1, "iso_reader_flat_tb: FAIL (stream)");
        if (mainat != 0) begin
            if (tv !== 1'b1 || kind !== 2'd1 || ent[47:32] !== 16'd777 || tot !== 32'd5000) $fatal(1, "iso_reader_flat_tb: FAIL (the Main's table is gone)");
            if (!deaf && after > 4)       // the one in flight, sector 16 if it came that early, the stream's first two
                $fatal(1, "iso_reader_flat_tb: FAIL (read on after the Main's table)");
        end else if (rate == 0) begin
            if (tv !== 1'b0 || fws != 0) $fatal(1, "iso_reader_flat_tb: FAIL (a table for a file that cannot be timed)");
        end else if (tv !== 1'b1 || kind !== 2'd3 || n_ent !== 11'd1 || ent !== {1'b1, rate[15:0], 32'd0} ||
                     tot !== (img_n + 2047) / 2048 || gos != 1) $fatal(1, "iso_reader_flat_tb: FAIL (table)");
        $display("ISO_READER_FLAT_TB: PASS"); $finish;
    end
endmodule
