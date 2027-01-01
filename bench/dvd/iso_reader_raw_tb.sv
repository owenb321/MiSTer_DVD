`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_raw_tb.sv - raw MODE2/2352 (VCD/SVCD .bin) mode test for
// dvd/dvd_iso_reader.sv.
//
// The mock HPS serves 2048-byte blocks straight out of a raw-sector image, so
// CD sectors straddle block boundaries exactly as on hardware (2352 > 2048).
// The reader must detect the sync signature at file byte 0, enter raw mode,
// and stream ONLY the Mode-2 Form-2 payload windows [24, 2348) — byte-exact
// against the tools/cd_deblock_ref.py goldens.
//
// TEST 1: real VCD track-head slice (vcd_head.hex: pregap Form-2 zero-payload
//         sectors + the pregap->data transition + first MPEG packs).
// TEST 2: real VCD mid-stream slice (vcd_mid.hex: video+audio sectors) —
//         output must equal vcd_mid.golden.hex (a flat MPEG-1 system stream).
// TEST 3: synthetic SVCD slice (svcd_slice.hex: 4 Form-1 decoy sectors + an
//         MPEG-2 PS in Form-2 sectors) — the Form-1 sectors must be SKIPPED
//         (golden equals the wrapped PS exactly).
// TEST 4: DVD regression guard: a flat non-raw file must stream through the
//         unchanged +BLK path (raw_mode stays 0, byte-identical passthrough).
// TEST 5: EOF partial block: a raw image whose size is not a 2048 multiple
//         (the natural case: 2352-multiples aren't 2048-multiples) — the mock
//         pads the final block with 0xEE; the walk must never emit pad bytes
//         beyond the last full sector's window.
//
// Regenerate fixtures: VCD_TRACK_BIN=<track2.bin> tools/vcd_fixtures.py
`timescale 1ns/1ps

module iso_reader_raw_tb;

    localparam MAXIMG = 524288;   // bytes (raw fixtures are ~150-470 KB)

    reg         clk = 0;
    reg         rst_n = 0;
    reg         start = 0;
    reg  [63:0] file_size = 0;

    wire [31:0] sd_lba;
    wire        sd_rd;
    reg         sd_ack = 0;
    reg  [13:0] sd_buff_addr = 0;
    reg  [7:0]  sd_buff_dout = 0;
    reg         sd_buff_wr = 0;

    wire [7:0]  stream_data;
    wire        stream_valid;
    reg         busy = 0;

    wire        debug_iso_mode;
    wire        raw_mode_o;

    reg  [7:0]  img [0:MAXIMG-1];
    integer     img_n = 0;

    // ---- golden (deblocked) ----
    reg  [7:0]  gold [0:MAXIMG-1];
    integer     gold_n = 0;

    // ---- capture ----
    integer cap_n = 0;
    reg [7:0] cap [0:MAXIMG-1];
    always @(posedge clk)
        if (stream_valid) begin
            cap[cap_n] = stream_data;
            cap_n = cap_n + 1;
        end

    // ---------------------------------------------------------------
    reg         seek_rbn_pulse = 0;
    reg  [31:0] seek_rbn_r = 0;
    reg         flat_seek_en = 0;
    wire        lin_seek_ok_o;
    wire [31:0] lin_blk_o;
    wire        seek_ack_w;

    `include "bench/dvd/reader_fw.svh"   // the player CPU: the reader's parse jobs (phase 3)
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),   // trick play off (a new input floats Z)
        .cc_btns(1'b0),   // issue #176 hold off: a new input floats Z unless tied
        // new reader inputs tied off: a floating input is X, and X on
        // agl_vm_en would poison the angle resolve (see the port comments).
        .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b0),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size(file_size), .title_sel(4'd0), .aud_drained(1'b1), .vbuf_empty(1'b0), 
        .jump_ttn(7'd0), .jump_pgn(8'd0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .vm_cell_cmd(), .vm_pgc_end(), .nav_ready_o(), .auto_vts(), .cell_count_o(),
        .pm_we(), .pm_waddr(), .pm_wdata(), .cmd_nr_pgm(),
        .seek_rbn_pulse(seek_rbn_pulse), .seek_rbn(seek_rbn_r), .seek_tm_req(1'b0), .seek_tm_secs(17'd0), .seek_ack(seek_ack_w),
        .flat_seek_en(flat_seek_en), .lin_seek_ok_o(lin_seek_ok_o), .lin_blk_o(lin_blk_o),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(busy),
        .raw_mode_o(raw_mode_o),
        .debug_active(),   
         .debug_iso_mode(debug_iso_mode)
    );

    always #5 clk = ~clk;

    // ---- mock HPS: serve one 2048-byte block per sd_rd; bytes past the
    //      image end are 0xEE (framework pad model for TEST 5) ----
    integer m = 0;
    integer bc = 0;
    reg [31:0] rlba = 0;
    integer lat = 0;
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin
            sd_ack <= 1'b0;
            if (sd_rd) begin rlba <= sd_lba; lat <= 3; m <= 1; end
        end
        1: begin
            if (lat != 0) lat <= lat - 1;
            else begin sd_ack <= 1'b1; bc <= 0; m <= 2; end
        end
        2: begin
            sd_ack       <= 1'b1;
            sd_buff_wr   <= 1'b1;
            sd_buff_addr <= bc[13:0];
            sd_buff_dout <= (rlba*2048 + bc < img_n) ? img[rlba*2048 + bc] : 8'hEE;
            bc           <= bc + 1;
            if (bc == 2047) m <= 3;
        end
        3: begin
            sd_ack     <= 1'b0;   // falling edge -> block done
            sd_buff_wr <= 1'b0;
            m          <= 0;
        end
        endcase
    end

    // ---- fixture loader (line-counted hex, one byte per line) ----
    integer fd, r;
    reg [31:0] v;
    task load_img(input [1023:0] path);
        begin
            fd = $fopen(path, "r");
            if (fd == 0) begin $display("FATAL: cannot open fixture"); $fatal(1); end
            img_n = 0;
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%h\n", v);
                if (r == 1) begin img[img_n] = v[7:0]; img_n = img_n + 1; end
            end
            $fclose(fd);
        end
    endtask
    task load_gold(input [1023:0] path);
        begin
            fd = $fopen(path, "r");
            if (fd == 0) begin $display("FATAL: cannot open golden"); $fatal(1); end
            gold_n = 0;
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%h\n", v);
                if (r == 1) begin gold[gold_n] = v[7:0]; gold_n = gold_n + 1; end
            end
            $fclose(fd);
        end
    endtask

    // ---- checks ----
    integer errors = 0, part;
    // cycles since the reader last read or delivered: a case that will never complete (a
    // mutant's) ends here instead of at the cycle limit
    // (the mount clears it: the reader's outputs are X before the first reset, and an X
    // count never compares < 60000, so every case ended before it began)
    integer idle = 0;
    always @(posedge clk) idle = (start || sd_rd || sd_ack || stream_valid) ? 0 : idle + 1;
    integer i, t;

    // pulse a linear RBN seek, wait for the ack, then restart the capture
    task do_seek;
        begin
            seek_rbn_pulse = 1; @(posedge clk); seek_rbn_pulse = 0;
            t = 0;
            while (!seek_ack_w && t < 100000) begin @(posedge clk); t = t + 1; end
            if (!seek_ack_w && t >= 100000) begin
                errors = errors + 1; $display("  ERR seek never acked");
            end
            repeat (10) @(posedge clk);
            cap_n = 0;
        end
    endtask

    task chk_seek_ok(input integer want_ok);
        if (lin_seek_ok_o !== want_ok[0]) begin
            errors = errors + 1;
            $display("  ERR lin_seek_ok=%b (expect %0d)", lin_seek_ok_o, want_ok);
        end
    endtask

    task run_raw_case(input [1023:0] name, input integer expect_raw);
        begin
            rst_n = 0; repeat (4) @(posedge clk); rst_n = 1; @(posedge clk);
            m = 0; cap_n = 0;
            file_size = img_n;
            @(posedge clk);
            idle = 0;
            start = 1; @(posedge clk); start = 0;

            t = 0;
            while (cap_n < gold_n && idle < 60000 && t < 30000000) begin @(posedge clk); t = t + 1; end
            repeat (2000) @(posedge clk);   // let any spurious extra bytes surface

            $display("%0s: raw=%b cap_n=%0d (expect %0d)", name, raw_mode_o, cap_n, gold_n);
            if (raw_mode_o !== expect_raw[0]) begin errors=errors+1; $display("  ERR raw_mode"); end
            if (cap_n < gold_n) begin errors=errors+1; $display("  ERR short output"); end
            for (i = 0; i < gold_n && i < cap_n; i = i + 1)
                if (cap[i] !== gold[i]) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("  MISMATCH @%0d: got %02x want %02x", i, cap[i], gold[i]);
                end
        end
    endtask

    initial begin
        // The byte-0 probe's other two answers (docs/firmware_model.md §4l). Behind a
        // plusarg: run_reader_regress.sh compares the rest with a trace without them.
        // +PART=1: TESTs 0-3, 2: 4-6, 3: 7 (the CPU-bound one); none: all of them
        if (!$value$plusargs("PART=%d", part)) part = 0;
        if ($test$plusargs("PROBE") && part < 2) begin
            // TEST 0a: an extracted AVSEQnn.DAT, a 44-byte RIFF/CDXA header and then the raw
            // sectors: the header is the tail of a phantom sector, so byte 44 is position 0
            load_img("bench/dvd/test_vobs/vcd_mid.hex");
            load_gold("bench/dvd/test_vobs/vcd_mid.golden.hex");
            for (i = img_n - 1; i >= 0; i = i - 1) img[i + 44] = img[i];
            img_n = img_n + 44;
            for (i = 0; i < 44; i = i + 1) img[i] = 8'h00;
            {img[0], img[1], img[2], img[3]}   = "RIFF";
            {img[8], img[9], img[10], img[11]} = "CDXA";
            run_raw_case("TEST0a riff-cdxa", 1);
            // TEST 0b: the CD sync with a mode-1 header is not a VCD: a flat stream
            load_img("bench/dvd/test_vobs/vcd_mid.hex");
            img[15] = 8'h01; img_n = 40960;
            gold_n = img_n;
            for (i = 0; i < gold_n; i = i + 1) gold[i] = img[i];
            run_raw_case("TEST0b mode1-sync", 0);
            if ($test$plusargs("PROBE_ONLY")) begin
                if (errors == 0) $display("ISO_READER_RAW_TB: PROBE TESTS PASSED");
                else begin $display("ISO_READER_RAW_TB: FAILED with %0d errors", errors); $fatal(1); end
                $finish;
            end
        end

        if (part < 2) begin
        // ============= TEST 1: VCD track head (pregap + first packs) =============
        load_img("bench/dvd/test_vobs/vcd_head.hex");
        load_gold("bench/dvd/test_vobs/vcd_head.golden.hex");
        run_raw_case("TEST1 vcd_head", 1);

        // ============= TEST 2: VCD mid-stream (A/V sectors) =============
        load_img("bench/dvd/test_vobs/vcd_mid.hex");
        load_gold("bench/dvd/test_vobs/vcd_mid.golden.hex");
        run_raw_case("TEST2 vcd_mid", 1);
        // spot-check: the deblocked stream must start on a pack start code
        if (!(cap[0]===8'h00 && cap[1]===8'h00 && cap[2]===8'h01)) begin
            errors = errors + 1; $display("  ERR TEST2 stream must start 00 00 01");
        end

        // ============= TEST 3: SVCD slice (Form-1 decoys skipped) =============
        load_img("bench/dvd/test_vobs/svcd_slice.hex");
        load_gold("bench/dvd/test_vobs/svcd_slice.golden.hex");
        run_raw_case("TEST3 svcd_slice", 1);
        if (!(cap[0]===8'h00 && cap[1]===8'h00 && cap[2]===8'h01 && cap[3]===8'hBA)) begin
            errors = errors + 1; $display("  ERR TEST3 stream must start 00 00 01 BA");
        end

        end
        if (part == 0 || part == 2) begin
        // ============= TEST 4: non-raw flat file regression =============
        // A ramp file (no sync, no CD001) must stream UNCHANGED via the flat
        // fallback with raw_mode=0.
        img_n = 40960;
        for (i = 0; i < img_n; i = i + 1) img[i] = i[7:0] ^ i[13:8];
        gold_n = img_n;
        for (i = 0; i < gold_n; i = i + 1) gold[i] = img[i];
        run_raw_case("TEST4 flat", 0);

        // ============= TEST 5: EOF partial block =============
        // Use the head fixture truncated to 65 blocks + 1000 bytes so the last
        // block is partial: the mock pads with 0xEE. Golden = deblock of the
        // padded byte stream the cache write port actually sees (the model
        // treats pad bytes by the same position walk; with the truncation
        // below they fall outside any Form-2 window, so none are emitted).
        load_img("bench/dvd/test_vobs/vcd_head.hex");
        img_n = 65*2048 + 1000;             // 133,120+1000 < 64 sectors' bytes
        begin : trunc_gold
            integer pos, m2, secp, g;
            pos = 0; m2 = 0; secp = 0; g = 0;
            for (i = 0; i < ((img_n + 2047)/2048)*2048; i = i + 1) begin
                v = (i < img_n) ? {24'd0, img[i]} : 32'h000000EE;
                if (pos == 15) m2   = (v[7:0] == 8'h02);
                if (pos == 18) secp = m2 && v[5];
                if (secp && pos >= 24 && pos < 2348) begin gold[g] = v[7:0]; g = g + 1; end
                if (pos == 2351) begin pos = 0; secp = 0; end
                else pos = pos + 1;
            end
            gold_n = g;
        end
        run_raw_case("TEST5 eof-partial", 1);

        // ============= TEST 6: raw-mode seek (sector snap) =============
        // Re-mount vcd_mid, then seek to block 40. The reader maps block 40 ->
        // sector 35 (40 - 40/8 = 35), restarts at block byte 81920 with the
        // partial head sector dropped, so emission resumes exactly at sector
        // 35's payload = golden byte 35*2324 (and starts 00 00 01 BA).
        load_img("bench/dvd/test_vobs/vcd_mid.hex");
        load_gold("bench/dvd/test_vobs/vcd_mid.golden.hex");
        run_raw_case("TEST6 pre-seek", 1);
        chk_seek_ok(1);
        seek_rbn_r = 32'd40; do_seek;
        t = 0;
        while (cap_n < (64-35)*2324 && t < 30000000) begin @(posedge clk); t = t + 1; end
        $display("TEST6 raw seek: cap_n=%0d (expect %0d)", cap_n, (64-35)*2324);
        if (cap_n < (64-35)*2324) begin errors=errors+1; $display("  ERR short post-seek output"); end
        if (!(cap[0]===8'h00 && cap[1]===8'h00 && cap[2]===8'h01 && cap[3]===8'hBA)) begin
            errors=errors+1; $display("  ERR post-seek stream must start 00 00 01 BA");
        end
        for (i = 0; i < (64-35)*2324 && i < cap_n; i = i + 1)
            if (cap[i] !== gold[35*2324 + i]) begin
                errors = errors + 1;
                if (errors < 10)
                    $display("  SEEK MISMATCH @%0d: got %02x want %02x", i, cap[i], gold[35*2324+i]);
            end

        end
        if (part == 0 || part == 3) begin
        // ============= TEST 7: flat-PS seek (pack hunt) =============
        // The deblocked stream itself as a FLAT file (raw detect fails, CD001
        // fails -> linear fallback; flat_seek_en models ps_demux saw_pack).
        // Seek to block 30 (byte 61440): the hunt must drop to the first pack
        // at/after it (VCD packs every 2324 bytes -> offset 62748) and re-emit
        // the preamble, so the output equals img[62748..] exactly.
        load_gold("bench/dvd/test_vobs/vcd_mid.golden.hex");
        img_n = gold_n;
        for (i = 0; i < img_n; i = i + 1) img[i] = gold[i];
        flat_seek_en = 1;
        run_raw_case("TEST7 flat-ps mount", 0);
        chk_seek_ok(1);
        begin : find_pack
            integer o;
            o = 30*2048;
            while (o + 3 < img_n && !(img[o]==8'h00 && img[o+1]==8'h00
                                   && img[o+2]==8'h01 && img[o+3]==8'hBA))
                o = o + 1;
            seek_rbn_r = 32'd30; do_seek;
            t = 0;
            while (cap_n < (img_n - o) && t < 30000000) begin @(posedge clk); t = t + 1; end
            $display("TEST7 flat seek: pack@%0d cap_n=%0d (expect %0d)", o, cap_n, img_n - o);
            if (cap_n < (img_n - o)) begin errors=errors+1; $display("  ERR short post-seek output"); end
            if (!(cap[0]===8'h00 && cap[1]===8'h00 && cap[2]===8'h01 && cap[3]===8'hBA)) begin
                errors=errors+1; $display("  ERR flat post-seek stream must start 00 00 01 BA");
            end
            for (i = 0; i < (img_n - o) && i < cap_n; i = i + 1)
                if (cap[i] !== img[o + i]) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("  FLATSEEK MISMATCH @%0d: got %02x want %02x", i, cap[i], img[o+i]);
                end
        end
        // .m2v guard: without flat_seek_en (no packs seen) linear seek stays off
        flat_seek_en = 0;
        @(posedge clk);
        chk_seek_ok(0);

        end

        // =============================================================
        if (errors == 0) $display("ISO_READER_RAW_TB: ALL TESTS PASSED");
        else begin
            $display("ISO_READER_RAW_TB: FAILED with %0d errors", errors);
            $fatal(1);
        end
        $finish;
    end

    // global watchdog
    initial begin
        #900000000;
        $display("ISO_READER_RAW_TB: TIMEOUT");
        $fatal(1);
    end

endmodule
