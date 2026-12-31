// yc_exact.sv -- DVD-FORK: the colour subcarrier for an external composite / S-Video encoder
// (vga_mode=subcarrier; the SuperStation One's Sony CXA chip), from clocks at exactly 8x Fsc.
//
// A phase accumulator puts its edges on some clock's grid, so unless that clock is a multiple of
// Fsc the edges jitter and the square wave's harmonics alias into the picture. Seen on a CRT:
// fine lines at 27 MHz, fainter at an effective 108 MHz (dvd/yc_subc.sv), none on the PSX core,
// whose video clock is 15 x Fsc. Here two PLLs make 8 x Fsc from the reference that makes the raster:
//   NTSC  315/88 MHz x 8 = 50 MHz x 63 / (5 x 22), an integer PLL, so 227.5 cycles a line exactly
//   PAL   4.43361875 MHz x 8 = 35.46895 MHz, a fractional PLL
// Divided by 8, every half period is the same length: odd harmonics of Fsc only, 10.7 MHz and up.
//
// Which one is read off the Main's PHASE_INC, within +-1/2048 (488 ppm). That also absorbs the
// Main's own error, 60 to 125 ppm: this framework reports no frame length, so it estimates the
// pixel clock from one line. Any other rate (PAL-M, 1100 ppm from NTSC) gets the accumulator.
`timescale 1ns/1ps
module yc_exact (
	input  wire        refclk,     // 50 MHz: the core PLL's own reference pin
	input  wire        refclk_p,   // 50 MHz on another pin: one pin reaches only 3 PLL sites, and two are taken
	input  wire        clk2x,      // 54 MHz
	input  wire [39:0] phase_inc,  // the Main's PHASE_INC, 2^40 x Fsc / 27 MHz
	input  wire        en,
	output wire        subc        // 1 when disabled
);
localparam [39:0] INC_NTSC = 40'd145768587016;
localparam [39:0] INC_PAL  = 40'd180548717361;

wire clk_n8, clk_p8;
yc_pll #(.FRAC("false"), .FREQ("28.636363 MHz")) pll_ntsc (.refclk(refclk), .outclk(clk_n8));
yc_pll #(.FRAC("true"),  .FREQ("35.468950 MHz")) pll_pal  (.refclk(refclk_p), .outclk(clk_p8));

reg [2:0] dn = 3'd0;
reg [2:0] dp = 3'd0;
always @(posedge clk_n8) dn <= dn + 3'd1;
always @(posedge clk_p8) dp <= dp + 3'd1;

// quasi-static: phase_inc moves only when the Main reports a new video mode
reg sel_n = 1'b0, sel_p = 1'b0, en_r = 1'b0;
always @(posedge clk2x) begin
	sel_n <= (phase_inc > INC_NTSC - (INC_NTSC >> 11)) && (phase_inc < INC_NTSC + (INC_NTSC >> 11));
	sel_p <= (phase_inc > INC_PAL  - (INC_PAL  >> 11)) && (phase_inc < INC_PAL  + (INC_PAL  >> 11));
	en_r  <= en;
end

wire nco;
yc_subc yc_subc (.clk2x(clk2x), .phase_inc(phase_inc), .en(1'b1), .subc(nco));

assign subc = ~en_r | (sel_n ? dn[2] : sel_p ? dp[2] : nco);
endmodule

module yc_pll #(parameter FRAC = "false", parameter FREQ = "28.636363 MHz") (
	input  wire refclk,
	output wire outclk
);
altera_pll #(
	.fractional_vco_multiplier(FRAC),
	.reference_clock_frequency("50.0 MHz"),
	.operation_mode("direct"),
	.number_of_clocks(1),
	.output_clock_frequency0(FREQ),
	.phase_shift0("0 ps"),
	.duty_cycle0(50),
	.pll_type("General"),
	.pll_subtype("General")
) altera_pll_i (
	.rst(1'b0), .outclk(outclk), .locked(), .fboutclk(), .fbclk(1'b0), .refclk(refclk)
);
endmodule
