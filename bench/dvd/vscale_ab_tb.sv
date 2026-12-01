// vscale_ab_tb.sv -- dvd/disp_vscale.sv, the (N, D) rewrite (docs/overscan.md).
//
//   [ab]     random scans on the legacy pairs ((4,3,0) / (6,5,1) / (8,5,1) for the old ratios
//            0/1/2): Letterbox on and off, frame and field (top and bottom) scans, pause-still
//            HALF slots, random back-pressure. Every cycle's out_wr, pixel and in_almost_full
//            equal main's frozen module (bench/dvd/ref/disp_vscale_ref.sv).
//   [count]  overscan pairs: a frame scan of N lines gives D lines, a field of N/2 gives D/2
//   [pos]    line 0 carries the scan's frame-top code, a frame's line 1 ROW_1_COL_0, the rest
//            ROW_X_COL_0, and every line ends in ROW_X_COL_LAST
//   [val]    output line i = blend8(src[k], src[k+1], f) for U = phase + i*2N (units of
//            1/(2D) line): k = U / 2D, r = U % 2D, f = floor((256r + D) / 2D) clamped to
//            127 when r < D and 255 otherwise; phase = N-D on a bottom field (vs_bot)
//   [late]   the sticky f_late / q_ovf flags stay 0
`timescale 1ns/1ps
`default_nettype none

module vscale_ab_tb;

`include "resample_codes.v"

reg clk = 1'b0, rst = 1'b0;
always #5 clk = ~clk;

reg         vs_en;  reg [1:0] ratio;
reg  [10:0] pn, pd;  reg pb;
reg         use_pair;                 // 1: drive (pn,pd,pb) directly; 0: from `ratio`
wire [10:0] n_in = use_pair ? pn : (ratio == 2'd1) ? 11'd6 : (ratio == 2'd2) ? 11'd8 : 11'd4;
wire [10:0] d_in = use_pair ? pd : ((ratio == 2'd1) || (ratio == 2'd2)) ? 11'd5 : 11'd3;
wire        b_in = use_pair ? pb : ((ratio == 2'd1) || (ratio == 2'd2));
reg         scan_start = 1'b0, scan_half = 1'b0;
reg  [7:0]  in_y, in_u, in_v, in_o;  reg [2:0] in_pos;  reg in_wr = 1'b0;
reg         oaf = 1'b0;
wire        in_af, r_in_af, out_wr, r_out_wr, f_late, q_ovf;
wire [7:0]  oy, ou, ov, oo, ry, ru, rv, ro;
wire [2:0]  op, rp;

disp_vscale dut (
    .clk(clk), .clk_en(1'b1), .rst(rst), .vscale_en(vs_en),
    .vs_num(n_in), .vs_den(d_in), .vs_bot(b_in),
    .scan_start(scan_start), .scan_half(scan_half),
    .in_y(in_y), .in_u(in_u), .in_v(in_v), .in_osd(in_o), .in_pos(in_pos), .in_wr(in_wr),
    .in_almost_full(in_af),
    .out_y(oy), .out_u(ou), .out_v(ov), .out_osd(oo), .out_pos(op), .out_wr(out_wr),
    .out_almost_full(oaf), .f_late(f_late), .q_ovf(q_ovf));

disp_vscale_ref ref_ (
    .clk(clk), .clk_en(1'b1), .rst(rst), .vscale_en(vs_en), .vscale_ratio(ratio),
    .scan_start(scan_start), .scan_half(scan_half),
    .in_y(in_y), .in_u(in_u), .in_v(in_v), .in_osd(in_o), .in_pos(in_pos), .in_wr(in_wr),
    .in_almost_full(r_in_af),
    .out_y(ry), .out_u(ru), .out_v(rv), .out_osd(ro), .out_pos(rp), .out_wr(r_out_wr),
    .out_almost_full(oaf));

integer f_ab = 0, f_count = 0, f_pos = 0, f_val = 0, f_late_n = 0;
reg ab_on = 1'b0;
always @(posedge clk) if (ab_on) begin
    if ((in_af !== r_in_af) || (out_wr !== r_out_wr) ||
        (out_wr && ({oy, ou, ov, oo, op} !== {ry, ru, rv, ro, rp}))) begin
        if (f_ab < 4) $display("FAIL [ab] t=%0t en=%0d ratio=%0d: wr %0d/%0d af %0d/%0d pix %h/%h",
            $time, vs_en, ratio, out_wr, r_out_wr, in_af, r_in_af,
            {oy, ou, ov, oo, op}, {ry, ru, rv, ro, rp});
        f_ab = f_ab + 1;
    end
end

integer seed = 7;
reg noise = 1'b1;
always @(posedge clk) oaf <= noise ? ($random(seed) % 4 == 0) : 1'b0;

localparam W = 40;
reg [7:0] SY [0:1151][0:W-1];
reg [7:0] SU [0:1151][0:W-1];
reg [7:0] SV [0:1151][0:W-1];
reg [7:0] SO [0:1151][0:W-1];

// send one scan of H lines: frame (ROW_0, ROW_1, ROW_X...) or field (ROW_0 or ROW_1, ROW_X...)
task send_scan(input integer H, input integer frame, input integer bottom, input integer half);
    integer l, x;
    begin
        @(negedge clk); scan_start = 1'b1; scan_half = half; @(negedge clk); scan_start = 1'b0;
        for (l = 0; l < H; l = l + 1)
            for (x = 0; x < W; x = x + 1) begin
                @(negedge clk);
                while (in_af || ($random(seed) % 6 == 0)) begin in_wr = 1'b0; @(negedge clk); end
                in_y = SY[l][x]; in_u = SU[l][x]; in_v = SV[l][x]; in_o = SO[l][x];
                in_pos = (x == W - 1) ? ROW_X_COL_LAST : (x != 0) ? ROW_X_COL_X
                       : (l == 0) ? ((frame || !bottom) ? ROW_0_COL_0 : ROW_1_COL_0)
                       : (l == 1 && frame) ? ROW_1_COL_0 : ROW_X_COL_0;
                in_wr = 1'b1;
            end
        @(negedge clk); in_wr = 1'b0;
    end
endtask

task fill;
    integer l, x;
    for (l = 0; l < 1152; l = l + 1)
        for (x = 0; x < W; x = x + 1) begin
            SY[l][x] = $random(seed); SU[l][x] = $random(seed);
            SV[l][x] = $random(seed); SO[l][x] = $random(seed);
        end
endtask

// ---------------------------------------------------------------- output capture
integer oline, ocol;
reg [7:0] OY [0:1151][0:W-1];
reg [7:0] OU [0:1151][0:W-1];
reg [7:0] OV [0:1151][0:W-1];
reg [7:0] OO [0:1151][0:W-1];
reg [2:0] OP0 [0:1151];
reg       cap_on = 1'b0;
always @(posedge clk) if (cap_on && out_wr) begin
    if (oline < 1152 && ocol < W) begin
        OY[oline][ocol] = oy; OU[oline][ocol] = ou; OV[oline][ocol] = ov; OO[oline][ocol] = oo;
        if (ocol == 0) OP0[oline] = op;
    end
    if (op === ROW_X_COL_LAST) begin
        if (ocol != W - 1) begin
            if (f_pos < 4) $display("FAIL [pos] line %0d ended at column %0d", oline, ocol);
            f_pos = f_pos + 1;
        end
        oline = oline + 1; ocol = 0;
    end else begin
        if (ocol != 0 && op !== ROW_X_COL_X) begin
            if (f_pos < 4) $display("FAIL [pos] line %0d column %0d code %0d", oline, ocol, op);
            f_pos = f_pos + 1;
        end
        ocol = ocol + 1;
    end
end

task drain;
    begin repeat (3000) @(posedge clk); end
endtask

function automatic [7:0] blend8(input [7:0] a, input [7:0] b, input integer f);
    integer d, p;
    begin
        d = b - a; p = d * f + 128;
        blend8 = a + (p >>> 8);
    end
endfunction

// one overscan scan: H source lines through the pair (N, D), golden-checked
task ovs_scan(input integer N, input integer D, input integer H, input integer frame,
              input integer bottom, input integer want);
    integer i, U, k, r, fw, x, ph, nexp, bad;
    begin
        use_pair = 1'b1; pn = N; pd = D; pb = 1'b1; vs_en = 1'b1;
        fill;
        oline = 0; ocol = 0; cap_on = 1'b1;
        send_scan(H, frame, bottom, 0);
        drain;
        cap_on = 1'b0;
        ph = (!frame && bottom) ? (N - D) : 0;
        nexp = 0;
        for (i = 0; i < 1152; i = i + 1) begin
            U = ph + i * 2 * N; k = U / (2 * D);
            if (k + 1 <= H - 1) nexp = nexp + 1;
        end
        if (oline != nexp || oline != want) begin
            if (f_count < 6) $display("FAIL [count] N=%0d D=%0d H=%0d frame=%0d bot=%0d: %0d lines, model %0d, want %0d",
                                      N, D, H, frame, bottom, oline, nexp, want);
            f_count = f_count + 1;
        end
        bad = 0;
        for (i = 0; i < oline && i < nexp; i = i + 1) begin
            U = ph + i * 2 * N; k = U / (2 * D); r = U % (2 * D);
            fw = (256 * r + D) / (2 * D);
            if (r < D && fw > 127) fw = 127;
            if (fw > 255) fw = 255;
            if (OP0[i] !== ((i == 0) ? ((frame || !bottom) ? ROW_0_COL_0 : ROW_1_COL_0)
                          : (i == 1 && frame) ? ROW_1_COL_0 : ROW_X_COL_0)) begin
                if (f_pos < 4) $display("FAIL [pos] N=%0d D=%0d line %0d code %0d", N, D, i, OP0[i]);
                f_pos = f_pos + 1;
            end
            for (x = 0; x < W; x = x + 1)
                if (OY[i][x] !== blend8(SY[k][x], SY[k+1][x], fw) ||
                    OU[i][x] !== blend8(SU[k][x], SU[k+1][x], fw) ||
                    OV[i][x] !== blend8(SV[k][x], SV[k+1][x], fw) ||
                    OO[i][x] !== blend8(SO[k][x], SO[k+1][x], fw)) bad = bad + 1;
            if (bad && f_val < 4) begin
                $display("FAIL [val] N=%0d D=%0d frame=%0d bot=%0d line %0d (k=%0d r=%0d f=%0d)",
                         N, D, frame, bottom, i, k, r, fw);
                f_val = f_val + 1; bad = 0;
            end
        end
    end
endtask

integer s, fr, bt, hf;
initial begin
    vs_en = 0; ratio = 0; use_pair = 0; pn = 4; pd = 3; pb = 0;
    in_y = 0; in_u = 0; in_v = 0; in_o = 0; in_pos = ROW_X_COL_X;
    fill;
    repeat (4) @(posedge clk); rst = 1'b1; repeat (4) @(posedge clk);

    // ---- [ab]: random legacy scans, cycle-exact against main's module
    ab_on = 1'b1;
    for (s = 0; s < 120; s = s + 1) begin
        vs_en = ($random(seed) % 3 != 0);
        ratio = $unsigned($random(seed)) % 3;
        fr = $random(seed) & 1; bt = $random(seed) & 1; hf = (($random(seed) % 4) == 0);
        send_scan(24 + ($unsigned($random(seed)) % 3) * 8, fr, bt, hf);
        if (($random(seed) % 5) == 0) drain;
    end
    drain;
    ab_on = 1'b0;

    // ---- overscan pairs, golden-checked (one scan at a time, fully drained)
    ovs_scan(480, 468, 480, 1, 0, 468);     // NTSC Fit, 2.5 %
    ovs_scan(480, 456, 480, 1, 0, 456);     //   5 %
    ovs_scan(480, 444, 480, 1, 0, 444);     //   7.5 %
    ovs_scan(480, 468, 240, 0, 0, 234);     // the field path, top
    ovs_scan(480, 468, 240, 0, 1, 234);     //   bottom: phase (N-D)/(2D)
    ovs_scan(480, 444, 240, 0, 1, 222);
    ovs_scan(480, 352, 480, 1, 0, 352);     // Letterbox + 2.5 %
    ovs_scan(480, 334, 240, 0, 1, 167);     // Letterbox + 7.5 %, field
    ovs_scan(576, 342, 576, 1, 0, 342);     // Standard Convert, Letterbox + 5 %
    ovs_scan(576, 456, 288, 0, 1, 228);     // Standard Convert, Fit + 5 %, field
    ovs_scan(576, 560, 576, 1, 0, 560);     // PAL Fit + 2.5 %
    ovs_scan(576, 400, 288, 0, 0, 200);     // PAL Letterbox + 7.5 %
    ovs_scan(240, 234, 240, 1, 0, 234);     // 240p
    // (517, 259): gcd(N-D, D) = 1 and D odd, so the walk reaches r = D-1 = 258, where
    // floor((256r + D)/2D) = 128 and only the r < D clamp keeps f below 128 (the
    // crt_ov_map contract f >= 128 <=> r >= D). No real geometry gets this close.
    ovs_scan(517, 259, 517, 1, 0, 259);
    noise = 1'b0;
    ovs_scan(480, 456, 480, 1, 0, 456);     // and with no back-pressure

    if (f_late !== 1'b0 || q_ovf !== 1'b0) begin
        $display("FAIL [late] f_late=%0d q_ovf=%0d", f_late, q_ovf); f_late_n = 1;
    end
    if (f_ab)     $display("FAIL [ab] %0d", f_ab);
    if (f_count)  $display("FAIL [count] %0d", f_count);
    if (f_pos)    $display("FAIL [pos] %0d", f_pos);
    if (f_val)    $display("FAIL [val] %0d", f_val);
    if (f_ab | f_count | f_pos | f_val | f_late_n) $fatal(1);
    $display("PASS vscale_ab_tb: legacy cycle-exact, overscan pairs exact");
    $finish;
end

endmodule

`default_nettype wire
