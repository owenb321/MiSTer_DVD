`define RFW_FAULT_OK                         // [dup] and [over] expect the fault; every arm scores it
`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_maxvob_tb.sv -- the title VOB table at the DVD-Video maximum (issue: the RTL's
// held 100; docs/firmware_model.md 4q, dvd/fw/xdata.h).
//
// The disc is a full VIDEO_TS: 99 title sets of 9 title VOBs each, 891 of them, in directory
// order over ~27 sectors. VOB k starts at LBA 100000 + 8k and is 2 sectors long (set 73's are
// 3, so it is the largest); its IFOs are unreadable (zeros, no .BUP), so a chosen set plays
// linearly and the reads the HPS sees are the set's VOBs, whole and in order: that sequence
// and the bytes streamed are what is scored. +ARM picks one:
//   largest  Auto: set 73
//   first    title set 1 (table entries 0..8)
//   last     title set 99 (entries 882..890)
//   dup      set 1 named 18 times over: its first 15 play and the fault is raised (the pump
//            holds 15 of one set; the spec has 9)
//   over     every set named 10 times, 990 in all: set 90 has the table's last entry (890)
//            and only that one, and the fault is raised
// In largest/first/last the fault must stay down.
`timescale 1ns/1ps
module iso_reader_maxvob_tb;
    localparam [31:0] VOB0 = 32'd100000;
    localparam integer DIRL = 18, DIRN = 40;
    reg clk = 0, rst_n = 0, start = 0;
    reg  [6:0]  title_sel = 0;
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;
    reg  [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire [7:0]  stream_data;  wire stream_valid;
    always #5 clk = ~clk;

    `include "bench/dvd/reader_fw.svh"   // the player CPU: the reader's parse jobs (phase 3)
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size(64'd4_000_000_000),
        .title_sel(title_sel), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(1'b0), .seek_tm_req(1'b0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .menu_btns_armed(1'b0),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(1'b0));

    // ---- the image: volume descriptor, root, VIDEO_TS; everything else zeros, and a VOB
    // sector filled with its own LBA's low byte ----
    reg [7:0] meta [0:(DIRL + DIRN) * 2048 - 1];
    function automatic [7:0] rdb(input [31:0] lba, input integer o);
        rdb = lba < DIRL + DIRN ? meta[lba * 2048 + o] : lba >= VOB0 ? lba[7:0] ^ 8'h5A : 8'h00;
    endfunction
    integer m = 0, bc = 0;  reg [31:0] rlba = 0;
    integer nr = 0;  reg [31:0] seen [0:255];       // title VOB reads, in order
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin
               rlba <= sd_lba; bc <= 0; m <= 1;
               if (sd_lba >= VOB0) begin if (nr < 256) seen[nr] = sd_lba; nr = nr + 1; end
           end end
        1: begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rdb(rlba, bc); bc <= bc + 1; if (bc == 2047) m <= 2; end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    integer dp = 0;                                  // directory write position
    task rec(input [31:0] ext, input [31:0] len, input dir, input [111:0] nm, input integer nl);
        integer j, rl;
        begin
            rl = 33 + nl; if (rl % 2) rl = rl + 1;
            if (dp / 2048 != (dp + rl - 1) / 2048) dp = (dp / 2048 + 1) * 2048;  // never crosses
            meta[dp] = rl;
            for (j = 0; j < 4; j = j + 1) begin meta[dp + 2 + j] = ext[8*j +: 8]; meta[dp + 10 + j] = len[8*j +: 8]; end
            meta[dp + 25] = dir ? 8'h02 : 8'h00; meta[dp + 32] = nl;
            for (j = 0; j < nl; j = j + 1) meta[dp + 33 + j] = nm[8 * (nl - 1 - j) +: 8];
            dp = dp + rl;
        end
    endtask

    integer i, v, k, per, n, want_n, want_k, sec, bytes = 0, bad = 0, errs = 0;
    reg [127:0] arm;  reg want_f;
    always @(posedge clk) if (stream_valid) begin
        // the stream is those sectors, byte for byte
        if (nr == 0 || bytes / 2048 >= nr || stream_data !== (seen[bytes / 2048][7:0] ^ 8'h5A)) bad = bad + 1;
        bytes = bytes + 1;
    end
    initial begin
        if (!$value$plusargs("ARM=%s", arm)) arm = "largest";
        want_f = arm == "dup" || arm == "over";
        for (i = 0; i < (DIRL + DIRN) * 2048; i = i + 1) meta[i] = 8'h00;
        {meta[32768], meta[32769], meta[32770], meta[32771], meta[32772], meta[32773]} = {8'd1, "CD001"};
        dp = 16 * 2048 + 156;  rec(32'd17, 32'd2048, 1'b1, "0", 1);
        dp = 17 * 2048;        rec(DIRL, 32'd0, 1'b1, "VIDEO_TS", 8);
        n = dp;
        dp = DIRL * 2048;  k = 0;
        for (v = 1; v <= 99; v = v + 1) begin
            rec(32'd1000 + v, 32'd4096, 1'b0, {"VTS_", 8'h30 + 8'(v / 10), 8'h30 + 8'(v % 10), "_0.IFO;1"}, 14);
            per = arm == "over" ? 10 : arm == "dup" && v == 1 ? 18 : 9;
            for (i = 0; i < per; i = i + 1) begin
                rec(VOB0 + 8 * k, v == 73 && !want_f ? 32'd6144 : 32'd4096, 1'b0,
                    {"VTS_", 8'h30 + 8'(v / 10), 8'h30 + 8'(v % 10), "_", 8'h31 + 8'(i % 9), ".VOB;1"}, 14);
                k = k + 1;
            end
        end
        sec = (dp + 2047) / 2048 - DIRL;
        if (sec > DIRN) $fatal(1, "bench invalid: the directory needs %0d sectors", sec);
        {meta[17*2048+13], meta[17*2048+12], meta[17*2048+11], meta[17*2048+10]} = sec * 2048;
        case (arm)
            "first": begin title_sel = 1;  want_k = 0;   want_n = 9;  end
            "last":  begin title_sel = 99; want_k = 882; want_n = 9;  end
            "dup":   begin title_sel = 1;  want_k = 0;   want_n = 15; end
            "over":  begin title_sel = 90; want_k = 890; want_n = 1;  end
            default: begin title_sel = 0;  want_k = 648; want_n = 9;  end
        endcase
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        start = 1; @(posedge clk); start = 0;
        i = 0; while (dut.state !== 6'd11 && i < 6_000_000) begin @(posedge clk); i = i + 1; end
        repeat (200) @(posedge clk);
        sec = arm == "largest" ? 3 : 2;               // sectors a VOB
        $display("arm %0s: %0d VOBs in %0d directory sectors, %0d title sectors read, %0d bytes, fault %b, %0d cycles",
                 arm, k, (dp + 2047) / 2048 - DIRL, nr, bytes, rfw_bad, i);
        if (dut.state !== 6'd11) begin $display("FAIL: not done (state %0d)", dut.state); errs = errs + 1; end
        if (nr !== want_n * sec) begin $display("FAIL: %0d title sectors, expected %0d", nr, want_n * sec); errs = errs + 1; end
        for (i = 0; i < want_n * sec && i < nr; i = i + 1)
            if (seen[i] !== VOB0 + 8 * (want_k + i / sec) + i % sec) begin
                if (errs < 5) $display("FAIL: read %0d is LBA %0d, expected %0d", i, seen[i], VOB0 + 8 * (want_k + i / sec) + i % sec);
                errs = errs + 1;
            end
        if (bytes !== nr * 2048 || bad !== 0) begin $display("FAIL: %0d bytes streamed, %0d wrong", bytes, bad); errs = errs + 1; end
        if (rfw_bad !== want_f) begin $display("FAIL: fault %b, expected %b", rfw_bad, want_f); errs = errs + 1; end
        if (errs != 0) $fatal(1, "iso_reader_maxvob_tb: FAIL");
        $display("ISO_READER_MAXVOB_TB: PASS");
        $finish;
    end
endmodule
