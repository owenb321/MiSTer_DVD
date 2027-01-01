// fw_pal_tb.sv -- run_fw_logo.sh [pal]: dvd/pgc_palette.sv against dvd/fw/pal.h's pal_rgb, whose
// answers the runner wrote to pal.txt ("entry-word rgb", hex). The mount's grey ramp must be the
// module's reset table.
`timescale 1ns/1ps
module fw_pal_tb;
    parameter TXT = "pal.txt";
    reg clk = 0, rst_n = 0, we = 0;  reg [3:0] a = 0;  reg [31:0] d = 0;
    always #5 clk = ~clk;
    wire [23:0] rgb;
    pgc_palette dut (.clk(clk), .rst_n(rst_n), .pal_we(we), .pal_waddr(a), .pal_wdata(d),
                     .idx(a), .rgb_r(rgb[23:16]), .rgb_g(rgb[15:8]), .rgb_b(rgb[7:0]));
    integer fd, n = 0, bad = 0, i;  reg [31:0] e, w;
    initial begin
        repeat (3) @(negedge clk); rst_n = 1; @(negedge clk);
        fd = $fopen(TXT, "r"); if (fd == 0) $fatal(1, "no %s", TXT);
        while ($fscanf(fd, "%h %h", e, w) == 2) begin
            if (n < 16) begin a = n[3:0]; #1; end          // the ramp, before any write
            else begin @(negedge clk); a = n[3:0]; d = e; we = 1; @(negedge clk); we = 0; @(negedge clk); end
            if (rgb !== w[23:0]) begin if (bad < 4) $display("fw_pal_tb: %h -> %h, the module %h", e, w[23:0], rgb); bad++; end
            n++;
        end
        if (n < 50000 || bad != 0) $fatal(1, "fw_pal_tb: FAIL (%0d entries, %0d differ)", n, bad);
        $display("fw_pal_tb: PASS (%0d entries)", n); $finish;
    end
endmodule
