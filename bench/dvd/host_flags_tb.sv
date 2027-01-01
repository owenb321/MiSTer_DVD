// host_flags_tb.sv -- dvd/host_flags.sv, the Main -> core flag word (EXT_BUS 0x7E).
//
//   [H1] 0x7E + a data word with bit 0 set raises drive_busy
//   [H2] refreshed inside HOLD, it stays up
//   [H3] not refreshed, it DECAYS to 0 after HOLD (a Main that stops sending can
//        never leave it stuck -- stock Main never sends it at all)
//   [H4] a data word with bit 0 clear lowers it at once
//   [H5] another command's data word (0x7A, the telemetry) is not ours
//   [H6] one data word per transaction: a second word is ignored
//   [H7] reset clears it
//   [H8] the SHIPPED hold outlasts the Main's longest measured poll-loop stall
//        (7 s on the rig): at 3 s the popup blinked out during udev's storm
//
// Run by bench/dvd/run_drive_busy.sh.
`timescale 1ns/1ps
module host_flags_tb;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    reg io_enable = 0, io_strobe = 0;
    reg [15:0] io_din = 0;
    wire busy;
    integer errors = 0;

    localparam HOLD = 200;
    localparam TD = 4;
    reg tick = 0; integer td = 0;           // one tick in TD clocks: HOLD is in ticks
    always @(posedge clk) begin td <= (td == TD - 1) ? 0 : td + 1; tick <= (td == 0); end
    host_flags #(.HOLD(11'd200)) dut (
        .clk(clk), .tick(tick), .rst_n(rst_n), .io_enable(io_enable), .io_strobe(io_strobe),
        .io_din(io_din), .drive_busy(busy));
    // the default parameters, as emu.sv instantiates it
    wire busy_dflt;
    host_flags dflt (.clk(clk), .tick(1'b0), .rst_n(rst_n), .io_enable(1'b0), .io_strobe(1'b0),
        .io_din(16'd0), .drive_busy(busy_dflt));

    task strobe(input [15:0] w);
        begin
            io_din = w; io_strobe = 1; @(posedge clk); #1;
            io_strobe = 0; repeat (3) @(posedge clk); #1;
        end
    endtask
    task xact(input [15:0] cmd, input [15:0] d0, input integer nwords, input [15:0] d1);
        begin
            io_enable = 1; @(posedge clk); #1;
            strobe(cmd);
            if (nwords >= 1) strobe(d0);
            if (nwords >= 2) strobe(d1);
            io_enable = 0; repeat (2) @(posedge clk); #1;
        end
    endtask
    task check(input [8*48-1:0] what, input got, input want);
        begin
            if (got !== want) begin errors = errors + 1; $display("  FAIL %0s: got %b, want %b", what, got, want); end
            else $display("  ok   %0s", what);
        end
    endtask

    initial begin
        repeat (3) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk); #1;
        check("[H0] idle after reset: not busy", busy, 1'b0);

        xact(16'h007E, 16'h0001, 1, 0);
        check("[H1] 0x7E + bit 0: busy", busy, 1'b1);

        repeat ((HOLD - 60)*TD) @(posedge clk); #1;
        xact(16'h007E, 16'h0001, 1, 0);
        repeat ((HOLD - 60)*TD) @(posedge clk); #1;
        check("[H2] refreshed inside HOLD: still busy", busy, 1'b1);

        repeat ((HOLD + 10)*TD) @(posedge clk); #1;
        check("[H3] no refresh for HOLD: decayed", busy, 1'b0);

        xact(16'h007E, 16'h0001, 1, 0);
        xact(16'h007E, 16'h0000, 1, 0);
        check("[H4] bit 0 clear: lowered at once", busy, 1'b0);

        xact(16'h007A, 16'h0001, 1, 0);
        check("[H5] 0x7A's word is not ours", busy, 1'b0);

        xact(16'h007E, 16'h0000, 2, 16'h0001);
        check("[H6] a second data word is ignored", busy, 1'b0);

        xact(16'h007E, 16'h0001, 1, 0);
        rst_n = 0; @(posedge clk); #1; rst_n = 1; @(posedge clk); #1;
        check("[H7] reset clears it", busy, 1'b0);

        check("[H8] default HOLD >= 8 s of 10 ms ticks", dflt.HOLD >= 11'd800, 1'b1);

        if (errors) $fatal(1, "HOST_FLAGS_TB: %0d FAILED", errors);
        $display("HOST_FLAGS_TB: ALL TESTS PASSED");
        $finish;
    end
endmodule
