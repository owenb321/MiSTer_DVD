// hli_box.sv -- nav_pci's firmware half beside it in a bench (docs/firmware_model.md §4n):
// dvd/fw/hli.h built natively (tools/hli_host.c), driving the hw_* window with real bus
// accesses and no time between them. Verilator only (DPI). Usage: the bench declares nothing;
// `HLI_BOX(clk) before nav_pci and `HLI_PORTS in its port list.
`ifndef HLI_BOX_SV
`define HLI_BOX_SV
module hli_box (input wire clk, output reg stb, output reg we, output reg [13:2] addr,
                output reg [31:0] wdata, input wire ack, input wire [31:0] rdata);
    import "DPI-C" function void hli_step(input int cyc, input int ack, input int rdata,
        output int stb, output int we, output int addr, output int wdata);
    int cyc = 0, s, w, a, d;
    bit hold = 0;                 // a bench may stop the firmware (between passes)
    initial begin stb = 0; we = 0; addr = 0; wdata = 0; end
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (!hold || stb) begin
            hli_step(cyc, {31'd0, ack}, rdata, s, w, a, d);
            stb <= s[0]; we <= w[0]; addr <= a[13:2]; wdata <= d;
        end
    end
endmodule
`define HLI_BOX(CLK) \
    wire hbx_stb, hbx_we, hbx_ack; wire [13:2] hbx_addr; wire [31:0] hbx_wdata, hbx_rdata; \
    hli_box hbx (.clk(CLK), .stb(hbx_stb), .we(hbx_we), .addr(hbx_addr), .wdata(hbx_wdata), \
                 .ack(hbx_ack), .rdata(hbx_rdata));
`define HLI_PORTS .hw_stb(hbx_stb), .hw_we(hbx_we), .hw_addr(hbx_addr), .hw_wdata(hbx_wdata), \
        .hw_ack(hbx_ack), .hw_rdata(hbx_rdata), .hw_want(), .hli_ovr(),
`endif
