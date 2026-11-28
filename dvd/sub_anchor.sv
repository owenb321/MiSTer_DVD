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
 *   anchor    the picture maps source rows onto raster rows from a_top, scaled by rcp:
 *             top = a_top + round(sy * rcp / 65536)
 *   natural   off = sy - top
 *   on screen off >= ey - pic_bot, so the box's last row is still on the picture. A tight box
 *             near the bottom keeps its natural place; a full-screen area (some discs author
 *             0..575 around a line of text at the bottom) is bottom-aligned instead of losing
 *             its text.
 *   even      rounded UP to even, so each raster field still reads its own field's subtitle
 *             lines (an odd offset swaps the two fields' lines: jagged text).
 *
 * The scale is a Q0.16 reciprocal: top = a_top + round(sy * rcp / 65536). Standard Convert
 * (main's module, bench/dvd/ref/sub_anchor_ref.sv) is rcp = 54615 at 5/6 (main's own
 * 5*10923, exact against round(5sy/6) for every sy up to 1152) and rcp = 40960 at 5/8
 * (exactly (5sy + 4) >> 3), with a_top 0 / 60 and pic_bot 479, so the offsets are identical
 * (sub_anchor_tb [ab], every sy). Overscan's reciprocals come from dvd/ovs_geom.sv as
 * round(2048*H'/H) << 5 or round(2048*D/N) << 5: at most 0.15 of a row off at sy = 576,
 * inside the one-row [place] contract.
 *
 * Accepted consequence: 1:1 text is taller relative to the picture than the source authored
 * (about 20 % under 5/6, 2.5-7.5 % under Overscan), as on a player that doesn't scale
 * subtitles. A box taller than the picture keeps its bottom rows and loses its top ones.
 *
 * One multiply (a DSP), registered; the inputs change only when a subtitle unit commits or
 * the geometry changes. A serial divider was tried first (2026-11-28): it saved the DSP
 * but cost ~80 ALM, and ALMs, not DSPs, are the binding resource (docs/overscan.md §9).
 * Bench: bench/dvd/sub_anchor_tb.sv (every sy, several box heights, legacy A/B + overscan).
 */

`default_nettype none

module sub_anchor (
    input  wire               clk,        // clk_sys
    input  wire               rst_n,
    input  wire               en,         // a vertical scale applies to the raw subtitle
    input  wire       [15:0]  rcp,        // the picture's scale, Q0.16 (a_d / a_n)
    input  wire       [11:0]  a_top,      // raster row the picture's source row 0 lands on
    input  wire       [11:0]  pic_bot,    // the picture's last raster row
    input  wire       [11:0]  sy,         // the committed subtitle box, source rows
    input  wire       [11:0]  ey,
    output reg  signed [11:0] off         // even; spu_decode reads raster row + off
);

wire [27:0] p    = {16'd0, sy} * {12'd0, rcp} + 28'd32768;
wire [11:0] top  = a_top + p[27:16];                            // a_top + round(sy*rcp/65536)
wire signed [13:0] nat = $signed({2'b00, sy}) - $signed({2'b00, top});
wire signed [13:0] bot = $signed({2'b00, ey}) - $signed({2'b00, pic_bot});
wire signed [13:0] raw = (nat > bot) ? nat : bot;
wire signed [13:0] evn = (raw + 14'sd1) & ~14'sd1;              // ceil to even

always @(posedge clk or negedge rst_n)
    if (!rst_n)   off <= 12'sd0;
    else if (!en) off <= 12'sd0;
    else          off <= evn[11:0];

endmodule

`default_nettype wire
