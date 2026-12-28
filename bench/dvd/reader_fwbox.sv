// reader_fwbox.sv -- the player CPU for the reader benches (docs/firmware_model.md 4d).
//
// Since phase 3 the reader's parse states are firmware jobs: a bench of dvd_iso_reader.sv
// needs the CPU in the loop, running the REAL player image (dvd/fw/player.hex, its cold
// half dvd/fw/player.xhex through the XMEM line model), on fw_io configured as emu.sv has
// it (RW_EN=1, the same slot counts). Every other input is idle: no events, no edges, and
// IN_SYS reads "XMEM verified". Included by bench/dvd/reader_fw.svh.
//
// The DVD VM is firmware too (4m), so a bench of dvd_vm.sv uses the same box, with or
// without a reader beside it.
//
// ★ The one liberty: the CPU's clock runs only while a job is open or the VM has work
// (an event waiting, a program running), plus a tail after it closes (so the pass that sent GO finishes) and the first cycles after power-up (so the
// image boots). Icarus simulates VexRiscv at ~18k cycles/s and a reader bench runs up to
// ~8 M cycles; with the CPU always clocked the reader gates would take hours. A job does
// not care when it is noticed, and the gate never stops a clock edge in the middle of a
// bus access: it changes on the falling edge only.
//
// Never silent: an IO_ERR (the firmware touched an unmapped address) or the reader's
// fw_bad (a job protocol violation) ends the bench with $fatal.
`ifndef FW_XHEX_DEF
  `define FW_XHEX_DEF "dvd/fw/player.xhex"
`endif
module reader_fwbox #(
    parameter FW_HEX = "dvd/fw/player.hex",
    parameter BOOT   = 20000,       // cycles clocked after power-up: crt0 and the first passes
    parameter TAIL   = 4096         // cycles clocked after the work ends
) (
    input             bclk,
    input             rst_n,
    output            rw_stb,
    output            rw_we,
    output     [13:2] rw_addr,
    output     [31:0] rw_wdata,
    input             rw_ack,
    input      [31:0] rw_rdata,
    input             fw_open,
    input             fw_bad,
    output            vw_stb,        // the VM window (dvd_vm.sv, 4m); we/addr/wdata: rw_*
    input             vw_ack,
    input      [31:0] vw_rdata,
    input             vw_want,       // an event is waiting, or the VM is running
    input      [31:0] toc_hdr        // IN_TOC_HDR: a bench with a toc_store drives it
);
    integer tail = BOOT;
    reg     run  = 1'b1;
    wire    work = (fw_open === 1'b1) || (vw_want === 1'b1);
    always @(negedge bclk) begin
        if (work)              tail <= TAIL;
        else if (tail != 0)    tail <= tail - 1;
        run <= work || tail != 0;
    end
    wire clk = bclk & run;           // fw_xmem_bm.svh clocks on `clk`

    reg  [1:0] rs = 2'b00;           // emu.sv's fw_rst: a 2-FF copy of reset_n
    always @(posedge clk) rs <= {rs[0], rst_n};
    wire rst = ~rs[1];

    wire [31:0] io_addr, io_wdata, io_rdata;
    wire  [3:0] io_sel;
    wire        io_we, io_stb, io_ack, io_err;
    `include "bench/dvd/fw_xmem_bm.svh"
    fw_cpu_sys #(.FW_HEX(FW_HEX)) cpu (.clk(clk), .reset(rst), .io_addr(io_addr),
        .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we), .io_stb(io_stb),
        .io_ack(io_ack), .io_rdata(io_rdata), .irq(32'd0),
        .x_stb(x_stb), .x_addr(x_addr), .x_ack(x_ack), .x_data(x_data),
        .x_we(x_we), .x_wdata(x_wdata), .x_sel(x_sel));
    wire hw_stb, ov_we;
    fw_io #(.NIN(36), .NOUT(23), .NEV(32), .NPULSE(16), .NCAP(2), .NEVS(4), .NDAT(3),
            .RW_EN(1)) io (
        .clk(clk), .rst(rst),
        .io_addr(io_addr), .io_wdata(io_wdata), .io_sel(io_sel), .io_we(io_we),
        .io_stb(io_stb), .io_ack(io_ack), .io_rdata(io_rdata),
        .in_flat({{15{32'd0}}, toc_hdr, {19{32'd0}}, 32'd1}),   // IN_SYS [0] SYS_XOK = 1, IN_TOC_HDR, the rest idle
        .out_flat(), .ev_pulse(32'd0), .pulse_out(), .cap_in(2'd0), .ev_dat(96'd0),
        .io_err(io_err),
        .rw_stb(rw_stb), .rw_we(rw_we), .rw_addr(rw_addr), .rw_wdata(rw_wdata),
        .rw_ack(rw_ack), .rw_rdata(rw_rdata),
        .vw_stb(vw_stb), .vw_ack(vw_ack), .vw_rdata(vw_rdata),
        // the HLI window (nav_pci.sv, 4n): no nav_pci beside a reader bench -- claimed, idle
        .hw_stb(hw_stb), .hw_ack(hw_stb), .hw_rdata(32'h8000_0000),
        .ov_we(ov_we));

`ifdef RFW_DEBUG
    // +define+RFW_DEBUG: every window access (non-parse_buf), and IO accesses that err
    always @(posedge bclk) if (vw_stb && vw_ack === 1'b1 && (rw_we || vw_rdata != 32'h80000000))
        $display("%t vm  %s %h %h", $time, rw_we ? "W" : "R", {rw_addr, 2'b00},
                 rw_we ? rw_wdata : vw_rdata);
    always @(posedge bclk) if (rw_stb && rw_ack && rw_addr[13])
        $display("%t rfw %s %h %h", $time, rw_we ? "W" : "R", {rw_addr, 2'b00},
                 rw_we ? rw_wdata : rw_rdata);
    integer n_pb = 0, n_reg = 0, n_run = 0, n_open = 0;
    always @(posedge bclk) begin
        if (run) n_run = n_run + 1;
        if (fw_open === 1'b1) n_open = n_open + 1;
        if (rw_stb && rw_ack) begin if (rw_addr[13]) n_reg = n_reg + 1; else n_pb = n_pb + 1; end
    end
    integer j_t0 = 0, j_n = 0; reg j_was = 0;
    always @(posedge bclk) begin
        j_was <= (fw_open === 1'b1);
        if (fw_open === 1'b1 && !j_was) j_t0 = n_open;
        if (fw_open !== 1'b1 && j_was) begin
            j_n = j_n + 1;
            $display("%t rfw job %0d: open %0d cycles", $time, j_n, n_open - j_t0);
        end
    end
    final $display("rfw: %0d pb reads, %0d reg accesses, %0d cycles open, %0d clocked, %0d xmem misses", n_pb, n_reg, n_open, n_run, xm_miss);
`endif
`ifdef RFW_PROF
    // +define+RFW_PROF: the retiring PC each clocked cycle while a job is open, one hex
    // word a line, to rfw_prof.txt (attribute it through dvd/fw/player.lst)
    integer prof_fd;
    initial prof_fd = $fopen("rfw_prof.txt", "w");
    always @(posedge bclk) if (run && fw_open === 1'b1) $fdisplay(prof_fd, "%h", cpu.cpu.lastStagePc);
`endif
    // xd_cfirst (dvd/fw/xdata.h, XDATA's first 256 words): the seek bar's notches read a
    // cell's first sector there. rd_walk.h stores it beside W_CF_RBN, so at the cell strobe
    // (W_CF_GO) the table must already hold the value the reader was given.
    reg [31:0] cf_rbn_l;
    always @(posedge bclk) if (rw_stb && rw_ack && rw_we && rw_addr[13]) begin
        if (rw_addr[12:2] == 11'h430) cf_rbn_l <= rw_wdata;
        if (rw_addr[12:2] == 11'h436 && xm_img[16384 + rw_wdata[7:0]] !== cf_rbn_l)
            $fatal(1, "reader_fwbox: xd_cfirst[%0d] = %h, the reader's cell starts at %h",
                   rw_wdata[7:0], xm_img[16384 + rw_wdata[7:0]], cf_rbn_l);
    end

    // The palette (dvd/fw/pal.h pal_put): each raw entry given to the reader must be followed
    // by the same entry, converted, on the overlay window. pal_rgb is dvd/pgc_palette.sv's
    // conversion; run_fw_logo.sh [pal] holds the C to that module.
    function automatic [7:0] pal_clip(input integer v);
        pal_clip = v < 0 ? 8'd0 : (v >>> 8) > 255 ? 8'd255 : v[15:8];
    endfunction
    function automatic [23:0] pal_rgb(input [31:0] e);
        integer y, v, u;
        begin
            y = e[23:16] < 16 ? 0 : 298 * (e[23:16] - 16); v = e[15:8] - 128; u = e[7:0] - 128;
            pal_rgb = {pal_clip(y + 409 * v), pal_clip(y - 100 * u - 208 * v), pal_clip(y + 516 * u)};
        end
    endfunction
    reg [31:0] pal_d;  reg [3:0] pal_i;  reg pal_due = 1'b0;
    always @(posedge clk) begin
        if (rw_stb && rw_ack && rw_we && rw_addr[13] && rw_addr[12:2] == 11'h425) pal_d <= rw_wdata;
        if (rw_stb && rw_ack && rw_we && rw_addr[13] && rw_addr[12:2] == 11'h426) begin
            if (pal_due) $fatal(1, "reader_fwbox: palette entry %0d never converted", pal_i);
            pal_i <= rw_wdata[3:0]; pal_due <= 1'b1;
        end
        if (ov_we === 1'b1 && rw_addr[8:6] == 3'b111 && pal_due) begin
            pal_due <= 1'b0;
            if (rw_addr[5:2] !== pal_i || rw_wdata[23:0] !== pal_rgb(pal_d))
                $fatal(1, "reader_fwbox: palette entry %0d = %h, expected entry %0d = %h (of %h)",
                       rw_addr[5:2], rw_wdata[23:0], pal_i, pal_rgb(pal_d), pal_d);
        end
    end

    always @(posedge bclk) begin
        if (io_err === 1'b1) $fatal(1, "reader_fwbox: the firmware raised IO_ERR");
`ifndef RFW_FAULT_OK             // a bench that provokes the fault scores it itself
        if (fw_bad === 1'b1) $fatal(1, "reader_fwbox: the reader raised fw_bad (job protocol or table)");
`endif
    end
endmodule
