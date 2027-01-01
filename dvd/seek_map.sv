// ============================================================================
// dvd/seek_map.sv -- the chapter-preview tables, for the player firmware
// ============================================================================
// What is left in logic of dvd/seek_time.sv (retired; it stays as the bench
// oracle, bench/dvd/fw_dpad_tb.sv). Its answers moved to dvd/fw/seek.h. The
// firmware cannot take the reader's map streams itself: they arrive at parse
// speed during a PGC load, far faster than a main-loop pass. So they land here,
// and the firmware reads them through a window (raddr from an OUT word, rdata
// to an IN slot a cycle later), as it reads nav_dsi's table.
//
// Only the chapter arm needs a table since issue #127 tied seek_time's bar arm
// off (its first/last-sector shadows were dead but still synthesised: 4 M10K).
// One word per index: [23:16] the program map (program -> entry cell,
// 1-based), [15:0] the cell's start time in seconds. The two fields are written
// by different streams at different indexes, so the RAM has byte lanes.
//
// Both streams come from dvd_iso_reader: the program map in its PGC header walk
// (P_PMAP), the cell starts in the later cell walk, and cellf_we is a one-cycle
// pulse per cell, never on two cycles running. A program-map write that ever
// meets a cell write waits one cycle in `pm_h`; one that would have to wait
// behind a held one sets the sticky `ovr` (the spec-maximum rule: never drop a
// write silently). The bench asserts it never sets.
//
// 256 entries index the cell number in full: a PGC holds up to 255 cells, and
// seek_time's 128-entry tables once aliased (docs/dvd_nav.md 2g).
// ============================================================================
`default_nettype none

module seek_map (
    input  wire        clk,
    input  wire        rst_n,        // reset_n: the maps survive the seeks they describe
    input  wire        pm_we,
    input  wire [7:0]  pm_waddr,
    input  wire [7:0]  pm_wdata,
    input  wire        cellf_we,
    input  wire [7:0]  cellf_idx,
    input  wire [15:0] cellf_secs,
    input  wire [7:0]  raddr,
    output reg  [23:0] rdata,        // one cycle after raddr
    output reg  [7:0]  pm_n,         // entries written: the last index + 1, as seek_time
    output reg  [7:0]  cell_n,
    output reg         ovr
);
    reg [2:0][7:0] mem [0:255];

    reg        pm_h;
    reg [7:0]  pm_ha, pm_hd;

    // the one write port: a cell write first, then a held program-map write, then a new one
    wire       w_pm  = !cellf_we && (pm_h || pm_we);
    wire [7:0] w_a   = cellf_we ? cellf_idx : pm_h ? pm_ha : pm_waddr;
    wire [7:0] w_pmd = pm_h ? pm_hd : pm_wdata;

    // Intel's simple-dual-port byte-enable template: one address, one word, byte enables
    // (grep DVD.map.rpt for its "Inferred altsyncram" line after any edit here)
    wire [2:0]  w_be = cellf_we ? 3'b011 : w_pm ? 3'b100 : 3'b000;
    wire [23:0] w_d  = {w_pmd, cellf_secs};
    always @(posedge clk) begin
        if (w_be[0]) mem[w_a][0] <= w_d[7:0];
        if (w_be[1]) mem[w_a][1] <= w_d[15:8];
        if (w_be[2]) mem[w_a][2] <= w_d[23:16];
        rdata <= mem[raddr];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pm_h <= 1'b0; pm_ha <= 8'd0; pm_hd <= 8'd0;
            pm_n <= 8'd0; cell_n <= 8'd0; ovr <= 1'b0;
        end else begin
            // seek_time's counts: the LAST index written + 1
            if (cellf_we) cell_n <= cellf_idx + 8'd1;
            if (pm_we)    pm_n   <= pm_waddr + 8'd1;
            if (cellf_we) begin
                if (pm_we) begin
                    if (pm_h) ovr <= 1'b1;               // a second write to hold: lost
                    pm_h <= 1'b1; pm_ha <= pm_waddr; pm_hd <= pm_wdata;
                end
            end else if (pm_h) begin
                // the held write goes now; a new one this cycle takes its place
                pm_h <= pm_we;
                if (pm_we) begin pm_ha <= pm_waddr; pm_hd <= pm_wdata; end
            end
        end
    end
endmodule
`default_nettype wire
