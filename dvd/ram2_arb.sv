// ram2_arb.sv -- two masters on the ram2 DDR3 port (docs/firmware_model.md 4c).
//
// ram2 carried one master, the DTS codebook store (dvd/dts/dts_cb_mem.sv: the boot copy,
// then single-beat row reads). The player CPU's code path (dvd/fw_xmem.sv: its own boot
// copy, then 4-beat line refills) is the second. hw_budget_and_lessons.md: share ram2,
// never ascal's vbuf, and give a new master an arbiter rather than a mux.
//
// Rules:
//  * One command channel. The granted master's command goes out; the other sees busy.
//  * A command presented and not yet accepted (busy high) keeps the grant: the command on
//    the port never changes while the slave is stalling it.
//  * Round robin at each free choice: when both want the port, the one not served last
//    goes. So a master waits for at most one command of the other's (reads are bursts of
//    at most 4 beats; writes are single beats, rule below).
//  * Read responses are routed by an in-order owner FIFO, not by the grant: each accepted
//    read pushes {owner, beats}; each readdatavalid goes to the head's owner and counts
//    its beats down. Avalon returns reads in order on one port, so this is exact.
//  * Writes are single-beat (both masters write that way). A write burst would need the
//    grant pinned for its data beats, which this arbiter does not do; the bench checks
//    neither master ever asks for one.
//
// Bench: bench/dvd/run_ram2_arb.sh (random masters against a stalling, delaying slave).
`default_nettype none

module ram2_arb #(
    parameter integer OWN_DEPTH = 4       // accepted reads in flight (each master has <= 1)
) (
    input  wire        clk,
    input  wire        rst_n,

    // master A: the DTS codebook store
    input  wire [28:0] a_addr,
    input  wire  [7:0] a_burstcnt,
    input  wire        a_read,
    input  wire        a_write,
    input  wire [63:0] a_wdata,
    input  wire  [7:0] a_be,
    output wire        a_busy,
    output wire [63:0] a_rdata,
    output wire        a_rvalid,

    // master B: the player CPU's code path
    input  wire [28:0] b_addr,
    input  wire  [7:0] b_burstcnt,
    input  wire        b_read,
    input  wire        b_write,
    input  wire [63:0] b_wdata,
    input  wire  [7:0] b_be,
    output wire        b_busy,
    output wire [63:0] b_rdata,
    output wire        b_rvalid,

    // the port
    output wire [28:0] ddr_addr,
    output wire  [7:0] ddr_burstcnt,
    output wire        ddr_read,
    output wire        ddr_write,
    output wire [63:0] ddr_wdata,
    output wire  [7:0] ddr_be,
    input  wire        ddr_busy,
    input  wire [63:0] ddr_rdata,
    input  wire        ddr_rvalid,

    output reg         own_ovr            // sticky: a read accepted with the FIFO full
);
    wire a_req = a_read | a_write;
    wire b_req = b_read | b_write;

    reg  held = 1'b0;                     // a command is out and was stalled last cycle
    reg  held_g = 1'b0;                          // ...and whose it is (1 = B)
    reg  last;                            // who was served last (1 = B)
    wire g = held ? held_g : (b_req & (~a_req | ~last));   // 1 = B has the port

    assign ddr_addr     = g ? b_addr     : a_addr;
    assign ddr_burstcnt = g ? b_burstcnt : a_burstcnt;
    assign ddr_read     = g ? b_read     : a_read;
    assign ddr_write    = g ? b_write    : a_write;
    assign ddr_wdata    = g ? b_wdata    : a_wdata;
    assign ddr_be       = g ? b_be       : a_be;
    assign a_busy = g  | ddr_busy;
    assign b_busy = ~g | ddr_busy;

    wire cmd = ddr_read | ddr_write;
    wire acc = cmd & ~ddr_busy;

    // ---- the owner FIFO ----
    localparam integer OW = $clog2(OWN_DEPTH);
    reg [8:0]  own [0:OWN_DEPTH-1];       // {owner, beats}
    reg [OW:0] wp = 0, rp = 0;
    reg [7:0]  left = 8'd0;                      // beats left of the head's read
    wire       empty = wp == rp;
    wire       full  = (wp[OW] != rp[OW]) && (wp[OW-1:0] == rp[OW-1:0]);
    wire       head_b = own[rp[OW-1:0]][8];
    wire [7:0] head_n = own[rp[OW-1:0]][7:0];
    wire [7:0] cur_n  = left != 0 ? left : head_n;
    assign a_rvalid = ddr_rvalid & ~empty & ~head_b;
    assign b_rvalid = ddr_rvalid & ~empty &  head_b;
    assign a_rdata  = ddr_rdata;
    assign b_rdata  = ddr_rdata;

    // ⚠ The grant hold and the owner FIFO have NO reset term, only power-up values: the
    // core's reset (reset_n: user reset, HPS reset) does not reach f2sdram, so a command
    // stalled under busy and the reads already accepted are still in the slave across it.
    // Resetting the FIFO would hand those responses to nobody, or to the next read of the
    // other master (the bench's mode-2 reset found exactly that). A master that resets keeps
    // its own command up until accepted (fw_xmem) or drops a late response (dts_cb_mem's
    // rd_pend), as it did on the direct wire.
    always @(posedge clk) begin
        held   <= cmd & ddr_busy;
        held_g <= g;
        if (acc && ddr_read && !full) begin own[wp[OW-1:0]] <= {g, ddr_burstcnt}; wp <= wp + 1'b1; end
        if (ddr_rvalid && !empty) begin
            if (cur_n == 8'd1) begin rp <= rp + 1'b1; left <= 8'd0; end
            else left <= cur_n - 8'd1;
        end
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            last <= 1'b0; own_ovr <= 1'b0;
        end else begin
            if (acc) last <= g;
            if (acc && ddr_read && full) own_ovr <= 1'b1;
        end
    end
endmodule

`default_nettype wire
