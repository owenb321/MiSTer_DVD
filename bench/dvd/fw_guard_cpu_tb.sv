// fw_guard_cpu_tb.sv -- a real stop of the real firmware, and the recovery (docs/firmware_model.md
// 4r). dvd/fw_cpu_sys.sv runs an image built with HANG=<KIND> (dvd/fw/player.c hang) behind
// dvd/fw_io.sv, with dvd/fw_guard.sv wired as emu.sv wires it; the A-B Repeat press stops it.
// KIND 0 is the shipped image: the press must do nothing here. KIND 4 is a stray store into the
// code: dropped and flagged, and the CPU runs on.
// Arms: [run] kicks every pass before the press, no bite; [bite] the stop is seen within LIMIT
// ticks (KIND 0, 4: never); [back] the CPU kicks again after the reset and the image is mounted
// once; [code] the TCM's code words are as they were; [flag] ro_err is up for KIND 4 only.
`timescale 1ns/1ps
module fw_guard_cpu_tb;
    parameter FW_HEX = "dvd/fw/player.hex";
    parameter KIND   = 0;
    parameter LIMIT  = 20, SETTLE = 8, TK = 2700;        // a tick is 0.1 ms here, 10 ms in the core
    reg clk = 0; always #18.5 clk = ~clk;
    reg pressed = 0, press = 0, mnt = 0, por = 1, tick = 0;
    integer c = 0, i;
    wire core_rst, remount, bitten, ro_err, io_err;
    reg  crq = 0; reg [1:0] rq = 2'b11;                  // user_rst_q, fw_rst_q
    wire rst = rq[1];
    always @(posedge clk) begin
        c <= c + 1; tick <= (c % TK) == 0; crq <= core_rst; rq <= {rq[0], por | crq};
    end
    wire [31:0] io_addr, io_wdata, io_rdata;  wire [3:0] io_sel;  wire io_we, io_stb, io_ack;
    wire [22*32-1:0] out_flat;  wire [15:0] pulse;  wire rw, vw, hw;
    `include "fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0), .ro_err(ro_err),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    fw_io #(.NIN(36), .NOUT(22), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3), .RW_EN(1)) io (
        .rw_stb(rw), .rw_we(), .rw_addr(), .rw_wdata(), .rw_ack(rw), .rw_rdata(32'd0),
        .vw_stb(vw), .vw_ack(vw), .vw_rdata(32'h8000_0000),
        .hw_stb(hw), .hw_ack(hw), .hw_rdata(32'h8000_0000), .ov_we(),
        .clk(clk), .rst(rst), .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata), .in_flat({{35{32'd0}}, 32'd1}),
        .out_flat(out_flat), .ev_pulse({19'd0, press, 12'd0}), .pulse_out(pulse), .ev_dat(96'd0),
        .cap_in(2'b00), .io_err(io_err));
    wire kick = io_stb & io_we & io_ack & (io_addr == 32'h3000_0100);
    fw_guard #(.LIMIT(LIMIT), .HEALTHY(300), .SETTLE(SETTLE)) dut (.clk(clk), .tick(tick), .hold(por),
        .rst(rst), .kick(kick), .mounted(mnt | remount), .ejected(1'b0), .no_remount(1'b0),
        .core_rst(core_rst), .remount(remount), .bitten(bitten));
    reg [31:0] code [0:2559];
    integer n_kick = 0, n_rst = 0, n_rem = 0, k0, gap = 0, worst = 0, t;
    always @(posedge clk) begin
        if (kick) begin n_kick <= n_kick + 1; gap <= 0; end else gap <= gap + 1;
        if (!pressed && gap > worst && n_kick > 2) worst <= gap;
        if (core_rst && !crq) n_rst <= n_rst + 1;
        if (remount) n_rem <= n_rem + 1;
    end
    task ticks(input integer n); repeat (n) @(posedge tick); endtask
    reg f_run, f_bite, f_back, f_code, f_flag;
    wire stops = KIND != 0 && KIND != 4;
    initial begin
        #1 for (i = 0; i < 2560; i = i + 1) code[i] = cpu.tcm[i];
        cpu.cpu.CsrPlugin_mtvec_base = 30'd0;    // no reset, no initial value: 0 on the FPGA, random here
        repeat (20) @(posedge clk); por = 0;
        ticks(3); @(negedge clk) mnt = 1; @(negedge clk) mnt = 0;
        ticks(3 * LIMIT);
        f_run = !(n_kick > 40 && n_rst === 0 && worst < 6000);
        @(negedge clk) press = 1; pressed = 1; @(negedge clk) press = 0; k0 = n_kick;
        t = 0; while (n_rst == 0 && t < 3 * LIMIT) begin ticks(1); t = t + 1; end
        f_bite = stops ? !(n_rst === 1 && t >= LIMIT - 2 && t <= LIMIT + 5 && n_kick - k0 <= 2) : n_rst !== 0;
        k0 = n_kick; ticks(4 * SETTLE);
        f_back = !(n_kick - k0 > 20 && n_rem === (stops ? 1 : 0) && n_rst === (stops ? 1 : 0) && bitten === stops);
        f_code = 0; for (i = 0; i < 2560; i = i + 1) if (cpu.tcm[i] !== code[i]) f_code = 1;
        f_flag = ro_err !== (KIND == 4) || io_err !== 1'b0;
        $display("fw_guard_cpu_tb: KIND %0d: worst kick gap %0d cycles, bite after %0d ticks, %0d resets, %0d mounts",
                 KIND, worst, t, n_rst, n_rem);
        $display("[run] %0s", f_run ? "FAIL" : "PASS");   $display("[bite] %0s", f_bite ? "FAIL" : "PASS");
        $display("[back] %0s", f_back ? "FAIL" : "PASS"); $display("[code] %0s", f_code ? "FAIL" : "PASS");
        $display("[flag] %0s", f_flag ? "FAIL" : "PASS");
        if (f_run | f_bite | f_back | f_code | f_flag) $fatal(1, "fw_guard_cpu_tb: FAIL");
        $display("fw_guard_cpu_tb: PASS"); $finish;
    end
endmodule
