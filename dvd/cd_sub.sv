// cd_sub.sv -- a VCD/SVCD's subtitles between the demux, the player firmware and spu_decode
// (docs/vcd_svcd.md 3e, dvd/fw/pbsub.h).
//
// An SVCD's subtitle (OGT) and a CVD's are bitmaps like a DVD's, coded differently. The firmware
// takes them byte by byte, writes each as a DVD subtitle unit, and spu_decode shows it. With `cd`
// low all of this is out of the way: the demux's bytes go straight to spu_decode.
//
// In: one byte waits in `box` until the firmware flips OUT_SUB's pop bit; the demux is held
// meanwhile (d_ready). The PTS needs no copy: while a PES's first byte waits, its next one holds the
// demux in the same PES (a one-byte PES carries nothing).
// Out: one byte each time the firmware flips OUT_SUB's push bit. spu_decode takes every byte.
`default_nettype none
module cd_sub (
    input  wire        clk,
    input  wire        rst_n,       // the pipe's: a jump empties the box
    input  wire        cd,          // a raw CD image is mounted
    // ps_demux
    input  wire  [7:0] d_byte,
    input  wire        d_valid,
    input  wire        d_first,
    input  wire        d_last,
    input  wire [32:0] d_pts,
    input  wire        d_pts_valid,
    output wire        d_ready,
    // the firmware
    output wire [31:0] in_sub,      // {waiting, first, pts valid, last, 19'd0, pts[32], byte}
    input  wire [11:0] out_sub,     // {pts[32], pop, push, first, byte}
    input  wire [31:0] out_pts,
    // spu_decode
    output wire  [7:0] s_byte,
    output wire        s_valid,
    output wire        s_first,
    output wire [32:0] s_pts,
    output wire        s_pts_valid
);
    reg  [9:0] box;                 // {first, last, byte}
    reg        full, pop_q, push_q;
    assign d_ready = ~cd | ~full;
    // the two bits are followed through every flush: a change must never be made up by one
    always @(posedge clk) begin
        pop_q  <= out_sub[10];
        push_q <= out_sub[9];
    end
    always @(posedge clk or negedge rst_n)
        if (!rst_n)                      full <= 1'b0;
        else if (cd & d_valid & ~full) begin
            full <= 1'b1;
            box  <= {d_first, d_last, d_byte};
        end else if (~cd | (pop_q ^ out_sub[10])) full <= 1'b0;
    assign in_sub = {full, box[9], d_pts_valid, box[8], 19'd0, d_pts[32], box[7:0]};

    assign s_byte      = cd ? out_sub[7:0]            : d_byte;
    assign s_valid     = cd ? push_q ^ out_sub[9]     : d_valid;
    assign s_first     = cd ? out_sub[8]              : d_first;
    assign s_pts       = cd ? {out_sub[11], out_pts}  : d_pts;
    assign s_pts_valid = cd ? out_sub[8]              : d_pts_valid;
endmodule
`default_nettype wire
