// fw_xmem_bm.svh -- a behavioural dvd/fw_xmem.sv CPU port for the CPU benches: the XMEM
// image from +XHEX=<file.xhex> (tools/fw_mif.py --xhex), served from one 32-byte line that
// a miss refills in 4 beats, the first +XLAT=<n> cycles after the request (default 10:
// f2sdram's round trip at 27 MHz plus the arbiter, rounded up), then one beat a cycle;
// each word is acked as soon as its beat is in. The real port, the copy and the arbiter are
// proven in run_fw_xmem.sh; this model gives the firmware benches the same timing shape.
// The includer declares clk and connects x_stb/x_addr/x_ack/x_data to fw_cpu_sys.
    wire        x_stb;  wire [15:2] x_addr;
    reg         x_ack = 1'b0;  reg [31:0] x_data = 32'd0;
    reg  [31:0] xm_img [0:16383];
    reg  [10:0] xm_tag = 0;  reg xm_tv = 0, xm_fill = 0;  reg [7:0] xm_have = 0;
    integer     xm_lat = 10, xm_t = 0, xm_beat = 0, xm_miss = 0, xm_k;
    reg [1023:0] xm_hex;
    initial begin
        for (xm_k = 0; xm_k < 16384; xm_k = xm_k + 1) xm_img[xm_k] = 32'd0;
        if ($value$plusargs("XHEX=%s", xm_hex)) $readmemh(xm_hex, xm_img);
`ifdef FW_XHEX_DEF
        else $readmemh(`FW_XHEX_DEF, xm_img);   // the includer's default image
`endif
        if (!$value$plusargs("XLAT=%d", xm_lat)) xm_lat = 10;
    end
    always @(posedge clk) begin
        x_ack <= 1'b0;
        if (xm_fill) begin
            xm_t <= xm_t + 1;
            if (xm_t >= xm_lat + xm_beat) begin
                xm_have[2 * xm_beat] <= 1'b1; xm_have[2 * xm_beat + 1] <= 1'b1;
                xm_beat <= xm_beat + 1;
                if (xm_beat == 3) xm_fill <= 1'b0;
            end
        end
        if (x_stb && !x_ack && xm_tv && xm_tag == x_addr[15:5] && xm_have[x_addr[4:2]]) begin
            x_ack <= 1'b1; x_data <= xm_img[x_addr[15:2]];
        end else if (x_stb && !x_ack && !xm_fill && !(xm_tv && xm_tag == x_addr[15:5])) begin
            xm_tag <= x_addr[15:5]; xm_tv <= 1'b1; xm_have <= 8'd0;
            xm_fill <= 1'b1; xm_t <= 0; xm_beat <= 0; xm_miss <= xm_miss + 1;
        end
    end
