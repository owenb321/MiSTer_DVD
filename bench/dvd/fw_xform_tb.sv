// fw_xform_tb.sv -- the phase 2 pilot end to end: dvd/fw_cpu_sys.sv running
// dvd/fw/player.hex behind dvd/fw_io.sv, against dvd/secs_bcd.sv (the RTL it replaces).
// Slot 3 is the seek preview (dvd/fw/seek.h). Its seconds reach the firmware here through
// the chapter arm: a real dvd/seek_map.sv the bench loads with the value, read through the
// OUT_SMAP_ADDR / IN_SMAP window, and the question changed by flipping the chapter between
// 1 and 2 (program 1 -> cell 3, program 2 -> cell 1; cells 2 and 4 decoys, ~value and
// value ^ 0x5a5a, so an index off by one reads a wrong number, never an unwritten word). The other three clocks are lin_rate's, inside
// the firmware (bench/dvd/fw_linrate_tb.sv); here lin_rate is idle (en = 0) while its three
// position inputs take random values, so OUT_SEC0..2 must hold 0:00:00 throughout. The D-pad
// arm and the seam are bench/dvd/fw_dpad_tb.sv's. Scored with !==; $fatal on any failure.
//   [conv]    after every input change, each OUT_SECk (as BCD) reaches the expected word, and the
//             RTL oracle settles to the same word (the expectation is a third, bench-side
//             copy of the conversion, so the oracle is checked too)
//   [glitch]  every cycle, each OUT_SECk is its previous value or its new one: a reader
//             in another module never sees a half-written or wrong word
//   [latency] each update lands within LAT_BOUND cycles of the input change
//   [ioerr]   the firmware never touches an address outside fw_io's map
// Inputs: edge values (0, 9:59:59, 36,000, 2^16 - 1: a cell start is 16 bits), garbage
// above bit 16 on the linear slots, and random values, changing one input or all four.
`timescale 1ns/1ps
module fw_xform_tb;
    parameter LAT_BOUND = 5400;          // 200 us at 27 MHz, a sixth of the HUD's ~1.2 ms reload
                                         // (docs/firmware_model.md §4b "The pass budget")
    parameter NCHG      = 120;
    parameter FW_HEX    = "dvd/fw/player.hex";
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    reg  [31:0] in_w [0:3];
    // the player's whole map (io.h): lin_rate's positions, the chapter preview (IN_CHAP)
    // and seek_map's window driven; the rest idle (IN_LIN_CTL = 0: en low, no host rate;
    // IN_LIVE_BCD = 0)
    reg  [7:0]  pgm = 8'd1;
    reg         pm_we = 0, cf_we = 0;  reg [7:0] pm_a = 0, pm_d = 0, cf_i = 0;  reg [15:0] cf_s = 0;
    wire [23:0] sm_rd;  wire [7:0] sm_pm_n, sm_cell_n;  wire sm_ovr;
    // lin_rate's three positions (idle: en = 0) on the slots read_lin_in reads them from
    wire [29*32-1:0] in_flat = {{4{32'd0}} /* 28..25: trick play idle (IN_TRICK 0), 25 unused */,
                                in_w[0] /* 24 IN_TOC_LIN */, {4{32'd0}} /* 23..20: the track table (IN_TOC_HDR 0: no table, TOC_H_NAV 0) */,
                                8'd0, sm_rd, {11{32'd0}},
                                in_w[1] /* 7 IN_T_LAST */, {3{32'd0}},
                                sm_cell_n, sm_pm_n, 7'd0, 1'b1, pgm,      //  3 IN_CHAP
                                in_w[2] /* 2 IN_PREV_RBN */, 32'd0, 32'd0};
    wire [23*32-1:0] out_flat;  wire io_err;  wire [15:0] pulse;
    wire [31:0] rb [0:3];
    `include "fw_bcd.svh"
    wire [31:0] bcd_w [0:3];   // the published seconds, as the digits the oracle makes
    genvar gb; generate for (gb = 0; gb < 4; gb++) assign bcd_w[gb] = sec_bcd(out_flat[gb*32 +: 32]); endgenerate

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
        .out_flat(out_flat), .ev_pulse(32'd0), .pulse_out(pulse), .cap_in(2'b00),
        .ev_dat(96'd0), .io_err(io_err));
    seek_map smap (.clk(clk), .rst_n(~rst), .pm_we(pm_we), .pm_waddr(pm_a), .pm_wdata(pm_d),
        .cellf_we(cf_we), .cellf_idx(cf_i), .cellf_secs(cf_s), .raddr(out_flat[15*32 +: 8]),
        .rdata(sm_rd), .pm_n(sm_pm_n), .cell_n(sm_cell_n), .ovr(sm_ovr));
    task automatic cellw(input [7:0] i, input [15:0] v);
        begin @(negedge clk); cf_we = 1; cf_i = i; cf_s = v; @(negedge clk); cf_we = 0; end
    endtask
    secs_bcd oracle (.clk(clk), .rst_n(~rst), .secs0(17'd0), .secs1(17'd0),
        .secs2(17'd0), .secs3(in_w[3][16:0]),
        .bcd0(rb[0]), .bcd1(rb[1]), .bcd2(rb[2]), .bcd3(rb[3]));

    function automatic [31:0] ref_bcd(input [31:0] s);
        integer t, h, a, b, c;
        begin
            t = s & 32'h1ffff; if (t > 35999) t = 35999;
            h = 0; while (t >= 3600) begin t = t - 3600; h = h + 1; end
            a = 0; while (t >= 600)  begin t = t - 600;  a = a + 1; end
            b = 0; while (t >= 60)   begin t = t - 60;   b = b + 1; end
            c = 0; while (t >= 10)   begin t = t - 10;   c = c + 1; end
            ref_bcd = {4'd0, h[3:0], a[3:0], b[3:0], c[3:0], t[3:0], 8'h00};
        end
    endfunction

    reg  [31:0] old_e [0:3], new_e [0:3], prev_o [0:3];
    integer     lat [0:3], nchg [0:3];
    reg         hit [0:3];
    reg         armed = 0;
    integer     chap_rd = 0;   // the firmware's IN_CHAP reads since the last flip
    always @(posedge clk) if (io_stb && io_ack && !io_we && io_addr == 32'h3000_000C) chap_rd = chap_rd + 1;
    reg         f_conv = 0, f_glitch = 0, f_lat = 0, f_ioerr = 0;
    integer     n, cyc, worst = 0;
    // per-cycle watcher: changes, first arrival at the new value, io_err
    always @(posedge clk) begin
        if (armed) for (int j = 0; j < 4; j++) begin
            if (bcd_w[j] !== prev_o[j]) nchg[j] = nchg[j] + 1;
            prev_o[j] = bcd_w[j];
            if (!hit[j] && bcd_w[j] === new_e[j]) hit[j] = 1;
            else if (!hit[j]) lat[j] = lat[j] + 1;
        end
        if (!rst && io_err !== 1'b0 && !f_ioerr) begin
            f_ioerr = 1; $display("fw_xform_tb: [ioerr] firmware accessed an unmapped address");
        end
    end

    task automatic apply(input [31:0] v0, input [31:0] v1, input [31:0] v2, input [31:0] v3);
        begin
            @(negedge clk);
            for (int j = 0; j < 4; j++) begin old_e[j] = new_e[j]; prev_o[j] = bcd_w[j]; end
            in_w[0] = v0; in_w[1] = v1; in_w[2] = v2; in_w[3] = v3 & 32'hffff;
            // the map first, then the question: the firmware re-reads only on a new chapter
            cellw(0, in_w[3]); cellw(1, ~in_w[3]); cellw(2, in_w[3]); cellw(3, in_w[3] ^ 16'h5a5a);
            @(negedge clk); pgm = (pgm == 8'd1) ? 8'd2 : 8'd1; chap_rd = 0;
            for (int j = 0; j < 4; j++) begin
                new_e[j] = (j == 3) ? ref_bcd(in_w[j]) : 32'd0;
                lat[j] = 0; nchg[j] = 0; hit[j] = 0;
            end
            armed = 1;
            // wait for every slot to arrive, then 300 cycles more (the oracle's round
            // robin is ~150); give up at 8x the bound so a slow image is still judged
            cyc = 0;
            // ...and until the firmware has read IN_CHAP TWICE since the flip: it must have
            // answered this chapter before the next apply rewrites the map (it re-reads the
            // map only on a new question, as seek_time did, and two flips unseen look like
            // none). Twice, because its map reads come ~500 cycles after the IN_CHAP read in
            // the same pass: returning on the first, the bench rewrote the map under them,
            // and the firmware answered the old chapter from the new map
            while ((!(hit[0] && hit[1] && hit[2] && hit[3]) || chap_rd < 2) && cyc < 8 * LAT_BOUND) begin
                @(posedge clk); cyc = cyc + 1;
            end
            repeat (300) @(posedge clk);
            @(negedge clk); armed = 0;
            for (int j = 0; j < 4; j++) begin
                if (bcd_w[j] !== new_e[j] || rb[j] !== new_e[j]) begin
                    if (!f_conv) $display("fw_xform_tb: [conv] slot %0d secs %0d: OUT %08x, oracle %08x, want %08x",
                                          j, in_w[j], bcd_w[j], rb[j], new_e[j]);
                    f_conv = 1;
                end
                if (nchg[j] > 1) begin
                    if (!f_glitch) $display("fw_xform_tb: [glitch] slot %0d changed %0d times going %08x -> %08x",
                                            j, nchg[j], old_e[j], new_e[j]);
                    f_glitch = 1;
                end
                if (hit[j] && lat[j] > worst) worst = lat[j];
                if (hit[j] && lat[j] > LAT_BOUND) begin
                    if (!f_lat) $display("fw_xform_tb: [latency] slot %0d took %0d cycles", j, lat[j]);
                    f_lat = 1;
                end
            end
        end
    endtask

    integer seed = 32'h5ec5bcd;
    reg [31:0] r0, r1, r2, r3;
    initial begin
        for (int j = 0; j < 4; j++) begin in_w[j] = 0; new_e[j] = 32'd0; end
        repeat (4) @(posedge clk); rst = 0;
        // the program map: program 1 -> cell 3, program 2 -> cell 1 (pm_n = 2)
        @(negedge clk); pm_we = 1; pm_a = 0; pm_d = 8'd3;
        @(negedge clk); pm_a = 1; pm_d = 8'd1;
        @(negedge clk); pm_we = 0;
        // the outputs reset to 0 = secs_bcd(0) = "0:00:00 00": first a no-change apply
        apply(0, 0, 0, 0);
        apply(35999, 36000, 17'h10000, 16'hffff);
        apply(32'hfffe0000 | 59, 3599, 3600, 60);       // garbage above bit 16
        apply(1, 9, 10, 599);
        for (n = 0; n < NCHG; n++) begin
            r0 = $random(seed); r1 = $random(seed); r2 = $random(seed); r3 = $random(seed);
            if (n % 3 == 0) apply(r0 % 40000, in_w[1], in_w[2], in_w[3]);         // one input
            else if (n % 3 == 1) apply(in_w[0], in_w[1], in_w[2], r3);
            else apply(r0 % 40000, r1 & 32'h1ffff, r2 % 7200, r3);                // all four
        end
        $display("fw_xform_tb: %0d changes, worst update %0d cycles (bound %0d)", NCHG + 4, worst, LAT_BOUND);
        $display("[conv] %s",    f_conv   ? "FAIL" : "PASS");
        $display("[glitch] %s",  f_glitch ? "FAIL" : "PASS");
        $display("[latency] %s", f_lat    ? "FAIL" : "PASS");
        $display("[ioerr] %s",   f_ioerr  ? "FAIL" : "PASS");
        if (f_conv | f_glitch | f_lat | f_ioerr) $fatal(1, "fw_xform_tb: FAIL");
        $display("fw_xform_tb: PASS");
        $finish;
    end
endmodule
