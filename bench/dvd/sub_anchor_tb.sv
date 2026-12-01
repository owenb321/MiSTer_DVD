// sub_anchor_tb.sv -- dvd/sub_anchor.sv against its contract (docs/standard_convert.md,
// docs/overscan.md). The contract is the CONSUMER's, checked directly rather than against a
// copy of the formula:
//   [even]   the offset is even (each field reads its own subtitle lines)
//   [screen] the box's last row lands on the picture: ey - off <= pic_bot
//   [place]  when the natural place fits, the box's top lands within one raster row of where
//            the scaled picture shows source row sy (exact rational, below)
//   [none]   en = 0 gives 0
//   [ab]     Standard Convert's anchors give main's offsets (bench/dvd/ref/sub_anchor_ref.sv)
// The scale is fed as emu feeds it (a Q0.16 reciprocal); [place] scores against the exact
// rational a_d/a_n. Anchors: Standard Convert 5/6 and 5/8 (as main's ratios 1/2), then overscan ones
// (Fit and Letterbox at 2.5/5/7.5 %, NTSC and PAL, positions moved).
// Runner: bench/dvd/run_sub_anchor.sh (--red = mutations).
`timescale 1ns/1ps
module sub_anchor_tb;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    reg         en = 0;
    reg  [11:0] a_n = 576, a_d = 480, a_top = 0, pic_bot = 479;
    reg  [15:0] rcp = 16'd54615;           // what emu feeds: main's constants, or ovs_geom's
    reg  [1:0]  ratio = 0;                 // main's equivalent, for [ab] (0 = not comparable)
    reg  [11:0] sy = 0, ey = 0;
    wire signed [11:0] off, roff;
    sub_anchor dut (.clk(clk), .rst_n(rst_n), .en(en), .rcp(rcp), .a_top(a_top),
                    .pic_bot(pic_bot), .sy(sy), .ey(ey), .off(off));
    sub_anchor_ref ref_ (.clk(clk), .rst_n(rst_n), .ratio(ratio), .sy(sy), .ey(ey), .off(roff));

    // Every failing ARM is reported in a summary line, however many cases fail before it:
    // a runner that scores arms from printed lines must not lose one to a print limit.
    integer fails = 0, n = 0;
    integer f_x = 0, f_none = 0, f_even = 0, f_screen = 0, f_place = 0, f_ab = 0;
    task fail(input [8*8-1:0] arm, input [8*60-1:0] msg);
        begin
            if (fails < 12) $display("  case [%0s] anchor=(%0d,%0d,%0d,%0d) sy=%0d ey=%0d off=%0d: %0s",
                                     arm, a_n, a_d, a_top, pic_bot, sy, ey, off, msg);
            fails = fails + 1;
            if (arm == "x") f_x = f_x + 1;       if (arm == "none") f_none = f_none + 1;
            if (arm == "even") f_even = f_even + 1; if (arm == "screen") f_screen = f_screen + 1;
            if (arm == "place") f_place = f_place + 1; if (arm == "ab") f_ab = f_ab + 1;
        end
    endtask

    // anchor table: {en, a_n, a_d, a_top, pic_bot, main's ratio}
    localparam NA = 12;
    integer A_EN [0:NA-1], A_N [0:NA-1], A_D [0:NA-1], A_T [0:NA-1], A_B [0:NA-1], A_R [0:NA-1];
    task anc(input integer i, input integer e, input integer nn, input integer d, input integer t,
             input integer b, input integer r);
        begin A_EN[i] = e; A_N[i] = nn; A_D[i] = d; A_T[i] = t; A_B[i] = b; A_R[i] = r; end
    endtask

    integer s, h, k, a, top_x2, raster_top, e, srcmax;
    integer hs [0:4];
    initial begin
        hs[0] = 1; hs[1] = 24; hs[2] = 60; hs[3] = 120; hs[4] = 576;
        anc(0,  0, 576, 480,  0, 479, 0);    // off
        anc(1,  1, 576, 480,  0, 479, 1);    // Standard Convert 5/6 (main ratio 1)
        anc(2,  1, 576, 360, 60, 479, 2);    // Standard Convert 5/8 (main ratio 2)
        anc(3,  1, 480, 468,  6, 473, 0);    // Overscan 2.5 %, NTSC, centred (picture 6..473)
        anc(4,  1, 480, 456, 12, 467, 0);    //   5 %
        anc(5,  1, 480, 444, 24, 467, 0);    //   7.5 %, V Position down 1 (top 18 + 6)
        anc(6,  1, 480, 444,  0, 443, 0);    //   7.5 %, V Position up 3 (top 0)
        anc(7,  1, 576, 548, 14, 561, 0);    //   PAL 5 %
        anc(8,  1, 480, 456, 12, 467, 0);    // Letterbox + 5 % (anchored to the picture box)
        anc(9,  1, 576, 456, 12, 467, 0);    // Standard Convert Fit + 5 %
        anc(10, 1, 576, 342, 68, 467, 0);    // Standard Convert Letterbox + 5 % (content anchor)
        anc(11, 0, 480, 456, 12, 467, 0);    // overscan geometry, but en = 0
        repeat (3) @(negedge clk); rst_n = 1;
        for (a = 0; a < NA; a = a + 1)
          for (s = 0; s < A_N[a]; s = s + 1)
            for (k = 0; k < 5; k = k + 1) begin
                h = hs[k];
                srcmax = A_N[a] - 1;
                if (s + h - 1 > srcmax) e = srcmax; else e = s + h - 1;
                @(negedge clk);
                en = A_EN[a]; a_n = A_N[a]; a_d = A_D[a]; a_top = A_T[a]; pic_bot = A_B[a];
                ratio = A_R[a][1:0]; sy = s[11:0]; ey = e[11:0];
                // emu's reciprocal: main's exact constants for Standard Convert, otherwise
                // ovs_geom's round(2048*a_d/a_n) << 5
                rcp = (A_R[a] == 1) ? 16'd54615 : (A_R[a] == 2) ? 16'd40960
                    : (((2 * A_D[a] * 2048 + A_N[a]) / (2 * A_N[a])) << 5);
                repeat (3) @(negedge clk);
                n = n + 1;
                if (^off === 1'bx) fail("x", "X on off");
                if (A_R[a] != 0 && off !== roff) fail("ab", "differs from main's module");
                if (!A_EN[a]) begin
                    if (off !== 12'sd0) fail("none", "nonzero offset with en = 0");
                end else begin
                    if (off[0] !== 1'b0) fail("even", "odd offset");
                    if (e - off > A_B[a]) fail("screen", "box runs off the bottom of the picture");
                    // where the scaled picture shows source row s, times 2 (exact rational)
                    top_x2 = 2 * A_T[a] + (2 * s * A_D[a]) / A_N[a];
                    raster_top = s - off;
                    if (e - (s - (top_x2 / 2)) <= A_B[a]) begin       // natural place fits
                        if (2 * raster_top < top_x2 - 4 || 2 * raster_top > top_x2 + 2)
                            fail("place", "top is not where the picture shows row sy");
                    end
                end
            end
        $display("  [sub_anchor] %0d cases", n);
        if (f_x)      $display("FAIL [x] %0d cases", f_x);
        if (f_none)   $display("FAIL [none] %0d cases", f_none);
        if (f_even)   $display("FAIL [even] %0d cases", f_even);
        if (f_screen) $display("FAIL [screen] %0d cases", f_screen);
        if (f_place)  $display("FAIL [place] %0d cases", f_place);
        if (f_ab)     $display("FAIL [ab] %0d cases", f_ab);
        if (fails) $fatal(1, "sub_anchor_tb: %0d failures", fails);
        $display("PASS sub_anchor_tb");
        $finish;
    end
endmodule
