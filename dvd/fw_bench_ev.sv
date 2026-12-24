// fw_bench_ev.sv -- two timing events for the firmware-model latency bench, logged
// through nav_trace's spare slot X2 (code 16). docs/firmware_model.md §6.
//
// The bench times what a player feels: a key -> the highlight moving, and a jump ->
// the first new picture. nav_trace already stamps the key (JOY) and the flush
// (FLUSH) at 0.356 ms resolution; these two close the intervals on the same clock:
//
//   sel_chg  nav_pci's selected button changed (the highlight renderer's input).
//            In a firmware build the same register is written by the CPU, so the
//            event means the same thing in both builds.
//   pic1     the FIRST picture picked up for display after a flush (load, seek,
//            mount or soft) has ended. The decoder and display path stay hardware
//            in every build, so this is the end of the jump in both.
//
// Payload {sel_chg, pic1, 18'd0, sel[5:0]}: both flags are reported, so the
// (practically impossible) same-cycle coincidence loses nothing.
//
// The pickup counter lives in clk_dec. Its bit 0 toggles once per pickup (<= 60 Hz),
// so a two-flop synchroniser on that one bit and an edge detector give one clk_sys
// pulse per picture: no multi-bit crossing.
module fw_bench_ev (
    input             clk,          // clk_sys
    input             rst_n,
    input       [5:0] btn_sel,      // nav_pci selected button (clk_sys)
    input             pickup_b0,    // core_pickups[0], clk_dec: toggles per pickup
    input             flush_any,    // load | seek | mount | soft flush (levels, clk_sys)
    output            ev,           // one-cycle pulse -> nav_trace x_ev[2]
    output     [25:0] pl            // -> nav_trace x_pl[77:52]
);
    reg  [5:0] sel_q;
    reg        pk_s1, pk_s2, pk_s3;  // pk_s1/pk_s2: the synchroniser; pk_s3: edge history
    reg        armed;               // a flush happened; the next pickup after it ends is pic1

    always @(posedge clk) begin
        if (!rst_n) begin
            sel_q <= btn_sel;
            pk_s1 <= 1'b0;
            pk_s2 <= 1'b0;
            pk_s3 <= 1'b0;
            armed <= 1'b0;
        end else begin
            sel_q <= btn_sel;
            pk_s1 <= pickup_b0;
            pk_s2 <= pk_s1;
            pk_s3 <= pk_s2;
            if (flush_any)
                armed <= 1'b1;      // a pickup DURING the flush is not new content
            else if (pk_s2 ^ pk_s3)
                armed <= 1'b0;
        end
    end

    wire pk_edge = pk_s2 ^ pk_s3;
    wire sel_chg = rst_n & (btn_sel != sel_q);
    wire pic1    = rst_n & pk_edge & armed & ~flush_any;

    assign ev = sel_chg | pic1;
    assign pl = {sel_chg, pic1, 18'd0, btn_sel};
endmodule
