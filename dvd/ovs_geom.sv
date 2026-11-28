/*
 * ovs_geom.sv — the overscan geometry: one source of truth for the picture's shrunk box
 *
 * DVD-FORK (docs/overscan.md §3, §13). Quasi-static, on clk_sys. Whenever an input changes it
 * looks the geometry up in a 256 x 40 table (one M10K, three reads, ~6 cycles) and then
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
 * k = lvl (1 = 2.5 %, 2 = 5 %, 3 = 7.5 %). Position codes (OSD order): 0 = centre,
 * 1..3 = +1..+3 (right / down), 4..6 = -3..-1 (left / up), 7 = centre. With |pos| <= 3 and
 * step <= side/3 the picture always stays inside its border.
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

// ---------------------------------------------------------------- the table (docs/overscan.md §13)
// Listed rasters only: (H, interlaced) in 480i/480p/576i/576p/240p/288p, W in 720/704/544/480/352,
// and the base modes Fit, Letterbox 3/4, Standard Convert Fit / Letterbox. Anything else is
// Overscan off with `bad` set: the geometry is never guessed. The image is tools/ovs_geom.py
// --rom, generated from the same equations (header) that the first, divider-based version of
// this module computed in hardware; run_ovs_geom.sh fails if the committed .mem is stale.
(* ramstyle = "M10K" *) reg [39:0] rom [0:255];
initial $readmemh("dvd/ovs_geom.mem", rom);
reg  [7:0]  ra;
reg  [39:0] rq;
always @(posedge clk) rq <= rom[ra];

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
wire        md_ok = m_fit | m_lb | m_scf | m_scl;
wire [1:0]  mode  = m_fit ? 2'd0 : m_lb ? 2'd1 : m_scf ? 2'd2 : 2'd3;
wire        key_ok = (s_lvl != 2'd0) & hc_ok & wc_ok & md_ok;
// vertical record ((lvl-1)*24 + hcls*4 + mode)*2, horizontal 144 + (lvl-1)*30 + hcls*5 + wcls
wire [1:0]  lm1   = s_lvl - 2'd1;
wire [7:0]  vrec  = {lm1, 3'b000} + {1'b0, lm1, 4'b0000} + {3'b000, hcls, 2'b00} + {6'd0, mode};
wire [7:0]  va    = {vrec[6:0], 1'b0};
wire [7:0]  ha    = 8'd144 + {1'b0, lm1, 5'b00000} - {5'd0, lm1, 1'b0} + {4'd0, hcls, 2'b00} + {5'd0, hcls} + {5'd0, wcls};

localparam [2:0] S_IDLE = 3'd0, S_RV0 = 3'd1, S_RV1 = 3'd2, S_RH = 3'd3, S_LH = 3'd4, S_DONE = 3'd5;
reg  [2:0]  st;

reg         v_val, h_val;
reg  [6:0]  pv7;                    // P_v
reg  [3:0]  stv4;                   // step_v
reg  [11:0] dl;                     // D
reg  [7:0]  slk;                    // (u/2)*floor((H'-D)/u)
reg  [15:0] rp, rc;                 // the two subtitle-anchor reciprocals
reg  [7:0]  ph8;                    // P_h
reg  [5:0]  sth6;                   // step_h

always @(*) case (st)
    S_RV0:   ra = va;
    S_RV1:   ra = va + 8'd1;
    default: ra = ha;
endcase

// ---------------------------------------------------------------- final arithmetic
wire [11:0] pv  = {5'd0, pv7};
wire [11:0] ph  = {4'd0, ph8};
wire [11:0] stv = {8'd0, stv4};
wire [11:0] sth = {6'd0, sth6};
wire [11:0] hp_w = s_h - pv;        // H'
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
wire [11:0] f_voff = f_top + {4'd0, slk};
wire [11:0] f_wp   = s_w - ph;
wire        f_ok   = key_ok & v_val & h_val;
wire        f_bad  = (s_lvl != 2'd0) & ~f_ok;

assign busy = (st != S_IDLE);

always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        st <= S_IDLE; snap <= 57'd0;
        v_val <= 1'b0; h_val <= 1'b0; pv7 <= 7'd0; stv4 <= 4'd0; dl <= 12'd0; slk <= 8'd0;
        rp <= 16'd0; rc <= 16'd0; ph8 <= 8'd0; sth6 <= 6'd0;
        gen <= 1'b0; ok <= 1'b0; bad <= 1'b0;
        hcon <= 12'd0; hpad_tot <= 12'd0; hpad_l <= 12'd0; top <= 12'd0; hpic <= 12'd0;
        dlines <= 12'd0; voff <= 12'd0; nlines <= 12'd0; raw_dx <= 12'sd0;
        rcp_pic <= 16'd0; rcp_con <= 16'd0;
    end else begin
        case (st)
        S_IDLE:
            if (cur != snap) begin
                snap <= cur; st <= S_RV0;
            end
        S_RV0:  st <= S_RV1;                       // ra = va; rq valid next cycle
        S_RV1:  begin                              // rq = vertical word 0
                    v_val <= rq[39]; pv7 <= rq[38:32]; stv4 <= rq[31:28];
                    dl <= rq[27:16]; slk <= rq[15:8];
                    st <= S_RH;
                end
        S_RH:   begin                              // rq = vertical word 1
                    rp <= rq[31:16]; rc <= rq[15:0];
                    st <= S_LH;
                end
        S_LH:   begin                              // rq = the horizontal word
                    h_val <= rq[39]; ph8 <= rq[20:13]; sth6 <= rq[5:0];
                    st <= S_DONE;
                end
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
            rcp_pic  <= f_ok ? rp : 16'd0;
            rcp_con  <= f_ok ? rc : 16'd0;
            st       <= S_IDLE;
        end
        default: st <= S_IDLE;
        endcase
    end

endmodule

`default_nettype wire
