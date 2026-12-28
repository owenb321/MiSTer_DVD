// fw_logo_tb.sv -- the idle logo as firmware (dvd/fw/logo.h) + dvd/logo_draw.sv against
// dvd/idle_logo.sv (docs/firmware_model.md 7d "The idle logo").
//
// The player image runs behind dvd/fw_io.sv, wired as emu.sv wires it. The two are kept in
// step a refresh at a time: the firmware gets the tick, answers with its three window writes,
// and only then does the oracle get the same tick, so every value is compared exactly.
//   [step]  after every refresh: edges, colour, bitmap, scale and both speeds equal
//   [rnd]   a wall re-rolls that axis's speed inside 12..15 / 8..11 (the oracle is then given
//           the firmware's pick: both take it from a free-running counter)
//   [lag]   the answer comes within LAG of the tick
//   [show]  not shown before LG_DLY after the reset, shown after it; and hidden at once when
//           emu's logo_base falls
//   [draw]  every pixel around the logo equal, colour included
//   [ioerr] [pass]  as every firmware bench
// Two things are set in the oracle by hand, because there the firmware is right and it was not:
// a file's speeds (it decoded them and never used them), and the default's size after a file
// that is no good (it kept the last good file's).
`timescale 1ns/1ps
module fw_logo_tb;
    parameter FW_HEX = "dvd/fw/player_ov.hex";
    parameter LAG    = 60000;           // 2.2 ms
    parameter NSTEP  = 700;
    parameter SEED   = 1;
    localparam DLY   = 400000;          // player_ov.hex's LG_DLY
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    reg         base = 1, tt = 0, nudge = 0;
    reg  [11:0] act_w = 720, act_h = 480;
    reg         dl = 0, dwr = 0;  reg [26:0] daddr = 0;  reg [7:0] ddout = 0;  reg [15:0] didx = 0;
    wire [31:0] hdr, hdr_col;

    // ---- the firmware ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack, io_err;
    wire [37*32-1:0] in_flat = {32'd0,hdr_col, hdr,                    // 35 IN_LOGO_COL, 34 IN_LOGO
        {15{32'd0}}, 32'h0010_0100, {5{32'd0}},                  // 33..13, as fw_hud_tb's idle disc
        10'd0, 1'b0, 2'd0, 1'b0, 1'b0, 1'b0, 16'd750,            // 12 IN_LIN_CTL
        32'd5400, 32'd0, 32'd3000000, 32'd0, 32'd3000000, 32'd0, // 11..6
        32'd40000, 32'h5, 32'd0, 32'd0,                          // 5..2
        8'd0, tt, act_h[10:0], base, act_w[10:0], 32'd1};        // 1 IN_OV_GEO, 0 IN_SYS
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    wire io_rw_stb, io_vw_stb, io_hw_stb, ov_we;  wire [13:2] rw_addr;  wire [31:0] rw_wdata;
    fw_io #(.NIN(37), .NOUT(23), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),
        .hw_stb(io_hw_stb), .hw_ack(io_hw_stb), .hw_rdata(32'h8000_0000),
        .ov_we(ov_we),
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat(in_flat),
        .out_flat(), .ev_pulse({nudge, 31'd0}), .pulse_out(), .ev_dat(96'd0), .cap_in(2'd0), .io_err(io_err));

    reg  [11:0] h_pos = 0, v_pos = 0;
    wire        f_on;  wire [23:0] f_rgb;
    logo_draw dut (.clk(clk), .rst_n(~rst), .h_pos(h_pos), .v_pos(v_pos), .vis(base),
        .we(ov_we), .waddr(rw_addr[8:2]), .wdata(rw_wdata),
        .ioctl_download(dl), .ioctl_wr(dwr), .ioctl_addr(daddr), .ioctl_dout(ddout), .ioctl_index(didx),
        .hdr(hdr), .hdr_col(hdr_col), .logo_on(f_on), .logo_rgb(f_rgb));

    // ---- the oracle ----
    reg         o_tick = 0, o_nudge = 0;  reg [31:0] ent = 0;
    wire        o_on;  wire [7:0] o_r, o_g, o_b;
    idle_logo oracle (.clk(clk), .rst_n(~rst), .h_pos(h_pos), .v_pos(v_pos), .pal_mode(1'b0),
        .act_h_i(act_h), .act_w_i(act_w), .il_mode(1'b0), .frame_tick(o_tick), .vis(base && dut.on),
        .entropy(ent), .nudge(o_nudge),
        .ioctl_download(dl), .ioctl_wr(dwr), .ioctl_addr(daddr), .ioctl_dout(ddout), .ioctl_index(didx),
        .logo_on(o_on), .logo_r(o_r), .logo_g(o_g), .logo_b(o_b));

    // xd_lg: 0x4001_0400 (link.ld), word 3 = {sy, sx, vy, vx}
    wire [31:0] lgw = xm_img[16384 + 256 + 3];
    wire  [3:0] f_sx = lgw[19:16], f_sy = lgw[27:24];

    reg basq = 1, bas1 = 1, bas2 = 1;
    integer cyc = 0, w_lag = 0, up = 0;
    reg f_step = 0, f_rnd = 0, f_lag = 0, f_show = 0, f_draw = 0, f_ioerr = 0;
    `include "fw_pass.svh"
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1; up <= up + 1;
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_logo_tb: [ioerr] unmapped access"); end
        if (dut.on === 1'b1 && up < DLY && !f_show) begin f_show = 1; $display("fw_logo_tb: [show] on after %0d cycles", up); end
        if (f_on !== 1'b0 && !base && !basq && !f_show) begin f_show = 1; $display("fw_logo_tb: [show] drawn while hidden"); end
    end else up <= 0;
    always @(posedge clk) begin bas1 <= base; bas2 <= bas1; basq <= bas2 | bas1; end

    // ---- a file ----
    integer seed = 32'h10c0 + SEED * 7919, i, s, k, n;
    integer c_file = 0, c_2x = 0, c_dem = 0, c_wall = 0, c_corn = 0, c_nud = 0, c_spd = 0, c_bad = 0, c_fix = 0, c_px = 0, c_rst = 0, c_win = 0, c_near = 0;
    reg       ok_file = 0;  reg [7:0] cur_spd = 0;
    task automatic wait_c(input integer c); repeat (c) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi_);
        rnd = lo + $unsigned($random(seed)) % (hi_ - lo + 1);
    endfunction
    // kind: 0 good; 1 a unit short; 2 a byte short; 3 too long; 4 magic; 5 format; 6 too tall; 7 another index
    task automatic file(input integer kind);
        integer f1, w, h, len, j;  reg [7:0] b, fl, sp;
        begin
            f1 = rnd(0, 1); w = f1 ? rnd(1, 256) : rnd(1, 128); h = f1 ? rnd(1, 64) : rnd(1, 32);
            if (rnd(0, 3) == 0) begin w = f1 ? 256 : 128; h = f1 ? 64 : 32; end
            fl = rnd(0, 3); sp = rnd(0, 1) ? 0 : {4'(rnd(1, 15)), 4'(rnd(1, 15))};
            len = 16 + h * (f1 ? 32 : 16) + (kind == 1 ? -16 : kind == 2 ? -1 : kind == 3 ? 16 : 0);
            if (kind == 3 && f1 && rnd(0, 1)) len = 16 + 4096 + h * 32;      // the unit count wrapped round
            @(negedge clk); didx = kind == 7 ? 16'h40 : 16'd0; dl = 1; base = 0; wait_c(3);
            for (j = 0; j < len; j++) begin
                case (j) 0: b = "M"; 1: b = kind == 4 ? "X" : "D"; 2: b = "L"; 3: b = "1";
                    4: b = f1 ? w - 1 : w; 5: b = kind == 6 ? (f1 ? 64 : 33) : f1 ? h - 1 : h; 6: b = kind == 5 ? 2 : f1; 7: b = fl;
                    8, 9, 10: b = rnd(0, 255); 11: b = sp; default: b = j < 16 ? 0 : rnd(0, 255); endcase
                @(negedge clk); daddr = j; ddout = b; dwr = 1; @(negedge clk); dwr = 0;
            end
            @(negedge clk); dl = 0; repeat (3) @(negedge clk); base = 1;
            c_file++;
            if (kind != 7) begin
                ok_file = kind == 0;
                if (kind == 0) begin if (fl[0]) c_fix++; if (sp) c_spd++; end else c_bad++;
                set_spd(kind == 0 ? sp : 8'd0);
                if (kind != 0) begin
                    oracle.logo_valid = 0; oracle.u_w = 201; oracle.u_h = 58; oracle.u_scale1x = 1; oracle.u_fixcol = 0; oracle.u_spd = 0;
                end
            end
        end
    endtask
    task automatic set_spd(input [7:0] sp);
        if (!oracle.spd_manual && sp != cur_spd) begin
            oracle.spx = sp ? sp[3:0] : 4'd14; oracle.spy = sp ? sp[7:4] : 4'd9;
        end
        if (!oracle.spd_manual) cur_spd = sp;
    endtask

    // ---- one refresh ----
    reg got = 0;
    always @(posedge clk) if (ov_we && rw_addr[8:2] == 7'h67) got <= 1; else if (o_tick) got <= 0;
    task automatic refresh();
        integer t;  reg hx, hy, roll;
        begin
            @(negedge clk); tt = ~tt; t = 0;
            while (!got && t < 4 * LAG) begin @(negedge clk); t++; end
            if (t > w_lag) w_lag = t;
            if (t > LAG && !f_lag) begin f_lag = 1; $display("fw_logo_tb: [lag] cycle %0d: %0d cycles", cyc, t); end
            repeat (300) @(negedge clk);                         // xd_lg is stored after the last register
            hx = oracle.hit_x; hy = oracle.hit_y;
            roll = !oracle.spd_user && !oracle.spd_manual;
            if (roll && !(oracle.nudge_pend) && ((hx && f_sx < 12) || (hy && (f_sy < 8 || f_sy > 11))) && !f_rnd) begin
                f_rnd = 1; $display("fw_logo_tb: [rnd] cycle %0d: speeds %0d %0d", cyc, f_sx, f_sy); end
            if (hx || hy) c_wall++;
            if (oracle.corner_now) c_corn++;
            ent = {28'd0, f_sy[1:0], f_sx[1:0]};
            o_tick = 1; @(negedge clk); o_tick = 0; repeat (3) @(negedge clk);
            if (dut.x2) c_2x++; else if (ok_file && !oracle.u_scale1x) c_dem++;
            if ({dut.x0, dut.y0, dut.x1, dut.y1, dut.rgb, dut.user, dut.x2, f_sx, f_sy} !==
                {oracle.px, oracle.py, oracle.px_end, oracle.py_end, oracle.cur_r, oracle.cur_g, oracle.cur_b,
                 oracle.logo_valid, ~oracle.scale1x_eff, oracle.spx, oracle.spy}) begin
                if (!f_step) $display("fw_logo_tb: [step] cycle %0d: at %0d,%0d..%0d,%0d col %h user %b 2x %b speed %0d,%0d; oracle %0d,%0d..%0d,%0d %h %b %b %0d,%0d",
                    cyc, dut.x0, dut.y0, dut.x1, dut.y1, dut.rgb, dut.user, dut.x2, f_sx, f_sy, oracle.px, oracle.py, oracle.px_end, oracle.py_end,
                    {oracle.cur_r, oracle.cur_g, oracle.cur_b}, oracle.logo_valid, ~oracle.scale1x_eff, oracle.spx, oracle.spy);
                f_step = 1;
            end
            if (up > DLY + 8 * LAG && dut.on !== 1'b1 && !f_show) begin f_show = 1; $display("fw_logo_tb: [show] still off after %0d cycles", up); end
        end
    endtask
    task automatic scan();
        integer x, y;
        for (y = oracle.py - 2; y < oracle.py_end + 2; y++) if (y >= 0 && (y < oracle.py + 6 || y > oracle.py_end - 5 || y[2:0] == 3))
            for (x = oracle.px; x < oracle.px_end + 20; x++) begin
                @(negedge clk);
                if (f_on !== o_on || (o_on && f_rgb !== {o_r, o_g, o_b})) begin
                    if (!f_draw) $display("fw_logo_tb: [draw] cycle %0d x %0d y %0d: %b %h, oracle %b %h", cyc, x, y, f_on, f_rgb, o_on, {o_r, o_g, o_b});
                    f_draw = 1;
                end
                if (o_on === 1'b1) c_px++;
                h_pos = x[11:0]; v_pos = y[11:0];
            end
    endtask

    initial begin
        wait_c(4); rst = 0; wait_c(20000);
        for (s = 0; s < NSTEP; s++) begin
            k = rnd(0, 99);
            if (s == NSTEP / 2 || k == 0) begin                   // a reset: the file stays, the rest starts again
                @(negedge clk); rst = 1; tt = 0; wait_c(4); cur_spd = 0; @(negedge clk); rst = 0; c_rst++;
                set_spd(oracle.u_spd); wait_c(20000); end
            else if (k < 4) begin file(rnd(0, 2) ? 0 : rnd(1, 7)); wait_c(3000); end
            else if (k < 10) begin @(negedge clk); nudge = 1; o_nudge = 1; @(negedge clk); nudge = 0; o_nudge = 0; c_nud++; wait_c(LAG / 4); end
            else if (k < 13) begin
                case (rnd(0, 5)) 0: act_w = 352; 1: act_w = 480; 2: act_w = 260; 3: act_w = 210; default: act_w = 720; endcase
                case (rnd(0, 4)) 0: act_h = 480; 1: act_h = 576; 2: act_h = 240; 3: act_h = 66; default: act_h = 288; endcase
                c_win++;
            end
            else if (k < 15) begin @(negedge clk); base = 0; wait_c(LAG / 2); scan(); @(negedge clk); base = 1; end
            else if (k < 19 && !oracle.spd_manual) begin          // a corner just missed: x's wall next, y 1 px off its own
                @(negedge clk); oracle.pxq = 20; oracle.pyq = 40; oracle.vxn = 1; oracle.vyn = 1; c_near++;
                xm_img[16640] = 20; xm_img[16641] = 40; xm_img[16643][15:0] = 16'h0101;
                refresh();
            end
            refresh();
            if (s % 23 == 0) scan();
        end
        $display("fw_logo_tb: %0d refreshes, worst lag %0d (bound %0d)", NSTEP, w_lag, LAG);
        $display("[step] %s",  f_step  ? "FAIL" : "PASS");
        $display("[rnd] %s",   f_rnd   ? "FAIL" : "PASS");
        $display("[lag] %s",   f_lag   ? "FAIL" : "PASS");
        $display("[show] %s",  f_show  ? "FAIL" : "PASS");
        $display("[draw] %s",  f_draw  ? "FAIL" : "PASS");
        $display("[ioerr] %s", f_ioerr ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        $display("reached: file=%0d bad=%0d x2=%0d demoted=%0d wall=%0d corner=%0d nudge=%0d speed=%0d fixed=%0d lit=%0d reset=%0d window=%0d near=%0d",
                 c_file, c_bad, c_2x, c_dem, c_wall, c_corn, c_nud, c_spd, c_fix, c_px, c_rst, c_win, c_near);
        if (f_step | f_rnd | f_lag | f_show | f_draw | f_ioerr | f_pass) $fatal(1, "fw_logo_tb: FAIL");
        $display("fw_logo_tb: PASS");
        $finish;
    end
endmodule
