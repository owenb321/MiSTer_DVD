/*
 * ovs_geom.sv — the overscan geometry: one source of truth for the picture's shrunk box
 *
 * DVD-FORK (docs/overscan.md §3). Quasi-static, on clk_sys. Whenever an input changes it
 * recomputes the whole geometry with one serial ovs_muldiv (seven operations, ~280 cycles)
 * and then commits EVERY output in the same cycle, flipping `gen`. Consumers in other clock
 * domains sample the bus when their synchronised copy of `gen` changes, so a pair such as
 * (hpad_l, hcon) or (nlines, dlines) can never be seen torn.
 *
 *   u      = il ? 4 : 2                     each side pad even on an interlaced raster
 *   P_v    = u * round(H*k / (40u))         H' = H - P_v
 *   P_h    = round(W * P_v / H)             W' = W - P_h       (aspect kept within 1/2 px)
 *   step_v = (u/2) * floor((P_v/2) / (3u/2))   step_h = floor(floor(P_h/2) / 3)
 *   top    = P_v/2 + vpos*step_v           pad_l = floor(P_h/2) + hpos*step_h
 *   D      = (u/2) * round(C*H' / (H*u/2))  content lines (even when il)
 *   v_off  = top + (u/2)*floor((H'-D)/u)   the mixer's disp_v_offset
 *   rcp_pic = round(2048*H'/H) << 5,  rcp_con = round(2048*D/N) << 5   (Q0.16 scales for
 *            dvd/sub_anchor.sv: raw subtitles anchored to the picture box or the content band)
 *
 * k = lvl (1 = 2.5 %, 2 = 5 %, 3 = 7.5 %). Position codes (OSD order): 0 = centre,
 * 1..3 = +1..+3 (right / down), 4..6 = -3..-1 (left / up), 7 = centre. With |pos| <= 3 and
 * step <= side/3 the picture always stays inside its border.
 *
 * C is the content band the base mode would show on the raster (H for Fit, 3H/4 under
 * Letterbox, Standard Convert's bands); N is the source lines per frame scan entering
 * disp_vscale. The vertical scale pair is (N, D).
 *
 * `ok`  = Overscan is on and the geometry is usable (lvl != 0, P_v != 0, not bad).
 * `bad` = Overscan is requested but a bound is violated (H outside 1..1152, C outside
 *         1..H, N not in (D, 2D), W' <= W/2, P_h > 255, a divider overflow). Overscan is then
 *         forced off (ok = 0) and the flag is visible to telemetry: nothing past a bound
 *         turns silently into wrong output (CLAUDE.md "Design to the DVD spec maximum").
 *         A geometry too small to shrink at all (P_v = 0) is ok = 0 but not bad.
 *
 * Golden model: tools/ovs_geom.py. Bench: bench/dvd/run_ovs_geom.sh --red.
 */

`default_nettype none

module ovs_geom (
    input  wire        clk,          // clk_sys
    input  wire        rst_n,
    input  wire [1:0]  lvl,          // 0 = Off
    input  wire [2:0]  hpos_c,
    input  wire [2:0]  vpos_c,
    input  wire        il,           // interlaced raster
    input  wire [11:0] w,            // line width (outputs per line)
    input  wire [11:0] h,            // active raster lines (frame)
    input  wire [11:0] c_band,       // the base mode's content band
    input  wire [11:0] n_src,        // source lines per frame scan into disp_vscale
    output reg         gen,          // toggles on every commit
    output reg         ok,
    output reg         bad,
    output reg  [11:0] hcon,         // W'
    output reg  [11:0] hpad_tot,     // P_h
    output reg  [11:0] hpad_l,       // left pad (picture x0)
    output reg  [11:0] top,          // picture y0 (frame lines)
    output reg  [11:0] hpic,         // H'
    output reg  [11:0] dlines,       // D: content lines
    output reg  [11:0] voff,         // first content line (mixer disp_v_offset)
    output reg  [11:0] nlines,       // N, as used
    output reg  signed [11:0] raw_dx,  // hpos*step_h (raw subtitle x shift)
    output reg  [15:0] rcp_pic,      // round(2048*H'/H) << 5: sub_anchor's picture-box anchor
    output reg  [15:0] rcp_con,      // round(2048*D/N) << 5: its content-band anchor
    output wire        busy
);

// ---------------------------------------------------------------- input snapshot
wire [56:0] cur = {lvl, hpos_c, vpos_c, il, w, h, c_band, n_src};
reg  [56:0] snap;
wire [1:0]  s_lvl = snap[56:55];
wire [2:0]  s_hp  = snap[54:52];
wire [2:0]  s_vp  = snap[51:49];
wire        s_il  = snap[48];
wire [11:0] s_w   = snap[47:36];
wire [11:0] s_h   = snap[35:24];
wire [11:0] s_c   = snap[23:12];
wire [11:0] s_n   = snap[11:0];

// ---------------------------------------------------------------- the divider
localparam [3:0] S_IDLE = 4'd0,
                 S_PV   = 4'd1, S_PV_W = 4'd2,
                 S_PH   = 4'd3, S_PH_W = 4'd4,
                 S_D    = 4'd5, S_D_W  = 4'd6,
                 S_SV   = 4'd7, S_SV_W = 4'd8,
                 S_SH   = 4'd9, S_SH_W = 4'd10,
                 S_RP   = 4'd11, S_RP_W = 4'd12,
                 S_RC   = 4'd13, S_RC_W = 4'd14,
                 S_DONE = 4'd15;
reg  [3:0]  st;

reg  [11:0] pv, ph, dl, stv, sth;   // P_v, P_h, D, step_v, step_h
reg  [11:0] rp, rc;                 // the two subtitle-anchor reciprocals, in 2048ths
reg         movf;                   // any divider overflow in this computation

wire [11:0] hp_w = s_h - pv;        // H'

reg         md_start, md_rnd;
reg  [11:0] md_a, md_b;
reg  [12:0] md_c;
wire        md_busy, md_done, md_ovf;
wire [12:0] md_q;

always @(*) begin
    md_start = 1'b0; md_rnd = 1'b1;
    md_a = 12'd0; md_b = 12'd0; md_c = 13'd1;
    case (st)
    S_PV: begin md_start = 1'b1; md_a = s_h; md_b = {10'd0, s_lvl};
                md_c = s_il ? 13'd160 : 13'd80; end
    S_PH: begin md_start = 1'b1; md_a = s_w; md_b = pv; md_c = {1'b0, s_h}; end
    S_D:  begin md_start = 1'b1; md_a = s_c; md_b = hp_w;
                md_c = s_il ? {s_h, 1'b0} : {1'b0, s_h}; end
    S_SV: begin md_start = 1'b1; md_rnd = 1'b0; md_a = {1'b0, pv[11:1]}; md_b = 12'd1;
                md_c = s_il ? 13'd6 : 13'd3; end
    S_SH: begin md_start = 1'b1; md_rnd = 1'b0; md_a = {1'b0, ph[11:1]}; md_b = 12'd1;
                md_c = 13'd3; end
    S_RP: begin md_start = 1'b1; md_a = hp_w; md_b = 12'd2048; md_c = {1'b0, s_h}; end
    S_RC: begin md_start = 1'b1; md_a = dl;   md_b = 12'd2048; md_c = {1'b0, s_n}; end
    default: ;
    endcase
end

ovs_muldiv u_md (
    .clk(clk), .rst_n(rst_n), .start(md_start), .rnd(md_rnd),
    .a(md_a), .b(md_b), .c(md_c),
    .busy(md_busy), .done(md_done), .q(md_q), .ovf(md_ovf)
);

// ---------------------------------------------------------------- final arithmetic
// Positions: magnitude 0..3 times the step, as shift-adds (no multiplier).
wire        hneg  = (s_hp == 3'd4) | (s_hp == 3'd5) | (s_hp == 3'd6);
wire [1:0]  hmag  = (s_hp == 3'd7) ? 2'd0 : hneg ? (3'd7 - s_hp) : s_hp[1:0];
wire        vneg  = (s_vp == 3'd4) | (s_vp == 3'd5) | (s_vp == 3'd6);
wire [1:0]  vmag  = (s_vp == 3'd7) ? 2'd0 : vneg ? (3'd7 - s_vp) : s_vp[1:0];
wire [11:0] hsh   = (hmag[1] ? {sth[10:0], 1'b0} : 12'd0) + (hmag[0] ? sth : 12'd0);
wire [11:0] vsh   = (vmag[1] ? {stv[10:0], 1'b0} : 12'd0) + (vmag[0] ? stv : 12'd0);

wire [11:0] side_h = {1'b0, ph[11:1]};
wire [11:0] side_v = {1'b0, pv[11:1]};
wire [11:0] f_padl = hneg ? (side_h - hsh) : (side_h + hsh);
wire [11:0] f_top  = vneg ? (side_v - vsh) : (side_v + vsh);
wire [11:0] slack  = hp_w - dl;                                  // H' - D, >= 0 when sane
wire [11:0] f_voff = f_top + (s_il ? {slack[11:2], 1'b0} : {1'b0, slack[11:1]});
wire [11:0] f_wp   = s_w - ph;

wire        g_h    = (s_h == 12'd0) | (s_h > 12'd1152);
wire        g_c    = (s_c == 12'd0) | (s_c > s_h);
wire        g_pv   = (pv >= s_h);
wire        g_ph   = (ph > 12'd255) | (ph >= s_w) | ({f_wp, 1'b0} <= {1'b0, s_w});
wire        g_n    = (s_n <= dl) | ({1'b0, s_n} >= {dl, 1'b0}) | (dl > hp_w);
wire        f_bad  = (s_lvl != 2'd0) & (g_h | g_c | g_pv | movf |
                     ((pv != 12'd0) & (g_ph | g_n)));
wire        f_ok   = (s_lvl != 2'd0) & (pv != 12'd0) & ~f_bad;

assign busy = (st != S_IDLE);

always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        st <= S_IDLE; snap <= 57'd0;
        pv <= 12'd0; ph <= 12'd0; dl <= 12'd0; stv <= 12'd0; sth <= 12'd0; movf <= 1'b0;
        rp <= 12'd0; rc <= 12'd0; rcp_pic <= 16'd0; rcp_con <= 16'd0;
        gen <= 1'b0; ok <= 1'b0; bad <= 1'b0;
        hcon <= 12'd0; hpad_tot <= 12'd0; hpad_l <= 12'd0; top <= 12'd0; hpic <= 12'd0;
        dlines <= 12'd0; voff <= 12'd0; nlines <= 12'd0; raw_dx <= 12'sd0;
    end else begin
        case (st)
        S_IDLE:
            if (cur != snap) begin
                snap <= cur; movf <= 1'b0; st <= S_PV;
            end
        S_PV:   st <= S_PV_W;
        S_PV_W: if (md_done) begin
                    pv   <= s_il ? {md_q[9:0], 2'b00} : {md_q[10:0], 1'b0};
                    movf <= movf | md_ovf | (s_il ? (md_q[12:10] != 3'd0) : (md_q[12:11] != 2'd0));
                    st   <= S_PH;
                end
        S_PH:   st <= S_PH_W;
        S_PH_W: if (md_done) begin
                    ph   <= md_q[11:0];
                    movf <= movf | md_ovf | md_q[12];
                    st   <= S_D;
                end
        S_D:    st <= S_D_W;
        S_D_W:  if (md_done) begin
                    dl   <= s_il ? {md_q[10:0], 1'b0} : md_q[11:0];
                    movf <= movf | md_ovf | (s_il ? (md_q[12:11] != 2'd0) : md_q[12]);
                    st   <= S_SV;
                end
        S_SV:   st <= S_SV_W;
        S_SV_W: if (md_done) begin
                    stv  <= s_il ? {md_q[10:0], 1'b0} : md_q[11:0];
                    st   <= S_SH;
                end
        S_SH:   st <= S_SH_W;
        S_SH_W: if (md_done) begin
                    sth  <= md_q[11:0];
                    st   <= S_RP;
                end
        S_RP:   st <= S_RP_W;
        S_RP_W: if (md_done) begin rp <= md_q[11:0]; st <= S_RC; end
        S_RC:   st <= S_RC_W;
        S_RC_W: if (md_done) begin rc <= md_q[11:0]; st <= S_DONE; end
        S_DONE: begin
            // ★ The single commit: every output in one cycle, then `gen` flips.
            gen      <= ~gen;
            ok       <= f_ok;
            bad      <= f_bad;
            hcon     <= f_ok ? f_wp   : s_w;
            hpad_tot <= f_ok ? ph     : 12'd0;
            hpad_l   <= f_ok ? f_padl : 12'd0;
            top      <= f_ok ? f_top  : 12'd0;
            hpic     <= f_ok ? hp_w   : s_h;
            dlines   <= f_ok ? dl     : s_c;
            voff     <= f_ok ? f_voff : 12'd0;
            nlines   <= s_n;
            raw_dx   <= ~f_ok ? 12'sd0 : hneg ? -$signed(hsh) : $signed(hsh);
            /* H' < H and D < N when ok, so each is < 2048 and the shift fits 16 bits */
            rcp_pic  <= f_ok ? {rp[10:0], 5'd0} : 16'd0;
            rcp_con  <= f_ok ? {rc[10:0], 5'd0} : 16'd0;
            st       <= S_IDLE;
        end
        default: st <= S_IDLE;
        endcase
    end

endmodule

`default_nettype wire
