// vcd_sub_tb.sv -- a VCD/SVCD's subtitles end to end: dvd_iso_reader.sv, ps_demux.sv, cd_sub.sv, the
// player firmware on its CPU (pbsub.h, pbc.h, hud.h) and spu_decode.sv, wired as emu.sv wires them,
// over a raw image without tables written by `tools/vcd_sub.py disc`. The Subtitle button is pressed
// twice (show, then on). One line and one bitmap per unit spu_decode commits; `vcd_sub.py disccheck`
// holds them against the units on the disc.
//   +DISC=<disc.bin> +LOG=<out> +PRESS=<n> (2) +WIDTH=<picture width>
`timescale 1ns/1ps
module vcd_sub_tb;
    parameter  FW_HEX = "dvd/fw/player_ov.hex";
    localparam TICK = 4000;
    integer t = -1, tc = 0;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- the disc ----
    reg [7:0] img [0:6000000];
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
    integer     quiet = 0;                               // cycles since the last payload byte
    wire        dry = it_end && quiet > 20 * TICK;
    wire [39*32-1:0] in_flat = {
        sp_pts[31:0],                                    // 38 IN_SUB_PTS
        sub_in,                                          // 37 IN_SUB
        stc[23:11], seen, menus, seq, key,               // 36 IN_VCD
        {8{32'd0}},                                       // 35..28
        32'd0, 32'd0, 32'd0,                             // 27..25
        lin_blk,                                         // 24 IN_TOC_LIN
        15'd0, toc_rd,                                   // 23, 22
        toc_total,                                       // 21
        9'd0, toc_nav, skip_mag, skip_dir, toc_gen, toc_valid, toc_n,    // 20
        {7{32'd0}},                                      // 19..13
        11'd0, 1'b0, 1'b0, 1'b0, raw, lin_mode, 16'd0,   // 12 IN_LIN_CTL
        {7{32'd0}},                                      // 11..5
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
        .ev_pulse({1'b0, start, 10'd0, press, 7'd0, skip, 9'd0, start, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(2'd0), .io_err(io_err),
        .rw_stb(rw_stb), .rw_we(rw_we_w), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .vw_stb(vw_stb), .vw_ack(vw_stb), .vw_rdata(32'h8000_0000),
        .hw_stb(hw_stb), .hw_ack(hw_stb), .hw_rdata(32'h8000_0000), .ov_we(ov_we));
    wire rw_we_w;

    // ---- the reader and the track table ----
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;  reg [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    integer     credit = 0;                              // the far end takes 2,048 bytes a tick, and
    wire        busy = credit <= 0 || !fifo_room;        // what the demux makes room for
    reg         press = 0;  reg [32:0] stc = 0;  integer sc = 0;
    wire [8:0]  seen;  wire [31:0] sub_in;  wire [32:0] sp_pts;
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
        .raddr(out_flat[19*32 +: 10]), .rdata(toc_rd), .fw_start(32'd0), .fw_end(32'd0), .fw_trk(32'd0),
        .fw_echo(4'd0), .fw_fire(1'b0), .fw_fire_end(1'b0),
        .fresh(), .n_tracks(), .cur_track(), .cur_start(), .cur_end(), .cur_blk10(), .past_start(), .skip_fire(), .skip_tgt());

    reg         dl = 0, dl_wr = 0;  reg [26:0] dl_a = 0;  reg [7:0] dl_d = 0;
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

    // ---- the demux behind a small FIFO, the mailbox, the decoder ----
    reg  [7:0]  ff [0:4095];  reg [12:0] fw = 0, fr = 0;
    wire        fifo_room = fw - fr < 13'd3000, dv = fw != fr, dr;
    wire [7:0]  sp_b, s_b, pcb;  wire sp_v, sp_f, sp_l, sp_pv, sp_rdy, s_v, s_f, s_pv;  wire [32:0] s_pts;
    always @(posedge clk) begin
        if (sval) begin ff[fw[11:0]] <= sdat; fw <= fw + 13'd1; end
        if (dv && dr) fr <= fr + 13'd1;
        if (rst) begin fw <= 0; fr <= 0; end
    end
    ps_demux dmx (.clk(clk), .rst_n(~rst), .in_byte(ff[fr[11:0]]), .in_valid(dv), .in_ready(dr),
        .aud_track(3'd0), .aud_drop(1'b0), .aud_realign(1'b0),
        .sp_track({out_flat[711], 2'd0, out_flat[713:712]}), .sp_enable(out_flat[710]), .sp_cd(raw), .sp_ready(sp_rdy),
        .vid_ready(1'b1), .aud_ready(1'b1), .pci_enable(1'b0), .dsi_enable(1'b0),
        .jn_en(1'b0), .jn_go(1'b0), .it_end(1'b0), .vid_sid(2'd0), .strm_seen(seen),
        .sp_byte(sp_b), .sp_valid(sp_v), .sp_frame_start(sp_f), .sp_last(sp_l), .sp_pts(sp_pts), .sp_pts_valid(sp_pv));
    cd_sub box (.clk(clk), .rst_n(~rst), .cd(raw), .d_byte(sp_b), .d_valid(sp_v), .d_first(sp_f), .d_last(sp_l),
        .d_pts(sp_pts), .d_pts_valid(sp_pv), .d_ready(sp_rdy), .in_sub(sub_in), .out_sub(out_flat[747:736]),
        .out_pts(out_flat[799:768]), .s_byte(s_b), .s_valid(s_v), .s_first(s_f), .s_pts(s_pts), .s_pts_valid(s_pv));
    spu_decode #(.HOLD_CYCLES(2700000)) spu (.clk(clk), .rst_n(~rst), .enable(out_flat[710]), .forced_only(1'b0), .interlaced(1'b0),
        .sp_byte(s_b), .sp_valid(s_v), .sp_frame_start(s_f), .menu_mode(1'b0), .title_menu(1'b0), .new_cell(1'b0),
        .sp_pts(s_pts), .sp_pts_valid(s_pv), .stc(stc), .q_x(12'd0), .q_y(12'd0), .q_y_off(12'd0),
        .h_own(1'b0), .h_raddr(17'd0), .h_we(1'b0), .h_we2(1'b0), .h_waddr(17'd0));

    // ---- what comes out ----
    reg [23:0] pal [0:15];  integer n = 0, x, y, last = 0, gap = 0, worst = 0, up = 0;  reg cv = 0;
    reg [7:0]  plane [0:63];  reg [31:0] flags = 0;  integer pc = 0, i;  reg [8*18:1] txt = 0, old = 0;
    reg [31:0] hlw [0:7];
    task area(input [31:0] ax, ay, ac); begin
        $fwrite(fl, " %0d %0d %0d %0d %04X %06X %06X %06X %06X", ax[29:20], ax[17:8], ay[21:12], ay[9:0], ac[15:0],
            pal[ac[19:16]], pal[ac[23:20]], pal[ac[27:24]], pal[ac[31:28]]); end endtask
    function [7:0] ch(input [7:0] g); reg [5:0] c; begin c = g[5:0];
        ch = c < 10 ? 8'h30 + c : c >= 16 && c < 42 ? 8'h41 + (c - 16) : c == 13 ? "-" : c == 11 ? "/" : " "; end endfunction
    always @(posedge clk) if (!rst) begin
        if (tc == TICK - 1) begin tc <= 0; t <= t + 1; credit <= credit < 0 ? credit + 2048 : 2048; end
        else begin tc <= tc + 1; if (sval) credit <= credit - 1; end
        if (raw) begin if (sc == 299) begin sc <= 0; stc <= stc + 33'd1; end else sc <= sc + 1; end      // 27 MHz / 300
        if (io_err || fw_bad) $fatal(1, "vcd_sub_tb: FAIL io_err %b fw_bad %b", io_err, fw_bad);
        // the main loop reads EVENTS once a pass: the longest pass while subtitles are on
        gap <= gap + 1;
        if (io_stb && io_ack && !io_we && io_addr == 32'h30000300) begin
            if (out_flat[710] && up < 3) up <= up + 1; if (up == 3 && gap > worst) begin worst <= gap; if (gap > 15000) $display("pass %0d at clock %0d", gap, stc); end gap <= 0; end
        if (hw_stb && rw_we_w && rw_addr[13] && rw_addr[12:6] == 7'd0) begin
            hlw[rw_addr[4:2]] <= rw_wdata;
            if (rw_addr[5:2] == 4'd8 && fl != 0) begin        // HW_STATE: the areas change now
                $fwrite(fl, "light clock %0d %0d", stc, rw_wdata[12]);
                if (rw_wdata[12]) area(hlw[2], hlw[3], hlw[4]);
                if (rw_wdata[12] && out_flat[831]) area(out_flat[831:800], out_flat[863:832], out_flat[895:864]); else $fwrite(fl, " -");
                $fdisplay(fl, "");
            end
        end
        if (ov_we && rw_addr[8:6] == 3'd7) pal[rw_addr[5:2]] <= rw_wdata[23:0];
        cv <= spu.state == spu.COMMIT;
        if (cv && fl != 0) begin
            $fdisplay(fl, "unit clock %0d show %0d hide %0d area %0d %0d %0d %0d alpha %0d %0d %0d %0d pal %06X %06X %06X %06X", stc, spu.c_show, spu.c_hide,
                spu.c_sx, spu.c_ex, spu.c_sy, spu.c_ey, spu.c_a0, spu.c_a1, spu.c_a2, spu.c_a3, pal[spu.c_c0], pal[spu.c_c1], pal[spu.c_c2], pal[spu.c_c3]);
            for (y = spu.c_sy; y <= spu.c_ey; y = y + 1) begin
                for (x = spu.c_sx; x <= spu.c_ex; x = x + 1) $fwrite(fl, "%0d", spu.bmp[y * 720 + x]);
                $fdisplay(fl, ""); end
            n = n + 1;
        end
        if (ov_we && rw_addr[8:2] < 64) plane[rw_addr[7:2]] <= rw_wdata[7:0];
        if (ov_we && rw_addr[8:2] == 7'h60) flags <= rw_wdata;
        pc <= ov_we ? 0 : pc + 1;
        if (pc == 3000 && fl != 0) begin
            txt = 0; if (flags[2]) for (i = 0; i < 18; i = i + 1) txt = {txt[8*17:1], ch(plane[32 + i])};
            if (txt != old) $fdisplay(fl, "popup %0s", txt); old = txt;
        end
    end
    integer presses, k, stop_at;
    initial begin
        fl = 0; for (k = 0; k < 16; k = k + 1) pal[k] = 0;
        if (!$value$plusargs("DISC=%s", fn)) $fatal(1, "+DISC"); fd = $fopen(fn, "rb"); fsz = $fread(img, fd); $fclose(fd);
        if (!$value$plusargs("LOG=%s", fn)) $fatal(1, "+LOG");  fl = $fopen(fn, "w");
        if (!$value$plusargs("PRESS=%d", presses)) presses = 2;
        if (!$value$plusargs("UNTIL=%d", stop_at)) stop_at = 1500;
        repeat (20) @(posedge clk); rst <= 0;
        repeat (60000) @(posedge clk); start <= 1; @(posedge clk); start <= 0;
        wait (seen != 0); repeat (40000) @(posedge clk);
        for (k = 0; k < presses; k = k + 1) begin press <= 1; @(posedge clk); press <= 0; repeat (200000) @(posedge clk); end
        while (stc < stop_at) repeat (100) @(posedge clk);
        $fdisplay(fl, "end pass %0d", worst); $fclose(fl);
        $display("vcd_sub_tb: done, %0d units, longest pass %0d cycles", n, worst);
        $finish;
    end
endmodule
