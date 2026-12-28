// fw_trick_tb.sv -- the player firmware's trick play (dvd/fw/trick.h) against dvd/trick_ctrl.sv.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_b1000.hex (trick play's time constants / 100: at
// 1/1000 the 250 ms go would be about one pass) behind dvd/fw_io.sv, wired as emu.sv
// wires it, with emu.sv's strobe-driven trick_active / trick_tail flops and its break
// event copied here (tools/check_trick_wiring.py and check_fw_io_wiring.py pin those lines
// in emu.sv). dvd/trick_ctrl.sv runs beside it with the same constants / 100 on the same
// inputs, and is the oracle. The reader is a script: VOBU arms (trick_vobu + trick_nav) and
// the PGC's edge, raised while both sides are in a session and held until both have left
// it, as the reader holds it until trick_en falls; the demux's NAV pack is cur_rbn
// (dsi_nv_pck_lbn); the reader's seek_ack answers the FIRMWARE side's seeks (as on the
// board), a few hundred to 8,000 cycles later, or never (TAIL_MAX).
// Gestures: holds of every tier both ways; exits by release, by the other button, by
// `allowed` falling, by a one-cycle dip of `allowed` or of the held button, at the edge
// (with its arm in the same clock, or after it); both buttons at once (no gesture); a hold
// through `allowed` rising; tails ended by the flush and by TAIL_MAX.
// The script keeps the accepted pass-latency differences (trick.h) out of the comparison:
// no exit within LAG of a go boundary, no playhead change within LAG of an entry or an
// exit, no `allowed` change within LAG of an entry.
// Scored with !== throughout; each arm printed as "[arm] PASS/FAIL", $fatal on any FAIL.
//   [seek]    every seek the RTL issues, the firmware issues: the same kind (entry/exit)
//             and target (OUT_TRK_RBN at the strobe, so written before it), in order,
//             within LAG cycles; none extra
//   [go]      every RTL go pulse is matched by one firmware go within LAG, in order; none
//             extra
//   [levels]  trick_active, tier, rev, trick_tail, trick_owns, trick_hold, n_entries: the
//             firmware's value is one the RTL held within the last LAG cycles
//   [tail]    every tail end matches the RTL's in order: in the SAME cycle when the flush
//             ended it (emu's flop, not a pass later), within LAG when TAIL_MAX did
//   [seam]    the ORDER the consumers depend on: trick_claim (allowed | owns) is never low
//             where the RTL's is high, cycle for cycle (need_rel written before the exit
//             strobe, or the scrub takes a held button); rev is the held button's and tier 0
//             in the entry strobe's cycle (OUT_TRICK before PULSE_TRK_ENTER); trick_hold
//             only rises with an entry strobe (no dip at an exit)
//   [ioerr]   the firmware never touches an address outside fw_io's map
//   [pass]    fw_pass.svh: no main-loop pass over the 5,400-cycle budget
// Bench validity ($fatal, unless +xrun): no event overrun; every exit cause, tier 3, both
// tail ends, the no-gesture press and the late `allowed` entry reached.
`timescale 1ns/1ps
module fw_trick_tb;
    parameter FW_HEX = "dvd/fw/player_b1000.hex";
    parameter LAG    = 10800;           // cycles: 2 x the pass budget (fw_pass.svh)
    parameter NGEST  = 24;
    localparam S = 100;
    localparam integer GO = 6_750_000 / S, T1 = 54_000_000 / S, T2 = 121_500_000 / S,
                       T3 = 216_000_000 / S, TMAX = 54_000_000 / S;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg        held_ff = 0, held_rew = 0, allowed = 1;
    reg [31:0] cur_rbn = 32'd1000, nav = 32'd0;
    reg        vobu = 0, edge_l = 0, seek_ack = 0;

    // ---- the oracle ----
    wire        o_active, o_rev, o_go, o_seek, o_tail, o_owns;
    wire  [1:0] o_tier;  wire [31:0] o_rbn;  wire [15:0] o_nent;
    trick_ctrl #(.GO_PERIOD(GO), .T1(T1), .T2(T2), .T3(T3), .TAIL_MAX(TMAX)) oracle (
        .clk(clk), .rst_n(~rst), .held_ff(held_ff), .held_rew(held_rew), .allowed(allowed),
        .cur_rbn(cur_rbn), .trick_vobu(vobu), .trick_nav(nav), .trick_edge(edge_l),
        .flush(seek_ack), .active(o_active), .tier(o_tier), .rev(o_rev), .go(o_go),
        .seek_pulse(o_seek), .seek_rbn(o_rbn), .n_entries(o_nent), .tail(o_tail), .owns(o_owns));

    // ---- the firmware (emu.sv's wiring, io.h's slots) ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    // emu.sv's lines (dvd/emu.sv, "TRICK PLAY" and beside the fw_io instance)
    wire        f_active;
    wire        ok_ff  = allowed & held_ff  & ~held_rew;
    wire        ok_rew = allowed & held_rew & ~held_ff;
    reg   [1:0] ok_q = 2'b00;
    always @(posedge clk) ok_q <= {ok_rew, ok_ff};
    wire        brk_ev = f_active & ((ok_q[0] & ~ok_ff) | (ok_q[1] & ~ok_rew));
    wire [29*32-1:0] in_flat = {
        cur_rbn,                                                 // 28 IN_TRK_CUR
        nav,                                                     // 27 IN_TRK_NAV
        {28'd0, edge_l, allowed, held_rew, held_ff},             // 26 IN_TRICK
        {6{32'd0}},                                              // 25..20: no track table (IN_TOC_HDR 0), 25 unused
        {20{32'd0}}};                                            // 19..0: the rest idle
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
        .out_flat(out_flat), .ev_pulse({17'd0 /* the overlays' */, brk_ev, 14'd0}), .pulse_out(pulse),
        .ev_dat(96'd0), .cap_in(2'b00), .io_err(io_err));
    wire [31:0] f_word = out_flat[20*32 +: 32], f_rbn = out_flat[21*32 +: 32];
    wire  [1:0] f_tier = f_word[1:0];
    wire        f_rev = f_word[2], f_rel = f_word[3];
    wire [15:0] f_nent = f_word[31:16];
    wire        enter_p = pulse[8], exit_p = pulse[9], f_go = pulse[10], tail_end = pulse[11];
    reg         act_q = 1'b0, tail_q = 1'b0;
    assign      f_active = (act_q | enter_p) & ~exit_p;
    wire        f_tail   = exit_p | (tail_q & ~enter_p);
    always @(posedge clk)
        if (rst) begin act_q <= 1'b0; tail_q <= 1'b0; end
        else begin act_q <= f_active; tail_q <= f_tail & ~seek_ack & ~tail_end; end
    wire        f_seek = enter_p | exit_p;
    wire        f_owns = f_active | f_rel;
    wire        f_hold = f_active | f_tail, o_hold = o_active | o_tail;

    // ---- the reader's seek_ack: answers the firmware side's seeks ----
    integer ack_at = -1, ack_dly = 2000;  reg noack = 0;
    integer cyc = 0;
    always @(posedge clk) begin
        seek_ack <= 1'b0;
        if (!rst && f_seek) ack_at <= (exit_p && noack) ? -1 : cyc + ack_dly;
        else if (ack_at >= 0 && cyc >= ack_at) begin seek_ack <= 1'b1; ack_at <= -1; end
    end

    // ---- [seek] / [go] / [tail] / [seam] ----
    reg [32:0] sq [0:1023];  integer sq_t [0:1023];  integer sq_w = 0, sq_r = 0;   // {kind, rbn}
    integer gq_t [0:4095], fg_t [0:4095];  integer gq_w = 0, gq_r = 0, fg_w = 0, d_go, worst_go_neg = 0;
    integer tq_t [0:255];  reg tq_ack [0:255];  integer tq_w = 0, tq_r = 0;
    reg f_seek_fail = 0, f_go_fail = 0, f_tail_fail = 0, f_seam = 0, f_ioerr = 0, f_out_fail = 0;
    integer worst_seek = 0, worst_go = 0, n_tack = 0, n_tmax = 0, n_tier3 = 0;
    integer o_t0 = 0;                                     // the RTL session's first cycle
    reg o_tail_d = 0, f_tail_d = 0, ack_d = 0, f_hold_d = 0, o_t3_d = 0;
    `include "fw_pass.svh"
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        // the RTL's streams
        if (o_seek) begin
            sq[sq_w % 1024] <= {o_active, o_rbn}; sq_t[sq_w % 1024] <= cyc; sq_w <= sq_w + 1;
            if (o_active) o_t0 <= cyc;
        end
        // the two go streams, matched in pairs: the firmware's session may start a few
        // cycles before the RTL's (it reads `now` at the pass top, the level after), so
        // a firmware go may come first, by less than a pass
        if (o_go) begin gq_t[gq_w % 4096] = cyc; gq_w = gq_w + 1; end
        if (f_go) begin fg_t[fg_w % 4096] = cyc; fg_w = fg_w + 1; end
        ack_d <= seek_ack;  o_tail_d <= o_tail;  f_tail_d <= f_tail;  f_hold_d <= f_hold;
        // blocking: a flush ends both tails in the same cycle, and the firmware's end is
        // matched below in this very edge
        if (o_tail_d && !o_tail) begin tq_t[tq_w % 256] = cyc; tq_ack[tq_w % 256] = ack_d; tq_w = tq_w + 1; end
        o_t3_d <= o_active & (o_tier == 2'd3);
        if (o_active && o_tier == 2'd3 && !o_t3_d) n_tier3 <= n_tier3 + 1;
        // [seek]
        if (f_seek) begin
            if (sq_r >= sq_w || {enter_p, f_rbn} !== sq[sq_r % 1024]) begin
                if (!f_seek_fail)
                    $display("fw_trick_tb: [seek] cycle %0d firmware seek #%0d {%s %0d} vs RTL #%0d of %0d {%s %0d}",
                             cyc, sq_r, enter_p ? "entry" : "exit", f_rbn, sq_r, sq_w,
                             sq[sq_r % 1024][32] ? "entry" : "exit", sq[sq_r % 1024][31:0]);
                f_seek_fail = 1;
            end else if (cyc - sq_t[sq_r % 1024] > worst_seek) worst_seek = cyc - sq_t[sq_r % 1024];
            sq_r <= sq_r + 1;
        end
        if (sq_r < sq_w && cyc - sq_t[sq_r % 1024] > LAG) begin
            if (!f_seek_fail) $display("fw_trick_tb: [seek] RTL seek #%0d {%s %0d} not matched within %0d cycles",
                                       sq_r, sq[sq_r % 1024][32] ? "entry" : "exit", sq[sq_r % 1024][31:0], LAG);
            f_seek_fail = 1;
        end
        // [go]
        while (gq_r < gq_w && gq_r < fg_w) begin
            d_go = fg_t[gq_r % 4096] - gq_t[gq_r % 4096];
            if (d_go > LAG || d_go < -LAG) begin
                if (!f_go_fail) $display("fw_trick_tb: [go] go #%0d: firmware cycle %0d, RTL %0d", gq_r,
                                         fg_t[gq_r % 4096], gq_t[gq_r % 4096]);
                f_go_fail = 1;
            end
            if (d_go > worst_go) worst_go = d_go;
            if (-d_go > worst_go_neg) worst_go_neg = -d_go;
            gq_r = gq_r + 1;
        end
        if ((gq_r < gq_w && cyc - gq_t[gq_r % 4096] > LAG) || (gq_r < fg_w && cyc - fg_t[gq_r % 4096] > LAG)) begin
            if (!f_go_fail) $display("fw_trick_tb: [go] go #%0d unmatched for %0d cycles (RTL %0d gos, firmware %0d)",
                                     gq_r, LAG, gq_w, fg_w);
            f_go_fail = 1;
        end
        // [tail]: the firmware's tail ends, against the RTL's in order
        if (f_tail_d && !f_tail) begin
            if (tq_r >= tq_w) begin
                if (!f_tail_fail) $display("fw_trick_tb: [tail] cycle %0d: firmware tail end #%0d before the RTL's", cyc, tq_r);
                f_tail_fail = 1;
            end else if (tq_ack[tq_r % 256] ? (cyc !== tq_t[tq_r % 256]) : (cyc - tq_t[tq_r % 256] > LAG)) begin
                if (!f_tail_fail) $display("fw_trick_tb: [tail] tail end #%0d: firmware cycle %0d, RTL %0d (%s)",
                                           tq_r, cyc, tq_t[tq_r % 256], tq_ack[tq_r % 256] ? "flush: same cycle" : "TAIL_MAX");
                f_tail_fail = 1;
            end else begin
                if (tq_ack[tq_r % 256]) n_tack <= n_tack + 1; else n_tmax <= n_tmax + 1;
            end
            tq_r <= tq_r + 1;
        end
        if (tq_r < tq_w && cyc - tq_t[tq_r % 256] > LAG) begin
            if (!f_tail_fail) $display("fw_trick_tb: [tail] RTL tail end #%0d (cycle %0d) not matched within %0d",
                                       tq_r, tq_t[tq_r % 256], LAG);
            f_tail_fail = 1;
        end
        // [seam]
        if ((allowed | o_owns) === 1'b1 && (allowed | f_owns) !== 1'b1) begin
            if (!f_seam) $display("fw_trick_tb: [seam] cycle %0d: trick_claim low where the RTL's is high (owns %b need_rel %b)",
                                  cyc, f_owns, f_rel);
            f_seam = 1;
        end
        // against the button that started it, not the RTL's rev: a spurious entry (no RTL
        // session to compare, or both buttons: no direction to be right about) is [seek]'s,
        // this arm scores only the write order
        if (enter_p && (held_ff ^ held_rew) && (f_rev !== held_rew || f_tier !== 2'd0)) begin
            if (!f_seam) $display("fw_trick_tb: [seam] cycle %0d: entry strobe with rev %b tier %0d (held REW %b, tier 0)",
                                  cyc, f_rev, f_tier, held_rew);
            f_seam = 1;
        end
        if (exit_p && f_rel !== 1'b1) begin
            if (!f_seam) $display("fw_trick_tb: [seam] cycle %0d: exit strobe with need_rel %b", cyc, f_rel);
            f_seam = 1;
        end
        if (f_hold === 1'b1 && f_hold_d !== 1'b1 && enter_p !== 1'b1 && exit_p !== 1'b1) begin
            if (!f_seam) $display("fw_trick_tb: [seam] cycle %0d: trick_hold rose with no entry strobe (a dip)", cyc);
            f_seam = 1;
        end
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_trick_tb: [ioerr] unmapped access"); end
        if (io.ev_ovr !== 32'd0) $fatal(1, "fw_trick_tb: bench invalid -- event overrun %b", io.ev_ovr);
    end

    // ---- [levels]: the firmware's value is one the RTL held in the last LAG cycles ----
    localparam NO = 7;  // 0 active 1 tier 2 rev 3 tail 4 owns 5 n_entries 6 hold
    wire [31:0] rv [0:NO-1], fv [0:NO-1];
    assign rv[0] = {31'd0, o_active};  assign fv[0] = {31'd0, f_active};
    assign rv[1] = {30'd0, o_tier};    assign fv[1] = {30'd0, f_tier};
    assign rv[2] = {31'd0, o_rev};     assign fv[2] = {31'd0, f_rev};
    assign rv[3] = {31'd0, o_tail};    assign fv[3] = {31'd0, f_tail};
    assign rv[4] = {31'd0, o_owns};    assign fv[4] = {31'd0, f_owns};
    assign rv[5] = {16'd0, o_nent};    assign fv[5] = {16'd0, f_nent};
    assign rv[6] = {31'd0, o_hold};    assign fv[6] = {31'd0, f_hold};
    // the ring check of fw_scrub_tb: when the firmware's value changes it must be one the
    // RTL holds or left <= LAG ago; every cycle, the remembered entry may not have ended
    // more than LAG ago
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
            if (!f_out_fail) $display("fw_trick_tb: [levels] cycle %0d level %0d: firmware %0d, RTL %0d", cyc, o, fv[o], rv[o]);
            f_out_fail = 1;
        end
    end

    // ---- the gestures ----
    integer seed = 32'h7a1c;
    integer g, d, n_ent = 0;
    integer c_rel = 0, c_other = 0, c_allow = 0, c_dip = 0, c_hdip = 0, c_edge = 0, c_edge_same = 0,
            c_both = 0, c_late = 0;
    reg dir;                                              // 1 = REW
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction
    // an exit trigger lands clear of every go boundary (trick.h: a go due in the exit's
    // pass is not sent), measured from the RTL session's first cycle
    task automatic wait_gw();
        while (!(((cyc - o_t0) % GO) >= LAG + 500 && ((cyc - o_t0) % GO) <= GO - LAG - 500)) @(posedge clk);
    endtask
    task automatic hud(); begin @(negedge clk); cur_rbn = rnd(1, 32'h7fffffff); end endtask
    task automatic arm(input [31:0] v); begin @(negedge clk); nav = v; vobu = 1; @(negedge clk); vobu = 0; end endtask
    task automatic press(input reg r); begin
        @(negedge clk); if (r) held_rew = 1; else held_ff = 1;
    end endtask
    task automatic release_all(); begin @(negedge clk); held_ff = 0; held_rew = 0; end endtask
    // both sides in a session (the firmware enters up to a pass after the RTL)
    task automatic wait_both();
        integer t; begin
            // only the oracle's absence voids the bench: a firmware that never follows is
            // [seek]'s finding (its unmatched entry), and the gesture carries on
            t = 0; while (o_active !== 1'b1 && t < 4 * LAG) begin @(posedge clk); t = t + 1; end
            if (t >= 4 * LAG) $fatal(1, "fw_trick_tb: bench invalid -- no session at cycle %0d", cyc);
            t = 0; while (f_active !== 1'b1 && t < 4 * LAG) begin @(posedge clk); t = t + 1; end
        end
    endtask
    task automatic wait_neither();
        integer t; begin
            t = 0; while ((o_active === 1'b1 || f_active === 1'b1) && t < 4 * LAG) begin @(posedge clk); t = t + 1; end
        end
    endtask
    // the hold's body: arms and playhead moves, then a quiet LAG before the trigger
    task automatic body(input integer dur);
        integer t, k; begin
            t = 0;
            while (t + 4 * LAG < dur) begin
                k = rnd(LAG, 3 * LAG); wait_c(k); t = t + k;
                if (rnd(0, 1)) arm(rnd(1, 32'h7fffffff)); else hud();
            end
            if (dur > t) wait_c(dur - t);
            wait_c(LAG + 500);
            wait_gw();
        end
    endtask
    // after a gesture: both sides idle, released, tails over
    task automatic settle();
        integer t; begin
            t = 0;
            while ((o_owns | f_owns | o_tail | f_tail) !== 1'b0 && t < TMAX + 4 * LAG) begin @(posedge clk); t = t + 1; end
            @(negedge clk); edge_l = 0; noack = 0;
            wait_c(LAG + 1000);
        end
    endtask
    task automatic setup();
        begin ack_dly = rnd(300, 8000); hud(); wait_c(LAG + 1000); end
    endtask
    task automatic duration(output integer dd);
        case (rnd(0, 3))
            0: dd = rnd(5 * LAG, 2 * GO);                 // a few gos, tier 0
            1: dd = rnd(T1 + 2 * LAG, T2 - 6 * LAG);      // tier 1
            2: dd = rnd(T2 + 2 * LAG, T2 + 4 * GO);       // tier 2
            default: dd = rnd(5 * LAG, T1 - 6 * LAG);     // tier 0, longer
        endcase
    endtask

    // exit causes; each starts with a held session
    task automatic g_release(input reg r, input integer dd);
        begin setup(); press(r); wait_both(); body(dd); release_all(); c_rel++; settle(); end
    endtask
    task automatic g_other(input reg r, input integer dd);
        begin
            setup(); press(r); wait_both(); body(dd);
            @(negedge clk); if (r) held_ff = 1; else held_rew = 1;
            wait_neither(); wait_c(rnd(LAG, 3 * LAG)); release_all(); c_other++; settle();
        end
    endtask
    task automatic g_allow(input reg r, input integer dd);
        begin
            setup(); press(r); wait_both(); body(dd);
            @(negedge clk); allowed = 0;
            wait_neither(); wait_c(rnd(LAG, 3 * LAG)); release_all(); wait_c(LAG);
            @(negedge clk); allowed = 1; c_allow++; settle();
        end
    endtask
    task automatic g_dip(input reg r, input integer dd, input reg held_dip);
        begin
            setup(); press(r); wait_both(); body(dd);
            @(negedge clk); if (held_dip) begin if (r) held_rew = 0; else held_ff = 0; end else allowed = 0;
            @(negedge clk); if (held_dip) begin if (r) held_rew = 1; else held_ff = 1; end else allowed = 1;
            // still held: neither side re-enters until both buttons are released
            wait_neither(); wait_c(rnd(2 * LAG, 4 * LAG));
            if (o_owns !== 1'b1 || o_active !== 1'b0) $fatal(1, "fw_trick_tb: bench invalid -- the RTL did not take the dip");
            release_all(); if (held_dip) c_hdip++; else c_dip++; settle();
        end
    endtask
    task automatic g_edge(input reg r, input integer dd, input reg same);
        begin
            setup(); press(r); wait_both(); body(dd);
            if (same) begin                               // the edge on its VOBU's own arm
                arm(rnd(1, 32'h7fffffff)); wait_c(rnd(20, 200));
                @(negedge clk); nav = rnd(1, 32'h7fffffff); vobu = 1; edge_l = 1;
                @(negedge clk); vobu = 0; c_edge_same++;
            end else begin
                arm(rnd(1, 32'h7fffffff));
                wait_c(rnd(20, 2000)); wait_gw();
                @(negedge clk); edge_l = 1; c_edge++;
            end
            wait_neither(); wait_c(rnd(LAG, 3 * LAG));
            @(negedge clk); edge_l = 0;                    // the reader drops it with trick_en
            wait_c(LAG); release_all(); settle();
        end
    endtask

    initial begin
        wait_c(4); rst = 0;
        wait_c(2 * LAG);
        // [D1] FF to tier 3 (8 s scaled), release
        if (!$test$plusargs("xrun")) g_release(0, T3 + 3 * GO);
        // [D2] REW, arms ahead of the HUD, release: the exit is the HUD's NAV pack
        g_release(1, 4 * GO);
        // [D3] the edge on its own arm's clock, and [D4] after it
        g_edge(0, 3 * GO, 1);
        g_edge(1, 3 * GO, 0);
        // [D5] the other button, [D6] `allowed` falling, [D7] a one-cycle `allowed` dip,
        //      [D8] a one-cycle dip of the held button
        g_other(0, 2 * GO);
        g_allow(1, 2 * GO);
        g_dip(0, 2 * GO, 0);
        g_dip(1, 2 * GO, 1);
        // [D9] both at once: not a gesture
        setup(); @(negedge clk); held_ff = 1; held_rew = 1; wait_c(4 * LAG);
        if (o_active !== 1'b0) $fatal(1, "fw_trick_tb: bench invalid -- the RTL entered on both buttons");
        if (f_active !== 1'b0 && !f_seek_fail) begin
            $display("fw_trick_tb: [seek] both buttons at once entered trick play"); f_seek_fail = 1;
        end
        release_all(); c_both++; settle();
        // [D10] held through `allowed` rising: enters then
        setup(); @(negedge clk); allowed = 0; wait_c(LAG); press(0); wait_c(3 * LAG);
        @(negedge clk); allowed = 1; wait_both(); body(2 * GO); release_all(); c_late++; settle();
        // [D11] no flush after the exit: TAIL_MAX ends both tails
        if (!$test$plusargs("xrun")) begin
            setup(); press(1); wait_both(); body(2 * GO); @(negedge clk); noack = 1;
            release_all(); settle();
        end
        for (g = 0; g < NGEST; g++) begin
            dir = rnd(0, 1);
            duration(d);
            case (rnd(0, 7))
                0, 1: g_release(dir, d);
                2: g_other(dir, d);
                3: g_allow(dir, d);
                4: g_dip(dir, d, rnd(0, 1));
                5: g_edge(dir, d, rnd(0, 1));
                default: begin                            // a release with no flush now and then
                    if (rnd(0, 3) == 0 && !$test$plusargs("xrun")) begin
                        setup(); press(dir); wait_both(); body(d); @(negedge clk); noack = 1;
                        release_all(); c_rel++; settle();
                    end else g_release(dir, d);
                end
            endcase
        end
        wait_c(2 * LAG);
        $display("fw_trick_tb: %0d entries (RTL %0d), %0d seeks (RTL %0d), %0d gos (RTL %0d), tails %0d flushed / %0d TAIL_MAX; worst seek lag %0d, go lag %0d (lead %0d) cycles (bound %0d)",
                 f_nent, o_nent, sq_r, sq_w, fg_w, gq_w, n_tack, n_tmax, worst_seek, worst_go, worst_go_neg, LAG);
        $display("fw_trick_tb: exits: release %0d, other %0d, allowed %0d, allowed dip %0d, button dip %0d, edge %0d, edge on its arm %0d; both %0d, late allowed %0d; tier 3 %0d",
                 c_rel, c_other, c_allow, c_dip, c_hdip, c_edge, c_edge_same, c_both, c_late, n_tier3);
        if (sq_r != sq_w && !f_seek_fail) begin $display("fw_trick_tb: [seek] %0d RTL seeks, %0d firmware", sq_w, sq_r); f_seek_fail = 1; end
        if ((gq_r != gq_w || fg_w != gq_w) && !f_go_fail) begin $display("fw_trick_tb: [go] %0d RTL gos, %0d firmware", gq_w, fg_w); f_go_fail = 1; end
        if (tq_r != tq_w && !f_tail_fail) begin $display("fw_trick_tb: [tail] %0d RTL tail ends, %0d firmware", tq_w, tq_r); f_tail_fail = 1; end
        $display("[seek] %s",   f_seek_fail ? "FAIL" : "PASS");
        $display("[go] %s",     f_go_fail   ? "FAIL" : "PASS");
        $display("[levels] %s", f_out_fail  ? "FAIL" : "PASS");
        $display("[tail] %s",   f_tail_fail ? "FAIL" : "PASS");
        $display("[seam] %s",   f_seam      ? "FAIL" : "PASS");
        $display("[ioerr] %s",  f_ioerr     ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_seek_fail | f_go_fail | f_out_fail | f_tail_fail | f_seam | f_ioerr | f_pass) $fatal(1, "fw_trick_tb: FAIL");
        // validity after the arms: it exists so a PASS cannot be vacuous, and a FAIL
        // already stands (a broken firmware starves the matched-tail counts)
        if (!$test$plusargs("xrun") && (o_nent < 20 || c_rel < 2 || c_other < 1 || c_allow < 1 || c_dip < 1 ||
            c_hdip < 1 || c_edge < 1 || c_edge_same < 1 || c_both < 1 || c_late < 1 || n_tier3 < 1 ||
            n_tack < 5 || n_tmax < 1 || gq_w < 50))
            $fatal(1, "fw_trick_tb: bench invalid -- a cause, a tier or a tail end not reached (see the counts)");
        $display("fw_trick_tb: PASS");
        $finish;
    end
endmodule
