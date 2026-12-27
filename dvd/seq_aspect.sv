// =============================================================================
// dvd/seq_aspect.sv -- a DVD-VR recording's display aspect, put into its own video headers
// =============================================================================
// A recorder writes the aspect in its index (VR_MANGR.IFO) and often leaves the stream saying
// 4:3 (docs/dvd_vr.md). The Main patches the sector it serves (main/support/dvd/dvd_vr.cpp);
// for an image the core reads itself, this patches the video ES between ps_demux and the
// decoder: the byte after 00 00 01 B3 and the two sizes (its fourth) holds
// aspect_ratio_information in its top nibble, and it is replaced while force_asp is not 0.
//
// force_asp is the reader's lin_asp: it changes when the reader's cache has given out the last
// byte of the recording before, so up to a FIFO's worth (16 bytes) of that recording is still
// on its way here. No sequence header can be in it: a header is followed by its picture.
//
// Combinational on the byte; the state moves on `take` (valid and ready). force_asp = 0 is a
// wire. Gate: bench/dvd/run_seq_aspect.sh; seam: tools/check_vr_map_wiring.py.
// =============================================================================
`default_nettype none
module seq_aspect (
    input  wire       clk,
    input  wire       rst_n,          // the pipe reset: a new stream position
    input  wire [1:0] force_asp,      // 0 leave alone; else aspect_ratio_information
    input  wire [7:0] in_byte,
    input  wire       take,           // this byte moves on
    output wire [7:0] out_byte
);
    reg [1:0] zeros;                  // zero bytes in a row, to 2
    reg       one;                    // 00 00 01 just passed
    reg [2:0] cnt;                    // bytes since the B3: 1..4, 0 = not in a header
    assign out_byte = (cnt == 3'd4 && force_asp != 2'd0) ? {2'b00, force_asp, in_byte[3:0]}
                                                         : in_byte;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            zeros <= 2'd0; one <= 1'b0; cnt <= 3'd0;
        end else if (take) begin
            zeros <= (in_byte != 8'd0) ? 2'd0 : (zeros == 2'd2) ? 2'd2 : zeros + 2'd1;
            one   <= (zeros == 2'd2) && (in_byte == 8'd1);
            cnt   <= (one && in_byte == 8'hB3) ? 3'd1 :
                     (cnt == 3'd0 || cnt == 3'd4) ? 3'd0 : cnt + 3'd1;
        end
endmodule
`default_nettype wire
