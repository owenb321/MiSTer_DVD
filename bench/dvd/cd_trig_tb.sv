// cd_trig_tb.sv -- dvd/cd_trig.sv: a mark takes the next picture's time, the count never comes back to 0
// before a flush, and a flush forgets a sector whose picture had not come (run_vcd_trick.sh).
`timescale 1ns/1ps
module cd_trig_tb;
    reg clk = 0, rst_n = 0, trig = 0, pv = 0;  reg [12:0] pts = 0;  wire [16:0] mark;  integer i, want;
    always #5 clk = ~clk;
    cd_trig dut (.clk(clk), .rst_n(rst_n), .trig(trig), .pts(pts), .pts_valid(pv), .mark(mark));
    task tick(input t, input p, input [12:0] v); begin @(negedge clk); trig = t; pv = p; pts = v; @(negedge clk); trig = 0; pv = 0; end endtask
    task is(input [3:0] n, input [12:0] t); if (mark !== {n, t}) $fatal(1, "FAIL [mark] %0d %0d, not %0d %0d", mark[16:13], mark[12:0], n, t); endtask
    initial begin
        repeat (3) @(negedge clk); rst_n = 1;
        is(0, 0);  tick(0, 1, 100);  is(0, 0);                       // a time without a mark
        for (i = 1; i <= 40; i = i + 1) begin
            want = (i - 1) % 15 + 1;
            tick(1, 0, 7);  tick(1, 0, 7);                           // two sectors of one picture
            is(i == 1 ? 0 : (i - 2) % 15 + 1, i == 1 ? 0 : 200 + i - 1);
            tick(0, 1, 200 + i);  is(want, 200 + i);
            tick(0, 1, 5000);     is(want, 200 + i);
        end
        tick(1, 0, 0);  rst_n = 0;  @(negedge clk);  rst_n = 1;  is(0, 0);
        tick(0, 1, 300);  is(0, 0);
        tick(1, 1, 301);  is(0, 0);  tick(0, 1, 302);  is(1, 302);   // a time in the mark's own cycle is not its
        $display("cd_trig: PASS");  $finish;
    end
endmodule
