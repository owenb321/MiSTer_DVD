// lin_toc_tb.sv -- dvd/cdda_toc.sv FORMAT v2: the DVD-VR / VCD / flat-file table.
//
// Golden: tools/lin_toc_ref.py (the wire format stated independently of the Main
// and of this RTL). v1 (audio CD) keeps its own bench, cdda_toc_tb.sv.
//
// One arm per run (+ARM=n), so run_lin_toc.sh --red can demand that each mutant
// fails ITS OWN arm and not merely "something".
//
//  [1] VR table: commit, kind, nav_on, and at every boundary the RECORDING: its
//      NUMBER (the HUD's "TT n/N", marks not counted) and its bounds + rate (what
//      the bar and the clock span) -- both must step OVER the chapter marks
//  [2] 1024 entries: the last entry is reachable (skips at the top of the table),
//      recording bounds near the end, the HUD count saturates at 99
//  [3] refused: n = 1025 at its own exact length; a wrong length; a v2 header with
//      v1-sized entries -- each leaves NO table
//  [4] v1 still accepted: every entry a recording start, no rate, kind 0
//  [5] flat (kind 3): valid with its rate, but nav_on LOW (no skips/span/label)
//  [6] Previous's ~3 s restart window scales with the recording's rate
//  [7] skips stack across chapter marks and recordings
//  [8] VCD span (kind 2): nav_on, no rate
`timescale 1ns/1ps

module lin_toc_tb;

    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    reg         dl = 0, wr = 0;
    reg [26:0]  addr = 0;
    reg  [7:0]  dout = 0;
    reg [15:0]  idx = 16'd250;
    reg         mount = 0;
    reg [31:0]  lin_blk = 0;

    wire        toc_valid, nav_on;
    wire [1:0]  kind;
    wire [7:0]  n_tracks, cur_track;
    wire [31:0] cur_start, cur_end;
    wire [15:0] cur_blk10;
    reg         skip_req = 0, skip_fwd = 0;
    reg  [4:0]  skip_mag = 5'd1;
    wire        past_start, skip_fire;
    wire [31:0] skip_tgt;

    cdda_toc dut (
        .clk(clk), .rst_n(rst_n),
        .ioctl_download(dl), .ioctl_wr(wr), .ioctl_addr(addr),
        .ioctl_dout(dout), .ioctl_index(idx),
        .mount(mount), .lin_blk(lin_blk),
        .toc_valid(toc_valid), .kind(kind), .nav_on(nav_on),
        .n_tracks(n_tracks), .cur_track(cur_track),
        .cur_start(cur_start), .cur_end(cur_end), .cur_blk10(cur_blk10),
        .skip_req(skip_req), .skip_fwd(skip_fwd), .skip_mag(skip_mag),
        .past_start(past_start), .skip_fire(skip_fire), .skip_tgt(skip_tgt)
    );

    integer errors = 0, arm = 0;
    task chk(input [8*72-1:0] what, input [31:0] got, input [31:0] want);
        if (got !== want) begin
            errors = errors + 1;
            $display("  FAIL [%0d] %0s: got %0d want %0d", arm, what, got, want);
        end
    endtask

    // ---- golden case loading ----
    localparam MAXB = 16 + 8 * 1025 + 16;
    reg [7:0]  blob [0:MAXB-1];
    integer    blob_n;
    reg [31:0] pr_blk [0:4095], pr_lo [0:4095], pr_hi [0:4095];
    reg [15:0] pr_ent [0:4095], pr_b10 [0:4095];
    integer    npr, m_n, m_total, m_len, m_npr, m_nrec;

    task load(input [8*16-1:0] name);
        integer fd, r; reg [31:0] v, a, b, c, d;
        reg [8*64-1:0] fn;
        begin
            blob_n = 0; npr = 0;
            $sformat(fn, "bench/dvd/test_lintoc/%0s.hex", name);
            fd = $fopen(fn, "r");
            if (!fd) begin $display("FATAL: run tools/lin_toc_ref.py first"); $fatal(1); end
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%h\n", v);
                if (r == 1) begin blob[blob_n] = v[7:0]; blob_n = blob_n + 1; end
            end
            $fclose(fd);
            $sformat(fn, "bench/dvd/test_lintoc/%0s.probes", name);
            fd = $fopen(fn, "r");
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%h %h %h %h %h\n", v, a, b, c, d);
                if (r == 5) begin
                    pr_blk[npr] = v; pr_ent[npr] = a[15:0]; pr_lo[npr] = b;
                    pr_hi[npr] = c; pr_b10[npr] = d[15:0]; npr = npr + 1;
                end
            end
            $fclose(fd);
            $sformat(fn, "bench/dvd/test_lintoc/%0s.meta", name);
            fd = $fopen(fn, "r");
            r = $fscanf(fd, "%d %d %d %d %d\n", m_n, m_total, m_len, m_npr, m_nrec);
            $fclose(fd);
            if (blob_n != m_len || npr != m_npr) begin
                $display("FATAL: %0s golden files disagree", name); $fatal(1);
            end
        end
    endtask

    task send(input integer n);
        integer i;
        begin
            @(negedge clk); dl = 1;
            for (i = 0; i < n; i = i + 1) begin
                @(negedge clk); wr = 1; addr = i[26:0]; dout = blob[i];
                @(negedge clk); wr = 0;
            end
            @(negedge clk); dl = 0;
            repeat (8) @(posedge clk);
        end
    endtask

    // ⚠ one sweep is n+1 clocks; the RECORDING level publishes at a sweep's end,
    // so a lookup needs two sweeps to be trustworthy. 1024 entries -> ~2,100.
    task settle; repeat (2300) @(posedge clk); endtask

    function [31:0] ent_start(input integer i);   // from the blob itself
        ent_start = {blob[16+8*i+3], blob[16+8*i+2], blob[16+8*i+1], blob[16+8*i]};
    endfunction

    reg skip_fire_seen = 0;
    always @(posedge clk) if (skip_fire) skip_fire_seen <= 1'b1;
    task burst(input fwd, input [4:0] mag);
        integer k;
        begin
            skip_fwd = fwd; skip_mag = mag; skip_fire_seen = 0;
            @(negedge clk); skip_req = 1; @(negedge clk); skip_req = 0;
            for (k = 0; k < 5000 && !skip_fire_seen; k = k + 1) @(posedge clk);
            if (!skip_fire_seen) begin
                errors = errors + 1; $display("  FAIL [%0d] skip did not fire", arm);
            end
        end
    endtask

    task probe_all;
        integer i; reg [7:0] want_trk;
        begin
            for (i = 0; i < npr; i = i + 1) begin
                lin_blk = pr_blk[i]; settle;
                want_trk = (pr_ent[i] > 99) ? 8'd99 : pr_ent[i][7:0];
                if (cur_track !== want_trk || cur_start !== pr_lo[i] ||
                    cur_end !== pr_hi[i] || cur_blk10 !== pr_b10[i]) begin
                    errors = errors + 1;
                    $display("  FAIL [%0d] blk %0d: title %0d/%0d rec %0d..%0d/%0d..%0d rate %0d/%0d",
                             arm, pr_blk[i], cur_track, want_trk, cur_start, pr_lo[i],
                             cur_end, pr_hi[i], cur_blk10, pr_b10[i]);
                end
            end
        end
    endtask

    integer i;
    initial begin
        if (!$value$plusargs("ARM=%d", arm)) arm = 1;
        rst_n = 0; repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        case (arm)
        1: begin
            load("vr"); send(blob_n);
            chk("toc_valid", toc_valid, 1); chk("kind", kind, 1); chk("nav_on", nav_on, 1);
            settle;                    // counts publish at a sweep's end
            chk("n_tracks counts recordings, not marks", n_tracks, m_nrec);
            probe_all;
        end
        2: begin
            load("big"); send(blob_n);
            chk("toc_valid", toc_valid, 1);
            settle;
            chk("n_tracks saturates at 99", n_tracks, 99);
            probe_all;
            // the top of the table, through the skip resolver (the full-width index)
            lin_blk = ent_start(1022) + 1; settle;           // entry 1023 (1-based), at its start
            burst(1'b1, 5'd1); chk("next from 1023 -> entry 1024", skip_tgt, ent_start(1023));
            lin_blk = ent_start(1023) + 1; settle;           // the LAST entry
            burst(1'b0, 5'd1); chk("prev from the last -> entry 1023", skip_tgt, ent_start(1022));
            burst(1'b1, 5'd1); chk("next from the last -> the end", skip_tgt, m_total);
        end
        3: begin
            // n = 1025 at the exact length its own header implies: refused on the
            // COUNT alone (the Main truncates; the core must never index past 1024)
            load("big"); send(blob_n);
            chk("pre: valid", toc_valid, 1);
            blob[6] = 8'h01; blob[7] = 8'h04;                // 0x0401 = 1025
            for (i = 0; i < 8; i = i + 1) blob[16 + 8*1024 + i] = blob[16 + 8*1023 + i];
            send(16 + 8 * 1025);
            chk("1025 entries refused", toc_valid, 0);
            // a good table, then one byte short of its length
            load("vr"); send(blob_n); chk("pre2: valid", toc_valid, 1);
            send(blob_n - 1);
            chk("short v2 refused", toc_valid, 0);
            // v2 header but v1-sized entries (12 + 4n): the length must not pass
            load("vr"); send(blob_n); chk("pre3: valid", toc_valid, 1);
            send(16 + 4 * m_n);
            chk("v1-sized v2 refused", toc_valid, 0);
        end
        4: begin
            // a v1 blob: "CDTC" 1 ntracks 0 0 total starts[]
            blob[0] = "C"; blob[1] = "D"; blob[2] = "T"; blob[3] = "C";
            blob[4] = 8'd1; blob[5] = 8'd3; blob[6] = 0; blob[7] = 0;
            {blob[11], blob[10], blob[9], blob[8]} = 32'd9000;
            {blob[15], blob[14], blob[13], blob[12]} = 32'd0;
            {blob[19], blob[18], blob[17], blob[16]} = 32'd3000;
            {blob[23], blob[22], blob[21], blob[20]} = 32'd6000;
            send(24);
            chk("v1 valid", toc_valid, 1); chk("v1 kind 0", kind, 0); chk("v1 nav_on", nav_on, 1);
            lin_blk = 32'd4000; settle;
            chk("v1 entry", cur_track, 2);
            chk("v1 every entry a start: lo", cur_start, 3000);
            chk("v1 every entry a start: hi", cur_end, 6000);
            chk("v1 no rate", cur_blk10, 0);
        end
        5: begin
            load("flat"); send(blob_n);
            chk("flat valid", toc_valid, 1); chk("flat kind", kind, 3);
            chk("flat nav_on LOW", nav_on, 0);
            lin_blk = 32'd500; settle;
            chk("flat rate", cur_blk10, 4321);
        end
        6: begin
            load("vr"); send(blob_n);
            // SEP: 727 -> 727/4 + 727/16 = 181 + 45 = 226 blocks
            lin_blk = 32'd866926 + 200; settle; chk("SEP +200 not past", past_start, 0);
            lin_blk = 32'd866926 + 250; settle; chk("SEP +250 past",     past_start, 1);
            // XP at a MARK: 5539 -> 1384 + 346 = 1730 (the CD's 258 would say past)
            lin_blk = 32'd430000 + 1500; settle; chk("XP mark +1500 not past", past_start, 0);
            lin_blk = 32'd430000 + 1800; settle; chk("XP mark +1800 past",     past_start, 1);
        end
        7: begin
            load("vr"); send(blob_n);
            lin_blk = 32'd762000 + 5000; settle;              // entry 5 (2nd mark), past start
            burst(1'b0, 5'd2); chk("prev x2 (restart counts) -> 1st mark", skip_tgt, 430000);
            lin_blk = 32'd96787 + 100000; settle;             // entry 3 (XP start)
            burst(1'b1, 5'd2); chk("next x2 over a mark -> 2nd mark", skip_tgt, 762000);
            lin_blk = 32'd762000 + 5000; settle;
            burst(1'b1, 5'd1); chk("next from a mark -> next recording", skip_tgt, 866926);
            lin_blk = 32'd866926 + 10; settle;                // SEP start
            burst(1'b0, 5'd1); chk("prev at a recording start -> the mark before", skip_tgt, 762000);
        end
        8: begin
            load("vcd"); send(blob_n);
            chk("vcd kind", kind, 2); chk("vcd nav_on", nav_on, 1);
            probe_all;
        end
        default: begin $display("no such arm"); $fatal(1); end
        endcase

        if (errors == 0) $display("PASS lin_toc_tb arm %0d", arm);
        else begin $display("FAIL lin_toc_tb arm %0d: %0d errors", arm, errors); $fatal(1); end
        $finish;
    end

    initial begin #2000000000; $display("FAIL lin_toc_tb: TIMEOUT"); $fatal(1); end
endmodule
