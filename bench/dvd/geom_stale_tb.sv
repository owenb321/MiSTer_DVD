`timescale 1ns/1ps
// geom_stale_tb.sv -- a held picture must not be shown at another picture's line stride.
//
// A VCD/SVCD film and its menu differ in coded width (480 and 704). The new sequence header sets
// mb_width, the stride of every memory address, while the OLD picture is still on screen: the rig showed
// it sheared, green from 480/704 of the height down, for up to a second (2026-12-29).
//
// The real motcomp_picbuf and the real resample_addrgen, driven as the vld drives them. The oracle never
// looks at the width tags: it notes which memory SLOT each picture was decoded into and at what width,
// and asks of the slot being displayed whether it can be read at the present mb_width.
//   [A] a change of width: stale whenever the slot on screen has another width, and only then
//   [B] it really happened (the window is not empty) and it ended (the new picture is on screen)
//   [C] 20 pictures with one width, a header before each: never stale (a DVD must not notice)
//   [D] a flush between the two streams changes nothing in [A]
//   [E] end of stream: the last picture emitted by last_frame keeps its width
// Run: bench/dvd/run_geom_stale.sh [--red]
module geom_stale_tb;
`include "vld_codes.v"
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 0, flush = 0, upd = 0, last = 0;
  reg [2:0] ptype = I_TYPE;
  reg [7:0] mb_width = 8'd4;
  wire [2:0] fwd, bwd, cur, of; wire ofv, ofr, busy; wire [7:0] ombw; wire stale;
  motcomp_picbuf pb (.vbuf_flush(flush), .clk(clk), .clk_en(1'b1), .rst(rst), .source_select(3'd0),
    .progressive_sequence(1'b1), .progressive_frame(1'b1), .top_field_first(1'b1), .repeat_first_field(1'b0),
    .last_frame(last), .picture_coding_type(ptype), .forward_reference_frame(fwd), .backward_reference_frame(bwd),
    .current_frame(cur), .output_frame(of), .output_frame_valid(ofv), .output_frame_rd(ofr),
    .output_progressive_sequence(), .output_progressive_frame(), .output_top_field_first(), .output_repeat_first_field(),
    .update_picture_buffers(upd), .picbuf_busy(busy), .flags_commit(1'b0), .pic_informative(1'b1), .informative_commit(1'b0),
    .output_informative(), .vld_pic_pts(33'd0), .vld_pic_pts_valid(1'b1), .vld_pic_pts_2nd(1'b0), .pts_commit(1'b0),
    .output_pts(), .output_pts_valid(), .output_pts_2nd(), .mb_width(mb_width), .output_mbw(ombw));
  wire [2:0] rd; wire we, awe; wire [21:0] a; wire rbusy;
  resample_addrgen ra (.clk(clk), .clk_en(1'b1), .rst(rst), .output_frame(of), .output_frame_valid(ofv), .output_frame_rd(ofr),
    .progressive_sequence(1'b1), .progressive_frame(1'b1), .informative(1'b1), .top_field_first(1'b1), .repeat_first_field(1'b0),
    .mb_width(mb_width), .mb_height(8'd4), .horizontal_size({2'b0, mb_width, 4'b0}), .vertical_size(14'd64),
    .output_pts(33'd0), .output_pts_valid(1'b1), .output_pts_2nd(1'b0), .output_mbw(ombw), .geom_stale(stale),
    .interlaced(1'b0), .deinterlace(1'b1), .persistence(1'b1), .repeat_frame(5'd0),
    .disp_wr_addr_full(1'b0), .disp_wr_addr_en(awe), .disp_wr_addr_ack(1'b1), .disp_wr_addr(a),
    .resample_wr_dta(rd), .resample_wr_en(we), .disp_wr_addr_almost_full(1'b0), .resample_wr_almost_full(1'b0),
    .busy(rbusy), .video_live(), .pickup_hold(1'b0), .pause(1'b0), .step_req(1'b0), .raster_par_err(1'b0), .vscale_mode(2'd0),
    .hcrop_en(1'b0), .still_en(1'b0), .blend_en(1'b0), .bob_en(1'b0), .std_cad(1'b0), .trick_cad(1'b0), .sched_due(1'b1), .sched_next_due(1'b1));

  // the oracle: the width each slot was last decoded at, and the slot the walker is reading
  reg [7:0] slot_w [0:7]; reg shown = 0; integer i;
  always @(posedge clk) if (!rst) shown <= 0; else if (ofr) shown <= 1;
  wire want = shown && slot_w[ra.output_frame_sav] !== mb_width;
  integer off = 0, bad = 0, n_stale = 0, errs = 0; reg on = 0;
  always @(posedge clk) if (on) begin
    if (stale === 1'b1) n_stale = n_stale + 1;
    off = (stale === want) ? 0 : off + 1;
    if (off > 3) begin bad = bad + 1; off = 0; end
  end
  task push(input [2:0] t, input [7:0] w); begin
    wait (!busy); @(posedge clk) mb_width <= w;                 // the sequence header
    repeat (6) @(posedge clk); ptype <= t; upd <= 1; @(posedge clk) upd <= 0;
    wait (busy); wait (!busy); repeat (2) @(posedge clk); slot_w[cur] = w;   // decoding into slot `cur` from here
    repeat (1500) @(posedge clk); end endtask
  task eos; begin wait (!busy); @(posedge clk) begin last <= 1; upd <= 1; end @(posedge clk) begin upd <= 0; end
    wait (busy); wait (!busy); last <= 0; repeat (9000) @(posedge clk); end endtask
  task start; begin on = 0; rst = 0; for (i = 0; i < 8; i = i + 1) slot_w[i] = 8'd4; mb_width = 8'd4; repeat (6) @(posedge clk);
    rst = 1; repeat (6) @(posedge clk); bad = 0; off = 0; n_stale = 0; on = 1; end endtask
  task ck(input ok, input [8*3:1] tag, input [8*60:1] why); if (!ok) begin errs = errs + 1; $display("FAIL: [%0s] %0s (bad %0d, stale %0d)", tag, why, bad, n_stale); end endtask
  integer s;
  initial begin
    start; push(I_TYPE, 4); push(P_TYPE, 4); push(B_TYPE, 4); push(P_TYPE, 4);
    push(I_TYPE, 6); push(B_TYPE, 6); push(P_TYPE, 6); push(P_TYPE, 6);   // the B straight after the I: it goes out next
    ck(bad == 0, "A", "stale is not 'the slot on screen has another width'");
    ck(n_stale > 1000, "B", "no window was seen: the bench measured nothing");
    ck(stale === 1'b0, "B", "still stale with the new stream on screen");
    start; for (s = 0; s < 20; s = s + 1) push(s % 3 == 0 ? P_TYPE : B_TYPE, 4);
    ck(n_stale == 0 && bad == 0, "C", "stale in a stream of one width");
    start; push(I_TYPE, 6); push(P_TYPE, 6);
    @(posedge clk) flush <= 1; repeat (20) @(posedge clk); flush <= 0;
    push(I_TYPE, 4); push(P_TYPE, 4); push(P_TYPE, 4);
    ck(bad == 0 && n_stale > 1000 && stale === 1'b0, "D", "across a flush");
    start; push(I_TYPE, 4); push(P_TYPE, 6); eos;
    ck(bad == 0 && stale === 1'b0, "E", "the picture last_frame emits");
    if (errs) $fatal(1, "geom_stale_tb: FAIL"); $display("geom_stale_tb: PASS"); $finish; end
  initial begin #200_000_000; $fatal(1, "geom_stale_tb: FAIL timeout"); end
endmodule
