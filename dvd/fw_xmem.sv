// fw_xmem.sv -- the player CPU's code in DDR3 (docs/firmware_model.md 4c).
//
// The firmware's cold code (and any read-only data placed with it) is linked at the XMEM
// window (CPU byte 0x4000_0000) and shipped as the power-up contents of a RAM that is
// otherwise written before it is read: spu_decode's spubuf (dts_decoder.md D4, applied
// to code). At configuration this module
//   pass 1  reads the host byte by byte through the host's own read port, writes the
//           image to DDR3 over ram2 (64-bit single beats at DDR_BASE) and sums it as
//           little-endian 32-bit words. Non-destructive, so a reset during it restarts it.
//           At its end `copied` is set and `xok` says whether the sum was SUM_MAGIC;
//   pass 2  writes 0 to every host byte, so spubuf ends exactly as it powered up before
//           this feature (all zeros): spu_decode bounds its reads by SPU_CAP, not by a
//           unit's own size, so a malformed unit can read bytes it never wrote, and must
//           never find firmware bytes there.
// The image has two hosts: its first HBYTES in spubuf (a byte per address), the rest in the
// first entries of spu_decode's 2-bit bitmap (four per byte, low bits first), which adds the
// room without a block RAM. They share h_raddr / h_waddr, each with its own data and enable.
// Both flags have NO reset term (D4 rule 1): only a configuration clears them. A second
// copy would copy the zeros of pass 2. ⚠ Confirm their power-up value in the netlist.
// The CPU is held in reset until `copied`, the SPU decoder until `scrubbed`.
//
// Then it serves the CPU's reads in the window (instruction refills and data reads) from a
// one-line buffer (32 bytes = 8 words = one 4-beat DDR burst), acking each word as soon as
// its beat has arrived, so an I-cache refill streams.
//
// The window is 1 MiB. Its first 64 KiB hold the image and are read-only (fw_cpu_sys drops
// a store there); the rest is the CPU's data memory in DDR3 (XDATA, docs/firmware_model.md
// 4q), right after the image's region. A store is one 64-bit beat with byte enables, acked
// when the command register takes it: one master and one port, so a later read of the same
// word sees it. It drops the buffered line if it falls in it. XDATA is never initialised.
//
// Never silent: `xok` low (the sum missed, e.g. the host's init file was dropped and it
// read all zeros, which a plain sum of 0 would pass: hence the non-zero magic) is in
// telemetry, and the firmware reads it before it calls anything in the window.
//
// Bench: bench/dvd/run_fw_xmem.sh.
`default_nettype none

module fw_xmem #(
    parameter [28:0] DDR_BASE  = 29'h0610_2000,   // ram2 word (64-bit) address: byte 0x3081_0000
    parameter integer XBYTES   = 65536,           // the image: the window's read-only 64 KiB
    parameter integer HBYTES   = 53248,           // of it in the first host (spubuf, SPU_CAP)
    parameter [31:0] SUM_MAGIC = 32'hF1A5_C0DE
) (
    input  wire        clk,
    input  wire        rst_n,

    // the host RAM (byte wide, registered read: data the cycle after the address)
    output wire        h_own,             // the copier owns the host (spu_decode held)
    output reg  [15:0] h_raddr,
    input  wire  [7:0] h_q,
    input  wire  [1:0] h_q2,              // the second host's entry at h_raddr
    output reg         h_we,
    output reg         h_we2,
    output reg  [15:0] h_waddr,

    output wire        cpu_hold,          // hold the CPU in reset
    output reg         xok,               // sticky: the image's sum was SUM_MAGIC
    output reg  [31:0] sum,               // what pass 1 summed (telemetry)

    // the CPU's accesses in the window (one at a time; c_stb held until c_ack)
    input  wire        c_stb,
    input  wire        c_we,              // XDATA only (c_addr >= 64 KiB)
    input  wire [19:2] c_addr,            // byte offset in the window, word aligned
    input  wire [31:0] c_wdata,
    input  wire  [3:0] c_sel,
    output reg         c_ack,
    output reg  [31:0] c_data,

    // ram2, through ram2_arb (master B)
    output reg  [28:0] ddr_addr,
    output reg   [7:0] ddr_burstcnt,
    output reg         ddr_read,
    output reg         ddr_write,
    output reg  [63:0] ddr_wdata,
    output reg   [7:0] ddr_be,
    input  wire        ddr_busy,
    input  wire [63:0] ddr_rdata,
    input  wire        ddr_rvalid
);
    // ---- configuration-only flags (no reset term) ----
    reg copied   = 1'b0;
    reg scrubbed = 1'b0;
    assign cpu_hold = ~copied;
    assign h_own    = ~scrubbed;

    // ---- reset ----
    // The core's reset (reset_n) does not reach f2sdram, so what is already out on ram2 must
    // outlive it: a command waiting under ddr_busy stays up until accepted, and a line fill
    // in flight completes into the line (ram2_arb keeps its owner FIFO for the same reason).
    // So only the passes' progress and the CPU handshake take the reset, synchronised here;
    // the DDR3 command and the line buffer have power-up values only.
    reg  [1:0] rs = 2'b00;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) rs <= 2'b00; else rs <= {rs[0], 1'b1};
    wire srst = ~rs[1];

    // ---- pass 1 and pass 2 ----
    reg  [16:0] i = 0;                    // the byte being addressed
    reg   [1:0] ph = 0;                   // pass 1's phase within a byte
    reg  [15:0] e2 = 0;                   // the second host's entry (its low 2 bits: within the byte)
    reg   [5:0] p2 = 0;                   // the byte being gathered from it
    reg  [63:0] acc = 0;                  // the beat being assembled
    reg   [2:0] nb = 0;                   // bytes in acc
    reg         wpend = 0;                // a full beat waiting for the port
    reg  [31:0] s = 0;                    // running sum
    reg  [31:0] w32 = 0;                  // the word being assembled for the sum
    reg  [13:0] beat = 0;                 // beats written
    localparam integer NBEAT = XBYTES / 8;
    localparam integer H2ENT = (XBYTES - HBYTES) * 4;            // the second host's entries
    localparam integer NSCR  = HBYTES > H2ENT ? HBYTES : H2ENT;  // pass 2 clears both at once
    wire        two = i >= HBYTES;
    wire  [7:0] hb  = two ? {h_q2, p2} : h_q;

    // ---- the line buffer (no reset) ----
    reg  [14:0] tag = 0;                  // c_addr[19:5]
    reg         tvalid = 0;
    reg  [31:0] line [0:7];
    reg   [7:0] have = 0;                 // words arrived
    reg         fill = 0;                 // a burst is requested or in flight
    reg   [1:0] fbeat = 0;                // its next beat
    wire [14:0] c_tag = c_addr[19:5];
    wire  [2:0] c_w   = c_addr[4:2];
    wire        hit   = tvalid && tag == c_tag && have[c_w];
    wire        cmd_free = !(ddr_write || ddr_read) || !ddr_busy;   // no command left waiting

    initial begin
        h_raddr = 0; h_we = 0; h_we2 = 0; h_waddr = 0; c_ack = 0; c_data = 0;
        ddr_addr = 0; ddr_burstcnt = 8'd1; ddr_read = 0; ddr_write = 0; ddr_wdata = 0; ddr_be = 8'hFF;
    end

    always @(posedge clk) begin
        c_ack <= 1'b0;
        h_we  <= 1'b0; h_we2 <= 1'b0;
        // a command retires when accepted, reset or not
        if (ddr_write && !ddr_busy) ddr_write <= 1'b0;
        if (ddr_read  && !ddr_busy) ddr_read  <= 1'b0;
        if (fill && ddr_rvalid) begin
            line[{fbeat, 1'b0}] <= ddr_rdata[31:0];
            line[{fbeat, 1'b1}] <= ddr_rdata[63:32];
            have[{fbeat, 1'b0}] <= 1'b1; have[{fbeat, 1'b1}] <= 1'b1;
            fbeat <= fbeat + 2'd1;
            if (fbeat == 2'd3) fill <= 1'b0;
        end

        if (srst) begin
            i <= 17'd0; ph <= 2'd0; nb <= 3'd0; wpend <= 1'b0; s <= 32'd0; beat <= 14'd0; e2 <= 16'd0;
        end else if (!copied) begin
            // pass 1, one byte per three cycles, twelve in the second host
            // (boot only: ~11 ms for 64 KB): ph 0 sets
            // h_raddr, ph 1 lets the host's registered read take it, ph 2 captures h_q.
            // Two edges of latency, the host's own read path; nothing is in flight while
            // a full beat waits for the port.
            if (wpend) begin
                if (cmd_free) begin
                    ddr_write <= 1'b1; ddr_burstcnt <= 8'd1;
                    ddr_addr  <= DDR_BASE + {15'd0, beat};
                    ddr_wdata <= acc; ddr_be <= 8'hFF; wpend <= 1'b0; beat <= beat + 14'd1;
                end
            end else if (i < XBYTES) begin
                case (ph)
                    2'd0: begin h_raddr <= two ? e2 : i[15:0]; ph <= 2'd1; end
                    2'd1: ph <= 2'd2;
                    default: if (two && e2[1:0] != 2'd3) begin
                        p2 <= {h_q2, p2[5:2]}; e2 <= e2 + 16'd1; ph <= 2'd0;
                    end else begin
                        if (two) e2 <= e2 + 16'd1;
                        acc <= {hb, acc[63:8]};
                        w32 <= {hb, w32[31:8]};
                        if (nb[1:0] == 2'd3) s <= s + {hb, w32[31:8]};
                        nb  <= nb + 3'd1;
                        if (nb == 3'd7) wpend <= 1'b1;
                        i <= i + 17'd1; ph <= 2'd0;
                    end
                endcase
            end else if (cmd_free && beat == NBEAT[13:0]) begin
                copied <= 1'b1; sum <= s; xok <= (s == SUM_MAGIC);
                i <= 17'd0;
            end
        end else begin
            if (!scrubbed) begin
                // pass 2: zero the hosts
                if (i < NSCR) begin
                    h_we <= i < HBYTES; h_we2 <= i < H2ENT; h_waddr <= i[15:0]; i <= i + 17'd1;
                end else scrubbed <= 1'b1;
            end
            // ---- CPU accesses (only once the image is in DDR3) ----
            if (c_stb && !c_ack && c_we) begin
                if (cmd_free) begin
                    ddr_write <= 1'b1; ddr_burstcnt <= 8'd1;
                    ddr_addr  <= DDR_BASE + {12'd0, c_addr[19:3]};
                    ddr_wdata <= {c_wdata, c_wdata};
                    ddr_be    <= c_addr[2] ? {c_sel, 4'd0} : {4'd0, c_sel};
                    c_ack     <= 1'b1;
                    if (tag == c_tag) tvalid <= 1'b0;
                end
            end else if (c_stb && !c_ack && hit) begin
                c_ack <= 1'b1; c_data <= line[c_w];
            end else if (c_stb && !c_ack && !fill && !(tvalid && tag == c_tag) && cmd_free) begin
                // a miss: fetch the whole line (in order, so the refill streams)
                tag <= c_tag; tvalid <= 1'b1; have <= 8'd0; fill <= 1'b1; fbeat <= 2'd0;
                ddr_read <= 1'b1; ddr_burstcnt <= 8'd4; ddr_be <= 8'hFF;
                ddr_addr <= DDR_BASE + {12'd0, c_tag, 2'd0};
            end
        end
    end

    // xok/sum: written once at the copy's end; reset clears nothing (they describe the copy)
    initial begin xok = 1'b0; sum = 32'd0; end
endmodule

`default_nettype wire
