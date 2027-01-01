// fw_cdtext_tb.sv -- an audio CD's names end to end (docs/cdda.md "Names on screen"): the two
// downloads (dvd/toc_store.sv), the copy and the rows (dvd/fw/cdtext.h in dvd/fw/player_ov.hex,
// wired as emu.sv wires them) and the picture (dvd/ov_draw.sv). The blobs and the rows each
// track must show come from tools/cdtext_ref.py, the pixels from dvd/hud_font2.mem and a model
// here. Scored with !== throughout; $fatal on any FAIL.
//   [store]  a good blob commits; a wrong magic, version, count or length does not, nor one over
//            the room; a mount clears it, and a table that reaches entry 128. None of it moves
//            the track table's own outputs
//   [rows]   every track of a 3-track and a 99-track disc: the three rows' cells
//   [vis]    up only on a CD, with the line, with text; gone at a mount and while the line is
//            hidden; never up while its cells are another disc's
//   [scroll] a long title: unmoved for the hold, then every offset in turn to its end, and back
//   [draw]   every pixel of the rows' box and a margin, 480 lines and a short picture
//   [skip]   track skips pressed all through a copy land on the right entry (the copy borrows
//            the skip's read port), the table's numbers stay up, and the copy is still whole
//   [ioerr] [pass]
`timescale 1ns/1ps
module fw_cdtext_tb;
    parameter FW_HEX = "dvd/fw/player_ov.hex";
    parameter REF    = ".sim/cdtext/ref";
    parameter PART   = 1;               // 1: three tracks, [store] to [scroll]; 2: 99 tracks, [skip] and every row
    localparam SETTLE = 400000;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    reg         dl = 0, wr = 0, mount = 0, cdda = 1, pset = 0, disp = 0, chap = 0, chap_dir = 0, menu = 0;
    reg  [26:0] addr = 0;  reg [7:0] dout = 0;  reg [15:0] idx = 0;
    reg  [4:0]  chap_mag = 1;
    reg  [31:0] lin = 0;
    reg  [11:0] act_w = 720, act_h = 480, short_h = 0;

    wire [23*32-1:0] out_flat;  wire [15:0] pulse;
    wire        s_valid, s_nav, s_fire, x_v, s_fresh;  wire [1:0] s_kind;  wire [2:0] x_gen;
    wire [10:0] s_n;  wire [31:0] s_tot, s_start, s_end, s_tgt;  wire [3:0] s_gen;
    wire [48:0] s_rd;  wire [7:0] s_cur, s_ntr;
    toc_store store (.clk(clk), .rst_n(~rst), .ioctl_download(dl), .ioctl_wr(wr),
        .ioctl_addr(addr), .ioctl_dout(dout), .ioctl_index(idx), .mount(mount),
        .fw_w(1'b0), .fw_wk(2'd0), .fw_wdata(32'd0), .from_main(),
        .toc_valid(s_valid), .kind(s_kind), .nav_on(s_nav), .n_ent(s_n), .total_blk(s_tot),
        .gen(s_gen), .txt_valid(x_v), .txt_gen(x_gen), .raddr(out_flat[19*32 +: 10]), .rdata(s_rd),
        .fw_start(out_flat[16*32 +: 32]), .fw_end(out_flat[17*32 +: 32]),
        .fw_trk(out_flat[18*32 +: 32]), .fw_echo(out_flat[19*32 + 12 +: 4]),
        .fw_fire(pulse[6]), .fw_fire_end(pulse[7]), .fresh(s_fresh), .n_tracks(s_ntr),
        .cur_track(s_cur), .cur_start(s_start), .cur_end(s_end), .cur_blk10(),
        .past_start(), .skip_fire(s_fire), .skip_tgt(s_tgt));
    reg [31:0] jmp_q = 0;
    always @(posedge clk) if (s_fire) jmp_q <= s_tgt;

    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack, io_err;
    wire [37*32-1:0] in_flat = {32'd0,
        32'd0, 32'd0, {3{32'd0}},                                // 35, 34; 33..31
        32'h0000_0101,                                           // 30: 1/1
        20'd0, 12'h400,                                          // 29: TR
        32'd0, 32'd0, 32'd0, 32'd0,                              // 28..25
        lin, 15'd0, s_rd[48:32], s_rd[31:0], s_tot,              // 24..21
        5'd0, x_gen, x_v, s_nav, chap_mag, chap_dir, s_gen, s_valid, s_n,   // 20 IN_TOC_HDR
        32'd0, 32'h0010_0100, {4{32'd0}},                        // 19..14
        jmp_q, 10'd0, 1'b0, 2'd0, cdda, 1'b0, 1'b1, 16'd0,       // 13, 12 IN_LIN_CTL
        32'd0, 32'd0,                                            // 11, 10
        32'd3000000, 32'd0, 32'd3000000, 32'd0, lin,             // 9..5
        26'd0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b1,               // 4
        32'd0, 32'd0,                                            // 3, 2
        cdda, 1'b1, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0, menu, act_h, act_w,   // 1 IN_OV_GEO
        32'd1};
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    wire io_rw_stb, io_vw_stb, io_hw_stb, ov_we;  wire [13:2] rw_addr;  wire [31:0] rw_wdata;
    fw_io #(.NIN(37), .NOUT(23), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(), .rw_addr(rw_addr), .rw_wdata(rw_wdata), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),
        .hw_stb(io_hw_stb), .hw_ack(io_hw_stb), .hw_rdata(32'h8000_0000),
        .ov_we(ov_we), .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat(in_flat),
        .out_flat(out_flat),
        .ev_pulse({1'b0, mount, pset, disp, 16'd0, chap & s_nav, 4'd0, chap, 1'b0, s_fire, 1'b0, 1'b0, mount, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(2'd0), .io_err(io_err));

    reg  [11:0] h_pos = 0, v_pos = 0;
    wire        d_on;  wire [23:0] d_rgb;  wire [3:0] d_a;
    ov_draw #(.BAR_QX_ADJ(4), .HUD_QX_ADJ(5)) dut (.clk(clk), .rst_n(~rst), .h_pos(h_pos), .v_pos(v_pos),
        .short_h(short_h), .we(ov_we), .waddr(rw_addr[9:2]), .wdata(rw_wdata), .pal_idx(4'd0), .pal_rgb(),
        .bar_on(), .bar_rgb(), .bar_alpha(), .hud_on(d_on), .hud_rgb(d_rgb), .hud_alpha(d_a));

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    `include "fw_pass.svh"
    reg f_store = 0, f_rows = 0, f_vis = 0, f_scr = 0, f_draw = 0, f_skip = 0, f_ioerr = 0;
    always @(posedge clk) if (!rst && io_err !== 1'b0 && !f_ioerr) begin f_ioerr <= 1;
        $display("fw_cdtext_tb: [f_ioerr] cycle %0d: unmapped access near %h", cyc, io_addr); end
    task automatic wait_c(input integer c); repeat (c) @(posedge clk); endtask
    `define CK(f, c, msg) if (!(c)) begin if (!f) begin $write("fw_cdtext_tb: [%s] cycle %0d: ", `"f`", cyc); $display msg; end f = 1; end

    // ---- the downloads ----
    reg [7:0] blob [0:8191];  integer blen = 0;
    reg [7:0] rref [0:99*96-1];
    task automatic load_ref(input [8*8-1:0] name);
        reg [8*256-1:0] f;
        begin
            for (int i = 0; i < 8192; i++) blob[i] = 8'hxx;
            $sformat(f, "%0s/%0s.hex", REF, name);      $readmemh(f, blob);
            $sformat(f, "%0s/%0s.rows.hex", REF, name); $readmemh(f, rref);
            blen = {blob[7], blob[6]};
        end
    endtask
    task automatic send(input integer index, input integer n, input integer gap);
        begin
            @(negedge clk); idx = index[15:0]; dl = 1; wait_c(3);
            for (int i = 0; i < n; i++) begin
                @(negedge clk); addr = i[26:0]; dout = blob[i]; wr = 1; @(negedge clk); wr = 0; if (gap > 0) wait_c(gap);
            end
            @(negedge clk); dl = 0; wait_c(4);
        end
    endtask
    reg [7:0] keep [0:8191];
    // a v1 table: track k starts at k * 1000 blocks
    task automatic send_toc(input integer n);
        integer t;
        begin
            for (int i = 0; i < 8192; i++) keep[i] = blob[i];
            {blob[0], blob[1], blob[2], blob[3]} = "CDTC";
            blob[4] = 1; blob[5] = n[7:0]; blob[6] = 0; blob[7] = 0; t = n * 1000;
            {blob[11], blob[10], blob[9], blob[8]} = t;
            for (int k = 0; k < n; k++) begin t = k * 1000; {blob[15 + 4*k], blob[14 + 4*k], blob[13 + 4*k], blob[12 + 4*k]} = t; end
            send(250, 12 + 4 * n, 0);
            for (int i = 0; i < 8192; i++) blob[i] = keep[i];
        end
    endtask
    // a v2 table of n entries, to reach past 128
    task automatic send_v2(input integer n);
        integer t;
        begin
            for (int i = 0; i < 8192; i++) keep[i] = blob[i];
            for (int i = 0; i < 8192; i++) blob[i] = 0;
            {blob[0], blob[1], blob[2], blob[3]} = "CDTC";
            blob[4] = 2; blob[5] = 1; blob[6] = n[7:0]; blob[7] = n[15:8]; t = n * 10;
            {blob[11], blob[10], blob[9], blob[8]} = t;
            for (int k = 0; k < n; k++) begin t = k * 10; {blob[18 + 8*k], blob[17 + 8*k], blob[16 + 8*k]} = t[23:0]; blob[22 + 8*k] = 1; end
            send(250, 16 + 8 * n, 0);
            for (int i = 0; i < 8192; i++) blob[i] = keep[i];
        end
    endtask
    task automatic do_mount(); begin @(negedge clk); mount = 1; @(negedge clk); mount = 0; wait_c(20000); end endtask   // the Main sends nothing before its next poll
    task automatic persist(); begin wait_c(40000); @(negedge clk); pset = 1; @(negedge clk); pset = 0; end endtask
    task automatic up(input integer bound);
        integer t; begin t = cyc; while (!dut.inf_vis && cyc - t < bound) wait_c(50); end
    endtask

    // ---- a refusal: byte i changed, or another length ----
    task automatic refuse(input integer i, input [7:0] v, input integer n, input [8*16-1:0] what);
        reg [7:0] was; reg [2:0] g;
        begin
            was = blob[i]; blob[i] = v; g = x_gen;
            send(249, n, 0);
            `CK(f_store, x_v === 1'b0 && x_gen === g, ("%0s: committed (valid %b, gen %0d)", what, x_v, x_gen))
            blob[i] = was;
        end
    endtask

    // ---- the rows against the reference ----
    function automatic [7:0] want(input integer t, input integer i); want = rref[t * 96 + i]; endfunction
    integer n_rows = 0;
    task automatic rows(input integer t, input integer full);       // full 0: scrolled rows may have moved
        begin
            for (int i = 0; i < 96; i++)
                if (full || want(t, i) === 8'h3f || want(t, (i / 32) * 32 + 31) === 8'h3f)
                    `CK(f_rows, dut.plane[128 + i] === want(t, i), ("track %0d row %0d col %0d: %h, want %h", t + 1, i / 32, i % 32, dut.plane[128 + i], want(t, i)))
            n_rows++;
        end
    endtask

    // ---- the picture, from the font and the reference ----
    reg [15:0] font [0:2047];  integer n_px = 0, n_lit = 0;
    task automatic scan(input integer t);
        integer x0, bw, vv, ix, iy, c;  reg [1:0] cls;  reg e_on;  reg [23:0] e_rgb;  reg [3:0] e_a;  reg [7:0] g;
        begin
            bw = act_w >= 544 ? 512 : 256; x0 = (act_w - bw) / 2;
            for (int y = 0; y < (short_h != 0 ? act_h : act_h - 100); y++) begin
                vv = short_h != 0 ? 2 * y - act_h : y;
                iy = vv - (act_h - 208);
                if (iy >= -6 && iy < 102) begin
                    @(negedge clk); v_pos = y[11:0]; h_pos = x0 - 12; repeat (8) @(negedge clk);
                    for (int x = x0 - 12; x < x0 + bw + 8; x++) begin
                        @(negedge clk);
                        ix = h_pos + 2 - x0;
                        e_on = 0; e_rgb = 0; e_a = 0;
                        if (ix >= 0 && ix < bw && iy >= 0 && iy < 96) begin
                            c = bw == 512 ? ix / 16 : ix / 8;
                            g = want(t, (iy / 32) * 32 + c);
                            cls = font[{g[7], g[5:0], 4'((iy % 32) / 2)}] >> (2 * (7 - (bw == 512 ? (ix / 2) % 8 : ix % 8)));
                            if (cls == 2) begin e_on = 1; e_a = 15; e_rgb = g[6] ? 24'hFFC820 : 24'hFFFFFF; end
                            else if (cls == 1) begin e_on = 1; e_a = 15; end
                            else if (g !== 8'h3f) begin e_on = 1; e_a = 6; end
                        end
                        if (x >= x0 - 8) begin
                            `CK(f_draw, {d_on, d_rgb, d_a} === {e_on, e_rgb, e_a}, ("x %0d y %0d: %b %h %0d, want %b %h %0d (cell %h)", h_pos + 2, y, d_on, d_rgb, d_a, e_on, e_rgb, e_a, g))
                            n_px++; if (e_on) n_lit++;
                        end
                        h_pos = h_pos + 1;
                    end
                end
            end
        end
    endtask

    // never another disc's: shown only while the store has text and this is a CD (a round's grace)
    integer bad_up = 0;
    always @(posedge clk) begin
        bad_up <= (dut.inf_vis && !(x_v && cdda)) ? bad_up + 1 : 0;
        if (bad_up == 100000 && !rst) begin f_vis = 1; $display("fw_cdtext_tb: [f_vis] cycle %0d: names up with no text", cyc); end
    end

    // the copy shares OUT_TOC_ADDR with the track table's echo: once published, it stays so
    reg fr_q = 0;  reg [3:0] ge_q = 0;
    always @(posedge clk) if (!rst) begin
        fr_q <= s_fresh; ge_q <= s_gen;
        if (fr_q && !s_fresh && s_valid && s_gen == ge_q && !f_skip) begin
            f_skip = 1; $display("fw_cdtext_tb: [f_skip] cycle %0d: the track table's numbers went blank", cyc); end
    end

    integer nohit = 0, t0, k, n_skip = 0, n_copyskip = 0, off, last, seen, holdc;  reg [2:0] g0;  reg [31:0] wt;  reg hit;
    localparam [50*8-1:0] LONGT = "It's a Very Long Title That Cannot Fit On One Line";
    function automatic [7:0] lc(input integer i);
        reg [7:0] ch; begin ch = LONGT[8 * (49 - i) +: 8]; lc = 8'h40 | (ch < 64 ? {2'b10, ch[5:0]} : ch >= 96 ? {3'b100, ch[4:0]} : ch - 8'd49); end
    endfunction
    initial begin
        $readmemh("dvd/hud_font2.mem", font);
        wait_c(4); rst = 0; wait_c(60000);

        if (PART == 1) begin : three
        // ---- [store] ----
        load_ref("small");
        do_mount(); send_toc(3); g0 = s_gen;
        refuse(0, "X", blen, "magic");         refuse(3, "C", blen, "magic 4");
        refuse(4, 2, blen, "version");         refuse(5, 0, blen, "no tracks");
        refuse(6, blob[6] + 8'd6, blen, "declared longer");
        refuse(0, "C", blen - 6, "short");     refuse(0, "C", blen - 1, "a byte short");
        refuse(0, "C", 5, "cut in the header");
        blob[6] = 8'h06; blob[7] = 8'h15; for (int i = blen; i < 5382; i++) blob[i] = 0;      // 5382: one entry over
        send(249, 5382, 0); `CK(f_store, x_v === 1'b0, ("over the room: committed"))
        load_ref("small");
        send(249, blen, 0);
        `CK(f_store, x_v === 1'b1 && x_gen === 3'd1, ("a good blob did not commit (valid %b gen %0d)", x_v, x_gen))
        `CK(f_store, s_valid === 1'b1 && s_gen === g0 && s_n === 11'd3 && s_tot === 32'd3000, ("the track table moved"))
        do_mount(); `CK(f_store, x_v === 1'b0, ("a mount left the text"))
        send(249, blen, 0); send_v2(140);
        `CK(f_store, x_v === 1'b0 && s_valid === 1'b1, ("a table over entry 128 left the text (valid %b, table %b)", x_v, s_valid))

        // ---- [vis] [rows] [draw]: three tracks ----
        do_mount(); send_toc(3); persist(); wait_c(SETTLE);
        `CK(f_vis, dut.stat_vis === 1'b1 && dut.inf_vis === 1'b0, ("line %b, names %b before any text", dut.stat_vis, dut.inf_vis))
        lin = 500; send(249, blen, 2); up(3000000);
        `CK(f_vis, dut.inf_vis === 1'b1, ("the names never came up"))
        rows(0, 1); scan(0);
        if ($test$plusargs("xrun")) disable three;              // Icarus: the X checks only
        lin = 2500; wait_c(SETTLE); rows(2, 1);
        act_w = 352; act_h = 240; short_h = 240; wait_c(SETTLE); scan(2);
        act_w = 720; act_h = 480; short_h = 0; wait_c(SETTLE);
        @(negedge clk); disp = 1; @(negedge clk); disp = 0; wait_c(SETTLE / 4);
        `CK(f_vis, dut.stat_vis === 1'b0 && dut.inf_vis === 1'b0, ("Display hid the line (%b), not the names (%b)", dut.stat_vis, dut.inf_vis))
        lin = 500; wait_c(SETTLE / 4);
        @(negedge clk); disp = 1; @(negedge clk); disp = 0; t0 = cyc;
        while (!dut.inf_vis && cyc - t0 < SETTLE) @(posedge clk);
        `CK(f_vis, dut.inf_vis === 1'b1, ("Display did not bring the names back")) rows(0, 1);
        cdda = 0; wait_c(SETTLE / 4); `CK(f_vis, dut.inf_vis === 1'b0, ("up on something that is not a CD"))
        cdda = 1; up(3000000); `CK(f_vis, dut.inf_vis === 1'b1, ("not back on the CD")) rows(0, 1);
        menu = 1; wait_c(SETTLE / 4); `CK(f_vis, dut.inf_vis === 1'b0, ("up over a menu")) menu = 0; wait_c(SETTLE);

        // ---- [scroll]: title 2 is 50 characters ----
        lin = 1500; t0 = cyc; last = 0; seen = 0; holdc = 0;
        while (dut.plane[128] !== lc(0) && cyc - t0 < SETTLE) @(posedge clk);
        t0 = cyc; wait_c(SETTLE / 2); rows(1, 1);
        while (seen < 20 && cyc - t0 < 12000000) begin
            wait_c(100);
            for (off = 0; off < 19; off++) begin
                hit = 1; for (int i = 0; i < 32; i++) if (dut.plane[128 + i] !== lc(off + i)) hit = 0;
                if (hit) break;
            end
            nohit = hit ? 0 : nohit + 1;
            `CK(f_scr, nohit < 100, ("no offset of the title matches the row"))
            if (hit && off != last) begin
                `CK(f_scr, off == (last == 18 ? 0 : last + 1), ("offset %0d after %0d", off, last))
                if (last == 0) `CK(f_scr, cyc - t0 > 800000, ("moved after %0d cycles", cyc - t0))
                if (last == 18) `CK(f_scr, cyc - holdc > 800000, ("held its end for %0d cycles", cyc - holdc))
                holdc = cyc; last = off; seen = seen + 1;
            end
        end
        `CK(f_scr, seen == 20, ("%0d steps of the scroll seen, want 20", seen))
        for (int i = 32; i < 96; i++) `CK(f_scr, dut.plane[128 + i] === want(1, i), ("a short line moved with it (cell %0d)", i))
        end

        if (PART == 2) begin
        // ---- [skip]: 99 tracks, skips through the copy ----
        load_ref("full");
        do_mount(); send_toc(99); persist(); wait_c(SETTLE); lin = 40500;
        send(249, blen, 0); wait_c(50000);
        for (k = 0; k < 24; k++) begin
            chap_dir = k[0]; chap_mag = 1 + (k * 7) % 31;
            @(negedge clk); chap = 1; @(negedge clk); chap = 0;
            if (!dut.inf_vis) n_copyskip++;
            t0 = cyc; hit = 0;
            while (cyc - t0 < 40000) begin @(negedge clk); if (s_fire) begin hit = 1; wt = s_tgt; t0 = cyc - 40000; end end
            // 500 blocks into entry 40: past the 3 s point, so Previous counts this one
            off = chap_dir ? 40 + chap_mag : (40 - (chap_mag - 1)); if (off < 0) off = 0;
            `CK(f_skip, hit && wt === off * 1000, ("skip %0d by %0d: fired %b at %0d, want %0d", chap_dir, chap_mag, hit, wt, off * 1000))
            n_skip++; wait_c(20000 + 997 * k);
        end
        up(12000000); `CK(f_skip, dut.inf_vis === 1'b1, ("the copy never finished"))
        // ---- [rows]: every one of them ----
        for (k = 98; k >= 0; k--) begin
            lin = k * 1000 + 700; wait_c(250000);
            `CK(f_rows, s_cur === k + 1, ("the track table says %0d, want %0d", s_cur, k + 1))
            rows(k, 0);
        end
        end
        $display("fw_cdtext_tb: %0d tracks' rows, %0d pixels (%0d lit), %0d skips (%0d in the copy), %0d cycles", n_rows, n_px, n_lit, n_skip, n_copyskip, cyc);
        if (PART == 2 ? n_rows < 99 || n_copyskip < 12 : n_rows < 1 || n_lit < 8000) $fatal(1, "fw_cdtext_tb: bench invalid: not enough reached");
        $display("[store] %s",  f_store ? "FAIL" : "PASS");
        $display("[rows] %s",   f_rows  ? "FAIL" : "PASS");
        $display("[vis] %s",    f_vis   ? "FAIL" : "PASS");
        $display("[scroll] %s", f_scr   ? "FAIL" : "PASS");
        $display("[draw] %s",   f_draw  ? "FAIL" : "PASS");
        $display("[skip] %s",   f_skip  ? "FAIL" : "PASS");
        $display("[ioerr] %s",  f_ioerr ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_store | f_rows | f_vis | f_scr | f_draw | f_skip | f_ioerr | f_pass) $fatal(1, "fw_cdtext_tb: FAIL");
        $display("fw_cdtext_tb: PASS");
        $finish;
    end
endmodule
