// fw_io.sv -- the player CPU's registers in the core (docs/firmware_model.md phase 2).
//
// Sits on dvd/fw_cpu_sys.sv's io_* port. Everything the firmware reads from or writes to
// the rest of the core goes through here, on clk_sys; a signal from another clock domain
// is synchronised in emu.sv before it reaches in_flat, as for any clk_sys consumer.
//
//   0x3000_0000 + 4k   IN[k]    (R)   core -> firmware, k < NIN   (sampled at the read)
//   0x3000_0100 + 4k   OUT[k]   (R/W) firmware -> core, k < NOUT  (registered, reset 0)
//   0x3000_0200        TIME_US  (R)   free-running microseconds (CLK_HZ / 1e6 cycles)
//   0x3000_0204        CYCLES   (R)   free-running clk_sys cycles
//   0x3000_0300        EVENTS   (R)   sticky event bits: ev_pulse[k] sets bit k
//                               (W)   write 1s to clear those bits (W1C)
//   0x3000_0304        IO_ERR   (R)   sticky: an access outside this map happened
//
// ★ Events are latched here, never polled as levels: a one-cycle pulse that the firmware
// read as a level would be lost between two loop passes (CLAUDE.md "One-cycle pulses
// ANDed with a level that settles later never fire. Latch the event."). A pulse that
// arrives in the same cycle as the clear that would have cleared it stays set.
//
// ★ An access outside the map is acked (so the CPU never hangs on a stray pointer),
// reads 0, and sets IO_ERR, which emu.sv routes to telemetry: never silent.
//
// The slot numbers are in dvd/fw/io.h; tools/check_fw_io_wiring.py checks that emu.sv
// wires the same ones.
module fw_io #(
    parameter NIN    = 8,
    parameter NOUT   = 8,
    parameter NEV    = 8,
    parameter CLK_HZ = 27_000_000
) (
    input                       clk,
    input                       rst,          // active high, synchronous

    input             [31:0]    io_addr,
    input             [31:0]    io_wdata,
    input              [3:0]    io_sel,
    input                       io_we,
    input                       io_stb,
    output reg                  io_ack,
    output reg        [31:0]    io_rdata,

    input       [NIN*32-1:0]    in_flat,
    output reg [NOUT*32-1:0]    out_flat,
    input          [NEV-1:0]    ev_pulse,
    output reg                  io_err
);
    localparam USDIV = CLK_HZ / 1_000_000;

    reg [31:0] us = 0, cycles = 0;
    reg [$clog2(USDIV+1)-1:0] usc = 0;
    always @(posedge clk) begin
        cycles <= cycles + 32'd1;
        if (usc == USDIV - 1) begin usc <= 0; us <= us + 32'd1; end
        else usc <= usc + 1'b1;
    end

    reg  [NEV-1:0] ev = 0;
    wire           a_in   = io_addr[31:8] == 24'h300000 && io_addr[7:2] < NIN;
    wire           a_out  = io_addr[31:8] == 24'h300001 && io_addr[7:2] < NOUT;
    wire           a_time = io_addr == 32'h3000_0200;
    wire           a_cyc  = io_addr == 32'h3000_0204;
    wire           a_ev   = io_addr == 32'h3000_0300;
    wire           a_err  = io_addr == 32'h3000_0304;
    wire           a_ok   = a_in | a_out | a_time | a_cyc | a_ev | a_err;
    wire           acc    = io_stb & ~io_ack;
    wire [NEV-1:0] clr    = (acc & io_we & a_ev) ? io_wdata[NEV-1:0] : {NEV{1'b0}};

    integer b;
    always @(posedge clk) begin
        if (rst) begin
            io_ack   <= 1'b0;
            io_rdata <= 32'd0;
            out_flat <= {NOUT*32{1'b0}};
            ev       <= {NEV{1'b0}};
            io_err   <= 1'b0;
        end else begin
            ev     <= (ev & ~clr) | ev_pulse;
            io_ack <= acc;
            if (acc) begin
                io_rdata <= 32'd0;
                if (!a_ok) io_err <= 1'b1;
                if (io_we) begin
                    if (a_out)
                        for (b = 0; b < 4; b = b + 1)
                            if (io_sel[b]) out_flat[io_addr[7:2]*32 + b*8 +: 8] <= io_wdata[b*8 +: 8];
                end else begin
                    if (a_in)   io_rdata <= in_flat[io_addr[7:2]*32 +: 32];
                    if (a_out)  io_rdata <= out_flat[io_addr[7:2]*32 +: 32];
                    if (a_time) io_rdata <= us;
                    if (a_cyc)  io_rdata <= cycles;
                    if (a_ev)   io_rdata <= {{(32-NEV){1'b0}}, ev};
                    if (a_err)  io_rdata <= {31'd0, io_err};
                end
            end
        end
    end
endmodule
