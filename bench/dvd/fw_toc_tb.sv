// fw_toc_tb.sv -- the player firmware's track-table walk and skip resolver (dvd/fw/toc.h,
// behind dvd/toc_store.sv) against dvd/cdda_toc.sv, the module they replaced.
//
// dvd/fw_cpu_sys.sv runs dvd/fw/player.hex behind dvd/fw_io.sv, wired as emu.sv wires it;
// dvd/cdda_toc.sv runs beside it on the same ioctl downloads, mounts, playhead and chapter
// bursts, and is the oracle. Tables: format v2 (DVD-VR recordings + chapter marks, VCD,
// flat) and v1 (audio CD), 1..1024 entries (1024 exactly, too), rates and none, equal
// starts, a total below the last start; downloads refused for their magic, version, n = 0,
// n = 1025, a byte short or long, total 0; a download on another index. Playheads inside
// entries, at their first and last block, before the first entry, at and past the image
// end (the current entry is HELD there), and at Previous's 3 s boundary (+-1). Bursts of
// 1..31 presses both ways, the last entry and past it (the image end).
//
// Scored with !== throughout; each arm "[arm] PASS/FAIL", $fatal on any FAIL.
//   [store]   toc_valid, kind, nav_on, n_ent, total_blk: toc_store's commit logic (copied
//             from cdda_toc) equals the oracle's, cycle for cycle
//   [outputs] cur_start, cur_end, cur_blk10, cur_track, n_tracks (while toc_store says
//             fresh) and past_start (while fresh, or with no table): each value the
//             store shows is one the oracle held within LAG. The oracle can be the LATER
//             one (its sweep is up to 2 x 1,025 cycles; a firmware pass ~100 cycles after a
//             move), so the store's outputs are compared DLY cycles delayed. Not fresh:
//             every masked output must read 0.
//   [skip]    every oracle skip_fire is matched by a store skip_fire with the same target,
//             in the same order, within LAG either side; none extra
//   [seam]    (a) at each change of the store's cur_track, the whole tuple {start, end,
//             blk10, track, n_tracks} is one the oracle held (emu's toc_rec_chg is
//             registered off cur_track and the HUD then reads the bounds: START/END must be
//             up before TRK). (b) emu's cdda_skip_hold, modelled: from a skip's fire until
//             the firmware takes that EV_JUMP (it reads the envelope first), the hold is
//             set -- an ack for an EARLIER jump in a later strobe store would clear it. The
//             bench fires unrelated jumps (A-B, D-pad) around the skips for this.
//   [settle]  each commit is fresh within (n / 16 + 4) passes (the scan, then the lookup)
//   [err]     toc_err stays 0 through every well-formed case; then, each from a CPU reset:
//             a skip whose table is re-downloaded before the firmware takes it is dropped
//             (no fire) and sets toc_err; a table whose starts do not ascend is never
//             published (fresh stays 0) and sets toc_err, and its skip is dropped
//   [lin]     the clock's track-relative inputs, formed in the firmware since the fw_io trim
//             (player.c read_lin_in, toc.h toc_bounds) where emu.sv formed them: dvd/lin_rate.sv
//             (+ secs_bcd) runs on emu's old expressions over the STORE's gated bounds
//             (nav_on ? clamp(bar - cur_start) : bar), and the firmware's preview clock
//             (OUT_SEC2) is a value it held within LAG. The preview request is held on and the
//             rate is the fixed CD rate, so the PREV job re-runs on every change of its input
//             on both sides (no tick placement, no rate publish between). The position and
//             total share toc_bounds; check_fw_io_wiring.py pins their text.
//   [ioerr] [pass]
// Bench validity ($fatal): no event overrun; every table kind, path and skip kind reached;
// previews floored (target before the start), relative and raw (no navigating table).
`timescale 1ns/1ps
module fw_toc_tb;
    `include "fw_bcd.svh"
    parameter FW_HEX = "dvd/fw/player.hex";
    parameter NSEG   = 40;              // random segments after the directed ones
    localparam DLY = 2300;              // > two oracle sweeps at 1,024 entries
    localparam LAG = 2 * 5400 + DLY + 600;
    reg clk = 0, rst = 1;
    always #18.5 clk = ~clk;

    // ---- stimulus ----
    reg         dl = 0, wr = 0;  reg [26:0] addr = 0;  reg [7:0] dout = 0;  reg [15:0] idx = 16'd250;
    reg         mount = 0, chap = 0, chap_dir = 0, ojump = 0;
    reg  [4:0]  chap_mag = 5'd1;
    reg  [31:0] lin = 0, bar = 0;           // bar: the seek bar's target (IN_PREV_RBN, raw)
    reg         cmp_on = 1, skip_cmp = 1;

    // ---- the oracle ----
    wire        o_valid, o_nav, o_past, o_fire;  wire [1:0] o_kind;
    wire [7:0]  o_ntr, o_cur;  wire [31:0] o_start, o_end, o_tgt;  wire [15:0] o_b10;
    cdda_toc oracle (.clk(clk), .rst_n(~rst), .ioctl_download(dl), .ioctl_wr(wr),
        .ioctl_addr(addr), .ioctl_dout(dout), .ioctl_index(idx), .mount(mount), .lin_blk(lin),
        .toc_valid(o_valid), .kind(o_kind), .nav_on(o_nav), .n_tracks(o_ntr), .cur_track(o_cur),
        .cur_start(o_start), .cur_end(o_end), .cur_blk10(o_b10), .skip_req(chap & o_nav),
        .skip_fwd(chap_dir), .skip_mag(chap_mag), .past_start(o_past), .skip_fire(o_fire),
        .skip_tgt(o_tgt));

    // ---- the store and the firmware (emu.sv's wiring, io.h's slots) ----
    wire [23*32-1:0] out_flat;  wire [15:0] pulse;
    wire        s_valid, s_nav, s_fresh, s_past, s_fire;  wire [1:0] s_kind;
    wire [10:0] s_n;  wire [31:0] s_tot, s_start, s_end, s_tgt;  wire [3:0] s_gen;
    wire [48:0] s_rd;  wire [7:0] s_ntr, s_cur;  wire [15:0] s_b10;
    toc_store store (.clk(clk), .rst_n(~rst), .ioctl_download(dl), .ioctl_wr(wr),
        .ioctl_addr(addr), .ioctl_dout(dout), .ioctl_index(idx), .mount(mount),
        .toc_valid(s_valid), .kind(s_kind), .nav_on(s_nav), .n_ent(s_n), .total_blk(s_tot),
        .gen(s_gen), .raddr(out_flat[19*32 +: 10]), .rdata(s_rd),
        .fw_start(out_flat[16*32 +: 32]), .fw_end(out_flat[17*32 +: 32]),
        .fw_trk(out_flat[18*32 +: 32]), .fw_echo(out_flat[19*32 + 12 +: 4]),
        .fw_fire(pulse[6]), .fw_fire_end(pulse[7]), .fresh(s_fresh), .n_tracks(s_ntr),
        .cur_track(s_cur), .cur_start(s_start), .cur_end(s_end), .cur_blk10(s_b10),
        .past_start(s_past), .skip_fire(s_fire), .skip_tgt(s_tgt));
    wire        s_err = out_flat[19*32 + 16];
    // emu's jump mux and latch: the track skip, or an unrelated jump (A-B / D-pad)
    wire        jmp_fire = s_fire | ojump;
    reg  [31:0] jmp_base_q = 0;
    always @(posedge clk) if (jmp_fire) jmp_base_q <= s_fire ? s_tgt : 32'd12345;
    wire        toc_skip_ev = chap & s_nav;

    // ---- [lin]: the clock on an audio CD (fixed rate), the preview request held on ----
    wire [31:0] lin_ctl = {10'd0, 1'b1 /* prev_req */, 2'd0 /* fs */, 1'b1 /* cdda */,
                           1'b0 /* raw */, 1'b1 /* en */, 16'd0};
    // emu.sv's expressions before the trim, over the store's outputs (its cur_start/cur_end
    // are fresh ? fw_start/fw_end : 0)
    wire [31:0] o_lpos  = s_nav ? (lin - s_start) : lin;
    wire [31:0] o_ltot  = s_nav ? (s_end - s_start) : 32'd1;          // IN_T_LAST 0, + 1
    wire [31:0] o_lprev = s_nav ? ((bar <= s_start) ? 32'd0 : (bar - s_start)) : bar;
    wire [16:0] l_cur, l_tot, l_prev;  wire [31:0] lb0, lb1, lb2, lb3;
    lin_rate lin_oracle (.clk(clk), .rst_n(~rst), .en(1'b1), .raw_mode(1'b0), .cdda_mode(1'b1),
        .cdda_fs(2'd0), .host_blk10(16'd0), .mount(mount), .flush(1'b0), .sec_tick(1'b0),
        .vid_pts(33'd0), .vid_pts_valid(1'b0), .lin_blk(o_lpos), .total_blk(o_ltot),
        .prev_rbn(o_lprev), .prev_req(1'b1), .blk10(), .blk10_ok(), .cur_secs(l_cur),
        .total_secs(l_tot), .prev_secs(l_prev), .prev_ok(), .time_ok());
    secs_bcd lin_bcd (.clk(clk), .rst_n(~rst), .secs0(l_cur), .secs1(l_tot), .secs2(l_prev),
        .secs3(17'd0), .bcd0(lb0), .bcd1(lb1), .bcd2(lb2), .bcd3(lb3));

    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire        io_err;  wire [31:0] ev_ovr;
    wire [29*32-1:0] in_flat = {
        {4{32'd0}},                                              // 28..25: trick idle (IN_TRICK 0), 25 unused
        lin,                                                     // 24 IN_TOC_LIN
        15'd0, s_rd[48:32],                                      // 23 IN_TOC_HI
        s_rd[31:0],                                              // 22 IN_TOC_LO
        s_tot,                                                   // 21 IN_TOC_TOT
        9'd0, s_nav, chap_mag, chap_dir, s_gen, s_valid, s_n,    // 20 IN_TOC_HDR
        32'd0, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0,                // 19..14
        jmp_base_q, lin_ctl, 32'd0, 32'd0,                       // 13..10 (12 IN_LIN_CTL)
        32'd0, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0,                // 9..4: not in a title (7 IN_T_LAST 0)
        32'd0, bar, 32'd0, 32'd0};                               // 3..0 (2 IN_PREV_RBN)
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    // The reader window as emu.sv has it (RW_EN=1), with no reader: every access is
    // answered at once with 0, so JOB reads "no job" and rd_pass does nothing.
    wire io_rw_stb;
    wire io_vw_stb, io_hw_stb;
    fw_io #(.NIN(37), .NOUT(23), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(io_rw_stb), .rw_we(), .rw_addr(), .rw_wdata(), .rw_ack(io_rw_stb), .rw_rdata(32'd0),
        .vw_stb(io_vw_stb), .vw_ack(io_vw_stb), .vw_rdata(32'h8000_0000),   // the VM: claimed, idle
        .hw_stb(io_hw_stb), .hw_ack(io_hw_stb), .hw_rdata(32'h8000_0000),   // the HLI window: the same
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat({{8{32'd0}} /* 36..29: the status line's and the logo's */, in_flat}),
        .out_flat(out_flat),
        // EV_TOC_SKIP .. EV_PTS; EV_CANCEL is jump_ack | chap_pulse in emu
        .ev_pulse({17'd0 /* the overlays' */, 3'd0, toc_skip_ev, 4'd0, chap, 1'b0, jmp_fire, 1'b0, 1'b0, mount, 1'b0}),
        .pulse_out(pulse), .ev_dat(96'd0), .cap_in(2'd0), .io_err(io_err));
    assign ev_ovr = io.ev_ovr;
    wire fw_ack = pulse[2];

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    `include "fw_pass.svh"

    // ---- [store] ----
    reg f_store = 0;
    always @(posedge clk) if (!rst) begin
        if ((s_valid !== o_valid || s_kind !== o_kind || s_nav !== o_nav ||
             s_n !== oracle.n_ent || s_tot !== oracle.total_blk) && !f_store) begin
            $display("fw_toc_tb: [store] cycle %0d: store v%b k%0d nav%b n%0d tot%0d, oracle v%b k%0d nav%b n%0d tot%0d",
                     cyc, s_valid, s_kind, s_nav, s_n, s_tot, o_valid, o_kind, o_nav, oracle.n_ent, oracle.total_blk);
            f_store <= 1;
        end
    end

    // ---- [outputs]: the store's outputs DLY cycles late, against the oracle's ----
    localparam HW = 96;
    wire [HW-1:0] s_tup = {s_start, s_end, s_b10, s_cur, s_ntr};
    wire [HW-1:0] o_tup = {o_start, o_end, o_b10, o_cur, o_ntr};
    reg  [HW+3:0] dh [0:4095];
    always @(posedge clk) dh[cyc % 4096] <= {s_tup, s_past, s_fresh, s_valid, cmp_on};
    wire [HW+3:0] dd = cyc >= DLY ? dh[(cyc - DLY) % 4096] : {(HW+4){1'b0}};
    wire          d_fresh = dd[2], d_valid = dd[1], d_on = dd[0] & cmp_on & !rst;
    wire f_r_start, f_r_end, f_r_b10, f_r_cur, f_r_ntr, f_r_past;
    toc_ring #(.W(32), .LAG(LAG), .NAME("outputs start")) r1 (.clk(clk), .rst(rst), .on(d_on & d_fresh),
        .r(o_start), .f(dd[HW+3 -: 32]), .fail(f_r_start));
    toc_ring #(.W(32), .LAG(LAG), .NAME("outputs end")) r2 (.clk(clk), .rst(rst), .on(d_on & d_fresh),
        .r(o_end), .f(dd[HW+3-32 -: 32]), .fail(f_r_end));
    toc_ring #(.W(16), .LAG(LAG), .NAME("outputs blk10")) r3 (.clk(clk), .rst(rst), .on(d_on & d_fresh),
        .r(o_b10), .f(dd[HW+3-64 -: 16]), .fail(f_r_b10));
    toc_ring #(.W(8), .LAG(LAG), .NAME("outputs track")) r4 (.clk(clk), .rst(rst), .on(d_on & d_fresh),
        .r(o_cur), .f(dd[HW+3-80 -: 8]), .fail(f_r_cur));
    toc_ring #(.W(8), .LAG(LAG), .NAME("outputs n_tracks")) r5 (.clk(clk), .rst(rst), .on(d_on & d_fresh),
        .r(o_ntr), .f(dd[HW+3-88 -: 8]), .fail(f_r_ntr));
    toc_ring #(.W(1), .LAG(LAG), .NAME("outputs past_start")) r6 (.clk(clk), .rst(rst),
        .on(d_on & (d_fresh | ~d_valid)), .r(o_past), .f(dd[3]), .fail(f_r_past));
    reg f_mask = 0;
    always @(posedge clk) if (!rst && !s_fresh && s_tup !== {HW{1'b0}} && !f_mask) begin
        $display("fw_toc_tb: [outputs] cycle %0d: not fresh but the store shows %h", cyc, s_tup);
        f_mask <= 1;
    end
    wire f_outputs = f_r_start | f_r_end | f_r_b10 | f_r_cur | f_r_ntr | f_r_past | f_mask;

    // ---- [skip]: two queues, matched in order, either side first ----
    reg [32:0] oq [0:4095];  integer oq_t [0:4095];  integer oq_n = 0;
    reg [32:0] sq [0:4095];  integer sq_t [0:4095];  integer sq_n = 0, mq = 0;
    reg f_skip = 0;
    integer n_fwd = 0, n_back = 0, n_end = 0, n_sfire = 0;
    always @(posedge clk) if (!rst) begin
        if (skip_cmp && o_fire) begin oq[oq_n % 4096] <= {1'b0, o_tgt}; oq_t[oq_n % 4096] <= cyc; oq_n <= oq_n + 1; end
        if (s_fire) n_sfire <= n_sfire + 1;
        if (skip_cmp && s_fire) begin
            sq[sq_n % 4096] <= {pulse[7], s_tgt}; sq_t[sq_n % 4096] <= cyc; sq_n <= sq_n + 1;
            if (pulse[7]) n_end <= n_end + 1;
        end
        if (mq < oq_n && mq < sq_n) begin
            if (oq[mq % 4096][31:0] !== sq[mq % 4096][31:0] && !f_skip) begin
                $display("fw_toc_tb: [skip] #%0d: store target %0d (cycle %0d), oracle %0d (cycle %0d)",
                         mq, sq[mq % 4096][31:0], sq_t[mq % 4096], oq[mq % 4096][31:0], oq_t[mq % 4096]);
                f_skip <= 1;
            end
            mq <= mq + 1;
        end else if (((mq < oq_n && cyc - oq_t[mq % 4096] > LAG) ||
                      (mq < sq_n && cyc - sq_t[mq % 4096] > LAG)) && !f_skip) begin
            $display("fw_toc_tb: [skip] #%0d unmatched for %0d cycles (oracle %0d fires, store %0d)",
                     mq, LAG, oq_n, sq_n);
            f_skip <= 1;
        end
    end

    // ---- [seam] ----
    // (a) oracle tuple history; the store's tuple at each cur_track change, checked at the end
    localparam NH = 32768;
    reg [HW-1:0] oh [0:NH-1];  integer oh_s [0:NH-1], oh_e [0:NH-1], oh_n = 0;
    reg [HW-1:0] se [0:NH-1];  integer se_t [0:NH-1], se_n = 0;
    reg [7:0] s_cur_d = 0;  reg s_fresh_d = 0;
    always @(posedge clk) if (!rst) begin
        if (oh_n == 0 || o_tup !== oh[(oh_n - 1) % NH]) begin
            if (oh_n > 0) oh_e[(oh_n - 1) % NH] <= cyc;
            oh[oh_n % NH] <= o_tup; oh_s[oh_n % NH] <= cyc; oh_e[oh_n % NH] <= 32'h7fffffff; oh_n <= oh_n + 1;
        end
        s_cur_d <= s_cur; s_fresh_d <= s_fresh;
        if (cmp_on && s_fresh && (s_cur !== s_cur_d || !s_fresh_d) && se_n < NH) begin
            se[se_n] <= s_tup; se_t[se_n] <= cyc; se_n <= se_n + 1;
        end
    end
    // (b) emu's cdda_skip_hold against the firmware's take of the skip's EV_JUMP
    reg hold = 0, unread = 0, f_seam_b = 0;
    integer n_ojump_near = 0, n_same = 0;    // passes with a jump ack AND a skip's fire
    reg p_ack = 0, p_fire = 0;
    always @(posedge clk) if (!rst) begin
        if (s_fire) hold <= 1; else if (fw_ack) hold <= 0;
        // a pass ends at the loop's CAP_STAT read (fw_pass.svh): count the passes that both
        // acked a jump and fired a skip, in whichever order the firmware stored them
        if (io_stb && io_ack && !io_we && io_addr == 32'h3000_0314) begin
            if (p_ack && p_fire) n_same <= n_same + 1;
            p_ack <= 0; p_fire <= 0;
        end else begin
            if (fw_ack) p_ack <= 1;
            if (s_fire) p_fire <= 1;
        end
        if (s_fire) unread <= 1;
        else if (io_stb && io_ack && io_we && io_addr == 32'h3000_0300 && io_wdata[4]) unread <= 0;
        if (unread && !hold && !f_seam_b) begin
            $display("fw_toc_tb: [seam] cycle %0d: cdda_skip_hold cleared before the firmware took the skip's jump", cyc);
            f_seam_b <= 1;
        end
    end else begin hold <= 0; unread <= 0; end

    // ---- [settle] ----
    integer t_commit = -1, n_commit_n = 0, settle_worst = 0, n_settle = 0;  reg f_settle = 0;
    reg [3:0] gen_d = 0;
    always @(posedge clk) if (!rst) begin
        gen_d <= s_gen;
        if (s_gen != gen_d && s_valid) begin t_commit <= cyc; n_commit_n <= s_n; end
        if (t_commit >= 0 && s_fresh) begin
            if (cyc - t_commit > settle_worst) settle_worst <= cyc - t_commit;
            n_settle <= n_settle + 1;
            t_commit <= -1;
        end else if (t_commit >= 0 && !s_valid) t_commit <= -1;
        else if (t_commit >= 0 && cmp_on && cyc - t_commit > (n_commit_n / 16 + 4) * PASS_MAX && !f_settle) begin
            $display("fw_toc_tb: [settle] a %0d-entry table not fresh %0d cycles after its commit", n_commit_n, cyc - t_commit);
            f_settle <= 1;
        end
    end else begin t_commit <= -1; gen_d <= 0; end

    wire f_lin;
    toc_ring #(.W(32), .LAG(LAG), .NAME("lin")) r_lin (.clk(clk), .rst(rst), .on(cmp_on & !rst),
        .r(lb2), .f(sec_bcd(out_flat[2*32 +: 32])), .fail(f_lin));

    // ---- [ioerr], validity ----
    reg f_ioerr = 0;
    integer n_lookup = 0, n_rec_chg = 0;  reg [7:0] o_cur_d = 0;
    always @(posedge clk) if (!rst) begin
        if (io_err) f_ioerr <= 1;
        if (io_stb && io_ack && io_we && io_addr == 32'h3000_0140) n_lookup <= n_lookup + 1;
        o_cur_d <= o_cur;
        if (o_cur != o_cur_d && o_cur != 0 && o_cur_d != 0) n_rec_chg <= n_rec_chg + 1;
        if (ev_ovr !== 32'd0) $fatal(1, "fw_toc_tb: bench invalid -- event overrun %b", ev_ovr);
    end

    // ---- helpers ----
    task automatic wait_c(input integer n); repeat (n) @(posedge clk); endtask
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + ({$random} % (hi - lo + 1));
    endfunction
    // the [lin] arm's own stream: drawing from $random's would move every later table,
    // burst and playhead, and with them the coverage the validity check counts on
    // (an LCG of its own: Verilator's $random(seed) is not independent of $random)
    reg [31:0] lseed = 32'h5eed_0b0b;
    function automatic integer lrnd(input integer lo, input integer hi);
        lseed = lseed * 32'd1103515245 + 32'd12345;
        lrnd = lo + ({1'b0, lseed[30:0]} % (hi - lo + 1));
    endfunction

    // the table under construction
    reg [31:0] t_st [0:1024];  reg [15:0] t_b10 [0:1024];  reg t_fl [0:1024];
    integer t_n = 0, t_tot = 0;
    localparam MAXB = 16 + 8 * 1025 + 16;
    reg [7:0] blob [0:MAXB-1];

    // mode: 0 mixed (marks), 1 all starts, 2 equal starts now and then, 3 descending once
    task automatic mk_table(input integer n, input integer mode, input integer rates);
        integer i, g;
        begin
            t_n = n;
            t_st[0] = rnd(0, 3) == 0 ? 0 : rnd(1, 5000);
            for (i = 0; i < n; i = i + 1) begin
                if (i > 0) begin
                    g = rnd(0, 9) == 0 ? rnd(1, 60000) : rnd(1, 3000);
                    if (mode == 2 && rnd(0, 5) == 0) g = 0;
                    t_st[i] = t_st[i - 1] + g;
                end
                t_fl[i] = (i == 0) || mode == 1 || rnd(0, 2) == 0;
                t_b10[i] = !rates ? 16'd0 : (rnd(0, 4) == 0 ? 16'd0 : rnd(100, 60000));
            end
            if (mode == 3 && n > 2) t_st[n / 2] = t_st[n / 2 - 1] - 1;   // out of order
            t_tot = t_st[n - 1] + rnd(1, 5000);
            if (rnd(0, 15) == 0 && t_st[n - 1] > 10) t_tot = t_st[n - 1] - rnd(0, 5);   // a total below the last start
        end
    endtask

    // bad: 0 none, 1 magic, 2 version, 3 a byte short, 4 a byte long, 5 total 0,
    // 6 n declared one more than sent, 7 n = 0
    integer blob_n;
    task automatic mk_blob(input integer ver, input integer kind, input integer bad);
        integer i, n_decl, b;
        begin
            n_decl = bad == 7 ? 0 : bad == 6 ? t_n + 1 : t_n;
            blob[0] = bad == 1 ? "X" : "C"; blob[1] = "D"; blob[2] = "T"; blob[3] = "C";
            blob[4] = bad == 2 ? 8'd3 : ver[7:0];
            b = (bad == 5) ? 0 : t_tot;
            if (ver == 2) begin
                blob[5] = kind[7:0]; blob[6] = n_decl[7:0]; blob[7] = n_decl[15:8];
                {blob[11], blob[10], blob[9], blob[8]} = b;
                blob[12] = 0; blob[13] = 0; blob[14] = 0; blob[15] = 0;
                for (i = 0; i < t_n; i = i + 1) begin
                    {blob[16 + 8*i + 3], blob[16 + 8*i + 2], blob[16 + 8*i + 1], blob[16 + 8*i]} = t_st[i];
                    {blob[16 + 8*i + 5], blob[16 + 8*i + 4]} = t_b10[i];
                    blob[16 + 8*i + 6] = {7'd0, t_fl[i]}; blob[16 + 8*i + 7] = 0;
                end
                blob_n = 16 + 8 * t_n;
            end else begin
                blob[5] = n_decl[7:0]; blob[6] = 0; blob[7] = 0;
                {blob[11], blob[10], blob[9], blob[8]} = b;
                for (i = 0; i < t_n; i = i + 1)
                    {blob[12 + 4*i + 3], blob[12 + 4*i + 2], blob[12 + 4*i + 1], blob[12 + 4*i]} = t_st[i];
                blob_n = 12 + 4 * t_n;
            end
            if (bad == 3) blob_n = blob_n - 1;
            if (bad == 4) begin blob[blob_n] = 0; blob_n = blob_n + 1; end
        end
    endtask

    integer n_dl = 0, n_ok = 0, n_bad = 0, n_v1 = 0, n_flat = 0, n_vr = 0, n_vcd = 0, n_1024 = 0;
    task automatic send(input [15:0] index);
        integer i;
        begin
            @(negedge clk); idx = index; dl = 1;
            for (i = 0; i < blob_n; i = i + 1) begin
                @(negedge clk); wr = 1; addr = i[26:0]; dout = blob[i];
                @(negedge clk); wr = 0;
                if (rnd(0, 3) == 0) @(negedge clk);
            end
            @(negedge clk); dl = 0;
            wait_c(4);
            n_dl = n_dl + 1;
            if (o_valid && index == 16'd250) n_ok = n_ok + 1; else n_bad = n_bad + 1;
        end
    endtask
    // a table, then long enough for the scan to publish
    task automatic ld_table(input integer ver, input integer kind, input integer n, input integer mode, input integer bad);
        begin
            mk_table(n, mode, ver == 2 && kind != 2);
            mk_blob(ver, kind, bad);
            send(16'd250);
            if (o_valid) begin
                if (ver == 1) n_v1 = n_v1 + 1;
                else if (kind == 3) n_flat = n_flat + 1;
                else if (kind == 1) n_vr = n_vr + 1;
                else if (kind == 2) n_vcd = n_vcd + 1;
                if (n == 1024) n_1024 = n_1024 + 1;
            end
            wait_c((n / 16 + 4) * 5400 + LAG);
        end
    endtask

    // a playhead in the current table; dwell long enough for both models to settle
    integer n_out_lo = 0, n_out_hi = 0, n_edge = 0, n_lraw = 0, n_lfloor = 0, n_lrel = 0;
    task automatic place(input integer how);
        integer k, lo, hi, w;
        begin
            k = rnd(0, t_n - 1);
            lo = t_st[k];
            hi = (k == t_n - 1) ? t_tot : t_st[k + 1];
            w = t_b10[k] != 0 ? (t_b10[k] >> 2) + (t_b10[k] >> 4) : 258;
            case (how)
                0: lin = hi > lo ? lo + rnd(0, hi - lo - 1) : lo;
                1: lin = lo;
                2: lin = hi > lo ? hi - 1 : lo;
                3: begin lin = t_st[0] > 0 ? rnd(0, t_st[0] - 1) : 0; n_out_lo = n_out_lo + 1; end
                4: begin lin = t_tot + rnd(0, 3) * rnd(0, 100000); n_out_hi = n_out_hi + 1; end
                default: begin lin = lo + w + rnd(0, 2) - 1; n_edge = n_edge + 1; end
            endcase
            // the seek bar's target: before this recording's start (the floor), inside, raw
            case (lrnd(0, 3))
                0: bar = lo > 0 ? lrnd(0, lo - 1) : 0;
                1: bar = lin;
                2: bar = lo + lrnd(0, 5000);
                default: bar = lrnd(0, 2_000_000);
            endcase
            wait_c(LAG + 500);
            if (!s_nav) n_lraw = n_lraw + 1;
            else if (s_fresh && bar < s_start) n_lfloor = n_lfloor + 1;
            else if (s_fresh && bar > s_start) n_lrel = n_lrel + 1;
        end
    endtask
    // a burst; the playhead holds still
    integer n_skips = 0;
    task automatic burst(input integer fwd, input integer mag);
        begin
            @(negedge clk); chap_dir = fwd; chap_mag = mag; chap = 1;
            @(negedge clk); chap = 0;
            if (fwd) n_fwd = n_fwd + 1; else n_back = n_back + 1;
            n_skips = n_skips + 1;
            wait_c(LAG + 500);
        end
    endtask
    // an unrelated jump (A-B, D-pad) shortly BEFORE a burst: now and then the firmware takes
    // both in one pass, so it acks the jump in the pass it fires the skip ([seam] b). After
    // the burst it would land on the skip's own EV_JUMP (an overrun, which on the board
    // needs two jump sources inside one pass)
    task automatic other_jump_then_burst;
        begin
            @(negedge clk); ojump = 1; @(negedge clk); ojump = 0;
            wait_c(rnd(1, 3000));
            burst(rnd(0, 1), rnd(0, 31));
            n_ojump_near = n_ojump_near + 1;
        end
    endtask
    task automatic do_mount;
        begin @(negedge clk); mount = 1; @(negedge clk); mount = 0; wait_c(LAG); end
    endtask
    task automatic cpu_reset;
        begin @(negedge clk); rst = 1; wait_c(20); @(negedge clk); rst = 0; wait_c(LAG); end
    endtask
    // a walk over the current table
    task automatic walk(input integer np, input integer nb);
        integer i;
        begin
            for (i = 0; i < np; i = i + 1) begin
                place(rnd(0, 9) < 5 ? 0 : rnd(1, 5));
                if (i < nb) begin
                    if (lin < t_st[0] || lin >= t_tot) place(0);
                    if (rnd(0, 4) == 0) other_jump_then_burst;
                    else burst(rnd(0, 1), rnd(0, 7) == 0 ? rnd(8, 31) : rnd(0, 3));
                end
            end
        end
    endtask

    integer seg, i, j, k, ok;
    reg f_err = 0;
    initial begin
        if ($test$plusargs("xrun")) $display("fw_toc_tb: X run (directed cases only)");
        wait_c(20); rst = 0; wait_c(LAG);

        // ---- directed ----
        // D1: a VR disc: rec, mark, mark, rec, mark, rec (rates), every entry and both ways
        t_n = 6; t_st[0] = 1000; t_st[1] = 3000; t_st[2] = 5200; t_st[3] = 9000; t_st[4] = 9500; t_st[5] = 20000;
        t_fl[0] = 1; t_fl[1] = 0; t_fl[2] = 0; t_fl[3] = 1; t_fl[4] = 0; t_fl[5] = 1;
        for (i = 0; i < 6; i = i + 1) t_b10[i] = 16'd1000 + i;
        t_tot = 30000;
        mk_blob(2, 1, 0); send(16'd250); n_vr = n_vr + 1;
        wait_c(8 * 5400 + LAG);
        for (i = 0; i < 6; i = i + 1) begin
            lin = t_st[i] + 2; wait_c(LAG + 500);
            burst(0, 1);
            lin = t_st[i] + 400; wait_c(LAG + 500);
            burst(0, 1); burst(1, 1); burst(1, 0); burst(0, 2);
            // Previous's 3 s window, exactly at its edge and one block past it
            k = (t_b10[i] >> 2) + (t_b10[i] >> 4);
            lin = t_st[i] + k; n_edge = n_edge + 1; wait_c(LAG + 500); burst(0, 1);
            lin = t_st[i] + k + 1; n_edge = n_edge + 1; wait_c(LAG + 500); burst(0, 1);
        end
        lin = 29999; wait_c(LAG + 500); burst(1, 1); burst(1, 31);
        for (i = 0; i < 12; i = i + 1) begin lin = t_st[i % 6] + 7; wait_c(LAG + 500); other_jump_then_burst; end
        lin = 500;   wait_c(LAG + 500); n_out_lo = n_out_lo + 1; burst(1, 1);
        lin = 40000; wait_c(LAG + 500); n_out_hi = n_out_hi + 1; burst(0, 3);
        do_mount;
        // D2: 1024 entries, all starts (n_tracks saturates), the top of the table
        ld_table(2, 2, 1024, 1, 0);
        for (i = 0; i < 4; i = i + 1) begin
            k = 1020 + i; lin = t_st[k] + 1; wait_c(LAG + 500);
            burst(1, 1); burst(1, 3); burst(0, 31);
        end
        // D3: v1 (audio CD); D4: flat; D5: refused downloads (each leaves no table)
        ld_table(1, 0, 12, 1, 0); walk(6, 4);
        for (i = 1; i < 12; i = i + 3) begin                 // the no-rate window: 258 blocks
            lin = t_st[i] + 258; n_edge = n_edge + 1; wait_c(LAG + 500); burst(0, 1);
            lin = t_st[i] + 259; n_edge = n_edge + 1; wait_c(LAG + 500); burst(0, 2);
        end
        ld_table(1, 0, 99, 1, 0); walk(4, 3);
        ld_table(2, 3, 5, 0, 0); walk(3, 2);
        for (i = 1; i <= 7; i = i + 1) begin ld_table(2, 1, rnd(2, 40), 0, i); walk(1, 1); end
        mk_table(1025, 0, 1); mk_blob(2, 1, 0); send(16'd250); wait_c(LAG);         // n = 1025
        ld_table(2, 1, 30, 2, 0); walk(4, 2);
        mk_table(8, 0, 1); mk_blob(2, 1, 0); send(16'd251); walk(2, 1);           // another index
        if (f_store || f_outputs || f_skip || s_err) $display("fw_toc_tb: (directed part done with a failure)");

        // ---- random segments ----
        if (!$test$plusargs("xrun"))
            for (seg = 0; seg < NSEG; seg = seg + 1) begin
                k = rnd(0, 9);
                if (k < 2)      ld_table(2, 1, rnd(1, 8), rnd(0, 2), 0);
                else if (k < 5) ld_table(2, rnd(0, 2), rnd(9, 200), rnd(0, 2), 0);
                // 1024 exactly one time in four (validity wants two: D2's and one here)
                else if (k < 6) ld_table(2, 1, rnd(0, 3) == 0 ? 1024 : rnd(1000, 1023), rnd(0, 2), 0);
                else if (k < 7) ld_table(1, 0, rnd(1, 99), 1, 0);
                else if (k < 8) ld_table(2, 1, rnd(2, 50), 0, rnd(1, 7));
                else            ld_table(2, rnd(0, 3), rnd(1, 120), rnd(0, 2), 0);
                walk(rnd(4, 10), rnd(2, 6));
                if (rnd(0, 5) == 0) begin do_mount; walk(1, 1); end
            end

        // ---- [err] ----
        wait_c(LAG);
        cmp_on = 0; skip_cmp = 0;
        if (s_err !== 1'b0) begin $display("fw_toc_tb: [err] toc_err set by a well-formed case"); f_err = 1; end
        // E1: a skip whose table is re-downloaded before the firmware takes it
        ld_table(2, 1, 20, 0, 0); place(0);
        k = n_sfire;
        mk_table(20, 0, 1); mk_blob(2, 1, 0);
        @(negedge clk); chap_dir = 1; chap_mag = 1; chap = 1;
        @(negedge clk); chap = 0; idx = 16'd250; dl = 1;               // download starts: !valid
        for (i = 0; i < blob_n; i = i + 1) begin
            @(negedge clk); wr = 1; addr = i[26:0]; dout = blob[i]; @(negedge clk); wr = 0;
        end
        @(negedge clk); dl = 0; wait_c(LAG);
        if (n_sfire != k || s_err !== 1'b1) begin
            $display("fw_toc_tb: [err] E1: a skip under a re-download: %0d fires, toc_err %b (want 0, 1)", n_sfire - k, s_err);
            f_err = 1;
        end
        // E2: from a reset, a table whose starts do not ascend
        cpu_reset;
        if (s_err !== 1'b0) begin $display("fw_toc_tb: [err] toc_err survived the CPU reset"); f_err = 1; end
        ld_table(2, 1, 40, 3, 0);
        k = n_sfire; place(0); burst(1, 1);
        if (s_fresh !== 1'b0 || s_err !== 1'b1 || n_sfire != k) begin
            $display("fw_toc_tb: [err] E2: an unordered table: fresh %b, toc_err %b, %0d fires (want 0, 1, 0)",
                     s_fresh, s_err, n_sfire - k);
            f_err = 1;
        end

        // ---- the seam (a) records, against the oracle's tuple history ----
        ok = 1;
        for (i = 0; i < se_n && ok; i = i + 1) begin
            k = 0;
            for (j = 0; j < oh_n && j < NH; j = j + 1)
                if (oh[j] === se[i] && oh_s[j] <= se_t[i] + DLY && oh_e[j] + LAG >= se_t[i]) k = 1;
            if (!k) begin
                $display("fw_toc_tb: [seam] cycle %0d: the store's tuple at a cur_track change {start %0d end %0d b10 %0d trk %0d n %0d} was never the oracle's",
                         se_t[i], se[i][95:64], se[i][63:32], se[i][31:16], se[i][15:8], se[i][7:0]);
                ok = 0;
            end
        end

        $display("fw_toc_tb: %0d downloads (%0d committed, %0d refused or elsewhere): VR %0d, VCD %0d, flat %0d, v1 %0d, 1024-entry %0d",
                 n_dl, n_ok, n_bad, n_vr, n_vcd, n_flat, n_v1, n_1024);
        $display("fw_toc_tb: %0d bursts (%0d next, %0d prev; %0d to the end), %0d oracle fires, %0d near another jump (%0d acked in the fire's strobe)",
                 n_skips, n_fwd, n_back, n_end, oq_n, n_ojump_near, n_same);
        $display("fw_toc_tb: %0d lookups, %0d recording changes, playhead before the table %0d, past the end %0d, at the 3 s edge %0d",
                 n_lookup, n_rec_chg, n_out_lo, n_out_hi, n_edge);
        $display("fw_toc_tb: %0d tuples at track changes; settle worst %0d cycles over %0d commits", se_n, settle_worst, n_settle);
        $display("fw_toc_tb: previews: %0d floored, %0d relative, %0d raw", n_lfloor, n_lrel, n_lraw);
        if (!$test$plusargs("xrun") && (n_ok < 20 || n_bad < 8 || n_vr < 5 || n_vcd < 2 || n_flat < 1 ||
            n_v1 < 2 || n_1024 < 2 || n_fwd < 40 || n_back < 40 || n_end < 3 || oq_n < 60 ||
            n_ojump_near < 10 || n_same < 2 || n_lookup < 100 || n_rec_chg < 30 || n_out_lo < 3 || n_out_hi < 3 ||
            n_edge < 5 || se_n < 30 || n_lraw < 3 || n_lfloor < 10 || n_lrel < 10))
            $fatal(1, "fw_toc_tb: bench invalid -- a path was not reached");
        $display("[store] %s",   f_store  ? "FAIL" : "PASS");
        $display("[outputs] %s", f_outputs ? "FAIL" : "PASS");
        $display("[skip] %s (%0d matched)", f_skip ? "FAIL" : "PASS", mq);
        $display("[seam] %s",    (!ok || f_seam_b) ? "FAIL" : "PASS");
        $display("[settle] %s (worst %0d cycles)", f_settle ? "FAIL" : "PASS", settle_worst);
        $display("[err] %s",     f_err    ? "FAIL" : "PASS");
        $display("[lin] %s",     f_lin    ? "FAIL" : "PASS");
        $display("[ioerr] %s",   f_ioerr  ? "FAIL" : "PASS");
        $display("[pass] %s (worst %0d cycles over %0d passes, budget %0d)", f_pass ? "FAIL" : "PASS", pass_worst, pass_n, PASS_MAX);
        if (f_store | f_outputs | f_skip | !ok | f_seam_b | f_settle | f_err | f_lin | f_ioerr | f_pass)
            $fatal(1, "fw_toc_tb: FAIL");
        $display("fw_toc_tb: PASS");
        $finish;
    end
endmodule

// A firmware output against an RTL one (fw_dpad_tb's fw_ring): each value the store shows
// must be one the oracle held within the last LAG cycles.
module toc_ring #(parameter W = 18, parameter LAG = 10800, parameter NAME = "ring") (
    input clk, input rst, input on, input [W-1:0] r, input [W-1:0] f, output reg fail = 1'b0);
    reg [W-1:0] hv [0:31];  reg [31:0] hend [0:31];  integer hw = 0, fidx = -1, cyc = 0, j;
    reg [W-1:0] f_prev;  reg f_init = 1'b0, on_d = 1'b0, bad;
    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (hw == 0 || r !== hv[(hw - 1) % 32]) begin
            if (hw > 0) hend[(hw - 1) % 32] <= cyc;
            hv[hw % 32] <= r; hend[hw % 32] <= 0; hw <= hw + 1;
        end
        if (on && (!f_init || f !== f_prev || !on_d)) begin
            fidx = -1;
            for (j = 0; j < 32; j = j + 1)
                if (j < hw && hv[j] === f && (hend[j] == 0 || cyc - hend[j] <= LAG)) fidx = j;
            if (fidx < 0 && cyc > LAG && !fail) begin
                $display("fw_toc_tb: [%s] store %h not held by the oracle in the last %0d (cycle %0d, oracle %h)",
                         NAME, f, LAG, cyc, r);
                fail <= 1'b1;
            end
        end
        f_prev <= f; f_init <= 1'b1; on_d <= on;
        if (on && fidx >= 0 && hend[fidx] != 0 && cyc - hend[fidx] > LAG) begin
            bad = 1;
            for (j = 0; j < 32; j = j + 1)
                if (j < hw && hv[j] === f && (hend[j] == 0 || cyc - hend[j] <= LAG)) begin
                    fidx = j; bad = 0;
                end
            if (bad && !fail) begin
                $display("fw_toc_tb: [%s] store stuck on %h, oracle %h", NAME, f, r); fail <= 1'b1;
            end
        end
        if (!on) fidx = -1;
    end
endmodule
