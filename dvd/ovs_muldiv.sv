/*
 * ovs_muldiv.sv — serial q = round(a*b/c) or floor(a*b/c), for the overscan geometry
 *
 * DVD-FORK (docs/overscan.md §3). One small sequential unit instead of three dividers: the
 * geometry is quasi-static (it changes on an OSD edit or a sequence header), so ~40 cycles per
 * operation on clk_sys is free. Shift-add multiply (12 cycles), then a restoring divide of
 * the 26-bit numerator (26 cycles).
 *
 *   rnd = 1:  q = floor((2ab + c) / 2c)   = round half up of ab/c
 *   rnd = 0:  q = floor( 2ab      / 2c)   = floor(ab/c)
 *
 * `ovf` is set when c == 0 or the quotient does not fit 13 bits; q then saturates to all
 * ones. Nothing is truncated silently: ovs_geom turns ovf into its `bad` flag.
 * `done` is a one-cycle pulse; `start` is ignored while busy.
 */

`default_nettype none

module ovs_muldiv (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        rnd,
    input  wire [11:0] a,
    input  wire [11:0] b,
    input  wire [12:0] c,
    output reg         busy,
    output reg         done,
    output reg  [12:0] q,
    output reg         ovf
);

localparam [1:0] S_IDLE = 2'd0, S_MUL = 2'd1, S_DIV = 2'd2;

reg  [1:0]  st;
reg  [4:0]  cnt;
reg  [11:0] ma;          // multiplier, shifted right
reg  [25:0] mb;          // multiplicand, shifted left
reg  [25:0] acc;         // product, then numerator, then quotient (shifted in from the LSB)
reg  [14:0] rem;
reg  [13:0] d;           // 2c
reg         r_rnd;
reg  [12:0] r_c;

wire [14:0] rem_sh  = {rem[13:0], acc[25]};
wire        q_bit   = (rem_sh >= {1'b0, d});
wire [14:0] rem_nx  = q_bit ? (rem_sh - {1'b0, d}) : rem_sh;

always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        st <= S_IDLE; busy <= 1'b0; done <= 1'b0; q <= 13'd0; ovf <= 1'b0;
        cnt <= 5'd0; ma <= 12'd0; mb <= 26'd0; acc <= 26'd0; rem <= 15'd0; d <= 14'd0;
        r_rnd <= 1'b0; r_c <= 13'd0;
    end else begin
        done <= 1'b0;
        case (st)
        S_IDLE:
            if (start) begin
                ma <= a; mb <= {14'd0, b}; acc <= 26'd0;
                r_rnd <= rnd; r_c <= c; d <= {c, 1'b0};
                cnt <= 5'd11; busy <= 1'b1; st <= S_MUL;
            end
        S_MUL: begin
            if (ma[0]) acc <= acc + mb;
            ma <= {1'b0, ma[11:1]};
            mb <= {mb[24:0], 1'b0};
            cnt <= cnt - 5'd1;
            if (cnt == 5'd0) begin
                // the last partial product is added this cycle; the numerator is formed
                // on the first S_DIV cycle below (acc is not final until then)
                st  <= S_DIV;
                cnt <= 5'd26;
                rem <= 15'd0;
            end
        end
        S_DIV: begin
            if (cnt == 5'd26) begin
                // numerator: 2ab (+ c when rounding). ab < 2^24, so 2ab + c < 2^26.
                acc <= {acc[24:0], 1'b0} + (r_rnd ? {13'd0, r_c} : 26'd0);
                cnt <= cnt - 5'd1;
            end else begin
                rem <= rem_nx;
                acc <= {acc[24:0], q_bit};
                if (cnt == 5'd0) begin
                    busy <= 1'b0; done <= 1'b1; st <= S_IDLE;
                    if (r_c == 13'd0 || acc[24:12] != 13'd0) begin
                        ovf <= 1'b1; q <= 13'h1FFF;
                    end else begin
                        ovf <= 1'b0; q <= {acc[11:0], q_bit};
                    end
                end
                cnt <= cnt - 5'd1;
            end
        end
        default: st <= S_IDLE;
        endcase
    end

endmodule

`default_nettype wire
