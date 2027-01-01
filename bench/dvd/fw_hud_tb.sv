// fw_hud_tb.sv -- the status line and popups as firmware + dvd/ov_draw.sv against
// dvd/transport_hud.sv (docs/firmware_model.md 7d "The status line and popups").
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_ov.hex behind dvd/fw_io.sv, wired as emu.sv wires them.
// dvd/transport_hud.sv runs beside it on the same inputs and is the oracle: what the firmware
// owns itself (scrub, D-pad, trick play, A-B, the linear clock) reaches the oracle through the
// OUT words and the muxes emu.sv used to have. Scored with !== throughout; $fatal on any FAIL.
//   [svis]  the status line is up when the oracle's is, never different for longer than LAG
//   [pvis]  the popup likewise (not in the 2.5 s after a warning's level drops: how much of
//           its last 2.5 s is left depends on when it re-armed, which nobody can see)
//   [stat] [pop]  each text cell equals the oracle's, never different for longer than TLAG
//           (the oracle itself refreshes only every 1.2 ms). Accent on a blank is ignored: it
//           has no pixel. The clock is not compared DURING a held scrub: it moves with every
//           tick; it is in its linger, which holds the final target
//   [step]  PULSE_AUD_STEP / PULSE_SUB_STEP: one for each press the oracle steps on, no other
//   [draw]  settled: every pixel of both rows and a margin, equal
//   [ioerr] [pass]  as every firmware bench
// Bench validity: run_fw_hud.sh sums the `reached:` counts over its seeds against floors.
`timescale 1ns/1ps
module fw_hud_tb;
    `include "fw_bcd.svh"
    parameter FW_HEX = "dvd/fw/player_ov.hex";
    parameter LAG    = 100000;          // 3.7 ms: a round of up to fifteen turns (ov.h), some given up
    parameter TLAG   = 130000;          // LAG + the oracle's own 1.2 ms refresh
    parameter NSTEP  = 100;
    parameter SEED   = 1;
    localparam POP   = 350000;          // player_ov.hex's OV_POP. Longer than a step's settling
                                        // (LAG + 2 TLAG), or no popup's text is ever compared
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- inputs, as emu.sv has them ----
    reg         menu = 0, pause = 0, seed_b1 = 1, dbg = 0, cdda = 0, lin_m = 0;
    reg  [11:0] act_w = 720, act_h = 480;
    reg   [5:0] lv = 0;                  // audw, img, css, prot_hold, busy, stop
    reg   [1:0] asp_v = 0;  reg asp_an = 0, sub_en = 1, tr = 0, tt = 0, hold = 0;
    reg   [6:0] prot_no = 0;  reg [7:0] n = 0, nn = 0, vtsn = 0, pgcn = 0;
    reg  [15:0] a_lang = 0, s_lang = 0;
    reg   [2:0] a_log = 0;  reg [3:0] a_cnt = 1, g_no = 1, g_cnt = 1;
    reg   [4:0] s_sel = 0;  reg [5:0] s_cnt = 1;
    reg  [31:0] live = 0, total = 0;
    reg   [1:0] want = 0;  reg t_ff = 0, t_rew = 0;
    reg  [31:0] lin = 0;
    // events
    reg  link = 0, aud = 0, sub = 0, ang = 0, chap = 0, prot = 0, ttl = 0, vts = 0, asp = 0;
    reg  disp = 0, pset = 0, load = 0, show = 0, sec = 0, dsi = 0, ab = 0, dp_rt = 0, dp_lf = 0;

    // ---- the firmware ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    reg  act_q = 0, trk_ok_q = 0;
    wire trk = (act_q | pulse[8]) & ~pulse[9];
    wire trk_ok = (t_ff ^ t_rew);
    always @(posedge clk) if (rst) begin act_q <= 0; trk_ok_q <= 0; end
        else begin act_q <= trk; trk_ok_q <= trk_ok; end
    wire bar_active = out_flat[7*32 + 18];                       // OUT_SCRUB
    wire uevt = show | pulse[4] | pulse[0] | pulse[8] | pulse[9];
    wire [37*32-1:0] in_flat = {32'd0,
        32'd0, 32'd0,                                            // 35, 34: the logo's
        5'd0, s_cnt, s_sel, s_lang,                              // 33
        1'b0, g_cnt, g_no, a_cnt, a_log, a_lang,                 // 32
        4'd0, total[27:8], pgcn,                                 // 31
        8'd0, vtsn, nn, n,                                       // 30
        9'd0, prot_no, 2'd0, hold, lin_m, tt, tr, sub_en, asp_an, asp_v, lv,   // 29
        32'd0, 32'd0, 28'd0, 1'b0, 1'b1, t_rew, t_ff,            // 28..26
        24'd0, 8'd0, lin,                                        // 25, 24
        {4{32'd0}}, 32'd0, 32'h0010_0100,                        // 23..18
        {5{32'd0}},                                              // 17..13
        10'd0, bar_active, 2'd0, cdda, lin_m, lin_m, 16'd750,    // 12 IN_LIN_CTL
        32'd5400, live,                                          // 11, 10
        32'd3000000, 32'd0, 32'd3000000, 32'd0,                  // 9..6
        lin_m ? lin : 32'd40000,                                 // 5
        26'd0, 1'b0, 1'b0, lin_m, ~lin_m, 1'b0, 1'b1,            // 4
        32'd0, 32'd0,                                            // 3, 2
        cdda, seed_b1, dbg, |lv, 1'b1, trk, pause, menu, act_h, act_w,   // 1
        32'd1};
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
        .out_flat(out_flat),
        .ev_pulse({1'b0, load, pset, disp, pulse[13], asp, pulse[4], vts, ttl, prot, chap, ang, sub, aud, link,
                   1'b0, uevt, act_q & trk_ok_q & ~trk_ok, 1'b0, ab, 1'b0, 2'b00, dp_lf, dp_rt, 1'b0, dsi,
                   pulse[3], sec, 1'b0, load, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(want), .io_err(io_err));

    reg  [11:0] h_pos = 0, v_pos = 0;
    wire        f_on;  wire [23:0] f_rgb;  wire [3:0] f_a;
    ov_draw #(.BAR_QX_ADJ(4), .HUD_QX_ADJ(5)) dut (.clk(clk), .rst_n(~rst), .h_pos(h_pos), .v_pos(v_pos), .short_h(12'd0),
        .we(ov_we), .waddr(rw_addr[9:2]), .wdata(rw_wdata),
        .bar_on(), .bar_rgb(), .bar_alpha(), .hud_on(f_on), .hud_rgb(f_rgb), .hud_alpha(f_a));

    // ---- the oracle, behind emu.sv's old muxes ----
    wire [31:0] o_scr = out_flat[7*32 +: 32], o_dp = out_flat[10*32 +: 32], o_lin = out_flat[8*32 +: 32];
    wire [31:0] o_trk = out_flat[20*32 +: 32];
    wire        tok = o_scr[17], freeze = want != 0, pend = o_dp[0];
    wire        sk_ok = out_flat[14*32 + 17];
    wire [31:0] b0 = sec_bcd(out_flat[0 +: 32]), b1 = sec_bcd(out_flat[32 +: 32]),
                b2 = sec_bcd(out_flat[64 +: 32]), b3 = sec_bcd(out_flat[96 +: 32]);
    wire [31:0] t_live = o_lin[25] ? b0 : live;
    wire        p_ok   = (hold || tok) ? 1'b1 : pend ? sk_ok : lin_m ? o_lin[26] : sk_ok;
    wire [31:0] p_time = (hold || pend) ? b3 : tok ? b2 : lin_m ? b2 : b3;
    wire        o_on, o_as, o_ss;  wire [7:0] o_r, o_g, o_b;  wire [3:0] o_al;
    transport_hud #(.HUD_QX_ADJ(5), .SHOW_TICKS(POP)) oracle (.clk(clk), .rst_n(~rst),
        .h_pos(h_pos), .v_pos(v_pos), .pal_mode(1'b0), .act_h_i(act_h), .act_w_i(act_w),
        .menu_active(menu), .dbg_mode(dbg), .pause_q(pause), .pause_seed(seed_b1), .pause_show_o(), .persist_o(),
        .bar_active(bar_active | trk), .scrub_held(freeze | pend | trk),
        .scrub_dir(trk ? ~o_trk[2] : freeze ? o_scr[19] : o_dp[1]),
        .scrub_tier(trk ? o_trk[1:0] : freeze ? o_scr[21:20] : 2'd0),
        .display_edge(disp), .stop_on(lv[0]), .aspct_evt(asp), .aspct_analog(asp_an), .aspct_val(asp_v),
        .ab_evt(pulse[13]), .ab_state(o_dp[16:15]), .load_evt(load), .show_evt(uevt), .persist_set(pset),
        .trk_mode(tr), .ttl_mode(tt), .ttl_evt(ttl), .cur_time(p_ok ? p_time : t_live),
        .total_time(o_lin[25] ? b1 : total), .cur_pgm(n), .nr_pgm(nn),
        .aud_evt(aud), .sub_evt(sub), .aud_step_o(o_as), .sub_step_o(o_ss), .angle_evt(ang), .chap_evt(chap),
        .css_warn(lv[3]), .img_warn(lv[4]), .aud_warn(lv[5]), .busy_warn(lv[1]), .vts_evt(vts), .vts_no(vtsn),
        .prot_evt(prot), .prot_hold(lv[2]), .prot_no(prot_no), .link_evt(link), .link_pgcn(pgcn),
        .seek_evt(pulse[4]), .seek_fwd(o_dp[1]), .seek_min(o_dp[10:4]), .seek_sec(o_dp[13:11]),
        .aud_no({1'b0, a_log} + 4'd1), .aud_cnt(a_cnt), .aud_lang(a_lang), .sub_enabled(sub_en),
        .sub_no({1'b0, s_sel} + 6'd1), .sub_cnt(s_cnt), .sub_lang(s_lang), .ang_no(g_no), .ang_cnt(g_cnt),
        .hud_on(o_on), .hud_r(o_r), .hud_g(o_g), .hud_b(o_b), .hud_alpha(o_al));

    // ---- the running checks ----
    integer cyc = 0, m_s = 0, m_p = 0, w_s = 0, w_p = 0, ci, t_drop = -1000000, t_want = -1000000;
    integer m_c [0:63];  integer w_c = 0, n_os = 0, n_fs = 0, n_oa = 0, n_fa = 0;
    reg  [5:0] lv_q = 0;
    reg f_s = 0, f_p = 0, f_st = 0, f_po = 0, f_step = 0, f_draw = 0, f_ioerr = 0;
    initial for (ci = 0; ci < 64; ci = ci + 1) m_c[ci] = 0;
    wire dropping = cyc - t_drop < POP + 2 * LAG;
    function automatic [6:0] nrm(input [6:0] g); nrm = (g[5:0] == 6'd14 || g[5:0] == 6'd63) ? {1'b0, g[5:0]} : g; endfunction
    `include "fw_pass.svh"
    reg  [6:0] oc, fc;  reg chk;
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        lv_q <= lv;
        if (lv_q & ~lv) t_drop <= cyc;
        if (want != 0) t_want <= cyc;
        m_s <= (oracle.vis !== dut.stat_vis) ? m_s + 1 : 0;
        m_p <= (oracle.pop_vis !== dut.pop_vis && !dropping) ? m_p + 1 : 0;
        if (m_s > w_s) w_s <= m_s;
        if (m_p > w_p) w_p <= m_p;
        for (ci = 0; ci < 64; ci = ci + 1) begin
            oc = nrm(oracle.plane[ci]); fc = nrm(dut.plane[ci]);
            chk = ci < 32 ? oracle.vis && dut.stat_vis && !(ci >= 6 && ci <= 12 && cyc - t_want < TLAG)
                          : oracle.pop_vis && dut.pop_vis && !dropping;
            m_c[ci] <= (chk && oc !== fc) ? m_c[ci] + 1 : 0;
            if (m_c[ci] > w_c) w_c <= m_c[ci];
            if (m_c[ci] > TLAG && !(ci < 32 ? f_st : f_po)) begin
                if (ci < 32) f_st = 1; else f_po = 1;
                $display("fw_hud_tb: [%s] cycle %0d cell %0d: oracle %h, firmware %h (type %0d)", ci < 32 ? "stat" : "pop",
                         cyc, ci % 32, oc, fc, oracle.pop_type);
            end
        end
        if (o_as === 1'b1) n_oa <= n_oa + 1;
        if (o_ss === 1'b1) n_os <= n_os + 1;
        if (pulse[14] === 1'b1) n_fa <= n_fa + 1;
        if (pulse[15] === 1'b1) n_fs <= n_fs + 1;
        if (m_s > LAG && !f_s) begin f_s = 1;
            $display("fw_hud_tb: [svis] cycle %0d: oracle %b, firmware %b", cyc, oracle.vis, dut.stat_vis); end
        if (m_p > LAG && !f_p) begin f_p = 1;
            $display("fw_hud_tb: [pvis] cycle %0d: oracle %b (type %0d), firmware %b", cyc, oracle.pop_vis, oracle.pop_type, dut.pop_vis); end
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_hud_tb: [ioerr] unmapped access"); end
    end

    // ---- the pixels ----
    integer n_px = 0, n_on = 0, n_scan = 0;
    task automatic scan();
        integer x, y, x0, w;
        begin
            w = act_w >= 544 ? 512 : 256; x0 = (act_w - w) / 2;
            for (y = act_h - 113; y <= act_h - 31; y++)
                if ((y < act_h - 78 || y > act_h - 67) && (y[0] || y < act_h - 110))   // both rows, every glyph line once
                for (x = x0 - 8; x < x0 + w + 8; x++) begin
                    @(negedge clk);
                    if ({f_on, f_rgb, f_a} !== {o_on, o_r, o_g, o_b, o_al}) begin
                        if (!f_draw) $display("fw_hud_tb: [draw] cycle %0d x %0d y %0d (box %0d): oracle %b %h %0d, firmware %b %h %0d",
                                              cyc, x, y, x0, o_on, {o_r, o_g, o_b}, o_al, f_on, f_rgb, f_a);
                        f_draw = 1;
                    end
                    n_px++; if (o_on === 1'b1) n_on++;
                    h_pos = x[11:0]; v_pos = y[11:0];
                end
            n_scan++;
        end
    endtask

    // ---- the script ----
    integer seed = 32'h0b42 + SEED * 7919, s, k, i, m;
    integer c_ty [0:15];  integer c_scr = 0, c_dp = 0, c_trk = 0, c_ab = 0, c_lin = 0, c_menu = 0, c_pau = 0, c_dis = 0, c_dbg = 0, c_nar = 0, c_multi = 0;
    initial for (i = 0; i < 16; i++) c_ty[i] = 0;
    reg [3:0] ty_q = 0;  reg pv_q = 0;
    always @(posedge clk) if (!rst) begin
        ty_q <= oracle.pop_type; pv_q <= oracle.pop_vis;
        if (oracle.pop_vis && (!pv_q || oracle.pop_type != ty_q)) c_ty[oracle.pop_type]++;
    end
    task automatic wait_c(input integer c); repeat (c) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi_);
        rnd = lo + $unsigned($random(seed)) % (hi_ - lo + 1);
    endfunction
    function automatic [31:0] bcdt();                       // h:mm:ss, frames in the low byte
        bcdt = {4'd0, 4'(rnd(0, 9)), 4'(rnd(0, 5)), 4'(rnd(0, 9)), 4'(rnd(0, 5)), 4'(rnd(0, 9)), 8'(rnd(0, 255))};
    endfunction
    function automatic [15:0] lng();
        case (rnd(0, 4)) 0: lng = 0; 1: lng = "En"; 2: lng = {8'(rnd(65, 90)), 8'(rnd(97, 122))}; 3: lng = 16'($random(seed));
            default: lng = {8'(rnd(0, 1) ? 64 : 91), 8'(rnd(0, 1) ? 96 : 123)}; endcase      // just outside A-Z, a-z
    endfunction
    // not within LAG of the slot's expiry: whether a press then finds the popup up depends on the pass
    task automatic clear_edge(); if (oracle.pop_tmr != 0 && oracle.pop_tmr < 36000) wait_c(LAG); endtask
    task automatic press_as(input integer which);
        begin clear_edge(); @(negedge clk); if (which) sub = 1; else aud = 1; @(negedge clk); sub = 0; aud = 0; wait_c(25000); end
    endtask
    task automatic values();
        begin
            n = rnd(0, 4) == 0 ? 0 : rnd(1, 99); nn = rnd(0, 6) == 0 ? 0 : rnd(1, 99); vtsn = rnd(1, 99); pgcn = rnd(0, 255);
            prot_no = rnd(1, 99); a_lang = lng(); s_lang = lng(); a_log = rnd(0, 7); a_cnt = rnd(1, 8);
            s_sel = rnd(0, 31); s_cnt = rnd(1, 32); sub_en = rnd(0, 2) != 0; g_no = rnd(1, 9); g_cnt = rnd(1, 9);
            asp_an = rnd(0, 1); asp_v = rnd(0, asp_an ? 3 : 2); tr = rnd(0, 2) == 0; tt = rnd(0, 2) == 0;
            live = bcdt(); total = bcdt(); hold = rnd(0, 9) == 0;
        end
    endtask

    initial begin
        wait_c(4); rst = 0; wait_c(LAG);
        values(); wait_c(LAG);
        scan();
        if ($test$plusargs("xrun")) begin                  // Icarus: X checks only, one short set
            @(negedge clk); pause = 1; show = 1; aud = 1; @(negedge clk); show = 0; aud = 0; wait_c(2 * LAG); scan();   // the line held by the pause, the popup gone on both sides
        end
        else begin                                         // a Frame Step's pause: no line until Display asks for one
            @(negedge clk); pause = 1; seed_b1 = 0; show = 1; @(negedge clk); show = 0; wait_c(2 * LAG);
            @(negedge clk); disp = 1; @(negedge clk); disp = 0; wait_c(2 * LAG);
            @(negedge clk); pause = 0; seed_b1 = 1; wait_c(LAG);
        end
        for (s = 0; s < NSTEP; s++) begin
            k = rnd(0, 99);
            if (k < 26) begin                               // one to three popup events in one cycle
                m = 1 << rnd(0, 8); if (rnd(0, 3) == 0) begin m = m | 1 << rnd(0, 8) | 1 << rnd(0, 8); c_multi++; end
                if (m[1] || m[2]) clear_edge();
                @(negedge clk); {asp, vts, ttl, prot, chap, ang, sub, aud, link} = m[8:0];
                @(negedge clk); {asp, vts, ttl, prot, chap, ang, sub, aud, link} = 9'd0;
            end
            else if (k < 36) begin i = rnd(0, 1); press_as(i); press_as(rnd(0, 3) ? i : 1 - i); if (rnd(0, 1)) begin values(); press_as(i); end end
            else if (k < 44) begin @(negedge clk); disp = 1; @(negedge clk); disp = 0; c_dis++; end
            else if (k < 52) begin @(negedge clk); pause = ~pause; if (pause) begin seed_b1 = rnd(0, 1); show = 1; end c_pau++; @(negedge clk); show = 0;
                                   // Display while paused moves the pause's latch, not the playing toggle
                                   if (pause && rnd(0, 1)) begin wait_c(LAG); @(negedge clk); disp = 1; @(negedge clk); disp = 0; c_dis++;
                                                                 wait_c(LAG); @(negedge clk); pause = 0; end end
            else if (k < 56) begin menu = ~menu; c_menu++; end
            else if (k < 58) begin @(negedge clk); load = 1; @(negedge clk); load = 0;
                                   if (rnd(0, 1)) begin wait_c(LAG); @(negedge clk); pset = 1; @(negedge clk); pset = 0; end end
            else if (k < 61) begin @(negedge clk); show = 1; @(negedge clk); show = 0; end
            else if (k < 63) begin dbg = ~dbg; c_dbg++; end
            else if (k < 71) begin                          // the levels: one or two, sometimes the second one later
                lv = rnd(0, 1) ? 0 : 1 << rnd(0, 5) | (rnd(0, 2) ? 0 : 1 << rnd(0, 5));
                if (lv != 0 && rnd(0, 1)) begin wait_c(TLAG + LAG); lv = lv | 1 << rnd(0, 5); end
            end
            else if (k < 77) begin
                case (rnd(0, 5)) 0: act_w = 352; 1: act_w = 480; 2: act_w = 543; 3: act_w = 544; default: act_w = 720; endcase
                case (rnd(0, 3)) 0: act_h = 480; 1: act_h = 576; 2: act_h = 240; default: act_h = 288; endcase
                if (act_w < 544) c_nar++;
            end
            else if (k < 83) begin                          // the held scrub, through its linger
                want = rnd(1, 2); c_scr++; wait_c(rnd(1, 12) * LAG); want = 0; wait_c(TLAG);
            end
            else if (k < 88) begin                          // the D-pad: one to four presses, the jump
                repeat (rnd(1, 4)) begin @(negedge clk); if (rnd(0, 3)) dp_rt = 1; else dp_lf = 1; @(negedge clk); dp_rt = 0; dp_lf = 0; wait_c(LAG + LAG / 4); end
                c_dp++; wait_c(LAG); if (rnd(0, 1)) begin @(negedge clk); dsi = 1; @(negedge clk); dsi = 0; end
            end
            else if (k < 91) begin                          // A-B: a mark needs a fresh DSI packet
                @(negedge clk); dsi = 1; @(negedge clk); dsi = 0; wait_c(LAG / 2);
                @(negedge clk); ab = 1; @(negedge clk); ab = 0; c_ab++;
            end
            else if (k < 95) begin if (rnd(0, 1)) t_ff = 1; else t_rew = 1; c_trk++; wait_c(rnd(2, 8) * LAG); t_ff = 0; t_rew = 0; end
            else begin                                      // a raw linear source: the clock is the firmware's
                lin_m = ~lin_m; cdda = lin_m && rnd(0, 1); c_lin++;
                if (lin_m) begin lin = rnd(0, 2999999); wait_c(LAG / 4); @(negedge clk); sec = 1; @(negedge clk); sec = 0; end
            end
            if (rnd(0, 2) == 0) values();
            wait_c(TLAG + 2000);
            if (n_oa !== n_fa || n_os !== n_fs) begin
                if (!f_step) $display("fw_hud_tb: [step] cycle %0d: audio %0d/%0d, subtitle %0d/%0d (oracle/firmware)", cyc, n_oa, n_fa, n_os, n_fs);
                f_step = 1;
            end
            // a still picture: not across an expiry (the slot's or the line's)
            while (oracle.pop_tmr != 0 && oracle.pop_tmr < 42000 || oracle.show_tmr != 0 && oracle.show_tmr < 42000 || dropping || bar_active) wait_c(1000);
            wait_c(TLAG);
            if (oracle.pop_tmr > 42000 || oracle.pop_tmr == 0 || lv != 0) if (oracle.show_tmr > 42000 || oracle.show_tmr == 0) if (!(lv != 0 && oracle.pop_tmr < 42000)) scan();
        end
        $display("fw_hud_tb: %0d scans, %0d pixels (%0d lit); worst lag status %0d popup %0d (bound %0d), a cell %0d (bound %0d)",
                 n_scan, n_px, n_on, w_s, w_p, LAG, w_c, TLAG);
        $display("[svis] %s",  f_s     ? "FAIL" : "PASS");
        $display("[pvis] %s",  f_p     ? "FAIL" : "PASS");
        $display("[stat] %s",  f_st    ? "FAIL" : "PASS");
        $display("[pop] %s",   f_po    ? "FAIL" : "PASS");
        $display("[step] %s",  f_step  ? "FAIL" : "PASS");
        $display("[draw] %s",  f_draw  ? "FAIL" : "PASS");
        $display("[ioerr] %s", f_ioerr ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        // the runner sums these over its seeds and holds the sums to its floors
        $write("reached: lit=%0d audstep=%0d substep=%0d scrub=%0d dpad=%0d trick=%0d ab=%0d lin=%0d menu=%0d pause=%0d disp=%0d dbg=%0d narrow=%0d multi=%0d",
                 n_on, n_oa, n_os, c_scr, c_dp, c_trk, c_ab, c_lin, c_menu, c_pau, c_dis, c_dbg, c_nar, c_multi);
        for (i = 0; i < 16; i++) $write(" t%0d=%0d", i, c_ty[i]);
        $write("\n");
        if (f_s | f_p | f_st | f_po | f_step | f_draw | f_ioerr | f_pass) $fatal(1, "fw_hud_tb: FAIL");
        $display("fw_hud_tb: PASS");
        $finish;
    end
endmodule
