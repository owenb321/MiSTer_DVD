// fw_cpu_sys.sv -- the player CPU subsystem (docs/firmware_model.md phase 1 spike).
//
// VexRiscv_Lite (dvd/cpu) with one tightly coupled RAM that both its buses see, and
// everything else in the address space handed out on a simple I/O port:
//
//   0x0000_0000 .. TCM_BYTES-1   TCM: code, data, stack. Power-up contents = FW_HEX
//   anything else                io_* (one access at a time; the core decodes it)
//
// The TCM is one single-port M10K group that both buses share, data first (see the
// TCM block for why not dual port). Reads are registered, so a Wishbone beat takes two
// cycles (strobe, then ack with the data), as in the bench model bench/dvd/fw_cpu_tb.sv,
// plus any cycles an instruction refill waits behind the data bus.
//
// Spike scope: the image is the RAM's power-up contents (D4-style, dts_decoder.md).
// The DDR3 copy over ram2, the checksum and the reset hold are later phase 1 steps.
//
// FW_HEX (simulation only; synthesis reads dvd/fw/tcm.mif, see the TCM block) is
// deliberately not called INIT_FILE: in Quartus 17 a parameter of that name leaks into
// a module's other inferred RAMs (CLAUDE.md, cross-cutting lessons).
module fw_cpu_sys #(
    parameter TCM_BYTES = 16384,
    parameter FW_HEX    = "dvd/fw/selftest.hex"
) (
    input             clk,
    input             reset,          // active high, synchronous to clk

    output     [31:0] io_addr,        // byte address
    output     [31:0] io_wdata,
    output      [3:0] io_sel,
    output            io_we,
    output            io_stb,         // held until io_ack
    input             io_ack,         // one cycle; io_rdata valid with it
    input      [31:0] io_rdata,
    input      [31:0] irq             // externalInterruptArray (unused by the spike firmware)
);
    localparam AW = $clog2(TCM_BYTES / 4);

    wire        i_cyc, i_stb, i_we;  wire [29:0] i_adr;  wire [31:0] i_mosi;  wire [3:0] i_sel;
    wire        d_cyc, d_stb, d_we;  wire [29:0] d_adr;  wire [31:0] d_mosi;  wire [3:0] d_sel;
    wire [2:0]  i_cti, d_cti;        wire [1:0]  i_bte, d_bte;
    reg         i_ack = 1'b0, d_tack = 1'b0;
    wire [31:0] i_miso, d_tdata;
    wire        d_ack;
    wire [31:0] d_miso;

    VexRiscv cpu (
        .externalResetVector(32'h0), .timerInterrupt(1'b0), .softwareInterrupt(1'b0),
        .externalInterruptArray(irq),
        .iBusWishbone_CYC(i_cyc), .iBusWishbone_STB(i_stb), .iBusWishbone_ACK(i_ack),
        .iBusWishbone_WE(i_we), .iBusWishbone_ADR(i_adr), .iBusWishbone_DAT_MISO(i_miso),
        .iBusWishbone_DAT_MOSI(i_mosi), .iBusWishbone_SEL(i_sel), .iBusWishbone_ERR(1'b0),
        .iBusWishbone_CTI(i_cti), .iBusWishbone_BTE(i_bte),
        .dBusWishbone_CYC(d_cyc), .dBusWishbone_STB(d_stb), .dBusWishbone_ACK(d_ack),
        .dBusWishbone_WE(d_we), .dBusWishbone_ADR(d_adr), .dBusWishbone_DAT_MISO(d_miso),
        .dBusWishbone_DAT_MOSI(d_mosi), .dBusWishbone_SEL(d_sel), .dBusWishbone_ERR(1'b0),
        .dBusWishbone_CTI(d_cti), .dBusWishbone_BTE(d_bte),
        .clk(clk), .reset(reset));

    // ---- the TCM: ONE single-port M10K group, shared by both buses ----
    // Data first; instruction refills when the data bus does not want it. A true
    // dual-port version was inferred as TWO copies (Quartus 17 duplicated the RAM to
    // give each port its own read: 32 M10K for 16 KiB, 2026-12-24), and the I-cache
    // means fetches rarely reach the TCM, so one port costs few cycles (measured in
    // run_fw_cpu.sh [sys]). Coded to Intel's single-port byte-enable template
    // (packed bytes, an unconditional registered read): grep the map report for
    // "Inferred altsyncram" after any edit here.
    // Synthesis initialises the TCM from dvd/fw/tcm.mif (tools/fw_mif.py; `make -C dvd/fw
    // tcm.mif`), an EXTERNAL file, so a firmware-only change goes into a fitted design
    // with `quartus_cdb --update_mif` + `quartus_asm`: proven 2026-12-24 on 17.0.2, the
    // updated .rbf is bit-identical to a full compile of the new image
    // (docs/firmware_model.md 4a). A $readmemh initialisation would not work for that:
    // Quartus turns it into its own MIF at synthesis. Simulation keeps $readmemh(FW_HEX).
    (* ram_init_file = "dvd/fw/tcm.mif" *) reg [3:0][7:0] tcm [0:TCM_BYTES/4-1];
    // synthesis translate_off
    initial $readmemh(FW_HEX, tcm);
    // synthesis translate_on

    wire       d_tcm = d_adr[29:AW] == 0;
    wire       i_req = i_cyc & i_stb & ~i_ack & (i_adr[29:AW] == 0);
    wire       d_req = d_cyc & d_stb & d_tcm & ~d_tack;
    wire       g_d   = d_req;                    // the grant, this cycle
    wire       g_i   = i_req & ~d_req;
    wire [AW-1:0] t_a = g_d ? d_adr[AW-1:0] : i_adr[AW-1:0];
    wire       t_we  = g_d & d_we;
    reg [31:0] q;
    always @(posedge clk) begin
        if (t_we) begin
            if (d_sel[0]) tcm[t_a][0] <= d_mosi[7:0];
            if (d_sel[1]) tcm[t_a][1] <= d_mosi[15:8];
            if (d_sel[2]) tcm[t_a][2] <= d_mosi[23:16];
            if (d_sel[3]) tcm[t_a][3] <= d_mosi[31:24];
        end
        q <= tcm[t_a];
    end
    assign i_miso  = q;
    assign d_tdata = q;

    // an instruction fetch outside the TCM never acks: the CPU hangs visibly (the
    // bench's watchdog), rather than executing garbage
    always @(posedge clk) begin
        i_ack  <= reset ? 1'b0 : g_i;
        d_tack <= reset ? 1'b0 : g_d;
    end

    // ---- the I/O port: everything outside the TCM ----
    assign io_addr  = {d_adr, 2'b00};
    assign io_wdata = d_mosi;
    assign io_sel   = d_sel;
    assign io_we    = d_we;
    assign io_stb   = d_cyc & d_stb & ~d_tcm;

    assign d_ack  = d_tack | io_ack;
    assign d_miso = d_tack ? d_tdata : io_rdata;
endmodule
