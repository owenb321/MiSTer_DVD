// fw_ab_tb.sv -- the player firmware's A-B repeat (dvd/fw/ab.h) against dvd/ab_repeat.sv.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_b1000.hex behind dvd/fw_io.sv, wired as emu.sv wires
// it (EV_AB = the press, EV_AB_CXL = chap_pulse | stop_restart, EV_MOUNT, EV_DSI, EV_FLUSH,
// IN_SCR_FLAGS' in_title / menu_nav / tm_title, IN_TRK_CUR = dsi_nv_pck_lbn; the jump fire
// fed back as EV_JUMP, as jmp_fire is). dvd/ab_repeat.sv runs beside it on the same inputs
// and is the oracle (its in_title = scrub_in_title & cell_ready & ~menu_nav, emu's old
// expression; tools/check_fw_io_wiring.py pins the emu side).
// The script plays a title: VOBU commits that move the playhead forward, presses, cancels
// of each kind, in_title dropping on each of its three terms, flushes (a user seek: the
// table goes stale, a press then is ignored), and a press in "A set" at or before A (a
// re-mark). Each RTL loop-back is answered as the reader would: optionally one more commit
// past B before the seek lands (the lockout), a flush, then a commit near A. The reader
// answers the ORACLE's fire, so a broken firmware cannot steer the script.
// Every stimulus event is >= LAG from the last (ab.h's accepted differences are all "a
// pass late" or "two events in one pass"), so a value the firmware shows must be one the
// RTL showed within LAG.
// Scored with !== throughout; each arm printed as "[arm] PASS/FAIL", $fatal on any FAIL.
//   [jump]   every RTL loop-back is matched by one firmware PULSE_AB_FIRE, in order, within
//            LAG, with the same base and offset on OUT_DPAD_BASE/OFF at the strobe (base -
//            off = A); none extra
//   [state]  OUT_DPAD [16:15] is a state the RTL held within the last LAG cycles
//   [evt]    every RTL state-change pulse is matched by one PULSE_AB_EVT, in order, within
//            LAG; none extra
//   [seam]   at PULSE_AB_EVT the state word already shows the RTL's new state (the HUD
//            reads ab_state at ab_evt); at PULSE_AB_FIRE the direction bit reads 0
//            (backward: scrub_ctrl's 1 is forward, the bug ab_repeat.sv's header records)
//   [ioerr]  the firmware never touches an address outside fw_io's map
//   [pass]   fw_pass.svh: no main-loop pass over the 5,400-cycle budget
//   [xmem]   ab_press runs from the XMEM window (the 4c pilot: fw_xmem_bm.svh counts line
//            misses), and with IN_SYS's xok low a press does nothing: no PULSE_AB_EVT (the
//            oracle's press is masked by xok too, so [state]/[evt] hold it to "ignored")
// Bench validity ($fatal, unless +xrun): >= 8 loop-backs, a lockout commit, a re-mark, a
// clear while armed, a stale-table press, and a cancel from each source reached.
`timescale 1ns/1ps
module fw_ab_tb;
    parameter FW_HEX = "dvd/fw/player_b1000.hex";
    parameter LAG    = 10800;           // cycles: 2 x the pass budget (fw_pass.svh)
    parameter NSTEP  = 500;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg        press = 0, cxl = 0, mount = 0, dsi = 0, flush = 0;
    reg        it = 1, tm = 1, mn = 0;     // scrub_in_title, cell_ready (tm_title), menu_nav
    reg        xok = 1;                    // IN_SYS [0]: the XMEM image verified
    reg [31:0] cur = 32'd1000;

    // ---- the oracle ----
    wire        o_fire, o_dir, o_evt;  wire [31:0] o_base, o_off;  wire [1:0] o_state;
    ab_repeat oracle (.clk(clk), .rst_n(~rst), .ab_edge(press & xok), .in_title(it & tm & ~mn),
        .cur_rbn(cur), .dsi_commit(dsi), .nav_flush(flush), .cancel(mount | cxl),
        .jump_fire(o_fire), .jump_base(o_base), .jump_off(o_off), .jump_dir(o_dir),
        .state_o(o_state), .evt(o_evt));

    // ---- the firmware (emu.sv's wiring, io.h's slots) ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [22*32-1:0] out_flat;  wire [15:0] pulse;  wire io_err;
    wire        f_fire = pulse[12], f_evt = pulse[13];
    wire        jmp = pulse[12] | pulse[3];   // jmp_fire: A-B's or the D-pad's
    wire [29*32-1:0] in_flat = {
        cur,                                                     // 28 IN_TRK_CUR
        {23{32'd0}},                                             // 27..5 idle
        {29'd0, tm, mn, it},                                     //  4 IN_SCR_FLAGS
        {3{32'd0}},                                              //  3..1
        {31'd0, xok}};                                           //  0 IN_SYS
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    // ev_pulse: {TRK_BRK, AB_CXL, AB, TOC_SKIP, DN, UP, LF, RT, CANCEL, DSI, JUMP, SEC, FLUSH, MOUNT, PTS}
    // The reader window as emu.sv has it (RW_EN=1), with no reader: every access is
    // answered at once with 0, so JOB reads "no job" and rd_pass does nothing.
    wire io_rw_stb;
    wire io_vw_stb, io_hw_stb;
    fw_io #(.NIN(36), .NOUT(22), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(), .rw_addr(), .rw_wdata(), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),   // the VM: claimed, idle
        .hw_stb(io_hw_stb), .hw_ack(io_hw_stb), .hw_rdata(32'h8000_0000),   // the HLI window: the same
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat({{7{32'd0}} /* 35..29: the status line's and the logo's */, in_flat}),
        .out_flat(out_flat),
        .ev_pulse({17'd0 /* the overlays' */, 1'b0, cxl, press, 1'b0, 5'd0, dsi, jmp, 1'b0, flush, mount, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(2'b00), .io_err(io_err));
    wire [31:0] f_word = out_flat[10*32 +: 32], f_base = out_flat[11*32 +: 32], f_off = out_flat[12*32 +: 32];
    wire  [1:0] f_state = f_word[16:15];
    wire        f_jdir = f_word[14];

    // ---- [jump] / [evt] / [seam] ----
    reg [63:0] jq [0:1023];  integer jq_t [0:1023];  integer jq_w = 0, jq_r = 0;
    reg  [1:0] eq [0:1023];  integer eq_t [0:1023];  integer eq_w = 0, eq_r = 0;
    reg f_jump = 0, f_evtf = 0, f_seam = 0, f_ioerr = 0, f_st = 0, f_xm = 0;  integer c_nox = 0;
    integer worst_j = 0, worst_e = 0, n_ffire = 0;
    integer cyc = 0;
    reg o_evt_d = 0;
    `include "fw_pass.svh"
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (o_fire) begin jq[jq_w % 1024] <= {o_base, o_off}; jq_t[jq_w % 1024] <= cyc; jq_w <= jq_w + 1; end
        o_evt_d <= o_evt;
        // the RTL's new state shows the cycle after its evt
        if (o_evt_d) begin eq[eq_w % 1024] <= o_state; eq_t[eq_w % 1024] <= cyc; eq_w <= eq_w + 1; end
        if (f_fire) begin
            n_ffire <= n_ffire + 1;
            if (jq_r >= jq_w || {f_base, f_off} !== jq[jq_r % 1024]) begin
                if (!f_jump) $display("fw_ab_tb: [jump] cycle %0d firmware fire #%0d {base %0d off %0d} vs RTL #%0d of %0d {base %0d off %0d}",
                                      cyc, jq_r, f_base, f_off, jq_r, jq_w, jq[jq_r % 1024][63:32], jq[jq_r % 1024][31:0]);
                f_jump = 1;
            end else if (cyc - jq_t[jq_r % 1024] > worst_j) worst_j = cyc - jq_t[jq_r % 1024];
            jq_r <= jq_r + 1;
            if (f_jdir !== 1'b0) begin
                if (!f_seam) $display("fw_ab_tb: [seam] cycle %0d: A-B fire with direction %b (want 0, backward)", cyc, f_jdir);
                f_seam = 1;
            end
        end
        if (jq_r < jq_w && cyc - jq_t[jq_r % 1024] > LAG) begin
            if (!f_jump) $display("fw_ab_tb: [jump] RTL loop-back #%0d (cycle %0d) not matched within %0d", jq_r, jq_t[jq_r % 1024], LAG);
            f_jump = 1;
        end
        // (an evt and the RTL's matching record may share this edge: the record lands a
        // cycle after o_evt, the firmware's evt at least a pass after it)
        if (f_evt) begin
            if (eq_r >= eq_w) begin
                if (!f_evtf) $display("fw_ab_tb: [evt] cycle %0d: firmware evt #%0d with no RTL evt", cyc, eq_r);
                f_evtf = 1;
            end else begin
                if (cyc - eq_t[eq_r % 1024] > worst_e) worst_e = cyc - eq_t[eq_r % 1024];
                if (f_state !== eq[eq_r % 1024]) begin
                    if (!f_seam) $display("fw_ab_tb: [seam] cycle %0d: evt #%0d with state %0d, the RTL's new state %0d",
                                          cyc, eq_r, f_state, eq[eq_r % 1024]);
                    f_seam = 1;
                end
            end
            eq_r <= eq_r + 1;
        end
        if (eq_r < eq_w && cyc - eq_t[eq_r % 1024] > LAG) begin
            if (!f_evtf) $display("fw_ab_tb: [evt] RTL evt #%0d (cycle %0d) not matched within %0d", eq_r, eq_t[eq_r % 1024], LAG);
            f_evtf = 1;
        end
        if (io_err !== 1'b0 && !f_ioerr) begin f_ioerr = 1; $display("fw_ab_tb: [ioerr] unmapped access"); end
        if (f_evt && !xok) begin if (!f_xm) $display("fw_ab_tb: [xmem] cycle %0d: an A-B evt with the XMEM image unverified", cyc); f_xm = 1; end
        if (io.ev_ovr !== 32'd0) $fatal(1, "fw_ab_tb: bench invalid -- event overrun %b", io.ev_ovr);
    end

    // ---- [state]: the firmware's state is one the RTL held in the last LAG cycles ----
    reg  [1:0] hv [0:31];  integer hend [0:31];  integer hp = 0, fidx = 0, i, j;
    reg  [1:0] rprev = 0, fprev = 0;  reg bad;
    initial begin
        for (i = 0; i < 32; i++) begin hv[i] = 2'bx; hend[i] = -1; end
        hv[0] = 0; hend[0] = 0;
    end
    always @(posedge clk) if (!rst) begin
        if (o_state !== rprev) begin
            hend[hp] = cyc; hp = (hp + 1) % 32; hv[hp] = o_state; hend[hp] = 0; rprev = o_state;
        end
        bad = 0;
        if (f_state !== fprev) begin
            fidx = -1;
            for (i = 0; i < 32; i++) begin
                j = (hp - i + 32) % 32;
                if (fidx < 0 && hv[j] === f_state && hend[j] >= 0 && (hend[j] == 0 || cyc - hend[j] <= LAG)) fidx = j;
            end
            if (fidx < 0) begin bad = 1; fidx = hp; end
            fprev = f_state;
        end else if (f_state === o_state) begin
            fidx = hp;
        end else if (hv[fidx] !== f_state || (hend[fidx] != 0 && cyc - hend[fidx] > LAG)) begin
            bad = 1;
            fprev = 2'bx;
        end
        if (bad) begin
            if (!f_st) $display("fw_ab_tb: [state] cycle %0d: firmware state %0d, RTL %0d", cyc, f_state, o_state);
            f_st = 1;
        end
    end

    // ---- the script ----
    integer seed = 32'h0ab5;
    integer s, k, handled = 0;
    integer c_lock = 0, c_remark = 0, c_clear = 0, c_stale = 0, c_cxl = 0, c_mount = 0,
            c_it = 0, c_tm = 0, c_mn = 0, c_flush = 0, c_mark = 0;
    reg stale = 0;                       // a flush since the last commit
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction
    task automatic gap(); wait_c(rnd(LAG + 500, 3 * LAG)); endtask
    task automatic pulse1(input integer which);   // 0 press 1 cxl 2 mount 3 flush
        begin
            @(negedge clk);
            case (which) 0: press = 1; 1: cxl = 1; 2: mount = 1; default: flush = 1; endcase
            @(negedge clk); press = 0; cxl = 0; mount = 0; flush = 0;
        end
    endtask
    task automatic commit(input [31:0] v);
        begin @(negedge clk); cur = v; dsi = 1; @(negedge clk); dsi = 0; stale = 0; end
    endtask
    task automatic do_press();
        begin
            if (stale) c_stale++;
            else if (o_state == 2'd2) c_clear++;
            else if (o_state == 2'd1 && cur <= oracle.pt_a) c_remark++;
            else c_mark++;
            pulse1(0);
        end
    endtask
    // the reader answers the oracle's loop-back: maybe one more commit past B before the
    // seek lands, then the flush, then the landing near A
    task automatic loop_back();
        reg [31:0] a;
        begin
            a = jq[handled % 1024][63:32] - jq[handled % 1024][31:0];
            handled++;
            wait_c(LAG + 500);
            if (rnd(0, 2) == 0) begin commit(cur + rnd(1, 300)); c_lock++; gap(); end
            pulse1(3); stale = 1; gap();
            commit(a + rnd(0, 200)); gap();
        end
    endtask

    initial begin
        wait_c(4); rst = 0;
        wait_c(2 * LAG);
        commit(cur); gap();
        // [D1] mark A, mark B, play into B: a loop-back, its lockout commit, and a re-loop
        do_press(); gap();
        commit(cur + 400); gap();
        do_press(); gap();
        for (k = 0; k < 6; k++) begin
            commit(cur + 150); gap();
            while (handled < jq_w) loop_back();
        end
        // [D2] a press while armed clears; [D3] a stale-table press is ignored
        do_press(); gap();
        pulse1(3); stale = 1; gap(); do_press(); gap(); commit(cur + 100); gap();
        // [D4] A, then a press at or before A re-marks it
        do_press(); gap(); pulse1(3); stale = 1; gap(); commit(cur - 300); gap(); do_press(); gap();
        for (s = 0; s < NSTEP; s++) begin
            while (handled < jq_w) loop_back();
            k = rnd(0, 99);
            if (k < 64) commit(cur + rnd(40, 300));
            else if (k < 64 + (o_state == 2'd2 ? 6 : 14)) do_press();
            else if (k < 82) begin                       // a user seek: flush, maybe a press, land
                pulse1(3); stale = 1; c_flush++; gap();
                if (rnd(0, 2) == 0) begin do_press(); gap(); end
                commit(rnd(0, 1) ? cur + rnd(0, 2000) : (cur > 2500 ? cur - rnd(0, 2000) : cur + rnd(0, 500)));
            end
            else if (k < 85) begin pulse1(1); c_cxl++; end
            else if (k < 87) begin pulse1(2); c_mount++; end
            else if (k < 96) begin                       // in_title drops on one term
                @(negedge clk);
                case (rnd(0, 2)) 0: begin it = 0; c_it++; end 1: begin tm = 0; c_tm++; end default: begin mn = 1; c_mn++; end endcase
                gap();
                if (rnd(0, 1)) begin do_press(); gap(); end
                @(negedge clk); it = 1; tm = 1; mn = 0;
            end
            else if (cur > 600) commit(cur - rnd(1, 500));   // a commit behind (a re-mark chance)
            gap();
        end
        while (handled < jq_w) loop_back();
        // [xmem]: the image unverified -- presses in every state must do nothing
        @(negedge clk); xok = 0; gap();
        for (k = 0; k < 6; k++) begin pulse1(0); c_nox++; gap(); commit(cur + rnd(40, 300)); gap(); end
        @(negedge clk); xok = 1; gap();
        while (handled < jq_w) loop_back();
        wait_c(3 * LAG);
        if (xm_miss < 1) begin $display("fw_ab_tb: [xmem] no XMEM line miss: ab_press did not run from the window"); f_xm = 1; end
        $display("fw_ab_tb: %0d loop-backs (firmware %0d), %0d evts (firmware %0d); worst lag jump %0d evt %0d (bound %0d)",
                 jq_w, n_ffire, eq_w, eq_r, worst_j, worst_e, LAG);
        $display("fw_ab_tb: marks %0d, re-marks %0d, clears %0d, stale presses %0d, lockout commits %0d, flushes %0d; cancels: chap/stop %0d, mount %0d, in_title %0d, cell_ready %0d, menu_nav %0d",
                 c_mark, c_remark, c_clear, c_stale, c_lock, c_flush, c_cxl, c_mount, c_it, c_tm, c_mn);
        if (jq_r != jq_w && !f_jump) begin $display("fw_ab_tb: [jump] %0d RTL loop-backs, %0d firmware", jq_w, jq_r); f_jump = 1; end
        if (eq_r != eq_w && !f_evtf) begin $display("fw_ab_tb: [evt] %0d RTL evts, %0d firmware", eq_w, eq_r); f_evtf = 1; end
        $display("[jump] %s",  f_jump  ? "FAIL" : "PASS");
        $display("[state] %s", f_st    ? "FAIL" : "PASS");
        $display("[evt] %s",   f_evtf  ? "FAIL" : "PASS");
        $display("[seam] %s",  f_seam  ? "FAIL" : "PASS");
        $display("[ioerr] %s", f_ioerr ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        $display("[xmem] %s (%0d line misses, %0d presses unverified)", f_xm ? "FAIL" : "PASS", xm_miss, c_nox);
        if (f_jump | f_st | f_evtf | f_seam | f_ioerr | f_pass | f_xm) $fatal(1, "fw_ab_tb: FAIL");
        if (!$test$plusargs("xrun") && (jq_w < 8 || c_lock < 1 || c_remark < 1 || c_clear < 3 || c_stale < 1 ||
            c_cxl < 1 || c_mount < 1 || c_it < 1 || c_tm < 1 || c_mn < 1))
            $fatal(1, "fw_ab_tb: bench invalid -- a case not reached (see the counts)");
        $display("fw_ab_tb: PASS");
        $finish;
    end
endmodule
