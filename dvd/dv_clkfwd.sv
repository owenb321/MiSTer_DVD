// dv_clkfwd.sv -- DVD-FORK (Direct Video 480p, docs/direct_video.md)
//
// What the HDMI_TX_CLK DDIO is fed. In Direct Video the HDMI output registers run on a
// clock at TWICE clk_vid (54 MHz, same PLL, so the 27->54 paths are synchronous and timed):
//   two_x=1  the transmitter gets the 54 MHz clock, and every 27 MHz pixel is naturally
//            registered twice (pixel repetition 2). Used for the 31 kHz rasters.
//   two_x=0  the transmitter gets a 27 MHz clock made here, so 480i is sent as before.
// Outside Direct Video (dv=0, clk_tx = the scaler's clock) the DDIO gets the stock 0/1.
//
// The 27 MHz clock: `tog` flips on every clk_vid edge and rides the same number of clk_tx
// registers as the pixel data. When the stage about to be output differs from the one on the
// pins, the next clk_tx cycle is the FIRST half of a pixel, so the clock goes low; it rises in
// the middle of the pixel, like the stock inverted clock does.
`timescale 1ns/1ps
module dv_clkfwd (
	input  wire clk_vid,
	input  wire clk_tx,
	input  wire dv,       // Direct Video is what the pins carry
	input  wire two_x,
	output wire ddio_h,
	output wire ddio_l
);
reg tog = 1'b0;
always @(posedge clk_vid) tog <= ~tog;

// t1 = hdmi_dv_data's stage, t2 = d's stage, t3 = hdmi_out_d's stage (sys_top.v)
reg t1 = 1'b0, t2 = 1'b0, t3 = 1'b0;
always @(posedge clk_tx) begin
	t1 <= tog;
	t2 <= t1;
	t3 <= t2;
end

wire half   = dv & ~two_x;
wire second = ~(t2 ^ t3);
assign ddio_h = half & second;
assign ddio_l = ~half | second;
endmodule
