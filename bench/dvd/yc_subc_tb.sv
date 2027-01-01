// yc_subc_tb.sv -- each edge of the generated subcarrier lands within one half cycle of clk2x of
// the ideal one, the count of cycles is exact, and nothing glitches. +inc= picks the standard.
`timescale 1ns/1ps
module yc_subc_tb;
reg clk = 0; always #5 clk = ~clk;          // 1 half cycle = 5 ns here (9.26 ns on the board)
reg [39:0] inc; reg en = 0; wire o;
yc_subc dut(.clk2x(clk), .phase_inc(inc), .en(en), .subc(o));
real per, t0, t, lo, hi, e, tl; integer k, bad;
initial begin
	if (!$value$plusargs("inc=%d", inc)) inc = 40'd145768587016;
	per = 1099511627776.0 / inc * 20.0;     // ns per cycle: 2^40/inc clocks of clk2x/2
	repeat (10) @(posedge clk);
	#1 if (o !== 1'b1) $fatal(1, "FAIL: disabled output is not 1");
	en = 1; repeat (10) @(posedge clk);
	@(posedge o); t0 = $realtime; tl = t0; lo = 0; hi = 0; bad = 0;
	for (k = 1; k <= 200000; k = k + 1) begin
		@(negedge o); if ($realtime - tl < per * 0.5 - 5.01) bad = bad + 1; tl = $realtime;
		@(posedge o); t = $realtime; if (t - tl < per * 0.5 - 5.01) bad = bad + 1; tl = t;
		e = (t - t0) - k * per;
		if (e < lo) lo = e; if (e > hi) hi = e;
		if (hi - lo > 100.0) $fatal(1, "FAIL: edges spread %.3f ns after %0d cycles: wrong rate", hi - lo, k);
	end
	$display("inc %0d: 200000 cycles, edge error %.3f .. %.3f ns, short halves %0d", inc, lo, hi, bad);
	if (hi - lo > 5.01) $fatal(1, "FAIL: edges spread %.3f ns, one half cycle is 5", hi - lo);
	if (bad != 0) $fatal(1, "FAIL: %0d short halves (glitch)", bad);
	$display("PASS"); $finish;
end
initial begin #60_000_000 $fatal(1, "FAIL: timeout"); end
endmodule
