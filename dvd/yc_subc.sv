// yc_subc.sv -- DVD-FORK: the colour subcarrier for an external composite / S-Video encoder
// (vga_mode=subcarrier; the SuperStation One's Sony CXA chip), edge-placed to 9.26 ns.
//
// sys_top's stock generator is one bit of a phase accumulator on clk_vid. At 27 MHz an NTSC
// period is 7.54 clocks, so the edges land up to 37 ns off, and the square wave's harmonics
// fold back into the picture: 27 - 7 x 3.58 = 1.94 MHz at -17 dB, 5.22 MHz at -19 dB. On a CRT
// that is a set of fine lines, slanted when PHASE_INC is slightly off and vertical when it is
// exact. Here the accumulator runs on clk2x (54 MHz, same PLL) and both of its edges move the
// output: the same rate and the same PHASE_INC, four times finer.
//
// p moves on the rising edge only and n on the falling edge only, so p ^ n changes one input at
// a time and cannot glitch. An output DDIO cell would do too, but the pin is VGA_VS, and it
// would delay the vertical sync of every other mode.
`timescale 1ns/1ps
module yc_subc (
	input  wire        clk2x,      // twice the clock phase_inc is counted against
	input  wire [39:0] phase_inc,  // 2^40 x Fsc / (clk2x / 2): the Main's PHASE_INC
	input  wire        en,
	output wire        subc        // 1 when disabled
);
reg [41:0] acc = 42'd0;            // 2^42 a turn: phase_inc is one HALF cycle of clk2x
wire [41:0] mid = acc + {2'b00, phase_inc};
always @(posedge clk2x) acc <= acc + {1'b0, phase_inc, 1'b0};

reg h0 = 1'b0, h1 = 1'b0;          // the level for the high half and the low half
reg p  = 1'b0, n  = 1'b0;
reg h1d = 1'b0;
reg en_r = 1'b0;
always @(posedge clk2x) begin
	h0   <= acc[41];
	h1   <= mid[41];
	p    <= h0 ^ n;                 // after this edge p ^ n == h0
	h1d  <= h1;
	en_r <= en;
end
always @(negedge clk2x) n <= h1d ^ p;   // after this edge p ^ n == h1

assign subc = ~en_r | (p ^ n);
endmodule
