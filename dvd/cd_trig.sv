// cd_trig.sv -- a VCD/SVCD's Auto Pause: which picture a triggered sector belongs to
// (docs/firmware_model.md 4s).
//
// The reader pulses `trig` as a sector with the submode's trigger bit leaves its cache. The next
// video time out of the demux is taken as the picture's. The FIFO between the two can make that one
// picture early; the specification allows ten. The firmware reads {count, time} and pauses when the
// clock gets there (dvd/fw/pbc.h). The count is 0 after a flush and never again until the next.
`default_nettype none
module cd_trig (
    input  wire        clk,
    input  wire        rst_n,       // the pipe's: a jump forgets them
    input  wire        trig,
    input  wire [12:0] pts,         // the demux's video PTS [23:11]
    input  wire        pts_valid,
    output wire [16:0] mark         // {count, time}
);
    reg        arm;
    reg  [3:0] n;
    reg [12:0] t;
    assign mark = {n, t};
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin arm <= 1'b0; n <= 4'd0; t <= 13'd0; end
        else begin
            if (arm && pts_valid) begin
                n <= (&n) ? 4'd1 : n + 4'd1;
                t <= pts;
            end
            arm <= trig | (arm & ~pts_valid);
        end
endmodule
`default_nettype wire
