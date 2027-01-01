// ============================================================================
// dvd/ov_draw.sv -- the seek bar and the status line / popup row, DRAWING ONLY, and
// the subpicture palette
// (docs/firmware_model.md 7d).
//
// dvd/seek_bar.sv and dvd/transport_hud.sv did two jobs each: work that happens at
// event rate (positions to columns through a serial divider, chapter notches, string
// formatting, the popup slot and its timers) and work that happens per pixel. The first
// is the player firmware's now; this is the second. Both old modules stay in the tree as
// the bench oracles, and the picture must be theirs pixel for pixel.
//
// THE WINDOW. Write only, word writes, one cycle each (fw_io's window 3, 0x2000_C000):
//   0x00..0x3F  text plane {row, col[4:0]}: [6] accent, {[7] bank, [5:0]} glyph (row 0
//               = the status line, row 1 = the popup). Bank 1 is lowercase and punctuation
//   0x40..0x5F  notch words: bar columns 16k .. 16k+15 in bits [0..15]
//   0x60        flags: [0] notches shown [1] cursor shown [2] popup row shown
//               [3] status line shown [4] bar shown [5] wide (512 px box; else 256)
//               [6] the name rows shown
//   0x61        [11:0] the box's left edge, [23:12] its right edge (exclusive)
//   0x62        [11:0] status row top, [23:12] bar top
//   0x63        [11:0] popup row top
//   0x64        [9:0] played columns (0..512), [19:10] cursor column (0..512)
//   0x65..0x67  dvd/logo_draw.sv's
//   0x68        [11:0] the top of an audio CD's three name rows (docs/cdda.md), 32 lines each
//   0x80..0xDF  their text {row, col[4:0]}: title, artist, album, a cell as above
//   0x70..0x7F  palette entry k, {R, G, B}: the PGC's 16 subpicture and highlight colours,
//               converted by the firmware (dvd/fw/rd_walk.h; the old converter,
//               dvd/pgc_palette.sv, is the bench oracle). Not reset: a mount writes the
//               grey ramp first, and an entry stays through every seek.
// ★ A SHORT PICTURE (a VCD's 240 or 288 lines, on the 240p raster or as the progressive window)
// keeps the proportions it has on a DVD (2026-12-28, user request; it was twice as tall for its
// width). Its lines are counted by two up from its bottom (v = 2 * line - short_h), so a row is
// 16 lines high instead of 32: each of the font's 16 rows once, none lost. The firmware's
// layout is measured from the bottom too and does not change. The logo is not here: it is the
// right shape on a 352-wide window already.
//
// Reset: everything hidden. The plane and the notch words are not reset: nothing reads
// them while their flag is low, and the firmware writes them before it raises it.
//
// ★ THE NOTCHES ARE A MEMORY NOW. In seek_bar they were a 512-bit register, because a
// new PGC had to clear them in one cycle and a notch had to be set by itself. The
// firmware keeps its own copy and writes whole words, so 32 x 16 with one read port does
// it. ⚠ The narrow box reads a column PAIR {c, c|1} (seek_bar's note: a notch whose pair
// starts odd would vanish otherwise); both bits are always in the same word.
//
// ★ THE PIPELINES KEEP THEIR OLD DEPTHS: the bar is 2 stages (BAR_QX_ADJ 4), the text 4
// (HUD_QX_ADJ 5), so neither moves on screen.
// ============================================================================
`default_nettype none

module ov_draw #(
    parameter BAR_QX_ADJ = 4,
    parameter HUD_QX_ADJ = 5
) (
    input  wire        clk,                 // clk_sys
    input  wire        rst_n,
    input  wire [11:0] h_pos,               // boxed coordinates (emu's ov_hx / ov_vy)
    input  wire [11:0] v_pos,
    input  wire [11:0] short_h,             // the picture's height if 288 lines or less, else 0

    input  wire        we,
    input  wire  [7:0] waddr,
    input  wire [31:0] wdata,

    input  wire  [3:0] pal_idx,             // combinational; the caller registers it
    output wire [23:0] pal_rgb,

    output reg         bar_on,
    output reg  [23:0] bar_rgb,
    output reg   [3:0] bar_alpha,
    output reg         hud_on,
    output reg  [23:0] hud_rgb,
    output reg   [3:0] hud_alpha
);
    // ---- the firmware's registers --------------------------------------------
    reg        inf_vis;
    reg [11:0] y_inf;
    reg        tick_show, curs, pop_vis, stat_vis, bar_vis, wide;
    reg [11:0] x0, x1, y_stat, y_bar, y_pop;
    reg  [9:0] fill_px, curs_px;
    reg  [7:0] plane [0:255];               // rows 0, 1 and 4..6; one M10K either way
    (* ramstyle = "MLAB, no_rw_check" *) reg [15:0] notch [0:31];
    (* ramstyle = "MLAB, no_rw_check" *) reg [23:0] pal [0:15];
    assign pal_rgb = pal[pal_idx];
    reg [15:0] font_rom [0:2047];           // {bank, glyph, row} -> 8 px x 2 bpp (tools/hud_font.py)
    initial $readmemh("dvd/hud_font2.mem", font_rom);

    always @(posedge clk) begin
        if (we && (waddr[7] || !waddr[6])) plane[waddr]     <= wdata[7:0];
        if (we && waddr[7:4] == 4'b0111)   pal[waddr[3:0]]   <= wdata[23:0];
        if (we && waddr[7:5] == 3'b010)    notch[waddr[4:0]] <= wdata[15:0];
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            {wide, bar_vis, stat_vis, pop_vis, curs, tick_show} <= 6'b100000;
            x0 <= 12'd104; x1 <= 12'd616;
            y_stat <= 12'd416; y_bar <= 12'd402; y_pop <= 12'd368;
            fill_px <= 10'd0; curs_px <= 10'd0;
            inf_vis <= 1'b0; y_inf <= 12'd272;
        end else if (we && waddr[7:5] == 3'b011) begin
            case (waddr[4:0])
                5'd0: {inf_vis, wide, bar_vis, stat_vis, pop_vis, curs, tick_show} <= wdata[6:0];
                5'd1: {x1, x0}           <= wdata[23:0];
                5'd2: {y_bar, y_stat}    <= wdata[23:0];
                5'd3: y_pop              <= wdata[11:0];
                5'd4: {curs_px, fill_px} <= wdata[19:0];
                5'd8: y_inf              <= wdata[11:0];
                default: ;
            endcase
        end
    end

    wire        dbl = |short_h;
    wire [11:0] v   = dbl ? {v_pos[10:0], 1'b0} - short_h : v_pos;

    // ---- the bar -------------------------------------------------------------
    localparam [11:0] BAR_H = 12'd10;
    wire [11:0] bq   = h_pos + BAR_QX_ADJ[11:0];
    wire [11:0] bx   = bq - x0;
    wire        binx = (bq >= x0) && (bq < x1);
    wire [11:0] by   = v - y_bar;               // wraps past BAR_H above the bar
    wire  [9:0] bcol = wide ? bx[9:0] : {bx[8:0], 1'b0};

    reg         s_in, s_edge, s_low, s_wide;
    reg   [9:0] s_x;
    reg  [15:0] s_nw;
    always @(posedge clk) s_nw <= notch[bcol[8:4]];
    wire        s_tick = s_nw[s_x[3:0]] | (~s_wide & s_nw[{s_x[3:1], 1'b1}]);
    wire  [9:0] cl     = (curs_px < 10'd2) ? 10'd0 : curs_px - 10'd2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_in <= 1'b0; s_edge <= 1'b0; s_low <= 1'b0; s_wide <= 1'b1; s_x <= 10'd0;
            bar_on <= 1'b0; bar_rgb <= 24'd0; bar_alpha <= 4'd0;
        end else begin
            s_in   <= bar_vis && binx && (by < BAR_H);
            s_edge <= (by == 12'd0) || (by == BAR_H - 12'd1) || (dbl && by == BAR_H - 12'd2) || (bx == 12'd0) ||
                      (bx == (wide ? 12'd511 : 12'd255));
            s_low  <= (by >= BAR_H/2);
            s_wide <= wide;
            s_x    <= bcol;

            bar_on    <= s_in;
            bar_rgb   <= 24'd0;
            bar_alpha <= 4'd0;
            if (s_in) begin
                if (curs && s_x >= cl && s_x <= curs_px + 10'd2) begin
                    bar_rgb <= 24'hFFC820; bar_alpha <= 4'd15;  // target cursor: amber, 5 px
                end else if (tick_show && s_low && s_tick) begin
                    bar_rgb <= 24'hE8E8E8; bar_alpha <= 4'd14;  // chapter notch, lower half
                end else if (s_edge) begin
                    bar_rgb <= 24'hE0E0E0; bar_alpha <= 4'd12;  // border
                end else if (s_x < fill_px) begin
                    bar_rgb <= 24'hFFFFFF; bar_alpha <= 4'd10;  // played
                end else
                    bar_alpha <= 4'd7;                          // remaining: dark backing
            end
        end
    end

    // ---- the text rows -------------------------------------------------------
    localparam [11:0] ROW_H  = 12'd32;
    localparam  [5:0] G_NONE = 6'd63;
    wire [11:0] tq   = h_pos + HUD_QX_ADJ[11:0];
    wire [11:0] tx   = tq - x0;
    wire        tinx = (tq >= x0) && (tq < x1);
    wire [11:0] ys   = v - y_stat;
    wire [11:0] yp   = v - y_pop;
    wire        in_s = stat_vis && (ys < ROW_H);
    wire        in_p = pop_vis  && (yp < ROW_H);
    wire [11:0] yi   = v - y_inf;               // 96 lines, above the popup's
    wire        in_i = inf_vis  && (yi < 12'd96);

    reg  [2:0] a_row;                           // the plane's row: 0, 1, 4..6
    reg        a_in, b_in, c_in, c_act, c_acc;
    reg  [4:0] a_col;
    reg  [2:0] a_gx, b_gx, c_gx;
    reg  [3:0] a_gy, b_gy;
    reg  [7:0] tp_q;
    reg [15:0] rom_q;
    always @(posedge clk) begin
        tp_q  <= plane[{a_row, a_col}];
        rom_q <= font_rom[{tp_q[7], tp_q[5:0], b_gy}];
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_in <= 1'b0; a_row <= 3'd0; a_col <= 5'd0; a_gx <= 3'd0; a_gy <= 4'd0;
            b_in <= 1'b0; b_gx <= 3'd0; b_gy <= 4'd0;
            c_in <= 1'b0; c_gx <= 3'd0; c_act <= 1'b0; c_acc <= 1'b0;
            hud_on <= 1'b0; hud_rgb <= 24'd0; hud_alpha <= 4'd0;
        end else begin
            a_in  <= (in_s || in_p || in_i) && tinx;
            a_row <= in_i ? {1'b1, yi[6:5]} : {2'b00, in_p};
            a_col <= wide ? tx[8:4] : tx[7:3];
            a_gx  <= wide ? tx[3:1] : tx[2:0];
            a_gy  <= in_i ? yi[4:1] : in_p ? yp[4:1] : ys[4:1];
            b_in  <= a_in; b_gx <= a_gx; b_gy <= a_gy;
            c_in  <= b_in; c_gx <= b_gx;
            c_act <= ({tp_q[7], tp_q[5:0]} != {1'b0, G_NONE});
            c_acc <= tp_q[6];

            hud_on    <= 1'b0;
            hud_rgb   <= 24'd0;
            hud_alpha <= 4'd0;
            if (c_in)
                case (rom_q[{~c_gx, 1'b0} +: 2])                // MSB pair = leftmost
                    2'd2: begin                                 // fill: white / amber accent
                        hud_on <= 1'b1; hud_alpha <= 4'd15;
                        hud_rgb <= c_acc ? 24'hFFC820 : 24'hFFFFFF;
                    end
                    2'd1: begin hud_on <= 1'b1; hud_alpha <= 4'd15; end        // outline
                    default: if (c_act) begin hud_on <= 1'b1; hud_alpha <= 4'd6; end  // backing
                endcase
        end
    end
endmodule

`default_nettype wire
