// vcd_trick_tb.sv -- a VCD/SVCD's Auto Pause and its fast forward and rewind, end to end:
// dvd_iso_reader.sv, ps_stream_fifo.sv, ps_demux.sv, cd_trig.sv, trick_es_filter.sv, toc_store.sv and the
// player firmware, wired as emu.sv wires them, over the discs of `tools/vcd_trick_model.py make`.
// The log: every pause and its picture's time, every hold, its segments (first block, speed, the bytes the
// filter let through, the clock) and where the reader goes at its ends; `vcd_trick_model.py check`.
// The firmware is player_ov.hex: its 10 ms tick is 8,000 cycles here, and trick play's times are a
// hundredth (250 ms = 67,500 cycles = 8.4 ticks). The decoder is a taker of bytes at a CD's rate, or
// at any rate for the filter's; its clock starts with the first time after a flush, 30 ticks late.
//   +DISC=<disc.bin> +KEYS=<script.txt> +LOG=<out> +ES=<out> [+SLOW]
`timescale 1ns/1ps
module vcd_trick_tb;
    parameter  FW_HEX = "dvd/fw/player_ov.hex";
    localparam TICK = 8000;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- the disc ----
    reg [7:0] img [0:2047];
    integer   fsz = 0, fd, fl, kf, es, eo = 0;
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
    reg         sec = 0, rt = 0, lf = 0;
    integer     quiet = 0;                               // cycles since the last payload byte
    wire        dry = it_end && quiet > 20 * TICK;
    wire [39*32-1:0] in_flat = {
        32'd0, 32'd0,                                    // 38, 37: no subtitles here (vcd_sub_tb.sv)
        shown, 9'd0, menus, seq, key,                          // 36 IN_VCD
        {8{32'd0}},                                       // 35..28
        32'd0, 11'd0, trig_mark, 1'b0, allowed, rew, ff, 32'd0,     // 27, 26 IN_TRICK, 25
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
        1'b0, 1'b1, 1'b0, 1'b0, toc_nav, tr_act, pause_q, vmenu, 12'd480, 12'd720,   // 1 IN_OV_GEO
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
        .ev_pulse({1'b0, start, 15'd0, brk, 2'd0, skip, 2'd0, lf, rt, 3'd0, sec, 1'b0, start, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(2'd0), .io_err(io_err),
        .rw_stb(rw_stb), .rw_we(rw_we_w), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .vw_stb(vw_stb), .vw_ack(vw_stb), .vw_rdata(32'h8000_0000),
        .hw_stb(hw_stb), .hw_ack(hw_stb), .hw_rdata(32'h8000_0000), .ov_we(ov_we));
    wire rw_we_w;

    // ---- the reader and the track table ----
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;  reg [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire        busy;
    dvd_iso_reader dut (
        .rw_stb(rw_stb), .rw_we(rw_we_w), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .fw_open(fw_open), .fw_bad(fw_bad),
        .trick_en(tr_act), .trick_tier(out_flat[641:640]), .trick_rev(out_flat[642]), .trick_go(pulse[10]), .seg_cut(seg_cut), .seg_ack(seg_ack), .trig_o(trig),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(~rst), .start(start), .file_size({32'd0, fsz}),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(pulse[8] | pulse[9]), .seek_rbn(out_flat[21*32 +: 32]), .seek_tm_req(1'b0),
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

    wire dl = 0, dl_wr = 0;  wire [26:0] dl_a = 0;  wire [7:0] dl_d = 0;
    integer m = 0, bc = 0, got = 0, wait_n = 0;  reg slow = 0;  reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; m <= 1; wait_n <= slow ? 6000 : 0;
               void'($fseek(fd, sd_lba * 2048, 0)); got = $fread(img, fd); end end
        1: if (wait_n != 0) wait_n <= wait_n - 1; else begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= bc < got ? img[bc] : 8'h00; bc <= bc + 1; if (bc == 2047) m <= 2; end
        default: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    // ---- trick play's flops, the pause and the flush, as in emu.sv ----
    reg         ff = 0, rew = 0, act_q = 0, tail_q = 0, pause_q = 0, ap_q = 0, play = 0;  reg [1:0] ok_q = 0;  reg [5:0] fl_n = 0;
    wire        seg_cut, seg_ack, trig;  wire [16:0] trig_mark;
    wire        tr_act  = (act_q | pulse[8]) & ~pulse[9], tr_tail = pulse[9] | (tail_q & ~pulse[8]), tr_hold = tr_act | tr_tail;
    wire        allowed = out_flat[22*32 + 11] & raw, ap = out_flat[22*32 + 10] & raw;
    wire [1:0]  ok = {allowed & rew & ~ff, allowed & ff & ~rew};
    wire        brk = tr_act & |(ok_q & ~ok);
    wire        pipe_rst_n = !rst && fl_n == 0, front_rst_n = pipe_rst_n & ~seg_ack;
    always @(posedge clk) if (rst) begin act_q <= 0; tail_q <= 0; pause_q <= 0; ap_q <= 0; end
    else begin
        act_q <= tr_act;  tail_q <= tr_tail & ~seek_ack & ~pulse[11];  ok_q <= ok;
        fl_n <= seek_ack ? 6'd63 : fl_n != 0 ? fl_n - 6'd1 : 6'd0;
        if (play) pause_q <= ~pause_q;
        if (pulse[8] | pulse[9] | start) pause_q <= 0;
        if (it_start) pause_q <= 0; else if (ap ^ ap_q) pause_q <= ap;
        ap_q <= ap;
    end

    // ---- the demux, the filter, the decoder ----
    wire [7:0]  db, vb, tb_b;  wire dv, dr, vv, vr, tv, vpv;  wire [32:0] vpts;
    integer     credit = 0, tc = 0, t = -1, late = 0, sc = 0;  reg [32:0] stc = 0;  reg armed = 0;
    reg [7:0]   smooth = 0;
    wire        take = tr_hold || (credit > 0 && !pause_q);
    wire [12:0] shown = stc[23:11];
    ps_stream_fifo ff0 (.clk(clk), .rst_n(front_rst_n), .wr_data(sdat), .wr_en(sval), .almost_full(busy),
        .out_byte(db), .out_valid(dv), .out_ready(dr));
    ps_demux dmx (.clk(clk), .rst_n(front_rst_n), .in_byte(db), .in_valid(dv), .in_ready(dr),
        .aud_track(3'd0), .aud_drop(tr_hold), .aud_realign(1'b0), .sp_track(5'd0), .sp_enable(1'b0), .sp_cd(raw), .sp_ready(1'b1),
        .vid_ready(vr), .aud_ready(!tr_hold), .pci_enable(1'b0), .dsi_enable(1'b0),
        .jn_en(1'b0), .jn_go(1'b0), .it_end(it_end), .vid_sid(sid), .vid_byte(vb), .vid_valid(vv), .vid_pts(vpts), .vid_pts_valid(vpv));
    trick_es_filter flt (.clk(clk), .rst_n(front_rst_n), .en(tr_hold), .once(raw), .in_byte(vb), .in_mark(1'b0), .in_valid(vv), .in_ready(vr),
        .out_byte(tb_b), .out_mark(), .out_valid(tv), .out_ready(take), .cut_o(seg_cut), .skip_n(), .pair_n());
    cd_trig trg (.clk(clk), .rst_n(pipe_rst_n), .trig(trig & ~tr_hold), .pts(vpts[23:11]), .pts_valid(vpv), .mark(trig_mark));
    // ---- the log ----
    reg [31:0]  sg_c = 0, sg_b = 0, sg_t = 0, sg_o = 0;  reg [1:0] sg_k = 0;  reg sg = 0, ap_l = 0;  reg act_l = 0;  reg hud_up = 0;  reg [31:0] flags = 0;
    task seg_end; if (sg) begin
        $fdisplay(fl, "seg %0d %0d %0d %0d %0d %0d", sg_t, sg_b, sg_k, sg_o, eo, sg_c); sg = 0; end endtask
    always @(posedge clk) if (!rst) begin
        quiet <= sval ? 0 : quiet + 1;
        if (tc == TICK - 1) begin
            tc <= 0; if (t >= 0) t <= t + 1;
            if (!pause_q) begin credit <= credit < 0 ? credit + 1764 : 1764;       // 75 sectors a second
                if (armed && late != 0) late <= late - 1; else if (armed) stc <= stc + 33'd900; end
        end else begin tc <= tc + 1; if (dv && dr) credit <= credit - 1; end
        if (!pipe_rst_n) begin armed <= 0; late <= 30; end
        else if (vpv && !armed) begin armed <= 1; end
        if (vpv && armed && late == 30) stc_n <= vpts;
        if (armed && late == 1 && tc == TICK - 1) stc <= stc_n;
        if (tv && take && tr_hold) begin $fwrite(es, "%c", tb_b); eo = eo + 1; end
        if (seg_cut) sg_c = out_flat[0 +: 32];
        if (seg_ack) begin seg_end; sg = 1; sg_b = lin_blk; sg_t = t; sg_k = out_flat[641:640]; sg_o = eo; end
        act_l <= tr_act;
        if (tr_act & ~act_l) $fdisplay(fl, "enter %0d %0d %0d", t, unaim(out_flat[21*32 +: 32]), out_flat[642]);
        if (~tr_act & act_l) begin seg_end; $fdisplay(fl, "exit %0d", t); end
        if (it_start) begin $fdisplay(fl, "item %0d %0d", t, (lin_blk * 2048 + 2351) / 2352); if (t < 0) t <= 0; end
        else if (seek_ack) $fdisplay(fl, "seek %0d %0d", t, (lin_blk * 2048 + 2351) / 2352);
        if (raw && sval && t < 0) t <= 0;                      // a lone track: no item
        ap_l <= pause_q;
        if (pause_q != ap_l) $fdisplay(fl, "pause %0d %0d %0d", pause_q, t, shown);
        if (ov_we && rw_addr[8:2] == 7'h60) begin flags = rw_wdata; end
        if (ap && pause_q && flags[3] && !hud_up) $fdisplay(fl, "hud");  hud_up <= flags[3];
        if (io_err || fw_bad) $fatal(1, "vcd_trick_tb: FAIL io_err %b fw_bad %b", io_err, fw_bad);
    end
    reg [32:0] stc_n = 0;
    function [31:0] unaim(input [31:0] v);                   // vc_rbn's correction, off again
        integer q; begin unaim = v; for (q = 0; q < 200; q = q + 1) if (unaim + (unaim >> 11) + (unaim >> 13) > v) unaim = unaim - 1; end endfunction
    // ---- the script ----
    integer at, v, r;  reg [7:0] c;
    initial begin
        fl = 0;
        if (!$value$plusargs("DISC=%s", fn)) $fatal(1, "+DISC"); fd = $fopen(fn, "rb"); void'($fseek(fd, 0, 2)); fsz = $ftell(fd);
        if (!$value$plusargs("LOG=%s", fn)) $fatal(1, "+LOG");  fl = $fopen(fn, "w");
        if (!$value$plusargs("ES=%s", fn)) $fatal(1, "+ES");  es = $fopen(fn, "wb");
        if (!$value$plusargs("KEYS=%s", fn)) $fatal(1, "+KEYS"); kf = $fopen(fn, "r");
        slow = $test$plusargs("SLOW");
        repeat (20) @(posedge clk); rst <= 0;
        repeat (60000) @(posedge clk); start <= 1; @(posedge clk); start <= 0;
        r = 0; while (t < 0 && r < 20000000) begin @(posedge clk); r = r + 1; end
        if (t < 0) $fatal(1, "vcd_trick_tb: FAIL (nothing ever started)");
        r = $fscanf(kf, "%d %c %d", at, c, v);
        while (r == 3 && c != "Q") begin
            while (t < at) @(posedge clk);
            if (c == "K") begin key <= v[4:0]; seq <= seq + 4'd1; end
            if (c == "N" || c == "P") begin skip_dir <= c == "N"; skip_mag <= v[4:0]; skip <= 1; @(posedge clk); skip <= 0; end
            if (c == "M") menus <= v[0];
            if (c == "Z") begin play <= 1; @(posedge clk); play <= 0; end
            if (c == "F") ff <= 1;  if (c == "B") rew <= 1;  if (c == "U") begin ff <= 0; rew <= 0; end
            r = $fscanf(kf, "%d %c %d", at, c, v);
        end
        while (t < at) @(posedge clk);
        $fdisplay(fl, "end");  $fclose(fl);  $fclose(es);
        $display("vcd_trick_tb: done, %0d ticks", t);
        $finish;
    end
endmodule
