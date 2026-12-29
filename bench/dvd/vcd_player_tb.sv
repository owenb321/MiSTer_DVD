// vcd_player_tb.sv -- a VCD with menus, played: dvd_iso_reader.sv, toc_store.sv and the player
// firmware (rd_vcd.h, pbc.h, hud.h) wired as emu.sv wires them, over the small disc of
// `tools/vcd_model.py demo`, with its script's keys. One line per item as it starts to flow and
// one per change of the popup; `vcd_model.py check` holds them against the model's own run.
// The firmware is player_ov.hex: a timer tick is 4,000 cycles, not 270,000.
//   +DISC=<disc.bin> +KEYS=<script.txt> +LOG=<out>
// Every payload starts with its sector's number, so an item's first and last sector and its
// byte count are read out of the stream itself.
// With the clock disc (`vcd_model.py clockdisc`) also: an SVCD's own times. The script's R and L are
// D-pad presses (10 s each), F and B hold and U releases a scrub; the log has the clock at every
// "second" (50 ticks), each D-pad jump and each scrub's landing place; `vcd_model.py clockcheck`.
`timescale 1ns/1ps
module vcd_player_tb;
    parameter  FW_HEX = "dvd/fw/player_ov.hex";
    localparam TICK = 8000;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- the disc ----
    reg [7:0] img [0:12500000];
    integer   fsz = 0, fd, fl;
    reg [1023:0] fn;
    // ---- the firmware ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [28*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    wire        rw_stb, vw_stb, hw_stb, ov_we, rw_ack, fw_open, fw_bad;
    wire [13:2] rw_addr;  wire [31:0] rw_wdata, rw_rdata;
    reg         start = 0, skip = 0, skip_dir = 0;
    reg  [4:0]  key = 0, skip_mag = 0;  reg [3:0] seq = 0;  reg menus = 1;
    wire        raw, it_end, it_start, seek_ack, lin_mode, sval, toc_w, toc_valid, toc_nav;
    wire [7:0]  sdat;  wire [31:0] lin_blk, toc_total;  wire [2:0] toc_wk;  wire [10:0] toc_n;
    wire [3:0]  toc_gen;  wire [48:0] toc_rd;
    wire [1:0]  sid = out_flat[705:704];                 // OUT_VCD
    wire        vmenu = out_flat[706] & raw;
    wire [31:0] cur_start, cur_end;  wire [15:0] blk10;
    reg         sec = 0, rt = 0, lf = 0;  reg [1:0] hold = 0;
    integer     quiet = 0;                               // cycles since the last payload byte
    wire        dry = it_end && quiet > 20 * TICK;
    wire [39*32-1:0] in_flat = {
        32'd0, 32'd0,                                    // 38, 37: no subtitles here (vcd_sub_tb.sv)
        22'd0, menus, seq, key,                          // 36 IN_VCD
        {8{32'd0}},                                       // 35..28
        32'd0, 32'd0, 32'd0,                             // 27..25
        lin_blk,                                         // 24 IN_TOC_LIN
        15'd0, toc_rd,                                   // 23, 22
        toc_total,                                       // 21
        9'd0, toc_nav, skip_mag, skip_dir, toc_gen, toc_valid, toc_n,    // 20
        {7{32'd0}},                                      // 19..13
        10'd0, 1'b0, 1'b0, 1'b0, 1'b0, raw, lin_mode, blk10,   // 12 IN_LIN_CTL
        32'd0, 32'd0,                                    // 11, 10
        cur_end - 32'd1, cur_start, toc_total - 32'd1, 32'd0, lin_blk,   // 9..5: the scrub's envelope and playhead
        24'd0, dry, dry, 1'b0, 1'b0, lin_mode, 1'b0, 1'b0, 1'b1,         // 4 IN_SCR_FLAGS
        32'd0, 32'd0,                                    // 3, 2
        1'b0, 1'b1, 1'b0, 1'b0, toc_nav, 1'b0, 1'b0, vmenu, 12'd480, 12'd720,   // 1 IN_OV_GEO
        32'd1};
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    fw_io #(.NIN(39), .NOUT(28), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat(in_flat), .out_flat(out_flat),
        .ev_pulse({1'b0, start, 18'd0, skip, 2'd0, lf, rt, 3'd0, sec, 1'b0, start, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(hold), .io_err(io_err),
        .rw_stb(rw_stb), .rw_we(rw_we_w), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .vw_stb(vw_stb), .vw_ack(vw_stb), .vw_rdata(32'h8000_0000),
        .hw_stb(hw_stb), .hw_ack(hw_stb), .hw_rdata(32'h8000_0000), .ov_we(ov_we));
    wire rw_we_w;

    // ---- the reader and the track table ----
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;  reg [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    integer     credit = 0;                              // the far end takes 2,048 bytes a tick
    wire        busy = credit <= 0;
    dvd_iso_reader dut (
        .rw_stb(rw_stb), .rw_we(rw_we_w), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .fw_open(fw_open), .fw_bad(fw_bad),
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(~rst), .start(start), .file_size({32'd0, fsz}),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(1'b0), .seek_rbn(32'd0), .seek_tm_req(1'b0),
        .seek_ack(seek_ack), .flat_seek_en(1'b0), .lin_seek_ok_o(lin_mode),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0), .menu_btns_armed(1'b0),
        .it_end_o(it_end), .it_start_o(it_start), .raw_mode_o(raw), .lin_blk_o(lin_blk),
        .toc_w(toc_w), .toc_wk(toc_wk),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(sdat), .stream_valid(sval), .busy(busy));
    toc_store toc (.clk(clk), .rst_n(~rst), .ioctl_download(dl), .ioctl_wr(dl_wr), .ioctl_addr(dl_a),
        .ioctl_dout(dl_d), .ioctl_index(16'd250),
        .fw_w(toc_w && !toc_wk[2]), .fw_wk(toc_wk[1:0]), .fw_wdata(rw_wdata), .mount(start),
        .toc_valid(toc_valid), .kind(), .nav_on(toc_nav), .n_ent(toc_n), .total_blk(toc_total), .gen(toc_gen),
        .raddr(out_flat[19*32 +: 10]), .rdata(toc_rd), .fw_start(out_flat[16*32 +: 32]), .fw_end(out_flat[17*32 +: 32]), .fw_trk(out_flat[18*32 +: 32]),
        .fw_echo(out_flat[19*32+12 +: 4]), .fw_fire(1'b0), .fw_fire_end(1'b0),
        .fresh(), .n_tracks(), .cur_track(), .cur_start(cur_start), .cur_end(cur_end), .cur_blk10(blk10), .past_start(), .skip_fire(), .skip_tgt());

    // the Main's own table for the same disc, films only, arriving while the first item plays:
    // the firmware's, which has the chapters too, must be back within a tick or two
    reg         dl = 0, dl_wr = 0;  reg [26:0] dl_a = 0;  reg [7:0] dl_d = 0;  integer j;
    reg [8*32:1] main_toc = {"CDTC", 8'd2, 8'd2, 8'd2, 8'd0, 32'h00100000, 32'h0,
                             32'hB3030000, 32'h00000100, 32'h83070000, 32'h00000100};
    initial begin
        wait (t == 100); @(posedge clk); dl <= 1; repeat (4) @(posedge clk);
        for (j = 0; j < 32; j = j + 1) begin
            dl_a <= j[26:0]; dl_d <= main_toc[8*(32 - j) -: 8]; dl_wr <= 1; @(posedge clk); dl_wr <= 0; repeat (3) @(posedge clk); end
        dl <= 0; repeat (8) @(posedge clk);
        if (toc_n !== 11'd2 || !toc_valid) $fatal(1, "vcd_player_tb: FAIL the bench's own table was refused (%0d)", toc_n);
    end
    integer m = 0, bc = 0;  reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; m <= 1; end end
        1: begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rlba * 2048 + bc < fsz ? img[rlba * 2048 + bc] : 8'h00; bc <= bc + 1; if (bc == 2047) m <= 2; end
        default: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    // ---- what comes out ----
    integer tc = 0, n = 0, by = 0, sec1 = 0, secn = 0, o = 0, t = -1;  reg [31:0] w = 0;  reg open = 0;
    reg [1:0] sid1 = 0;  reg menu1 = 0;
    task close; if (open) begin
        $fdisplay(fl, "item %0d first %0d last %0d bytes %0d sid %0d menu %0d", n, sec1, secn, by, sid1, menu1); n = n + 1; end endtask
    always @(posedge clk) if (!rst) begin
        quiet <= sval ? 0 : quiet + 1;
        if (tc == TICK - 1) begin tc <= 0; if (t >= 0) t <= t + 1; credit <= credit < 0 ? credit + 2048 : 2048; end
        else begin tc <= tc + 1; if (sval) credit <= credit - 1; end
        if (it_start) begin close(); open = 1; by = 0; o = 0; if (t < 0) t <= 0; end
        else if (sval && open) begin
            if (o < 4) w = {w[23:0], sdat};
            if (o == 3) begin if (by == 3) begin sec1 = w; sid1 = sid; menu1 = vmenu; end
                              else if (w != secn + 1) $fdisplay(fl, "item %0d jumps from %0d to %0d", n, secn, w);
                              secn = w; end
            by = by + 1; o = o == 2323 ? 0 : o + 1;
        end
        if (io_err || fw_bad) $fatal(1, "vcd_player_tb: FAIL io_err %b fw_bad %b", io_err, fw_bad);
    end

    // ---- the popup row, as text ----
    reg [7:0] plane [0:63];  reg [31:0] flags = 0;  integer pc = 0, i, e;
    reg [8*18:1] txt = 0, old = 0;
    function [7:0] ch(input [7:0] g); reg [5:0] c; begin c = g[5:0];
        ch = c < 10 ? 8'h30 + c : c >= 16 && c < 42 ? 8'h41 + (c - 16) : c == 13 ? "-" : c == 11 ? "/" : " "; end endfunction
    always @(posedge clk) begin
        if (ov_we && rw_addr[8:2] < 64) plane[rw_addr[7:2]] <= rw_wdata[7:0];
        if (ov_we && rw_addr[8:2] == 7'h60) flags <= rw_wdata;
        pc <= ov_we ? 0 : pc + 1;
        if (pc == 3000 && fl != 0) begin
            txt = 0; if (flags[2]) for (i = 0; i < 18; i = i + 1) txt = {txt[8*17:1], ch(plane[32 + i])};
            if (txt != old) $fdisplay(fl, "popup %0s", txt); old = txt;
        end
    end

    // ---- an SVCD's clock ----
    integer st = 0;  reg clocks = 0;
    always @(posedge clk) if (clocks && t >= 0) begin
        sec <= 1'b0;  st <= st + 1;
        if (st == 50 * TICK - 1) begin st <= 0; sec <= 1'b1; end
        if (st == 40000 && t > 150)                      // the second's pass is long over, and the Main's table
            $fdisplay(fl, "clock %0d %0d %0d", lin_blk, out_flat[0 +: 32], out_flat[9*32 +: 32]);
        if (pulse[3]) $fdisplay(fl, "jump %0d %0d %0d", out_flat[11*32 +: 32], out_flat[10*32 + 14], out_flat[12*32 +: 32]);
        if (pulse[0]) $fdisplay(fl, "seek %0d %0d %0d", out_flat[4*32 +: 32], out_flat[5*32 +: 32], out_flat[7*32 +: 17]);
    end
    // ---- the script ----
    integer at, v, r;  reg [7:0] c;
    initial begin
        fl = 0;
        if (!$value$plusargs("DISC=%s", fn)) $fatal(1, "+DISC"); fd = $fopen(fn, "rb"); fsz = $fread(img, fd); $fclose(fd);
        if (!$value$plusargs("LOG=%s", fn)) $fatal(1, "+LOG");  fl = $fopen(fn, "w");
        if (!$value$plusargs("KEYS=%s", fn)) $fatal(1, "+KEYS"); fd = $fopen(fn, "r");
        clocks = $test$plusargs("CLOCK");
        repeat (20) @(posedge clk); rst <= 0;
        repeat (60000) @(posedge clk); start <= 1; @(posedge clk); start <= 0;
        r = 0; while (t < 0 && r < 20000000) begin @(posedge clk); r = r + 1; end
        if (t < 0) $fatal(1, "vcd_player_tb: FAIL (nothing ever started)");
        r = $fscanf(fd, "%d %c %d", at, c, v);
        while (r == 3 && c != "Q") begin
            while (t < at) @(posedge clk);
            if (c == "K") begin key <= v[4:0]; seq <= seq + 4'd1; end
            if (c == "N" || c == "P") begin skip_dir <= c == "N"; skip_mag <= v[4:0]; skip <= 1; @(posedge clk); skip <= 0; end
            if (c == "M") menus <= v[0];
            if (c == "R") begin rt <= 1; @(posedge clk); rt <= 0; end
            if (c == "L") begin lf <= 1; @(posedge clk); lf <= 0; end
            if (c == "F") hold <= 2'd1;  if (c == "B") hold <= 2'd2;  if (c == "U") hold <= 2'd0;
            r = $fscanf(fd, "%d %c %d", at, c, v);
        end
        while (t < at) @(posedge clk);
        close();
        $fdisplay(fl, "table %0d", toc_valid ? toc_n : 0);
        $fdisplay(fl, "end");  $fclose(fl);
        $display("vcd_player_tb: done, %0d items, %0d ticks", n, t);
        $finish;
    end
endmodule
