// yc_exact_tb.sv -- which generator drives the pin for each PHASE_INC the Main can send, that the
// exact ones have equal half periods, and that a disabled output rests at 1. altera_pll is a model.
`timescale 1ns/1fs
module altera_pll #(parameter fractional_vco_multiplier="", reference_clock_frequency="", operation_mode="",
	number_of_clocks=1, output_clock_frequency0="", phase_shift0="", duty_cycle0=50, pll_type="", pll_subtype="")
	(input rst, output outclk, output locked, output fboutclk, input fbclk, input refclk);
real f; integer r; reg c = 0;
initial begin r = $sscanf(output_clock_frequency0, "%f", f); if (r != 1) $fatal(1, "FAIL: PLL frequency"); forever #(500.0/f) c = ~c; end
assign outclk = c;
endmodule
module yc_exact_tb;
reg clk = 0; always #9.259259 clk = ~clk;
reg [39:0] inc = 0; reg en = 0; wire o;
yc_exact dut(.refclk(1'b0), .refclk_p(1'b0), .clk2x(clk), .phase_inc(inc), .en(en), .subc(o));
integer errs = 0;
task arm(input [255:0] name, input [39:0] i, input real mhz, input exact);
	real a, t, h, hmin, hmax, f; integer k;
	begin
		inc = i; repeat (20) @(posedge clk);
		@(posedge o); a = $realtime; t = a; hmin = 1e9; hmax = 0;
		for (k = 0; k < 4000; k = k + 1) begin
			@(negedge o); h = $realtime - t; t = $realtime; if (h < hmin) hmin = h; if (h > hmax) hmax = h;
			@(posedge o); h = $realtime - t; t = $realtime; if (h < hmin) hmin = h; if (h > hmax) hmax = h;
		end
		f = 4000.0 * 1000.0 / (t - a);
		$display("%0s: %.6f MHz, half periods %.3f .. %.3f ns", name, f, hmin, hmax);
		if (f > mhz * 1.00001 || f < mhz * 0.99999) begin $display("FAIL %0s: rate, want %.6f", name, mhz); errs = errs + 1; end
		if (((hmax - hmin) < 0.01) !== exact) begin $display("FAIL %0s: evenness", name); errs = errs + 1; end
	end
endtask
initial begin
	inc = 40'd145768587016; repeat (50) @(posedge clk);
	if (o !== 1'b1) $fatal(1, "FAIL: disabled output is not 1");
	en = 1;
	arm("ntsc",       40'd145768587016, 3.579545, 1);
	arm("ntsc-63ppm", 40'd145759457000, 3.579545, 1);   // the Main's two estimates at 480i
	arm("ntsc+125ppm",40'd145786790000, 3.579545, 1);
	arm("pal",        40'd180548717361, 4.433619, 1);
	arm("pal+200ppm", 40'd180584827000, 4.433619, 1);
	arm("pal-m",      40'd145608300000, 3.575609, 0);   // 1100 ppm off: must not snap to NTSC
	if (errs != 0) $fatal(1, "%0d errors", errs);
	$display("PASS"); $finish;
end
initial begin #80_000_000 $fatal(1, "FAIL: timeout"); end
endmodule
