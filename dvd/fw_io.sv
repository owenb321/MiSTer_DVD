// fw_io.sv -- the player CPU's registers in the core (docs/firmware_model.md phase 2).
//
// Sits on dvd/fw_cpu_sys.sv's io_* port. Everything the firmware reads from or writes to
// the rest of the core goes through here, on clk_sys; a signal from another clock domain
// is synchronised in emu.sv before it reaches in_flat, as for any clk_sys consumer.
//
//   0x3000_0000 + 4k   IN[k]    (R)   core -> firmware, k < NIN   (sampled at the read)
//   0x3000_0100 + 4k   OUT[k]   (W)   firmware -> core, k < NOUT  (registered, reset 0;
//                                     write-only: a read is an IO_ERR, because a `|=` on
//                                     an OUT word would silently read 0 and clobber it)
//   0x3000_0200        TIME_US  (R)   free-running microseconds (CLK_HZ / 1e6 cycles)
//   0x3000_0204        CYCLES   (R)   free-running clk_sys cycles
//   0x3000_0300        EVENTS   (R)   sticky event bits: ev_pulse[k] sets bit k
//                               (W)   write 1s to clear those bits (W1C)
//   0x3000_0304        IO_ERR   (R)   sticky: an access outside this map happened
//   0x3000_0308        PULSE    (W)   pulse_out[k] is high for the ONE cycle after a write
//                                     with bit k set (a strobe for a consumer that wants a
//                                     one-cycle pulse; write its data OUT words first)
//   0x3000_0310        CAP_STAMP (R)  the CYCLES value at the last captured edge of cap_in
//   0x3000_0314        CAP_STAT (R)   {pending, overrun, 0..., cap_val[NCAP-1:0]}
//                               (W)   bit 31 clears pending, bit 30 clears overrun
//
// ★ Edge capture, so the firmware can be exact about TIME without polling fast: when
// cap_in differs from cap_val and nothing is pending, the new value and the cycle it
// appeared in are latched and pending is set. The firmware handles the edge at its
// own pace, from the stamp, so a module whose behaviour is counted in cycles from an
// edge (scrub_ctrl's ticks and tiers) is reproduced exactly, with only the outputs
// late. A second change while one is pending sets overrun (sticky) and is captured
// with a late stamp once pending clears; a change in the clearing cycle itself is
// captured with its true stamp.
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
    parameter NPULSE = 1,
    parameter NCAP   = 1,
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
    output reg  [NPULSE-1:0]    pulse_out,
    input         [NCAP-1:0]    cap_in,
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
    wire           a_pul  = io_addr == 32'h3000_0308;
    wire           a_cst  = io_addr == 32'h3000_0310;
    wire           a_cs   = io_addr == 32'h3000_0314;
    wire           a_ok   = a_in & ~io_we | a_out & io_we | (a_time | a_cyc | a_err | a_cst) & ~io_we
                          | a_ev | a_pul & io_we | a_cs;
    wire           acc    = io_stb & ~io_ack;
    wire [NEV-1:0] clr    = (acc & io_we & a_ev) ? io_wdata[NEV-1:0] : {NEV{1'b0}};

    reg  [NCAP-1:0] cap_val = 0;
    reg      [31:0] cap_stamp = 0;
    reg             cap_pend = 0, cap_ovr = 0;
    wire            cap_clr  = acc & io_we & a_cs & io_wdata[31];
    wire            cap_oclr = acc & io_we & a_cs & io_wdata[30];
    wire            cap_diff = cap_in != cap_val;
    wire            cap_take = cap_diff & (~cap_pend | cap_clr);

    integer b;
    always @(posedge clk) begin
        if (rst) begin
            io_ack   <= 1'b0;
            io_rdata <= 32'd0;
            out_flat <= {NOUT*32{1'b0}};
            ev       <= {NEV{1'b0}};
            io_err   <= 1'b0;
            pulse_out <= {NPULSE{1'b0}};
            cap_val  <= {NCAP{1'b0}};
            cap_stamp <= 32'd0;
            cap_pend <= 1'b0;
            cap_ovr  <= 1'b0;
        end else begin
            ev     <= (ev & ~clr) | ev_pulse;
            io_ack <= acc;
            pulse_out <= (acc & io_we & a_pul) ? io_wdata[NPULSE-1:0] : {NPULSE{1'b0}};
            if (cap_take) begin
                cap_val <= cap_in; cap_stamp <= cycles; cap_pend <= 1'b1;
            end else if (cap_clr) cap_pend <= 1'b0;
            if (cap_diff & cap_pend & ~cap_clr) cap_ovr <= 1'b1;
            else if (cap_oclr) cap_ovr <= 1'b0;
            if (acc) begin
                io_rdata <= 32'd0;
                if (!a_ok) io_err <= 1'b1;
                if (io_we) begin
                    if (a_out)
                        for (b = 0; b < 4; b = b + 1)
                            if (io_sel[b]) out_flat[io_addr[7:2]*32 + b*8 +: 8] <= io_wdata[b*8 +: 8];
                end else begin
                    if (a_in)   io_rdata <= in_flat[io_addr[7:2]*32 +: 32];
                    if (a_time) io_rdata <= us;
                    if (a_cyc)  io_rdata <= cycles;
                    if (a_ev)   io_rdata <= {{(32-NEV){1'b0}}, ev};
                    if (a_err)  io_rdata <= {31'd0, io_err};
                    if (a_cst)  io_rdata <= cap_stamp;
                    if (a_cs)   io_rdata <= {cap_pend, cap_ovr, {(30-NCAP){1'b0}}, cap_val};
                end
            end
        end
    end
endmodule
