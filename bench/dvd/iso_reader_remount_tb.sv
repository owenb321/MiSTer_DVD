`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_remount_tb.sv -- a mount on top of a firmware READ must judge the NEW disc.
//
// A firmware job's sector read sets pb_skip: the completing S_SECREAD goes straight back to
// S_FW without refilling the rbuf shadow. A mount (`start`) that lands while such a read is
// requested but not yet served (Main is single-threaded: it mounts between transfers, never
// inside one) used to leave pb_skip set, so the new disc's byte-0 read skipped ITS fetch and
// S_CHK_RAW tested the old disc's bytes: a VCD .bin mounted over an ISO that was still being
// walked was played as a flat file. The mock polls, as iso_reader_mount_tb's does, so a
// withdrawn request is lost.
//
//   [A] control: the raw image mounted from idle is detected (raw_mode)
//   [P] a plain image mounted next is not judged raw (what the old disc's bytes would say)
//   [B] the raw image mounted over a firmware READ in flight is detected too
// Since the byte-0 probe became firmware (docs/firmware_model.md 4l) it reads parse_buf, not
// rbuf, so pb_skip alone can no longer do this; the arms hold the property itself.
// The run is void ([B] cannot fail) unless pb_skip was really set when `start` landed.
`timescale 1ns/1ps
module iso_reader_remount_tb;
    reg         clk = 0, rst_n = 0, start = 0;
    reg  [63:0] file_size = 0;
    wire [31:0] sd_lba;
    wire        sd_rd;
    reg         sd_ack = 0;
    reg  [13:0] sd_buff_addr = 0;
    reg  [7:0]  sd_buff_dout = 0;
    reg         sd_buff_wr = 0;
    always #5 clk = ~clk;

    `include "bench/dvd/reader_fw.svh"
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),
        .cc_btns(1'b0), .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b0),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size(file_size),
        .title_sel(7'd0), .aud_drained(1'b1), .vbuf_empty(1'b0),
        .jump_ttn(7'd0), .jump_pgn(8'd0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .busy(1'b0)
    );

    reg     raw_img = 0;                       // which disc is in: 0 = plain bytes, 1 = raw .bin
    integer m = 0, bc = 0, poll = 0, w, errs = 0;
    reg [31:0] rlba = 0;
    function [7:0] img(input [31:0] lba, input integer b);
        integer p;
        begin
            p = (lba * 2048 + b) % 2352;       // a MODE2/2352 image: sync, header, mode 2
            if (!raw_img)      img = 8'hB0;
            else if (p == 0 || p == 11) img = 8'h00;
            else if (p < 11)   img = 8'hFF;
            else if (p == 15)  img = 8'h02;
            else               img = 8'h00;
        end
    endfunction
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin
            sd_ack <= 1'b0;
            // the drive answers 400 cycles after the request, whatever the firmware's timing:
            // off a free-running count, a read could miss the window the test waits for
            poll   <= (sd_rd && poll != 399) ? poll + 1 : 0;
            if (poll == 399 && sd_rd) begin rlba <= sd_lba; bc <= 0; m <= 1; end
        end
        1: begin
            sd_ack <= 1'b1; sd_buff_wr <= 1'b1;
            sd_buff_addr <= bc[13:0]; sd_buff_dout <= img(rlba, bc);
            bc <= bc + 1;
            if (bc == 2047) m <= 2;
        end
        2: begin sd_ack <= 1'b0; m <= 0; end
        endcase
    end

    task mount(input r);
        begin
            raw_img = r; file_size = 64'd2352 * 40;
            start = 1; @(negedge clk); start = 0;
        end
    endtask
    task expect_raw(input [8*4-1:0] who);
        begin
            for (w = 0; w < 200000 && dut.state !== 6'd10; w = w + 1) @(negedge clk);
            if (dut.raw_mode === 1'b1) $display("  PASS %0s: raw image detected", who);
            else begin
                $display("  FAIL %0s: raw_mode=%b (state %0d): judged on the old disc", who, dut.raw_mode, dut.state);
                errs = errs + 1;
            end
        end
    endtask

    initial begin
        repeat (4) @(negedge clk); rst_n = 1; repeat (4) @(negedge clk);
        mount(1'b1); expect_raw("[A]");
        // the plain image reaches the firmware's mount walk, whose first READ is LBA 16
        mount(1'b0);
        for (w = 0; w < 400000 && !(dut.pb_skip === 1'b1 && sd_rd === 1'b1 && m == 0 && poll > 0 && poll < 300); w = w + 1)
            @(negedge clk);
        if (dut.raw_mode === 1'b1) $fatal(1, "FAIL [P]: the plain image was judged on the raw one before it");
        if (!(dut.pb_skip === 1'b1 && sd_rd === 1'b1)) $fatal(1, "no firmware READ in flight: the run is void");
        mount(1'b1); expect_raw("[B]");
        if (errs != 0) $fatal(1, "ISO_READER_REMOUNT_TB: %0d FAILURE(S)", errs);
        $display("ISO_READER_REMOUNT_TB: ALL TESTS PASSED");
        $finish;
    end
endmodule
