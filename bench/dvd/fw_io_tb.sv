// fw_io_tb.sv -- dvd/fw_io.sv's register map, driven directly on its io_* bus.
// Arms: [in] IN reads, [out] OUT writes/byte selects/reset, [time] CYCLES advances
// (TIME_US, retired, is an unmapped IO_ERR: [err]), [ev] event latch + W1C (incl. a pulse in the clearing cycle), [pulse] PULSE
// is exactly one cycle wide, [cap] edge capture (true stamp, pending holds, overrun,
// a change in the clearing cycle keeps its true stamp), [err] an unmapped access or an
// OUT read acks, reads 0 and sets IO_ERR, [stamp] a taken event's stamp and ev_dat hold
// until its bit is cleared (a pulse meanwhile sets EV_OVR, W1C), and a pulse in the
// clearing cycle is taken with its true stamp and data. $fatal on any failure.
`timescale 1ns/1ps
module fw_io_tb;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;
    reg  [31:0] addr = 0, wdata = 0;  reg [3:0] sel = 4'hf;  reg we = 0, stb = 0;
    wire ack;  wire [31:0] rdata;
    reg  [4*32-1:0] in_flat = 0;  wire [4*32-1:0] out_flat;
    reg  [7:0] ev_pulse = 0;  wire io_err;
    wire [1:0] pulse_out;  reg [1:0] cap_in = 0;  reg [63:0] ev_dat = 0;
    fw_io #(.NIN(4), .NOUT(4), .NEV(8), .NPULSE(2), .NCAP(2), .NEVS(2), .NDAT(2)) dut (.clk(clk), .rst(rst), .ev_dat(ev_dat),
        .io_addr(addr), .io_wdata(wdata), .io_sel(sel), .io_we(we), .io_stb(stb), .io_ack(ack),
        .io_rdata(rdata), .in_flat(in_flat), .out_flat(out_flat), .ev_pulse(ev_pulse),
        .pulse_out(pulse_out), .cap_in(cap_in), .io_err(io_err));
    integer pw0 = 0, pw1 = 0;
    always @(posedge clk) begin if (pulse_out[0]) pw0 = pw0 + 1; if (pulse_out[1]) pw1 = pw1 + 1; end

    reg [31:0] r;
    task automatic bus(input [31:0] a, input w, input [31:0] d, input [3:0] s);
        begin
            @(negedge clk); addr = a; we = w; wdata = d; sel = s; stb = 1;
            @(posedge clk); while (!ack) @(posedge clk);
            r = rdata; @(negedge clk); stb = 0; we = 0;
        end
    endtask
    task automatic chk(input [31:0] got, input [31:0] want, input [8*24-1:0] what);
        if (got !== want) $fatal(1, "fw_io_tb: %0s: got %08x want %08x", what, got, want);
    endtask

    reg [31:0] t0, c0, ce;
    initial begin
        repeat (3) @(posedge clk); rst = 0;
        // [in]
        in_flat = {32'hdddd0003, 32'hcccc0002, 32'hbbbb0001, 32'haaaa0000};
        bus(32'h3000_0000, 0, 0, 4'hf); chk(r, 32'haaaa0000, "in0");
        bus(32'h3000_000c, 0, 0, 4'hf); chk(r, 32'hdddd0003, "in3");
        $display("[in] PASS");
        // [out]
        chk(out_flat, 0, "out reset");
        bus(32'h3000_0104, 1, 32'h11223344, 4'hf); chk(out_flat[63:32], 32'h11223344, "out1");
        bus(32'h3000_0104, 1, 32'hffffffff, 4'b0100); chk(out_flat[63:32], 32'h11ff3344, "out1 sel");
        chk(out_flat[31:0], 0, "out0 untouched");
        $display("[out] PASS");
        // [time]
        bus(32'h3000_0204, 0, 0, 4'hf); c0 = r;
        repeat (270) @(posedge clk);
        bus(32'h3000_0204, 0, 0, 4'hf); if (r - c0 < 270) $fatal(1, "fw_io_tb: CYCLES moved %0d", r - c0);
        $display("[time] PASS");
        // [ev]
        @(negedge clk); ev_pulse = 8'h05; @(negedge clk); ev_pulse = 0;
        bus(32'h3000_0300, 0, 0, 4'hf); chk(r, 32'h05, "ev latched");
        bus(32'h3000_0300, 1, 32'h01, 4'hf);
        bus(32'h3000_0300, 0, 0, 4'hf); chk(r, 32'h04, "ev W1C");
        // a pulse on bit 0 in the very cycle the clear of bit 0 is accepted must survive
        @(negedge clk); addr = 32'h3000_0300; we = 1; wdata = 32'h01; stb = 1;
        ev_pulse = 8'h01;                     // same cycle as the accepted write
        @(posedge clk); @(negedge clk); ev_pulse = 0; stb = 0; we = 0;
        @(posedge clk);
        bus(32'h3000_0300, 0, 0, 4'hf); chk(r & 32'h1, 32'h1, "ev pulse during clear");
        $display("[ev] PASS");
        // [pulse]
        bus(32'h3000_0308, 1, 32'h2, 4'hf); repeat (3) @(posedge clk);
        chk(pw0, 0, "pulse0 width"); chk(pw1, 1, "pulse1 width");
        bus(32'h3000_0308, 1, 32'h3, 4'hf); repeat (3) @(posedge clk);
        chk(pw0, 1, "pulse0 width 2"); chk(pw1, 2, "pulse1 width 2");
        $display("[pulse] PASS");
        // [cap]: an edge, its stamp = CYCLES in the cycle cap_in changed
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 0, "cap idle");
        @(negedge clk); cap_in = 2'b01; ce = dut.cycles;
        repeat (5) @(posedge clk);
        bus(32'h3000_0310, 0, 0, 4'hf); chk(r, ce, "cap stamp");
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 32'h8000_0001, "cap pending, val");
        // a second change while pending: held off, overrun set
        @(negedge clk); cap_in = 2'b10; repeat (3) @(posedge clk);
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 32'hc000_0001, "cap overrun, first value kept");
        bus(32'h3000_0310, 0, 0, 4'hf); chk(r, ce, "cap stamp kept");
        bus(32'h3000_0314, 1, 32'hc000_0000, 4'hf);  // clear both: the late edge is taken now
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 32'h8000_0002, "late edge captured after clear");
        // a change in the very cycle the clear is accepted keeps its true stamp
        @(negedge clk); addr = 32'h3000_0314; we = 1; wdata = 32'h8000_0000; stb = 1;
        cap_in = 2'b00; ce = dut.cycles;
        @(posedge clk); @(negedge clk); stb = 0; we = 0;
        repeat (2) @(posedge clk);
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 32'h8000_0000, "edge in the clear cycle: pending, val 0");
        bus(32'h3000_0310, 0, 0, 4'hf); chk(r, ce, "edge in the clear cycle: true stamp");
        bus(32'h3000_0314, 1, 32'h8000_0000, 4'hf);
        bus(32'h3000_0314, 0, 0, 4'hf); chk(r, 0, "cap idle again");
        chk({31'd0, io_err}, 0, "cap: no io_err");
        $display("[cap] PASS");
        // [stamp]: event 0 (stamp + data) and event 1 (stamp only)
        bus(32'h3000_0300, 1, 32'hff, 4'hf);
        @(negedge clk); ev_pulse = 8'h01; ev_dat = 64'h0000_0001_dead_beef; ce = dut.cycles;
        @(negedge clk); ev_pulse = 0; ev_dat = 64'h5555_5555_5555_5555;
        repeat (3) @(posedge clk);
        @(negedge clk); ev_pulse = 8'h02; c0 = dut.cycles; @(negedge clk); ev_pulse = 0;
        bus(32'h3000_0380, 0, 0, 4'hf); chk(r, ce, "stamp ev0");
        bus(32'h3000_0384, 0, 0, 4'hf); chk(r, c0, "stamp ev1");
        bus(32'h3000_03C0, 0, 0, 4'hf); chk(r, 32'hdead_beef, "dat0");
        bus(32'h3000_03C4, 0, 0, 4'hf); chk(r, 32'h0000_0001, "dat1");
        bus(32'h3000_030C, 0, 0, 4'hf); chk(r, 0, "no overrun yet");
        // a second event 0 while its bit is set: stamp and data held, overrun set
        @(negedge clk); ev_pulse = 8'h01; ev_dat = 64'h2; @(negedge clk); ev_pulse = 0;
        bus(32'h3000_0380, 0, 0, 4'hf); chk(r, ce, "stamp ev0 held");
        bus(32'h3000_03C0, 0, 0, 4'hf); chk(r, 32'hdead_beef, "dat0 held");
        bus(32'h3000_030C, 0, 0, 4'hf); chk(r, 32'h1, "overrun ev0");
        bus(32'h3000_030C, 1, 32'h1, 4'hf);
        bus(32'h3000_030C, 0, 0, 4'hf); chk(r, 0, "overrun W1C");
        // event 0 in the very cycle its clear is accepted: taken, true stamp and data
        @(negedge clk); addr = 32'h3000_0300; we = 1; wdata = 32'h01; stb = 1;
        ev_pulse = 8'h01; ev_dat = 64'h7; ce = dut.cycles;
        @(posedge clk); @(negedge clk); ev_pulse = 0; ev_dat = 0; stb = 0; we = 0;
        @(posedge clk);
        bus(32'h3000_0300, 0, 0, 4'hf); chk(r & 32'h1, 32'h1, "ev0 taken in the clear cycle");
        bus(32'h3000_0380, 0, 0, 4'hf); chk(r, ce, "ev0 clear-cycle stamp");
        bus(32'h3000_03C0, 0, 0, 4'hf); chk(r, 32'h7, "ev0 clear-cycle data");
        bus(32'h3000_030C, 0, 0, 4'hf); chk(r, 0, "clear-cycle pulse is no overrun");
        chk({31'd0, io_err}, 0, "stamp: no io_err");
        bus(32'h3000_0388, 0, 0, 4'hf); chk({31'd0, io_err}, 1, "stamp past NEVS is an IO_ERR");
        rst = 1; @(posedge clk); @(negedge clk); rst = 0;
        bus(32'h3000_03C8, 0, 0, 4'hf); chk({31'd0, io_err}, 1, "dat past NDAT is an IO_ERR");
        rst = 1; @(posedge clk); @(negedge clk); rst = 0;
        $display("[stamp] PASS");
        // [err]
        chk({31'd0, io_err}, 0, "err reset");
        bus(32'h3000_0800, 0, 0, 4'hf); chk(r, 0, "unmapped reads 0");
        chk({31'd0, io_err}, 1, "err set");
        bus(32'h3000_0110, 1, 32'h1, 4'hf);   // OUT[4] with NOUT=4: unmapped too
        chk(out_flat, {32'h0, 32'h0, 32'h11ff3344, 32'h0}, "out past NOUT ignored");
        bus(32'h3000_0304, 0, 0, 4'hf); chk(r, 1, "IO_ERR register");
        rst = 1; @(posedge clk); @(negedge clk); rst = 0;
        chk({31'd0, io_err}, 0, "err cleared by reset");
        bus(32'h3000_0200, 0, 0, 4'hf); chk(r, 0, "retired TIME_US reads 0");
        chk({31'd0, io_err}, 1, "retired TIME_US is an IO_ERR");
        rst = 1; @(posedge clk); @(negedge clk); rst = 0;
        bus(32'h3000_0104, 0, 0, 4'hf); chk(r, 0, "OUT read returns 0");
        chk({31'd0, io_err}, 1, "OUT read is an IO_ERR");
        rst = 1; @(posedge clk); @(negedge clk); rst = 0;
        bus(32'h3000_0308, 0, 0, 4'hf); chk({31'd0, io_err}, 1, "PULSE read is an IO_ERR");
        $display("[err] PASS");
        $display("fw_io_tb: PASS");
        $finish;
    end
    initial begin #2_000_000; $fatal(1, "fw_io_tb: timeout"); end
endmodule
