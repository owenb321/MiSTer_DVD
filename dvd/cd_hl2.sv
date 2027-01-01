// cd_hl2.sv -- the second highlighted area of an SVCD subtitle (docs/vcd_svcd.md 3e).
//
// A page of SVCD subtitles may have two areas with colours of their own, one below the other: the
// two lines of a karaoke verse. The first is drawn by the DVD menu highlight (nav_pci's rectangle,
// dvd/fw/pbsub.h writes it); this is the second. Same query, same register stage as emu's hl_hit_q,
// and the colours take over from the first area's where it hits (the two do not overlap).
`default_nettype none
module cd_hl2 (
    input  wire        clk,
    input  wire        en,          // the highlight is on, this is a raw disc and no menu is up
    input  wire [31:0] w_x,         // OUT_SUB_HX: [31] there is one [29:20] first [17:8] last column
    input  wire [31:0] w_y,         // OUT_SUB_HY: [21:12] first [9:0] last line
    input  wire [31:0] w_coli,      // OUT_SUB_HC: as hl_coli
    input  wire [11:0] qx, qy,      // the subpicture query
    input  wire [31:0] coli1,       // the first area's colours
    output reg         hit,
    output wire [31:0] coli
);
    always @(posedge clk)
        hit <= en && w_x[31] && qx >= {2'b00, w_x[29:20]} && qx <= {2'b00, w_x[17:8]}
                             && qy >= {2'b00, w_y[21:12]} && qy <= {2'b00, w_y[9:0]};
    assign coli = hit ? w_coli : coli1;
endmodule
`default_nettype wire
