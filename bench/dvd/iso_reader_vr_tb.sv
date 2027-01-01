`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_vr_tb.sv -- a DVD recorder disc's image (UDF, DVD_RTAV) played by the reader and
// the player firmware alone, no help from the Main (docs/firmware_model.md 4q, dvd/fw/rd_vr.h).
//
// The image and what a correct reader must serve come from tools/vr_fixture.py: +DIR names one
// variant's directory (disc.img, expected.bin, and facts.txt, which run_vr_map.sh makes from its
// manifest). reader -> ps_stream_fifo -> ps_demux -> seq_aspect as in emu.sv, beside a second
// demux fed expected.bin itself: the two video streams must be the same bytes, which is the
// aspect patch at the right headers and nowhere else. The reader's own bytes are the disc's,
// so they equal expected.bin except in an aspect nibble. toc_store holds the track table.
//   +MODE=play   end to end, once
//   +MODE=seek   a seek to every sector in a scattered order while it streams, each landing
//                followed for a few sectors, then to the end
//   +MODE=stop   nothing to play: iso_error, the recordings left out counted, no stream
//   +MODE=flat   not a recorder's disc: the image streams from sector 0 as it always did
`timescale 1ns/1ps
module iso_reader_vr_tb;
    localparam integer MAXB = 1 << 21;
    reg clk = 0, rst_n = 0, start = 0;
    wire [31:0] sd_lba;  wire sd_rd;
    reg         sd_ack = 0, sd_buff_wr = 0;
    reg  [13:0] sd_buff_addr = 0;  reg [7:0] sd_buff_dout = 0;
    wire [7:0]  stream_data;  wire stream_valid;
    wire        toc_w, seek_ack, lin_ok;  wire iso_mode = dut.iso_mode, iso_error = dut.iso_error;  wire [2:0] toc_wk;  wire [1:0] lin_asp;
    wire [31:0] lin_blk;
    reg         seek = 0;  reg [31:0] seek_to = 0;
    always #5 clk = ~clk;
    reg [7:0] img [0:MAXB-1], exp [0:MAXB-1];  reg [31:0] img_n = 0;  integer exp_n = 0;
    integer pos0 = 0;                              // the sector the stream starts at

    `include "bench/dvd/reader_fw.svh"
    wire fifo_af;
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .toc_w(toc_w), .toc_wk(toc_wk), .lin_asp(lin_asp),
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b1),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size({32'd0, img_n}),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0), .jump_pulse(1'b0),
        .seek_pulse(1'b0), .seek_rbn_pulse(seek), .seek_rbn(seek_to), .seek_tm_req(1'b0),
        .seek_ack(seek_ack), .flat_seek_en(1'b1), .lin_seek_ok_o(lin_ok), .lin_blk_o(lin_blk),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .menu_btns_armed(1'b0),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(fifo_af));

    // ---- the pipe, as emu.sv has it, reset by a mount and a seek
    reg  pipe_rst_n = 0;
    always @(posedge clk) pipe_rst_n <= rst_n && !start && !seek_ack;
    wire [7:0] fb, vb, sb;  wire fv, fr, vv;
    reg  vr = 0;
    always @(posedge clk) vr <= ($random & 3) != 0;
    ps_stream_fifo fifo (.clk(clk), .rst_n(pipe_rst_n), .wr_data(stream_data), .wr_en(stream_valid),
        .almost_full(fifo_af), .out_byte(fb), .out_valid(fv), .out_ready(fr));
    ps_demux dmx (.it_end(1'b0), .vid_sid(2'd0), .sp_cd(1'b0), .sp_ready(1'b1),
    .clk(clk), .rst_n(pipe_rst_n), .in_byte(fb), .in_valid(fv), .in_ready(fr),
        .aud_track(3'd0), .aud_drop(1'b0), .aud_realign(1'b0), .sp_track(5'd0), .sp_enable(1'b0),
        .aud_ready(1'b1), .pci_enable(1'b0), .dsi_enable(1'b0), .jn_en(1'b0), .jn_go(1'b0),
        .vid_byte(vb), .vid_valid(vv), .vid_ready(vr));
    seq_aspect sa (.clk(clk), .rst_n(pipe_rst_n), .force_asp(lin_asp), .in_byte(vb),
        .take(vv & vr), .out_byte(sb));
    // ---- the reference: expected.bin from the same place through a demux of its own
    wire [7:0] rb;  wire rr, rv;  integer rp = 0;
    ps_demux ref_dmx (.it_end(1'b0), .vid_sid(2'd0), .sp_cd(1'b0), .sp_ready(1'b1),
    .clk(clk), .rst_n(pipe_rst_n), .in_byte(exp[rp]), .in_valid(rp < exp_n), .in_ready(rr),
        .aud_track(3'd0), .aud_drop(1'b0), .aud_realign(1'b0), .sp_track(5'd0), .sp_enable(1'b0),
        .aud_ready(1'b1), .pci_enable(1'b0), .dsi_enable(1'b0), .jn_en(1'b0), .jn_go(1'b0),
        .vid_byte(rb), .vid_valid(rv), .vid_ready(1'b1));
    always @(posedge clk)
        if (!pipe_rst_n) rp <= pos0 * 2048; else if (rp < exp_n && rr) rp <= rp + 1;

    wire [48:0] rdata;  reg [9:0] raddr = 0;  wire tv;  wire [1:0] kind;  wire [10:0] n_ent;  wire [31:0] tot;
    toc_store store (.clk(clk), .rst_n(rst_n), .ioctl_download(1'b0), .ioctl_wr(1'b0), .ioctl_addr(27'd0),
        .ioctl_dout(8'd0), .ioctl_index(16'd0), .fw_w(toc_w && !toc_wk[2]), .fw_wk(toc_wk[1:0]), .fw_wdata(rfw_wdata),
        .mount(start), .toc_valid(tv), .kind(kind), .n_ent(n_ent), .total_blk(tot), .raddr(raddr), .rdata(rdata),
        .fw_start(32'd0), .fw_end(32'd0), .fw_trk(32'd0), .fw_echo(4'd0), .fw_fire(1'b0), .fw_fire_end(1'b0));
    integer prot = -1;
    always @(posedge clk) if (toc_w && toc_wk == 3'd4) prot = rfw_wdata;

    // ---- the drive
    integer m = 0, bc = 0, w = 0, tail_reads = 0;  reg [31:0] rlba = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd) begin rlba <= sd_lba; bc <= 0; w <= $random & 63; m <= 1; end end
        1: if (w != 0) w <= w - 1; else begin sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
               sd_buff_dout <= rlba * 2048 + bc < img_n ? img[rlba * 2048 + bc] : 8'h00;
               bc <= bc + 1; if (bc == 2047) m <= 2; end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    // ---- scoring
    integer errs = 0, sp = 0, asp_n = 0, es_n = 0, got = 0;
    reg [7:0] qa [0:MAXB-1], qb [0:MAXB-1];  integer na = 0, nb = 0, nc = 0;
    reg flat = 0;
    task bad(input [40*8:1] what, input integer a, input integer b, input integer c);
        begin if (errs < 6) $display("FAIL %0s: %0d got %h expected %h", what, a, b, c); errs = errs + 1; end
    endtask
    always @(posedge clk) begin
        if (start || seek_ack) sp = pos0 * 2048;
        else if (stream_valid) begin
            got = got + 1;
            if (flat) begin if (stream_data !== img[sp]) bad("flat byte", sp, stream_data, img[sp]); end
            else if (sp >= exp_n) bad("byte past the end", sp, stream_data, 0);
            else if (stream_data !== exp[sp]) begin
                if (stream_data[3:0] === exp[sp][3:0] && exp[sp][7:4] === 4'd3 && exp[sp-4] === 8'hB3) asp_n = asp_n + 1;
                else bad("byte", sp, stream_data, exp[sp]);
            end
            sp = sp + 1;
        end
        if (!pipe_rst_n) begin na = 0; nb = 0; nc = 0; end
        if (pipe_rst_n && vv && vr) begin qa[na] = sb; na = na + 1; end
        if (pipe_rst_n && rv)       begin qb[nb] = rb; nb = nb + 1; end
        while (nc < na && nc < nb) begin
            if (qa[nc] !== qb[nc]) bad("video ES byte", nc, qa[nc], qb[nc]);
            nc = nc + 1; es_n = es_n + 1;
        end
    end

    reg [1023:0] dir;  reg [63:0] mode;
    integer f, i, j, n_toc, x_prot, x_tot, a, b, c, n16;
    task settle(input integer want);                  // until sp reaches it, bounded
        begin i = 0; while (sp < want && i < 150_000) begin @(posedge clk); i = i + 1; end
              if (sp < want) begin bad("stalled at", sp, sp, want); $fatal(1, "iso_reader_vr_tb: FAIL (stalled)"); end end
    endtask
    initial begin
        if (!$value$plusargs("DIR=%s", dir) || !$value$plusargs("MODE=%s", mode)) $fatal(1, "+DIR and +MODE");
        f = $fopen({dir, "/disc.img"}, "rb"); img_n = $fread(img, f); $fclose(f);
        f = $fopen({dir, "/expected.bin"}, "rb"); if (mode != "stop" && mode != "flat") exp_n = $fread(exp, f); $fclose(f);
        if (img_n < 32'd300000 || (exp_n == 0 && (mode == "play" || mode == "seek"))) $fatal(1, "bench invalid: no fixture");
        flat = mode == "flat";
        repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);
        @(negedge clk); start = 1; @(negedge clk); start = 0;
        i = 0; while (!(flat ? sp >= 4096 : mode == "stop" ? iso_error : sp > 0) && i < 12_000_000) begin @(posedge clk); i = i + 1; end
        $display("%0s %0s: %0d cycles to the first byte or the verdict", dir, mode, i);
        if (flat) begin
            if (sp < 4096 || iso_mode) bad("flat: streamed", 0, sp, 4096);
            if (tv) bad("flat: a table", 0, 1, 0);
        end else begin
            f = $fopen({dir, "/facts.txt"}, "r");     // left out, total, entries, then start blk10 flag
            if ($fscanf(f, "%d %d %d %d", x_prot, x_tot, n_toc, n16) != 4) $fatal(1, "bench invalid: facts.txt");
            if (prot !== x_prot) bad("recordings left out", 0, prot, x_prot);
            if (mode == "stop") begin
                repeat (20000) @(posedge clk);
                if (!iso_error || !iso_mode || got != 0 || tv) bad("stop: error/mode/bytes", iso_error, iso_mode, got);
            end else begin
                if (!tv || kind !== 2'd1 || n_ent !== n_toc || tot !== x_tot) bad("table header", kind, n_ent, n_toc);
                for (j = 0; j < n_toc; j = j + 1) begin
                    if ($fscanf(f, "%d %d %d", a, b, c) != 3) $fatal(1, "bench invalid: facts.txt");
                    raddr = j; @(posedge clk); @(posedge clk); #1;
                    if (rdata !== {c[0], b[15:0], a[31:0]}) bad("table entry", j, rdata[31:0], a);
                end
                if (iso_mode || !lin_ok) bad("linear", 0, iso_mode, 0);
                if (mode == "seek") for (j = 0; j < 3 * x_tot; j = j + 1) begin
                    @(negedge clk);
                    pos0 = (j * 7 + j / x_tot) % x_tot; seek_to = pos0; seek = 1; @(negedge clk); seek = 0;
                    a = 0; while (!seek_ack && a < 100000) begin @(posedge clk); #1; a = a + 1; end
                    if (a == 100000) bad("seek never taken", pos0, 0, 1);
                    @(posedge clk); #1;
                    // a third are cut short, so the next seek lands on a run being fetched
                    if (j % 3 != 0) settle(pos0 * 2048 + (pos0 + 3 < x_tot ? 6144 : (x_tot - pos0) * 2048));
                    else repeat (j * 37 % 3000) @(posedge clk);
                end
                settle(exp_n);
                repeat (20000) @(posedge clk);
                if (sp != exp_n) bad("length", 0, sp, exp_n);
                if (na != nb || nc != na || na == 0) bad("video ES length", 0, na, nb);
                if (mode == "play" && asp_n != n16) bad("headers patched", 0, asp_n, n16);
            end
        end
        if (rfw_bad !== 1'b0) bad("fault", 0, rfw_bad, 0);
        $display("%0d bytes, %0d video bytes compared, %0d aspect headers", got, es_n, asp_n);
        if (errs != 0) $fatal(1, "iso_reader_vr_tb: FAIL (%0d)", errs);
        $display("ISO_READER_VR_TB: PASS"); $finish;
    end
endmodule
