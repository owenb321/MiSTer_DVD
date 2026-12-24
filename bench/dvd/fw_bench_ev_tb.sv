// fw_bench_ev_tb.sv -- dvd/fw_bench_ev.sv (bench/dvd/run_fw_bench_ev.sh).
// Arms: [sel] a selected-button change is one pulse with the new button and only the
// sel flag; [pic1] the first pickup after a flush ends is one pulse with only the pic1
// flag, the next pickup is not; [noflush] pickups with no flush never give pic1;
// [during] a pickup while the flush is up is not pic1, the first after it is;
// [cdc] pickups toggled from an unrelated clock give exactly one event per pickup
// after each flush; [rst] nothing fires in reset.
`timescale 1ns/1ps
module fw_bench_ev_tb;
    reg clk = 0, rst_n = 0, pk = 0, fl = 0;
    reg [5:0] sel = 6'd1;
    wire ev; wire [25:0] pl;
    fw_bench_ev dut (.clk(clk), .rst_n(rst_n), .btn_sel(sel), .pickup_b0(pk),
                     .flush_any(fl), .ev(ev), .pl(pl));
    always #18.5 clk = ~clk;                 // ~27 MHz

    reg pk2 = 0, fl2 = 0, cdc_done = 0; wire ev2; wire [25:0] pl2; integer n2 = 0, rounds = 0;
    integer n_sel = 0, n_pic = 0, bad_pl = 0, n_rst = 0;
    reg [5:0] last_sel_pl;
    always @(posedge clk) begin
        if (!rst_n && ev) n_rst = n_rst + 1;
        if (ev === 1'b1) begin
            if (pl[25]) begin n_sel = n_sel + 1; last_sel_pl = pl[5:0]; end
            if (pl[24]) n_pic = n_pic + 1;
            if (pl[23:6] !== 18'd0 || (!pl[25] && !pl[24])) bad_pl = bad_pl + 1;
        end
        if (ev !== 1'b0 && ev !== 1'b1) bad_pl = bad_pl + 1;
    end

    integer fails = 0;
    task check(input [8*8-1:0] arm, input ok, input [8*64-1:0] msg);
        if (ok) $display("PASS [%0s] %0s", arm, msg);
        else begin $display("FAIL [%0s] %0s", arm, msg); fails = fails + 1; end
    endtask
    task cyc(input integer k); repeat (k) @(posedge clk); endtask
    task pickup; begin #3 pk = ~pk; cyc(8); end endtask

    integer s0, p0, i;
    initial begin
        cyc(3); sel = 6'd5; cyc(3); pickup; cyc(2);
        check("rst", n_rst == 0 && n_sel == 0 && n_pic == 0, "no event in reset");
        rst_n = 1; cyc(4);
        // [sel]
        s0 = n_sel; p0 = n_pic;
        @(negedge clk) sel = 6'd7; cyc(4);
        check("sel", n_sel == s0 + 1 && last_sel_pl == 6'd7 && n_pic == p0, "one sel event, button 7");
        @(negedge clk) sel = 6'd2; cyc(4);
        check("sel", n_sel == s0 + 2 && last_sel_pl == 6'd2, "second change, button 2");
        cyc(20);
        check("sel", n_sel == s0 + 2, "a held selection is not an event");
        // [noflush]
        p0 = n_pic; for (i = 0; i < 4; i = i + 1) pickup;
        check("noflush", n_pic == p0, "pickups without a flush are not pic1");
        // [pic1]
        @(negedge clk) fl = 1; cyc(5); @(negedge clk) fl = 0; cyc(3);
        p0 = n_pic; pickup;
        check("pic1", n_pic == p0 + 1, "first pickup after the flush is pic1");
        pickup; pickup;
        check("pic1", n_pic == p0 + 1, "later pickups are not");
        // [during]
        @(negedge clk) fl = 1; cyc(3); p0 = n_pic; pickup; pickup;
        check("during", n_pic == p0, "pickups while the flush is up are not pic1");
        @(negedge clk) fl = 0; cyc(3); pickup;
        check("during", n_pic == p0 + 1, "the first after it ends is");
        if (bad_pl == 0) $display("PASS [pl] payloads clean");
        else begin $display("FAIL [pl] %0d bad payloads", bad_pl); fails = fails + 1; end
        wait (cdc_done);
        if (n2 == rounds) $display("PASS [cdc] %0d pic1 for %0d flushes", n2, rounds);
        else begin $display("FAIL [cdc] %0d pic1 for %0d flushes", n2, rounds); fails = fails + 1; end
        $display("RESULT: %0s", fails ? "FAIL" : "PASS");
        if (fails) $fatal(1, "fw_bench_ev_tb: %0d failures", fails);
        $finish;
    end

    // [cdc]: an unrelated ~29.97 MHz clock toggles the pickup bit
    reg dclk = 0; always #16.7 dclk = ~dclk;
    fw_bench_ev dut2 (.clk(clk), .rst_n(rst_n), .btn_sel(6'd0), .pickup_b0(pk2),
                      .flush_any(fl2), .ev(ev2), .pl(pl2));
    always @(posedge clk) if (ev2 === 1'b1 && pl2[24]) n2 = n2 + 1;
    initial begin
        wait (rst_n); repeat (5) @(posedge clk);
        repeat (6) begin
            @(negedge clk) fl2 = 1; repeat (4) @(posedge clk); @(negedge clk) fl2 = 0;
            repeat (3) begin repeat (11) @(posedge dclk); pk2 = ~pk2; end
            rounds = rounds + 1;
        end
        repeat (20) @(posedge clk);
        cdc_done = 1;
    end
endmodule
