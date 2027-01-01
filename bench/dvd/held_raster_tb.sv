// held_raster_tb.sv -- a held picture (a VCD menu still) when the raster changes shape under it.
// dvd/resample_addrgen.v repeats the last picture for as long as no other comes. It must repeat it the
// way the raster scans NOW: whole frames on a progressive raster, alternating fields on an interlaced
// one. Repeated as a frame on 480i, one field gets the picture's top half and the other its bottom
// half, for good (measured on the rig, 2026-12-28). Run: run_mode_realign.sh.
`timescale 1ns/1ps
module held_raster_tb;
  reg         clk = 0, clk_en = 1, rst = 0;
  reg   [2:0] output_frame = 3'd2;
  reg         output_frame_valid = 0;
  wire        output_frame_rd;
  reg         progressive_sequence = 1, progressive_frame = 1;
  reg         top_field_first = 0, repeat_first_field = 0;
  reg   [7:0] mb_width = 8'd4, mb_height = 8'd4;     // tiny frame -> fast sim
  reg  [13:0] horizontal_size = 14'd64, vertical_size = 14'd64;
  reg         interlaced = 0, deinterlace = 1, persistence = 1;
  reg   [4:0] repeat_frame = 0;
  reg         disp_wr_addr_full = 0, disp_wr_addr_ack = 1;
  wire        disp_wr_addr_en;
  wire [21:0] disp_wr_addr;
  wire  [2:0] resample_wr_dta;
  wire        resample_wr_en;
  reg         disp_wr_addr_almost_full = 0, resample_wr_almost_full = 0;
  wire        busy;

  resample_addrgen dut (
    .clk(clk), .clk_en(clk_en), .rst(rst),
    .output_frame(output_frame), .output_frame_valid(output_frame_valid), .output_frame_rd(output_frame_rd),
    .progressive_sequence(progressive_sequence), .progressive_frame(progressive_frame), .informative(1'b1),
    .top_field_first(top_field_first), .repeat_first_field(repeat_first_field),
    .mb_width(mb_width), .mb_height(mb_height),
    .horizontal_size(horizontal_size), .vertical_size(vertical_size),
    .interlaced(interlaced), .deinterlace(deinterlace),
    .persistence(persistence), .repeat_frame(repeat_frame),
    .disp_wr_addr_full(disp_wr_addr_full), .disp_wr_addr_en(disp_wr_addr_en),
    .disp_wr_addr_ack(disp_wr_addr_ack), .disp_wr_addr(disp_wr_addr),
    .resample_wr_dta(resample_wr_dta), .resample_wr_en(resample_wr_en),
    .disp_wr_addr_almost_full(disp_wr_addr_almost_full), .resample_wr_almost_full(resample_wr_almost_full),
    .busy(busy), .video_live(), .pickup_hold(1'b0), .pause(1'b0), .step_req(1'b0), .raster_par_err(1'b0), .vscale_mode(2'd0), .hcrop_en(1'b0), .still_en(1'b0), .blend_en(1'b0), .bob_en(1'b0), .std_cad(1'b0), .trick_cad(1'b0), .sched_due(1'b1), .sched_next_due(1'b1));

  always #5 clk = ~clk;


  localparam NO_OUTPUT = 3'h0, FRAME = 3'h1, TOP = 3'h2, BOTTOM = 3'h3;
  integer n = 0, k, bad = 0;  reg [2:0] seen [0:255];  reg seen_all = 0;
  // one entry per image scanned
  always @(posedge clk) if (rst && dut.state == 4'h3 && dut.last_mb && dut.last_y && n < 256) begin seen[n] = dut.image; n = n + 1; end
  task scans(input integer want); begin n = 0; while (n < want) @(posedge clk); end endtask
  task form(input integer il, input [8*4:1] tag); begin
      scans(3);                                   // what was under way, and the walk's own latency
      scans(8);
      for (k = 0; k < 8; k = k + 1) begin
          if (il ? (seen[k] !== TOP && seen[k] !== BOTTOM) || (k > 0 && seen[k] === seen[k-1]) : seen[k] !== FRAME) begin
              bad = bad + 1; $display("FAIL: [%0s] scan %0d shows image %0d", tag, k, seen[k]); end end end endtask
  initial begin
    #1 rst = 0; repeat (4) @(posedge clk); rst = 1; repeat (4) @(posedge clk);
    output_frame_valid = 1; while (!output_frame_rd) @(posedge clk); @(posedge clk) output_frame_valid = 0;
    form(0, "p");                                 // held on the raster it came on
    interlaced = 1; deinterlace = 0; form(1, "p2i");
    interlaced = 0; deinterlace = 1; form(0, "i2p");
    interlaced = 1; deinterlace = 0; form(1, "p2i");
    if (bad != 0) $fatal(1, "held_raster_tb: FAIL");
    $display("held_raster_tb: PASS"); $finish;
  end
  initial begin #50_000_000; $fatal(1, "held_raster_tb: FAIL timeout"); end
endmodule
