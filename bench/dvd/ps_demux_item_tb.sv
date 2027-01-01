// ps_demux_item_tb.sv -- the demux's half of a VCD play item (docs/firmware_model.md 4s):
// the selected video stream alone reaches the decoder, and an item's end brings out the
// last picture (one sequence end code, then the still-frame filler, once).
//   [sid]   a segment interleaving 0xE0..0xE3: only 0xE0 + vid_sid, whole, for each value
//   [dry]   it_end while bytes still trickle in (gaps up to 30 cycles): nothing until the last
//   [end]   then exactly 00 00 01 B7 and the filler, once
//   [again] the next item (a pipe reset) gets its own
//   [none]  it_end low: a dry input adds nothing
//   [torn]  the item ends inside a packet: no filler into the middle of it
`timescale 1ns/1ps
`default_nettype none
module ps_demux_item_tb;
    logic clk = 0, rst_n = 0, it_end = 0;  always #5 clk = ~clk;
    logic [1:0] sid = 0;
    logic [7:0] s [0:1023];  int n = 0, fed = 0, gap = 0, gapmax = 0, limit = 1024;
    task automatic put(input logic [7:0] b); s[n] = b; n++; endtask
    task automatic pes(input logic [7:0] id, input logic [7:0] fill, input int k);
        put(0); put(0); put(1); put(id); put(0); put(8'(k + 1)); put(8'h0F); repeat (k) put(fill); endtask
    task automatic build; n = 0;
        put(0); put(0); put(1); put(8'hBA); put(8'h21); put(0); put(1); put(0); put(1); put(8'h80); put(0); put(1);
        for (int i = 0; i < 12; i++) pes(8'hE0 + 8'(i & 3), 8'hA0 + 8'(i & 3), 5 + i);
    endtask
    wire rdy, vv;  wire [7:0] vb;
    wire val = rst_n && fed < n && fed < limit && gap == 0;
    always @(posedge clk) begin
        if (gap != 0) gap <= gap - 1;
        if (val && rdy) begin fed <= fed + 1; gap <= gapmax == 0 ? 0 : (fed * 7) % (gapmax + 1); end
    end
    ps_demux d (.clk(clk), .rst_n(rst_n), .in_byte(s[fed]), .in_valid(val), .in_ready(rdy),
        .it_end(it_end), .vid_sid(sid), .sp_cd(1'b0), .sp_ready(1'b1), .aud_track(3'd0), .aud_drop(1'b0), .aud_realign(1'b0),
        .sp_track(5'd0), .sp_enable(1'b0), .aud_ready(1'b1), .pci_enable(1'b0), .dsi_enable(1'b0),
        .jn_en(1'b1), .jn_go(1'b0), .vid_byte(vb), .vid_valid(vv), .vid_ready(1'b1));
    int nb [0:3];  int nz, other, first_z;  logic [31:0] head;
    always @(posedge clk) if (rst_n && vv) begin
        if (vb[7:2] === 6'b101000) nb[vb[1:0]]++;
        else begin if (nz < 4) head = {head[23:0], vb}; if (nz == 0) first_z = fed; nz++; if (nz > 4 && vb !== 0) other++; end
    end
    int errs = 0;
    task automatic ck(input bit ok, input string a, input string m, input int x);
        if (!ok) begin $display("FAIL: %s %s (%0d)", a, m, x); errs++; end endtask
    task automatic go(input int v, input int g, input int lim, input bit e, input int t);
        rst_n <= 0; repeat (3) @(posedge clk);
        sid = 2'(v); fed = 0; gapmax = g; gap = 0; limit = lim; nz = 0; other = 0; head = 0; first_z = -1; foreach (nb[i]) nb[i] = 0;
        it_end <= e; rst_n <= 1; repeat (t) @(posedge clk);
    endtask
    function automatic int want(input int v); want = 27 + 3 * v; endfunction
    int fl;
    initial begin
        build; fl = int'(d.VID_FLUSH_LEN) + 4;
        for (int v = 0; v < 4; v++) begin
            go(v, 0, 1024, 0, 4000);
            for (int i = 0; i < 4; i++) ck(nb[i] == (i == v ? want(i) : 0), "[sid]", $sformatf("stream %0d, selected %0d", i, v), nb[i]);
            ck(nz == 0, "[none]", "filler without an item's end", nz);
        end
        go(1, 30, 1024, 1, 6000);
        ck(first_z == n, "[dry]", "filler before the last byte", first_z);
        ck(nb[1] == want(1), "[dry]", "payload", nb[1]);
        repeat (4000) @(posedge clk);
        ck(head === 32'h000001B7, "[end]", "does not begin with a sequence end code", head);
        ck(nz == fl && other == 0, "[end]", "filler length", nz);
        go(2, 0, 1024, 1, 6000);
        ck(nz == fl && nb[2] == want(2), "[again]", "second item's filler", nz);
        go(0, 0, 21, 1, 6000);
        ck(nz == 0, "[torn]", "filler inside a packet", nz);
        if (errs != 0) $fatal(1, "ps_demux_item_tb: FAIL (%0d)", errs);
        $display("PS_DEMUX_ITEM_TB: PASS"); $finish;
    end
endmodule
`default_nettype wire
