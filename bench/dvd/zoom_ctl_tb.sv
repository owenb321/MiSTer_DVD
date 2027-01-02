// zoom_ctl_tb.sv -- Aspect Ratio = Zoom (dvd/zoom_ctl.sv, docs/wide_zoom.md), with the
// subtitle mover it drives (dvd/sub_anchor.sv, wired as emu.sv wires it).
//   [rows]   the rows shown are the middle 3/4 of 480, 576, 240 and 288, and no others
//   [off]    not selected, or not possible here: no line is cut, on any clock
//   [frame]  nothing changes except at a frame boundary
//   [btns]   buttons over a film suspend it, for HOLD ticks after the last one, and a game's
//            on/off buttons do not make it flap; deselecting clears the hold
//   [menu]   a menu's buttons, still up as the film starts, do not start the hold; buttons
//            that stay up past STALE ticks are the film's, and do
//   [sub]    a subtitle inside the shown rows is not moved; one below them is moved up, by an
//            even count, until its last row is 16 above the last one shown (or 17)
`timescale 1ns/1ps
`default_nettype none
module zoom_ctl_tb;
    localparam HOLD = 12'd40, STALE = 8'd6;
    reg clk = 0, rst_n = 0; always #5 clk = ~clk;
    reg tick = 0, frame = 0, sel = 0, ok = 0, btns = 0;
    reg [11:0] h = 480, v = 0;
    wire on, cut; wire [11:0] top, hpic, bot;
    zoom_ctl #(.HOLD(HOLD), .STALE(STALE)) dut (.clk(clk), .rst_n(rst_n), .tick(tick), .frame(frame), .sel(sel),
        .ok(ok), .btns(btns), .h(h), .v_pos(v), .on(on), .top(top), .hpic(hpic), .bot(bot), .cut(cut));

    reg [11:0] sy = 0, ey = 0; wire signed [11:0] off;
    sub_anchor sa (.clk(clk), .rst_n(rst_n), .en(on), .rcp(16'd65535), .a_top(12'd0), .pic_bot(bot - 12'd16),
        .sy(sy), .ey(ey), .off(off));

    integer errors = 0, ons = 0;
    task bad(input [8*8-1:0] arm, input integer a, input integer b);
        begin errors = errors + 1; if (errors < 20) $display("FAIL [%0s] %0d %0d", arm, a, b); end
    endtask

    // nothing may move between frames
    reg p_on = 0, p_frame = 0; reg [35:0] p_geo = 0;
    always @(posedge clk) begin
        if (rst_n && !p_frame && (on !== p_on || {top, hpic, bot} !== p_geo)) bad("frame", on, p_on);
        if (on && !p_on) ons = ons + 1;
        p_on <= on; p_geo <= {top, hpic, bot}; p_frame <= frame;
    end

    integer shown, first, last;
    // one raster: the active rows, then the boundary. `mid` toggles the inputs half way down.
    task raster(input mid);
        integer i;
        begin
            shown = 0; first = -1; last = -1;
            for (i = 0; i < h + 45; i = i + 1) begin
                @(negedge clk); v = i; frame = (i == h + 5); tick = (i == 10);
                if (mid && i == h / 2) sel = ~sel;
                @(posedge clk); #1;
                if (i < h) begin
                    if (cut === 1'b0) begin shown = shown + 1; if (first < 0) first = i; last = i; end
                    else if (cut !== 1'b1) bad("rows", i, -1);
                end
            end
            @(negedge clk); frame = 0; tick = 0;
        end
    endtask
    task expect_rows(input [8*8-1:0] arm, input integer n, input integer f);
        if (shown != n || first != f || last != f + n - 1) bad(arm, shown, first);
    endtask

    integer k, a, b, want, n_on;
    initial begin
        repeat (4) @(posedge clk); rst_n = 1;
        raster(0); expect_rows("off", 480, 0);
        sel = 1; raster(0); raster(0); expect_rows("off", 480, 0);      // selected, not possible
        sel = 0; ok = 1; raster(0); raster(0); expect_rows("off", 480, 0);
        sel = 1;
        for (k = 0; k < 4; k = k + 1) begin
            h = k == 0 ? 480 : k == 1 ? 576 : k == 2 ? 240 : 288;
            raster(0); raster(0);
            expect_rows("rows", h * 3 / 4, h / 8);
            if (hpic !== h * 3 / 4 || top !== h / 8 || bot !== h - h / 8 - 1) bad("rows", hpic, top);
            // [sub] every start row, several heights
            for (a = 0; a < h; a = a + 1) for (b = 0; b < 4; b = b + 1) begin
                @(negedge clk); sy = a; ey = b == 0 ? a : b == 1 ? a + 29 : b == 2 ? a + 77 : h - 1;
                if (ey > h - 1) ey = h - 1;
                @(posedge clk); #1;
                want = ey > bot - 16 ? ey - bot + 16 : 0; want = want + (want & 1);
                if (off !== want) bad("sub", a, off);
            end
        end
        h = 480; raster(0); raster(0);
        // [frame] a change of setting half way down a picture waits for the next one
        raster(1); expect_rows("frame", 360, 60);
        raster(0); expect_rows("frame", 480, 0);
        sel = 1; raster(0); raster(0); expect_rows("rows", 360, 60);
        // [btns] a game: buttons 3 rasters in every 10, for long past the hold (1 tick a raster)
        btns = 1; raster(0); raster(0); expect_rows("btns", 480, 0);
        n_on = ons;
        for (k = 0; k < 100; k = k + 1) begin btns = (k % 10) < 3; raster(0); end
        if (ons != n_on || on !== 1'b0) bad("btns", ons, n_on);
        btns = 0;
        for (k = 0; k < HOLD - 12; k = k + 1) raster(0);
        if (on !== 1'b0) bad("btns", k, 0);
        for (k = 0; k < 16; k = k + 1) raster(0);
        if (on !== 1'b1) bad("btns", k, 1);
        // [menu]
        ok = 0; btns = 1; for (k = 0; k < 20; k = k + 1) raster(0);
        ok = 1; for (k = 0; k < 4; k = k + 1) begin raster(0); if (on !== 1'b0) bad("menu", k, 0); end
        btns = 0; raster(0); raster(0);
        if (on !== 1'b1) bad("menu", 0, 1);
        ok = 0; btns = 1; raster(0);
        ok = 1; for (k = 0; k < 10; k = k + 1) raster(0);
        btns = 0; raster(0); raster(0);
        if (on !== 1'b0) bad("menu", 1, 0);
        for (k = 0; k < HOLD + 2; k = k + 1) raster(0);
        if (on !== 1'b1) bad("menu", 2, 1);
        // deselecting clears the hold
        btns = 1; raster(0); btns = 0; sel = 0; raster(0); sel = 1; raster(0); raster(0);
        if (on !== 1'b1) bad("btns", -1, 1);
        if (errors == 0) $display("PASS zoom_ctl_tb"); else $fatal(1, "zoom_ctl_tb: %0d errors", errors);
        $finish;
    end
endmodule
`default_nettype wire
