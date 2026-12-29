// fw_ov_tb.sv -- the seek bar as firmware + dvd/ov_draw.sv against dvd/seek_bar.sv
// (docs/firmware_model.md 7c "the overlays").
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_ov.hex behind dvd/fw_io.sv, and its overlay window
// drives dvd/ov_draw.sv, wired as emu.sv wires them. dvd/seek_bar.sv runs beside it on the
// same inputs and is the oracle. The scrub is the firmware's own (CAP edges in), and its
// OUT_BAR_* words feed the oracle exactly as emu feeds them.
//
// ★ The oracle is handed its cell table PER PROGRAM (pmap[p] = p + 1, cellf[p] = the first
// sector of p's real cell). seek_bar indexed cells with 7 bits, so a program in cell 129..255
// was marked at another cell's start; the firmware's notches are right for all 255, and this
// states the truth through a port pair the oracle can hold it in.
// Scored with !== throughout; each arm printed as "[arm] PASS/FAIL", $fatal on any FAIL.
//   [draw]  settled: every pixel of the bar's box and a margin round it, both outputs equal
//   [vis]   the bar is up when seek_bar's is, never different for longer than LAG
//   [cols]  while up: the fill, never different for longer than CLAG; the scrub's cursor, a
//           column the oracle showed within the last CLAG
//   [chap]  the chapter cursor, shown and placed as the oracle's within LAG, once the PGC's
//           notches are built
//   [ioerr] [pass]  as every firmware bench
// Bench validity: run_fw_ov.sh sums the `reached:` counts over its seeds against floors.
`timescale 1ns/1ps
module fw_ov_tb;
    parameter FW_HEX = "dvd/fw/player_ov.hex";
    // The overlays take one small turn in a pass that has room (ov.h), so an update is a round
    // of them late: LAG is 3 ms, a sixth of a video frame. TLAG: a full set of notches.
    parameter LAG    = 80000;
    parameter CLAG   = 120000;          // a column, while the status line, a popup and a notch
                                        // set take turns of the same round
    parameter TLAG   = 2000000;
    parameter NSTEP  = 100;
    parameter SEED   = 1;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- inputs, as emu.sv has them ----
    reg         menu = 0, pause = 0, force_v = 0, cdda = 0, show = 0, pgc = 0, mount = 0;
    reg  [11:0] act_w = 720, act_h = 480;
    reg  [31:0] cur = 32'd1000, first = 0, last = 32'd100000;
    reg   [7:0] nr = 0, chap = 0;
    reg         chap_prev = 0;
    reg   [1:0] want = 0;
    reg         pm_we = 0, cf_we = 0;  reg [7:0] pm_a = 0, pm_d = 0, cf_a = 0;
    // the track table: entries all recording starts
    reg         toc = 0;  reg [3:0] toc_gen = 0;  reg [31:0] toc_t [0:15];  integer toc_n = 8;
    reg  [31:0] lin = 0;
    wire        toc_nav = toc;

    // ---- the firmware ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    wire [23:0] smap_q;  wire [7:0] smap_pn, smap_cn;
    wire [31:0] scrub_out = out_flat[7*32 +: 32];
    wire        bar_active = scrub_out[18];
    wire  [9:0] ta = out_flat[19*32 +: 10];
    reg  [31:0] toc_q;  always @(posedge clk) toc_q <= toc_t[ta[3:0]];
    wire [31:0] playhead = toc ? lin : cur;
    // the firmware's IN_T_*: emu opens the span to the disc during a skip; the disc here
    wire [37*32-1:0] in_flat = {32'd0,
        32'd0, 32'd0,                                            // 35, 34: the logo's
        {5{32'd0}},                                              // 33..29: the text's (fw_hud_tb)
        cur, 32'd0, 32'd0,                                       // 28..26
        24'd0, nr,                                               // 25 IN_OV
        lin,                                                     // 24 IN_TOC_LIN
        15'd0, 1'b1, 16'd750, toc_q,                             // 23, 22
        32'd100000,                                              // 21 IN_TOC_TOT
        9'd0, toc, 5'd0, 1'b0, toc_gen, toc, 11'(toc_n),         // 20 IN_TOC_HDR
        8'd0, smap_q,                                            // 19 IN_SMAP
        {6{32'd0}},                                              // 18..13
        32'd0,                                                   // 12 IN_LIN_CTL
        32'd5400, 32'd0,                                         // 11 IN_T_SECS, 10
        last, first, last, first,                                // 9..6
        playhead,                                                // 5 IN_CUR_RBN
        29'd0, ~toc, 1'b0, 1'b1,                                 // 4 IN_SCR_FLAGS
        smap_cn, smap_pn, 7'd0, chap_prev & ~toc_nav, chap,      // 3 IN_CHAP
        32'd0,                                                   // 2
        1'b0, 1'b1, 2'b00, cdda | toc_nav, force_v, pause, menu, act_h, act_w,   // 1 IN_OV_GEO (a B1 pause)
        32'd1};                                                  // 0 IN_SYS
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
        .ev_pulse({15'd0, pgc, show, 13'd0, mount, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(want), .io_err(io_err));
    wire smap_ovr;
    seek_map smap (.clk(clk), .rst_n(~rst), .pm_we(pm_we), .pm_waddr(pm_a), .pm_wdata(pm_d),
        .cellf_we(cf_we), .cellf_idx(cf_a), .cellf_secs(16'd0), .raddr(out_flat[15*32 +: 8]),
        .rdata(smap_q), .pm_n(smap_pn), .cell_n(smap_cn), .ovr(smap_ovr));

    reg  [11:0] h_pos = 0, v_pos = 0;
    wire        f_on, f_hon;  wire [23:0] f_rgb, f_hrgb;  wire [3:0] f_a, f_ha;
    ov_draw #(.BAR_QX_ADJ(4), .HUD_QX_ADJ(5)) dut (.clk(clk), .rst_n(~rst), .h_pos(h_pos), .v_pos(v_pos), .short_h(12'd0),
        .we(ov_we), .waddr(rw_addr[8:2]), .wdata(rw_wdata),
        .bar_on(f_on), .bar_rgb(f_rgb), .bar_alpha(f_a), .hud_on(f_hon), .hud_rgb(f_hrgb), .hud_alpha(f_ha));

    // ---- the oracle ----
    // the track's own span, worked out here from the table
    reg  [31:0] tr_s, tr_e;  integer ti;
    always @* begin
        tr_s = 0; tr_e = 32'd100000;
        for (ti = 0; ti < toc_n; ti = ti + 1)
            if (toc_t[ti] <= lin) begin tr_s = toc_t[ti]; tr_e = (ti + 1 < toc_n) ? toc_t[ti + 1] : 32'd100000; end
    end
    reg         o_pm_we = 0, o_cf_we = 0;  reg [6:0] o_a = 0;  reg [31:0] o_rbn = 0;
    wire        o_on;  wire [7:0] o_r, o_g, o_b;  wire [3:0] o_al;
    seek_bar #(.BAR_QX_ADJ(4), .POP_TICKS(27'd350000)) oracle (.clk(clk), .rst_n(~rst),
        .h_pos(h_pos), .v_pos(v_pos), .pal_mode(1'b0), .act_h_i(act_h), .act_w_i(act_w),
        .bar_active(bar_active), .base_rbn(out_flat[5*32 +: 32]), .tgt_rbn(out_flat[6*32 +: 32]),
        .first_rbn(toc ? tr_s : first), .last_rbn(toc ? (tr_e > last ? last : tr_e) : last),
        .force_show(force_v), .pause_vis(pause), .show_evt(show), .menu_active(menu),
        .cur_rbn(playhead), .pgc_loaded(pgc), .nr_pgm(nr),
        .pm_we(o_pm_we), .pm_waddr(o_a), .pm_wdata({1'b0, o_a} + 8'd1),
        .cellf_we(o_cf_we), .cellf_idx({1'b0, o_a}), .cellf_rbn(o_rbn),
        .chap_prev(chap_prev), .chap_pgm(chap), .ticks_off(cdda | toc_nav),
        .bar_on(o_on), .bar_r(o_r), .bar_g(o_g), .bar_b(o_b), .bar_alpha(o_al));

    // ---- the running checks ----
    integer cyc = 0, m_vis = 0, m_col = 0, m_chap = 0, w_vis = 0, w_col = 0;
    reg built = 0;                       // the notches of the last PGC are on screen
    reg f_vis = 0, f_cols = 0, f_chap = 0, f_draw = 0, f_ioerr = 0;
    wire up = oracle.vis && dut.bar_vis;
    wire chcur = up && !bar_active;
    `include "fw_pass.svh"
    // The scrub's cursor moves all through a hold, so it is held to "a column the oracle showed
    // within the last CLAG", not to "equal at some point within CLAG" (which a cursor one column
    // behind a moving target may never be).
    reg  [9:0] ch_v [0:15];  integer ch_t [0:15];  integer ci, cp = 0;  reg cur_ok;
    initial for (ci = 0; ci < 16; ci = ci + 1) begin ch_v[ci] = 10'h3ff; ch_t[ci] = -1000000; end
    always @(posedge clk) if (!rst) begin
        if (oracle.cur_px !== ch_v[cp]) begin
            ch_t[cp] = cyc;                              // the old one ended now
            cp = (cp + 1) % 16; ch_v[cp] = oracle.cur_px;
        end
        cur_ok = (dut.curs_px === oracle.cur_px);
        for (ci = 0; ci < 16; ci = ci + 1)
            if (ci != cp && ch_v[ci] === dut.curs_px && cyc - ch_t[ci] <= CLAG) cur_ok = 1;
    end
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        m_vis <= (oracle.vis !== dut.bar_vis) ? m_vis + 1 : 0;
        m_col <= (up && (oracle.fill_px !== dut.fill_px ||
                  (bar_active && (dut.curs !== 1'b1 || cur_ok !== 1'b1)))) ? m_col + 1 : 0;
        if (pgc) built <= 0;
        m_chap <= (built && chcur && (oracle.curs_q !== dut.curs ||
                   (oracle.curs_q && oracle.curc_q !== dut.curs_px))) ? m_chap + 1 : 0;
        if (m_vis > w_vis) w_vis <= m_vis;
        if (m_col > w_col) w_col <= m_col;
        if (m_vis > LAG && !f_vis) begin f_vis = 1;
            $display("fw_ov_tb: [vis] cycle %0d: oracle %b, firmware %b", cyc, oracle.vis, dut.bar_vis); end
        if (m_col > CLAG && !f_cols) begin f_cols = 1;
            $display("fw_ov_tb: [cols] cycle %0d: fill %0d/%0d cursor %0d/%0d (%b)", cyc, oracle.fill_px, dut.fill_px, oracle.cur_px, dut.curs_px, dut.curs); end
        if (m_chap > LAG && !f_chap) begin f_chap = 1;
            $display("fw_ov_tb: [chap] cycle %0d: cursor %b@%0d, firmware %b@%0d", cyc, oracle.curs_q, oracle.curc_q, dut.curs, dut.curs_px); end
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_ov_tb: [ioerr] unmapped access"); end
        if (smap_ovr !== 1'b0) $fatal(1, "fw_ov_tb: bench invalid -- seek_map overrun");
    end

    // ---- the pixels ----
    integer n_px = 0, n_on = 0, n_scan = 0;
    task automatic scan();
        integer x, y, y0, x0;
        begin
            y0 = act_h - 78; x0 = (act_w - (act_w >= 544 ? 512 : 256)) / 2;
            for (y = y0 - 1; y <= y0 + 10; y++)
                if (y < y0 + 2 || y > y0 + 3 && y < y0 + 6 || y > y0 + 8)   // each kind of row
                for (x = x0 - 10; x < x0 + (act_w >= 544 ? 512 : 256) + 6; x++) begin
                    @(negedge clk);
                    if ({f_on, f_rgb, f_a} !== {o_on, o_r, o_g, o_b, o_al} || f_hon !== 1'b0) begin
                        if (!f_draw) $display("fw_ov_tb: [draw] cycle %0d x %0d y %0d (box %0d,%0d): oracle %b %h %0d, firmware %b %h %0d",
                                              cyc, x, y, x0, y0, o_on, {o_r, o_g, o_b}, o_al, f_on, f_rgb, f_a);
                        f_draw = 1;
                    end
                    n_px++; if (o_on === 1'b1) n_on++;
                    h_pos = x[11:0]; v_pos = y[11:0];
                end
            n_scan++;
        end
    endtask

    // ---- the script ----
    integer seed = 32'h0b42 + SEED * 7919, s, k, i, c, hi_cell = 0;
    integer c_scr = 0, c_toc = 0, c_chap = 0, c_menu = 0, c_pop = 0, c_nar = 0, c_pgc = 0, c_zero = 0;
    integer cells [0:255];
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi_);
        rnd = lo + $unsigned($random(seed)) % (hi_ - lo + 1);
    endfunction
    task automatic load_pgc(input integer np, input integer nc);
        reg [31:0] v;
        begin
            first = rnd(0, 5000); last = first + (rnd(0, 9) == 0 ? rnd(0, 3) : rnd(400, 4000000));
            for (i = 0; i < nc; i++) begin
                v = (rnd(0, 19) == 0) ? last + 5 : first + $unsigned($random(seed)) % (last - first + 1);
                cells[i] = v;
                xm_img[20480 + i] = v; xm_tv = 0;          // rd_walk.h's xd_cfirst store
                @(negedge clk); cf_we = 1; cf_a = i; @(negedge clk); cf_we = 0;
            end
            for (i = 0; i < np; i++) begin
                c = rnd(0, 30) == 0 ? 0 : rnd(1, nc);
                if (c > 128 && i < 100) hi_cell++;
                @(negedge clk); pm_we = 1; pm_a = i; pm_d = c;
                o_a = i; o_pm_we = 1; o_cf_we = 1; o_rbn = cells[c == 0 ? 0 : c - 1];
                @(negedge clk); pm_we = 0; o_pm_we = 0; o_cf_we = 0;
            end
            nr = np;
            cur = first + rnd(0, last - first);
            @(negedge clk); pgc = 1; @(negedge clk); pgc = 0;
            c_pgc++; if (np == 0) c_zero++;
            if (np != 0) begin                             // until its last notch word
                i = 0;
                while (!(ov_we && rw_addr[8:2] == 7'h5f) && i < TLAG) begin @(posedge clk); i++; end
            end
            wait_c(LAG);
            built = 1;
        end
    endtask

    initial begin
        for (i = 0; i < 16; i++) toc_t[i] = i * 12000;
        wait_c(4); rst = 0; wait_c(LAG);
        scan();                                            // hidden
        if ($test$plusargs("xrun")) begin                  // Icarus: X checks only, one short set
            load_pgc(3, 4); pause = 1; wait_c(LAG); scan();
        end else begin
            load_pgc(12, 14);
            pause = 1; wait_c(LAG); scan();
            load_pgc(127, 255); scan();                    // the most, and cells past 128
        end
        for (s = 0; s < NSTEP; s++) begin
            k = rnd(0, 99);
            if (k < 22)      cur = (rnd(0, 7) == 0) ? rnd(0, 6000000) : first + rnd(0, last - first);
            else if (k < 34) begin @(negedge clk); show = 1; @(negedge clk); show = 0; c_pop++;
                                   if (rnd(0, 1)) wait_c(350000); end
            else if (k < 40) pause = ~pause;
            else if (k < 44) force_v = ~force_v;
            else if (k < 48) begin menu = ~menu; c_menu++; end
            else if (k < 56) begin
                case (rnd(0, 6)) 0: act_w = 352; 1: act_w = 480; 2: act_w = 543; 3: act_w = 544; 4: act_w = 640; default: act_w = 720; endcase
                case (rnd(0, 3)) 0: act_h = 480; 1: act_h = 576; 2: act_h = 240; default: act_h = 288; endcase
                if (act_w < 544) c_nar++;
            end
            else if (k < 66) begin chap_prev = 1; chap = rnd(0, nr + 2); c_chap++; end
            else if (k < 70) chap_prev = 0;
            else if (k < 80) load_pgc(rnd(0, 5) == 0 ? 0 : rnd(0, 5) == 0 ? rnd(41, 127) : rnd(1, 40), rnd(1, 255));
            else if (k < 90) begin                         // a held scrub, let go or not
                if (want == 0) begin want = rnd(1, 2); c_scr++; end
                else begin want = 0; wait_c(LAG); if (oracle.vis && bar_active) scan(); end    // its linger: a still cursor
                wait_c(rnd(0, 2) * LAG);
            end
            else if (k < 94) cdda = ~cdda;
            else begin
                if (want != 0 || bar_active) ; else if (!toc) begin toc_gen = toc_gen + 1; lin = rnd(0, 99999); c_toc++; end
                if (want == 0 && !bar_active) toc = ~toc;
                wait_c(2 * LAG);
            end
            if (toc && want == 0 && !bar_active) lin = rnd(0, 99999);   // frozen during a scrub
            wait_c(2 * LAG);
            if (toc) wait_c(LAG);
            // the scan needs a still picture: not across the popup's own end, nor a live scrub
            if (want == 0 && !bar_active) begin
                if (oracle.pop_tmr <= 27'd12000) wait_c(12000 + LAG);
                scan();
            end
        end
        if (!$test$plusargs("xrun")) begin want = 0; wait_c(20 * LAG); end
        $display("fw_ov_tb: %0d scans, %0d pixels (%0d lit); worst lag vis %0d cols %0d (bounds %0d, %0d)", n_scan, n_px, n_on, w_vis, w_col, LAG, CLAG);
        $display("fw_ov_tb: PGCs %0d (%0d with no chapters), programs past cell 128 %0d, scrubs %0d, chapter cursors %0d, popups %0d, menus %0d, narrow %0d, tracks %0d",
                 c_pgc, c_zero, hi_cell, c_scr, c_chap, c_pop, c_menu, c_nar, c_toc);
        $display("[draw] %s",  f_draw  ? "FAIL" : "PASS");
        $display("[vis] %s",   f_vis   ? "FAIL" : "PASS");
        $display("[cols] %s",  f_cols  ? "FAIL" : "PASS");
        $display("[chap] %s",  f_chap  ? "FAIL" : "PASS");
        $display("[ioerr] %s", f_ioerr ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_draw | f_vis | f_cols | f_chap | f_ioerr | f_pass) $fatal(1, "fw_ov_tb: FAIL");
        // the runner sums these over its seeds and holds the sums to its floors
        $display("reached: lit=%0d hicell=%0d scrub=%0d chap=%0d pop=%0d menu=%0d narrow=%0d track=%0d pgc=%0d nochap=%0d",
                 n_on, hi_cell, c_scr, c_chap, c_pop, c_menu, c_nar, c_toc, c_pgc, c_zero);
        $display("fw_ov_tb: PASS");
        $finish;
    end
endmodule
