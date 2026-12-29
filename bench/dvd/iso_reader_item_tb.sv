`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_item_tb.sv -- a raw CD image's PLAY ITEMS (docs/firmware_model.md 4r): the reader starts
// at an exact sector, hands out exactly the item's Form-2 payload and parks with it_end_o up.
//
// The image is made here: every payload byte is a hash of (sector, offset), so a byte from any
// other place is wrong. The firmware mounts it (its mount walk picks raw mode); the bench then
// writes the item words itself, in the firmware's place. +OFS=44 puts a RIFF-sized header first; +ARM=<name> runs one arm.
//   mount   no item: the whole file, then parked
//   itema/b every phase of the 2352/2048 beat, lengths 1..5, forward and back
//   back    straight on into the next sector: the item after this one, and nothing dropped
//   cut     an item started while another plays: only the new one's bytes from the ack on
//   seek    a user's seek inside an item: parks at the same last sector
//   wins    a user's seek raised after an item's go and before its ack: not an item's start
//   clear   end 0: plays to the end of the file
`timescale 1ns/1ps
module iso_reader_item_tb;
    localparam integer NS = 260;
    reg clk = 0, rst_n = 0, start = 0;  always #5 clk = ~clk;
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;
    reg  [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire [7:0]  sdat;  wire sval, seek_ack, it_end, it_start, raw, lin_ok;
    reg         seek = 0;  reg [31:0] seek_to = 0;  reg busy = 0;
    integer ofs = 0, fsz, errs = 0, i, j, a, b, n;
    always @(posedge clk) busy <= ($random & 7) == 0;

    function [7:0] hash(input integer s, input integer o);
        hash = s * 151 + (s >> 8) * 7 + o * 29 + (o >> 8) * 83; endfunction
    function f2(input integer s); f2 = s % 23 != 5; endfunction     // Form-1 sectors in between: dropped
    function [7:0] rd(input integer p);
        integer s, o; begin
            s = (p - ofs) / 2352; o = (p - ofs) % 2352;
            if (p >= fsz) rd = 8'hEE;
            else if (p < ofs) rd = p == 0 ? "R" : p == 1 ? "I" : p == 2 ? "F" : p == 3 ? "F" :
                                  p == 8 ? "C" : p == 9 ? "D" : p == 10 ? "X" : p == 11 ? "A" : 8'h00;
            else if (o < 12) rd = (o == 0 || o == 11) ? 8'h00 : 8'hFF;
            else if (o == 15) rd = 8'd2;
            else if (o == 18 || o == 22) rd = f2(s) ? 8'h64 : 8'h08;
            else if (o < 24) rd = 8'd0;
            else rd = hash(s, o);
        end endfunction

    `include "bench/dvd/reader_fw.svh"
    // the window: the firmware's until the mount is done, then the bench's
    reg         tb_own = 0, ts = 0, tw = 0;  reg [13:2] ta = 0;  reg [31:0] td = 0;
    wire        w_ack;  wire [31:0] w_rd;
    assign rfw_ack = tb_own ? 1'b0 : w_ack;  assign rfw_rdata = w_rd;
    dvd_iso_reader dut (
        .rw_stb(tb_own ? ts : rfw_stb), .rw_we(tb_own ? tw : rfw_we), .rw_addr(tb_own ? ta : rfw_addr),
        .rw_wdata(tb_own ? td : rfw_wdata), .rw_ack(w_ack), .rw_rdata(w_rd), .fw_open(rfw_open), .fw_bad(rfw_bad),
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size({32'd0, fsz}),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(seek), .seek_rbn(seek_to), .seek_tm_req(1'b0),
        .seek_ack(seek_ack), .flat_seek_en(1'b0), .lin_seek_ok_o(lin_ok),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0), .menu_btns_armed(1'b0),
        .it_end_o(it_end), .it_start_o(it_start), .raw_mode_o(raw),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(sdat), .stream_valid(sval), .busy(busy));

    integer m = 0, bc = 0, w = 0;  reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; w <= $random & 63; m <= 1; end end
        1: if (w != 0) w <= w - 1; else begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rd(rlba * 2048 + bc); bc <= bc + 1; if (bc == 2047) m <= 2; end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    // the expected stream: (es, eo) steps over the Form-2 payloads of es..ee; `sync` lets a user's
    // seek land where it lands (the first whole sector it meets), then exact again
    integer es = 0, eo = 24, ee = NS - 1, got = 0, starts = 0;  reg sync = 0;  reg on = 0;
    integer k, few = 999;             // +FEW=n: n turns of each loop, stop at the first error (--red)
    reg [8*8:1] tag_s;
    task bad(input [30*8:1] what, input integer x, input integer y);
        begin if (errs < 8) $display("FAIL: %0s %0s: %0d / %0d", tag_s, what, x, y); errs = errs + 1; if (few != 999) $fatal(1, "FAIL (first)"); end endtask
    task arm(input integer s, input integer e); begin es = s; eo = 24; ee = e; got = 0; end endtask
    always @(negedge clk) if (it_start) starts = starts + 1;
    always @(negedge clk) if (on) begin
        if (sval) begin
            if (sync) begin                       // find the landing: within 4 sectors of the ask
                k = es; while (k < es + 4 && !(f2(k) && hash(k, 24) === sdat)) k = k + 1;
                es = k; sync = 0;
            end
            while (es <= ee && !f2(es)) es = es + 1;
            if (es > ee) bad("byte past the end", es, eo);
            else if (sdat !== hash(es, eo)) bad("byte", es, eo);
            got = got + 1; eo = eo + 1;
            if (eo == 2348) begin eo = 24; es = es + 1; end
        end
    end
    task wr(input [10:0] k, input [31:0] v); begin
        @(negedge clk); ts = 1; tw = 1; ta = {1'b1, k}; td = v; i = 0;
        while (!w_ack && i < 100) begin @(negedge clk); i = i + 1; end
        ts = 0; tw = 0; if (i == 100) bad("window write not acked", k, 0); @(negedge clk); end endtask
    task setup(input integer s, input integer e);    // the firmware's sum, 4r
        integer p; begin
            p = s * 2352 + ofs;
            wr(11'h40C, e < 0 ? 0 : (((e + 1) * 2352 + ofs - 1) >> 11) + 1);
            wr(11'h40F, (p & 2047) ? 2352 - (p & 2047) : 0);
            wr(11'h404, p >> 11);
        end endtask
    task ack; begin i = 0; while (!seek_ack && i < 200000) begin @(negedge clk); i = i + 1; end
        if (i == 200000) begin bad("seek never taken", 0, 0); $fatal(1, "FAIL"); end end endtask
    task done(input integer e); begin
        i = 0; while (!it_end && i < 60000) begin @(negedge clk); i = sval ? 0 : i + 1; end
        if (!it_end) begin bad("never parked", es, e); $fatal(1, "iso_reader_item_tb: FAIL (stalled)"); end
        repeat (300) @(negedge clk);
        while (es <= ee && !f2(es)) es = es + 1;
        if (es != ee + 1 || eo != 24) bad("stopped early", es, eo);
        if (!it_end) bad("it_end fell", 0, 0);
    end endtask
    task item(input integer s, input integer e); begin
        setup(s, e); ack; arm(s, e < 0 ? NS - 1 : e); on = 1; @(negedge clk); done(e); end endtask

    reg [8*8:1] arm_s;
    initial begin
        if (!$value$plusargs("OFS=%d", ofs)) ofs = 0;
        if (!$value$plusargs("FEW=%d", few)) few = 999;
        if (!$value$plusargs("ARM=%s", arm_s)) $fatal(1, "+ARM");
        tag_s = arm_s;
        fsz = (arm_s == "mount" ? 60 : NS) * 2352 + ofs;
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        on = arm_s == "mount"; arm(0, 59);
        @(negedge clk); start = 1; @(negedge clk); start = 0;
        if (on) done(59); else while (!sval) @(negedge clk);
        if (!raw || starts != 0) bad("raw mode / starts", raw, starts);
        repeat (50) @(negedge clk);  tb_own = 1;
        // the JOB word shows the park
        ta = 12'h800; ts = 1; tw = 0; @(negedge clk); while (!w_ack) @(negedge clk);
        if (w_rd[31:28] !== {3'b000, on}) bad("JOB word", w_rd[31:28], on); ts = 0;
        case (arm_s)
        "mount": ;
        "itema", "itemb": for (j = arm_s == "itemb" ? 64 : 0; j < (arm_s == "itemb" ? 128 : 64) && (j & 63) < few; j = j + 1) begin
            a = (j * 47 + 3) % 128 + 128 * (j & 1); b = a + j % 5; if (b >= NS) b = NS - 1;
            starts = 0; item(a, b);
            if (starts != 1) bad("it_start pulses", j, starts);
        end
        "back": for (j = 0; j < 30 && j < few; j = j + 1) item(100 + 3 * j, 102 + 3 * j);
        "cut": for (j = 0; j < 20 && j < few; j = j + 1) begin
            setup(j, j + 60); ack; arm(j, j + 60); on = 1; repeat (1 + (j * 1013) % 20000) @(negedge clk);
            setup(200 - j, 203 - j); if (!seek_ack) ack; arm(200 - j, 203 - j); @(negedge clk); done(203 - j);
        end
        "seek": for (j = 0; j < 12 && j < few; j = j + 1) begin
            setup(100, 124); ack; arm(100, 124); on = 1; repeat (10000) @(negedge clk);
            n = 108 + j; starts = 0;
            seek_to = (n * 2352 + ofs) >> 11; seek = 1; @(negedge clk); seek = 0; if (!seek_ack) ack;
            arm(n - 1, 124); sync = 1; @(negedge clk); done(124);
            if (starts != 0) bad("a user's seek pulsed it_start", starts, 0);
        end
        "wins": for (j = 0; j < 12 && j < few; j = j + 1) begin
            // a read in flight holds the ack off: the seek comes in between
            setup(20, 80); ack; arm(20, 80); on = 1; repeat (5000) @(negedge clk);
            while (m != 1 || w < 40) @(negedge clk);
            starts = 0; n = 60 + j; setup(70, 80);
            if (seek_ack) bad("bench: the ack came first", j, 0);
            seek_to = (n * 2352 + ofs) >> 11; seek = 1; @(negedge clk); seek = 0; if (!seek_ack) ack;
            arm(n - 1, 80); sync = 1; @(negedge clk); done(80);
            if (starts != 0) bad("it_start on the user's seek", starts, 0);
        end
        "clear": begin item(230, 235); item(245, -1); item(180, -1); end
        default: $fatal(1, "+ARM");
        endcase
        if (errs != 0) $fatal(1, "iso_reader_item_tb: FAIL (%0d)", errs);
        $display("ISO_READER_ITEM_TB: PASS"); $finish;
    end
endmodule
