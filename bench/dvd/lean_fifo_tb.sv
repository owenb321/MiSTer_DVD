// lean_fifo_tb.sv -- the lean xfifo_sc / fwft readers against a queue model and against
// upstream's (bench/dvd/ref/*_ref.v). Gate: bench/dvd/run_lean_fifo.sh. One arm per run (+arm=).
`timescale 1ns/1ps

// one FIFO on its own, checked against a queue on every clock
module fifo_chk #(parameter AW=4, DW=12, TH=3) (input clk, input [1:0] mode, input rst, input run,
                                                output int errs, output int words, output int collisions, output int fulls);
  reg  [DW-1:0] din = 0; reg wr = 0, rd = 0;
  wire [DW-1:0] dout; wire full, wr_ack, ovf, pf, empty, valid, unf, pe;
  xfifo_sc #(.dta_width(DW), .addr_width(AW), .prog_thresh(TH)) dut (.clk(clk), .rst(rst), .din(din), .wr_en(wr),
    .full(full), .wr_ack(wr_ack), .overflow(ovf), .prog_full(pf), .dout(dout), .rd_en(rd), .empty(empty),
    .valid(valid), .underflow(unf), .prog_empty(pe));
  reg [DW-1:0] q[$];
  reg e_valid = 0, e_ack = 0, e_ovf = 0, e_unf = 0, seen = 0, up = 0, r, w; reg [DW-1:0] e_dout;
  task chk(input ok, input [8*60-1:0] what);
    if (ok !== 1'b1) begin errs = errs + 1; if (errs < 4) $display("  %m: %0s at %0t", what, $time); end
  endtask
  initial begin errs = 0; words = 0; collisions = 0; fulls = 0; end
  always @(negedge clk) if (run) begin
    if (up) begin
      chk(valid === e_valid, "valid");
      chk(wr_ack === e_ack, "wr_ack");
      chk(ovf === e_ovf, "overflow");
      chk(unf === e_unf, "underflow");
      if (seen) chk(dout === e_dout, "dout (order, or not held between reads)");
      chk(full === (q.size() == (1 << AW)), "full");
      chk(pf === (q.size() > (1 << AW) - TH - 1), "prog_full");
      chk(pe === (q.size() < TH + 1), "prog_empty");
      chk(empty === (q.size() == 0), "empty");
      if (full) fulls = fulls + 1;
    end
    din <= $urandom;
    wr  <= mode == 0 ? $urandom : mode == 1 ? ($urandom % 4 != 0) : ($urandom % 4 == 0);
    rd  <= mode == 0 ? $urandom : mode == 1 ? ($urandom % 4 == 0) : ($urandom % 4 != 0);
  end
  always @(posedge clk) if (run) begin
    if (rst === 1'b0) begin
      q.delete(); e_valid = 0; e_ack = 0; e_ovf = 0; e_unf = 0; up = 1;
      if (rd && empty === 1'b0) seen = 0;          // dout has no reset: an accepted read may still load it
    end else if (up) begin
      r = rd && (empty === 1'b0); w = wr && (full === 1'b0);
      if (r && w && dut.rd_addr[AW-1:0] === dut.wr_addr[AW-1:0]) collisions = collisions + 1;
      e_valid = r; e_ack = w; e_ovf = wr && full; e_unf = rd && empty;
      if (r && q.size() != 0) begin e_dout = q.pop_front(); seen = 1; words = words + 1; end
      if (w) q.push_back(din);
    end
  end
endmodule

// FIFO + reader, ours and upstream's on the same writes and the same consumer
module rdr_chk #(parameter AW=4, DW=12, DBL=0) (input clk, input [1:0] mode, input rst, input run, input cen_rand, input rate,
                                                output int errs, output int words, output int max_lag, output int n_new, output int n_ref);
  localparam OW = DBL ? 2*DW : DW;
  reg [DW-1:0] din = 0; reg wr = 0, want = 0, cen = 1;
  wire [DW-1:0] fd[2]; wire fr[2], fv[2], fu[2], ov[2]; wire [OW-1:0] od[2];
  wire wen0 = wr & ~fu[0], wen1 = wr & ~fu[1];
  xfifo_sc     #(.dta_width(DW), .addr_width(AW)) f0 (.clk(clk), .rst(rst), .din(din), .wr_en(wen0), .full(fu[0]), .wr_ack(), .overflow(), .prog_full(), .dout(fd[0]), .rd_en(fr[0]), .empty(), .valid(fv[0]), .underflow(), .prog_empty());
  xfifo_sc_ref #(.dta_width(DW), .addr_width(AW)) f1 (.clk(clk), .rst(rst), .din(din), .wr_en(wen1), .full(fu[1]), .wr_ack(), .overflow(), .prog_full(), .dout(fd[1]), .rd_en(fr[1]), .empty(), .valid(fv[1]), .underflow(), .prog_empty());
  generate if (DBL) begin
    fwft2_reader     #(.dta_width(DW)) r0 (.rst(rst), .clk(clk), .clk_en(cen),  .fifo_rd_en(fr[0]), .fifo_valid(fv[0]), .fifo_dout(fd[0]), .valid(ov[0]), .dout(od[0]), .rd_en(want));
    fwft2_reader_ref #(.dta_width(DW)) r1 (.rst(rst), .clk(clk), .clk_en(1'b1), .fifo_rd_en(fr[1]), .fifo_valid(fv[1]), .fifo_dout(fd[1]), .valid(ov[1]), .dout(od[1]), .rd_en(want));
  end else begin
    fwft_reader      #(.dta_width(DW)) r0 (.rst(rst), .clk(clk), .clk_en(cen),  .fifo_rd_en(fr[0]), .fifo_valid(fv[0]), .fifo_dout(fd[0]), .valid(ov[0]), .dout(od[0]), .rd_en(want));
    fwft_reader_ref  #(.dta_width(DW)) r1 (.rst(rst), .clk(clk), .clk_en(1'b1), .fifo_rd_en(fr[1]), .fifo_valid(fv[1]), .fifo_dout(fd[1]), .valid(ov[1]), .dout(od[1]), .rd_en(want));
  end endgenerate
  reg [DW-1:0] q0[$], q1[$]; reg was = 0; reg [OW-1:0] was_d; int lag = 0;
  task chk(input ok, input [8*60-1:0] what);
    if (ok !== 1'b1) begin errs = errs + 1; if (errs < 4) $display("  %m: %0s at %0t", what, $time); end
  endtask
  initial begin errs = 0; words = 0; max_lag = 0; n_new = 0; n_ref = 0; end
  always @(negedge clk) if (run) begin
    if (was) chk(ov[0] === 1'b1 && od[0] === was_d, "an untaken word changed or vanished");
    din  <= $urandom;
    wr   <= rate ? 1'b1 : mode == 1 ? ($urandom % 4 != 0) : mode == 2 ? ($urandom % 4 == 0) : $urandom;
    want <= rate ? 1'b1 : mode == 1 ? ($urandom % 4 == 0) : mode == 2 ? ($urandom % 4 != 0) : $urandom;
    cen  <= cen_rand ? $urandom : 1'b1;
  end
  reg [OW-1:0] e;
  always @(posedge clk) if (run) begin
    if (rst === 1'b0) begin q0.delete(); q1.delete(); was = 0; lag = 0; end
    else begin
      was = (ov[0] === 1'b1) && !(want && cen); was_d = od[0];
      if (ov[0] === 1'b1 && want && cen) begin
        if (q0.size() < (DBL ? 2 : 1)) begin chk(0, "a word from nowhere"); end
        else begin e = q0.pop_front(); if (DBL) e = {e[DW-1:0], q0.pop_front()}; chk(od[0] === e, "order"); end
        words = words + 1; n_new = n_new + 1;
      end
      if (ov[1] === 1'b1 && want) begin
        if (q1.size() >= (DBL ? 2 : 1)) begin e = q1.pop_front(); if (DBL) e = {e[DW-1:0], q1.pop_front()}; chk(od[1] === e, "order (reference)"); end
        n_ref = n_ref + 1;
      end
      if (wen0) q0.push_back(din);
      if (wen1) q1.push_back(din);
      // nothing may be left behind: a waiting consumer gets a word within a few enabled clocks
      if (cen) lag = (q0.size() >= (DBL ? 2 : 1) && ov[0] !== 1'b1) ? lag + 1 : 0;
      if (lag > max_lag) max_lag = lag;
      chk(lag < 8, "a word is stuck");
    end
  end
endmodule

module lean_fifo_tb;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 0; reg [1:0] mode = 0; reg run_f = 0, run_r = 0, cen_rand = 0, rate = 0;
  int fe[4], fw[4], fc[4], ff[4], re[6], rw[6], rl[6], nn[6], nr[6];
  fifo_chk #(3, 20, 2) a0 (clk, mode, rst, run_f, fe[0], fw[0], fc[0], ff[0]);   // MLAB arm (mvec fifo depth)
  fifo_chk #(4, 12, 4) a1 (clk, mode, rst, run_f, fe[1], fw[1], fc[1], ff[1]);   // MLAB arm, its last depth
  fifo_chk #(5, 64, 8) a2 (clk, mode, rst, run_f, fe[2], fw[2], fc[2], ff[2]);   // M10K arm
  fifo_chk #(7, 37, 64) a3 (clk, mode, rst, run_f, fe[3], fw[3], fc[3], ff[3]);  // the display stages'
  rdr_chk #(3, 20, 0) b0 (clk, mode, rst, run_r, cen_rand, rate, re[0], rw[0], rl[0], nn[0], nr[0]);
  rdr_chk #(5, 24, 0) b1 (clk, mode, rst, run_r, cen_rand, rate, re[1], rw[1], rl[1], nn[1], nr[1]);
  rdr_chk #(7, 37, 0) b2 (clk, mode, rst, run_r, cen_rand, rate, re[2], rw[2], rl[2], nn[2], nr[2]);
  rdr_chk #(3, 20, 1) b3 (clk, mode, rst, run_r, cen_rand, rate, re[3], rw[3], rl[3], nn[3], nr[3]);
  rdr_chk #(5, 64, 1) b4 (clk, mode, rst, run_r, cen_rand, rate, re[4], rw[4], rl[4], nn[4], nr[4]);
  rdr_chk #(7, 16, 1) b5 (clk, mode, rst, run_r, cen_rand, rate, re[5], rw[5], rl[5], nn[5], nr[5]);
  string arm; int e = 0;
  task traffic(input int n, input bit resets);
    for (int i = 0; i < n; i++) begin
      @(negedge clk); if (i % 400 == 0) mode = (i / 400) % 3;
      if (resets) rst = rst ? ($urandom % 60 != 0) : ($urandom % 3 == 0);   // 1..several cycles
    end
  endtask
  initial begin
    if (!$value$plusargs("arm=%s", arm)) $fatal(1, "no +arm");
    run_f = (arm == "fifo" || arm == "fiforst");
    run_r = ~run_f; cen_rand = (arm == "clken"); rate = (arm == "rate");
    repeat (5) @(negedge clk); rst = 1;
    traffic(arm == "rate" ? 4000 : 20000, arm == "fiforst" || arm == "rdrst");
    rst = 1;
    if (run_f) for (int i = 0; i < 4; i++) begin
      e += fe[i];
      if (fc[i] !== 0) begin e++; $display("  fifo %0d: %0d reads of a slot being written", i, fc[i]); end
      if (fw[i] < 2000) begin e++; $display("  fifo %0d: only %0d words, vacuous", i, fw[i]); end
      if (arm == "fifo" && ff[i] < 100) begin e++; $display("  fifo %0d: full only %0d clocks, vacuous", i, ff[i]); end
    end else for (int i = 0; i < 6; i++) begin
      // rate: a writer and a consumer that never pause. Ours sustains one word per clock (a pair per
      // two clocks from the double reader); upstream's registered read request manages about 3 in 5.
      if (arm == "rate") begin
        if (nn[i] < (i < 3 ? 3980 : 1980) || nn[i] < nr[i]) begin e++; $display("  reader %0d: %0d words, upstream %0d", i, nn[i], nr[i]); end
      end else e += re[i];
      if (rw[i] < (arm == "rate" ? 500 : 1000)) begin e++; $display("  reader %0d: only %0d words, vacuous", i, rw[i]); end
    end
    if (run_r && e == 0) $display("arm %s: max wait %0d/%0d/%0d/%0d/%0d/%0d clocks, words ours/upstream %0d/%0d .. %0d/%0d", arm,
       rl[0], rl[1], rl[2], rl[3], rl[4], rl[5], nn[1], nr[1], nn[4], nr[4]);
    if (e != 0) $fatal(1, "LEAN_FIFO FAIL %s: %0d", arm, e);
    $display("LEAN_FIFO PASS %s", arm); $finish;
  end
endmodule
