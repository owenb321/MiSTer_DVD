// ov_short_tb.sv -- dvd/ov_draw.sv on a short picture (a VCD's 240 or 288 lines): the status line,
// the popup and the bar must be the full-height picture's with every other line left out, so they
// keep their shape and lose none of the font's rows. Two instances, laid out as dvd/fw/ov.h's
// ov_geo does for each height; every pixel of every line is compared. Run: run_ov_geom.sh.
`timescale 1ns/1ps
module ov_short_tb;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n = 0, wa = 0, wb = 0;
    reg [6:0] ad = 0; reg [31:0] da = 0;
    reg [11:0] h = 0, va = 0, vb = 0, sh = 0;
    wire ba_on, ha_on, bb_on, hb_on; wire [23:0] ba, ha, bb, hb; wire [3:0] bal, hal, bbl, hbl;
    ov_draw tall (.clk(clk), .rst_n(rst_n), .h_pos(h), .v_pos(va), .short_h(12'd0), .we(wa), .waddr(ad), .wdata(da), .pal_idx(4'd0), .pal_rgb(),
        .bar_on(ba_on), .bar_rgb(ba), .bar_alpha(bal), .hud_on(ha_on), .hud_rgb(ha), .hud_alpha(hal));
    ov_draw low (.clk(clk), .rst_n(rst_n), .h_pos(h), .v_pos(vb), .short_h(sh), .we(wb), .waddr(ad), .wdata(da), .pal_idx(4'd0), .pal_rgb(),
        .bar_on(bb_on), .bar_rgb(bb), .bar_alpha(bbl), .hud_on(hb_on), .hud_rgb(hb), .hud_alpha(hbl));
    task wr(input a, input b, input [6:0] x, input [31:0] d); begin @(negedge clk); wa = a; wb = b; ad = x; da = d; @(negedge clk); wa = 0; wb = 0; end endtask
    task rows(input a, input [11:0] n); begin wr(a, ~a, 7'h62, {8'd0, n - 12'd78, n - 12'd64}); wr(a, ~a, 7'h63, {20'd0, n - 12'd112}); end endtask
    integer i, l, k, n, lit, bar, bad = 0;
    initial begin
        repeat (4) @(negedge clk); rst_n = 1;
        for (i = 0; i < 64; i = i + 1) wr(1, 1, i[6:0], i % 42);
        for (i = 0; i < 32; i = i + 1) wr(1, 1, 7'h40 + i[6:0], 32'h0101);
        wr(1, 1, 7'h61, {8'd0, 12'd616, 12'd104}); wr(1, 1, 7'h64, {12'd0, 10'd400, 10'd200}); wr(1, 1, 7'h60, 32'h3F);
        for (k = 0; k < 2; k = k + 1) begin
            n = k ? 288 : 240; sh = n[11:0]; rows(1, 2 * sh); rows(0, sh);
            lit = 0; bar = 0;
            for (l = 0; l < n; l = l + 1) begin
                // the bar's bottom border is its last line on either: line 9 of 10, line 4 of 5
                vb = l[11:0]; va = (2 * l == 2 * n - 70) ? 2 * l + 1 : 2 * l;
                for (i = 0; i < 730; i = i + 1) begin
                    h = i[11:0]; @(posedge clk); #1;
                    if (i > 6) begin
                        if ({ba_on, ba, bal} !== {bb_on, bb, bbl} && bad < 10) begin bad = bad + 1; $display("FAIL: [bar] %0d lines, line %0d x %0d", n, l, i); end
                        if ({ha_on, ha, hal} !== {hb_on, hb, hbl} && bad < 10) begin bad = bad + 1; $display("FAIL: [text] %0d lines, line %0d x %0d", n, l, i); end
                        if (hb_on === 1'b1) lit = lit + 1; if (bb_on === 1'b1) bar = bar + 1; end end end
            // two rows of 16 lines, the bar 5 lines of 512: counted by hand, not from the tall one
            if (bar !== 5 * 512) begin bad = bad + 1; $display("FAIL: [bar] %0d pixels, want %0d", bar, 5 * 512); end
            if (lit < 10000 || lit > 2 * 16 * 512) begin bad = bad + 1; $display("FAIL: [text] %0d pixels lit", lit); end
        end
        if (bad != 0) $fatal(1, "ov_short_tb: FAIL");
        $display("ov_short_tb: PASS"); $finish;
    end
endmodule
