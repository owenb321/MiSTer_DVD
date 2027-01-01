// ram2_arb_tb.sv -- dvd/ram2_arb.sv between two random masters and a stalling slave.
//
// Master A behaves as dts_cb_mem does (single-beat reads and writes, one read in flight);
// master B as fw_xmem will (single-beat writes, 4-beat line reads, one read in flight).
// Each holds its command until it sees !busy (Avalon). The slave model stalls at random
// (waitrequest), returns reads in order after a random latency, and backs a memory that
// both masters write disjoint halves of, so every read has one right answer.
// Arms (each printed "[arm] PASS/FAIL"; $fatal on a FAIL):
//   [data]   every read returns, to the master that issued it, the memory's value at
//            each beat's address, in order; no master gets a beat it did not ask for
//   [write]  every write a master saw accepted is in the slave's memory (and no other)
//   [hold]   while the slave stalls a command, the command on the port does not change
//   [fair]   with both masters asking, neither waits for more than one command of the
//            other's (bounded wait, measured in commands accepted while it waits)
//   [proto]  no write burst on the port; the owner FIFO never overflows
// Validity: both masters complete >= 2,000 reads and writes, B's 4-beat bursts included,
// and >= 200 contended choices.
`timescale 1ns/1ps
module ram2_arb_tb;
    parameter integer NOPS = 6000;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    // ---- masters ----
    reg [28:0] a_addr = 0, b_addr = 0;  reg [7:0] a_bc = 1, b_bc = 1;
    reg a_rd = 0, a_wr = 0, b_rd = 0, b_wr = 0;  reg [63:0] a_wd = 0, b_wd = 0;
    wire a_busy, b_busy, a_rv, b_rv;  wire [63:0] a_rq, b_rq;
    wire [28:0] d_addr;  wire [7:0] d_bc, d_be;  wire d_rd, d_wr;  wire [63:0] d_wd;
    reg d_busy = 0;  reg [63:0] d_rq = 0;  reg d_rv = 0;  wire own_ovr;

    ram2_arb dut (.clk(clk), .rst_n(rst_n),
        .a_addr(a_addr), .a_burstcnt(a_bc), .a_read(a_rd), .a_write(a_wr), .a_wdata(a_wd), .a_be(8'hFF),
        .a_busy(a_busy), .a_rdata(a_rq), .a_rvalid(a_rv),
        .b_addr(b_addr), .b_burstcnt(b_bc), .b_read(b_rd), .b_write(b_wr), .b_wdata(b_wd), .b_be(8'hFF),
        .b_busy(b_busy), .b_rdata(b_rq), .b_rvalid(b_rv),
        .ddr_addr(d_addr), .ddr_burstcnt(d_bc), .ddr_read(d_rd), .ddr_write(d_wr), .ddr_wdata(d_wd),
        .ddr_be(d_be), .ddr_busy(d_busy), .ddr_rdata(d_rq), .ddr_rvalid(d_rv), .own_ovr(own_ovr));

    // ---- the slave: memory of 1,024 words (A owns 0..511, B 512..1023) ----
    reg [63:0] mem [0:1023];
    reg [63:0] want [0:1023];              // what the masters believe was written
    integer i, seed = 32'h2a2b;
    function automatic integer rnd(input integer lo, input integer hi);
        rnd = lo + {$random(seed)} % (hi - lo + 1);
    endfunction
    initial for (i = 0; i < 1024; i++) begin mem[i] = {32'hDEAD0000 | i, 32'h0}; want[i] = mem[i]; end
    // in-order read queue of {addr} beats with their due time
    reg [9:0] rq_a [0:255];  integer rq_t [0:255];  integer rq_w = 0, rq_r = 0;
    integer cyc = 0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        d_busy <= rnd(0, 3) == 0;
        if (d_rd && !d_busy) begin : acc_rd
            integer k, t0;
            t0 = cyc + rnd(2, 12);
            for (k = 0; k < d_bc; k++) begin
                rq_a[(rq_w + k) % 256] = d_addr[9:0] + k; rq_t[(rq_w + k) % 256] = t0 + k + rnd(0, 2) * k;
            end
            rq_w = rq_w + d_bc;
        end
        if (d_wr && !d_busy) mem[d_addr[9:0]] <= d_wd;
        d_rv <= 1'b0;
        if (rq_r < rq_w && cyc >= rq_t[rq_r % 256]) begin
            d_rv <= 1'b1; d_rq <= mem[rq_a[rq_r % 256]]; rq_r = rq_r + 1;
        end
    end

    // ---- scoring ----
    reg f_data = 0, f_write = 0, f_hold = 0, f_fair = 0, f_proto = 0;
    // what each master expects back, in order
    reg [9:0] ea [0:255], eb [0:255];  integer ea_w = 0, ea_r = 0, eb_w = 0, eb_r = 0;
    always @(posedge clk) if (rst_n) begin
        if (a_rv) begin
            if (ea_r >= ea_w || a_rq !== want[ea[ea_r % 256]]) begin
                if (!f_data) $display("[data] cycle %0d: A got %h, expected %s", cyc, a_rq, ea_r >= ea_w ? "nothing" : "its word");
                f_data = 1;
            end
            ea_r = ea_r + 1;
        end
        if (b_rv) begin
            if (eb_r >= eb_w || b_rq !== want[eb[eb_r % 256]]) begin
                if (!f_data) $display("[data] cycle %0d: B got %h, expected %s", cyc, b_rq, eb_r >= eb_w ? "nothing" : "its word");
                f_data = 1;
            end
            eb_r = eb_r + 1;
        end
    end
    // [hold]
    reg [28:0] p_addr;  reg p_rd = 0, p_wr = 0, p_stall = 0;  reg [63:0] p_wd;  reg [7:0] p_bc;
    always @(posedge clk) if (rst_n) begin
        if (p_stall && (d_addr !== p_addr || d_rd !== p_rd || d_wr !== p_wr || d_bc !== p_bc ||
                        (p_wr && d_wd !== p_wd))) begin
            if (!f_hold) $display("[hold] cycle %0d: the stalled command changed", cyc);
            f_hold = 1;
        end
        p_stall <= (d_rd | d_wr) & d_busy;
        p_addr <= d_addr; p_rd <= d_rd; p_wr <= d_wr; p_bc <= d_bc; p_wd <= d_wd;
        if (d_wr && d_bc !== 8'd1) begin if (!f_proto) $display("[proto] a write burst"); f_proto = 1; end
        if (own_ovr) begin if (!f_proto) $display("[proto] owner FIFO overflow"); f_proto = 1; end
    end
    // [fair]: commands the OTHER master had accepted while this one waited
    integer a_wait = 0, b_wait = 0, n_cont = 0, worst_wait = 0;
    always @(posedge clk) if (rst_n) begin
        if ((a_rd | a_wr) && (b_rd | b_wr) && !(d_rd | d_wr ? d_busy : 1'b0) && !dut.held) n_cont <= n_cont + 1;
        if ((a_rd | a_wr) && !(!a_busy)) begin
            if (dut.g && (d_rd | d_wr) && !d_busy) a_wait = a_wait + 1;
        end else a_wait = 0;
        if ((b_rd | b_wr) && !(!b_busy)) begin
            if (!dut.g && (d_rd | d_wr) && !d_busy) b_wait = b_wait + 1;
        end else b_wait = 0;
        if (a_wait > worst_wait) worst_wait = a_wait;
        if (b_wait > worst_wait) worst_wait = b_wait;
        if ((a_wait > 1 || b_wait > 1) && !f_fair) begin
            $display("[fair] cycle %0d: a master waited behind %0d of the other's commands", cyc, a_wait > b_wait ? a_wait : b_wait);
            f_fair = 1;
        end
    end

    // ---- master processes ----
    // a response or acceptance that never comes is a [data] finding, not a hang
    task automatic lost(input [8*40-1:0] what);
        begin if (!f_data) $display("[data] cycle %0d: %0s", cyc, what); f_data = 1; end
    endtask
    integer na_r = 0, na_w = 0, nb_r = 0, nb_w = 0, nb_burst = 0;
    task automatic a_op();
        integer ad, k, wt;
        begin
            repeat (rnd(0, 6)) @(posedge clk);
            ad = rnd(0, 511);
            @(negedge clk);
            if (rnd(0, 1)) begin
                // a run of 1..8 writes back to back, the request never dropped between
                // them (dts_cb_mem's boot copy streams rows like this): only round robin
                // lets B in during a run
                for (k = (rnd(0, 2) == 0 ? rnd(2, 8) : 1); k > 0; k--) begin
                    a_addr = ad; a_bc = 1; a_wd = {$random(seed), $random(seed)}; a_wr = 1;
                    @(posedge clk); wt = 0; while (a_busy && wt < 200) begin @(posedge clk); wt++; end
                    if (wt >= 200) lost("A's command never accepted");
                    want[ad] = a_wd; na_w++; @(negedge clk); ad = rnd(0, 511);
                end
                a_wr = 0;
            end else begin
                a_addr = ad; a_bc = 1; a_rd = 1;
                @(posedge clk); wt = 0; while (a_busy && wt < 200) begin @(posedge clk); wt++; end
                if (wt >= 200) lost("A's command never accepted");
                ea[ea_w % 256] = ad; ea_w = ea_w + 1;
                @(negedge clk); a_rd = 0; na_r++;
                wt = 0; while (ea_r < ea_w && wt < 200) begin @(posedge clk); wt++; end   // one read in flight
                if (wt >= 200) begin lost("A's read never answered"); ea_r = ea_w; end
            end
        end
    endtask
    task automatic b_op();
        integer ad, k, wt;
        begin
            repeat (rnd(0, 6)) @(posedge clk);
            @(negedge clk);
            if (rnd(0, 2) == 0) begin
                ad = rnd(512, 1023);
                b_addr = ad; b_bc = 1; b_wd = {$random(seed), $random(seed)}; b_wr = 1;
                @(posedge clk); wt = 0; while (b_busy && wt < 200) begin @(posedge clk); wt++; end
                if (wt >= 200) lost("B's command never accepted");
                want[ad] = b_wd; @(negedge clk); b_wr = 0; nb_w++;
            end else begin
                ad = 512 + rnd(0, 127) * 4;
                b_addr = ad; b_bc = rnd(0, 3) == 0 ? 1 : 4; b_rd = 1;
                @(posedge clk); wt = 0; while (b_busy && wt < 200) begin @(posedge clk); wt++; end
                if (wt >= 200) lost("B's command never accepted");
                for (k = 0; k < b_bc; k++) begin eb[(eb_w + k) % 256] = ad + k; end
                eb_w = eb_w + b_bc; if (b_bc == 4) nb_burst++;
                @(negedge clk); b_rd = 0; nb_r++;
                wt = 0; while (eb_r < eb_w && wt < 200) begin @(posedge clk); wt++; end
                if (wt >= 200) begin lost("B's read never answered"); eb_r = eb_w; end
            end
        end
    endtask

    integer n;
    initial begin
        repeat (3) @(posedge clk); rst_n = 1;
        fork
            for (n = 0; n < NOPS; n++) a_op();
            begin : bl integer m; for (m = 0; m < NOPS; m++) b_op(); end
        join
        repeat (50) @(posedge clk);
        for (i = 0; i < 1024; i++) if (mem[i] !== want[i]) begin
            if (!f_write) $display("[write] word %0d: memory %h, written %h", i, mem[i], want[i]);
            f_write = 1;
        end
        if ((ea_r != ea_w || eb_r != eb_w) && !f_data) begin $display("[data] reads outstanding at the end"); f_data = 1; end
        $display("ram2_arb_tb: A %0d reads %0d writes, B %0d reads (%0d bursts) %0d writes, %0d contended, worst wait %0d",
                 na_r, na_w, nb_r, nb_burst, nb_w, n_cont, worst_wait);
        $display("[data] %s",  f_data  ? "FAIL" : "PASS");
        $display("[write] %s", f_write ? "FAIL" : "PASS");
        $display("[hold] %s",  f_hold  ? "FAIL" : "PASS");
        $display("[fair] %s",  f_fair  ? "FAIL" : "PASS");
        $display("[proto] %s", f_proto ? "FAIL" : "PASS");
        if (f_data | f_write | f_hold | f_fair | f_proto) $fatal(1, "ram2_arb_tb: FAIL");
        if (na_r < 2000 || na_w < 2000 || nb_r < 2000 || nb_w < 1000 || nb_burst < 1000 || n_cont < 200)
            $fatal(1, "ram2_arb_tb: bench invalid -- too few operations of a kind");
        $display("ram2_arb_tb: PASS");
        $finish;
    end
endmodule
