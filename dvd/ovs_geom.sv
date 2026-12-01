/*
 * ovs_geom.sv — the overscan geometry: one source of truth for the picture's shrunk box
 *
 * DVD-FORK (docs/overscan.md §3, §13). Quasi-static, on clk_sys. Whenever an input changes it
 * looks the geometry up in two tables (a 512 x 40 vertical and a 512 x 9 horizontal, read
 * in parallel, ~5 cycles) and then
 * commits EVERY output in the same cycle, flipping `gen`. (The first version computed the
 * same equations with a serial divider: 267 ALM where the table costs a fraction of that, and
 * the core only ever produces a handful of rasters. docs/overscan.md §13.) Consumers in other clock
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
 * lvl (V) and lvl_h (H) = the shrink per axis in percent, 1..15; the horizontal border is the
 * one lvl_h gives vertically, scaled by W/H, so equal levels keep the aspect exactly (§15). Each
 * axis is committed only when shrunk (ok_v / ok_h), so an axis at Off is never engaged. lvl = the
 * vertical shrink in percent, 1..15 (P_v = u*round(H*lvl/(100u)); the step_v/step_h terms
 * below are retired). Position codes (OSD order): 0 = centre, 1..7 = +1..+7 (right / down),
 * 8..14 = -7..-1 (left / up), 15 = centre. A step is a fixed 4 px horizontally and one field
 * line (4 frame lines interlaced, 2 progressive) vertically, CLAMPED to the border: at a small
 * level the picture stops at the raster edge before the last steps.
 *
 * C is the content band the base mode would show on the raster (H for Fit, 3H/4 under
 * Letterbox, Standard Convert's bands); N is the source lines per frame scan entering
 * disp_vscale. The vertical scale pair is (N, D).
 *
 * `ok`  = Overscan is on and the raster is one the table lists.
 * `bad` = Overscan is requested but the raster is not in the table (see below). Overscan is
 *         then off (ok = 0) and the flag is visible to telemetry: an unlisted geometry is never
 *         guessed and never turns silently into wrong output.
 *
 * Golden model and table: tools/ovs_geom.py. Bench: bench/dvd/run_ovs_geom.sh --red.
 */

`default_nettype none

module ovs_geom (
    input  wire        clk,          // clk_sys
    input  wire        rst_n,
    input  wire [3:0]  lvl,          // V Overscan: 0 = Off, 1..15 = percent
    input  wire [3:0]  lvl_h,        // H Overscan: 0 = Off, 1..15 = percent
    input  wire [3:0]  hpos_c,       // 0 centre, 1..7 right, 8..14 left 7..1, 15 centre
    input  wire [3:0]  vpos_c,       // 0 centre, 1..7 down,  8..14 up 7..1,   15 centre
    input  wire        il,           // interlaced raster
    input  wire [11:0] w,            // line width (outputs per line)
    input  wire [11:0] h,            // active raster lines (frame)
    input  wire [11:0] c_band,       // the base mode's content band
    input  wire [11:0] n_src,        // source lines per frame scan into disp_vscale
    output reg         gen,          // toggles on every commit
    output reg         ok,           // either axis is shrunk
    output reg         ok_h,         // the horizontal axis is (disp_hstretch, the inverse's columns)
    output reg         ok_v,         // the vertical axis is (disp_vscale, the mixer offset, sub_anchor)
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
wire [64:0] cur = {lvl_h, lvl, hpos_c, vpos_c, il, w, h, c_band, n_src};
reg  [64:0] snap;
wire [3:0]  s_lvh = snap[64:61];
wire [3:0]  s_lvl = snap[60:57];
wire [3:0]  s_hp  = snap[56:53];
wire [3:0]  s_vp  = snap[52:49];
wire        s_il  = snap[48];
wire [11:0] s_w   = snap[47:36];
wire [11:0] s_h   = snap[35:24];
wire [11:0] s_c   = snap[23:12];
wire [11:0] s_n   = snap[11:0];

// ---------------------------------------------------------------- the table (docs/overscan.md §13)
// Listed rasters only: (H, interlaced) in 480i/480p/576i/576p/240p/288p, W in 720/704/544/480/352,
// and the base modes Fit, Letterbox 3/4, Standard Convert Fit / Letterbox. Anything else is
// Overscan off with `bad` set: the geometry is never guessed. The image is tools/ovs_geom.py
// --rom, generated from the same equations (header) that the first, divider-based version of
// this module computed in hardware; run_ovs_geom.sh fails if the committed .mem is stale.
(* ramstyle = "M10K" *) reg [39:0] vrom [0:511];   // per (level, raster, mode): 2 words
(* ramstyle = "M10K" *) reg  [8:0] hrom [0:511];   // per (level, raster, width): P_h
initial $readmemh("dvd/ovs_geom_v.mem", vrom);
initial $readmemh("dvd/ovs_geom_h.mem", hrom);
reg  [8:0]  vra;
reg  [39:0] vq;
reg  [8:0]  hq;

wire [11:0] lb_c  = {1'b0, s_h[11:1]} + {2'b00, s_h[11:2]};          // 3H/4
wire        hc_ok = ((s_h == 12'd480) | (s_h == 12'd576) | (~s_il & ((s_h == 12'd240) | (s_h == 12'd288))));
wire [2:0]  hcls  = (s_h == 12'd480) ? (s_il ? 3'd0 : 3'd1)
                  : (s_h == 12'd576) ? (s_il ? 3'd2 : 3'd3)
                  : (s_h == 12'd240) ? 3'd4 : 3'd5;
wire        wc_ok = (s_w == 12'd720) | (s_w == 12'd704) | (s_w == 12'd544) | (s_w == 12'd480) | (s_w == 12'd352);
wire [2:0]  wcls  = (s_w == 12'd720) ? 3'd0 : (s_w == 12'd704) ? 3'd1 : (s_w == 12'd544) ? 3'd2
                  : (s_w == 12'd480) ? 3'd3 : 3'd4;
wire        m_fit = (s_n == s_h) & (s_c == s_h);
wire        m_lb  = (s_n == s_h) & (s_c == lb_c);
wire        m_scf = (s_h == 12'd480) & (s_n == 12'd576) & (s_c == 12'd480);
wire        m_scl = (s_h == 12'd480) & (s_n == 12'd576) & (s_c == 12'd360);
wire        md_ok = m_fit | m_lb | ((m_scf | m_scl) & ~hcls[2] & ~hcls[1]);    // SC: 480i/p only
wire        vkey_ok = (s_lvl != 4'd0) & hc_ok & md_ok;     // the vertical record exists
wire        hkey_ok = (s_lvh != 4'd0) & hc_ok & wc_ok;     // the horizontal record exists
// vertical slot: Fit/Letterbox = hcls*2 + LB, Standard Convert = 12 + hcls*2 + LB
wire [3:0]  vslot = (m_scf | m_scl) ? (4'd12 + {hcls[1:0], 1'b0} + {3'd0, m_scl})
                                    : ({hcls, 1'b0} + {3'd0, m_lb});
wire [3:0]  lm1   = s_lvl - 4'd1;
wire [3:0]  hm1   = s_lvh - 4'd1;
wire [8:0]  va    = {lm1, vslot, 1'b0};                                   // ((V lvl-1)*16 + slot)*2
wire [8:0]  ha    = {hm1, 5'b00000} - {4'd0, hm1, 1'b0}                   // (H lvl-1)*30
                  + {4'd0, hcls, 2'b00} + {6'd0, hcls} + {6'd0, wcls};    // + hcls*5 + wcls
always @(posedge clk) begin vq <= vrom[vra]; hq <= hrom[ha]; end

localparam [2:0] S_IDLE = 3'd0, S_RV0 = 3'd1, S_RV1 = 3'd2, S_RH = 3'd3, S_DONE = 3'd5;
reg  [2:0]  st;

reg         v_val, h_val;
reg  [6:0]  pv7;                    // P_v
reg  [11:0] dl;                     // D
reg  [7:0]  slk;                    // (u/2)*floor((H'-D)/u)
reg  [15:0] rp, rc;                 // the two subtitle-anchor reciprocals
reg  [7:0]  ph8;                    // P_h

always @(*) vra = (st == S_RV1) ? (va + 9'd1) : va;

// ---------------------------------------------------------------- final arithmetic
wire [11:0] pv  = {5'd0, pv7};
wire [11:0] ph  = {4'd0, ph8};
wire [11:0] hp_w = s_h - pv;        // H'
// Positions: fixed steps (4 px; one field line = 4 frame lines interlaced, 2 progressive),
// clamped to the border so the picture never leaves the raster.
wire        hneg  = (s_hp >= 4'd8) & (s_hp <= 4'd14);
wire [2:0]  hmag  = (s_hp == 4'd15) ? 3'd0 : hneg ? (4'd15 - s_hp) : s_hp[2:0];
wire        vneg  = (s_vp >= 4'd8) & (s_vp <= 4'd14);
wire [2:0]  vmag  = (s_vp == 4'd15) ? 3'd0 : vneg ? (4'd15 - s_vp) : s_vp[2:0];
wire [11:0] hsh   = {7'd0, hmag, 2'b00};
wire [11:0] vsh   = s_il ? {7'd0, vmag, 2'b00} : {8'd0, vmag, 1'b0};
wire [11:0] side_h = {1'b0, ph[11:1]};
wire [11:0] side_v = {1'b0, pv[11:1]};
wire [11:0] hsum   = side_h + hsh;
wire [11:0] vsum   = side_v + vsh;
wire [11:0] f_padl = hneg ? ((hsh > side_h) ? 12'd0 : (side_h - hsh)) : ((hsum > ph) ? ph : hsum);
wire [11:0] f_top  = vneg ? ((vsh > side_v) ? 12'd0 : (side_v - vsh)) : ((vsum > pv) ? pv : vsum);
wire [11:0] f_voff = f_top + {4'd0, slk};
wire [11:0] f_wp   = s_w - ph;
wire        f_okv  = vkey_ok & v_val;
wire        f_okh  = hkey_ok & h_val;
wire        f_ok   = f_okv | f_okh;
wire        f_bad  = ((s_lvl != 4'd0) & ~f_okv) | ((s_lvh != 4'd0) & ~f_okh);

assign busy = (st != S_IDLE);

always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        st <= S_IDLE; snap <= 65'd0;
        v_val <= 1'b0; h_val <= 1'b0; pv7 <= 7'd0; dl <= 12'd0; slk <= 8'd0;
        rp <= 16'd0; rc <= 16'd0; ph8 <= 8'd0;
        gen <= 1'b0; ok <= 1'b0; ok_h <= 1'b0; ok_v <= 1'b0; bad <= 1'b0;
        hcon <= 12'd0; hpad_tot <= 12'd0; hpad_l <= 12'd0; top <= 12'd0; hpic <= 12'd0;
        dlines <= 12'd0; voff <= 12'd0; nlines <= 12'd0; raw_dx <= 12'sd0;
        rcp_pic <= 16'd0; rcp_con <= 16'd0;
    end else begin
        case (st)
        S_IDLE:
            if (cur != snap) begin
                snap <= cur; st <= S_RV0;
            end
        S_RV0:  st <= S_RV1;                       // vra = va, ha: both valid next cycle
        S_RV1:  begin                              // vq = vertical word 0, hq = P_h
                    v_val <= vq[39]; pv7 <= vq[38:32]; dl <= vq[27:16]; slk <= vq[15:8];
                    h_val <= hq[8];  ph8 <= hq[7:0];
                    st <= S_RH;
                end
        S_RH:   begin                              // vq = vertical word 1
                    rp <= vq[31:16]; rc <= vq[15:0];
                    st <= S_DONE;
                end
        S_DONE: begin
            // ★ The single commit: every output in one cycle, then `gen` flips.
            gen      <= ~gen;
            // each axis carries its geometry only when it is shrunk; otherwise neutral values
            ok       <= f_ok;
            ok_h     <= f_okh;
            ok_v     <= f_okv;
            bad      <= f_bad;
            hcon     <= f_okh ? f_wp   : s_w;
            hpad_tot <= f_okh ? ph     : 12'd0;
            hpad_l   <= f_okh ? f_padl : 12'd0;
            top      <= f_okv ? f_top  : 12'd0;
            hpic     <= f_okv ? hp_w   : s_h;
            dlines   <= f_okv ? dl     : s_c;
            voff     <= f_okv ? f_voff : 12'd0;
            nlines   <= s_n;
            raw_dx   <= ~f_okh ? 12'sd0 : $signed(f_padl - side_h);
            rcp_pic  <= f_okv ? rp : 16'd0;
            rcp_con  <= f_okv ? rc : 16'd0;
            st       <= S_IDLE;
        end
        default: st <= S_IDLE;
        endcase
    end

endmodule

`default_nettype wire
