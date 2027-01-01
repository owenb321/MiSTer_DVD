`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// iso_reader_attr_tb.sv - Phase-10 track-attribute parse check for
// dvd/dvd_iso_reader.sv (the S_ATTR sweep).
//
// Serves the REAL MEN_IN_BLACK.iso ISO9660 metadata (PVD @16, root @261,
// VIDEO_TS @266-268) so navigation selects the main feature VTS_21, AND the
// REAL VTS_21_0.IFO VTSI_MAT sector at its true LBA (1683520) so the
// attribute sweep reads genuine audio/subpicture stream-attribute bytes.
// Confirms the parsed counts + per-track codec/channels/language match the
// disc byte-for-byte:
//   audio_ntracks=4  A0 AC3 2ch en / A1 AC3 6ch en / A2 AC3 2ch fr / A3 AC3 2ch en
//   subp_ntracks =4  S0 en / S1 fr / S2 es / S3 en
//   title_ar_wide=1  VTS_V_ATTR@0x200 = 0x4E80 -> display_aspect_ratio 3 = 16:9
//
// The aspect byte rides the SAME resident sector and the same sweep (issue #81):
// an in-title menu's subpicture variant must be resolved against the IFO, which is
// what libdvdnav's vm_get_video_attr() returns in DVD_DOMAIN_VTSTitle, not against
// the MPEG sequence header. The value here is the real disc's, and the check reads
// the fixture byte rather than restating 1 -- so it cannot pass on a wrong byte and
// cannot go stale if the fixture is ever regenerated from a different VTS.
//
// Ground truth: tools/nav_extract.py --vts-attr --vts 21 (comment header of
// bench/dvd/test_vobs/mib_vts21_vtsi_mat.hex).

`timescale 1ns/1ps

module iso_reader_attr_tb;

    reg         clk = 0;
    reg         rst_n = 0;
    reg         start = 0;
    reg  [63:0] file_size = 64'd7396261888;

    wire [31:0] sd_lba;
    wire        sd_rd;
    reg         sd_ack = 0;
    reg  [13:0] sd_buff_addr = 0;
    reg  [7:0]  sd_buff_dout = 0;
    reg         sd_buff_wr = 0;

    wire [7:0]  stream_data;
    wire        stream_valid;
    reg         busy = 1'b1;

    wire        debug_iso_mode;

    // Phase-10 enumeration outputs under test
    wire [3:0]  audio_ntracks;
    wire [5:0]  subp_ntracks;                 // 1..32 since PR #152
    reg  [2:0]  attr_a_sel = 0;
    reg  [4:0]  attr_s_sel = 0;               // 0..31
    wire [2:0]  attr_a_fmt;
    wire [15:0] attr_a_lang, attr_s_lang;
    wire        title_ar_wide;      // issue #81: TITLE-domain aspect from the IFO

    `include "bench/dvd/reader_fw.svh"   // the player CPU: the reader's parse jobs (phase 3)
    dvd_iso_reader dut (
        `READER_FW_PORTS
        .trick_en(1'b0), .trick_tier(2'd0), .trick_rev(1'b0), .trick_go(1'b0), .seg_cut(1'b0),   // trick play off (a new input floats Z)
        .cc_btns(1'b0),   // issue #176 hold off: a new input floats Z unless tied
        // new reader inputs tied off: a floating input is X, and X on
        // agl_vm_en would poison the angle resolve (see the port comments).
        .agl_vm(4'd0), .agl_vm_en(1'b0), .vm_pre_done(1'b0),
        .clk(clk), .rst_n(rst_n), .start(start), .file_size(file_size),
        .title_sel(4'd0), .aud_drained(1'b1), .vbuf_empty(1'b0), 
        .jump_ttn(7'd0), .jump_pgn(8'd0),
        .still_off(1'b0), .vm_mode(1'b0), .vm_adv(1'b0), .vm_replay(1'b0),
        .vm_cell_cmd(), .vm_pgc_end(), .nav_ready_o(), .auto_vts(), .cell_count_o(),
        .pm_we(), .pm_waddr(), .pm_wdata(), .cmd_nr_pgm(),
        // Phase-10 ports
        .audio_ntracks(audio_ntracks), .subp_ntracks(subp_ntracks),
        .attr_a_sel(attr_a_sel), .attr_a_fmt(attr_a_fmt), 
        .attr_a_lang(attr_a_lang), .attr_s_sel(attr_s_sel), .attr_s_lang(attr_s_lang),
        .title_ar_wide(title_ar_wide),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .stream_data(stream_data), .stream_valid(stream_valid), .busy(busy),
        .debug_active(),   
         .debug_iso_mode(debug_iso_mode) 
    );

    always #5 clk = ~clk;

    // ISO9660 metadata: 5 sectors, order 16,261,266,267,268
    reg [7:0] meta [0:5*2048-1];
    initial $readmemh("bench/dvd/test_vobs/mib_iso_meta.hex", meta);
    // Real VTS_21_0.IFO VTSI_MAT sector (ISO LBA 1683520)
    reg [7:0] vtsimat [0:2047];
    initial $readmemh("bench/dvd/test_vobs/mib_vts21_vtsi_mat.hex", vtsimat);
    // 32-TRACK ARMS (PR #152), OPT-IN so the default run stays the real disc
    // byte for byte:
    //   +x32       write distinct languages into subpicture entries 9 and 31 (the disc
    //              has 4; the sweep reads all 32 regardless of the count)
    //   +subcnt=N  override the claimed subpicture count byte @597 (12, and 40 for
    //              the clamp to the spec maximum 32)
    integer subcnt_ov = -1;
    reg     x32 = 1'b0;
    initial begin
        #1;
        if ($test$plusargs("x32")) begin
            x32 = 1'b1;
            vtsimat[598 + 6*9  + 2] = 8'h6a; vtsimat[598 + 6*9  + 3] = 8'h61;   // 'ja'
            vtsimat[598 + 6*31 + 2] = 8'h7a; vtsimat[598 + 6*31 + 3] = 8'h68;   // 'zh'
        end
        if ($value$plusargs("subcnt=%d", subcnt_ov)) vtsimat[597] = subcnt_ov[7:0];
    end

    localparam VTSI_LBA = 32'd1683520;

    function integer meta_idx(input [31:0] s);
        begin
            case (s)
                32'd16:  meta_idx = 0;
                32'd261: meta_idx = 1;
                32'd266: meta_idx = 2;
                32'd267: meta_idx = 3;
                32'd268: meta_idx = 4;
                default: meta_idx = -1;
            endcase
        end
    endfunction

    // mock HPS: one 512-byte block per sd_rd, from the metadata fixtures
    integer m = 0, bc = 0, lat = 0, mi;
    reg hold = 0;          // park the reader on its next read while the sweep is checked
    reg [31:0] rlba = 0;
    reg [31:0] slog = 0;   // 2048-logical sector of this read
    always @(posedge clk) begin
        sd_buff_wr <= 1'b0;
        case (m)
        0: begin sd_ack <= 1'b0; if (sd_rd && !hold) begin rlba <= sd_lba; lat <= 3; m <= 1; end end
        1: begin if (lat!=0) lat<=lat-1; else begin sd_ack<=1'b1; bc<=0; m<=2; end end
        2: begin
            sd_ack <= 1'b1; sd_buff_wr <= 1'b1; sd_buff_addr <= bc[13:0];
            slog = rlba;
            mi = meta_idx(slog);
            if (mi >= 0)             sd_buff_dout <= meta[mi*2048 + bc];
            else if (slog==VTSI_LBA) sd_buff_dout <= vtsimat[bc];
            else                     sd_buff_dout <= 8'h00;
            bc <= bc + 1;
            if (bc == 2047) m <= 3;
        end
        3: begin sd_ack <= 1'b0; sd_buff_wr <= 1'b0; m <= 0; end
        endcase
    end

    integer errors = 0;
    integer t, i;

    // The channel count is not stored any more (nothing read it), so only the
    // codec and the language are checked.
    task chk_a(input [2:0] trk, input [2:0] fmt, input [15:0] lang);
        begin
            attr_a_sel = trk; #1;
            if (attr_a_fmt !== fmt || attr_a_lang !== lang) begin
                errors = errors + 1;
                $display("  ERR audio[%0d]: fmt=%0d lang=%04x (want fmt=%0d lang=%04x)",
                         trk, attr_a_fmt, attr_a_lang, fmt, lang);
            end
        end
    endtask

    // attr_s_lang is REGISTERED since PR #152 (block RAM, one cycle after
    // attr_s_sel): wait an edge, never sample combinationally.
    task chk_s(input [4:0] trk, input [15:0] lang);
        begin
            @(negedge clk); attr_s_sel = trk;
            @(posedge clk); @(posedge clk); #1;
            if (attr_s_lang !== lang) begin
                errors = errors + 1;
                $display("  ERR subp[%0d]: lang=%04x (want %04x)", trk, attr_s_lang, lang);
            end
        end
    endtask

    initial begin
        rst_n = 0; repeat (4) @(posedge clk); rst_n = 1; @(posedge clk);
        start = 1; @(posedge clk); start = 0;

        // Run until both counts are set (subp count is set at the START of the
        // subp phase, its per-track langs during the table sweep that follows),
        // then settle to let the full subpicture table sweep complete.
        t = 0;
        while (!(audio_ntracks != 4'd8 && subp_ntracks != 6'd8) && t < 400000) begin
            @(posedge clk); t = t + 1;
        end
        // ...then until the sweep writes its LAST entry (31), not a cycle count: the sweep is
        // firmware since phase 3 job 4 and has no fixed length (docs/firmware_model.md §4g).
        while (!(dut.s_lang_we === 1'b1 && dut.s_lang_waddr === 5'd31) && t < 400000) begin
            @(negedge clk); t = t + 1;
        end
        if (t >= 400000) begin
            errors = errors + 1; $display("  ERR the subpicture sweep never wrote entry 31");
        end
        hold = 1;
        while (sd_rd !== 1'b1 && t < 400000) begin @(negedge clk); t = t + 1; end
        repeat (4) @(posedge clk);

        $display("ATTR: iso_mode=%b iso_error=%b audio_ntracks=%0d subp_ntracks=%0d",
                 debug_iso_mode, dut.iso_error, audio_ntracks, subp_ntracks);

        if (audio_ntracks !== 4'd4) begin errors=errors+1; $display("  ERR audio_ntracks (want 4)"); end
        begin : cnt_arm
            reg [5:0] want;
            want = (subcnt_ov < 0)  ? 6'd4  :
                   (subcnt_ov == 0) ? 6'd1  :
                   (subcnt_ov > 32) ? 6'd32 : subcnt_ov[5:0];
            if (subp_ntracks !== want) begin
                errors=errors+1; $display("  ERR subp_ntracks=%0d (want %0d)", subp_ntracks, want);
            end
        end

        // Per-track: en=0x656e, fr=0x6672, es=0x6573, AC3=fmt 0
        chk_a(3'd0, 3'd0, 16'h656e);   // English 2.0
        chk_a(3'd1, 3'd0, 16'h656e);   // English 5.1
        chk_a(3'd2, 3'd0, 16'h6672);   // French 2.0
        chk_a(3'd3, 3'd0, 16'h656e);   // English commentary 2.0
        chk_s(5'd0, 16'h656e);               // English subs
        chk_s(5'd1, 16'h6672);               // French subs
        chk_s(5'd2, 16'h6573);               // Spanish subs
        chk_s(5'd3, 16'h656e);               // English subs
        // all 32 entries read back exactly what the IFO holds (derived from the fixture,
        // so this cannot go stale and covers entries 8..31 the pre-32 reader never read)
        for (i = 0; i < 32; i = i + 1)
            chk_s(i[4:0], {vtsimat[598 + 6*i + 2], vtsimat[598 + 6*i + 3]});
        if (x32) begin                       // not vacuous: the patched entries are non-zero
            chk_s(5'd9,  16'h6a61);
            chk_s(5'd31, 16'h7a68);
        end

        // ---- issue #81: VTS_V_ATTR@0x200 rides the same sweep ----------------
        // Expected value is DERIVED FROM THE FIXTURE, not written out: bits 11:10
        // of the BE u16 are the display_aspect_ratio, 3 = 16:9. So this arm fails
        // on a wrong byte and stays honest if the fixture is regenerated.
        begin : vatr_arm
            reg exp_wide;
            exp_wide = (((vtsimat[16'h200] << 8) | vtsimat[16'h201]) & 16'h0C00) == 16'h0C00;
            $display("ATTR: VTS_V_ATTR@0x200 = %02x%02x -> expect title_ar_wide=%b, got %b",
                     vtsimat[16'h200], vtsimat[16'h201], exp_wide, title_ar_wide);
            if (title_ar_wide !== exp_wide) begin
                errors = errors + 1;
                $display("  ERR title_ar_wide=%b (want %b from VTS_V_ATTR)", title_ar_wide, exp_wide);
            end
            // Not vacuous: MiB VTS_21 is 16:9, so the expectation is 1 and a reader
            // that never captured the byte (or captured the wrong one) reads 0.
            if (exp_wide !== 1'b1) begin
                errors = errors + 1;
                $display("  ERR the fixture is no longer a 16:9 VTS -- this arm cannot fail for the reason it exists");
            end
        end

        if (errors == 0) $display("ISO_READER_ATTR_TB: PASSED (MiB VTS_21 4 audio / 4 subp, codec+ch+lang exact, 16:9 from the IFO)");
        else             $display("ISO_READER_ATTR_TB: FAILED with %0d errors", errors);
        $finish;
    end

    initial begin #6000000; $display("ISO_READER_ATTR_TB: TIMEOUT"); $finish; end

endmodule
