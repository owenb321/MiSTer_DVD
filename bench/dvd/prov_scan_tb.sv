`timescale 1ns/1ps
/*
 * prov_scan_tb.sv -- the provisional clock anchor after a flush must be the PTS
 * of the first picture the vld ACCEPTS (the first I), never an earlier one.
 * docs/dvd_vr.md "A/V after a seek"; dvd/prov_scan.sv has the measurement.
 *
 * The stream is built here byte by byte: picture start codes (00 00 01 00 with
 * picture_coding_type in the 6th byte), a sequence header before the I, slice
 * filler between pictures, and a PES MARK at chosen bytes. A mark is paired with
 * its PTS LAG cycles after its byte passes (mpeg2video's ptsq/mrkq pairing: the
 * PTS crosses clock domains on its own path), and while it waits the model
 * drives mrk_pending / mrk_head_pos exactly as mpeg2video wires them.
 *
 * Arms (each a separate run; the runner sets +ARM and +LAG):
 *   1  per-picture PTS, mid-GOP landing: B B P | SEQ I B B P  -> the I's PTS
 *   2  DVD VOBU start: SEQ I B B P, one mark                  -> the I's PTS
 *   3  arm 1 with every mark paired long after its byte       -> the I's PTS
 *   4  the I has NO mark, lag on: an earlier picture's late stamp
 *      must not be taken; the next stamp past the I is        -> route 2
 *   5  no I within RA_CAP pictures                            -> route 2, a stamp
 *      past the give-up
 *   6  gap_bypass: high from the flush until the anchor, low after
 *   7  two landings: a flush mid-stream restarts the rule
 * Every arm also checks: exactly ONE prov pulse per landing, and its value.
 */
module prov_scan_tb;
  reg clk = 0; always #5 clk = ~clk;
  reg rst_n = 0;

  integer ARM = 1, LAG = 3;

  reg  [7:0]  data = 0;
  reg         valid = 0;
  reg  [28:0] pos = 0;
  reg         stamp_valid = 0;
  reg  [32:0] stamp_pts = 0;
  reg  [28:0] stamp_pos = 0;
  wire        prov_valid, gap_bypass;
  wire [32:0] prov_pts;
  wire [1:0]  route;

  // ---- mark pairing model -------------------------------------------------
  localparam integer MQ = 64;
  reg  [28:0] mq_pos [0:MQ-1];
  reg  [32:0] mq_pts [0:MQ-1];
  integer     mq_due [0:MQ-1];
  integer     mq_wr = 0, mq_rd = 0, cyc = 0;
  wire        mrk_pending  = (mq_rd != mq_wr);
  wire [28:0] mrk_head_pos = mq_pos[mq_rd % MQ];

  always @(posedge clk) begin
    cyc <= cyc + 1;
    stamp_valid <= 1'b0;
    if (mrk_pending && (cyc >= mq_due[mq_rd % MQ])) begin
      stamp_valid <= 1'b1;
      stamp_pts   <= mq_pts[mq_rd % MQ];
      stamp_pos   <= mq_pos[mq_rd % MQ];
      mq_rd       <= mq_rd + 1;
    end
  end

  prov_scan #(.PW(29)) dut (
    .clk(clk), .rst_n(rst_n),
    .data(data), .valid(valid), .pos(pos),
    .stamp_valid(stamp_valid), .stamp_pts(stamp_pts), .stamp_pos(stamp_pos),
    .mrk_pending(mrk_pending), .mrk_head_pos(mrk_head_pos),
    .prov_valid(prov_valid), .prov_pts(prov_pts),
    .gap_bypass(gap_bypass), .dbg_route(route)
  );

  // ---- observation ---------------------------------------------------------
  integer    n_prov = 0;
  reg [32:0] got = 0;
  reg [1:0]  got_route = 0;
  integer    errors = 0;
  integer    bypass_low_early = 0;
  always @(posedge clk) if (rst_n && prov_valid) begin
    n_prov    <= n_prov + 1;
    got       <= prov_pts;
    got_route <= route;     // registered beside prov_valid: read it next cycle
  end
  // gap_bypass must stay high until the anchor is decided
  always @(posedge clk) if (rst_n && (n_prov == 0) && !prov_valid && !gap_bypass)
    bypass_low_early <= bypass_low_early + 1;

  // ---- stream builders -----------------------------------------------------
  integer nb = 0;                       // position of the next byte put
  task automatic put(input [7:0] b);
    begin
      @(posedge clk);
      data <= b; valid <= 1'b1; pos <= nb[28:0]; nb = nb + 1;
      @(posedge clk);
      valid <= 1'b0;
    end
  endtask
  // the mark rides with the NEXT byte put (the PES payload's first byte)
  task automatic mark(input [32:0] pts);
    begin
      mq_pos[mq_wr % MQ] = nb[28:0];
      mq_pts[mq_wr % MQ] = pts;
      mq_due[mq_wr % MQ] = cyc + 2 + LAG;
      mq_wr = mq_wr + 1;
    end
  endtask
  task automatic filler(input integer n);
    integer k;
    begin
      for (k = 0; k < n; k = k + 1) put(8'h5A);
    end
  endtask
  task automatic seq_hdr;
    begin
      put(8'h00); put(8'h00); put(8'h01); put(8'hB3);
      put(8'h2D); put(8'h01); put(8'hE0); put(8'h24);
      filler(8);
    end
  endtask
  // picture start code; type: 1 I, 2 P, 3 B
  task automatic pic(input [2:0] t);
    begin
      put(8'h00); put(8'h00); put(8'h01); put(8'h00);
      put(8'h01);                       // temporal_reference[9:2]
      put({2'b00, t, 3'b000});          // TR[1:0], picture_coding_type, vbv
      filler(40);                       // "slices"
    end
  endtask
  task automatic tpic(input [32:0] pts, input [2:0] t);
    begin mark(pts); pic(t); end
  endtask

  task automatic flush;
    begin
      @(posedge clk); rst_n <= 1'b0; repeat (4) @(posedge clk);
      nb = 0; mq_rd = mq_wr;          // the pairing queues reset with the VBUF
      rst_n <= 1'b1;
      @(posedge clk);
    end
  endtask

  task automatic expect_prov(input [32:0] want, input [1:0] want_route, input integer n);
    begin
      repeat (LAG + 20) @(posedge clk);
      if (n_prov !== n) begin
        $display("FAIL arm %0d: %0d prov pulse(s), want %0d", ARM, n_prov, n); errors = errors + 1;
      end else if (got !== want) begin
        $display("FAIL arm %0d: prov_pts %0d, want %0d", ARM, got, want); errors = errors + 1;
      end else if (got_route !== want_route) begin
        $display("FAIL arm %0d: route %0d, want %0d", ARM, got_route, want_route); errors = errors + 1;
      end else
        $display("  arm %0d: prov %0d (route %0d) ok", ARM, got, got_route);
    end
  endtask

  integer k;
  initial begin
    if (!$value$plusargs("ARM=%d", ARM)) ARM = 1;
    if (!$value$plusargs("LAG=%d", LAG)) LAG = 3;
    flush;
    case (ARM)
      1, 3: begin                                   // mid-GOP landing, a PTS per picture
        tpic(33'd1000, 3'd3); tpic(33'd1033, 3'd3); tpic(33'd1200, 3'd2);
        mark(33'd1300); seq_hdr; pic(3'd1);         // the I: its PES starts on the sequence header
        tpic(33'd1233, 3'd3); tpic(33'd1266, 3'd3); tpic(33'd1400, 3'd2);
        expect_prov(33'd1300, 2'd1, 1);
      end
      2: begin                                      // a DVD VOBU: one mark, on the I
        mark(33'd5000); seq_hdr; pic(3'd1);
        pic(3'd3); pic(3'd3); pic(3'd2); pic(3'd3); pic(3'd3); pic(3'd2);
        expect_prov(33'd5000, 2'd1, 1);
      end
      4: begin                                      // the I has no mark of its own
        tpic(33'd1000, 3'd3); tpic(33'd1200, 3'd2);
        seq_hdr; pic(3'd1);
        tpic(33'd1233, 3'd3); tpic(33'd1400, 3'd2);
        expect_prov(33'd1233, 2'd2, 1);             // late, never 1200
      end
      5: begin                                      // no I at all: the vld's give-up
        for (k = 0; k < 60; k = k + 1) tpic(33'd2000 + 33'd33 * k, 3'd2);
        // RA_CAP=48: the 49th non-I header (index 48) enters the fallback and the
        // next stamp to be PAIRED after that is the one taken
        expect_prov(33'd2000 + 33'd33 * 49, 2'd2, 1);
      end
      6: begin                                      // the bypass window
        tpic(33'd1000, 3'd3); tpic(33'd1200, 3'd2);
        if (!gap_bypass) begin $display("FAIL arm 6: gap_bypass low before the I"); errors = errors + 1; end
        mark(33'd1300); seq_hdr; pic(3'd1);
        tpic(33'd1233, 3'd3);
        expect_prov(33'd1300, 2'd1, 1);
        if (gap_bypass) begin $display("FAIL arm 6: gap_bypass still high after the anchor"); errors = errors + 1; end
        if (bypass_low_early != 0) begin $display("FAIL arm 6: gap_bypass dropped %0d cycle(s) before the anchor", bypass_low_early); errors = errors + 1; end
        flush;
        if (!gap_bypass) begin $display("FAIL arm 6: a flush did not re-arm gap_bypass"); errors = errors + 1; end
      end
      7: begin                                      // two landings
        tpic(33'd1000, 3'd3); mark(33'd1300); seq_hdr; pic(3'd1); tpic(33'd1233, 3'd3);
        expect_prov(33'd1300, 2'd1, 1);
        flush; n_prov = 0;
        tpic(33'd9000, 3'd2); tpic(33'd9033, 3'd3); mark(33'd9100); seq_hdr; pic(3'd1);
        tpic(33'd9066, 3'd3);
        expect_prov(33'd9100, 2'd1, 1);
      end
      default: begin $display("FAIL: unknown ARM %0d", ARM); errors = errors + 1; end
    endcase
    if (errors != 0) $fatal(1, "prov_scan_tb arm %0d: %0d error(s)", ARM, errors);
    $display("PASS prov_scan_tb arm %0d (lag %0d)", ARM, LAG);
    $finish;
  end
  initial begin #20000000; $fatal(1, "prov_scan_tb: timeout"); end
endmodule
