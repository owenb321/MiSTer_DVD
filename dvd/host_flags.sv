// host_flags.sv -- state the custom Main (MiSTer_DVDcss) pushes INTO the core.
//
// EXT_BUS command 0x7E (the hps_io extension the telemetry bridge, dvd_telem.sv,
// already shares; Main uses 0x00-0x44, 0x61-63, 0xF0-F9, this tree 0x7A-0x7D).
// One transaction = the command strobe, then ONE data word:
//
//   bit 0  drive_busy  the optical drive holds a disc but is too busy to answer:
//                      udev's blkid failing reads on a CD-i disc put in while the
//                      core runs, ~60-90 s on the rig (docs/vcd_svcd.md §3b).
//                      emu.sv shows "DRIVE BUSY" and pauses the UNSUPPORTED IMAGE
//                      watchdog, which would otherwise expire on the trickle of
//                      data the drive still delivers.
//
// The Main re-sends the word about once a second while a flag holds. Each flag
// DECAYS to 0 after HOLD ticks (10 ms) without a refresh, so a Main that stops
// sending (crashed, replaced by stock Main, the core reloaded under a different
// one) can never leave a flag stuck on. Stock Main never sends 0x7E: every flag
// stays 0, and the core behaves exactly as before.
//
// Nothing is answered: the core does not take the reply bus (EXT_BUS[32]).
module host_flags #(
    parameter [15:0] CMD  = 16'h007E,
    // 12 s, in ticks. Longer than any probe that blocks the Main's poll
    // loop during udev's storm (2-7 s measured): at 3 s the popup blinked out and
    // the watchdog hold dropped between refreshes (rig, 2026-12-12). The Main
    // CLEARS the flag explicitly when the drive recovers, so this only bounds how
    // long a dead Main can leave it up.
    parameter [10:0] HOLD = 11'd1200
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        tick,                 // emu's 10 ms tick, one cycle
    input  wire        io_enable,            // EXT_BUS[34]
    input  wire        io_strobe,            // EXT_BUS[33]
    input  wire [15:0] io_din,               // EXT_BUS[31:16]
    output reg         drive_busy
);
    reg        first;                        // the next strobe is the command word
    reg        active;                       // this transaction is ours
    reg [10:0] tmr;                          // decay: ticks left of the last refresh

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            first      <= 1'b1;
            active     <= 1'b0;
            tmr        <= 11'd0;
            drive_busy <= 1'b0;
        end else begin
            // decay first: a data word on this same cycle overrides it below
            if (tmr == 11'd0) drive_busy <= 1'b0;
            else if (tick)    tmr <= tmr - 11'd1;

            if (!io_enable) begin
                first  <= 1'b1;
                active <= 1'b0;
            end else if (io_strobe) begin
                first <= 1'b0;
                if (first) begin
                    active <= (io_din == CMD);
                end else if (active) begin
                    active     <= 1'b0;          // one data word per transaction
                    drive_busy <= io_din[0];
                    tmr        <= io_din[0] ? HOLD : 11'd0;
                end
            end
        end
    end
endmodule
