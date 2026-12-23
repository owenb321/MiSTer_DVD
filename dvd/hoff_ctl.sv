/*
 * hoff_ctl.sv — DVD-FORK (Analog H Offset, 2026-12-22; docs/overscan.md §16)
 *
 * Centres the picture on a CRT by moving HSYNC against the active window. The CRT
 * starts its scan a fixed time after the sync edge, so a sync that comes earlier puts
 * the picture further right. Nothing is cropped or resampled. Pixels, DE, vsync and
 * line timing are untouched. Only the pulse moves.
 *
 * Everything here is glue between the OSD value, the raster and its output stage. It is
 * a module, not inline emu.sv logic, because emu.sv has no bench (CLAUDE.md
 * "Cross-cutting lessons"). bench/dvd/hoffset_tb.sv drives the decode table, and
 * bench/dvd/cc_e2e_tb.sv drives the caption path end to end through the real
 * syncgen_intf.
 *
 *   code  (status[83:80], same layout as the retired H Position row):
 *         0 Center, 1..7 Right 1..7, 8..14 Left 7..1, 15 (unlisted) Center.
 *   hs_adj: signed, in SOURCE dots (858 NTSC / 864 PAL units), which
 *         rtl/mpeg2/syncgen_intf.v adds to the hsync window BEFORE its pixel-repetition
 *         doubling. Right k = -2k (sync earlier), Left k = +2k. 2 px per step, ±14 max:
 *         NTSC's front porch is 15 dots (720..734) and PAL's 12 (720..731).
 *   nz:   any non-zero offset. Gates the overlap blank, so Center is bit-identical.
 *   cc_hpos: the raster h_pos the line-21 inserter (dvd/cc_vbi.sv) must see. The
 *         caption is timed from the PREVIOUS line's hsync (CEA-608: 10.5 µs ± 0.25), so it
 *         moves with the sync. h_pos is the pixrep domain (captions run only on the
 *         15 kHz fields raster), hence ×2. The shift is even, so h_pos[0], which is
 *         cc_line21's ce2, keeps its phase. It never wraps within reach of the waveform:
 *         CC_START = 16 dots = 32 clocks, and the shift is at most 28.
 *   blank: forces RGB black where the moved sync overlaps DE. That happens only at PAL
 *         Right 7 (sync start 732 - 14 = 718, the last 2 of 720 px). Sync-on-green, YPbPr
 *         and composite would otherwise carry picture inside the sync tip.
 *
 * analog_want = 0 forces Center. HDMI never reads hsync (ascal frames on DE/VS), and an
 * HDMI-only rig must stay bit-identical.
 *
 * Timing: one register on the OSD side (a quasi-static value). Everything here is in
 * clk_sys, which is the decoder's dot_clk, so no CDC is needed.
 */
`default_nettype none

module hoff_ctl (
    input  wire        clk,
    input  wire        analog_want,
    input  wire  [3:0] code,
    input  wire [11:0] h_pos,       // raster h_pos (pixrep domain on 15 kHz)
    input  wire        h_sync,      // the raster's emitted hsync (same cycle as h_pos/DE)
    output reg  [11:0] hs_adj,      // to mpeg2video .hs_adj
    output reg         nz,
    output wire [11:0] cc_hpos,     // to cc_vbi .h_pos
    output wire        blank        // to the output stage's black term
);

wire center = !analog_want || code == 4'd0 || code == 4'd15;

always @(posedge clk) begin
    if (center)
        hs_adj <= 12'd0;
    else if (!code[3])                                    // 1..7: Right k, sync earlier
        hs_adj <= 12'd0 - {7'd0, code[2:0], 1'b0};
    else                                                  // 8..14: Left (15 - code), later
        hs_adj <= {7'd0, 4'd15 - code, 1'b0};
    nz <= !center;
end

assign cc_hpos = h_pos - {hs_adj[10:0], 1'b0};
assign blank   = nz & h_sync;

endmodule

`default_nettype wire
