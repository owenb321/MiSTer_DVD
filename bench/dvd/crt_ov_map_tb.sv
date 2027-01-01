/*
 * crt_ov_map_tb.sv — CRT anamorphic overlay inverse-mapper verification
 *
 * Proves dvd/crt_ov_map.sv inverts the CRT Letterbox/Crop video scalers exactly:
 *
 *   T1a Crop co-sim at a SMALL geometry (128 -> 192): drive the REAL dvd/disp_hstretch.sv
 *       with a line tagged y = source column. disp_hstretch is a 2-tap blender, so a tag
 *       that WRAPS (the old {u,y} = index scheme at 528 px) would decode to garbage — but
 *       an AFFINE tag collapses the blend exactly: with b-a = 1,
 *         out = a + ((1*f8 + 128) >> 8) = k + (f8 >= 128) = the NEAREST tap.
 *       So the recorded forward stream IS the tap sequence, and the inverse mapper is
 *       required to reproduce it column for column. Two lines prove the per-line restart.
 *   T1b Crop at the real 528 -> 720 geometry, closed form: the forward stream must be
 *       EXACTLY hdst pixels with ROW_0_COL_0 first, ROW_X_COL_LAST last and no interior
 *       line-boundary codes (the old duplicating stage emitted hdst-1); the inverse must
 *       equal round(j*hsrc/hdst), be monotone, and hit 0 and hsrc-1 at the ends.
 *   T1c Crop blend proof: a period-2 square wave source (20/220) must produce outputs
 *       STRICTLY BETWEEN the two levels on ~14/15 of the line. Nearest-neighbour
 *       duplication can only ever emit the two levels themselves, so this fails loudly
 *       if disp_hstretch ever regresses to replication.
 *   T2  Letterbox forward co-sim: drive the REAL dvd/disp_vscale.sv (field path) with
 *       source lines tagged y = 3*j, and check output line i decodes to 3*k_i + r_i of
 *       the closed form k_i = i + i/3, r_i = i mod 3 (the blend of 3k and 3k+3 with
 *       f = r/3 lands exactly on 3k + r). This pins the forward walk to the closed form.
 *   T3  Letterbox inverse vs the same closed form: walk the mapper through two full
 *       480i fields (bars, band, blanking) and a progressive frame; in-band lines must
 *       map to the nearest-tap source line 2*(k_j + (r_j==2)) + parity (field) /
 *       k_j + (r_j==2) (progressive), bar/blank lines to 0xFFF. A second frame re-run
 *       proves the per-field re-arm.
 *   T1d SIF fill (DVD-FORK FIX 2026-08-24): the same crop inverse at the SIF-fill
 *       geometries 352 -> 720 (x0=0) and 256 -> 720 (Crop+SIF, x0=48). Forward geometry
 *       (exactly hdst px, clean codes) + closed-form inverse with the right-edge clamp
 *       (cr_near hits hsrc at the very last column at these ratios; both the forward
 *       stage and the inverse clamp to hsrc-1). The T1a affine-tag exact co-sim is
 *       ratio-independent and the 8-bit tag wraps at 352 sources, so the value check
 *       here is the closed form.
 *   T4  Pass-through: both enables low => q_x_out/q_y_out combinationally equal the
 *       inputs (bit-identical wiring for HDMI / CRT-Fit).
 *   T5  spu_decode row-base adder under the mapped walks: the letterbox inverse map
 *       makes q_y SKIP every 4th source line (steps +1/+2 progressive, +2/+4 field) —
 *       the generalized q_row_base per-line adder must still land q_idx on
 *       bmp[q_y*STRIDE + q_x]. Drives a REAL spu_decode (bitmap seeded hierarchically)
 *       with both mapped sequences plus the plain +1/+2 raster walks (regression) and
 *       compares every read against the golden array.
 *   T6  SIF vertical 2x inverse (DVD-FORK FIX 2026-08-24): the v2x_en post-map vs a
 *       behavioral model of the addrgen mode-2 walk (v_step=128, rounded):
 *       progressive y -> min(floor((y+1)/2), v_src_max); interlaced field line i,
 *       parity p -> min(p + 2*floor((i+1)/2), v_src_max). Four walks: progressive,
 *       480i both fields, letterbox+v2x compose (progressive + 480i) with the 0xFFF
 *       bar sentinel preserved.
 *   T7  Subtitle-context RAW path (DVD-FORK FIX 2026-09-02, subtitle sawtooth): emu
 *       now gates letterbox_en/crop_en off in the pure-subtitle context so dialogue
 *       subtitles render 1:1 (no nearest-tap stair-step). With the letterbox/crop
 *       geometry live but the enables LOW: (a) the mapper is a wire for every raster
 *       line INCLUDING the bar band — no 0xFFF sentinel, so a DAREA reaching into
 *       the bars renders there (accepted set-top-player behaviour); (b) the raw 480i
 *       field walk (the only reachable aspect raster since the Video Output
 *       consolidation) lands spu_decode's q_idx on bmp[y*STRIDE+x] across the band's
 *       bottom edge (VBAR+VBAND) and through the bar band, both fields.
 *   T8  Context-toggle semantics (same fix): (a) three consecutive 480i fields —
 *       mapped, raw, mapped — with the enable toggled only in the inter-field idle:
 *       all three fields bit-correct, proving the mapper's walkers run independent
 *       of the enables (frame-top switching is clean and re-selection is exact);
 *       (b) a MID-FIELD raw->mapped coordinate jump through the real spu_decode:
 *       the q_row_base walker rejects the non-{+2,+4} step and goes STALE for the
 *       rest of the field (>=1 mismatch demanded), recovering at the next field
 *       top — this is WHY emu commits the context select on av_refresh_tick only.
 *   T12 Overscan rewrite, legacy (docs/overscan.md): main's frozen module
 *       (bench/dvd/ref/crt_ov_map_ref.sv) shadows the main instance through T1..T10 and
 *       must agree every cycle.
 *   T13 Overscan co-sim: the real disp_vscale on (N, D) pairs (Fit, Letterbox, Standard
 *       Convert, an odd pair; frame and both fields) and the real disp_hstretch
 *       downscaling / upscaling into a border (incl. near 2:1 and a Crop window origin)
 *       against the inverse; border columns map to 0xFFF; raw_dx shifts the raw query.
 *
 * Build:
 *   iverilog -g2012 -D__IVERILOG__ -I rtl/mpeg2 -o bench/dvd/crt_ov_map_sim \
 *     dvd/crt_ov_map.sv bench/dvd/ref/crt_ov_map_ref.sv dvd/disp_hstretch.sv dvd/disp_vscale.sv \
 *     dvd/spu_decode.sv rtl/mpeg2/wrappers.v rtl/mpeg2/fwft.v rtl/mpeg2/xfifo_sc.v \
 *     rtl/mpeg2/xilinx_fifo_dc.v bench/dvd/crt_ov_map_tb.sv
 *   vvp bench/dvd/crt_ov_map_sim
 */

`timescale 1ns/100ps

module crt_ov_map_tb;

`include "resample_codes.v"

    localparam VBAR = 60, VBAND = 360;
    // sized copies for port hookup / 12-bit compares (avoid N'(expr) signed-cast
    // pitfalls: a size cast of a signed integer yields a signed value that
    // sign-extends in !== compares — 12'(4095) reads back as -1)
    localparam [11:0] P_VBAR = VBAR, P_VBAND = VBAND;

    // Crop geometry is RECONFIGURED between T1a (small, exact-tag) and T1b/T1c (the real
    // 528->720), so these are regs, not localparams; set_geom() pulses rst_n so both the
    // stretcher's phase divider and the mapper's walk re-arm on the new numbers.
    reg [11:0] P_HSRC = 12'd528, P_HDST = 12'd720, P_HX0 = 12'd96, P_HEXTRA = 12'd192;
    // overscan (T11): content width and left border; legacy = the full line, no border
    reg [11:0] P_HCON = 12'd720, P_HPADL = 12'd0;
    integer    HCON = 720, HPADL = 0;
    reg signed [11:0] raw_dx_tb = 12'sd0;
    integer    HSRC = 528, HDST = 720, HX0 = 96;
    localparam FWD_CAP = 1024;         // forward-capture depth (>= any hdst used here)

    reg clk = 0;
    always #5 clk = ~clk;

    integer errors = 0;

    // ------------------------------------------------------------------
    // DUT
    // ------------------------------------------------------------------
    reg         rst_n = 0;
    reg         letterbox_en = 0, crop_en = 0, interlaced = 0;
    reg         v2x_en = 0;                    // DVD-FORK FIX (SIF analog fill)
    reg  [11:0] v_src_max = 12'd479;           // decoded vertical_size - 1
    reg  [11:0] h_pos_in = 12'hFFF, v_pos_in = 12'hFFF;
    wire [11:0] q_x_out, q_y_out;

    crt_ov_map dut (
        .clk(clk), .rst_n(rst_n),
        .letterbox_en(letterbox_en), .crop_en(crop_en), .interlaced(interlaced),
        .vs_num(11'd4), .vs_den(11'd3), .vs_bot(1'b0),
        .v2x_en(v2x_en), .v_src_max(v_src_max),
        .v_bar(P_VBAR), .v_band(P_VBAND),
        .hcrop_x0(P_HX0), .hsrc_w(P_HSRC),
        .hcon_w(P_HCON), .h_org(P_HPADL), .hdst_w_in(P_HDST), .raw_dx(raw_dx_tb),
        .h_pos_in(h_pos_in), .v_pos_in(v_pos_in),
        .q_x_out(q_x_out), .q_y_out(q_y_out)
    );

    // T12: main's module (bench/dvd/ref/crt_ov_map_ref.sv) shadows this instance through every
    // legacy test (T1-T10); on legacy geometry the two must agree every cycle. dut10 is NOT
    // shadowed: when T10 changes its ratio mid-walk, main's remainder (sixtieths) is read in the
    // new ratio while the new one (units of 1/(2D)) keeps the old pair's, so the two differ until
    // the next band start re-arms the walk. Neither matches the forward scaler there (it takes a
    // new ratio from the next scan), so it is a transient, not a regression; T10 itself proves
    // dut10 exact against the real disp_vscale at every legacy ratio.
    wire [11:0] rq_x, rq_y;
    reg         t12_on = 1'b0;
    integer     t12_err = 0;
    crt_ov_map_ref ref0 (
        .clk(clk), .rst_n(rst_n),
        .letterbox_en(letterbox_en), .crop_en(crop_en), .interlaced(interlaced), .ratio(2'd0),
        .v2x_en(v2x_en), .v_src_max(v_src_max),
        .v_bar(P_VBAR), .v_band(P_VBAND),
        .hcrop_x0(P_HX0), .hsrc_w(P_HSRC), .hextra(P_HEXTRA),
        .h_pos_in(h_pos_in), .v_pos_in(v_pos_in),
        .q_x_out(rq_x), .q_y_out(rq_y)
    );

    // ------------------------------------------------------------------
    // Forward reference 1: the real Crop stretcher
    // ------------------------------------------------------------------
    reg         hs_in_wr = 0;
    reg  [7:0]  hs_in_y = 0, hs_in_u = 0;
    reg  [2:0]  hs_in_pos = 0;
    wire [7:0]  hs_out_y, hs_out_u;
    wire [2:0]  hs_out_pos;
    wire        hs_out_wr, hs_in_af;

    disp_hstretch hstretch (
        .clk(clk), .clk_en(1'b1), .rst(rst_n),
        .hcrop_en(1'b1),
        .hsrc_width(P_HSRC), .hdst_width(P_HDST), .hcon_width(P_HCON), .hpad_l(P_HPADL),
        .in_y(hs_in_y), .in_u(hs_in_u), .in_v(8'd0), .in_osd(8'd0),
        .in_pos(hs_in_pos), .in_wr(hs_in_wr), .in_almost_full(hs_in_af),
        .out_y(hs_out_y), .out_u(hs_out_u), .out_v(), .out_osd(),
        .out_pos(hs_out_pos), .out_wr(hs_out_wr), .out_almost_full(1'b0)
    );

    // capture the forward stream: the luma tag and the position code of each display column
    integer fwd_n = 0;
    integer fwd_map [0:FWD_CAP-1];
    integer fwd_pos [0:FWD_CAP-1];
    always @(posedge clk)
        if (hs_out_wr && fwd_n < FWD_CAP) begin
            fwd_map[fwd_n] = hs_out_y;
            fwd_pos[fwd_n] = hs_out_pos;
            fwd_n = fwd_n + 1;
        end

    // ------------------------------------------------------------------
    // Forward reference 2: the real Letterbox blender (field path, tagged lines)
    // ------------------------------------------------------------------
    localparam VS_LINES = 84;          // source field lines fed (tags 3*j stay < 256)
    localparam VS_WIDTH = 8;
    reg         vs_in_wr = 0;
    reg  [7:0]  vs_in_y = 0;
    reg  [2:0]  vs_in_pos = 0;
    wire [7:0]  vs_out_y;
    wire [2:0]  vs_out_pos;
    wire        vs_out_wr, vs_in_af;

    disp_vscale vscale (
        .clk(clk), .clk_en(1'b1), .rst(rst_n),
        .vscale_en(1'b1), .vs_num((2'd0) == 2'd1 ? 11'd6 : (2'd0) == 2'd2 ? 11'd8 : 11'd4), .vs_den(((2'd0) == 2'd1 || (2'd0) == 2'd2) ? 11'd5 : 11'd3), .vs_bot((2'd0) == 2'd1 || (2'd0) == 2'd2), .scan_start(1'b0), .scan_half(1'b0),
        .in_y(vs_in_y), .in_u(8'd0), .in_v(8'd0), .in_osd(8'd0),
        .in_pos(vs_in_pos), .in_wr(vs_in_wr), .in_almost_full(vs_in_af),
        .out_y(vs_out_y), .out_u(), .out_v(), .out_osd(),
        .out_pos(vs_out_pos), .out_wr(vs_out_wr), .out_almost_full(1'b0)
    );

    integer vs_line = -1;              // output line index (col0 increments)
    integer vs_tag [0:255];
    always @(posedge clk)
        if (vs_out_wr) begin
            if (vs_out_pos == ROW_0_COL_0 || vs_out_pos == ROW_1_COL_0 || vs_out_pos == ROW_X_COL_0)
                vs_line = vs_line + 1;
            vs_tag[vs_line] = vs_out_y;
        end

    // ------------------------------------------------------------------
    // T10 (Standard Convert): the real disp_vscale against the real crt_ov_map at 5/6 and 5/8,
    // in both fields and on the frame path. Source line j carries luma j, so disp_vscale's
    // output (a blend of two lines one apart) IS the nearest source tap: j + (weight >= 128).
    // The inverse must name that same line at the matching raster position. No closed form.
    // ------------------------------------------------------------------
    reg  [1:0]  r10 = 2'd1;
    // the pair both modules see: the legacy ratio's, unless T11 sets one directly
    reg         p10_on = 1'b0;
    reg  [10:0] p10_n = 11'd4, p10_d = 11'd3;
    reg         p10_b = 1'b0;
    wire [10:0] n10 = p10_on ? p10_n : (r10 == 2'd1) ? 11'd6 : (r10 == 2'd2) ? 11'd8 : 11'd4;
    wire [10:0] d10 = p10_on ? p10_d : ((r10 == 2'd1) || (r10 == 2'd2)) ? 11'd5 : 11'd3;
    wire        b10 = p10_on ? p10_b : ((r10 == 2'd1) || (r10 == 2'd2));
    reg         i10 = 1'b1;
    reg  [11:0] bar10 = 12'd0, band10 = 12'd480;
    reg         v10_wr = 0;
    reg  [7:0]  v10_y = 0;
    reg  [2:0]  v10_pos = 0;
    wire [7:0]  v10_out_y;
    wire [2:0]  v10_out_pos;
    wire        v10_out_wr, v10_af;
    wire [11:0] q10_y;
    disp_vscale vscale10 (
        .clk(clk), .clk_en(1'b1), .rst(rst_n),
        .vscale_en(1'b1), .vs_num(n10), .vs_den(d10), .vs_bot(b10), .scan_start(1'b0), .scan_half(1'b0),
        .in_y(v10_y), .in_u(8'd0), .in_v(8'd0), .in_osd(8'd0),
        .in_pos(v10_pos), .in_wr(v10_wr), .in_almost_full(v10_af),
        .out_y(v10_out_y), .out_u(), .out_v(), .out_osd(),
        .out_pos(v10_out_pos), .out_wr(v10_out_wr), .out_almost_full(1'b0)
    );
    crt_ov_map dut10 (
        .clk(clk), .rst_n(rst_n),
        .letterbox_en(1'b1), .crop_en(1'b0), .interlaced(i10),
        .vs_num(n10), .vs_den(d10), .vs_bot(b10),
        .v2x_en(1'b0), .v_src_max(12'd575),
        .v_bar(bar10), .v_band(band10),
        .hcrop_x0(P_HX0), .hsrc_w(P_HSRC),
        .hcon_w(P_HCON), .h_org(P_HPADL), .hdst_w_in(P_HDST), .raw_dx(12'sd0),
        .h_pos_in(h_pos_in), .v_pos_in(v_pos_in),
        .q_x_out(), .q_y_out(q10_y)
    );
    always @(posedge clk)
        if (t12_on && rst_n && ({q_x_out, q_y_out} !== {rq_x, rq_y})) begin
            if (t12_err < 10)
                $display("T12 FAIL t=%0t: x %0d/%0d y %0d/%0d (new/main)",
                         $time, q_x_out, rq_x, q_y_out, rq_y);
            t12_err = t12_err + 1;
        end
    integer v10_line = -1;
    integer v10_tag [0:511];
    always @(posedge clk)
        if (v10_out_wr) begin
            if (v10_out_pos == ROW_0_COL_0 || v10_out_pos == ROW_1_COL_0 || v10_out_pos == ROW_X_COL_0)
                v10_line = v10_line + 1;
            v10_tag[v10_line] = v10_out_y;
        end
    // feed one scan of L lines tagged 0..L-1; frame = line 1 carries ROW_1_COL_0
    task automatic t10_scan(input [2:0] ft, input integer L, input integer frame);
        integer j, c;
        begin
            v10_line = -1;
            for (j = 0; j < L; j = j + 1) begin
                for (c = 0; c < VS_WIDTH; c = c + 1) begin
                    @(negedge clk);
                    v10_wr = 0;
                    while (v10_af) @(negedge clk);
                    v10_y   = j[7:0];
                    v10_pos = (c == VS_WIDTH - 1) ? ROW_X_COL_LAST : (c != 0) ? ROW_X_COL_X :
                              (j == 0) ? ft : (j == 1 && frame) ? ROW_1_COL_0 : ROW_X_COL_0;
                    v10_wr  = 1;
                end
                @(negedge clk) v10_wr = 0;
                repeat (30) @(negedge clk);
            end
            repeat (100) @(negedge clk);
        end
    endtask
    // walk the inverse over the scan's raster lines; source frame line = field line*2 + parity
    task automatic t10_check(input [8*12-1:0] lbl, input integer par, input integer frame,
                             input integer want_lines);
        integer i, step, want;
        begin
            if (v10_line + 1 != want_lines) begin
                errors = errors + 1;
                $display("T10 FAIL %0s: %0d output lines, want %0d", lbl, v10_line + 1, want_lines);
            end
            step = frame ? 1 : 2;
            @(negedge clk) v_pos_in = 12'hFFF; repeat (3) @(negedge clk);
            for (i = 0; i <= v10_line; i = i + 1) begin
                step_v(bar10 + i * step + par);
                want = frame ? v10_tag[i] : (v10_tag[i] * 2 + par);
                if (q10_y !== want) begin
                    errors = errors + 1;
                    if (errors < 80)
                        $display("T10 FAIL %0s: raster line %0d (output %0d) maps to source %0d, disp_vscale showed %0d",
                                 lbl, bar10 + i * step + par, i, q10_y, want);
                end
            end
        end
    endtask

    // ------------------------------------------------------------------
    // spu_decode under test for the T5 row-base adder walks. Only the display
    // query path is exercised: the bitmap is seeded hierarchically and q_idx
    // (= the raw bmp read, independent of SPU/commit state) is compared.
    // ------------------------------------------------------------------
    localparam SP_STRIDE = 720;
    reg         sp_interlaced = 0;
    reg  [11:0] sp_q_x = 0, sp_q_y = 12'hFFF;
    reg  signed [11:0] sp_off = 12'sd0;   // T11: Standard Convert's subtitle row offset
    wire [1:0]  sp_q_idx;

    spu_decode #(.BMP_N(414720), .STRIDE(SP_STRIDE)) spu (
        .new_cell(1'b0),   // 2026-09-18: menu re-send guard opener (no NAV here)
        .h_own(1'b0), .h_raddr(17'd0), .h_q(), .h_q2(), .h_we(1'b0), .h_we2(1'b0), .h_waddr(17'd0),
        .clk(clk), .rst_n(rst_n), .enable(1'b0), .forced_only(1'b0), .menu_mode(1'b0), .title_menu(1'b0),
        .interlaced(sp_interlaced),
        .sp_byte(8'd0), .sp_valid(1'b0), .sp_frame_start(1'b0),
        .sp_pts(33'd0), .sp_pts_valid(1'b0), .stc(33'd0),
        .q_x(sp_q_x), .q_y_off(sp_off), .area_sy(), .area_ey(), .q_y(sp_q_y),
        .q_idx(sp_q_idx), .q_inside(),
        .alpha0(), .alpha1(), .alpha2(), .alpha3(),
        .col0(), .col1(), .col2(), .col3(),
        .sp_active()
    );

    // golden pixel: deterministic 2-bit function of the bitmap address
    function automatic [1:0] gold_px(input integer addr);
        gold_px = (addr[1:0] ^ addr[9:8] ^ addr[17:16]);
    endfunction

    // one mapped "line": settle q_y, then sample a few columns. lbl names the
    // calling test in the failure print (T5 mapped walks, T7b raw subtitle walk,
    // T8b recovery) — the check itself is identical: q_idx == bmp[y*STRIDE+x].
    task automatic sp_line(input [23:0] lbl, input [11:0] y);
        integer x;
        begin
            @(negedge clk) sp_q_y = y;
            repeat (3) @(negedge clk);            // q_row_base settles (1 cycle + margin)
            for (x = 200; x < 206; x = x + 1) begin
                @(negedge clk) sp_q_x = x[11:0];
                @(negedge clk);                    // bmp_rd registers
                @(negedge clk);
                if (sp_q_idx !== gold_px(y * SP_STRIDE + x)) begin
                    errors = errors + 1;
                    if (errors < 80)
                        $display("%s FAIL: q(%0d,%0d) idx %0d expected %0d",
                                 lbl, x, y, sp_q_idx, gold_px(y * SP_STRIDE + x));
                end
            end
        end
    endtask

    // T11: the same check with spu_decode's row offset: raster row y reads bitmap row y + off
    task automatic sp_line_off(input [11:0] y, input integer off);
        integer x;
        begin
            @(negedge clk) sp_q_y = y;
            repeat (3) @(negedge clk);
            for (x = 200; x < 206; x = x + 1) begin
                @(negedge clk) sp_q_x = x[11:0];
                @(negedge clk);
                @(negedge clk);
                if (sp_q_idx !== gold_px((y + off) * SP_STRIDE + x)) begin
                    errors = errors + 1;
                    if (errors < 80)
                        $display("T11 FAIL: raster (%0d,%0d) off %0d read idx %0d, bitmap row %0d holds %0d",
                                 x, y, off, sp_q_idx, y + off, gold_px((y + off) * SP_STRIDE + x));
                end
            end
        end
    endtask

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------
    // walk one display pixel: hold h for 2 clks (CRT 13.5 MHz CE pacing), sample after
    task automatic step_h(input [11:0] h);
        begin
            @(negedge clk) h_pos_in = h;
            @(negedge clk);            // mapper registers the change here
        end
    endtask

    task automatic step_v(input [11:0] v);
        begin
            @(negedge clk) v_pos_in = v;
            repeat (3) @(negedge clk);
        end
    endtask

    // closed-form letterbox walk: output line j -> base k, remainder r
    function automatic integer lb_k(input integer j); lb_k = j + j/3; endfunction
    function automatic integer lb_r(input integer j); lb_r = j % 3;   endfunction

    // closed-form crop walk: the NEAREST source tap disp_hstretch shows at display column j
    // (= its k + (f8 >= 128); see dvd/disp_hstretch.sv's load-bearing contract note)
    function automatic integer cr_near(input integer j);
        cr_near = (j * HSRC + HDST / 2) / HDST;
    endfunction

    // DVD-FORK FIX (SIF analog fill): behavioral model of the addrgen mode-2 2x walk
    // (v_step=128, rounded) — output line y -> the source line it repeats.
    function automatic integer v2x_src(input integer y, input integer il, input integer vmax);
        integer fi, s;
        begin
            if (il) begin fi = y / 2; s = (y % 2) + 2 * ((fi + 1) / 2); end
            else    s = (y + 1) / 2;
            v2x_src = (s > vmax) ? vmax : s;
        end
    endfunction

    // reconfigure the crop geometry; rst_n pulse re-arms the stretcher's phase divider
    task automatic set_geom(input integer s, input integer d, input integer x0);
        begin
            HSRC = s; HDST = d; HX0 = x0;
            P_HSRC = s[11:0]; P_HDST = d[11:0]; P_HX0 = x0[11:0]; P_HEXTRA = (d - s);
            HCON = d; HPADL = 0; P_HCON = d[11:0]; P_HPADL = 12'd0;
            @(negedge clk) rst_n = 0;
            repeat (4) @(negedge clk);
            rst_n = 1;
            repeat (20) @(negedge clk);      // 8-step divider + margin
        end
    endtask
    // overscan geometry: hsrc -> hcon content columns at h_org = padl, in a hdst line
    task automatic set_geom_ovs(input integer sw, input integer d, input integer c,
                                input integer p, input integer x0);
        begin
            HSRC = sw; HDST = d; HX0 = x0; HCON = c; HPADL = p;
            P_HSRC = sw[11:0]; P_HDST = d[11:0]; P_HX0 = x0[11:0]; P_HEXTRA = (d - sw);
            P_HCON = c[11:0]; P_HPADL = p[11:0];
            @(negedge clk) rst_n = 0;
            repeat (4) @(negedge clk);
            rst_n = 1;
            repeat (20) @(negedge clk);
        end
    endtask
    // the nearest tap disp_hstretch shows at content column cc: floor((cc*hsrc + hcon/2)/hcon)
    function automatic integer ovs_near(input integer cc);
        ovs_near = (cc * HSRC + HCON / 2) / HCON;
    endfunction
    // output lines disp_vscale gives for L source lines through (N, D) at phase ph
    function automatic integer ovs_lines(input integer N, input integer D, input integer ph,
                                         input integer L);
        integer i, n;
        begin
            n = 0;
            for (i = 0; i < 2048; i = i + 1)
                if ((ph + i * 2 * N) / (2 * D) + 1 <= L - 1) n = n + 1;
            ovs_lines = n;
        end
    endfunction
    task automatic t11_pair(input [8*12-1:0] lbl, input integer N, input integer D,
                            input integer bar, input integer L, input integer frame);
        begin
            p10_on = 1'b1; p10_n = N; p10_d = D; p10_b = 1'b1;
            bar10 = bar; band10 = D; i10 = ~frame;
            if (frame) begin
                t10_scan(ROW_0_COL_0, L, 1); t10_check(lbl, 0, 1, ovs_lines(N, D, 0, L));
            end else begin
                t10_scan(ROW_0_COL_0, L, 0); t10_check(lbl, 0, 0, ovs_lines(N, D, 0, L));
                t10_scan(ROW_1_COL_0, L, 0); t10_check(lbl, 1, 0, ovs_lines(N, D, N - D, L));
            end
        end
    endtask
    task automatic t11_h(input integer sw, input integer d, input integer c, input integer p,
                         input integer x0);
        integer k, e;
        begin
            set_geom_ovs(sw, d, c, p, x0);
            send_hs_line(0);
            if (fwd_n !== HDST) begin
                errors = errors + 1;
                $display("T13 FAIL %0d->%0d@%0d: forward emitted %0d px, want %0d", sw, c, p, fwd_n, HDST);
            end
            crop_en = 1;
            for (k = 0; k < HDST + 40; k = k + 1) begin
                step_h(k[11:0]);
                if (k >= p && k < p + c) begin
                    e = HX0 + fwd_map[k];
                    if (fwd_map[k] !== ovs_near(k - p)) begin
                        errors = errors + 1;
                        if (errors < 60) $display("T13 FAIL %0d->%0d@%0d: forward tap at x=%0d is %0d, closed form %0d",
                                                  sw, c, p, k, fwd_map[k], ovs_near(k - p));
                    end
                end else e = 12'hFFF;
                if (q_x_out !== e[11:0]) begin
                    errors = errors + 1;
                    if (errors < 60) $display("T13 FAIL %0d->%0d@%0d: display x=%0d mapped to %0d, want %0d",
                                              sw, c, p, k, q_x_out, e);
                end
            end
            crop_en = 0;
        end
    endtask

    // the inverse alone: the forward path never scales the picture by this
    task automatic t704(input integer d);
        integer k, e;
        begin
            set_geom(704, d, 0); crop_en = 1;
            for (k = 0; k < d; k = k + 1) begin
                step_h(k[11:0]); e = (k * 704 + d / 2) / d;
                if (q_x_out !== e[11:0]) begin errors = errors + 1; if (errors < 60) $display("T13 FAIL 704->%0d: display x=%0d mapped to %0d, want %0d", d, k, q_x_out, e); end
            end
            crop_en = 0;
        end
    endtask

    // feed one source line into the real disp_hstretch. tag: 0 = affine (y = i),
    // 1 = period-2 square wave (the blend proof), then drain the pipeline.
    task automatic send_hs_line(input integer tag);
        integer i;
        begin
            fwd_n = 0;
            for (i = 0; i < HSRC; i = i + 1) begin
                @(negedge clk);
                hs_in_wr = 0;
                while (hs_in_af) @(negedge clk);
                hs_in_y   = tag ? ((i & 1) ? 8'd220 : 8'd20) : i[7:0];
                hs_in_u   = 8'd0;
                hs_in_pos = (i == 0)        ? ROW_0_COL_0 :
                            (i == HSRC - 1) ? ROW_X_COL_LAST : ROW_X_COL_X;
                hs_in_wr  = 1;
            end
            @(negedge clk) hs_in_wr = 0;
            repeat (400) @(negedge clk);      // drain
        end
    endtask

    integer i, j, f, v, expv, got, src, g;
    integer err0;

    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);
        t12_on = 1'b1;

        // ==============================================================
        // T1a — Crop co-sim at a small geometry (128 -> 192, MB_WIDTH 12):
        //       the affine tag collapses the 2-tap blend onto the nearest
        //       tap exactly, so this stays an EXACT column-for-column check.
        //       Two lines prove the per-line restart.
        // ==============================================================
        err0 = errors;
        set_geom(128, 192, 32);
        for (j = 0; j < 2; j = j + 1) begin
            send_hs_line(0);

            if (fwd_n !== HDST) begin
                errors = errors + 1;
                $display("T1a FAIL: forward resample emitted %0d px (expected exactly %0d)",
                         fwd_n, HDST);
            end

            crop_en = 1;
            for (i = 0; i < HDST; i = i + 1) begin
                step_h(i[11:0]);
                if (i < fwd_n) expv = HX0 + fwd_map[i];
                else           expv = HX0 + HSRC - 1;          // right-edge clamp
                if (q_x_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 20)
                        $display("T1a FAIL line %0d: display x=%0d mapped to %0d, forward shows %0d",
                                 j, i, q_x_out, expv);
                end
                // the forward tap must itself be the closed form
                if (i < fwd_n && fwd_map[i] !== cr_near(i)) begin
                    errors = errors + 1;
                    if (errors < 20)
                        $display("T1a FAIL line %0d: forward tap at x=%0d is %0d, round(j*hsrc/hdst)=%0d",
                                 j, i, fwd_map[i], cr_near(i));
                end
            end
            // inter-line gap (blanking): h walks on past the active width
            for (i = HDST; i < HDST + 40; i = i + 1) step_h(i[11:0]);
            crop_en = 0;
        end
        $display("T1a crop co-sim (128->192, exact): %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T1b — Crop at the real 528 -> 720: line geometry + closed-form
        //       inverse. fwd_n must be EXACTLY hdst (the duplicating stage
        //       emitted hdst-1; that off-by-one is retired).
        // ==============================================================
        set_geom(528, 720, 96);
        send_hs_line(0);

        if (fwd_n !== HDST) begin
            errors = errors + 1;
            $display("T1b FAIL: forward resample emitted %0d px (expected exactly %0d)", fwd_n, HDST);
        end
        if (fwd_n > 0 && fwd_pos[0] !== ROW_0_COL_0) begin
            errors = errors + 1;
            $display("T1b FAIL: first output pos %0d (expected ROW_0_COL_0)", fwd_pos[0]);
        end
        if (fwd_n > 0 && fwd_pos[fwd_n-1] !== ROW_X_COL_LAST) begin
            errors = errors + 1;
            $display("T1b FAIL: last output pos %0d (expected ROW_X_COL_LAST)", fwd_pos[fwd_n-1]);
        end
        for (i = 1; i < fwd_n - 1; i = i + 1)
            if (fwd_pos[i] === ROW_0_COL_0 || fwd_pos[i] === ROW_1_COL_0 ||
                fwd_pos[i] === ROW_X_COL_0 || fwd_pos[i] === ROW_X_COL_LAST) begin
                errors = errors + 1;
                if (errors < 20)
                    $display("T1b FAIL: interior line-boundary code %0d at x=%0d", fwd_pos[i], i);
            end

        crop_en = 1;
        h_pos_in = 12'hFFF; repeat (4) @(negedge clk);
        src = HX0;      // first mapped column is HX0 + 0 (integer, not -1: q_x_out is unsigned)
        for (i = 0; i < HDST; i = i + 1) begin
            step_h(i[11:0]);
            expv = HX0 + cr_near(i);
            if (q_x_out !== expv[11:0]) begin
                errors = errors + 1;
                if (errors < 20)
                    $display("T1b FAIL: display x=%0d mapped %0d, round form %0d", i, q_x_out, expv);
            end
            if (q_x_out < src) begin                       // monotone non-decreasing
                errors = errors + 1;
                $display("T1b FAIL: mapper went backwards at x=%0d (%0d after %0d)", i, q_x_out, src);
            end
            src = q_x_out;
        end
        if (cr_near(0) !== 0 || cr_near(HDST-1) !== HSRC-1) begin
            errors = errors + 1;
            $display("T1b FAIL: endpoints round(0)=%0d round(%0d)=%0d (expected 0 / %0d)",
                     cr_near(0), HDST-1, cr_near(HDST-1), HSRC-1);
        end
        for (i = HDST; i < HDST + 40; i = i + 1) step_h(i[11:0]);
        crop_en = 0;
        $display("T1b crop closed form (528->720): %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T1c — blend proof: a period-2 square wave must land STRICTLY
        //       between the two levels on most columns. Nearest-neighbour
        //       duplication scores exactly 0 here.
        // ==============================================================
        send_hs_line(1);
        got = 0;
        for (i = 0; i < fwd_n; i = i + 1)
            if (fwd_map[i] > 20 && fwd_map[i] < 220) got = got + 1;
        $display("T1c blend proof: %0d/%0d columns strictly interpolated (NN would give 0)", got, fwd_n);
        if (got < 600) begin
            errors = errors + 1;
            $display("T1c FAIL: only %0d interpolated columns — disp_hstretch looks like nearest-neighbour", got);
        end
        $display("T1c crop blend proof: %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T1d — sub-720 fill geometries (DVD-FORK FIX): 352->720 (x0=0),
        //       256->720 (Crop+SIF, x0=48), and the <720 predicate widening
        //       (2026-08-24): 480->720 (SVCD, exact 2:3), 544->720 and
        //       704->720 (DVD sub-D1). Forward geometry + closed-form
        //       inverse with the right-edge clamp (cr_near reaches hsrc at
        //       these ratios; both sides clamp hsrc-1).
        // ==============================================================
        for (g = 0; g < 5; g = g + 1) begin
            case (g)
                0: set_geom(352, 720, 0);       // SIF-only fill
                1: set_geom(256, 720, 48);      // Crop + SIF compose
                2: set_geom(480, 720, 0);       // SVCD 2/3-D1 (exact 2:3)
                3: set_geom(544, 720, 0);       // DVD sub-D1
                default: set_geom(704, 720, 0); // DVD sub-D1
            endcase

            send_hs_line(0);
            if (fwd_n !== HDST) begin
                errors = errors + 1;
                $display("T1d FAIL (g%0d): forward resample emitted %0d px (expected exactly %0d)",
                         g, fwd_n, HDST);
            end
            if (fwd_n > 0 && fwd_pos[0] !== ROW_0_COL_0) begin
                errors = errors + 1;
                $display("T1d FAIL (g%0d): first output pos %0d (expected ROW_0_COL_0)", g, fwd_pos[0]);
            end
            if (fwd_n > 0 && fwd_pos[fwd_n-1] !== ROW_X_COL_LAST) begin
                errors = errors + 1;
                $display("T1d FAIL (g%0d): last output pos %0d (expected ROW_X_COL_LAST)", g, fwd_pos[fwd_n-1]);
            end

            crop_en = 1;
            h_pos_in = 12'hFFF; repeat (4) @(negedge clk);
            src = HX0;
            for (i = 0; i < HDST; i = i + 1) begin
                step_h(i[11:0]);
                expv = cr_near(i);
                if (expv > HSRC - 1) expv = HSRC - 1;   // right-edge clamp (matches the fwd b-tap clamp)
                expv = HX0 + expv;
                if (q_x_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 20)
                        $display("T1d FAIL (g%0d): display x=%0d mapped %0d, closed form %0d",
                                 g, i, q_x_out, expv);
                end
                if (q_x_out < src) begin
                    errors = errors + 1;
                    $display("T1d FAIL (g%0d): mapper went backwards at x=%0d (%0d after %0d)",
                             g, i, q_x_out, src);
                end
                src = q_x_out;
            end
            for (i = HDST; i < HDST + 40; i = i + 1) step_h(i[11:0]);
            crop_en = 0;
        end
        $display("T1d sub-720 fill crop inverse (352/256/480/544/704 ->720): %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // restore the T1b geometry so later sections see the classic Crop numbers
        set_geom(528, 720, 96);

        // ==============================================================
        // T2 — Letterbox forward co-sim: disp_vscale output line i carries
        //      tag 3*k_i + r_i (field path)
        // ==============================================================
        vs_line = -1;
        for (j = 0; j < VS_LINES; j = j + 1) begin
            for (i = 0; i < VS_WIDTH; i = i + 1) begin
                @(negedge clk);
                vs_in_wr = 0;
                while (vs_in_af) @(negedge clk);
                vs_in_y   = 3 * j;
                vs_in_pos = (i == 0) ? ((j == 0) ? ROW_0_COL_0 : ROW_X_COL_0) :
                            (i == VS_WIDTH - 1) ? ROW_X_COL_LAST : ROW_X_COL_X;
                vs_in_wr  = 1;
            end
            @(negedge clk) vs_in_wr = 0;
            repeat (30) @(negedge clk);
        end
        repeat (100) @(negedge clk);

        if (vs_line + 1 != (VS_LINES * 3) / 4) begin
            errors = errors + 1;
            $display("T2 FAIL: %0d output lines (expected %0d)", vs_line + 1, (VS_LINES*3)/4);
        end
        for (i = 0; i <= vs_line; i = i + 1) begin
            expv = 3 * lb_k(i) + lb_r(i);
            if (vs_tag[i] !== expv) begin
                errors = errors + 1;
                $display("T2 FAIL: output line %0d tag %0d, closed form %0d", i, vs_tag[i], expv);
            end
        end
        $display("T2 letterbox forward co-sim: %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T3 — Letterbox inverse vs the closed form: two 480i frames
        //      (bars + band + blanking, both fields), then progressive
        // ==============================================================
        crop_en = 0; letterbox_en = 1; interlaced = 1;
        for (f = 0; f < 4; f = f + 1) begin                 // 2 frames x 2 fields
            for (v = (f % 2); v < 525; v = v + 2) begin     // parity walk incl. bars+blank
                step_v(v[11:0]);
                if (v >= VBAR && v < VBAR + VBAND) begin
                    j    = (v - VBAR) >> 1;                 // field line
                    expv = 2 * (lb_k(j) + ((lb_r(j) == 2) ? 1 : 0)) + (v & 1);
                end else expv = 'hFFF;
                if (q_y_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("T3 FAIL (480i f%0d): raster v=%0d mapped %0d expected %0d",
                                 f, v, q_y_out, expv);
                end
            end
        end
        interlaced = 0;
        v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
        for (v = 0; v < 525; v = v + 1) begin
            step_v(v[11:0]);
            if (v >= VBAR && v < VBAR + VBAND)
                expv = lb_k(v - VBAR) + ((lb_r(v - VBAR) == 2) ? 1 : 0);
            else expv = 'hFFF;
            if (q_y_out !== expv[11:0]) begin
                errors = errors + 1;
                if (errors < 60)
                    $display("T3 FAIL (prog): raster v=%0d mapped %0d expected %0d",
                             v, q_y_out, expv);
            end
        end
        $display("T3 letterbox inverse: %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T4 — pass-through (bit-identical when disabled)
        // ==============================================================
        letterbox_en = 0; crop_en = 0;
        for (i = 0; i < 100; i = i + 1) begin
            h_pos_in = $urandom_range(0, 4095);
            v_pos_in = $urandom_range(0, 4095);
            #1;
            if (q_x_out !== h_pos_in || q_y_out !== v_pos_in) begin
                errors = errors + 1;
                $display("T4 FAIL: pass-through x %0d->%0d y %0d->%0d",
                         h_pos_in, q_x_out, v_pos_in, q_y_out);
            end
            @(negedge clk);
        end
        $display("T4 pass-through: %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T5 — spu_decode q_row_base adder vs the mapped line sequences
        // ==============================================================
        for (i = 0; i < 414720; i = i + 1) spu.bmp[i] = gold_px(i);

        // (a) plain progressive raster 0..29 (+1 steps — regression)
        sp_interlaced = 0; sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
        for (j = 0; j < 30; j = j + 1) sp_line("T5 ", j[11:0]);
        // (b) progressive letterbox-mapped walk (+1/+2 steps, skips every 4th line)
        sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
        for (j = 0; j < 60; j = j + 1) begin
            expv = lb_k(j) + ((lb_r(j) == 2) ? 1 : 0);
            sp_line("T5 ", expv[11:0]);
        end
        // (c) plain 480i raster, both fields (+2 steps — regression)
        sp_interlaced = 1;
        for (f = 0; f < 2; f = f + 1) begin
            sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
            for (j = 0; j < 30; j = j + 1) begin
                expv = 2 * j + f;
                sp_line("T5 ", expv[11:0]);
            end
        end
        // (d) 480i letterbox-mapped walk (+2/+4 steps), both fields
        for (f = 0; f < 2; f = f + 1) begin
            sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
            for (j = 0; j < 60; j = j + 1) begin
                expv = 2 * (lb_k(j) + ((lb_r(j) == 2) ? 1 : 0)) + f;
                sp_line("T5 ", expv[11:0]);
            end
        end
        $display("T5 spu_decode row-base adder (mapped walks): %s",
                 (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T6 — SIF vertical 2x inverse (DVD-FORK FIX) vs the behavioral
        //      model of the addrgen mode-2 walk. v_src_max = 239 (NTSC SIF).
        // ==============================================================
        v2x_en = 1; v_src_max = 12'd239;

        // (a) progressive, no letterbox: every raster line maps to
        //     min(floor((v+1)/2), 239) — incl. the clamp rows 480..524
        letterbox_en = 0; crop_en = 0; interlaced = 0;
        v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
        for (v = 0; v < 525; v = v + 1) begin
            step_v(v[11:0]);
            expv = v2x_src(v, 0, 239);
            if (q_y_out !== expv[11:0]) begin
                errors = errors + 1;
                if (errors < 40)
                    $display("T6a FAIL: raster v=%0d mapped %0d expected %0d", v, q_y_out, expv);
            end
        end

        // (b) 480i (the Video Output = Interlaced fields raster), both fields: parity-preserving inverse
        interlaced = 1;
        for (f = 0; f < 2; f = f + 1) begin
            v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
            for (v = f; v < 525; v = v + 2) begin
                step_v(v[11:0]);
                expv = v2x_src(v, 1, 239);
                if (q_y_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("T6b FAIL (f%0d): raster v=%0d mapped %0d expected %0d",
                                 f, v, q_y_out, expv);
                end
            end
        end

        // (c) letterbox + v2x compose (progressive): the letterbox inverse yields a
        //     DOUBLED-space line, the v2x post-map halves it; bars stay 0xFFF
        interlaced = 0; letterbox_en = 1;
        v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
        for (v = 0; v < 525; v = v + 1) begin
            step_v(v[11:0]);
            if (v >= VBAR && v < VBAR + VBAND) begin
                expv = lb_k(v - VBAR) + ((lb_r(v - VBAR) == 2) ? 1 : 0);
                expv = v2x_src(expv, 0, 239);
            end else expv = 'hFFF;
            if (q_y_out !== expv[11:0]) begin
                errors = errors + 1;
                if (errors < 40)
                    $display("T6c FAIL: raster v=%0d mapped %0d expected %0d", v, q_y_out, expv);
            end
        end

        // (d) letterbox + v2x, 480i: doubled-space field walk through both inverses
        interlaced = 1;
        for (f = 0; f < 2; f = f + 1) begin
            v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
            for (v = f; v < 525; v = v + 2) begin
                step_v(v[11:0]);
                if (v >= VBAR && v < VBAR + VBAND) begin
                    j    = (v - VBAR) >> 1;
                    expv = 2 * (lb_k(j) + ((lb_r(j) == 2) ? 1 : 0)) + (v & 1);
                    expv = v2x_src(expv, 1, 239);
                end else expv = 'hFFF;
                if (q_y_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("T6d FAIL (f%0d): raster v=%0d mapped %0d expected %0d",
                                 f, v, q_y_out, expv);
                end
            end
        end
        v2x_en = 0; letterbox_en = 0; interlaced = 0;
        $display("T6 SIF vertical 2x inverse: %s", (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T7 — subtitle-context RAW path (DVD-FORK FIX subtitle sawtooth):
        //      geometry live, enables LOW = exactly what the emu context
        //      gate produces for plain dialogue subtitles.
        // ==============================================================
        v_src_max = 12'd479;

        // (a) the mapper is a wire: every raster line maps to itself,
        //     bar band (>= VBAR+VBAND) included — no 0xFFF sentinel; and
        //     x passes through untouched with crop geometry programmed.
        set_geom(528, 720, 96);          // known crop geometry, crop_en stays 0
        interlaced = 1;
        for (f = 0; f < 2; f = f + 1) begin
            v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
            for (v = f; v < 525; v = v + 2) begin
                step_v(v[11:0]);
                if (q_y_out !== v[11:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("T7a FAIL (f%0d): raw v=%0d mapped to %0d (expected identity)",
                                 f, v, q_y_out);
                end
            end
        end
        for (i = 0; i < 20; i = i + 1) begin
            step_h(i[11:0] * 12'd36);
            if (q_x_out !== i[11:0] * 12'd36) begin
                errors = errors + 1;
                if (errors < 40)
                    $display("T7a FAIL: raw x=%0d mapped to %0d (expected identity)",
                             i * 36, q_x_out);
            end
        end

        // (b) raw 480i field walk through the REAL spu_decode, field top to
        //     line 524 — crosses the letterbox band edge (VBAR+VBAND = 420)
        //     into the bar band; every read must land on bmp[y*STRIDE+x].
        sp_interlaced = 1;
        for (f = 0; f < 2; f = f + 1) begin
            sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
            for (v = f; v < 525; v = v + 2) sp_line("T7b", v[11:0]);
        end
        $display("T7 subtitle-context raw path (bars reachable): %s",
                 (errors != err0) ? "FAIL" : "PASS");
        err0 = errors;

        // ==============================================================
        // T8 — context-toggle semantics
        // ==============================================================
        // (a) mapped field -> raw field -> mapped field, enable toggled only
        //     in the inter-field idle: all three bit-correct (the walkers run
        //     independent of the enables, so frame-top switching is clean and
        //     the mapped walk is exact the instant it is re-selected).
        interlaced = 1;
        for (g = 0; g < 3; g = g + 1) begin
            letterbox_en = (g != 1);             // toggled while v_pos_in idles at 0xFFF
            v_pos_in = 12'hFFF; repeat (4) @(negedge clk);
            for (v = 0; v < 525; v = v + 2) begin
                step_v(v[11:0]);
                if (g == 1) expv = v;            // raw field: identity
                else if (v >= VBAR && v < VBAR + VBAND) begin
                    j    = (v - VBAR) >> 1;      // mapped field: the T3 closed form
                    expv = 2 * (lb_k(j) + ((lb_r(j) == 2) ? 1 : 0)) + (v & 1);
                end else expv = 'hFFF;
                if (q_y_out !== expv[11:0]) begin
                    errors = errors + 1;
                    if (errors < 40)
                        $display("T8a FAIL (field %0d, %s): v=%0d mapped %0d expected %0d",
                                 g, (g == 1) ? "raw" : "mapped", v, q_y_out, expv);
                end
            end
        end
        letterbox_en = 0;

        // (b) a MID-FIELD raw->mapped coordinate jump stales spu_decode's
        //     q_row_base (the walker only accepts {reset,+2,+4} steps), and the
        //     next field top recovers it — the reason the emu context select is
        //     committed on av_refresh_tick, never mid-frame.
        sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
        for (v = 0; v <= 198; v = v + 2) begin   // clean raw walk to line 198
            @(negedge clk) sp_q_y = v[11:0];
            repeat (3) @(negedge clk);
        end
        // display line 200 would be source line 186 under the letterbox map —
        // a -12 jump the walker must reject, leaving the base parked at 198
        got = 0;
        @(negedge clk) sp_q_y = 12'd186;
        repeat (3) @(negedge clk);
        for (i = 200; i < 206; i = i + 1) begin
            @(negedge clk) sp_q_x = i[11:0];
            repeat (2) @(negedge clk);
            if (sp_q_idx !== gold_px(186 * SP_STRIDE + i)) got = got + 1;
        end
        if (got == 0) begin
            errors = errors + 1;
            $display("T8b FAIL: mid-field coordinate jump did NOT stale the row base — the emu frame-top commit would be unnecessary");
        end
        // recovery: the next field top re-arms the walker
        sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
        for (v = 0; v < 30; v = v + 2) sp_line("T8b", v[11:0]);
        $display("T8 context-toggle semantics: %s", (errors != err0) ? "FAIL" : "PASS");

        // ==============================================================
        // T11 — Standard Convert: 1:1 subtitle row offset (dvd/sub_anchor.sv). The raster walk
        //       is untouched (the walker sees q_y); the bitmap row read is q_y + off, for a
        //       positive, a negative and a zero offset, on both fields. The area test uses the
        //       offset row, and crt_ov_map's 0xFFF sentinel never lands inside a box.
        // ==============================================================
        err0 = errors;
        sp_interlaced = 1;
        begin : t11
            integer oi, o, vv;
            integer offs [0:2];
            offs[0] = 96; offs[1] = -60; offs[2] = 0;
            for (oi = 0; oi < 3; oi = oi + 1) begin
                o = offs[oi];
                sp_off = o; sp_q_y = 12'hFFF; repeat (6) @(negedge clk);
                for (vv = 100; vv < 130; vv = vv + 2) begin    // top field: walker re-arms at 0
                    if (vv == 100) begin sp_q_y = 12'd0; repeat (3) @(negedge clk);
                        begin : walk_t integer w; for (w = 2; w < 100; w = w + 2) begin @(negedge clk) sp_q_y = w; repeat (2) @(negedge clk); end end
                    end
                    sp_line_off(vv[11:0], o);
                end
                sp_q_y = 12'hFFF; repeat (6) @(negedge clk);
                sp_q_y = 12'd1; repeat (3) @(negedge clk);       // bottom field re-arms at 1
                for (vv = 3; vv < 101; vv = vv + 2) begin @(negedge clk) sp_q_y = vv; repeat (2) @(negedge clk); end
                for (vv = 101; vv < 121; vv = vv + 2) sp_line_off(vv[11:0], o);
            end
            // area test on the offset row, and the sentinel: box rows 150..170
            spu.c_sy = 12'd150; spu.c_ey = 12'd170;
            sp_off = 12'sd96;
            @(negedge clk) sp_q_y = 12'd60; #1;
            if (spu.in_y !== 1'b1) begin errors = errors + 1; $display("T11 FAIL: row 60 + 96 = 156 is in box 150..170 but in_y=%b", spu.in_y); end
            @(negedge clk) sp_q_y = 12'd156; #1;
            if (spu.in_y !== 1'b0) begin errors = errors + 1; $display("T11 FAIL: raw row 156 is offset to 252, outside the box, but in_y=%b", spu.in_y); end
            sp_off = 12'sd160;                                  // 0xFFF + 160 wraps to 159: in the box
            @(negedge clk) sp_q_y = 12'hFFF; #1;
            if (spu.in_y !== 1'b0) begin errors = errors + 1; $display("T11 FAIL: the 0xFFF sentinel was offset into a box (in_y=%b)", spu.in_y); end
            sp_off = 12'sd0; sp_q_y = 12'hFFF; repeat (4) @(negedge clk);
        end
        $display("T11 subtitle row offset: %s", (errors != err0) ? "FAIL" : "PASS");

        // ==============================================================
        // T10 — Standard Convert: forward disp_vscale vs inverse crt_ov_map, 5/6 and 5/8
        // ==============================================================
        err0 = errors;
        r10 = 2'd1; bar10 = 12'd0;  band10 = 12'd480; i10 = 1'b1;
        t10_scan(ROW_0_COL_0, 120, 0); t10_check("5/6 top",    0, 0, 100);
        t10_scan(ROW_1_COL_0, 120, 0); t10_check("5/6 bottom", 1, 0, 100);
        i10 = 1'b0;
        t10_scan(ROW_0_COL_0, 240, 1); t10_check("5/6 frame",  0, 1, 200);
        r10 = 2'd2; bar10 = 12'd60; band10 = 12'd360; i10 = 1'b1;
        t10_scan(ROW_0_COL_0, 160, 0); t10_check("5/8 top",    0, 0, 100);
        t10_scan(ROW_1_COL_0, 160, 0); t10_check("5/8 bottom", 1, 0, 100);
        i10 = 1'b0;
        t10_scan(ROW_0_COL_0, 240, 1); t10_check("5/8 frame",  0, 1, 150);
        r10 = 2'd0; bar10 = 12'd60; band10 = 12'd360; i10 = 1'b1;
        t10_scan(ROW_0_COL_0, 120, 0); t10_check("3/4 top",    0, 0, 90);
        t10_scan(ROW_1_COL_0, 120, 0); t10_check("3/4 bottom", 1, 0, 90);
        $display("T10 conversion ratios forward/inverse co-sim: %s", (errors != err0) ? "FAIL" : "PASS");

        // ==============================================================
        // T12 — main's module shadowed T1..T10 (legacy geometry throughout)
        // ==============================================================
        t12_on = 1'b0;
        if (t12_err) errors = errors + t12_err;
        $display("T12 legacy geometry equals main's crt_ov_map every cycle: %s", t12_err ? "FAIL" : "PASS");

        // ==============================================================
        // T13 — overscan: the real scalers against the inverse
        // ==============================================================
        err0 = errors;
        // vertical: (N, D) pairs, frame and both fields (8-bit tags: partial scans)
        t11_pair("ovs Fit 5%",   480, 456, 12, 240, 1);
        t11_pair("ovs Fit 5%f",  480, 456, 12, 120, 0);
        t11_pair("ovs Fit 7.5",  480, 444, 18, 120, 0);
        t11_pair("ovs LB 2.5%",  480, 352, 64, 240, 1);
        t11_pair("ovs LB 2.5f",  480, 352, 64, 120, 0);
        t11_pair("ovs LB 7.5f",  480, 334, 72, 120, 0);
        t11_pair("ovs SC LB 5",  576, 342, 68, 240, 1);
        t11_pair("ovs SC Fit5",  576, 456, 12, 120, 0);
        t11_pair("ovs odd pair", 517, 259, 10, 240, 1);
        p10_on = 1'b0;
        // horizontal: downscale / upscale with a border (8-bit tags: hsrc <= 256)
        t11_h(240, 256, 234, 11, 0);     // a downscale, border both sides
        t11_h(240, 256, 234,  0, 0);     //   all of it on the right
        t11_h(240, 256, 234, 22, 0);     //   all of it on the left
        // a raw disc's overlay plane is 704 wide (emu.sv ov_src_mb): over the filled raster; over an
        // SVCD's and a VCD's own window on Progressive; and it is one to one over a 704 still
        t704(720); t704(480); t704(352); t704(704);
        t11_h(200, 256, 120, 60, 0);     // near 2:1: the walk advances 2
        t11_h(128, 256, 234,  9, 0);     // an upscale with a border (Crop / SIF + overscan)
        t11_h(176, 256, 234, 11, 40);    // Crop + overscan: the window origin is kept
        // raw context: the unmapped query follows the H position
        crop_en = 0; raw_dx_tb = -12'sd6;
        for (i = 0; i < 40; i = i + 1) begin
            step_h(i[11:0] + 12'd100);
            if (q_x_out !== i[11:0] + 12'd106) begin
                errors = errors + 1;
                $display("T13 FAIL raw_dx: x=%0d gave %0d, want %0d", i + 100, q_x_out, i + 106);
            end
        end
        raw_dx_tb = 12'sd0;
        $display("T13 overscan forward/inverse co-sim: %s", (errors != err0) ? "FAIL" : "PASS");

        if (errors) begin $display("crt_ov_map_tb: FAIL (%0d errors)", errors); $fatal(1); end
        $display("crt_ov_map_tb: ALL TESTS PASS");
        $finish;
    end

    initial begin
        #8_000_000;
        $display("crt_ov_map_tb: TIMEOUT"); $finish;
    end

endmodule
/* not truncated */
