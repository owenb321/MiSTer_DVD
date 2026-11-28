/*
 * sub_anchor.sv — where a 1:1 dialogue subtitle sits when the picture is scaled vertically
 *
 * DVD-FORK (docs/standard_convert.md "Phase 3 plan", subtitles: 1:1 repositioned, by the
 * maintainer's choice 2026-11-08; generalised for overscan 2026-11-28, docs/overscan.md).
 * Plain dialogue subtitles on the analog output are drawn 1:1 at raster coordinates, never
 * through crt_ov_map's nearest-tap inverse, which drops subtitle lines and stair-steps them
 * (the 2026-09-02 "subtitle sawtooth" fix). When the picture is scaled vertically (Standard
 * Convert's 5/6 or 5/8, or Overscan's shrink) a 1:1 subtitle at its authored rows no longer
 * sits on the picture, and can fall off the raster. This module gives the ROW OFFSET
 * spu_decode adds to every raster query: the subtitle is still drawn 1:1 (sharp, no lines
 * dropped), but moved so its top lands where the scaled picture shows source row `sy`.
 *
 *   anchor    the picture maps source rows 0..a_n onto raster rows a_top .. a_top + a_d:
 *             top = a_top + round(sy * a_d / a_n)
 *   natural   off = sy - top
 *   on screen off >= ey - pic_bot, so the box's last row is still on the picture. A tight box
 *             near the bottom keeps its natural place; a full-screen area (some discs author
 *             0..575 around a line of text at the bottom) is bottom-aligned instead of losing
 *             its text.
 *   even      rounded UP to even, so each raster field still reads its own field's subtitle
 *             lines (an odd offset swaps the two fields' lines: jagged text).
 *
 * Standard Convert (main's module, bench/dvd/ref/sub_anchor_ref.sv) is the anchor
 * (a_n, a_d, a_top, pic_bot) = (576, 480, 0, 479) at 5/6 and (576, 360, 60, 479) at 5/8:
 * round(sy*480/576) = round(5sy/6) and 60 + round(sy*360/576) = 60 + round(5sy/8), both
 * round half up, so the offsets are identical (sub_anchor_tb [ab], every sy).
 *
 * Accepted consequence: 1:1 text is taller relative to the picture than the source authored
 * (about 20 % under 5/6, 2.5-7.5 % under Overscan), as on a player that doesn't scale
 * subtitles. A box taller than the picture keeps its bottom rows and loses its top ones.
 *
 * The division runs on a serial ovs_muldiv (~40 clk_sys after sy/ey or the anchor changes;
 * they change when a subtitle unit commits, ahead of its display). en = 0 gives 0 at once.
 * Bench: bench/dvd/sub_anchor_tb.sv (every sy, several box heights, legacy A/B + overscan).
 */

`default_nettype none

module sub_anchor (
    input  wire               clk,        // clk_sys
    input  wire               rst_n,
    input  wire               en,         // a vertical scale applies to the raw subtitle
    input  wire       [11:0]  a_n,        // anchor: source rows 0..a_n ...
    input  wire       [11:0]  a_d,        //   ... onto a_d raster rows ...
    input  wire       [11:0]  a_top,      //   ... starting at raster row a_top
    input  wire       [11:0]  pic_bot,    // the picture's last raster row
    input  wire       [11:0]  sy,         // the committed subtitle box, source rows
    input  wire       [11:0]  ey,
    output reg  signed [11:0] off         // even; spu_decode reads raster row + off
);

wire [59:0] cur = {a_n, a_d, a_top, pic_bot, sy};
reg  [59:0] snap;
reg         run;                          // a division is in flight for `snap`
wire        md_busy, md_done, md_ovf;
wire [12:0] md_q;
wire        go = ~run & ~md_busy & (cur != snap);

ovs_muldiv u_md (
    .clk(clk), .rst_n(rst_n), .start(go), .rnd(1'b1),
    .a(sy), .b(a_d), .c({1'b0, a_n}),
    .busy(md_busy), .done(md_done), .q(md_q), .ovf(md_ovf)
);

reg  [11:0] top;                          // a_top + round(sy * a_d / a_n), of `snap`
always @(posedge clk or negedge rst_n)
    if (!rst_n) begin snap <= 60'd0; run <= 1'b0; top <= 12'd0; end
    else begin
        if (go) begin snap <= cur; run <= 1'b1; end
        if (md_done) begin
            run <= 1'b0;
            top <= md_ovf ? 12'hFFF : (snap[35:24] + md_q[11:0]);
        end
    end

wire signed [13:0] nat = $signed({2'b00, sy}) - $signed({2'b00, top});
wire signed [13:0] bot = $signed({2'b00, ey}) - $signed({2'b00, pic_bot});
wire signed [13:0] raw = (nat > bot) ? nat : bot;
wire signed [13:0] evn = (raw + 14'sd1) & ~14'sd1;              // ceil to even
wire               fresh = ~run & ~go;                          // `top` belongs to the live inputs

always @(posedge clk or negedge rst_n)
    if (!rst_n)       off <= 12'sd0;
    else if (!en)     off <= 12'sd0;
    else if (fresh)   off <= evn[11:0];

endmodule

`default_nettype wire
