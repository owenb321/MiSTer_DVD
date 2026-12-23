/*
 * hoffset_tb.sv — Analog H Offset (docs/overscan.md §16)
 *
 * [A] dvd/hoff_ctl.sv's decode table: every (analog_want, code) → hs_adj, nz; cc_hpos =
 *     h_pos - 2·hs_adj; blank = nz & h_sync. Center (0, 15) and analog_want = 0 → 0.
 * [B] rtl/mpeg2/syncgen_intf.v with hs_adj: for the raster chosen by +raster=N,
 *     five instances run side by side at hs_adj = -14, -2, 0, +2, +14, each compared clock by
 *     clock with the hs_adj = 0 instance:
 *       B1 h_pos, v_pos, pixel_en and v_sync are bit-identical (only the pulse moves);
 *       B2 h_sync(t) === h_sync_ref(t - d), d = hs_adj × (pixrep ? 2 : 1) clocks. That is
 *          the same pulse, the same width, moved exactly 2 px per step;
 *       B3 hsync overlaps DE ONLY where expected: none on NTSC, the last 2 px on PAL Right 7.
 *          That is the overlap emu.sv blanks through hoff_ctl.blank.
 *     And the hs_adj = 0 instance is checked against the modeline's own constants (B0), so
 *     a broken reference cannot make every comparison pass vacuously.
 *
 * Rasters (+raster=): 0 NTSC 480i, 1 PAL 576i, 2 NTSC 240p, 3 PAL 288p, 4 NTSC 480p,
 * 5 PAL 576p, 6 NTSC film 24p. Values are the ones dvd/emu.sv's modeline walk writes.
 *
 * Mutation hooks (run_hoffset.sh --red), each must fail exactly its own arm:
 *   +mut_sign=1   reference model flips Right/Left           → [A]
 *   +mut_noadj=1  instances get hs_adj = 0 (port unwired)    → [B2]
 */
`timescale 1ns/1ps
`default_nettype none

module hoffset_tb;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 0;                                   // active-low, like dot_hard_rst

  integer errors = 0;
  task fail(input string m); begin errors = errors + 1; if (errors < 20) $display("FAIL @%0t: %0s", $time, m); end endtask

  integer raster = 0, mut_sign = 0, mut_noadj = 0, lines_arg = 0;
  integer de_clk = 0;
  initial begin
    void'($value$plusargs("raster=%d", raster));
    void'($value$plusargs("mut_sign=%d", mut_sign));
    void'($value$plusargs("mut_noadj=%d", mut_noadj));
    void'($value$plusargs("lines=%d", lines_arg));
  end

  // ------------------------------------------------------------------ [A] decode
  reg        aw = 0;
  reg  [3:0] code = 0;
  reg [11:0] hp = 12'd100;
  reg        hs = 0;
  wire [11:0] adj_o, cch;
  wire        nz_o, blk;
  hoff_ctl dut_ctl (.clk(clk), .analog_want(aw), .code(code), .h_pos(hp), .h_sync(hs),
                    .hs_adj(adj_o), .nz(nz_o), .cc_hpos(cch), .blank(blk));

  function integer ref_adj(input integer a, input integer c);
    integer k;
    begin
      if (!a || c == 0 || c == 15) ref_adj = 0;
      else if (c <= 7)             ref_adj = -2 * c;          // Right c: sync earlier
      else                         ref_adj =  2 * (15 - c);   // Left 15-c: sync later
      if (mut_sign) ref_adj = -ref_adj;
    end
  endfunction

  // ------------------------------------------------------------------ [B] raster
  reg [11:0] p_hres, p_hlen, p_hss, p_hse, p_vres, p_vlen, p_vss, p_vse, p_half;
  reg        p_il, p_pix;
  reg [13:0] p_hsize, p_vsize;
  initial begin
    // dvd/emu.sv modeline walk, seq_step 0..4 (858/864-dot units, pre-pixrep)
    case (raster)
      0: begin p_hlen=857; p_hss=735; p_hse=797; p_vres=480; p_vlen=261;  p_vss=244; p_vse=247; p_half=429; p_il=1; p_pix=1; end
      1: begin p_hlen=863; p_hss=732; p_hse=795; p_vres=576; p_vlen=311;  p_vss=292; p_vse=295; p_half=432; p_il=1; p_pix=1; end
      2: begin p_hlen=857; p_hss=735; p_hse=797; p_vres=240; p_vlen=261;  p_vss=244; p_vse=247; p_half=0;   p_il=0; p_pix=1; end
      3: begin p_hlen=863; p_hss=732; p_hse=795; p_vres=288; p_vlen=311;  p_vss=292; p_vse=295; p_half=0;   p_il=0; p_pix=1; end
      4: begin p_hlen=857; p_hss=735; p_hse=797; p_vres=480; p_vlen=524;  p_vss=488; p_vse=494; p_half=0;   p_il=0; p_pix=0; end
      5: begin p_hlen=863; p_hss=732; p_hse=795; p_vres=576; p_vlen=624;  p_vss=581; p_vse=586; p_half=0;   p_il=0; p_pix=0; end
      default: begin p_hlen=874; p_hss=735; p_hse=797; p_vres=480; p_vlen=1286; p_vss=488; p_vse=494; p_half=0; p_il=0; p_pix=0; end
    endcase
    p_hres = 720; p_hsize = 720; p_vsize = p_vres;
  end
  wire pal = (raster == 1) || (raster == 3) || (raster == 5);
  integer mul; initial #1 mul = p_pix ? 2 : 1;

  // Five instances: Right 7, Right 1, Center, Left 1, Left 7 (the decode table [A] covers
  // every code; the raster only needs the extremes and the unit step).
  localparam N = 5, REF = 2;
  function integer adj_of(input integer ii);
    adj_of = (ii == 0) ? -14 : (ii == 1) ? -2 : (ii == 2) ? 0 : (ii == 3) ? 2 : 14;
  endfunction
  wire [11:0] hpos [0:N-1], vpos [0:N-1];
  wire        pe [0:N-1], hsy [0:N-1], vsy [0:N-1];
  genvar gi;
  generate for (gi = 0; gi < N; gi = gi + 1) begin : g
    wire [11:0] adj = mut_noadj ? 12'd0 : 12'(adj_of(gi));
    syncgen_intf sg (
      .clk(clk), .clk_en(1'b1), .rst(rst),
      .horizontal_size(p_hsize), .vertical_size(p_vsize),
      .display_horizontal_size(14'd0), .display_vertical_size(14'd0),
      .syncgen_rst(rst),                     // the sync_reset needs a falling edge, or sync_gen never leaves X
      .horizontal_resolution(p_hres), .horizontal_sync_start(p_hss),
      .horizontal_sync_end(p_hse), .horizontal_length(p_hlen),
      .vertical_resolution(p_vres), .vertical_sync_start(p_vss),
      .vertical_sync_end(p_vse), .horizontal_halfline(p_half),
      .vertical_length(p_vlen),
      .interlaced(p_il), .clip_display_size(1'b0), .pixel_repetition(p_pix),
      .hs_adj(adj),
      .h_pos(hpos[gi]), .v_pos(vpos[gi]), .pixel_en(pe[gi]),
      .h_sync(hsy[gi]), .v_sync(vsy[gi]), .c_sync(), .h_blank(), .v_blank());
  end endgenerate

  // reference hsync history (d is at most 28 clocks)
  reg [63:0] hist = 0;
  always @(posedge clk) hist <= {hist[62:0], hsy[REF]};

  integer cyc = 0, warm = 0;
  integer ov [0:N-1];
  integer hs_rise_ref = -1, hs_w = 0, hs_w_ref = -1, b0_lines = 0;
  reg     hs_q = 0, pe_q = 0;
  integer lastde = -1;
  integer i, d, k;
  initial for (i = 0; i < N; i = i + 1) ov[i] = 0;

  always @(posedge clk) if (rst) begin
    cyc = cyc + 1;
    if (cyc > 2000) begin                         // past the register pipeline's fill
      for (i = 0; i < N; i = i + 1) begin
        // B1 (an X raster would compare equal to an X reference under !==: guard it)
        if ((^{hpos[i], vpos[i], pe[i], hsy[i], vsy[i]}) === 1'bx)
          fail($sformatf("[B1] adj %0d: raster outputs are X", adj_of(i)));
        if (hpos[i] !== hpos[REF] || vpos[i] !== vpos[REF] || pe[i] !== pe[REF] || vsy[i] !== vsy[REF])
          fail($sformatf("[B1] adj %0d: h/v/DE/vsync differ from adj 0 (h %0d/%0d v %0d/%0d de %b/%b vs %b/%b)",
                         adj_of(i), hpos[i], hpos[REF], vpos[i], vpos[REF], pe[i], pe[REF], vsy[i], vsy[REF]));
        // B2: same pulse, moved d clocks. Compare against the reference d clocks ago (d >= 0)
        // or the reference's FUTURE, i.e. the instance's own value is checked from the
        // reference's side below (d < 0).
        d = adj_of(i)*mul;
        if (d >= 0 && hsy[i] !== (d == 0 ? hsy[REF] : hist[d-1]))
          fail($sformatf("[B2] adj %0d: hsync not the reference moved %0d clocks", adj_of(i), d));
        if (d < 0 && hsy[REF] !== histi(i, -d))
          fail($sformatf("[B2] adj %0d: hsync not the reference moved %0d clocks", adj_of(i), d));
        // B3
        if (hsy[i] && pe[i]) ov[i] = ov[i] + 1;
        if (i == REF && pe[i]) de_clk = de_clk + 1;
      end
    end
    // B0: the reference itself. Pulse width and its distance from the end of DE.
    hs_q <= hsy[REF]; pe_q <= pe[REF];
    if (pe_q && !pe[REF]) lastde = cyc;
    if (hsy[REF] && !hs_q) begin
      hs_w = 0;
      if (cyc > 2000 && lastde > 0 && cyc - lastde < (p_hlen + 1) * mul) begin   // lines with DE (not vblank)
        if (cyc - lastde != (p_hss - 720) * mul + p_pix)
          fail($sformatf("[B0] reference hsync rises %0d clocks after DE (want %0d)", cyc - lastde, (p_hss - 720) * mul + p_pix));
        b0_lines = b0_lines + 1;
      end
    end
    if (hsy[REF]) hs_w = hs_w + 1;
    if (!hsy[REF] && hs_q && cyc > 2000) begin
      if (hs_w != (p_hse - p_hss) * mul + 1)
        fail($sformatf("[B0] reference hsync %0d clocks wide (want %0d)", hs_w, (p_hse - p_hss) * mul + 1));
    end
  end

  // instance i's history, for the d < 0 comparison
  reg [63:0] hi [0:N-1];
  always @(posedge clk) for (k = 0; k < N; k = k + 1) hi[k] <= {hi[k][62:0], hsy[k]};
  function automatic reg histi(input integer ii, input integer dd);
    histi = hi[ii][dd-1];
  endfunction

  // ------------------------------------------------------------------ sequence
  integer c, a, want;
  integer lines;
  initial begin
    #1;
    // [A]
    for (a = 0; a < 2; a = a + 1)
      for (c = 0; c < 16; c = c + 1) begin
        aw = a; code = c; hs = 1'b1; hp = 12'd100;
        @(posedge clk); @(posedge clk); #1;
        want = ref_adj(a, c);
        if ($signed(adj_o) !== want)
          fail($sformatf("[A] analog_want %0d code %0d: hs_adj %0d (want %0d)", a, c, $signed(adj_o), want));
        if (nz_o !== (want != 0))
          fail($sformatf("[A] analog_want %0d code %0d: nz %b", a, c, nz_o));
        if (cch !== 12'(100 - 2 * $signed(adj_o)))
          fail($sformatf("[A] code %0d: cc_hpos %0d (want %0d)", c, cch, 100 - 2 * $signed(adj_o)));
        if (blk !== nz_o)
          fail($sformatf("[A] code %0d: blank %b with hsync high, nz %b", c, blk, nz_o));
        hs = 1'b0; #1;
        if (blk !== 1'b0) fail($sformatf("[A] code %0d: blank with hsync low", c));
      end

    // [B]
    #100 rst = 1;
    // interlaced and 240p/288p: two fields (both vsync placements); 480p/576p: one frame + a
    // margin; film: 400 lines of its 1287 (its vsync is not where the offset could matter).
    lines = lines_arg ? lines_arg : (raster == 6) ? 400 : (raster >= 4) ? p_vlen + 20 : (p_vlen + 1) * 2 + 10;
    repeat (lines * (p_hlen + 1) * mul) @(posedge clk);
    for (i = 0; i < N; i = i + 1) begin
      // the overlap expected: none, except where the moved sync starts inside 720
      want = ((p_hss + adj_of(i)) < 720) ? 1 : 0;
      if ((ov[i] == 0) != (want == 0))
        fail($sformatf("[B3] adj %0d: %0d clocks of hsync inside DE (expected %0s)", adj_of(i), ov[i], want ? "some" : "none"));
    end
    if (raster == 1 && ov[0] == 0) fail("[B3] PAL Right 7 should overlap DE by 2 px and did not");
    if (raster == 1 && ov[1] != 0) fail("[B3] PAL Right 1 overlaps DE");
    $display("hoffset_tb: DE clocks %0d, hpos range sample %0d v %0d", de_clk, hpos[REF], vpos[REF]);
    if (de_clk == 0) fail("[B0] DE never asserted: B3's overlap check would be vacuous");
    if (b0_lines < (lines_arg ? lines_arg / 2 : 100)) fail($sformatf("[B0] only %0d reference lines checked", b0_lines));
    if (errors == 0)
      $display("PASS: hoffset_tb raster %0d — decode table, 5 offsets bit-identical but for the pulse, moved 2 px/step; %0d lines", raster, b0_lines);
    else begin
      $display("FAIL: hoffset_tb raster %0d — %0d error(s)", raster, errors);
      $fatal(1);
    end
    $finish;
  end
endmodule

`default_nettype wire
