// ============================================================================
// dvd/logo_draw.sv -- the idle logo, DRAWING ONLY (docs/firmware_model.md 7d).
//
// dvd/idle_logo.sv also moved the logo, bounced it, picked its colours and judged the
// boot.rom header. All of that happens once per refresh or once per file, so it is the
// player firmware's now (dvd/fw/logo.h). This keeps the bitmap, the receiver that fills
// it, and the pixels. idle_logo.sv stays in the tree as the bench oracle
// (bench/dvd/run_fw_logo.sh), and its header has the file format, the reasons for the
// bitmap's layout and the traps; the ones that still bind this file:
//   - logo_rom loads at FPGA CONFIGURATION, not at reset, so nothing that describes a
//     received file has a reset term: a core Reset must not forget the user's logo;
//   - the ramstyle is load-bearing (an MLAB would drop the $readmemh contents);
//   - LOGO_QX_LEAD is SUBTRACTED, unlike the bar's and the text's.
//
// The write port is hard-wired to bank 1, so no file can touch the default in bank 0.
// The header is stored as it came; the firmware decides whether bank 1 is worth showing
// (a wrong length, wrong dimensions or no magic: it shows bank 0).
//
// THE WINDOW (dvd/ov_draw.sv's, three of its free addresses):
//   0x65  [11:0] left edge, [23:12] top
//   0x66  [11:0] right edge, [23:12] bottom (both exclusive)
//   0x67  [23:0] colour, [24] bank 1 (the user's bitmap), [25] drawn at 2x, [26] shown
// Reset: hidden.
// ============================================================================
`default_nettype none

module logo_draw #(
    parameter [11:0] LOGO_QX_LEAD = 12'd12
) (
    input  wire        clk,                 // clk_sys
    input  wire        rst_n,               // the registers and the pipeline only
    input  wire [11:0] h_pos,
    input  wire [11:0] v_pos,
    input  wire        vis,                 // emu's logo_base: hides it at once

    input  wire        we,
    input  wire  [6:0] waddr,
    input  wire [31:0] wdata,

    // boot.rom (ioctl index 0)
    input  wire        ioctl_download,
    input  wire        ioctl_wr,
    input  wire [26:0] ioctl_addr,
    input  wire  [7:0] ioctl_dout,
    input  wire [15:0] ioctl_index,
    // what came, for the firmware (IN_LOGO, IN_LOGO_COL)
    output wire [31:0] hdr,                 // [7:0] width [15:8] height, as stored [16] format 1
                                            // [17] fixed colour [18] 1x [19] the magic and the
                                            // format are good [27:20] 16-byte units after the
                                            // header, less one [28] a whole number of them
    output wire [31:0] hdr_col,             // [23:0] colour [31:24] speeds

    output reg         logo_on,
    output wire [23:0] logo_rgb
);
    (* ramstyle = "M10K, no_rw_check" *) reg [15:0] logo_rom [0:2047];
    initial $readmemh("dvd/idle_logo.mem", logo_rom);

    // ---- the receiver: no reset terms (above) --------------------------------
    reg         dl_q = 1'b0, idx0 = 1'b0, m_ok = 1'b0, fok = 1'b0;
    reg   [7:0] f_w = 8'd0, f_h = 8'd0, f_spd = 8'd0, ld_hi = 8'd0;
    reg   [2:0] f_fl = 3'd0;                // {1x, fixed colour, format 1}
    reg  [23:0] f_col = 24'd0;
    reg   [8:0] units = 9'd0;               // [8]: past 256 units, for good
    reg         whole = 1'b0;
    wire        hdr_ph = (ioctl_addr[26:4] == 23'd0);
    wire [10:0] pb     = {ioctl_addr[10:4] - 7'd1, ioctl_addr[3:0]};
    // format 0: 16-byte rows, packed at the bitmap's 32-byte stride
    wire  [9:0] pay_wa = f_fl[0] ? pb[10:1] : {1'b0, pb[8:4], 1'b0, pb[3:1]};
    wire        rx     = ioctl_wr & ioctl_download & idx0;

    always @(posedge clk) begin
        dl_q <= ioctl_download;
        if (ioctl_download & ~dl_q) begin
            idx0 <= (ioctl_index == 16'd0);
            if (ioctl_index == 16'd0) begin
                m_ok <= 1'b0; fok <= 1'b0; units <= 9'd0; whole <= 1'b0;
            end
        end
        if (rx) begin
            if (hdr_ph) case (ioctl_addr[3:0])
                4'd0:  m_ok <= (ioctl_dout == 8'h4D);            // 'M'
                4'd1:  m_ok <= m_ok & (ioctl_dout == 8'h44);     // 'D'
                4'd2:  m_ok <= m_ok & (ioctl_dout == 8'h4C);     // 'L'
                4'd3:  m_ok <= m_ok & (ioctl_dout == 8'h31);     // '1'
                4'd4:  f_w  <= ioctl_dout;
                4'd5:  f_h  <= ioctl_dout;
                4'd6:  begin fok <= (ioctl_dout <= 8'd1); f_fl[0] <= ioctl_dout[0]; end
                4'd7:  f_fl[2:1] <= ioctl_dout[1:0];
                4'd8:  f_col[23:16] <= ioctl_dout;
                4'd9:  f_col[15:8]  <= ioctl_dout;
                4'd10: f_col[7:0]   <= ioctl_dout;
                4'd11: f_spd <= ioctl_dout;
                default: ;                                       // 12..15 reserved
            endcase
            else begin
                if (~ioctl_addr[0]) ld_hi <= ioctl_dout;
                units <= {units[8] | (ioctl_addr[26:12] != 15'd0), ioctl_addr[11:4] - 8'd1};
                whole <= (ioctl_addr[3:0] == 4'd15);
            end
        end
        if (rx & ~hdr_ph & m_ok & fok & ioctl_addr[0])
            logo_rom[{1'b1, pay_wa}] <= {ld_hi, ioctl_dout};
    end
    assign hdr     = {3'd0, whole & ~units[8], units[7:0], m_ok & fok, f_fl[2], f_fl[1], f_fl[0], f_h, f_w};
    assign hdr_col = {f_spd, f_col};

    // ---- the firmware's registers --------------------------------------------
    reg  [11:0] x0, x1, y0, y1;
    reg  [23:0] rgb;
    reg         user, x2, on;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x0 <= 12'd0; x1 <= 12'd0; y0 <= 12'd0; y1 <= 12'd0;
            rgb <= 24'd0; user <= 1'b0; x2 <= 1'b0; on <= 1'b0;
        end else if (we) case (waddr)
            7'h65: {y0, x0} <= wdata[23:0];
            7'h66: {y1, x1} <= wdata[23:0];
            7'h67: {on, x2, user, rgb} <= wdata[26:0];
            default: ;
        endcase
    assign logo_rgb = rgb;

    // ---- the pixels: idle_logo's three stages --------------------------------
    wire [11:0] hq = h_pos - LOGO_QX_LEAD;
    wire [11:0] hx = hq - x0;
    wire [11:0] vy = v_pos - y0;
    reg         s0_in, s1_in;
    reg   [7:0] s0_lx;
    reg   [5:0] s0_ly;
    reg   [3:0] s1_sel;
    reg  [15:0] rom_q;
    always @(posedge clk) rom_q <= logo_rom[{user, s0_ly, s0_lx[7:4]}];
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            s0_in <= 1'b0; s1_in <= 1'b0; s0_lx <= 8'd0; s0_ly <= 6'd0; s1_sel <= 4'd0;
            logo_on <= 1'b0;
        end else begin
            s0_in   <= vis && on && hq >= x0 && hq < x1 && v_pos >= y0 && v_pos < y1;
            s0_lx   <= x2 ? hx[8:1] : hx[7:0];
            s0_ly   <= x2 ? vy[6:1] : vy[5:0];
            s1_in   <= s0_in;
            s1_sel  <= s0_lx[3:0];
            logo_on <= s1_in && rom_q[~s1_sel];
        end
endmodule

`default_nettype wire
