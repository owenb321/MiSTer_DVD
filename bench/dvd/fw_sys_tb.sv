// fw_sys_tb.sv -- dvd/fw_cpu_sys.sv as the core would see it: the image in the TCM's
// power-up contents, everything else on its io_* port. The bench serves the spike's
// MMIO (TRACE/DONE/MARK, dvd/fw/mmio.h) and the read-only IFO window on that port and
// writes T/M/D lines like fw_cpu_tb.sv (no S lines: the TCM is inside the module).
// run_fw_cpu.sh's [sys] arm compares its T/D with the host build's.
//
// -Pfw_sys_tb.FW_HEX="<image>"   +TRACE=<file>   +IFO=<words>   +IOWAIT=<n>
// +XHEX=<image.xhex> +XLAT=<n>: the XMEM window (fw_xmem_bm.svh; run_fw_cpu.sh [xmem])
`timescale 1ns/1ps
module fw_sys_tb;
    parameter FW_HEX = "dvd/fw/selftest.hex";
    reg clk = 0, reset = 1;
    always #18.5 clk = ~clk;

    wire [31:0] io_addr, io_wdata;  wire [3:0] io_sel;  wire io_we, io_stb;
    reg         io_ack = 0;  reg [31:0] io_rdata = 0;

    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.TCM_BYTES(16384), .TCM_RO(16'h0), .FW_HEX(FW_HEX)) dut (
        .clk(clk), .reset(reset),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'h0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));

    localparam IFO_WORDS = 16384;
    reg [31:0] ifo [0:IFO_WORDS-1];
    integer f, cyc = 0, iowait = 0, w = 0, i;
    reg [4095:0] trace, hex;
    initial begin
        for (i = 0; i < IFO_WORDS; i = i + 1) ifo[i] = 32'h0;
        if ($value$plusargs("IFO=%s", hex)) $readmemh(hex, ifo);
        if (!$value$plusargs("TRACE=%s", trace)) $fatal(1, "fw_sys_tb: +TRACE=<file> missing");
        if (!$value$plusargs("IOWAIT=%d", iowait)) iowait = 0;
        f = $fopen(trace, "w");
        repeat (8) @(posedge clk);
        reset <= 0;
    end
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (cyc > 2_000_000) $fatal(1, "fw_sys_tb: no DONE after 2M cycles");
    end

    always @(posedge clk) begin
        io_ack <= 1'b0;
        if (io_stb && !io_ack) begin
            if (w < iowait) w <= w + 1;
            else begin
                w <= 0;
                io_ack <= 1'b1;
                io_rdata <= 32'h0;
                if (io_addr[31:28] == 4'h1 && io_we) case (io_addr[7:0])
                    8'h00: $fwrite(f, "T %08x\n", io_wdata);
                    8'h04: begin
                        $fwrite(f, "D %08x\n", io_wdata); $fclose(f);
                        $display("fw_sys_tb: DONE %08x after %0d cycles, %0d XMEM line misses", io_wdata, cyc, xm_miss);
                        $finish;
                    end
                    8'h08: $fwrite(f, "M %0d %0d\n", io_wdata, cyc);
                    default: $fatal(1, "fw_sys_tb: MMIO write to %08x", io_addr);
                endcase
                else if (io_addr[31:28] == 4'h2 && !io_we && io_addr[27:16] == 0)
                    io_rdata <= ifo[io_addr[15:2]];
                else
                    $fatal(1, "fw_sys_tb: io access %08x we=%0d", io_addr, io_we);
            end
        end
    end
endmodule
