// fw_hli_tb.sv -- the menus' buttons as firmware (dvd/fw/hli.h behind dvd/nav_pci.sv) against
// the RTL that decided them until 2026-12-26 (bench/dvd/ref/nav_pci_hw.sv), on one generated
// stream of NAV packets, keys and clock moves. docs/firmware_model.md §4n.
//
// Two builds of the same bench:
//   default     hli.h compiled natively on the window (hli_box.sv): long runs, its mutations
//   +define+HLI_CPU   the real image on the real CPU behind fw_io, as emu.sv wires it: the
//               latency, the pass budget, the other firmware beside it
//
// What is compared (scored with !==):
//   [event]  the ordered list of what a player or the VM sees happen: an HLI arms {buttons, its
//            window's start}, a menu goes dark, the selection moves {to}, a button fires {command,
//            button}, a re-judge {verdict, window}, a fallback promotion. Same list, each within LAG
//   [state]  LAG after every stimulus: lit, rectangle, colour, selection, armed, pending, seen,
//            button count, vobu_s_ptm
//   [early]  hli_seen and btns_pend never read 0 while the RTL's has read 1 for the whole last
//            LAG, nor fall between a commit and the slot it goes to
//   [reset]  a reset darkens the menu in its own cycle, and an interrupted pass cannot relight it
//   [ovr]    no commit is dropped at the script's spacing, nor when packets come back to back and
//            the stream honours pci_hold; a stream that does not raises hli_ovr, and a firmware
//            that never answers delays the stream for a bounded time and raises it
//   [ioerr] [pass]   (CPU build) as in the other fw_*_tb.sv
// Every stimulus keeps clear of the RTL's own due times by LAG: two things inside one pass have no
// single right order, and the firmware's is §4n's.
// Bench validity ($fatal): each event kind and each input is reached a minimum number of times.
`ifndef HLI_CPU
`include "bench/dvd/hli_box.sv"
`endif
`timescale 1ns/1ps
module fw_hli_tb;
    parameter FW_HEX = "dvd/fw/player_b1000.hex";
    parameter NSTEP  = 4000;
    parameter SEED   = 1;
    parameter CLKP   = 3;                 // clk per 90 kHz tick (300 on the board)
`ifdef HLI_CPU
    parameter LAG    = 32400;             // 6 x the pass budget (fw_pass.svh), one kind of work a pass:
                                          // seen, judged, filed, brought up, its button, + the one under way
`else
    parameter LAG    = 1200;              // a pass is bus accesses only
`endif
    localparam FB = 270000, FLASH = 160000;   // player_b1000's HLI_FALLBACK, HLI_FLASH
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg         rn = 0;
    reg   [7:0] pb = 0;  reg pv = 0, pf = 0;
    reg  [32:0] stc = 33'd1_000_000;  integer cdiv = 0;  reg run = 1;
    reg         dw = 1;  reg [1:0] dm = 0;
    reg         live = 0, settled = 0, fresh = 1, reanch = 0, keep = 0;
    reg         frc = 0, num = 0;  reg [5:0] frc_b = 0, num_b = 0, hlb = 0;
    reg   [4:0] key = 0;                  // {act, rt, lf, dn, up}
    always @(posedge clk) if (run) begin
        if (cdiv == CLKP - 1) begin cdiv <= 0; stc <= stc + 33'd1; end else cdiv <= cdiv + 1;
    end

`define NP_IN .clk(clk), .rst_n(rn), .pci_byte(pb), .pci_valid(pv), .pci_frame_start(pf), .stc(stc), \
        .disp_wide(dw), .disp_mode(dm), .video_live(live), .menu_settled(settled), .stc_fresh(fresh), \
        .stc_reanchor(reanch), .sel_force(frc), .sel_force_btn(frc_b), .hl_btnn(hlb), .keep_sel(keep), \
        .num_sel(num), .num_btn(num_b), .nav_up(key[0]), .nav_dn(key[1]), .nav_lf(key[2]), \
        .nav_rt(key[3]), .nav_act(key[4])
`define NP_OUT(p) .hl_on(p``on), .hl_x1(p``x1), .hl_x2(p``x2), .hl_y1(p``y1), .hl_y2(p``y2), \
        .hl_coli(p``col), .btn_cmd(p``cmd), .btn_cmd_valid(p``act), .btns_armed(p``arm), .btns_pend(p``pend), \
        .btn_sel(p``sel), .user_move(p``move), .dbg_btn_ns(p``ns), .hli_seen(p``seen), .hli_arm(p``hli), \
        .dbg_h_sptm(p``hs), .dbg_rj(p``rj), .dbg_rj_ok(p``rjok), .dbg_fb_promo(p``fb), \
        .dbg_nxt_sptm(p``nsp), .vobu_sptm(p``vp)
`define NP_WIRES(p) wire p``on, p``act, p``arm, p``pend, p``move, p``seen, p``hli, p``rj, p``rjok, p``fb; \
        wire [9:0] p``x1, p``x2, p``y1, p``y2; wire [31:0] p``col, p``hs, p``nsp, p``vp; \
        wire [63:0] p``cmd; wire [5:0] p``sel, p``ns;
    `NP_WIRES(o_)
    `NP_WIRES(f_)
    nav_pci_hw #(.PROMOTE_FALLBACK(FB), .ACT_FLASH(FLASH)) oracle (`NP_IN, `NP_OUT(o_));

    wire        ovr, phold;
`ifdef HLI_CPU
    wire        hw_stb, hw_ack, hw_we;  wire [13:2] hw_a;  wire [31:0] hw_wd, hw_rd;
    nav_pci dut (`NP_IN, `NP_OUT(f_), .hw_stb(hw_stb), .hw_we(hw_we), .hw_addr(hw_a), .hw_wdata(hw_wd),
        .hw_ack(hw_ack), .hw_rdata(hw_rd), .hw_want(), .pci_hold(phold), .hli_ovr(ovr));
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack, io_err;
    wire        io_rw_stb, io_vw_stb;
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    fw_io #(.NIN(36), .NOUT(22), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(hw_we), .rw_addr(hw_a), .rw_wdata(hw_wd), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),   // the VM: claimed, idle
        .hw_stb(hw_stb), .hw_ack(hw_ack), .hw_rdata(hw_rd),
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat({{35{32'd0}}, 32'd1}),
        .out_flat(), .ev_pulse(32'd0), .pulse_out(), .ev_dat(96'd0), .cap_in(2'b00), .io_err(io_err));
    wire hbx_stb = hw_stb;
`else
    wire io_err = 1'b0;
    `HLI_BOX(clk)
    nav_pci dut (.hw_stb(hbx_stb), .hw_we(hbx_we), .hw_addr(hbx_addr), .hw_wdata(hbx_wdata),
        .hw_ack(hbx_ack), .hw_rdata(hbx_rdata), .hw_want(), .pci_hold(phold), .hli_ovr(ovr), `NP_IN, `NP_OUT(f_));
`endif

    integer cyc = 0;
    reg e_event = 0, e_state = 0, e_early = 0, e_reset = 0, e_ovr = 0, e_ioerr = 0;
`ifdef HLI_CPU
    `include "fw_pass.svh"
`endif
    // ---- [event] ----
    // kind 1 dark, 2 fallback, 3 arm, 4 move, 5 fire, 6 re-judge. In one cycle: in that order.
    localparam QN = 4096;
    reg [79:0] oq [0:QN-1], fq [0:QN-1];
    integer    ot [0:QN-1], ft [0:QN-1];
    integer    ow = 0, fw = 0, qr = 0, worst = 0, t_m = 0;
    integer    n_k [0:6];
    reg        o_armd = 0, f_armd = 0, burst = 0, hli_o = 0;
    reg [32:0] o_fbd = 0;  reg [33:0] o_rjd = 0;
    task oput(input [79:0] v); begin if ($test$plusargs("trace")) $display("%0d   RTL %h", cyc, v); oq[ow % QN] = v; ot[ow % QN] = cyc; ow = ow + 1; n_k[v[79:76]] = n_k[v[79:76]] + 1; end endtask
    task fput(input [79:0] v); begin if ($test$plusargs("trace")) $display("%0d    FW %h", cyc, v); fq[fw % QN] = v; ft[fw % QN] = cyc; fw = fw + 1; end endtask
    integer q;
    initial for (q = 0; q < 7; q = q + 1) n_k[q] = 0;
    always @(posedge clk) begin
        cyc = cyc + 1;
        if (!rn) begin
            // the reset ends both lists: nothing before it may show after it
            if (ow != fw && !burst && cyc - ot[(ow > fw ? fw : ow) % QN] > LAG && ow > fw) begin
                if (!e_event) $display("fw_hli_tb: [event] cycle %0d: RTL event %h never matched", cyc, oq[fw % QN]);
                e_event = 1;
            end
            ow = 0; fw = 0; qr = 0; o_armd = 0; f_armd = 0; o_fbd = 0; o_rjd = 0;
        end else if (!burst) begin
            if (o_armd && !o_arm) oput({4'd1, 76'd0});
            if (f_armd && !f_arm) fput({4'd1, 76'd0});
            // (the RTL's fb and rj are combinational, a cycle ahead of its registered arm)
            if (o_fbd[32]) oput({4'd2, 44'd0, o_fbd[31:0]});
            if (f_fb)   fput({4'd2, 44'd0, f_nsp});
            if (o_hli)  hli_o = 1;
            if (f_hli)  fput({4'd3, 38'd0, f_ns, f_hs});
            if (o_move) oput({4'd4, 70'd0, o_sel});
            if (f_move) fput({4'd4, 70'd0, f_sel});
            if (o_act)  oput({4'd5, 6'd0, o_sel, o_cmd});
            if (f_act)  fput({4'd5, 6'd0, f_sel, f_cmd});
            if (o_rjd[33]) oput({4'd6, 43'd0, o_rjd[32:0]});
            if (f_rj)   fput({4'd6, 43'd0, f_rjok, f_nsp});
            if (hli_o) begin oput({4'd3, 38'd0, o_ns, o_hs}); hli_o = 0; end
            o_armd = o_arm; f_armd = f_arm;
            o_fbd = {o_fb, o_nsp}; o_rjd = {o_rj, o_rjok, o_nsp};
            while (qr < ow && qr < fw) begin
                if (oq[qr % QN] !== fq[qr % QN]) begin
                    if (!e_event) $display("fw_hli_tb: [event] #%0d: firmware %h (cycle %0d), RTL %h (cycle %0d)",
                                           qr, fq[qr % QN], ft[qr % QN], oq[qr % QN], ot[qr % QN]);
                    e_event = 1;
                end
                if (ft[qr % QN] - ot[qr % QN] > worst) worst = ft[qr % QN] - ot[qr % QN];
                qr = qr + 1; t_m = cyc;
            end
            // (LAG from the event, or from the one before it: the RTL does several in as many cycles)
            if ((qr < ow && cyc - ot[qr % QN] > LAG && cyc - t_m > LAG) || (qr < fw && cyc - ft[qr % QN] > LAG)) begin
                if (!e_event) $display("fw_hli_tb: [event] cycle %0d: %s event %h unmatched after %0d cycles", cyc,
                                       qr < ow ? "RTL" : "firmware", qr < ow ? oq[qr % QN] : fq[qr % QN], LAG);
                e_event = 1;
                qr = ow > fw ? ow : fw; ow = qr; fw = qr;       // resynchronise: one report
            end
        end
        if (!rst && io_err !== 1'b0) e_ioerr = 1;
    end
    // ---- [early] ----
    integer s_hi = 0, p_hi = 0;  reg early_q = 0;
    always @(posedge clk) begin
        s_hi = (rn && o_seen) ? s_hi + 1 : 0;
        p_hi = (rn && o_pend) ? p_hi + 1 : 0;
        // the commit itself is visible in logic: no pass's grace once the bank is latched
        // (one cycle on, and not while the firmware is an event AHEAD: its fallback second can end up
        // to a pass before the RTL's, and then the slot it emptied is still pending there)
        early_q <= !burst && ((s_hi > 2 && f_seen !== 1'b1 && (s_hi > LAG || (dut.cm_v && dut.cm_multi))) ||
                       (p_hi > 2 && f_pend !== 1'b1 && (p_hi > LAG || (dut.cm_v && dut.cm_btn))));
        if (early_q && !burst && !(fw > ow) && ((o_seen && f_seen !== 1'b1) || (o_pend && f_pend !== 1'b1))) begin
            if (!e_early) $display("fw_hli_tb: [early] cycle %0d: seen %b/%b pend %b/%b (RTL/firmware)", cyc, o_seen, f_seen, o_pend, f_pend);
            e_early = 1;
        end
    end

    // ★ A bug of the RTL's, not ported: two pendings promoted within one button fetch (a menu
    // settling with both slots due) lose the second fetch_req, and the second menu shows the first
    // one's rectangle and fires its command. Counted; the script then resets both sides.
    integer hl_at = -1000, n_race = 0;  reg o_race = 0;
    always @(posedge clk) if (!rn) o_race <= 0; else if (o_hli) begin
        if (cyc - hl_at < 40) begin o_race <= 1; n_race = n_race + 1; end
        hl_at = cyc;
    end else if (hl_at > 0 && cyc - hl_at < 40 && !o_arm) o_race <= 1;
    // (dark again before its button is in: the RTL never applies that menu's forced activate)

    // ---- [state] ----
    task check(input integer where);
        if (f_on !== o_on || f_arm !== o_arm || f_sel !== o_sel || f_pend !== o_pend || f_seen !== o_seen ||
            f_vp !== o_vp || (o_on && (f_ns !== o_ns || f_x1 !== o_x1 || f_x2 !== o_x2 || f_y1 !== o_y1 ||
                                       f_y2 !== o_y2 || f_col !== o_col))) begin
            if (!e_state) $display("fw_hli_tb: [state] cycle %0d (step kind %0d): firmware on %b sel %0d ns %0d pend %b seen %b rect %0d,%0d,%0d,%0d col %h vobu %h; RTL on %b sel %0d ns %0d pend %b seen %b rect %0d,%0d,%0d,%0d col %h vobu %h",
                cyc, where, f_on, f_sel, f_ns, f_pend, f_seen, f_x1, f_x2, f_y1, f_y2, f_col, f_vp,
                o_on, o_sel, o_ns, o_pend, o_seen, o_x1, o_x2, o_y1, o_y2, o_col, o_vp);
            if (!e_state) $display("    RTL colour pair %h %h, flash %0d left, group %0d, disp %b", oracle.coli_sel, oracle.coli_act, oracle.act_tmr, oracle.grp_q, {dm, dw});
            e_state = 1;
        end
    endtask

    // ---- the script ----
    reg [31:0] seed;
    // xorshift32: `$random(seed)` is a poor generator (its next value follows from
    // this one, and whole step kinds never came up)
    function automatic [31:0] rr(input dummy);
        seed = seed ^ (seed << 13); seed = seed ^ (seed >> 17); seed = seed ^ (seed << 5); rr = seed;
    endfunction
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + (rr(0) >> 4) % (hi - lo + 1);
    endfunction
    task wait_c(input integer n); repeat (n) @(posedge clk); endtask
    // clear of everything the RTL is about to do on its own (LAG either way)
    localparam LT = LAG / CLKP + 2;
    integer more = 0;                    // cycles of extra room, for a stimulus that holds the firmware
    function near(input [31:0] p); integer d; begin d = $signed(stc[31:0] - p); near = d > -LT - more / CLKP && d < LT; end endfunction
    function clear_of_rtl(input dummy);
        clear_of_rtl = !((oracle.nxt_v && near(oracle.nxt_sptm)) || (oracle.nx2_v && near(oracle.nx2_sptm)) ||
            (oracle.off_v && near(oracle.off_sptm)) || (oracle.pend_age > FB - 2 * LAG - more) ||
            (oracle.rj_cnt != 0 && oracle.rj_cnt < LAG + more) || (oracle.act_tmr != 0 && oracle.act_tmr < 2 * LAG + more) ||
            // the horizon's edge, where the timer starts to run
            (oracle.nxt_v && near(oracle.nxt_sptm - 32'd360000)));
    endfunction
    task gap();                          // the last stimulus has settled; the next is in the clear
        integer g, q_ok;
        begin
            wait_c(LAG + 40);
            g = 0;                       // in the clear for a whole LAG: the RTL going first
            q_ok = 0;                    // ends its own "near", and the firmware still has to follow
            while (q_ok < LAG && g < 40 * LAG) begin
                q_ok = clear_of_rtl(0) && qr >= ow ? q_ok + 16 : 0;
                wait_c(16); g = g + 16;
            end
        end
    endtask

    reg [7:0] pk [0:1023];
    reg [31:0] last_s = 0;  reg [31:0] w_sptm;  reg [1:0] w_ss;  integer w_ns;
    task build();                        // a packet: the fields random, the shapes a disc's
        integer i, b, g, r;
        begin
            for (i = 0; i < 1024; i = i + 1) pk[i] = rr(0);
            r = rnd(0, 99);
            w_ss = r < 14 ? 0 : r < 50 ? 1 : r < 88 ? 2 : 3;
            r = rnd(0, 99);              // the window: the last one again, just ahead, far, behind
            if (r < 40 && last_s != 0) w_sptm = last_s;
            else if (r < 78) w_sptm = stc[31:0] + rnd(LT * 2, 60000);
            else if (r < 84) w_sptm = stc[31:0] + rnd(200000, 500000);
            else if (r < 94) w_sptm = stc[31:0] - rnd(LT * 2, 30000);
            else w_sptm = stc[31:0] - rnd(60000, 90000);
            last_s = w_sptm;
            {pk['h0C], pk['h0D], pk['h0E], pk['h0F]} = w_ss == 0 ? stc[31:0] + rnd(-9000, 40000) : w_sptm - rnd(0, 9000);
            pk['h61][1:0] = w_ss;
            {pk['h62], pk['h63], pk['h64], pk['h65]} = w_sptm;
            if (rnd(0, 3) == 0) {pk['h66], pk['h67], pk['h68], pk['h69]} = 32'hFFFFFFFF;
            else if (rnd(0, 5) == 0) {pk['h66], pk['h67], pk['h68], pk['h69]} = 32'hFFFFFF7F;
            g = rnd(0, 3);
            pk['h6E] = {2'd0, g[1:0], 1'b0, rtype(0)};
            pk['h6F] = {1'b0, rtype(0), 1'b0, rtype(0)};
            b = g == 3 ? 12 : g == 2 ? 18 : 36;
            w_ns = rnd(0, 19) == 0 ? 0 : rnd(0, 3) == 0 ? b : rnd(1, 8);
            pk['h71][5:0] = w_ns;
            pk['h74][5:0] = rnd(0, 2) == 0 ? rnd(1, 9) : 0;
            pk['h75][5:0] = rnd(0, 2) == 0 ? rnd(1, 9) : 0;
            for (i = 0; i < 36; i = i + 1) begin
                pk['h8E + 18 * i + 3][7:6] = rnd(0, 3) == 0 ? 2'd1 : rnd(0, 3);   // auto-action
                for (r = 6; r < 10; r = r + 1) pk['h8E + 18 * i + r][5:0] = rnd(0, 9) == 0 ? rnd(0, 40) : rnd(0, w_ns);
            end
        end
    endtask
    function [2:0] rtype(input dummy);
        case (rnd(0, 5)) 0: rtype = 3'd0; 1: rtype = 3'd1; 2: rtype = 3'd2; 3: rtype = 3'd4; 4: rtype = 3'd6; default: rtype = 3'd3; endcase
    endfunction
    reg sync_take = 0, hold_cm = 0, honour = 1;  integer n_sync = 0, n_ack2 = 0, n_held = 0, w_held = 0;
    task feed(input integer holes);
        integer i;
        begin
            for (i = 0; i < 980; i = i + 1) begin
                @(negedge clk);
                if (honour && !sync_take && phold !== 1'b0) begin   // as the demux's input does
                    q = 0; pv = 0; pf = 0;
                    while (phold !== 1'b0 && q < 300000) begin @(negedge clk); q = q + 1; end
                    n_held = n_held + 1; if (q > w_held) w_held = q;
                end
`ifndef HLI_CPU
                // held at its last-but-164th byte, the one that commits, for the TAKE of the one before
                if (sync_take && i == 'h315) begin
                    pv = 0; hbx.hold = 0;
                    while (dut.take !== 1'b1) @(negedge clk);
                    n_sync = n_sync + 1;
                end
                if (hold_cm && i == 'h310) hbx.hold = 1;  // the commit is seen with what follows it
`endif
                pb = pk[i]; pv = 1; pf = (i == 0);
                if (holes && rnd(0, 7) == 0) begin @(negedge clk); pv = 0; pf = 0; wait_c(rnd(0, 3)); end
            end
            @(negedge clk); pv = 0; pf = 0;
        end
    endtask
    task do_reset();
        integer w;
        begin
            w = rnd(0, 400);             // anywhere in whatever pass is running
            wait_c(w);
            hlb = rnd(0, 2) == 0 ? 0 : rnd(1, 36);
            @(negedge clk); rn = 0; #1;
            if (f_on !== 1'b0 || f_arm !== 1'b0 || f_act !== 1'b0 || f_seen !== 1'b0 || f_pend !== 1'b0) e_reset = 1;
            wait_c(rnd(1, 6)); @(negedge clk); rn = 1;
            // a pass that was half way through must not relight the old menu
            for (w = 0; w < LAG; w = w + 1) begin
                @(posedge clk); #1;
                if (f_on !== 1'b0 || f_act !== 1'b0) begin
                    if (!e_reset) $display("fw_hli_tb: [reset] cycle %0d: lit after a reset", cyc);
                    e_reset = 1;
                end
            end
        end
    endtask

    task reanchor();
        begin
            @(negedge clk); reanch = 1; @(negedge clk); reanch = 0;
`ifndef HLI_CPU
            hbx.hold = 0;
`endif
            wait_c(rnd(1, 700)); @(negedge clk);     // the value crosses after the pulse
            stc = rnd(0, 1) ? (oracle.nxt_v ? {1'b0, oracle.nxt_sptm + rnd(-20000, 14000)} : stc + rnd(-90000, 90000)) : stc + rnd(-300000, 300000);
            // off RJ_TOL's edge, for both slots, when the re-judge looks
            for (q = 0; q < 3; q = q + 1) begin
                if (oracle.nxt_v && near(oracle.nxt_sptm + 32'd9000 - oracle.rj_cnt / CLKP)) stc = stc + 3 * LT;
                if (oracle.nx2_v && near(oracle.nx2_sptm + 32'd9000 - oracle.rj_cnt / CLKP)) stc = stc + 3 * LT;
            end
        end
    endtask

    integer s, k, c_in [0:15], sb;
    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = SEED;
        seed = seed * 7919 + 17;
        for (k = 0; k < 16; k = k + 1) c_in[k] = 0;
        wait_c(4); rst = 0; wait_c(4); rn = 1;
        wait_c(4 * LAG + 20000);
        for (s = 0; s < NSTEP; s = s + 1) begin
            k = rnd(0, 99);
            if      (k < 36) begin build(); feed(rnd(0, 3) == 0); k = 0; end
            // ---- overlaps a pass can hold, which the RTL took a cycle apart ----
            else if (k < 40) begin       // a commit waits when the clock leaves its timeline, or the menu parks
                build();
                if (rnd(0, 1)) begin     // ... half of them due already, as they arrive
                    w_ss = rnd(0, 2);
                    w_sptm = stc[31:0] - rnd(LT * 2, 30000);
                    pk['h61][1:0] = w_ss;
                    {pk['h62], pk['h63], pk['h64], pk['h65]} = w_sptm;
                    {pk['h0C], pk['h0D], pk['h0E], pk['h0F]} = w_sptm;
                end
                hold_cm = 1; feed(0); hold_cm = 0;
                if (rnd(0, 1)) reanchor();
                else begin @(negedge clk); settled = 1; wait_c(8); @(negedge clk); settled = 0; end
`ifndef HLI_CPU
                hbx.hold = 0;
`endif
                k = 12;
            end
            else if (k < 43) begin       // a key in the very cycle the last one is acknowledged
                // (Select first: the RTL drops a key that lands inside a move's button fetch)
                if (rnd(0, 1)) begin     // ... or both before the firmware looks: the old button fires, then the move
`ifndef HLI_CPU
                    hbx.hold = 1;
`endif
                    @(negedge clk); key = 5'd16; @(negedge clk); key = 0; wait_c(3);
                    @(negedge clk); key = 5'd1 << rnd(0, 3); @(negedge clk); key = 0;
`ifndef HLI_CPU
                    hbx.hold = 0;
`endif
                    q = LAG;
                end else begin
                @(negedge clk); key = 5'd16; @(negedge clk); key = 0;
                for (q = 0; q < LAG && !(dut.w_own && dut.ra == 4'd0); q = q + 1) @(negedge clk);
                if (q < LAG) begin key = 5'd1 << rnd(0, 4); @(negedge clk); key = 0; n_ack2 = n_ack2 + 1; end
                end
                k = 13;
            end
            else if (k < 45) begin       // a commit in the very cycle the last one is taken
`ifndef HLI_CPU
                more = 5000; gap(); more = 0;     // two packets long, held
                hbx.hold = 1; build(); feed(0); build(); sync_take = 1; feed(0); sync_take = 0;
`endif
                k = 14;
            end
            else if (k < 48) begin       // two packets back to back: the second waits for the first
                more = 3 * LAG; gap(); more = 0;
                build(); feed(0); build(); feed(0);
                k = 15;
            end
            else if (k < 62) begin @(negedge clk); key = 5'd1 << rnd(0, 3); @(negedge clk); key = 0; k = 1; end
            else if (k < 69) begin @(negedge clk); key = 5'd16; @(negedge clk); key = 0; k = 2; end
            else if (k < 73) begin @(negedge clk); num = 1; num_b = rnd(0, 9); @(negedge clk); num = 0; num_b = rr(0); k = 3; end
            else if (k < 77) begin @(negedge clk); frc = 1; frc_b = rnd(0, 9); @(negedge clk); frc = 0; frc_b = rr(0); k = 4; end
            else if (k < 82) begin       // the clock moves to another timeline
                reanchor(); k = 5;
            end
            else if (k < 87) begin @(negedge clk); live = rnd(0, 3) != 0; k = 6; end
            else if (k < 90) begin       // parked: a level that may fall inside one pass
                @(negedge clk); settled = 1; wait_c(rnd(0, 1) ? 8 : rnd(8, 3 * LAG)); @(negedge clk); settled = 0; k = 7;
            end
            else if (k < 92) begin @(negedge clk); fresh = rr(0); keep = rnd(0, 3) == 0; k = 8; end
            else if (k < 95) begin @(negedge clk); dw = rr(0); dm = rr(0); k = 9; end
            else if (k < 97) begin do_reset(); k = 10; end
            else begin wait_c(rnd(LAG, 100000)); k = 11; end        // time passes
            c_in[k] = c_in[k] + 1;
            if ($test$plusargs("trace")) $display("%0d step %0d kind %0d ss %0d ns %0d sptm-stc %0d keys %h num %0d frc %0d", cyc, s, k, w_ss, w_ns, $signed(w_sptm - stc[31:0]), key, num_b, frc_b);
            gap();
            if (o_race) begin do_reset(); gap(); end
            check(k);
        end
        if (ovr !== 1'b0) begin e_ovr = 1; $display("fw_hli_tb: [ovr] a commit was dropped at the script's spacing"); end
        // a burst nothing can keep up with: the flag must say so
        burst = 1;
        for (s = 0; s < 40; s = s + 1) begin build(); feed(0); end
        if (ovr !== 1'b0) begin e_ovr = 1; $display("fw_hli_tb: [ovr] 40 back-to-back packets: one was dropped although the stream waits"); end
`ifndef HLI_CPU
        // a firmware that never answers: the stream goes on after the bound, and the flag says so
        hbx.hold = 1; w_held = 0;
        for (s = 0; s < 3; s = s + 1) begin build(); feed(0); end
        if (w_held < 100000 || w_held > 200000) begin e_ovr = 1; $display("fw_hli_tb: [ovr] a dead firmware held the stream %0d cycles", w_held); end
`else
        honour = 0;                      // a stream that does not wait
        for (s = 0; s < 40; s = s + 1) begin build(); feed(0); end
`endif
        if (ovr !== 1'b1) begin e_ovr = 1; $display("fw_hli_tb: [ovr] dropped commits and no flag"); end

        $display("fw_hli_tb: %0d steps; worst event latency %0d cycles", NSTEP, worst);
        $display("fw_hli_tb: dark %0d fallback %0d arm %0d move %0d fire %0d re-judge %0d (RTL fetch races %0d)", n_k[1], n_k[2], n_k[3], n_k[4], n_k[5], n_k[6], n_race);
        for (k = 0; k < 12; k = k + 1) if (c_in[k] < NSTEP / 200 && !$test$plusargs("xrun")) $fatal(1, "fw_hli_tb: bench invalid -- input kind %0d driven %0d times", k, c_in[k]);
        for (k = 1; k < 7; k = k + 1) if (n_k[k] < NSTEP / 200 && !$test$plusargs("xrun")) $fatal(1, "fw_hli_tb: bench invalid -- event kind %0d seen %0d times", k, n_k[k]);
        for (k = 12; k < 16; k = k + 1) if (c_in[k] < NSTEP / 200 && !$test$plusargs("xrun")) $fatal(1, "fw_hli_tb: bench invalid -- overlap %0d driven %0d times", k, c_in[k]);
        if (n_ack2 < NSTEP / 400 && !$test$plusargs("xrun")) $fatal(1, "fw_hli_tb: bench invalid -- %0d keys met an ACK", n_ack2);
        $display("[event] %s", e_event ? "FAIL" : "PASS");
        $display("[state] %s", e_state ? "FAIL" : "PASS");
        $display("[early] %s", e_early ? "FAIL" : "PASS");
        $display("[reset] %s", e_reset ? "FAIL" : "PASS");
        $display("[ovr] %s", e_ovr ? "FAIL" : "PASS");
        $display("[ioerr] %s", e_ioerr ? "FAIL" : "PASS");
`ifdef HLI_CPU
        $display("[pass] %s (worst pass %0d cycles)", f_pass ? "FAIL" : "PASS", pass_worst);
        if (f_pass) e_ioerr = 1;
`endif
        if (e_event | e_state | e_early | e_reset | e_ovr | e_ioerr) $fatal(1, "fw_hli_tb: FAIL");
        $display("fw_hli_tb: PASS");
        $finish;
    end
endmodule
