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
//   0x3000_0200        (retired: TIME_US, free-running microseconds. No firmware read it,
//                      and CYCLES serves every timing need; now an unmapped IO_ERR)
//   0x3000_0204        CYCLES   (R)   free-running clk_sys cycles
//   0x3000_0300        EVENTS   (R)   sticky event bits: ev_pulse[k] sets bit k
//                               (W)   write 1s to clear those bits (W1C)
//   0x3000_0304        IO_ERR   (R)   sticky: an access outside this map happened
//   0x3000_0308        PULSE    (W)   pulse_out[k] is high for the ONE cycle after a write
//                                     with bit k set (a strobe for a consumer that wants a
//                                     one-cycle pulse; write its data OUT words first)
//   0x3000_030C        EV_OVR   (R)   sticky per event: ev_pulse[k] arrived while bit k was
//                                     still set (and not being cleared): one was not seen
//                               (W)   write 1s to clear (W1C)
//   0x3000_0310        CAP_STAMP (R)  the CYCLES value at the last captured edge of cap_in
//   0x3000_0314        CAP_STAT (R)   {pending, overrun, 0..., cap_val[NCAP-1:0]}
//                               (W)   bit 31 clears pending, bit 30 clears overrun
//   0x3000_0380 + 4k   EV_STAMP[k] (R) the CYCLES value when event k (k < NEVS) was taken
//   0x3000_03C0 + 4k   EV_DAT[k] (R)  word k (k < NDAT) of ev_dat, latched when event 0
//                                     was taken
//   0x2000_0000 ..     RW window (RW_EN=1): passed through to the reader's rw_* port
//   0x2000_3FFF                       (docs/firmware_model.md §4d), acked when the reader
//                                     acks, so it may take several cycles. Word writes only
//                                     (a partial write is an IO_ERR and is not passed on).
//   0x2000_4000 ..     RW window 2 (RW_EN=1): the same, to dvd_vm's vw_* port (§4m); the
//   0x2000_7FFF                       share rw_we / rw_addr / rw_wdata, as does
//   0x2000_8000 ..     RW window 3 (RW_EN=1): the same, to nav_pci's hw_* port (§4n)
//   0x2000_BFFF
//   0x2000_C000 ..     the overlay window (RW_EN=1), WRITE ONLY: word k -> dvd/ov_draw.sv's
//   0x2000_C1FF                       address k (k < 128), one cycle, never waits. A read is
//                                     an IO_ERR, as is a partial write.
//
// ★ Stamped events, so the firmware can ORDER what happened inside one loop pass: an
// event is "taken" when its pulse arrives with its bit clear (or in the clearing cycle),
// and only then are its stamp (and, for event 0, the ev_dat words) latched. They stay put
// until the firmware clears the bit, so what it reads after seeing the bit belongs to
// that event; a pulse arriving meanwhile sets EV_OVR instead of overwriting them.
// (dvd/lin_rate.sv's video PTS, paired with the reader position in the same cycle, is
// event 0, and mount, flush and the 1 Hz tick are ordered against it by their stamps.)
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
    parameter NEVS   = 0,         // events 0..NEVS-1 carry a stamp
    parameter NDAT   = 0,         // ev_dat words latched with event 0
    parameter RW_EN  = 0          // 1: the reader window at 0x2000_0000 (else unmapped)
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
    input  [(NDAT>0?NDAT:1)*32-1:0] ev_dat,
    output reg                  io_err,
    // the reader window (RW_EN=1): rw_stb is held until rw_ack
    output                      rw_stb,
    output                      rw_we,
    output            [13:2]    rw_addr,
    output            [31:0]    rw_wdata,
    input                       rw_ack,
    input             [31:0]    rw_rdata,
    // the VM window, the same protocol
    output                      vw_stb,
    input                       vw_ack,
    input             [31:0]    vw_rdata,
    // the HLI window (nav_pci), likewise
    output                      hw_stb,
    input                       hw_ack,
    input             [31:0]    hw_rdata,
    // the overlay window: ov_we for one cycle, address rw_addr[9:2], data rw_wdata
    output                      ov_we
);
    reg [31:0] cycles = 0;
    always @(posedge clk) cycles <= cycles + 32'd1;

    reg  [NEV-1:0] ev = 0;
    wire           a_in   = io_addr[31:8] == 24'h300000 && io_addr[7:2] < NIN;
    wire           a_out  = io_addr[31:8] == 24'h300001 && io_addr[7:2] < NOUT;
    wire           a_cyc  = io_addr == 32'h3000_0204;
    wire           a_ev   = io_addr == 32'h3000_0300;
    wire           a_err  = io_addr == 32'h3000_0304;
    wire           a_pul  = io_addr == 32'h3000_0308;
    wire           a_cst  = io_addr == 32'h3000_0310;
    wire           a_cs   = io_addr == 32'h3000_0314;
    wire           a_eo   = io_addr == 32'h3000_030C;
    wire           a_es   = io_addr[31:6] == 26'hC0_000E && io_addr[5:2] < NEVS;   // 0x380
    wire           a_ed   = io_addr[31:6] == 26'hC0_000F && io_addr[5:2] < NDAT;   // 0x3C0
    // The reader window: a word write or any read in 0x2000_0000..0x2000_3FFF; the VM's
    // is the next 16 KiB and the HLI's the one after.
    wire           a_win  = (RW_EN != 0) && io_addr[31:16] == 16'h2000 && io_addr[15:14] != 2'd3
                            && (~io_we | io_sel == 4'hF);
    wire           a_rw   = a_win && io_addr[15:14] == 2'd0;
    wire           a_vw   = a_win && io_addr[15:14] == 2'd1;
    wire           a_hw   = a_win && io_addr[15:14] == 2'd2;
    wire           a_ov   = (RW_EN != 0) && io_addr[31:10] == 22'h080030 && io_we && io_sel == 4'hF;
    wire           a_ok   = a_in & ~io_we | a_out & io_we | (a_cyc | a_err | a_cst) & ~io_we
                          | a_ev | a_pul & io_we | a_cs
                          | a_eo | (a_es | a_ed) & ~io_we | a_win | a_ov;
    wire           acc    = io_stb & ~io_ack;
    assign rw_stb   = acc & a_rw;
    assign vw_stb   = acc & a_vw;
    assign hw_stb   = acc & a_hw;
    wire           w_ack  = a_hw ? hw_ack : a_vw ? vw_ack : rw_ack;
    assign ov_we    = acc & a_ov;
    assign rw_we    = io_we;
    assign rw_addr  = io_addr[13:2];
    assign rw_wdata = io_wdata;
    wire [NEV-1:0] clr    = (acc & io_we & a_ev) ? io_wdata[NEV-1:0] : {NEV{1'b0}};

    wire [NEV-1:0] ev_take = ev_pulse & (~ev | clr);
    wire [NEV-1:0] eoclr  = (acc & io_we & a_eo) ? io_wdata[NEV-1:0] : {NEV{1'b0}};
    reg  [NEV-1:0] ev_ovr = 0;
    localparam NS = NEVS > 0 ? NEVS : 1, ND = NDAT > 0 ? NDAT : 1;
    reg  [31:0]    ev_stamp [0:NS-1];
    reg  [ND*32-1:0] ev_dat_r = 0;
    integer e;
    initial for (e = 0; e < NS; e = e + 1) ev_stamp[e] = 0;
    always @(posedge clk) begin
        for (e = 0; e < NEVS; e = e + 1)
            if (ev_take[e]) ev_stamp[e] <= cycles;
        if (NDAT > 0 && ev_take[0]) ev_dat_r <= ev_dat;
    end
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
            ev_ovr   <= {NEV{1'b0}};
            io_err   <= 1'b0;
            pulse_out <= {NPULSE{1'b0}};
            cap_val  <= {NCAP{1'b0}};
            cap_stamp <= 32'd0;
            cap_pend <= 1'b0;
            cap_ovr  <= 1'b0;
        end else begin
            ev     <= (ev & ~clr) | ev_pulse;
            ev_ovr <= (ev_ovr & ~eoclr) | (ev_pulse & ev & ~clr);
            io_ack <= acc & (~a_win | w_ack);        // a window waits for its owner
            pulse_out <= (acc & io_we & a_pul) ? io_wdata[NPULSE-1:0] : {NPULSE{1'b0}};
            if (cap_take) begin
                cap_val <= cap_in; cap_stamp <= cycles; cap_pend <= 1'b1;
            end else if (cap_clr) cap_pend <= 1'b0;
            if (cap_diff & cap_pend & ~cap_clr) cap_ovr <= 1'b1;
            else if (cap_oclr) cap_ovr <= 1'b0;
            if (acc & a_win) begin
                if (w_ack) io_rdata <= a_hw ? hw_rdata : a_vw ? vw_rdata : rw_rdata;
            end else if (acc) begin
                io_rdata <= 32'd0;
                if (!a_ok) io_err <= 1'b1;
                if (io_we) begin
                    if (a_out)
                        for (b = 0; b < 4; b = b + 1)
                            if (io_sel[b]) out_flat[io_addr[7:2]*32 + b*8 +: 8] <= io_wdata[b*8 +: 8];
                end else begin
                    if (a_in)   io_rdata <= in_flat[io_addr[7:2]*32 +: 32];
                    if (a_cyc)  io_rdata <= cycles;
                    if (a_ev)   io_rdata <= {{(32-NEV){1'b0}}, ev};
                    if (a_err)  io_rdata <= {31'd0, io_err};
                    if (a_cst)  io_rdata <= cap_stamp;
                    if (a_cs)   io_rdata <= {cap_pend, cap_ovr, {(30-NCAP){1'b0}}, cap_val};
                    if (a_eo)   io_rdata <= {{(32-NEV){1'b0}}, ev_ovr};
                    if (a_es)   io_rdata <= ev_stamp[io_addr[5:2]];
                    if (a_ed)   io_rdata <= ev_dat_r[io_addr[5:2]*32 +: 32];
                end
            end
        end
    end
endmodule
