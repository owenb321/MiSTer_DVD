// fw_cpu_tb.sv -- the firmware-model CPU spike's bench (docs/firmware_model.md phase 1).
//
// VexRiscv_Lite (dvd/cpu) on a 16 KiB RAM that both Wishbone buses see, plus the
// spike's MMIO (dvd/fw/mmio.h): TRACE, DONE, MARK at 0x1000_0000. It writes
//   T <word>          every TRACE store
//   S <addr> <word>   every RAM store, as the memory word AFTER the store (so the
//                     ISS comparison does not depend on how the core drives SEL/lanes)
//   M <n> <cycle>     every MARK (the cycle count is the budget measurement)
//   D <word>          DONE, then the bench ends
// to +TRACE=<file>. tools/rv32_iss.py writes the same lines from the same image, and
// run_fw_cpu.sh diffs the two, plus the host build's T/D lines.
//
// +HEX=<file>    the image ($readmemh, one 32-bit word per line)
// +ACKWAIT=<n>   extra wait states on every bus ack (0 default): the result must not move
// +IFO=<file>    words for the read-only window at 0x2000_0000 (tools/fw_ifo.py)
`timescale 1ns/1ps
module fw_cpu_tb;
    reg clk = 0, reset = 1;
    always #18.5 clk = ~clk;                  // ~27 MHz, clk_sys

    localparam WORDS = 4096;
    reg [31:0] mem [0:WORDS-1];
    localparam IFO_WORDS = 16384;             // +IFO: a read-only 64 KiB window at 0x2000_0000
    reg [31:0] ifo [0:IFO_WORDS-1];

    wire        i_cyc, i_stb, i_we;  wire [29:0] i_adr;  wire [31:0] i_mosi;  wire [3:0] i_sel;
    wire        d_cyc, d_stb, d_we;  wire [29:0] d_adr;  wire [31:0] d_mosi;  wire [3:0] d_sel;
    wire [2:0]  i_cti, d_cti;        wire [1:0]  i_bte, d_bte;
    reg         i_ack = 0, d_ack = 0;
    reg  [31:0] i_miso = 0, d_miso = 0;

    VexRiscv cpu (
        .externalResetVector(32'h0), .timerInterrupt(1'b0), .softwareInterrupt(1'b0),
        .externalInterruptArray(32'h0),
        .iBusWishbone_CYC(i_cyc), .iBusWishbone_STB(i_stb), .iBusWishbone_ACK(i_ack),
        .iBusWishbone_WE(i_we), .iBusWishbone_ADR(i_adr), .iBusWishbone_DAT_MISO(i_miso),
        .iBusWishbone_DAT_MOSI(i_mosi), .iBusWishbone_SEL(i_sel), .iBusWishbone_ERR(1'b0),
        .iBusWishbone_CTI(i_cti), .iBusWishbone_BTE(i_bte),
        .dBusWishbone_CYC(d_cyc), .dBusWishbone_STB(d_stb), .dBusWishbone_ACK(d_ack),
        .dBusWishbone_WE(d_we), .dBusWishbone_ADR(d_adr), .dBusWishbone_DAT_MISO(d_miso),
        .dBusWishbone_DAT_MOSI(d_mosi), .dBusWishbone_SEL(d_sel), .dBusWishbone_ERR(1'b0),
        .dBusWishbone_CTI(d_cti), .dBusWishbone_BTE(d_bte),
        .clk(clk), .reset(reset));

    integer f, cyc = 0, ackwait = 0, iw = 0, dw = 0, i;
    reg [4095:0] hex, trace;
    initial begin
        for (i = 0; i < WORDS; i = i + 1) mem[i] = 32'h0;
        for (i = 0; i < IFO_WORDS; i = i + 1) ifo[i] = 32'h0;
        if ($value$plusargs("IFO=%s", hex)) $readmemh(hex, ifo);
        if (!$value$plusargs("HEX=%s", hex)) $fatal(1, "fw_cpu_tb: +HEX=<image> missing");
        if (!$value$plusargs("TRACE=%s", trace)) $fatal(1, "fw_cpu_tb: +TRACE=<file> missing");
        if (!$value$plusargs("ACKWAIT=%d", ackwait)) ackwait = 0;
        $readmemh(hex, mem);
        f = $fopen(trace, "w");
        repeat (8) @(posedge clk);
        reset <= 0;
    end

    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (cyc > 2_000_000) $fatal(1, "fw_cpu_tb: no DONE after 2M cycles (pc stuck?)");
    end

    // instruction bus: classic Wishbone, one beat per ack, ACKWAIT wait states
    always @(posedge clk) begin
        i_ack <= 1'b0;
        if (i_cyc && i_stb && !i_ack) begin
            if (iw < ackwait) iw <= iw + 1;
            else begin
                iw <= 0;
                i_ack <= 1'b1;
                i_miso <= (i_adr < WORDS) ? mem[i_adr] : 32'hxxxxxxxx;
            end
        end
    end

    // data bus: RAM below 16 KiB, MMIO at 0x1000_0000
    wire [31:0] d_addr = {d_adr, 2'b00};
    wire        d_mmio = d_addr[31:28] == 4'h1;
    wire        d_ifo  = d_addr[31:28] == 4'h2;
    reg  [31:0] nw;
    always @(posedge clk) begin
        d_ack <= 1'b0;
        if (d_cyc && d_stb && !d_ack) begin
            if (dw < ackwait) dw <= dw + 1;
            else begin
                dw <= 0;
                d_ack <= 1'b1;
                if (d_mmio) begin
                    d_miso <= 32'h0;
                    if (d_we) case (d_addr[7:0])
                        8'h00: $fwrite(f, "T %08x\n", d_mosi);
                        8'h04: begin
                            $fwrite(f, "D %08x\n", d_mosi);
                            $fclose(f);
                            $display("fw_cpu_tb: DONE %08x after %0d cycles", d_mosi, cyc);
                            $finish;
                        end
                        8'h08: begin
                            $fwrite(f, "M %0d %0d\n", d_mosi, cyc);
                            $display("fw_cpu_tb: MARK %0d at cycle %0d", d_mosi, cyc);
                        end
                        default: $fatal(1, "fw_cpu_tb: MMIO write to %08x", d_addr);
                    endcase
                end else if (d_ifo) begin
                    if (d_we || d_addr[27:16] != 0) $fatal(1, "fw_cpu_tb: IFO window access %08x (we=%0d)", d_addr, d_we);
                    d_miso <= ifo[d_adr[13:0]];
                end else if (d_adr >= WORDS) begin
                    $fatal(1, "fw_cpu_tb: data access outside RAM: %08x", d_addr);
                end else if (d_we) begin
                    nw = mem[d_adr];
                    if (d_sel[0]) nw[7:0]   = d_mosi[7:0];
                    if (d_sel[1]) nw[15:8]  = d_mosi[15:8];
                    if (d_sel[2]) nw[23:16] = d_mosi[23:16];
                    if (d_sel[3]) nw[31:24] = d_mosi[31:24];
                    mem[d_adr] <= nw;
                    $fwrite(f, "S %08x %08x\n", d_addr, nw);
                end else begin
                    d_miso <= mem[d_adr];
                end
            end
        end
    end
endmodule
