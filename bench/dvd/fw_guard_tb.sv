// fw_guard_tb.sv -- dvd/fw_guard.sv's rules, with a behavioural CPU (docs/firmware_model.md 4r).
// Arms: [quiet] a kicking CPU, a held one and one in reset are never bitten; [bite] a silent one
// is, LIMIT ticks after its last kick, with a reset of RSTLEN cycles; [remount] once, after
// SETTLE ticks of kicking, only with media, only without the Main's table, not when the Main mounts first;
// [repeat] the 2nd bite does not mount again, the 3rd is the last, HEALTHY ticks forget them;
// [sticky] bitten outlives everything.
`timescale 1ns/1ps
module fw_guard_tb;
    localparam LIMIT = 50, HEALTHY = 300, SETTLE = 20, TK = 40;
    reg clk = 0; always #5 clk = ~clk;
    reg tick = 0, hold = 1, rst = 0, mnt = 0, ej = 0, tbl = 0, live = 1;
    integer c = 0, since = 0, n_rst = 0, n_rem = 0, rlen = 0, t_live = 0, f = 0, wait_t = 0;
    wire core_rst, remount, bitten;
    reg  crq = 0, r1 = 0, r2 = 0;                        // user_rst_q, fw_rst's two flops
    wire crst = r2 | rst;
    reg  kick = 0;
    reg  f_quiet = 0, f_bite = 0, f_rem = 0, f_rep = 0, f_st = 0;
    fw_guard #(.LIMIT(LIMIT), .HEALTHY(HEALTHY), .SETTLE(SETTLE)) dut (.clk(clk), .tick(tick), .hold(hold),
        .rst(crst), .kick(kick), .mounted(mnt | remount), .ejected(ej), .no_remount(tbl),
        .core_rst(core_rst), .remount(remount), .bitten(bitten));
    always @(posedge clk) begin
        c <= c + 1; tick <= (c % TK) == 0;
        crq <= core_rst; r1 <= crq; r2 <= r1;
        kick <= live && !crst && !hold && (c % 11 == 3);  // several kicks a tick, as in the core
        if (core_rst && !crq) n_rst <= n_rst + 1;
        if (core_rst) rlen <= rlen + 1;
        if (remount) n_rem <= n_rem + 1;
    end
    task ticks(input integer n); integer k; for (k = 0; k < n; k = k + 1) begin @(posedge tick); #1; end endtask
    task pmnt; begin @(negedge clk) mnt = 1; @(negedge clk) mnt = 0; end endtask
    task pej;  begin @(negedge clk) ej = 1;  @(negedge clk) ej = 0;  end endtask
    // stop the CPU, wait for the bite, let it live again; t = ticks it took
    task stall(output integer t); integer r0; begin
        r0 = n_rst; live = 0; t = 0;
        while (n_rst == r0 && t < 4 * LIMIT) begin ticks(1); t = t + 1; end
        wait (!core_rst); live = 1;
    end endtask
    task chk(input ok, inout reg flag, input [40*8:1] what);
        if (ok !== 1'b1) begin flag = 1; $display("  bad: %0s (rst %0d, remounts %0d)", what, n_rst, n_rem); end endtask
    integer t, b = 0;                 // b: the mounts before this scenario
    initial begin
        live = 0; ticks(3 * LIMIT);     chk(n_rst === 0, f_quiet, "held in reset");
        hold = 0; live = 1; ticks(4 * LIMIT); chk(n_rst === 0, f_quiet, "kicking");
        live = 0; ticks(LIMIT - 4); live = 1; ticks(3); live = 0; ticks(LIMIT - 4); live = 1; ticks(2);
        chk(n_rst === 0, f_quiet, "one kick clears the count");
        rst = 1; live = 0; ticks(3 * LIMIT); rst = 0; live = 1; ticks(5);
        chk(n_rst === 0, f_quiet, "the core's own reset");
        chk(bitten === 1'b0, f_quiet, "not bitten yet");
        // no media: reset only
        rlen = 0; stall(t);
        chk(n_rst === 1 && t >= LIMIT - 1 && t <= LIMIT + 2, f_bite, "after LIMIT ticks");
        chk(rlen === 255, f_bite, "the reset's length");
        ticks(3 * SETTLE);              chk(n_rem === 0, f_rem, "nothing mounted, nothing to mount");
        ticks(HEALTHY + 5);
        // media: mounted again, once, after SETTLE
        b = n_rem; pmnt; ticks(5); stall(t);
        ticks(SETTLE - 5);              chk(n_rem - b === 0, f_rem, "not before SETTLE");
        ticks(10);                      chk(n_rem - b === 1, f_rem, "after SETTLE");
        ticks(SETTLE * 3);              chk(n_rem - b === 1, f_rem, "once");
        // again within HEALTHY: reset, no mount; the third is the last
        b = n_rem; stall(t);            chk(n_rst === 3, f_rep, "the second bite");
        ticks(3 * SETTLE);              chk(n_rem - b === 0, f_rep, "no second mount");
        stall(t);                       chk(n_rst === 4, f_rep, "the third bite");
        live = 0; ticks(6 * LIMIT);     chk(n_rst === 4, f_rep, "gives up");
        live = 1; ticks(HEALTHY + 10);  b = n_rem; stall(t);
        chk(n_rst === 5, f_rep, "HEALTHY forgets");
        ticks(SETTLE + 5);              chk(n_rem - b === 1, f_rem, "and mounts again");
        // the Main's own table
        ticks(HEALTHY + 5); b = n_rem; tbl = 1; stall(t); tbl = 0;
        ticks(3 * SETTLE);              chk(n_rem - b === 0, f_rem, "the Main's table");
        // the Main mounts first
        ticks(HEALTHY + 5); b = n_rem; stall(t); ticks(3); pmnt;
        ticks(3 * SETTLE);              chk(n_rem - b === 0, f_rem, "the Main got there first");
        // ejected
        ticks(HEALTHY + 5); b = n_rem; pej; stall(t);
        ticks(3 * SETTLE);              chk(n_rem - b === 0, f_rem, "ejected");
        ticks(HEALTHY + 5);             chk(bitten === 1'b1, f_st, "bitten stays");
        $display("[quiet] %0s", f_quiet ? "FAIL" : "PASS"); $display("[bite] %0s", f_bite ? "FAIL" : "PASS");
        $display("[remount] %0s", f_rem ? "FAIL" : "PASS"); $display("[repeat] %0s", f_rep ? "FAIL" : "PASS");
        $display("[sticky] %0s", f_st ? "FAIL" : "PASS");
        if (f_quiet | f_bite | f_rem | f_rep | f_st) $fatal(1, "fw_guard_tb: FAIL");
        $display("fw_guard_tb: PASS"); $finish;
    end
    initial begin #40_000_000 $fatal(1, "fw_guard_tb: ran away"); end
endmodule
