// fw_dpad_tb.sv -- the player firmware's D-pad fixed-time seek against dvd/dpad_seek.sv.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player_b1000.hex (every time constant / 1000) behind
// dvd/fw_io.sv, wired as emu.sv wires it; dvd/dpad_seek.sv runs beside it with the same
// constants / 1000 on the same inputs, and is the oracle. The DSI comes from two real
// dvd/nav_dsi.sv instances fed the same synthesized packets (one table read port each:
// the oracle's and the firmware's), so the scalars change at byte 7, the table at
// 0xEE..0x18D and the commit fires at 0x191, exactly as on the board; a flush resets
// them as pipe_rst_n does (scalars cleared, table left stale). A linear source takes its
// rate from a dvd/lin_rate.sv oracle (host rate), as the firmware takes it from its own.
// Gestures: taps of every direction coalescing into one jump, L+R cancelling out, a
// flush in the window (a fresh packet later, or none: the 2 s timeout), cancels (a jump
// ack, a mount, a scrub hold, leaving the title, armed menu buttons), END_OF_CELL rungs
// (descent, the +/-1-VOBU fallback, a partial jump), saturating offsets, a 70-press
// gesture past MAXTERMS, linear files with and without a rate.
// Scored with !== throughout; each arm printed as "[arm] PASS/FAIL", $fatal on any FAIL.
//   [outcome] every outcome the RTL produces (a jump: dir, base, offset; or a failure),
//             the firmware produces, in the same order, within LAG cycles; none extra.
//             The jump's OUT words are sampled at the pulse (written before the strobe).
//   [evt]     one HUD pop per counted press, each within LAG of the RTL's
//   [hud]     pend, pend_dir, pend_n, pend_min, pend_sec: the firmware's value is one the
//             RTL held within the last LAG cycles
//   [retry]   under continuous DSI traffic (no oracle: the RTL could read a half-written
//             table, the firmware must not), every jump pairs a packet's base with THAT
//             packet's table entry (each packet's 38 entries are one value; a press that
//             lands while the resolve waits joins it, so 1..4 times the entry)
//   [ioerr]   the firmware never touches an address outside fw_io's map
// Bench validity ($fatal): no event overrun; every outcome kind and path reached.
`timescale 1ns/1ps
module fw_dpad_tb;
    parameter FW_HEX = "dvd/fw/player_b1000.hex";
    parameter LAG    = 10800;           // cycles: 2 x the pass budget (fw_pass.svh)
    parameter NGEST  = 60;
    localparam S = 1000;
    localparam COAL = 10_800_000 / S, FRESH = 54_000_000 / S;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg        rt = 0, lf = 0, up = 0, dn = 0, cancel = 0, mount = 0, flush = 0;
    reg        dvd = 1, lin_seek = 0, in_t = 1, menu_nav = 0, held = 0;
    reg        en_l = 0;  reg [15:0] host_l = 0;  reg [31:0] lin_blk = 5000;
    reg  [7:0] dsi_byte = 0;  reg dsi_valid = 0, dsi_fs = 0;
    reg        cmp_on = 1;

    // two nav_dsi on the same bytes: one read port for the oracle, one for the firmware
    wire [31:0] o_nv, o_ea, o_nx, o_pv, f_nv, f_ea, f_nx, f_pv, o_rd, f_rd;
    wire        o_commit, f_commit;  wire [5:0] o_ra, f_ra;
    nav_dsi dsi_o (.clk(clk), .rst_n(~rst & ~flush), .dsi_byte(dsi_byte), .dsi_valid(dsi_valid),
        .dsi_frame_start(dsi_fs), .dsi_nv_pck_lbn(o_nv), .dsi_vobu_ea(o_ea), .dsi_1stref_ea(),
        .dsi_vob_idn(), .dsi_c_idn(), .dsi_c_eltm(), .dsi_next_vobu(o_nx), .dsi_prev_vobu(o_pv),
        .dsi_next_video(), .dsi_prev_video(), .dsi_commit(o_commit), .tbl_raddr(o_ra), .tbl_rdata(o_rd));
    nav_dsi dsi_f (.clk(clk), .rst_n(~rst & ~flush), .dsi_byte(dsi_byte), .dsi_valid(dsi_valid),
        .dsi_frame_start(dsi_fs), .dsi_nv_pck_lbn(f_nv), .dsi_vobu_ea(f_ea), .dsi_1stref_ea(),
        .dsi_vob_idn(), .dsi_c_idn(), .dsi_c_eltm(), .dsi_next_vobu(f_nx), .dsi_prev_vobu(f_pv),
        .dsi_next_video(), .dsi_prev_video(), .dsi_commit(f_commit), .tbl_raddr(f_ra), .tbl_rdata(f_rd));
    // the serializer, checked: at each commit the scalars are the packet's
    reg [31:0] exp_nv, exp_nx;
    always @(posedge clk) if (f_commit && (f_nv !== exp_nv || f_nx !== exp_nx))
        $fatal(1, "fw_dpad_tb: bench invalid -- packet fields arrived as nv %h nx %h, sent %h %h",
               f_nv, f_nx, exp_nv, exp_nx);
    // emu.sv's dsi_busy: a packet is being parsed (first byte .. commit; a flush ends it)
    reg dsi_busy = 0;
    always @(posedge clk)
        if (rst || flush || f_commit) dsi_busy <= 1'b0;
        else if (dsi_valid && dsi_fs) dsi_busy <= 1'b1;

    // ---- the oracle ----
    wire [23:0] lr_b10;  wire lr_ok;
    lin_rate oracle_lin (.clk(clk), .rst_n(~rst), .en(en_l), .raw_mode(1'b0), .cdda_mode(1'b0),
        .cdda_fs(2'd0), .host_blk10(host_l), .mount(1'b0), .flush(1'b0), .sec_tick(1'b0),
        .vid_pts(33'd0), .vid_pts_valid(1'b0), .lin_blk(lin_blk), .total_blk(32'd4000000),
        .prev_rbn(32'd0), .prev_req(1'b0), .blk10(lr_b10), .blk10_ok(lr_ok),
        .cur_secs(), .total_secs(), .prev_secs(), .prev_ok(), .time_ok());
    wire want = in_t & held;               // emu: hold_freeze = the scrub's want vector
    wire lin_mode_w = lin_seek & ~dvd;
    wire r_fire, r_dir, r_pend, r_pdir, r_evt, r_fail;  wire [31:0] r_base, r_off;
    wire [1:0] r_n;  wire [6:0] r_min;  wire [2:0] r_sec;
    dpad_seek #(.COALESCE(COAL), .FRESH_TO(FRESH)) oracle (
        .clk(clk), .rst_n(~rst), .en(1'b1), .in_title(in_t & ~menu_nav), .dvd_mode(dvd),
        .lin_mode(lin_mode_w & lr_ok), .up_edge(up), .dn_edge(dn), .lf_edge(lf), .rt_edge(rt),
        .cancel(cancel | mount | want), .nav_flush(flush), .dsi_commit(o_commit),
        .dsi_stream(dsi_valid), .dsi_nv_pck_lbn(o_nv), .dsi_vobu_ea(o_ea),
        .dsi_next_vobu(o_nx), .dsi_prev_vobu(o_pv), .tbl_raddr(o_ra), .tbl_rdata(o_rd),
        .lin_blk(lin_blk), .lin_blk10(lr_b10), .jump_fire(r_fire), .jump_dir(r_dir),
        .jump_base(r_base), .jump_off(r_off), .pend(r_pend), .pend_dir(r_pdir), .pend_n(r_n),
        .pend_min(r_min), .pend_sec(r_sec), .pend_evt(r_evt), .pend_fail(r_fail));

    // ---- the firmware (emu.sv's wiring, io.h's slots) ----
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [14*32-1:0] out_flat;  wire [5:0] pulse;  wire io_err;  wire [10:0] ev_ovr;
    wire [31:0] cur_rbn = dvd ? f_nv : lin_blk;
    wire [31:0] lin_ctl = {15'd0, en_l, host_l};
    wire [19*32-1:0] in_flat = {
        f_rd, f_pv, f_nx, f_ea,                                  // 18..15
        32'd0, 32'd0, lin_ctl, 32'd0, 32'd0,                     // 14..10
        32'd0, 32'd0, 32'd0, 32'd0, cur_rbn,                     // 9..5
        {26'd0, dsi_busy, 1'b0, lin_seek, dvd, menu_nav, in_t},  // 4: flags
        32'd0, 32'd0, 32'd4000000, lin_blk};                     // 3..0
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0));
    fw_io #(.NIN(19), .NOUT(14), .NEV(11), .NPULSE(6), .NCAP(2), .NEVS(4), .NDAT(3)) io (
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat(in_flat),
        .out_flat(out_flat),
        .ev_pulse({dn, up, lf, rt, cancel, f_commit, 1'b0, 1'b0, flush, mount, 1'b0}),
        .pulse_out(pulse), .ev_dat({lin_blk, 64'd0}), .cap_in({1'b0, want}), .io_err(io_err));
    assign ev_ovr = io.ev_ovr;
    assign f_ra = out_flat[13*32 +: 6];
    wire [31:0] f_hud = out_flat[10*32 +: 32], f_base = out_flat[11*32 +: 32], f_off = out_flat[12*32 +: 32];
    wire f_fire = pulse[3], f_evt = pulse[4], f_fail = pulse[5];
    // [seam]: the pend bit is still set in the cycle before each fire. emu's time-seek
    // latch reads seek_time's registered prev_ok at dpad_jump_fire, and prev_ok follows
    // dpad_pend a cycle late; dpad_seek dropped pend in the fire's own cycle. The HIL found
    // a firmware that cleared pend first: every DVD D-pad seek took the sector fallback.
    reg f_pend_d = 1'b0, f_seam = 1'b0;  integer n_seam = 0;
    always @(posedge clk) if (!rst) begin
        f_pend_d <= f_hud[0];
        if (f_fire) begin
            n_seam = n_seam + 1;
            if (f_pend_d !== 1'b1 && !f_seam) begin
                $display("fw_dpad_tb: [seam] fire #%0d with dpad_pend already low", n_seam); f_seam = 1;
            end
        end
    end

    // ---- [outcome] / [evt] ----
    reg [64:0] rq [0:1023];  reg [31:0] rq_t [0:1023];  integer rq_n = 0, fq_n = 0;
    integer re_n = 0, fe_n = 0;  reg [31:0] re_t [0:4095];
    reg f_out_fail = 0, f_evt_fail = 0, f_hud_fail = 0, f_retry = 0, f_ioerr = 0;
    integer cyc = 0, n_fire = 0, n_failo = 0, n_lin = 0, n_vobu = 0, n_desc = 0, n_max = 0,
            n_sat = 0, n_part = 0, n_retry_j = 0;
    `include "fw_pass.svh"
    wire [64:0] f_word = f_fire ? {1'b1, f_hud[14], f_base[30:0], f_off} : 65'd0;
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (cmp_on && (r_fire || r_fail)) begin
            rq[rq_n] <= r_fire ? {1'b1, r_dir, r_base[30:0], r_off} : 65'd0;
            rq_t[rq_n] <= cyc; rq_n <= rq_n + 1;
            if (r_fire) begin
                n_fire <= n_fire + 1;
                if (lin_mode_w) n_lin <= n_lin + 1;
                if (r_off == 32'hffffff) n_sat <= n_sat + 1;
            end else n_failo <= n_failo + 1;
        end
        if (cmp_on && (f_fire || f_fail)) begin
            if (fq_n >= rq_n) begin
                $display("fw_dpad_tb: [outcome] firmware outcome #%0d with none from the RTL (%h)", fq_n, f_word);
                f_out_fail <= 1;
            end else if (f_word !== rq[fq_n]) begin
                $display("fw_dpad_tb: [outcome] #%0d firmware %h, RTL %h", fq_n, f_word, rq[fq_n]);
                f_out_fail <= 1;
            end
            fq_n <= fq_n + 1;
        end
        if (cmp_on && fq_n < rq_n && cyc - rq_t[fq_n] > LAG && !f_out_fail) begin
            $display("fw_dpad_tb: [outcome] RTL outcome #%0d (%h) not matched within %0d", fq_n, rq[fq_n], LAG);
            f_out_fail <= 1;
        end
        if (cmp_on && r_evt) begin re_t[re_n] <= cyc; re_n <= re_n + 1; end
        if (cmp_on && f_evt) begin
            if (fe_n >= re_n || cyc - re_t[fe_n] > LAG) begin
                $display("fw_dpad_tb: [evt] firmware pop #%0d unmatched", fe_n); f_evt_fail <= 1;
            end
            fe_n <= fe_n + 1;
        end
        if (cmp_on && fe_n < re_n && cyc - re_t[fe_n] > LAG && !f_evt_fail) begin
            $display("fw_dpad_tb: [evt] RTL pop #%0d not matched within %0d", fe_n, LAG); f_evt_fail <= 1;
        end
        // paths the RTL took (validity)
        if (oracle.state == 3'd6) n_vobu <= n_vobu + 1;
        if (oracle.state == 3'd5 && !oracle.ent_ok && oracle.ridx < 5'd15) n_desc <= n_desc + 1;
        if (oracle.terms == 10'd63) n_max <= n_max + 1;
        if (oracle.state == 3'd6 && oracle.off_acc != 24'd0) n_part <= n_part + 1;
        if (io_err) f_ioerr <= 1;
        if (ev_ovr !== 11'd0) $fatal(1, "fw_dpad_tb: bench invalid -- event overrun %b", ev_ovr);
    end

    // ---- [hud]: a ring of the last 32 RTL values per output (see fw_scrub_tb) ----
    wire [13:0] r_h = {r_sec, r_min, r_n, r_pdir, r_pend};
    wire [13:0] f_h = f_hud[13:0];
    reg [13:0] hv [0:31];  reg [31:0] hend [0:31];  integer hw = 0, fidx = -1;
    reg [13:0] f_prev = 14'h3fff;
    integer j;  reg bad;
    always @(posedge clk) if (!rst) begin
        if (hw == 0 || r_h !== hv[(hw - 1) % 32]) begin
            if (hw > 0) hend[(hw - 1) % 32] <= cyc;
            hv[hw % 32] <= r_h; hend[hw % 32] <= 0; hw <= hw + 1;
        end
        if (cmp_on && f_h !== f_prev) begin
            fidx = -1;
            for (j = 0; j < 32; j = j + 1)
                if (j < hw && hv[j] === f_h && (hend[j] == 0 || cyc - hend[j] <= LAG)) fidx = j;
            if (fidx < 0 && cyc > LAG) begin
                $display("fw_dpad_tb: [hud] firmware %h not held by the RTL in the last %0d (cycle %0d, RTL %h)", f_h, LAG, cyc, r_h);
                f_hud_fail <= 1;
            end
        end
        f_prev <= f_h;
        // the remembered entry expired: a newer one with the same value, or a stuck value
        if (cmp_on && fidx >= 0 && hend[fidx] != 0 && cyc - hend[fidx] > LAG) begin
            bad = 1;
            for (j = 0; j < 32; j = j + 1)
                if (j < hw && hv[j] === f_h && (hend[j] == 0 || cyc - hend[j] <= LAG)) begin
                    fidx = j; bad = 0;
                end
            if (bad && !f_hud_fail) begin
                $display("fw_dpad_tb: [hud] firmware stuck on %h, RTL %h", f_h, r_h); f_hud_fail <= 1;
            end
        end
    end

    // ---- [retry]: packets' bases and table values, for the churn phase ----
    reg [31:0] pk_nv [0:255], pk_v [0:255];  integer pk_n = 0;
    integer k;  reg found;
    always @(posedge clk) if (!rst && !cmp_on && f_fire) begin
        found = 0;
        for (k = 0; k < 256; k = k + 1)
            // a press during the wait joins the request (net10 is cleared only at the
            // fire, in the RTL too), so the offset is a small multiple of the entry
            if (k < pk_n && pk_nv[k] === f_base && f_off != 0 && f_off % pk_v[k][29:0] == 0
                && f_off / pk_v[k][29:0] <= 4) found = 1;
        if (!found) begin
            $display("fw_dpad_tb: [retry] jump base %h off %h pairs no packet's base with its table",
                     f_base, f_off);
            f_retry <= 1;
            if ($test$plusargs("CHURN"))
                $display("  fw nx %h ea %h rd %h ra %0d busy %b", f_nx, f_ea, f_rd, f_ra, dsi_busy);
        end
        n_retry_j <= n_retry_j + 1;
    end

    // ---- helpers ----
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + ({$random} % (hi - lo + 1));
    endfunction
    task automatic pulse1(input integer w);   // 0 rt 1 lf 2 up 3 dn 4 cancel 5 mount 6 flush
        begin
            @(negedge clk);
            case (w) 0: rt = 1; 1: lf = 1; 2: up = 1; 3: dn = 1; 4: cancel = 1; 5: mount = 1;
                     default: flush = 1; endcase
            @(negedge clk); {rt, lf, up, dn, cancel, mount, flush} = 0;
        end
    endtask
    task automatic press(input integer w); pulse1(w); endtask

    // A DSI packet: nv, ea, next, prev, and the 38 table entries (fwda 0x0EE.., bwda 0x142..).
    // gap: idle cycles between bytes (0 = back to back).
    reg [31:0] tb_ent [0:37];
    task automatic packet(input [31:0] nv, input [31:0] ea, input [31:0] nx, input [31:0] pv,
                          input integer gap);
        integer i, g, o;  reg [7:0] b;  reg [31:0] w;
        begin
            exp_nv = nv; exp_nx = nx;
            for (i = 0; i < 'h192; i = i + 1) begin
                // big-endian u32 fields; o = the byte's place in ITS field (0xEE.. are
                // not 4-aligned, so i % 4 would rotate every table entry)
                w = 32'd0; o = 0;
                if (i >= 'h04 && i <= 'h07) begin w = nv; o = i - 'h04; end
                else if (i >= 'h08 && i <= 'h0B) begin w = ea; o = i - 'h08; end
                else if (i >= 'h0EE && i <= 'h139) begin w = tb_ent[(i - 'h0EE) / 4]; o = (i - 'h0EE) % 4; end
                else if (i >= 'h13A && i <= 'h13D) begin w = nx; o = i - 'h13A; end
                else if (i >= 'h13E && i <= 'h141) begin w = pv; o = i - 'h13E; end
                else if (i >= 'h142 && i <= 'h18D) begin w = tb_ent[19 + (i - 'h142) / 4]; o = (i - 'h142) % 4; end
                b = w >> (8 * (3 - o));
                @(negedge clk); dsi_byte = b; dsi_valid = 1; dsi_fs = (i == 0);
                @(negedge clk); dsi_valid = 0; dsi_fs = 0;
                for (g = 0; g < gap; g = g + 1) @(negedge clk);
            end
        end
    endtask
    function automatic [31:0] rnd_ent(input integer mode);   // 0 mixed, 1 all valid
        integer r;
        begin
            r = rnd(0, 99);
            if (mode == 1 || r < 60) rnd_ent = 32'h8000_0000 | rnd(1, 20000);
            else if (r < 80) rnd_ent = 32'hbfff_ffff;              // END_OF_CELL
            else if (r < 88) rnd_ent = rnd(0, 20000);              // not valid
            else if (r < 94) rnd_ent = 32'h8000_0000 | (32'h0100_0000 + rnd(0, 1000)); // saturates
            else rnd_ent = 32'h8000_0000;                          // offset 0
        end
    endfunction
    task automatic rnd_packet(input integer mode);
        integer i;  reg [31:0] nx, pv;
        begin
            for (i = 0; i < 38; i = i + 1) tb_ent[i] = rnd_ent(mode);
            nx = rnd(0, 3) == 0 ? 32'hbfff_ffff : 32'h8000_0000 | rnd(1, 400);
            pv = rnd(0, 3) == 0 ? 32'h3fff_ffff : 32'h8000_0000 | rnd(1, 400);
            packet(rnd(100000, 3000000), rnd(1, 400), nx, pv, rnd(0, 2));
        end
    endtask
    // all rungs END_OF_CELL but the fine ones: the descent, then a fine rung or the fallback
    task automatic eoc_packet(input integer fine_ok);
        integer i;
        begin
            for (i = 0; i < 38; i = i + 1) tb_ent[i] = 32'hbfff_ffff;
            if (fine_ok) begin tb_ent[9] = 32'h8000_0123; tb_ent[28] = 32'h8000_0321; end
            packet(rnd(100000, 3000000), rnd(1, 400), 32'h8000_0000 | rnd(1, 400),
                   rnd(0, 1) ? 32'h8000_0077 : 32'hbfff_ffff, 0);
        end
    endtask
    task automatic settle; wait_c(COAL + FRESH + 2 * LAG); endtask
    // A mode switch happens at a load, which takes the title down: switching the levels
    // in one timestep instead would be a state the board never produces, and the
    // firmware, which reads its inputs at different points of a pass, could see
    // neither mode for one pass.
    task automatic set_mode(input integer is_lin, input integer en, input integer rate);
        begin
            in_t = 0; wait_c(LAG);
            dvd = !is_lin; lin_seek = is_lin; en_l = en; host_l = rate;
            wait_c(LAG); in_t = 1; wait_c(LAG);
        end
    endtask

    // one gesture of n presses spaced 3000..8000 cycles (each > a firmware pass)
    task automatic taps(input integer n);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                press(rnd(0, 3)); wait_c(rnd(3000, 8000));
            end
        end
    endtask

    integer g, h, sc, n, d;
    initial begin
        wait_c(20); rst = 0;
        wait_c(LAG);
        rnd_packet(0); wait_c(LAG);
        if (!$test$plusargs("CHURN")) begin

        // ---- directed ----
        // D0: one Right on a known table: the 10 s rung
        for (g = 0; g < 38; g = g + 1) tb_ent[g] = 32'h8000_0000 | (g * 100 + 7);
        packet(32'd500000, 32'd40, 32'h8000_0011, 32'h8000_0022, 0); wait_c(LAG);
        press(0); wait_c(COAL + 2 * LAG);
        // D0b: exactly 120 s (two Ups: the 120 s rung, once) and one Left (the mirror)
        press(2); wait_c(4000); press(2); wait_c(COAL + 2 * LAG);
        press(1); wait_c(COAL + 2 * LAG);
        // D0c: every cancel route inside a window: a jump ack / chapter skip, a mount, a
        // held scrub, leaving the title, armed menu buttons
        for (g = 0; g < 5; g = g + 1) begin
            press(0); wait_c(4000);
            case (g)
                0: pulse1(4);
                1: pulse1(5);
                2: begin held = 1; wait_c(4000); held = 0; end
                3: begin in_t = 0; wait_c(4000); in_t = 1; end
                default: begin menu_nav = 1; wait_c(4000); menu_nav = 0; end
            endcase
            wait_c(COAL + 2 * LAG);
        end
        // D1: L+R cancel out: no outcome
        press(0); wait_c(4000); press(1); wait_c(COAL + 2 * LAG);
        // D2: the descent to a fine rung, both directions
        eoc_packet(1); wait_c(LAG);
        press(0); wait_c(COAL + 2 * LAG);  press(1); wait_c(COAL + 2 * LAG);
        // D3: the whole ladder END_OF_CELL: the +/-1-VOBU fallback (or a refusal backward)
        eoc_packet(0); wait_c(LAG);
        press(0); wait_c(COAL + 2 * LAG);  press(1); wait_c(COAL + 2 * LAG);
        // D4: a flush in the window and no packet: the 2 s timeout
        rnd_packet(1); wait_c(LAG);
        press(2); wait_c(3000); pulse1(6); settle;
        // D5: a flush, then a fresh packet after the window closed
        press(3); wait_c(3000); pulse1(6); wait_c(COAL + 3 * LAG); rnd_packet(1); settle;
        // D6: 70 Ups with every 120 s rung END_OF_CELL: MAXTERMS on the 60 s rung
        for (g = 0; g < 38; g = g + 1) tb_ent[g] = 32'h8000_0000 | 32'd50;
        tb_ent[0] = 32'hbfff_ffff; tb_ent[37] = 32'hbfff_ffff;
        packet(32'd900000, 32'd40, 32'h8000_0011, 32'h8000_0022, 0); wait_c(LAG);
        for (g = 0; g < 70; g = g + 1) begin press(2); wait_c(3500); end
        wait_c(COAL + 2 * LAG);
        // D7: a linear file at a host rate; then one with no rate (presses ignored)
        lin_blk = 123456; set_mode(1, 1, 861);
        press(0); wait_c(4000); press(2); wait_c(COAL + 2 * LAG);
        set_mode(1, 0, 861); press(0); wait_c(COAL + 2 * LAG);
        set_mode(0, 0, 0); rnd_packet(0); wait_c(LAG);
        // D8: offsets of 2^24: the saturating accumulate
        for (g = 0; g < 38; g = g + 1) tb_ent[g] = 32'h8100_0000;
        packet(32'd700000, 32'd40, 32'h8000_0011, 32'h8000_0022, 0); wait_c(LAG);
        press(0); wait_c(COAL + 2 * LAG);
        rnd_packet(0); wait_c(LAG);

        // ---- random ----
        for (g = 0; g < NGEST; g = g + 1) begin
            sc = rnd(0, 9);
            n = rnd(1, 5);
            case (sc)
            0, 1, 2, 3: begin                       // DVD taps on a fresh table
                taps(n); wait_c(COAL + 2 * LAG);
            end
            4: begin                                // cancel inside the window
                taps(n);
                d = rnd(0, 4);
                case (d)
                    0: pulse1(4);
                    1: pulse1(5);
                    2: begin held = 1; wait_c(4000); held = 0; end
                    3: begin in_t = 0; wait_c(4000); in_t = 1; end
                    default: begin menu_nav = 1; wait_c(4000); menu_nav = 0; end
                endcase
                wait_c(COAL + 2 * LAG);
            end
            5: begin                                // flush in the window; packet later or never
                taps(n); pulse1(6);
                if (rnd(0, 1)) begin wait_c(COAL + rnd(LAG, FRESH - 3 * LAG)); rnd_packet(0); end
                settle;
            end
            6: begin                                // linear
                lin_blk = rnd(0, 3000000);
                set_mode(1, 1, rnd(0, 3) == 0 ? 0 : rnd(100, 12000));
                taps(n); wait_c(COAL + 2 * LAG);
                set_mode(0, 0, 0);
            end
            7: begin                                // presses outside a title: ignored
                in_t = 0; taps(n); in_t = 1; wait_c(COAL + 2 * LAG);
            end
            default: ;                              // just a new table
            endcase
            // a new packet between gestures (never inside a resolve's race window)
            if (rnd(0, 1)) begin rnd_packet(0); wait_c(LAG); end
        end

        end
        // ---- [retry]: continuous DSI traffic; each packet's entries are one value ----
        wait_c(2 * LAG);
        cmp_on = 0;
        fork
            begin : churn
                forever begin
                    pk_nv[pk_n % 256] = rnd(100000, 3000000);
                    pk_v[pk_n % 256]  = 32'h8000_0000 | rnd(1, 20000);
                    for (h = 0; h < 38; h = h + 1) tb_ent[h] = pk_v[pk_n % 256];
                    pk_n = pk_n + 1;
                    packet(pk_nv[(pk_n - 1) % 256], 32'd40, 32'h8000_0011, 32'h8000_0022, 4);
                    wait_c(rnd(2000, 4000));           // a commit per >= 4,400 cycles: > a pass
                end
            end
            begin
                for (g = 0; g < 40; g = g + 1) begin press(0); wait_c(COAL + rnd(LAG, 3 * LAG)); end
                disable churn;
            end
        join

        $display("fw_dpad_tb: %0d outcomes (%0d jumps: %0d linear, %0d saturated; %0d failures), %0d pops, retry phase %0d jumps",
                 rq_n, n_fire, n_lin, n_sat, n_failo, re_n, n_retry_j);
        $display("fw_dpad_tb: paths: %0d descents, %0d fallback cycles (%0d partial), %0d MAXTERMS",
                 n_desc, n_vobu, n_part, n_max);
        if (!$test$plusargs("xrun") && (n_fire < 20 || n_failo < 2 || n_lin < 2 || n_sat < 1 || n_desc < 1 || n_vobu < 1 ||
            n_max < 1 || n_retry_j < 20))
            $fatal(1, "fw_dpad_tb: bench invalid -- a path was not reached");
        $display("[outcome] %s", f_out_fail ? "FAIL" : "PASS");
        $display("[evt] %s",     f_evt_fail ? "FAIL" : "PASS");
        $display("[hud] %s",     f_hud_fail ? "FAIL" : "PASS");
        $display("[retry] %s",   f_retry    ? "FAIL" : "PASS");
        $display("[ioerr] %s",   f_ioerr    ? "FAIL" : "PASS");
        $display("[seam] %s (%0d fires)", f_seam ? "FAIL" : "PASS", n_seam);
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_out_fail | f_evt_fail | f_hud_fail | f_retry | f_ioerr | f_pass | f_seam) $fatal(1, "fw_dpad_tb: FAIL");
        $display("fw_dpad_tb: PASS");
        $finish;
    end
endmodule
