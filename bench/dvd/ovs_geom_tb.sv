// ovs_geom_tb.sv -- the overscan geometry (dvd/ovs_geom.sv) against its golden model
// (tools/ovs_geom.py), plus the invariants the consumers rely on. docs/overscan.md §3.
//
// Arms (each scored independently; a mutation in run_ovs_geom.sh --red must fail exactly
// its own):
//   [geom]    every output !== the model, on the normal vectors (category 0)
//   [bad]     the guard vectors (category 1) come out bad with ok = 0
//   [even]    interlaced and ok: top, voff, dlines, hpic all even (mixer field parity)
//   [border]  ok: the picture, and its content band, stay inside the raster and the border
//   [aspect]  ok, equal H/V levels: |P_v*W - P_h*H| <= H/2 (aspect kept within half a pixel)
//   [torn]    no output ever changes in a cycle where `gen` does not flip
//   [restart] inputs changed mid-computation: the final outputs are what the NEW inputs
//             give on their own
//
// +vec=<file>  the vector file (python3 tools/ovs_geom.py --vectors <file>)
`timescale 1ns/1ps
`default_nettype none

module ovs_geom_tb;

reg clk = 1'b0, rst_n = 1'b0;
always #5 clk = ~clk;

reg  [3:0]  lvl, lvh;  reg [3:0] hp, vp;  reg il;
reg  [11:0] w, h, c, n;
wire        gen, ok, bad, busy, ok_h, ok_v;
wire [11:0] hcon, hpad_tot, hpad_l, top, hpic, dlines, voff, nlines;
wire signed [11:0] raw_dx;
wire [15:0] rcp_pic, rcp_con;

ovs_geom dut (
    .clk(clk), .rst_n(rst_n), .lvl(lvl), .lvl_h(lvh), .hpos_c(hp), .vpos_c(vp), .il(il),
    .w(w), .h(h), .c_band(c), .n_src(n),
    .gen(gen), .ok(ok), .ok_h(ok_h), .ok_v(ok_v), .bad(bad), .hcon(hcon), .hpad_tot(hpad_tot), .hpad_l(hpad_l),
    .top(top), .hpic(hpic), .dlines(dlines), .voff(voff), .nlines(nlines),
    .raw_dx(raw_dx), .rcp_pic(rcp_pic), .rcp_con(rcp_con), .busy(busy)
);

localparam MAXV = 40960;
reg [15:0] V [0:MAXV-1][0:24];
reg [165:0] M [0:MAXV-1];      // what the DUT itself committed for each vector (sweep)
integer nv;

integer f_geom = 0, f_bad = 0, f_even = 0, f_border = 0, f_aspect = 0, f_torn = 0,
        f_restart = 0;

// ------------------------------------------------------------------ [torn] monitor
wire [165:0] outs = {ok, bad, hcon, hpad_tot, hpad_l, top, hpic, dlines, voff, nlines,
                     raw_dx, rcp_pic, rcp_con, ok_h, ok_v, 8'd0};
reg  [165:0] outs_q;  reg gen_q;  reg mon_on = 1'b0;
always @(posedge clk) begin
    if (mon_on && outs !== outs_q && gen === gen_q) begin
        if (f_torn < 3) $display("FAIL [torn] outputs changed without a commit at %0t", $time);
        f_torn = f_torn + 1;
    end
    outs_q <= outs; gen_q <= gen;
end

task apply(input integer i);
    begin
        lvl = V[i][1][3:0]; hp = V[i][2][3:0]; vp = V[i][3][3:0]; il = V[i][4][0]; lvh = V[i][24][3:0];
        w = V[i][5][11:0]; h = V[i][6][11:0]; c = V[i][7][11:0]; n = V[i][8][11:0];
    end
endtask

task settle;
    integer t;
    begin
        repeat (3) @(posedge clk);
        t = 0;
        while (busy && t < 2000) begin @(posedge clk); t = t + 1; end
        if (busy) begin $display("FAIL [geom] hang"); f_geom = f_geom + 1; end
        @(posedge clk); #1;
    end
endtask

// returns 1 when every output equals vector i's expectation
function automatic integer match(input integer i);
    match = (ok === V[i][9][0]) && (bad === V[i][10][0]) && (hcon === V[i][11]) &&
            (hpad_tot === V[i][12]) && (hpad_l === V[i][13]) && (top === V[i][14]) &&
            (hpic === V[i][15]) && (dlines === V[i][16]) && (voff === V[i][17]) &&
            (nlines === V[i][18][11:0]) && (raw_dx === V[i][19][11:0]) &&
            (rcp_pic === V[i][20]) && (rcp_con === V[i][21]) &&
            (ok_h === V[i][22][0]) && (ok_v === V[i][23][0]);
endfunction

task show(input integer i, input [79:0] arm);
    $display("FAIL [%0s] vec %0d in: lvl=%0d hp=%0d vp=%0d il=%0d w=%0d h=%0d c=%0d n=%0d",
             arm, i, lvl, hp, vp, il, w, h, c, n);
endtask

integer fd, i, j, k, r, p_v, p_h, lhs;
reg [8*256-1:0] vecfile;
integer fld [0:24];

initial begin
    if (!$value$plusargs("vec=%s", vecfile)) begin $display("FAIL [geom] no +vec"); $fatal(1); end
    fd = $fopen(vecfile, "r");
    if (fd == 0) begin $display("FAIL [geom] cannot open vectors"); $fatal(1); end
    nv = 0;
    while (!$feof(fd) && nv < MAXV) begin
        r = $fscanf(fd, "%h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
                    fld[0], fld[1], fld[2], fld[3], fld[4], fld[5], fld[6], fld[7], fld[8],
                    fld[9], fld[10], fld[11], fld[12], fld[13], fld[14], fld[15], fld[16],
                    fld[17], fld[18], fld[19], fld[20], fld[21], fld[22], fld[23], fld[24]);
        if (r == 25) begin
            for (k = 0; k < 25; k = k + 1) V[nv][k] = fld[k];
            nv = nv + 1;
        end
    end
    $fclose(fd);
    $display("ovs_geom_tb: %0d vectors", nv);
    if (nv < 1000) begin $display("FAIL [geom] too few vectors"); $fatal(1); end

    apply(0);
    repeat (4) @(posedge clk); rst_n = 1'b1;
    settle;
    mon_on = 1'b1;

    for (i = 0; i < nv; i = i + 1) begin
        apply(i);
        settle;
        M[i] = outs;
        if (V[i][0] == 12'd1) begin
            if (ok !== 1'b0 || bad !== 1'b1) begin
                if (f_bad < 5) show(i, "bad");
                f_bad = f_bad + 1;
            end
        end else begin
            if (!match(i)) begin
                if (f_geom < 5) begin
                    show(i, "geom");
                    $display("      got ok=%0d bad=%0d hcon=%0d ptot=%0d padl=%0d top=%0d hpic=%0d D=%0d voff=%0d N=%0d dx=%0d",
                             ok, bad, hcon, hpad_tot, hpad_l, top, hpic, dlines, voff, nlines, raw_dx);
                    $display("      want ok=%0d bad=%0d hcon=%0d ptot=%0d padl=%0d top=%0d hpic=%0d D=%0d voff=%0d N=%0d dx=%0d",
                             V[i][9], V[i][10], V[i][11], V[i][12], V[i][13], V[i][14], V[i][15],
                             V[i][16], V[i][17], V[i][18], $signed(V[i][19]));
                end
                f_geom = f_geom + 1;
            end
            if (ok === 1'b1) begin
                if (il && (top[0] | voff[0] | dlines[0] | hpic[0])) begin
                    if (f_even < 5) show(i, "even");
                    f_even = f_even + 1;
                end
                if ((hpad_l + hcon > w) || (top + hpic > h) || (voff < top) ||
                    (voff + dlines > top + hpic) || (hpad_l + hcon + 0 < hcon) ||
                    (hpad_tot != w - hcon) || (top > h - hpic)) begin
                    if (f_border < 5) show(i, "border");
                    f_border = f_border + 1;
                end
                p_v = h - hpic; p_h = w - hcon;
                lhs = p_v * w - p_h * h; if (lhs < 0) lhs = -lhs;
                if (lvh == lvl && ok_h && ok_v && 2 * lhs > h) begin   // equal levels keep the aspect
                    if (f_aspect < 5) show(i, "aspect");
                    f_aspect = f_aspect + 1;
                end
            end
        end
    end

    // [restart]: change the inputs mid-computation; the result must be what the DUT
    // committed for the new inputs on their own in the sweep (not the model's, so a
    // geometry bug does not also fail this arm).
    for (k = 0; k < 40; k = k + 1) begin
        i = (k * 7919 + 13) % nv;
        j = (k * 104729 + 977) % nv;
        if (V[i][0] == 12'd0 && V[j][0] == 12'd0) begin
            apply(i);
            repeat (3 + (k % 5) * 37) @(posedge clk);      // somewhere inside the compute
            apply(j);
            settle; settle;
            if (outs !== M[j]) begin
                if (f_restart < 5) show(j, "restart");
                f_restart = f_restart + 1;
            end
        end
    end

    if (f_geom)    $display("FAIL [geom] %0d", f_geom);
    if (f_bad)     $display("FAIL [bad] %0d", f_bad);
    if (f_even)    $display("FAIL [even] %0d", f_even);
    if (f_border)  $display("FAIL [border] %0d", f_border);
    if (f_aspect)  $display("FAIL [aspect] %0d", f_aspect);
    if (f_torn)    $display("FAIL [torn] %0d", f_torn);
    if (f_restart) $display("FAIL [restart] %0d", f_restart);
    if (f_geom | f_bad | f_even | f_border | f_aspect | f_torn | f_restart) $fatal(1);
    $display("PASS ovs_geom_tb: %0d vectors, every arm", nv);
    $finish;
end

endmodule

`default_nettype wire
