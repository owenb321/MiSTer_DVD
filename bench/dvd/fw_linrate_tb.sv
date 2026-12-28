// fw_linrate_tb.sv -- the player firmware's linear-stream clock against dvd/lin_rate.sv.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player.hex behind dvd/fw_io.sv, wired as emu.sv wires it
// (io.h's slots, the PTS/mount/flush/tick events stamped, the PTS paired with lin_blk in
// EV_DAT). dvd/lin_rate.sv (default parameters) runs beside it on the same inputs, with a
// dvd/secs_bcd.sv on its seconds, and is the oracle. lin_rate's constants are PTS units,
// which the bench drives, so no time scaling is needed: the real image is under test.
// Scored with !==; each arm printed "[arm] PASS/FAIL", $fatal on any FAIL.
//   ([order] scores the directed phase that runs first; [outputs] and [bcd] the random one)
//   [outputs] blk10, blk10_ok, time_ok, prev_ok, total_secs: at every cycle the firmware's
//             value is one the RTL held within the last LAG cycles (late, never different)
//   [bcd]     the three clock words (cur, total, prev) likewise, against secs_bcd on the
//             RTL's seconds
//   [order]   directed: a flush a few cycles BEFORE a PTS, inside one firmware pass, must
//             anchor the next window at that PTS; a PTS a few cycles before a flush must
//             not (it is taken first, so the window closes after it); a tick before a PTS
//             converts with the rate from before it
//   [ioerr]   the firmware never touches an address outside fw_io's map
// Bench validity ($fatal, not an arm): no event overrun (EV_OVR) -- events of one kind are
// spaced so each is taken with its own stamp -- and every mode was exercised: rates
// published, rejected rates, time_ok reached, preview conversions, host/raw/CD-DA rates.
// ⚠ The sampling skew linrate.h accepts (CUR/TOT/PREV read their position up to a pass
// after the tick) is kept out of the comparison: lin_blk changes only in a PTS cycle, and
// a tick lands in the same cycle as a PTS, one cycle before one, or >= LAG from any
// lin_blk change. Its size is bounded by the stream rate (see linrate.h). A preview move
// is likewise kept >= LAG from any PTS: neither side re-runs PREV on a new rate, so a move
// within a pass of a PTS resolves on either rate depending on where each samples it.
`timescale 1ns/1ps
module fw_linrate_tb;
    `include "fw_bcd.svh"
    parameter FW_HEX = "dvd/fw/player.hex";
    parameter LAG    = 10800;           // cycles: 2 x the pass budget (fw_pass.svh)
    parameter NSEG   = 10;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg        en = 0, raw = 0, cdda = 0;  reg [1:0] fs = 0;  reg [15:0] host = 0;
    reg        mount = 0, flush = 0, tick = 0, pv = 0;
    reg [32:0] pts = 0;
    reg [31:0] lin_blk = 0, total_blk = 0, prev_rbn = 0;  reg prev_req = 0;

    // ---- the oracle ----
    wire [23:0] r_b10;  wire r_ok, r_pok, r_tok;  wire [16:0] r_cur, r_tot, r_prev;
    lin_rate oracle (.clk(clk), .rst_n(~rst), .en(en), .raw_mode(raw), .cdda_mode(cdda),
        .cdda_fs(fs), .host_blk10(host), .mount(mount), .flush(flush), .sec_tick(tick),
        .vid_pts(pts), .vid_pts_valid(pv), .lin_blk(lin_blk), .total_blk(total_blk),
        .prev_rbn(prev_rbn), .prev_req(prev_req), .blk10(r_b10), .blk10_ok(r_ok),
        .cur_secs(r_cur), .total_secs(r_tot), .prev_secs(r_prev), .prev_ok(r_pok),
        .time_ok(r_tok));
    wire [31:0] rb0, rb1, rb2, rb3;
    secs_bcd oracle_bcd (.clk(clk), .rst_n(~rst), .secs0(r_cur), .secs1(r_tot),
        .secs2(r_prev), .secs3(17'd0), .bcd0(rb0), .bcd1(rb1), .bcd2(rb2), .bcd3(rb3));

    // ---- the firmware ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    wire [31:0] lin_ctl = {10'd0, prev_req, fs, cdda, raw, en, host};
    wire [29*32-1:0] in_flat = {
        {4{32'd0}} /* 28..25: trick play idle (IN_TRICK 0), 25 unused */,
        lin_blk /* 24 IN_TOC_LIN: the firmware's lin_blk with no table */,
        {4{32'd0}} /* 23..20: the track table (IN_TOC_HDR 0: no table, TOC_H_NAV 0) */,
        32'd0 /* IN_SMAP */, {4{32'd0}} /* the D-pad's DSI slots */, 32'd0, 32'd0, lin_ctl, {4{32'd0}},
        total_blk - 32'd1 /* 7 IN_T_LAST: total_blk = it + 1 with no table */, {2{32'd0}},
        32'd0 /* scrub flags: not in a title */,
        32'd0, prev_rbn, 32'd0, 32'd0 /* 1, 0 unused */};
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
        .out_flat(out_flat), .ev_pulse({17'd0 /* the overlays' */, 10'd0, 1'b0, tick, flush, mount, pv}), .pulse_out(pulse),
        .cap_in(2'b00), .ev_dat({lin_blk, 31'd0, pts[32], pts[31:0]}), .io_err(io_err));
    wire [31:0] f_lin = out_flat[8*32 +: 32], f_tot = out_flat[9*32 +: 32];

    integer cyc = 0;  reg f_out_fail = 0, f_bcd_fail = 0, f_ioerr = 0, f_order = 0;
    `include "fw_pass.svh"
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_linrate_tb: [ioerr] unmapped access"); end
        if (io.ev_ovr !== 32'd0) $fatal(1, "fw_linrate_tb: bench invalid -- event overrun %b at cycle %0d", io.ev_ovr, cyc);
    end

    // ---- [outputs] / [bcd]: the firmware's value is one the RTL held in the last LAG cycles
    localparam NO = 8;  // 0 blk10 1 blk10_ok 2 time_ok 3 prev_ok 4 total_secs 5 bcd0 6 bcd1 7 bcd2
    wire [31:0] rv [0:NO-1], fv [0:NO-1];
    assign rv[0] = {8'd0, r_b10};   assign fv[0] = {8'd0, f_lin[23:0]};
    assign rv[1] = {31'd0, r_ok};   assign fv[1] = {31'd0, f_lin[24]};
    assign rv[2] = {31'd0, r_tok};  assign fv[2] = {31'd0, f_lin[25]};
    assign rv[3] = {31'd0, r_pok};  assign fv[3] = {31'd0, f_lin[26]};
    assign rv[4] = {15'd0, r_tot};  assign fv[4] = f_tot;
    assign rv[5] = rb0;             assign fv[5] = sec_bcd(out_flat[0*32 +: 32]);
    assign rv[6] = rb1;             assign fv[6] = sec_bcd(out_flat[1*32 +: 32]);
    assign rv[7] = rb2;             assign fv[7] = sec_bcd(out_flat[2*32 +: 32]);
    // the same ring check as fw_scrub_tb (see its comment): on a firmware change the value
    // must be live in the RTL or have ended <= LAG ago; a held value may not go stale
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
        if (fv[o] !== fprev[o]) begin
            fidx[o] = -1;
            for (i = 0; i < 32; i++) begin
                j = (hp[o] - i + 32) % 32;
                if (fidx[o] < 0 && hv[o][j] === fv[o] && hend[o][j] >= 0 &&
                    (hend[o][j] == 0 || cyc - hend[o][j] <= LAG)) fidx[o] = j;
            end
            if (fidx[o] < 0) begin bad = 1; fidx[o] = hp[o]; end
            fprev[o] = fv[o];
        end else if (fv[o] === rv[o]) begin
            fidx[o] = hp[o];
        end else if (hv[o][fidx[o]] !== fv[o] ||
                     (hend[o][fidx[o]] != 0 && cyc - hend[o][fidx[o]] > LAG)) begin
            bad = 1;
            fprev[o] = 32'hx;
        end
        if (bad) begin
            if (o >= 5) begin
                if (!f_bcd_fail) $display("fw_linrate_tb: [bcd] cycle %0d word %0d: firmware %08x, RTL %08x", cyc, o - 5, fv[o], rv[o]);
                f_bcd_fail = 1;
            end else begin
                if (!f_out_fail) $display("fw_linrate_tb: [outputs] cycle %0d output %0d: firmware %08x, RTL %08x",
                                          cyc, o, fv[o], rv[o]);
                f_out_fail = 1;
            end
        end
    end

    // ---- validity counters ----
    integer n_rate = 0, n_rej = 0, n_tok = 0, n_prev = 0, n_host = 0, n_raw = 0, n_cdda = 0;
    reg [23:0] d_b10;  reg d_tok;  reg [16:0] d_prev;
    always @(posedge clk) if (!rst) begin
        if (oracle.st == 3'd3 && oracle.job == 2'd0) begin
            if (oracle.rate_ok) n_rate = n_rate + 1; else n_rej = n_rej + 1;
        end
        if (r_tok && !d_tok) n_tok = n_tok + 1;
        if (oracle.st == 3'd3 && oracle.job == 2'd1) n_prev = n_prev + 1;
        d_tok <= r_tok;
    end

    // ---- stimulus helpers ----
    integer seed = 32'h11a7e;
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    task automatic pulse_mount(); begin @(negedge clk); mount = 1; @(negedge clk); mount = 0; end endtask
    // one picture: the PTS advances by dp, the reader by db, in the same cycle
    task automatic picture(input integer dp, input integer db);
        begin
            @(negedge clk); pts = pts + dp; lin_blk = lin_blk + db; pv = 1;
            @(negedge clk); pv = 0;
        end
    endtask

    integer seg, k, npic, b10, dp, db, mode, t_last_pic;
    // a stream of pictures at rate b10 (blocks per 10 s): db = b10 * dp / 900000
    task automatic stream(input integer n, input integer rate);
        integer q;
        begin
            for (q = 0; q < n; q++) begin
                dp = rnd(0, 3) == 0 ? rnd(3003, 9009) : rnd(30000, 90000);
                db = (rate * dp) / 900000;
                case (rnd(0, 40))
                    0: dp = -rnd(1, 50000);                       // PTS backwards: restart
                    1: dp = 1_900_000;                            // > 20 s: restart
                    2: db = -rnd(1, 100);                         // reader backwards
                    3: db = 140000;                               // > 256 MB in a window
                    default: ;
                endcase
                // a tick, placed so lin_blk can't move between it and the job:
                // in the same cycle as this picture, one cycle before it, or well clear
                case (rnd(0, 7))
                    0: begin @(negedge clk); tick = 1; pts = pts + dp; lin_blk = lin_blk + db; pv = 1;
                             @(negedge clk); tick = 0; pv = 0; end
                    1: begin @(negedge clk); tick = 1; @(negedge clk); tick = 0;
                             pts = pts + dp; lin_blk = lin_blk + db; pv = 1;
                             @(negedge clk); pv = 0; end
                    2: begin wait_c(LAG); @(negedge clk); tick = 1; @(negedge clk); tick = 0;
                             wait_c(LAG); picture(dp, db); end
                    3: begin                                      // a flush close to the picture
                             if (rnd(0, 1)) begin @(negedge clk); flush = 1; @(negedge clk); flush = 0;
                                                  wait_c(rnd(0, 300)); picture(dp, db); end
                             else begin picture(dp, db); wait_c(rnd(0, 300));
                                        @(negedge clk); flush = 1; @(negedge clk); flush = 0; end
                         end
                    default: picture(dp, db);
                endcase
                // the seek preview: on, moving, off
                if (rnd(0, 9) == 0) prev_req = ~prev_req;
                if (prev_req && rnd(0, 2) == 0) begin
                    // >= LAG from any PTS on both sides, as for a tick: a rate published
                    // between the move and the PREV job changes the answer, and which side
                    // of the PTS each reader samples the target on is pass skew, not a fault
                    wait_c(LAG);
                    prev_rbn = rnd(0, 7) == 0 ? 32'h0100_0000 + rnd(0, 1000) : rnd(0, 3_000_000);
                    // a second move the next cycle, as a jump does (bar_active, then the
                    // target): the RTL lost this re-request until its DVD-FORK FIX
                    if (rnd(0, 2) == 0) begin @(negedge clk); prev_rbn = prev_rbn + rnd(1, 5000); end
                    wait_c(LAG);
                end
                wait_c(rnd(7000, 12000));                         // > two passes: no overrun
            end
        end
    endtask

    // [order]: a flush just BEFORE a PTS, in one pass. lin_rate anchors the next window at
    // that PTS; a firmware that took the PTS first would close the window after it, and
    // anchor at the following PTS instead. The two anchors give different d_pts, so a
    // different rate: the ring check sees it. Then a tick one cycle before a PTS whose
    // window completes: the conversion must use the rate from before the window.
    task automatic directed_order();
        begin
            en = 1; raw = 0; cdda = 0; host = 0; total_blk = 2_000_000; lin_blk = 100_000;
            pulse_mount(); wait_c(LAG);
            picture(45000, 120); wait_c(9000);                    // opens the window
            picture(45000, 120); wait_c(9000);                    // arms: blk10 = 2400
            picture(30000, 90); wait_c(9000);
            @(negedge clk); flush = 1; @(negedge clk); flush = 0; wait_c(5);
            picture(30000, 70); wait_c(9000);                     // anchors here (flush first)
            picture(700000, 2100); wait_c(LAG + 2000);            // RTL: 2100 over 700000
            // a tick one cycle before the picture that completes a window
            picture(400000, 1000); wait_c(9000);
            @(negedge clk); tick = 1; @(negedge clk); tick = 0;
            pts = pts + 400000; lin_blk = lin_blk + 1700; pv = 1;
            @(negedge clk); pv = 0; wait_c(LAG + 2000);
            // ...and the reverse: a PTS a few cycles BEFORE a flush, in one pass. lin_rate
            // takes the PTS into the window, then closes it, and anchors at the next PTS; a
            // firmware in a fixed order (flush first, the table's) would anchor at this one.
            // Only this case tells the stamps from the table order: the flush-before-PTS
            // case above IS the table order.
            picture(30000, 90); wait_c(9000);
            picture(30000, 75); wait_c(5);
            @(negedge clk); flush = 1; @(negedge clk); flush = 0; wait_c(9000);
            picture(30000, 80); wait_c(9000);                     // anchors here (PTS first)
            picture(700000, 2300); wait_c(LAG + 2000);            // RTL: 2300 over 700000
            // [order] owns every failure of the directed phase; [outputs]/[bcd] the rest
            f_order = f_out_fail | f_bcd_fail;
            f_out_fail = 0; f_bcd_fail = 0;
        end
    endtask

    initial begin
        wait_c(4); rst = 0;
        wait_c(LAG);
        directed_order();
        // [outputs]: a window spanning > 20 s of PTS (LIN_PTS_MAX) is a discontinuity, not a
        // rate, even when its block count gives a plausible one (here 9000 blocks over 22 s =
        // 4050, against the 2400 already published). lin_rate rejects it; a firmware without
        // the PTS-span guard publishes 4050. Random segments never make such a window: their
        // rejections all come from the block count.
        picture(45000, 120); wait_c(9000);
        picture(2_000_000, 9000); wait_c(LAG + 2000);
        // [outputs]: a measured rate outside LIN_BLK10_MIN/MAX is dropped (the 2400 stays).
        // Directed: the random segments' out-of-range rates depend on the simulator's random
        // stream, and Verilator's produced none. Each window starts where the last closed
        picture(800000, 4); wait_c(LAG + 2000);               // 4 blocks / 8.9 s -> 4
        picture(800000, 14000); wait_c(LAG + 2000);           // -> 15750
        for (seg = 0; seg < NSEG; seg++) begin
            // a mount, in a mode
            mode = seg < 4 ? seg : rnd(0, 9);          // every mode once, then at random
            en = 1; raw = 0; cdda = 0; host = 0; fs = rnd(0, 1);
            case (mode)
                0: begin host = rnd(1, 4000); n_host = n_host + 1; end
                1: begin raw = 1; n_raw = n_raw + 1; end
                2: begin cdda = 1; n_cdda = n_cdda + 1; end
                3: en = 0;
                default: ;
            endcase
            total_blk = rnd(0, 5) == 0 ? 32'h0200_0000 : rnd(10_000, 4_000_000);
            lin_blk = rnd(0, 9) == 0 ? 32'h00ff_ff00 : rnd(0, 1_000_000);
            pts = rnd(0, 7) == 0 ? 33'h1_ffff_0000 : {1'b0, $random(seed)};
            wait_c(LAG);
            pulse_mount();
            wait_c(rnd(LAG, 2 * LAG));
            b10 = rnd(0, 7) == 0 ? rnd(20, 99) : rnd(0, 7) == 0 ? rnd(12001, 20000) : rnd(100, 12000);
            // with en low the rate must be one lin_rate would publish: a firmware that
            // measured while en is low is then seen publishing it (a rejected rate never
            // shows, and hid exactly that mutant)
            if (mode == 3) b10 = rnd(100, 12000);
            npic = rnd(12, 40);
            stream(npic, b10);
            if (mode == 3) begin en = 1; stream(8, b10); end      // en comes up mid-stream
            if (rnd(0, 2) == 0) begin                              // a rate change mid-segment
                b10 = rnd(100, 12000); stream(rnd(10, 25), b10);
            end
        end
        wait_c(2 * LAG);
        $display("fw_linrate_tb: %0d segments, %0d rates published / %0d rejected, time_ok x%0d, %0d previews, host %0d raw %0d cdda %0d",
                 NSEG, n_rate, n_rej, n_tok, n_prev, n_host, n_raw, n_cdda);
        if (!$test$plusargs("xrun") && (n_rate < NSEG / 2 || n_rej < 2 || n_tok < NSEG / 3 || n_prev < NSEG || !n_host || !n_raw || !n_cdda))
            $fatal(1, "fw_linrate_tb: bench invalid -- a mode was not exercised");
        $display("[outputs] %s", f_out_fail ? "FAIL" : "PASS");
        $display("[bcd] %s",     f_bcd_fail ? "FAIL" : "PASS");
        $display("[order] %s",   f_order    ? "FAIL" : "PASS");
        $display("[ioerr] %s",   f_ioerr    ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_out_fail | f_bcd_fail | f_order | f_ioerr | f_pass) $fatal(1, "fw_linrate_tb: FAIL");
        $display("fw_linrate_tb: PASS");
        $finish;
    end
endmodule
