// hstretch_tb.sv -- dvd/disp_hstretch.sv: the overscan rewrite (docs/overscan.md).
//
//   [ab]    legacy geometries (hpad_l = 0, hcon = hdst): every cycle's outputs and
//           in_almost_full equal main's frozen module (bench/dvd/ref/disp_hstretch_ref.sv),
//           under random back-pressure, including the pass-through
//   [len]   every line is exactly hdst outputs, ended by ROW_X_COL_LAST
//   [pos]   output 0 carries the line's COL_0 code, the middle ROW_X_COL_X
//   [pad]   outputs outside [hpad_l, hpad_l + hcon) are Y16/U128/V128/osd 0
//   [val]   content output j equals the exact walk: P = floor(256*cj*hsrc/hcon),
//           k = P>>8, f = P&255, out = a + (((b-a)*f + 128) >>> 8), osd nearest, b clamped
//   [flow]  every line comes out (no wedge, no lost line)
`timescale 1ns/1ps
`default_nettype none

module hstretch_tb;

`include "resample_codes.v"

reg clk = 1'b0, rst = 1'b0, clk_en = 1'b1;
always #5 clk = ~clk;

reg         hcrop_en;
reg  [11:0] hsrc, hdst, hcon, hpadl;
reg  [7:0]  in_y, in_u, in_v, in_o;
reg  [2:0]  in_pos;
reg         in_wr;
reg         oaf;
wire        in_af, out_wr, r_in_af, r_out_wr;
wire [7:0]  oy, ou, ov, oo, ry, ru, rv, ro;
wire [2:0]  op, rp;

disp_hstretch dut (
    .clk(clk), .clk_en(clk_en), .rst(rst), .hcrop_en(hcrop_en),
    .hsrc_width(hsrc), .hdst_width(hdst), .hcon_width(hcon), .hpad_l(hpadl),
    .in_y(in_y), .in_u(in_u), .in_v(in_v), .in_osd(in_o), .in_pos(in_pos), .in_wr(in_wr),
    .in_almost_full(in_af),
    .out_y(oy), .out_u(ou), .out_v(ov), .out_osd(oo), .out_pos(op), .out_wr(out_wr),
    .out_almost_full(oaf));

reg ref_en = 1'b0;   // the oracle only runs on legacy geometries
disp_hstretch_ref ref_ (
    .clk(clk), .clk_en(clk_en), .rst(rst), .hcrop_en(hcrop_en & ref_en),
    .hsrc_width(hsrc), .hdst_width(hdst),
    .in_y(in_y), .in_u(in_u), .in_v(in_v), .in_osd(in_o), .in_pos(in_pos), .in_wr(in_wr),
    .in_almost_full(r_in_af),
    .out_y(ry), .out_u(ru), .out_v(rv), .out_osd(ro), .out_pos(rp), .out_wr(r_out_wr),
    .out_almost_full(oaf));

integer f_ab = 0, f_len = 0, f_pos = 0, f_pad = 0, f_val = 0, f_flow = 0;
reg     ab_on = 1'b0;

// ---------------------------------------------------------------- [ab] every cycle
always @(posedge clk) if (ab_on) begin
    if ((in_af !== r_in_af) || (out_wr !== r_out_wr) ||
        (out_wr && ({oy, ou, ov, oo, op} !== {ry, ru, rv, ro, rp}))) begin
        if (f_ab < 4) $display("FAIL [ab] t=%0t hsrc=%0d hdst=%0d en=%0d: wr %0d/%0d af %0d/%0d pix %h/%h",
            $time, hsrc, hdst, hcrop_en, out_wr, r_out_wr, in_af, r_in_af,
            {oy, ou, ov, oo, op}, {ry, ru, rv, ro, rp});
        f_ab = f_ab + 1;
    end
end

// ---------------------------------------------------------------- the source
localparam NL = 6;                 // lines per geometry
reg [7:0] SY [0:NL-1][0:4095];
reg [7:0] SU [0:NL-1][0:4095];
reg [7:0] SV [0:NL-1][0:4095];
reg [7:0] SO [0:NL-1][0:4095];
integer src_line, src_x, src_go;
integer seed = 1;

// A write is taken on an edge where in_wr & clk_en (the module's fifo wr_en); the source
// holds a pixel until then, and only then moves to the next one.
reg  [11:0] nx_x;  integer nx_line;
always @(posedge clk) begin
    if (in_wr && clk_en) begin
        in_wr <= 1'b0;
        if (src_x == hsrc - 1) begin src_x = 0; src_line = src_line + 1; end
        else src_x = src_x + 1;
    end
    if (src_go && src_line < NL && !(in_wr && !clk_en) && !in_af && ($random(seed) % 8 != 0)) begin
        in_y <= SY[src_line][src_x]; in_u <= SU[src_line][src_x];
        in_v <= SV[src_line][src_x]; in_o <= SO[src_line][src_x];
        in_pos <= (src_x == 0) ? ((src_line == 0) ? ROW_0_COL_0 : ROW_X_COL_0)
                : (src_x == hsrc - 1) ? ROW_X_COL_LAST : ROW_X_COL_X;
        in_wr <= 1'b1;
    end
end

// back-pressure noise. clk_en stays 1: mpeg2video ties it so (rtl/mpeg2/mpeg2video.v), and
// neither this module nor main's honours a low clk_en on its fifo read side.
reg noise = 1'b1;
always @(posedge clk) oaf <= noise ? ($random(seed) % 5 == 0) : 1'b0;

// ---------------------------------------------------------------- the checker
integer out_line, out_j;
integer cj, P, k, f, a, b, e, ex;
reg     chk_on = 1'b0;

always @(posedge clk) if (chk_on && out_wr && clk_en) begin
    if (out_line >= NL) begin
        if (f_flow < 3) $display("FAIL [flow] an extra output line");
        f_flow = f_flow + 1;
    end else begin
        // position codes
        if (out_j == hdst - 1) begin
            if (op !== ROW_X_COL_LAST) begin
                if (f_len < 4) $display("FAIL [len] line %0d: output %0d is not COL_LAST", out_line, out_j);
                f_len = f_len + 1;
            end
        end else if (op === ROW_X_COL_LAST) begin
            if (f_len < 4) $display("FAIL [len] line %0d ended at %0d, want %0d", out_line, out_j + 1, hdst);
            f_len = f_len + 1;
        end else if (out_j == 0) begin
            if (op !== ((out_line == 0) ? ROW_0_COL_0 : ROW_X_COL_0)) begin
                if (f_pos < 4) $display("FAIL [pos] line %0d: output 0 code %0d", out_line, op);
                f_pos = f_pos + 1;
            end
        end else if (op !== ROW_X_COL_X) begin
            if (f_pos < 4) $display("FAIL [pos] line %0d j %0d: code %0d", out_line, out_j, op);
            f_pos = f_pos + 1;
        end
        // pixel
        if (out_j < hpadl || out_j >= hpadl + hcon) begin
            if ({oy, ou, ov, oo} !== {8'd16, 8'd128, 8'd128, 8'd0}) begin
                if (f_pad < 4) $display("FAIL [pad] line %0d j %0d: %h", out_line, out_j, {oy, ou, ov, oo});
                f_pad = f_pad + 1;
            end
        end else begin
            cj = out_j - hpadl;
            P  = (256 * cj * hsrc) / hcon;
            k  = P >>> 8; f = P & 255;
            if (k > hsrc - 1) k = hsrc - 1;
            b  = (k + 1 > hsrc - 1) ? k : k + 1;
            ex = 0;
            e = SY[out_line][k] + ((((SY[out_line][b] - SY[out_line][k]) * f) + 128) >>> 8);
            if (oy !== e[7:0]) ex = 1;
            e = SU[out_line][k] + ((((SU[out_line][b] - SU[out_line][k]) * f) + 128) >>> 8);
            if (ou !== e[7:0]) ex = 1;
            e = SV[out_line][k] + ((((SV[out_line][b] - SV[out_line][k]) * f) + 128) >>> 8);
            if (ov !== e[7:0]) ex = 1;
            if (oo !== ((f >= 128) ? SO[out_line][b] : SO[out_line][k])) ex = 1;
            if (ex) begin
                if (f_val < 4) $display("FAIL [val] %0d/%0d/%0d/%0d line %0d j %0d (k=%0d f=%0d): got %h", hsrc, hcon, hpadl, hdst,
                                        out_line, out_j, k, f, {oy, ou, ov, oo});
                f_val = f_val + 1;
            end
        end
        if (out_j == hdst - 1 || op === ROW_X_COL_LAST) begin
            out_j = 0; out_line = out_line + 1;
        end else out_j = out_j + 1;
    end
end

// ---------------------------------------------------------------- runs
task fill;
    integer l, x;
    begin
        for (l = 0; l < NL; l = l + 1)
            for (x = 0; x < 4096; x = x + 1) begin
                SY[l][x] = $random(seed); SU[l][x] = $random(seed);
                SV[l][x] = $random(seed); SO[l][x] = $random(seed);
            end
    end
endtask

task geometry(input integer s, input integer d, input integer c, input integer p,
              input integer en, input integer legacy);
    integer t;
    begin
        @(negedge clk);
        src_go = 0; chk_on = 1'b0; ab_on = 1'b0;
        rst = 1'b0; repeat (3) @(posedge clk);
        hsrc = s; hdst = d; hcon = c; hpadl = p; hcrop_en = en;
        fill;
        src_line = 0; src_x = 0; out_line = 0; out_j = 0;
        @(negedge clk); rst = 1'b1;
        ab_on = legacy; ref_en = legacy;
        chk_on = en && !legacy;
        repeat (40) @(posedge clk);                 // the divider settles
        src_go = 1;
        t = 0;
        while ((chk_on ? out_line < NL : src_line < NL) && t < 200000) begin
            @(posedge clk); t = t + 1;
        end
        repeat (300) @(posedge clk);                // drain (the [ab] arm keeps comparing)
        if (chk_on && out_line < NL) begin
            $display("FAIL [flow] hsrc=%0d hcon=%0d padl=%0d hdst=%0d: %0d of %0d lines out",
                     s, c, p, d, out_line, NL);
            f_flow = f_flow + 1;
        end
    end
endtask

initial begin
    hcrop_en = 0; hsrc = 528; hdst = 720; hcon = 720; hpadl = 0; src_go = 0;
    in_y = 0; in_u = 0; in_v = 0; in_o = 0; in_pos = 0; in_wr = 0; oaf = 0;
    // legacy: cycle-exact against main's module
    geometry(528, 720, 720, 0, 1, 1);
    geometry(352, 720, 720, 0, 1, 1);
    geometry(256, 720, 720, 0, 1, 1);
    geometry(128, 192, 192, 0, 1, 1);
    geometry(512, 704, 704, 0, 1, 1);
    geometry(700, 720, 720, 0, 1, 1);
    geometry(720, 720, 720, 0, 1, 1);               // degenerate: hsrc == hdst
    geometry(528, 720, 720, 0, 0, 1);               // pass-through
    // overscan: down- and up-scale with a border, scored against the exact walk
    geometry(720, 720, 702,  9, 1, 0);
    geometry(720, 720, 684, 18, 1, 0);
    geometry(720, 720, 666, 27, 1, 0);
    geometry(720, 720, 666,  0, 1, 0);              // all the border on the right
    geometry(720, 720, 666, 54, 1, 0);              // all the border on the left
    geometry(704, 704, 686,  9, 1, 0);
    geometry(528, 720, 684, 18, 1, 0);              // Crop + overscan: still an upscale
    geometry(352, 720, 702,  9, 1, 0);              // SIF fill + overscan
    geometry(720, 720, 361, 100, 1, 0);             // near the 2:1 limit: advances of 2
    geometry(528, 720, 720,  0, 1, 0);              // a legacy upscale through the checker too
    noise = 1'b0;
    geometry(720, 720, 666, 27, 1, 0);              // and with no back-pressure at all
    geometry(720, 720, 361, 100, 1, 0);

    if (f_ab)   $display("FAIL [ab] %0d", f_ab);
    if (f_len)  $display("FAIL [len] %0d", f_len);
    if (f_pos)  $display("FAIL [pos] %0d", f_pos);
    if (f_pad)  $display("FAIL [pad] %0d", f_pad);
    if (f_val)  $display("FAIL [val] %0d", f_val);
    if (f_flow) $display("FAIL [flow] %0d", f_flow);
    if (f_ab | f_len | f_pos | f_pad | f_val | f_flow) $fatal(1);
    $display("PASS hstretch_tb: legacy cycle-exact, overscan exact");
    $finish;
end

endmodule

`default_nettype wire
