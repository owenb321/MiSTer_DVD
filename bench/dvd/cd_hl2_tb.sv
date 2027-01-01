// cd_hl2_tb.sv -- dvd/cd_hl2.sv: the second highlighted area hits exactly its box, one clock after
// the query, only while it is on and there is one, and only there do its colours take over.
`timescale 1ns/1ps
module cd_hl2_tb;
    reg clk = 0, en = 1, there = 1;  always #5 clk = ~clk;
    reg [11:0] qx = 0, qy = 0;  wire hit;  wire [31:0] coli;  integer bad = 0, n = 0, m, x, y;
    cd_hl2 dut (.clk(clk), .en(en), .w_x({there, 1'b0, 10'd37, 2'b11, 10'd52, 8'hFF}), .w_y({10'h3FF, 10'd9, 2'b11, 10'd14}),
        .w_coli(32'h32108421), .qx(qx), .qy(qy), .coli1(32'hFEDC1248), .hit(hit), .coli(coli));
    initial begin
        for (m = 0; m < 3; m = m + 1) begin
            en = m != 1; there = m != 2;
            for (y = 0; y < 20; y = y + 1) for (x = 30; x < 60; x = x + 1) begin : p
                reg want;
                @(negedge clk); qx = x; qy = y; @(posedge clk); #1;
                want = m == 0 && x >= 37 && x <= 52 && y >= 9 && y <= 14; n = n + want;
                if (hit !== want || coli !== (want ? 32'h32108421 : 32'hFEDC1248)) bad = bad + 1;
            end
        end
        en = 1; there = 1; @(negedge clk); qx = 12'hFFF; qy = 10; @(posedge clk); #1; if (hit !== 1'b0) bad = bad + 1;   // the border
        qx = 40 + 1024; @(posedge clk); #1; if (hit !== 1'b0) bad = bad + 1;
        if (bad || n != 96) $fatal(1, "cd_hl2_tb: FAIL %0d bad, %0d hits", bad, n);
        $display("cd_hl2_tb: PASS"); $finish;
    end
endmodule
