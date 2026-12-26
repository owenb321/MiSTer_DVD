// fw_xmem_tb.sv -- dvd/fw_xmem.sv behind dvd/ram2_arb.sv, beside DTS-like traffic.
//
// The host is a byte RAM with a registered read (spubuf's shape) whose power-up contents
// are an image: random bytes, the last word chosen so the little-endian word sum is
// SUM_MAGIC. Master A of the arbiter is a dts_cb_mem-like stream (single-beat reads and
// writes outside the firmware region). The slave stalls and delays at random.
// MODE (plusarg +MODE=n): 0 normal; 1 the host powers up all zeros (an init file dropped);
// 2 a reset in the middle of pass 1; 3 a reset in the middle of pass 2; 4 one image byte
// wrong (a corrupt image).
// Arms ("[arm] PASS/FAIL", $fatal on a FAIL):
//   [copy]  the firmware region in DDR3 is the image, byte for byte (modes 0, 2, 3, 4)
//   [sum]   xok is 1 and sum = SUM_MAGIC for a good image (0, 2, 3); xok is 0 for the
//           all-zero host (1) and the corrupt image (4)
//   [scrub] after `scrubbed`, every host byte is 0; the host is owned until then and the
//           CPU held until `copied`, and no CPU read is acked before `copied`
//   [read]  every CPU read in the window returns the image's word (modes 0, 2, 3), with
//           I-cache-like 8-word refills and scattered single reads
//   [dts]   master A's reads and writes stay correct beside the copy and the refills
`timescale 1ns/1ps
module fw_xmem_tb;
    localparam integer XB = 4096;                 // a small host: the logic is size-blind
    localparam [31:0] MAGIC = 32'hF1A5_C0DE;
    localparam [28:0] BASE = 29'h0000_0200;       // firmware region at slave word 512
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer mode = 0, seed = 32'h51ab, cyc = 0;
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction

    // ---- the host ----
    reg f_copy = 0, f_sum = 0, f_scrub = 0, f_read = 0, f_dts = 0, f_cmd = 0;
    reg [7:0] host [0:XB-1];  reg [7:0] img [0:XB-1];  reg [7:0] h_q;
    wire h_own, h_we, cpu_hold, xok;  wire [15:0] h_raddr, h_waddr;  wire [31:0] sum;
`ifdef SPU_HOST
    // the real host: spu_decode's spubuf behind its h_* ports, its decoder fed garbage
    // throughout, which it must ignore while the copier owns the buffer
    wire [7:0] h_qs;
    reg  [7:0] sp_b = 0;  reg sp_v = 0, sp_fs = 0;
    always @(posedge clk) begin sp_b <= $random(seed); sp_v <= h_own && rnd(0, 1); sp_fs <= rnd(0, 63) == 0; end
    spu_decode #(.SPU_CAP(XB)) spu (
        .h_own(h_own), .h_raddr(h_raddr), .h_q(h_qs), .h_we(h_we), .h_waddr(h_waddr),
        .clk(clk), .rst_n(rst_n), .enable(1'b1), .forced_only(1'b0),
        .interlaced(1'b0), .menu_mode(1'b0), .title_menu(1'b0), .new_cell(1'b0), .newcell_load(),
        .sp_byte(sp_b), .sp_valid(sp_v), .sp_frame_start(sp_fs),
        .sp_pts(33'd0), .sp_pts_valid(sp_fs),
        .stc(33'd0), .q_x(12'd0), .q_y_off(12'sd0), .area_sy(), .area_ey(), .q_y(12'd0), .q_idx(), .q_inside(),
        .alpha0(), .alpha1(), .alpha2(), .alpha3(), .col0(), .col1(), .col2(), .col3(), .sp_active());
    always @* h_q = h_qs;
    `define HB(b) spu.spubuf[b]
    always @(posedge clk) if (rst_n && h_own && (spu.spu_we !== 1'b0 || spu.wr_ptr !== 16'd0)) begin
        if (!f_scrub) $display("[scrub] spu_decode wrote its buffer while the copier owned it"); f_scrub = 1;
    end
`else
    always @(posedge clk) begin
        if (h_we) host[h_waddr] <= 8'd0;
        h_q <= host[h_raddr];
    end
    `define HB(b) host[b]
`endif

    // ---- arbiter, slave ----
    reg [28:0] a_addr = 0;  reg a_rd = 0, a_wr = 0;  reg [63:0] a_wd = 0;
    wire a_busy, a_rv;  wire [63:0] a_rq;
    wire [28:0] b_addr;  wire [7:0] b_bc, b_be;  wire b_rd, b_wr, b_busy, b_rv;  wire [63:0] b_wd, b_rq;
    wire [28:0] d_addr;  wire [7:0] d_bc, d_be;  wire d_rd, d_wr;  wire [63:0] d_wd;
    reg d_busy = 0;  reg [63:0] d_rq = 0;  reg d_rv = 0;
    ram2_arb arb (.clk(clk), .rst_n(rst_n),
        .a_addr(a_addr), .a_burstcnt(8'd1), .a_read(a_rd), .a_write(a_wr), .a_wdata(a_wd), .a_be(8'hFF),
        .a_busy(a_busy), .a_rdata(a_rq), .a_rvalid(a_rv),
        .b_addr(b_addr), .b_burstcnt(b_bc), .b_read(b_rd), .b_write(b_wr), .b_wdata(b_wd), .b_be(b_be),
        .b_busy(b_busy), .b_rdata(b_rq), .b_rvalid(b_rv),
        .ddr_addr(d_addr), .ddr_burstcnt(d_bc), .ddr_read(d_rd), .ddr_write(d_wr), .ddr_wdata(d_wd),
        .ddr_be(d_be), .ddr_busy(d_busy), .ddr_rdata(d_rq), .ddr_rvalid(d_rv), .own_ovr());
    reg [63:0] mem [0:2047];
    reg [9:0] rq_a [0:255];  integer rq_t [0:255];  integer rq_w = 0, rq_r = 0, k0;
    initial for (k0 = 0; k0 < 2048; k0++) mem[k0] = 64'hBAD0_0000_0000_0000 | k0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        d_busy <= rnd(0, 3) == 0;
        if (d_rd && !d_busy) begin : acc_rd
            integer k, t0;
            t0 = cyc + rnd(2, 12);
            for (k = 0; k < d_bc; k++) begin rq_a[(rq_w + k) % 256] = d_addr[10:0] + k; rq_t[(rq_w + k) % 256] = t0 + k; end
            rq_w = rq_w + d_bc;
        end
        if (d_wr && !d_busy) mem[d_addr[10:0]] <= d_wd;
        d_rv <= 1'b0;
        if (rq_r < rq_w && cyc >= rq_t[rq_r % 256]) begin d_rv <= 1'b1; d_rq <= mem[rq_a[rq_r % 256]]; rq_r = rq_r + 1; end
    end

    // ---- the DUT ----
    reg c_stb = 0;  reg [15:2] c_addr = 0;  wire c_ack;  wire [31:0] c_data;
    fw_xmem #(.DDR_BASE(BASE), .XBYTES(XB), .SUM_MAGIC(MAGIC)) dut (.clk(clk), .rst_n(rst_n),
        .h_own(h_own), .h_raddr(h_raddr), .h_q(h_q), .h_we(h_we), .h_waddr(h_waddr),
        .cpu_hold(cpu_hold), .xok(xok), .sum(sum),
        .c_stb(c_stb), .c_addr(c_addr), .c_ack(c_ack), .c_data(c_data),
        .ddr_addr(b_addr), .ddr_burstcnt(b_bc), .ddr_read(b_rd), .ddr_write(b_wr), .ddr_wdata(b_wd),
        .ddr_be(b_be), .ddr_busy(b_busy), .ddr_rdata(b_rq), .ddr_rvalid(b_rv));

    // ---- scoring ----
    always @(posedge clk) if (rst_n) begin
        if (c_ack && dut.copied !== 1'b1) begin if (!f_scrub) $display("[scrub] a CPU read acked before the copy"); f_scrub = 1; end
        if (cpu_hold !== ~dut.copied || h_own !== ~dut.scrubbed) begin
            if (!f_scrub) $display("[scrub] cpu_hold %b / h_own %b disagree with copied %b / scrubbed %b", cpu_hold, h_own, dut.copied, dut.scrubbed);
            f_scrub = 1;
        end
    end
    // [cmd]: B's command, once up, holds still until accepted, across a reset too (Avalon;
    // f2sdram keeps a command it has seen)
    reg pb_up = 0;  reg [28:0] pb_a;  reg pb_r, pb_w;  reg [63:0] pb_d;  reg [7:0] pb_n;
    always @(posedge clk) begin
        if (pb_up && {b_rd, b_wr, b_addr, b_bc} !== {pb_r, pb_w, pb_a, pb_n} | (pb_w && b_wd !== pb_d)) begin
            if (!f_cmd) $display("[cmd] B's command changed under busy: %b%b %h -> %b%b %h", pb_r, pb_w, pb_a, b_rd, b_wr, b_addr);
            f_cmd = 1;
        end
        pb_up <= (b_rd | b_wr) & b_busy;
        pb_r <= b_rd; pb_w <= b_wr; pb_a <= b_addr; pb_n <= b_bc; pb_d <= b_wd;
    end
    function automatic [31:0] img_w(input integer wi);
        img_w = {img[wi*4+3], img[wi*4+2], img[wi*4+1], img[wi*4]};
    endfunction
    task automatic cpu_read(input integer wi);
        integer t;
        begin
            @(negedge clk); c_stb = 1; c_addr = wi[13:0];
            t = 0; @(posedge clk); while (!c_ack && t < 500) begin @(posedge clk); t++; end
            if (t >= 500) begin if (!f_read) $display("[read] word %0d never acked", wi); f_read = 1; end
            else if (c_data !== img_w(wi)) begin
                if (!f_read) $display("[read] word %0d: %h, image %h", wi, c_data, img_w(wi)); f_read = 1;
            end
            @(negedge clk); c_stb = 0;
        end
    endtask
    // master A: dts_cb_mem-like, below the firmware region (slave words 0..511)
    reg a_go = 1;  integer na = 0;  reg [63:0] a_want [0:511];
    initial for (k0 = 0; k0 < 512; k0++) a_want[k0] = 64'hBAD0_0000_0000_0000 | k0;
    initial begin : amaster
        integer ad, t;
        wait (rst_n);
        while (a_go) begin
            repeat (rnd(0, 20)) @(posedge clk);
            ad = rnd(0, 511);
            @(negedge clk);
            if (rnd(0, 1)) begin
                a_addr = ad; a_wd = {$random(seed), $random(seed)}; a_wr = 1;
                @(posedge clk); t = 0; while (a_busy && t < 500) begin @(posedge clk); t++; end
                a_want[ad] = a_wd; @(negedge clk); a_wr = 0;
            end else begin
                a_addr = ad; a_rd = 1;
                @(posedge clk); t = 0; while (a_busy && t < 500) begin @(posedge clk); t++; end
                @(negedge clk); a_rd = 0;
                t = 0; while (!a_rv && t < 500) begin @(posedge clk); t++; end
                if (t >= 500 || a_rq !== a_want[ad]) begin if (!f_dts) $display("[dts] A's read of %0d wrong or lost", ad); f_dts = 1; end
            end
            na++;
        end
    end

    integer wi, n, b, ok_sum_want, nres = 0;
    reg [31:0] s;
    initial begin
        if (!$value$plusargs("MODE=%d", mode)) mode = 0;
        // the image: random bytes, the last word balances the sum to MAGIC
        s = 0;
        for (b = 0; b < XB - 4; b++) img[b] = $random(seed);
        for (b = 0; b < XB - 4; b += 4) s = s + {img[b+3], img[b+2], img[b+1], img[b]};
        {img[XB-1], img[XB-2], img[XB-3], img[XB-4]} = MAGIC - s;
        for (b = 0; b < XB; b++) host[b] = mode == 1 ? 8'd0 : img[b];
        if (mode == 4) host[rnd(0, XB - 1)] ^= 8'h10;
`ifdef SPU_HOST
        for (b = 0; b < XB; b++) spu.spubuf[b] = host[b];
`endif
        repeat (3) @(posedge clk); rst_n = 1;
        if (mode == 2) begin wait (dut.i > XB / 2); @(negedge clk); rst_n = 0; repeat (3) @(posedge clk); rst_n = 1; end
        if (mode == 3) begin wait (dut.copied); wait (dut.i > XB / 3); @(negedge clk); rst_n = 0; repeat (3) @(posedge clk); rst_n = 1; end
        // a CPU read posted from reset: it must wait for the copy, then return the image
        if (mode == 0) begin : early
            integer t;
            @(negedge clk); c_stb = 1; c_addr = 14'd5; t = 0;
            @(posedge clk); while (!c_ack && t < 400000) begin @(posedge clk); t++; end
            if (dut.copied !== 1'b1 || c_data !== img_w(5)) begin
                if (!f_read) $display("[read] the early read: copied %b, %h vs %h", dut.copied, c_data, img_w(5)); f_read = 1;
            end
            @(negedge clk); c_stb = 0;
        end
        wait (dut.scrubbed);
        repeat (5) @(posedge clk);
        // [scrub]
        for (b = 0; b < XB; b++) if (`HB(b) !== 8'd0) begin
            if (!f_scrub) $display("[scrub] host byte %0d = %h after the scrub", b, `HB(b)); f_scrub = 1;
        end
        // [copy]
        if (mode != 1)
            for (b = 0; b < XB; b++) if (mem[512 + b / 8][(b % 8) * 8 +: 8] !== (mode == 4 ? host_orig(b) : img[b])) begin
                if (!f_copy) $display("[copy] byte %0d: DDR %h, image %h", b, mem[512 + b / 8][(b % 8) * 8 +: 8], img[b]); f_copy = 1;
            end
        // [sum]
        if (mode == 1 || mode == 4 ? xok !== 1'b0 : (xok !== 1'b1 || sum !== MAGIC)) begin
            $display("[sum] mode %0d: xok %b sum %h", mode, xok, sum); f_sum = 1;
        end
        // mode 5: core resets land while line fills are in flight (f2sdram keeps them)
        if (mode == 5) fork : resets
            integer r;
            for (r = 0; r < 25; r++) begin
                if (r % 2) begin wait (b_rd && b_busy); end
                else begin wait (dut.fill && dut.fbeat == 2'd1); repeat (rnd(0, 2)) @(posedge clk); end
                @(negedge clk); rst_n = 0; repeat (rnd(1, 4)) @(posedge clk); @(negedge clk); rst_n = 1;
                repeat (rnd(20, 200)) @(posedge clk);
            end
            nres = 25;
        join_none
        // [read]: refills (8 sequential words from a line start) and scattered words
        if (mode != 1 && mode != 4) begin
            for (n = 0; n < 300; n++) begin
                if (rnd(0, 1)) begin wi = rnd(0, XB / 32 - 1) * 8; for (b = 0; b < 8; b++) cpu_read(wi + b); end
                else cpu_read(rnd(0, XB / 4 - 1));
            end
        end
        a_go = 0; repeat (600) @(posedge clk);
        $display("fw_xmem_tb: mode %0d, xok %b, sum %h, A ops %0d", mode, xok, sum, na);
        $display("[copy] %s",  f_copy  ? "FAIL" : "PASS");
        $display("[sum] %s",   f_sum   ? "FAIL" : "PASS");
        $display("[scrub] %s", f_scrub ? "FAIL" : "PASS");
        $display("[read] %s",  f_read  ? "FAIL" : "PASS");
        $display("[dts] %s",   f_dts   ? "FAIL" : "PASS");
        $display("[cmd] %s",   f_cmd   ? "FAIL" : "PASS");
        if (f_copy | f_sum | f_scrub | f_read | f_dts | f_cmd) $fatal(1, "fw_xmem_tb: FAIL");
        if (na < 100) $fatal(1, "fw_xmem_tb: bench invalid -- too little A traffic");
        if (mode == 5 && nres != 25) $fatal(1, "fw_xmem_tb: bench invalid -- only %0d resets landed in a fill", nres);
        $display("fw_xmem_tb: PASS");
        $finish;
    end
    // mode 4: the copy must be the host as it was (the corrupt byte included)
    reg [7:0] host0 [0:XB-1];
    initial begin #1; for (k0 = 0; k0 < XB; k0++) host0[k0] = 0; end
    always @(posedge clk) if (!rst_n && cyc < 4) for (k0 = 0; k0 < XB; k0++) host0[k0] = host[k0];
    function automatic [7:0] host_orig(input integer bb); host_orig = host0[bb]; endfunction
endmodule
