/*
 * zoom_ctl.sv -- Aspect Ratio = Zoom: a letterboxed film in a 4:3 picture fills a 16:9 display
 *
 * DVD-FORK (docs/wide_zoom.md). Many older DVDs are 4:3 with a 16:9 or wider film letterboxed
 * inside, so a widescreen display shows black on all four sides. The middle three quarters of a
 * 4:3 picture's rows are exactly 16:9. While `on`, emu.sv drops VGA_DE on the `cut` lines, tells
 * the scaler 16:9, and boxes the HUD and the subtitles into the rows that are left.
 *
 *   z   = h >> 3 lines off the top and off the bottom (60 of 480, 72 of 576, 30 of 240)
 *   top = z, hpic = h - 2z, bot = h - z - 1 (the last row shown)
 *
 * EVERYTHING MOVES AT A FRAME BOUNDARY (`frame`, one pulse in vertical blanking): a change of
 * `on` also changes VIDEO_ARX/ARY, and the scaler re-initialises on each one, so a picture must
 * never be half cut, and `on` must not flap.
 *
 * ★ BUTTONS OVER A FILM SUSPEND IT, and it stays suspended for HOLD ticks after the last one.
 * An in-title menu or game puts buttons anywhere on the 4:3 picture, so the cut could hide one.
 * The HLI comes and goes between clips, and following it would re-initialise the scaler at every
 * one. Hence the hold: a game stays unzoomed throughout, a film returns to Zoom by itself.
 * Switching Zoom off clears the hold, so picking it again acts at once (unless buttons are up).
 *
 * ⚠ A MENU'S BUTTONS OUTLIVE THE MENU by a moment: `ok` rises with them still armed. They are
 * the menu's until they drop, or until they have lasted STALE ticks. Zoom waits for that, but
 * they don't start the hold (the rig, 2027-01-01: every film began 20 s unzoomed).
 *
 * Bench: bench/dvd/zoom_ctl_tb.sv (run_zoom.sh --red); emu.sv's side is
 * tools/check_zoom_wiring.py.
 */

`default_nettype none

module zoom_ctl #(
    parameter [11:0] HOLD  = 12'd2000,      // 20 s of 10 ms ticks
    parameter  [7:0] STALE = 8'd200         // 2 s
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        tick,                // 10 ms
    input  wire        frame,               // one pulse per raster, in vertical blanking
    input  wire        sel,                 // Aspect Ratio = Zoom
    input  wire        ok,                  // this output and content can be zoomed
    input  wire        btns,                // a film's buttons are up, or on their way
    input  wire [11:0] h,                   // the picture's raster height
    input  wire [11:0] v_pos,
    output reg         on,
    output reg  [11:0] top,
    output reg  [11:0] hpic,
    output reg  [11:0] bot,
    output wire        cut                  // this line is outside the zoomed picture
);

reg  [11:0] held;
reg   [7:0] stale;                          // the buttons up may still be the menu's
wire [11:0] z = {3'd0, h[11:3]};

always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        held <= 12'd0; stale <= 8'd0;
        on   <= 1'b0;
        top  <= 12'd0; hpic <= 12'd0; bot <= 12'd0;
    end else begin
        if (!ok)                          stale <= STALE;
        else if (!btns)                   stale <= 8'd0;
        else if (tick && stale != 8'd0)   stale <= stale - 8'd1;

        if (!sel)                      held <= 12'd0;
        else if (btns & ok & (stale == 8'd0)) held <= HOLD;
        else if (tick && held != 12'd0) held <= held - 12'd1;

        if (frame) begin
            on   <= sel & ok & ~btns & (held == 12'd0);
            top  <= z;
            hpic <= h - {z[10:0], 1'b0};
            bot  <= h - z - 12'd1;
        end
    end

assign cut = on & ((v_pos < top) | (v_pos > bot));

endmodule

`default_nettype wire
