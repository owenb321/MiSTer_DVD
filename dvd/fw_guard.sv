// fw_guard.sv -- the player CPU's watchdog (docs/firmware_model.md 4r).
//
// One CPU runs the menus, the seeks and the status line, so a CPU that stops takes all of
// them with it while the decoder plays on. The main loop writes OUT_SEC0 once a pass
// (~100 us); `kick` is that write. After LIMIT ticks without one, this module resets the core
// exactly as the OSD's Reset does (core_rst joins user_rst_q), waits until the CPU has kicked
// for SETTLE ticks, and mounts the image again (`remount` joins start_streaming), so the disc starts
// over by itself.
//
//   * Not only hangs: an exception, a stack overflow and a lost return end in a loop that
//     never kicks (dvd/fw/start.S), so they come here too.
//   * It must not loop. HEALTHY ticks of kicking forget the past. A second bite before that
//     resets without mounting again (the disc itself may be what stops it), and after the
//     third the guard gives up: a core that blinks for ever helps nobody.
//   * An audio CD or a VCD whose track table came from the Main (`no_remount`) is not mounted
//     again: the Main sends the table once, at its own mount, and the disc is wrong without it.
//   * Never silent: `bitten` stays set until the next configuration, through every reset
//     (telemetry word 14 [15]).
//
// Nothing here takes the core's reset, which this module drives. Power-up values only, on
// internal registers: Quartus 17 ignores one on an ANSI output (tools/check_port_init.py).
`default_nettype none

module fw_guard #(
    parameter integer LIMIT   = 50,       // ticks without a kick (0.5 s)
    parameter integer HEALTHY = 3000,     // ticks of kicking that clear the count (30 s)
    parameter integer SETTLE  = 20        // ticks of running before the image is mounted again
) (
    input  wire clk,
    input  wire tick,                     // 10 ms, one cycle
    input  wire hold,                     // the CPU is held in reset (the image is not copied yet)
    input  wire rst,                      // the core's reset as the CPU sees it, synchronous
    input  wire kick,                     // one main-loop pass
    input  wire mounted,                  // start_streaming (the Main's, or ours)
    input  wire ejected,
    input  wire no_remount,               // a level, sampled at the bite
    output wire core_rst,                 // to user_rst_q: held RSTLEN cycles
    output wire remount,                  // one cycle
    output wire bitten
);
    localparam integer RSTLEN = 255;
    reg [11:0] still  = 12'd0;            // ticks since the last kick
    reg [11:0] well   = 12'd0;            // ticks since the last bite
    reg  [1:0] bites  = 2'd0;
    reg  [7:0] rc     = 8'd0;
    reg        media  = 1'b0;             // an image is mounted
    reg        again  = 1'b0;             // mount it at the next kick
    reg        go     = 1'b0;
    reg        seen   = 1'b0;

    wire running = ~hold & ~rst & (rc == 8'd0);
    wire bite    = running && tick && !kick && still == LIMIT - 1 && bites != 2'd3;

    always @(posedge clk) begin
        go <= 1'b0;
        if (rc != 8'd0) rc <= rc - 8'd1;

        if (!running || kick)                      still <= 12'd0;
        else if (tick && still != 12'hFFF)         still <= still + 12'd1;

        if (bite)                                  well <= 12'd0;
        else if (tick && running && well != HEALTHY) well <= well + 12'd1;

        if (ejected)      media <= 1'b0;
        else if (mounted) media <= 1'b1;

        if (bite) begin
            rc    <= RSTLEN;
            seen  <= 1'b1;
            bites <= bites + 2'd1;
            again <= media && !no_remount && bites == 2'd0;
        end else begin
            if (well == HEALTHY && still == 12'd0) bites <= 2'd0;
            if (running && kick && again && well >= SETTLE) begin again <= 1'b0; go <= 1'b1; end
            if (mounted || ejected) again <= 1'b0;   // the Main got there first
        end
    end

    assign core_rst = rc != 8'd0;
    assign remount  = go;
    assign bitten   = seen;
endmodule

`default_nettype wire
