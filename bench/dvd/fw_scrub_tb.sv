// fw_scrub_tb.sv -- the player firmware's hold-to-seek against dvd/scrub_ctrl.sv.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_b1000.hex (every scrub time constant / 1000)
// behind dvd/fw_io.sv; dvd/scrub_ctrl.sv runs beside it with the same constants / 1000
// on the same inputs, and is the oracle. Its rate, live time and live_ok come from a
// dvd/lin_rate.sv wired as emu.sv wired the two (a linear title runs on a host rate, a
// 1 Hz tick refreshes the clock after each new title), because the firmware takes them
// from its own lin_rate the same way. Random gestures: holds of every tier, taps
// shorter than a tick, direction flips, leaving the title mid-hold, D-pad jumps,
// titles with span 1, program order != physical order, playheads outside the
// program, linear rates, title_secs 0 and odd buckets, live_ok / tm_title off.
// Scored with !== throughout; each arm printed as "[arm] PASS/FAIL", $fatal on any FAIL.
//   [seek]    every seek the RTL issues, the firmware issues: the same target, the same
//             TIME qualifier and the same time target on tgt_secs at the pulse (so the
//             firmware writes its OUT words before the strobe), in the same order,
//             within LAG cycles; none extra
//   [outputs] bar_active, bar_base_rbn, bar_tgt_rbn, tgt_secs, tgt_secs_ok, hud_tier,
//             hud_dir: at every cycle the firmware's value is one the RTL held within the
//             last LAG cycles (the firmware may be late, never different)
//   [bcd]     the third clock slot shows the held scrub's target while it is valid,
//             else lin_rate's preview (an RTL secs_bcd on the RTL's own outputs is the oracle)
//   [ack]     every jump event is acknowledged (PULSE_JUMP_ACK) exactly once, within LAG
//             cycles, taken or refused, and a jump the RTL took (it seeks two clocks after
//             the fire) has its seek pulse IN THE ACK'S CYCLE, a refused one none: emu's
//             D-pad time-seek window (dpad_tm_v) closes on the ack, so a seek after it would
//             lose its time. emu also holds the audio-CD disc-span window until it
//   [ioerr]   the firmware never touches an address outside fw_io's map
// Bench validity (a $fatal, not an arm): no CAP overrun -- edges are spaced so each
// is stamped exactly, which is what makes the values comparable bit for bit.
// ⚠ Not covered here: a hold shorter than one tick (no seek). At this time scale a tick
// (1,620 cycles) is shorter than one firmware pass, so such a tap would overrun the
// capture; scrub_ctrl_tb covers the rule in RTL. At the real scale a tick is 60 ms and a
// pass ~100 us, so a real button can't produce an overrun.
`timescale 1ns/1ps
module fw_scrub_tb;
    `include "fw_bcd.svh"
    parameter FW_HEX = "dvd/fw/player_b1000.hex";
    parameter LAG    = 10800;           // cycles: 2 x the pass budget (fw_pass.svh)
    parameter NGEST  = 40;
    localparam S = 1000;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg        held_right = 0, held_left = 0, in_title = 1;
    reg [31:0] cur_rbn = 100000, t_first = 0, t_last = 1000000, t_start = 0, t_end = 1000000;
    reg [16:0] seek_live = 1000;  reg tm_title = 1;
    reg [15:0] title_secs = 7200;  reg lin_ok = 0, en_l = 0, tick = 0;  reg [15:0] host_l = 0;
    reg        jump_fire = 0, jump_dir = 0;  reg [31:0] jump_base = 0, jump_off = 0;

    // ---- the oracle ----
    wire        r_pulse, r_tm, r_tok, r_hold, r_bar, r_dir;
    wire [23:0] lr_b10;  wire lr_ok, lr_pok, lr_tok;  wire [16:0] lr_cur, lr_tot, lr_prev;
    wire [31:0] r_tgt;
    lin_rate oracle_lin (.clk(clk), .rst_n(~rst), .en(en_l), .raw_mode(1'b0), .cdda_mode(1'b0),
        .cdda_fs(2'd0), .host_blk10(host_l), .mount(1'b0), .flush(1'b0), .sec_tick(tick),
        .vid_pts(33'd0), .vid_pts_valid(1'b0), .lin_blk(cur_rbn), .total_blk(t_last + 32'd1),
        .prev_rbn(r_tgt), .prev_req(r_bar), .blk10(lr_b10), .blk10_ok(lr_ok),
        .cur_secs(lr_cur), .total_secs(lr_tot), .prev_secs(lr_prev), .prev_ok(lr_pok),
        .time_ok(lr_tok));
    // the DVD playhead reaches the firmware as packed BCD (IN_LIVE_BCD = whole_eltm_w, which
    // saturates at 9:59:59) and is decoded there: the oracle takes the same clamp
    wire [16:0] live_clamp = seek_live > 17'd35999 ? 17'd35999 : seek_live;
    wire [16:0] live_secs = lr_tok ? lr_cur : live_clamp;    // emu's old scrub_live_secs
    function automatic [31:0] to_bcd(input [16:0] s);
        integer t, h, a, b, c;
        begin
            t = s; if (t > 35999) t = 35999;
            h = t / 3600; t = t % 3600; a = t / 600; t = t % 600; b = t / 60; t = t % 60;
            c = t / 10; t = t % 10;
            to_bcd = {4'd0, h[3:0], a[3:0], b[3:0], c[3:0], t[3:0], 8'h00};
        end
    endfunction
    wire        live_ok   = lr_tok | tm_title;              //            scrub_live_ok
    wire [31:0] r_seek, r_base;  wire [16:0] r_tsecs;  wire [1:0] r_tier;
    scrub_ctrl #(.T1(54_000_000/S), .T2(121_500_000/S), .T3(216_000_000/S),
                 .TICK(1_620_000/S), .LINGER(40_000_000/S)) oracle (
        .clk(clk), .rst_n(~rst), .held_right(held_right), .held_left(held_left),
        .in_title(in_title), .cur_rbn(cur_rbn), .live_secs(live_secs), .live_ok(live_ok),
        .tm_title(tm_title), .title_first_rbn(t_first), .title_last_rbn(t_last),
        .title_start_rbn(t_start), .title_end_rbn(t_end), .title_secs(title_secs),
        .lin_blk10(lr_b10), .lin_rate_ok(en_l & lr_ok), .jump_fire(jump_fire),
        .jump_dir(jump_dir), .jump_base(jump_base), .jump_off(jump_off),
        .seek_rbn_pulse(r_pulse), .seek_rbn(r_seek), .seek_tm_req(r_tm),
        .tgt_secs(r_tsecs), .tgt_secs_ok(r_tok), .hold_freeze(r_hold),
        .bar_active(r_bar), .bar_base_rbn(r_base), .bar_tgt_rbn(r_tgt),
        .hud_tier(r_tier), .hud_dir(r_dir));
    wire [31:0] rb0, rb1, rb2, rb3;
    secs_bcd oracle_bcd (.clk(clk), .rst_n(~rst), .secs0(lr_cur), .secs1(lr_tot),
        .secs2(r_tok ? r_tsecs : lr_prev), .secs3(17'd0),
        .bcd0(rb0), .bcd1(rb1), .bcd2(rb2), .bcd3(rb3));

    // ---- the firmware (emu.sv's wiring, io.h's slots) ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    wire want_fwd = in_title & held_right & ~held_left;
    wire want_bwd = in_title & held_left & ~held_right;
    wire [31:0] f_tgt;  wire [31:0] f_scr;
    wire [31:0] lin_ctl = {10'd0, f_scr[18] /* bar_active */, 2'd0, 1'b0, 1'b0, en_l, host_l};
    wire [29*32-1:0] in_flat = {
        {4{32'd0}} /* 28..25: trick play idle (IN_TRICK 0), 25 unused */,
        cur_rbn /* 24 IN_TOC_LIN: lin_rate's lin_blk */,
        {4{32'd0}} /* 23..20: the track table (IN_TOC_HDR 0: no table, TOC_H_NAV 0) */,
        32'd0 /* IN_SMAP */, {4{32'd0}} /* the D-pad's DSI slots */, jump_off, jump_base, lin_ctl,
        {16'd0, title_secs}, to_bcd(seek_live) /* IN_LIVE_BCD */,
        t_end, t_start, t_last, t_first, cur_rbn,
        {27'd0, jump_dir, 1'b0, tm_title, 1'b0, in_title},
        32'd0 /* IN_CHAP: no chapter preview */, f_tgt /* prev_rbn */, 32'd0, 32'd0 /* 1, 0 unused */};
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    // The reader window as emu.sv has it (RW_EN=1), with no reader: every access is
    // answered at once with 0, so JOB reads "no job" and rd_pass does nothing.
    wire io_rw_stb;
    wire io_vw_stb, io_hw_stb;
    fw_io #(.NIN(37), .NOUT(23), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(), .rw_addr(), .rw_wdata(), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),   // the VM: claimed, idle
        .hw_stb(io_hw_stb), .hw_ack(io_hw_stb), .hw_rdata(32'h8000_0000),   // the HLI window: the same
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat({{8{32'd0}} /* 36..29: the status line's and the logo's */, in_flat}),
        .out_flat(out_flat), .ev_pulse({17'd0 /* the overlays' */, 10'd0, jump_fire, tick, 3'b000}), .pulse_out(pulse),
        .ev_dat({cur_rbn, 64'd0}), .cap_in({want_bwd, want_fwd}), .io_err(io_err));
    wire [31:0] f_seek = out_flat[4*32 +: 32], f_base = out_flat[5*32 +: 32], f_bcd2 = sec_bcd(out_flat[2*32 +: 32]);
    assign f_tgt = out_flat[6*32 +: 32];  assign f_scr = out_flat[7*32 +: 32];

    // ---- [seek]: the two seek streams, in order ----
    reg [49:0] rq [0:255];  integer rq_n = 0, fq_n = 0;  reg [31:0] rq_t [0:255];
    reg f_seek_fail = 0, f_out_fail = 0, f_bcd_fail = 0, f_ioerr = 0, f_ack = 0;
    integer n_fire = 0, n_ack = 0, fire_t = 0;  reg took [0:255];  integer n_took = 0;
    integer cyc = 0, worst_seek = 0;
    `include "fw_pass.svh"
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (r_pulse) begin rq[rq_n] <= {r_tsecs, r_tm, r_seek}; rq_t[rq_n] <= cyc; rq_n <= rq_n + 1; end
        if (jump_fire) begin
            if (n_ack != n_fire && !f_ack) begin $display("fw_scrub_tb: [ack] a jump before the last was acked"); f_ack = 1; end
            n_fire <= n_fire + 1; fire_t <= cyc; took[n_fire % 256] = 0;
        end
        if (r_pulse && n_fire > 0 && cyc - fire_t <= 4) begin took[(n_fire - 1) % 256] = 1; n_took <= n_took + 1; end
        if (pulse[2]) begin
            if (n_ack + 1 != n_fire && !f_ack) begin
                $display("fw_scrub_tb: [ack] ack #%0d for %0d jumps", n_ack + 1, n_fire); f_ack = 1;
            end
            if (pulse[0] !== took[n_ack % 256] && !f_ack) begin
                $display("fw_scrub_tb: [ack] jump #%0d: seek pulse %b in its ack's cycle, the RTL %s it",
                         n_ack, pulse[0], took[n_ack % 256] ? "took" : "refused"); f_ack = 1;
            end
            n_ack <= n_ack + 1;
        end
        if (n_ack != n_fire && cyc - fire_t > LAG && !f_ack) begin
            $display("fw_scrub_tb: [ack] jump #%0d not acked within %0d cycles", n_fire, LAG); f_ack = 1;
        end
        if (pulse[1:0] !== 2'b00) begin
            if (pulse[0] !== 1'b1 || fq_n >= rq_n || {pulse[1], f_seek} !== rq[fq_n][32:0] ||
                (pulse[1] && f_scr[16:0] !== rq[fq_n][49:33])) begin
                if (!f_seek_fail)
                    $display("fw_scrub_tb: [seek] firmware seek #%0d {tm %b, %08x, t %0d} pulse %b vs RTL #%0d of %0d {tm %b, %08x, t %0d}",
                             fq_n, pulse[1], f_seek, f_scr[16:0], pulse, fq_n, rq_n, rq[fq_n][32], rq[fq_n][31:0], rq[fq_n][49:33]);
                f_seek_fail = 1;
            end else if (cyc - rq_t[fq_n] > worst_seek) worst_seek = cyc - rq_t[fq_n];
            fq_n <= fq_n + 1;
        end
        if (fq_n < rq_n && cyc - rq_t[fq_n] > LAG) begin
            if (!f_seek_fail) $display("fw_scrub_tb: [seek] RTL seek #%0d {tm %b, %08x} not matched within %0d cycles",
                                       fq_n, rq[fq_n][32], rq[fq_n][31:0], LAG);
            f_seek_fail = 1;
        end
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_scrub_tb: [ioerr] unmapped access"); end
        if (io.cap_ovr) $fatal(1, "fw_scrub_tb: bench invalid -- two want edges inside one firmware pass");
        if (io.ev_ovr !== 32'd0) $fatal(1, "fw_scrub_tb: bench invalid -- event overrun %b", io.ev_ovr);
    end

    // ---- [outputs] / [bcd]: the firmware's value is one the RTL held in the last LAG cycles
    localparam NO = 8;  // 0 bar_active 1 base 2 tgt 3 tsecs 4 tok 5 tier 6 dir 7 bcd2
    wire [31:0] rv [0:NO-1], fv [0:NO-1];
    assign rv[0] = {31'd0, r_bar};  assign fv[0] = {31'd0, f_scr[18]};
    assign rv[1] = r_base;          assign fv[1] = f_base;
    assign rv[2] = r_tgt;           assign fv[2] = f_tgt;
    assign rv[3] = {15'd0, r_tsecs}; assign fv[3] = {15'd0, f_scr[16:0]};
    assign rv[4] = {31'd0, r_tok};  assign fv[4] = {31'd0, f_scr[17]};
    assign rv[5] = {30'd0, r_tier}; assign fv[5] = {30'd0, f_scr[21:20]};
    assign rv[6] = {31'd0, r_dir};  assign fv[6] = {31'd0, f_scr[19]};
    assign rv[7] = rb2;             assign fv[7] = f_bcd2;
    // Per output: a ring of the last 32 RTL values and the cycle each one ended (0 = still
    // live). "The firmware's value is one the RTL held within the last LAG cycles" is two
    // checks: when the firmware's value CHANGES it must be in the ring (live, or ended
    // <= LAG ago), and that entry is remembered; every cycle, the remembered entry may
    // not have ended more than LAG cycles ago (so it never sticks on an old value). An
    // output that changes every tick is always a pass behind, and passes: comparing
    // firmware == RTL directly would not. Changes are where the ring is scanned; a
    // per-cycle scan of every ring made the bench ten times slower.
    reg [31:0] hv [0:NO-1][0:31];  integer hend [0:NO-1][0:31];  integer hp [0:NO-1];
    reg [31:0] rprev [0:NO-1], fprev [0:NO-1];  integer fidx [0:NO-1];
    integer o, i, j;  reg bad;
    initial for (o = 0; o < NO; o++) begin
        hp[o] = 0; rprev[o] = 0; fprev[o] = 0; fidx[o] = 0;
        for (i = 0; i < 32; i++) begin hv[o][i] = 32'hx; hend[o][i] = -1; end
        hv[o][0] = 0; hend[o][0] = 0;
    end
    always @(posedge clk) if (!rst) for (o = 0; o < NO; o++) begin
        if (rv[o] !== rprev[o]) begin
            hend[o][hp[o]] = cyc; hp[o] = (hp[o] + 1) % 32;
            hv[o][hp[o]] = rv[o]; hend[o][hp[o]] = 0; rprev[o] = rv[o];
        end
        bad = 0;
        if (fv[o] !== fprev[o]) begin             // newest matching entry, newest first
            fidx[o] = -1;
            for (i = 0; i < 32; i++) begin
                j = (hp[o] - i + 32) % 32;
                if (fidx[o] < 0 && hv[o][j] === fv[o] && hend[o][j] >= 0 &&
                    (hend[o][j] == 0 || cyc - hend[o][j] <= LAG)) fidx[o] = j;
            end
            if (fidx[o] < 0) begin bad = 1; fidx[o] = hp[o]; end
            fprev[o] = fv[o];
        end else if (fv[o] === rv[o]) begin
            fidx[o] = hp[o];                      // equal to the live value: follow it
        end else if (hv[o][fidx[o]] !== fv[o] ||
                     (hend[o][fidx[o]] != 0 && cyc - hend[o][fidx[o]] > LAG)) begin
            bad = 1;                              // stuck on a value the RTL left > LAG ago
            fprev[o] = 32'hx;                     // re-resolve (and report once) next cycle
        end
        if (bad) begin
            if (o == 7) begin
                if (!f_bcd_fail) $display("fw_scrub_tb: [bcd] cycle %0d: firmware %08x, RTL %08x", cyc, fv[o], rv[o]);
                f_bcd_fail = 1;
            end else begin
                if (!f_out_fail) $display("fw_scrub_tb: [outputs] cycle %0d output %0d: firmware %08x, RTL %08x",
                                          cyc, o, fv[o], rv[o]);
                f_out_fail = 1;
            end
        end
    end

    // ---- the gestures ----
    integer seed = 32'h5c2b;
    integer g, kind, d;
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction
    task automatic tick_now();
        begin @(negedge clk); tick = 1; @(negedge clk); tick = 0; wait_c(LAG + 2000); end
    endtask
    task automatic new_title();
        integer k;
        begin
            k = rnd(0, 9);
            t_first = rnd(0, 3) == 0 ? 0 : rnd(1000, 2_000_000);
            t_last  = (k == 0) ? t_first - rnd(0, 10) : t_first + rnd(2000, 3_000_000);  // span 1 too
            // program order != physical order now and then (docs/dvd_nav.md 2f)
            t_start = (k == 1) ? t_first + (t_last - t_first) / 2 : t_first;
            t_end   = (k == 2) ? t_first + (t_last - t_first) / 3 : t_last;
            // the playhead: inside, below the program's start, or above its end
            cur_rbn = (k == 3) ? t_first + 5 : (k == 4 && t_last > t_first) ? t_last - 5
                    : t_first + rnd(0, 3_000_000) % ((t_last > t_first ? t_last - t_first : 1) + 1);
            case (rnd(0, 5))
                0: title_secs = 0;  1: title_secs = rnd(1, 200);  2: title_secs = 7200;
                3: title_secs = rnd(4096, 8191);  4: title_secs = 16'hffff;  default: title_secs = rnd(200, 40000);
            endcase
            // a linear title runs on a host rate (en and the rate valid); otherwise lin_rate
            // is off, or on without a rate (no PTS here), or rated but not enabled
            lin_ok = rnd(0, 3) == 0;
            en_l   = lin_ok ? 1 : rnd(0, 1);
            host_l = lin_ok ? rnd(1, 16'hffff) : en_l ? 16'd0 : (rnd(0, 1) ? rnd(1, 16'hffff) : 16'd0);
            seek_live = rnd(0, 3) == 0 ? rnd(0, 17'h1ffff) : rnd(0, 9000);
            tm_title = rnd(0, 2) != 0;
        end
    endtask

    // Directed gestures, run first so no claim depends on the seed (the --red run found
    // the random ones never crossed an in-envelope program end, nor fired a refused jump
    // with a non-zero offset, at NGEST_RED).
    task automatic directed_title(input integer which);
        begin
            t_first = 1000; t_last = 2_001_000;
            t_start = (which == 1) ? 601_000 : 1000;
            t_end   = (which == 0) ? 601_000 : 2_001_000;
            cur_rbn = (which == 0) ? 600_900 : 601_100;   // just inside the program
            title_secs = 7200; lin_ok = 0; en_l = 0; host_l = 0;
            seek_live = 3000; tm_title = 0;
        end
    endtask
    task automatic directed();
        begin
            // [D0] forward past a program end inside the envelope: the release seeks to t_end
            directed_title(0); wait_c(LAG + 2000);
            held_right = 1; wait_c(30000); held_right = 0; wait_c(LAG + 50000);
            // [D1] backward past a program start inside the envelope: seeks to t_start
            directed_title(1); wait_c(LAG + 2000);
            held_left = 1; wait_c(30000); held_left = 0; wait_c(LAG + 50000);
            // [D2] a jump outside a title is refused (no seek) and still acked
            directed_title(2); wait_c(LAG + 2000);
            jump_dir = 1; jump_base = cur_rbn; jump_off = 200000;
            in_title = 0; wait_c(LAG + 2000);
            @(negedge clk); jump_fire = 1; @(negedge clk); jump_fire = 0;
            wait_c(LAG + 2000); in_title = 1; wait_c(LAG + 50000);
            // [D3] a short jump inside the title is taken: the seek comes in its ack's
            // cycle. Directed, so a short (--red) run still has one of each for [ack]
            directed_title(2); wait_c(LAG + 2000);
            jump_dir = 1; jump_base = cur_rbn; jump_off = 1000;
            @(negedge clk); jump_fire = 1; @(negedge clk); jump_fire = 0;
            wait_c(LAG + 50000);
        end
    endtask

    initial begin
        wait_c(4); rst = 0;
        wait_c(LAG);
        directed();
        for (g = 0; g < NGEST; g++) begin
            new_title();
            wait_c(LAG + 2000);                         // inputs settle before any edge
            tick_now();                                 // the 1 Hz clock catches up on cur_rbn
            kind = rnd(0, 9);
            if (kind <= 5) begin                        // a hold, of a random tier
                case (rnd(0, 4))
                    0: d = rnd(5000, 9000);             // a few ticks
                    1: d = rnd(10000, 50000);           // tier 0
                    2: d = rnd(56000, 120000);          // into tier 1
                    3: d = rnd(124000, 215000);         // tier 2
                    default: d = rnd(220000, 300000);   // tier 3
                endcase
                if (rnd(0, 1)) held_right = 1; else held_left = 1;
                if (kind == 4 && d > 30000) begin       // flip the direction mid-hold
                    wait_c(d / 2); held_right = ~held_right; held_left = ~held_left; wait_c(d / 2);
                end else if (kind == 5 && d > 30000) begin  // leave the title mid-hold
                    wait_c(d); in_title = 0; wait_c(LAG + 2000); in_title = 1;
                    // ...and come back while still held: a fresh rise
                    wait_c(rnd(10000, 60000));
                end else wait_c(d);
                held_right = 0; held_left = 0;
            end else if (kind <= 7) begin               // a D-pad jump (JUMP MODE)
                jump_dir = rnd(0, 1); jump_base = cur_rbn + rnd(0, 1000); jump_off = rnd(0, 400000);
                if (kind == 7 && rnd(0, 1)) begin       // ...outside a title: refused, still acked
                    in_title = 0; wait_c(LAG + 2000);
                    @(negedge clk); jump_fire = 1; @(negedge clk); jump_fire = 0;
                    wait_c(LAG + 2000); in_title = 1;
                end else begin
                    @(negedge clk); jump_fire = 1; @(negedge clk); jump_fire = 0;
                end
            end else begin                              // a tap and a quick re-hold
                held_left = 1; wait_c(rnd(9000, 12000)); held_left = 0;
                wait_c(rnd(9000, 12000));
                held_right = 1; wait_c(rnd(20000, 40000)); held_right = 0;
            end
            wait_c(rnd(LAG + 2000, 60000));             // sometimes past the linger
        end
        wait_c(60000);
        $display("fw_scrub_tb: %0d gestures, %0d seeks (RTL) / %0d (firmware), %0d jumps / %0d acks, worst seek lag %0d cycles (bound %0d)",
                 NGEST, rq_n, fq_n, n_fire, n_ack, worst_seek, LAG);
        if (rq_n != fq_n && !f_seek_fail) begin
            $display("fw_scrub_tb: [seek] %0d RTL seeks, %0d firmware seeks", rq_n, fq_n); f_seek_fail = 1;
        end
        if (!$test$plusargs("xrun") && rq_n < NGEST / 3) $fatal(1, "fw_scrub_tb: bench invalid -- only %0d seeks", rq_n);
        if (!$test$plusargs("xrun") && (n_took < 1 || n_fire - n_took < 1))
            $fatal(1, "fw_scrub_tb: bench invalid -- jumps taken %0d, refused %0d", n_took, n_fire - n_took);
        $display("[seek] %s",    f_seek_fail ? "FAIL" : "PASS");
        $display("[outputs] %s", f_out_fail  ? "FAIL" : "PASS");
        $display("[bcd] %s",     f_bcd_fail  ? "FAIL" : "PASS");
        $display("[ack] %s",     f_ack       ? "FAIL" : "PASS");
        $display("[ioerr] %s",   f_ioerr     ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_seek_fail | f_out_fail | f_bcd_fail | f_ack | f_ioerr | f_pass) $fatal(1, "fw_scrub_tb: FAIL");
        $display("fw_scrub_tb: PASS");
        $finish;
    end
endmodule
