// fw_pass.svh -- [pass]: the player firmware's main-loop pass stays inside its budget.
// `include`d inside a firmware bench module that has clk, rst, cyc and the CPU's io_* bus.
//
// The budget is 200 us = 5,400 cycles at 27 MHz (docs/firmware_model.md 4b). A pass is
// measured between successive READS of CAP_STAT (0x3000_0314), which player.c's loop does
// exactly once per pass, at its top. (EVENTS is a worse marker: the D-pad's after-check
// reads it again mid-pass, which would split a long pass in two and hide it.)
//
// The benches' ring bounds derive from this: a value the firmware computes on its own
// clock (a scrub step, a timer) is late by at most the pass that saw its cause (the
// accepted phase offset) plus the pass that posts it, so LAG = 2 * PASS_MAX. A fixed LAG
// tuned to the passes of the day (8,000, when passes were 2-3k) failed spuriously once
// the D-pad port lengthened them to 3.8k, still well inside the budget.
localparam integer PASS_MAX = 5400;
integer pass_last = 0, pass_worst = 0, pass_n = 0;
reg     f_pass = 0;
// A CPU reset restarts the measurement: the boot (register and .bss clears, ~3.3k cycles)
// is not a main-loop pass. Without this, the first read after fw_toc_tb's [err] resets
// measured from the last read BEFORE the reset, and four toc mutants "overran" at that one
// bench moment by layout luck (2026-12-25, found with a per-PC profile).
always @(posedge clk) if (rst) pass_last = 0;
always @(posedge clk) if (!rst && io_stb && io_ack && !io_we && io_addr == 32'h3000_0314) begin
    if (pass_last != 0) begin
        pass_n = pass_n + 1;
        if (cyc - pass_last > pass_worst) pass_worst = cyc - pass_last;
        if (cyc - pass_last > PASS_MAX && !f_pass) begin
            $display("[pass] cycle %0d: a pass of %0d cycles (budget %0d)", cyc, cyc - pass_last, PASS_MAX);
            f_pass = 1;
        end
    end
    pass_last = cyc;
end
