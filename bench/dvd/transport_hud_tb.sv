// transport_hud_tb.sv -- Phase 11 HUD behavioural test (formatter + visibility).
//
// Drives events/values and checks the TEXT PLANE contents (decoded back to
// ASCII against expected strings) plus the visibility ledger:
//   T1: persist toggle (B9) -> visible; play icon + times + CH n/N formatted
//   T2: pause -> pause icon
//   T3: scrub fwd tier2 -> ">>>>" (arrows COUNT the tier; there is no "xN")
//   T4: scrub rev tier0 -> "<<"
//   T5: CH section hidden when cur_pgm = 0
//   T6: menu_active suppresses visibility (persist survives -> back on resume)
//   T7: show_evt arms the timer; expires after SHOW_TICKS (shrunk for sim)
//   T8: load_evt clears persistent mode
//   T26: show-first Audio/Subtitle -- a press only SHOWS; aud_step_o/sub_step_o
//        (the "change" pulse emu steps the track on) fires only for a press made
//        while that button's OWN popup is visible
//
// Run: iverilog -g2012 -o /tmp/hud_sim dvd/transport_hud.sv bench/dvd/transport_hud_tb.sv
//      vvp /tmp/hud_sim   (from the repo root -- the ROM loads dvd/hud_font.mem)
`timescale 1ns/1ps

module transport_hud_tb;

    reg clk = 0, rst_n = 0;
    always #18.5 clk = ~clk;                 // ~27 MHz

    reg  [11:0] h_pos = 0, v_pos = 0;
    reg         pal_mode = 0;
    reg         menu_active = 0, pause_q = 0, bar_active = 0;
    reg         scrub_held = 0, scrub_dir = 0;
    reg  [1:0]  scrub_tier = 0;
    reg         display_edge = 0, load_evt = 0, show_evt = 0;
    reg         pause_seed = 1;  // how a pause STARTS: 1 = B1 (line up), 0 = frame step
    reg  [31:0] cur_time = 0, total_time = 0;
    reg  [7:0]  cur_pgm = 0, nr_pgm = 0;
    reg         aud_evt = 0, sub_evt = 0, angle_evt = 0, chap_evt = 0;
    reg         css_warn = 0;
    reg         stop_on = 0;
    reg         aspct_evt = 0, aspct_analog = 0;
    reg [1:0]   aspct_val = 0;
    reg         ab_evt = 0;
    reg [1:0]   ab_state = 0;
    reg         img_warn = 0;      // Phase-2: unplayable image
    reg         busy_warn = 0;     // the Main says the optical drive is busy (0x7E)
    reg         aud_warn = 0;      // Phase-2: unsupported audio format
    reg         vts_evt  = 0;      // Phase-2: title-VTS notice pulse
    reg  [7:0]  vts_no   = 8'd0;
    reg         seek_evt = 0;      // O[45] D-pad seek popup
    reg         link_evt = 0;      // failed-menu-link popup (2026-08-27)
    reg [7:0]   link_pgcn = 0;
    reg         seek_fwd = 0;
    reg  [6:0]  seek_min = 7'd0;
    reg  [2:0]  seek_sec = 3'd0;
    reg  [3:0]  aud_no = 0, aud_cnt = 0;
    reg  [5:0]  sub_no = 0, sub_cnt = 0;   // 1..32 subtitle tracks (PR #152)
    reg  [3:0]  ang_no = 0, ang_cnt = 0;
    reg  [15:0] aud_lang = 0, sub_lang = 0;
    reg         sub_enabled = 0;
    reg         trk_mode = 0;      // audio CD: TR instead of CH
    reg         prot_evt = 0, prot_hold = 0;  reg [6:0] prot_no = 0;   // DVD-VR: CPRM
    reg         ttl_mode = 0, ttl_evt = 0;   // DVD-VR: TT, and the TITLE popup
    wire        hud_on;
    wire        aud_step_o, sub_step_o;
    wire [7:0]  hud_r, hud_g, hud_b;
    wire [3:0]  hud_alpha;


    // DVD-FORK (native 240p, 2026-09-14): the raster's active height is now an INPUT.
    // Defaults to the standard so every pre-existing arm is bit-identical; +act_h=N
    // drives the 240p/288p arm, where the module must bottom-anchor to 240/288 instead.
    integer     act_h_arg = 0;
    initial     void'($value$plusargs("act_h=%d", act_h_arg));
    wire [11:0] act_h_tb = (act_h_arg != 0) ? act_h_arg[11:0]
                                            : (pal_mode ? 12'd576 : 12'd480);
    // DVD-FORK (narrow DE window, 2026-09-14): the raster's ACTIVE WIDTH is now an INPUT
    // too. Defaults to 720 so every pre-existing arm is bit-identical; +act_w=N drives the
    // narrow-window arms (VCD 352, SVCD 480), where the box must shrink and re-centre.
    integer     act_w_arg = 0;
    initial     void'($value$plusargs("act_w=%d", act_w_arg));
    wire [11:0] act_w_tb = (act_w_arg != 0) ? act_w_arg[11:0] : 12'd720;
    transport_hud #(.SHOW_TICKS(27'd2000)) dut (
        .clk(clk), .rst_n(rst_n),
        .h_pos(h_pos), .v_pos(v_pos), .pal_mode(pal_mode), .act_h_i(act_h_tb), .act_w_i(act_w_tb),
        .menu_active(menu_active), .dbg_mode(1'b0), .pause_q(pause_q),
        // the existing arms are all B1 pauses, which DO hold the line up -- so the
        // visibility term tracks pause_q here and every pre-existing expectation stands.
        .pause_seed(pause_seed), .pause_show_o(), .bar_active(bar_active),
        .scrub_held(scrub_held), .scrub_dir(scrub_dir), .scrub_tier(scrub_tier),
        .display_edge(display_edge), .load_evt(load_evt), .show_evt(show_evt),
        .persist_set(1'b0), .persist_o(), .trk_mode(trk_mode),
        .ttl_mode(ttl_mode), .ttl_evt(ttl_evt),
        .prot_evt(prot_evt), .prot_hold(prot_hold), .prot_no(prot_no),
        .cur_time(cur_time), .total_time(total_time),
        .cur_pgm(cur_pgm), .nr_pgm(nr_pgm),
        .aud_evt(aud_evt), .sub_evt(sub_evt), .angle_evt(angle_evt),
        .chap_evt(chap_evt), .css_warn(css_warn),
        .stop_on(stop_on),
        .aspct_evt(aspct_evt), .aspct_analog(aspct_analog), .aspct_val(aspct_val),
        .ab_evt(ab_evt), .ab_state(ab_state),
        .img_warn(img_warn), .aud_warn(aud_warn), .busy_warn(busy_warn),
        .vts_evt(vts_evt), .vts_no(vts_no),
        .seek_evt(seek_evt), .seek_fwd(seek_fwd),
        .link_evt(link_evt), .link_pgcn(link_pgcn),
        .seek_min(seek_min), .seek_sec(seek_sec),
        .aud_no(aud_no), .aud_cnt(aud_cnt), .aud_lang(aud_lang),
        .sub_enabled(sub_enabled), .sub_no(sub_no), .sub_cnt(sub_cnt),
        .sub_lang(sub_lang), .ang_no(ang_no), .ang_cnt(ang_cnt),
        .aud_step_o(aud_step_o), .sub_step_o(sub_step_o),
        .hud_on(hud_on), .hud_r(hud_r), .hud_g(hud_g), .hud_b(hud_b),
        .hud_alpha(hud_alpha)
    );

    integer errors = 0;

    // decode one text-plane cell to ASCII
    function [7:0] g2a(input [5:0] g);
        begin
            if (g <= 6'd9)       g2a = "0" + {2'b00, g};
            else if (g == 6'd10) g2a = ":";
            else if (g == 6'd11) g2a = "/";
            else if (g == 6'd12) g2a = ".";
            else if (g == 6'd13) g2a = "-";
            else if (g == 6'd14) g2a = " ";
            else if (g == 6'd15) g2a = "x";
            else if (g >= 6'd16 && g <= 6'd41) g2a = "A" + {2'b00, g - 6'd16};
            else if (g == 6'd42) g2a = ">";
            else if (g == 6'd43) g2a = "\"";
            else if (g == 6'd44) g2a = "<";
            else if (g == 6'd63) g2a = "~";
            else                 g2a = "?";
        end
    endfunction

    reg [8*32-1:0] line;
    task read_line(input integer row);
        integer i;
        begin
            // wait for the formatter to be idle after a full fresh pass
            @(posedge clk);
            wait (dut.fmt_col == 7'd0);       // a pass is starting
            wait (dut.fmt_col > 7'd63);       // ... and has finished
            @(posedge clk);
            for (i = 0; i < 32; i = i + 1)
                line[8*(31-i) +: 8] = g2a(dut.plane[row*32 + i][5:0]);
        end
    endtask

    task check_line(input [127:0] label, input [8*32-1:0] want);
        begin
            read_line(0);
            if (line !== want) begin
                errors = errors + 1;
                $display("  FAIL %0s:\n    got  '%s'\n    want '%s'", label, line, want);
            end else
                $display("  ok  %0s: '%s'", label, line);
        end
    endtask

    task check_popup(input [127:0] label, input [8*32-1:0] want);
        begin
            read_line(1);
            if (line !== want) begin
                errors = errors + 1;
                $display("  FAIL %0s:\n    got  '%s'\n    want '%s'", label, line, want);
            end else
                $display("  ok  %0s: '%s'", label, line);
        end
    endtask

    // Leave persistent mode OFF whatever it was, without assuming: T1 turns it on and
    // a scenario that assumed a state would silently test the wrong thing.
    task persist_q_clear;
        begin
            if (dut.persist_q) begin
                @(posedge clk); display_edge = 1; @(posedge clk); display_edge = 0;
            end
            @(posedge clk);
        end
    endtask

    task press_display;
        begin @(posedge clk); display_edge = 1; @(posedge clk); display_edge = 0; end
    endtask

    // T26: one press, sampled mid-pulse. Driven on the NEGEDGE so the DUT sees
    // exactly one posedge with the event high (no blocking-assignment race), and
    // the step outputs are read while it is high -- they are combinational on the
    // press and on the popup state REGISTERED before it.
    reg step_seen;
    task press_tr(input is_sub);
        begin
            @(negedge clk);
            if (is_sub) sub_evt = 1; else aud_evt = 1;
            #1 step_seen = is_sub ? sub_step_o : aud_step_o;
            if ((is_sub ? aud_step_o : sub_step_o) !== 1'b0) begin
                errors = errors + 1;
                $display("  FAIL T26 a %s press raised the OTHER step", is_sub ? "SUB" : "AUD");
            end
            @(negedge clk);
            aud_evt = 0; sub_evt = 0;
        end
    endtask
    task check_step(input [8*48-1:0] label, input is_sub, input want);
        begin
            press_tr(is_sub);
            if (step_seen !== want) begin
                errors = errors + 1;
                $display("  FAIL %0s: step=%b want %b (pop_type=%0d pop_tmr=%0d)",
                         label, step_seen, want, dut.pop_type, dut.pop_tmr);
            end else
                $display("  ok   %0s: step=%b", label, step_seen);
        end
    endtask

    task check_vis(input [127:0] label, input want);
        begin
            @(posedge clk);
            if (dut.vis !== want) begin
                errors = errors + 1;
                $display("  FAIL %0s: vis=%b want %b", label, dut.vis, want);
            end else
                $display("  ok  %0s: vis=%b", label, dut.vis);
        end
    endtask

    initial begin
        rst_n = 0; repeat (4) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);

        // values: 0:12:34 elapsed / 1:37:05 total, CH 12/23
        cur_time   = {8'h00, 8'h12, 8'h34, 8'h00};
        total_time = {8'h01, 8'h37, 8'h05, 8'hC0};
        cur_pgm = 8'd12; nr_pgm = 8'd23;

        // T1: persist on -> visible, play line
        check_vis("T1a hidden at boot", 1'b0);
        @(posedge clk); display_edge = 1; @(posedge clk); display_edge = 0;
        check_vis("T1b persist on", 1'b1);
        check_line("T1c play line", ">     0:12:34/1:37:05 CH 12/23~~");

        // T2: pause icon. pause_seed=1 (a B1 pause), so the line comes up and the
        // line is decodable -- while paused, `vis` is the pause latch alone.
        pause_seed = 1; pause_q = 1;
        check_line("T2 pause icon", "\"     0:12:34/1:37:05 CH 12/23~~");
        pause_q = 0;

        // T3: scrub forward, tier 2 -> four arrows.
        // ★ COUNTED, not decoded from a digit: the whole point of the 2026-09-12
        // change is that the glyphs themselves carry the tier, so the test has to
        // read the same thing a viewer does. A digit would have let "x3" pass for
        // any tier whose ordinal happened to render.
        scrub_held = 1; scrub_dir = 1; scrub_tier = 2'd2; bar_active = 1;
        check_line("T3 ffwd tier2 = 4 arrows", ">>>>  0:12:34/1:37:05 CH 12/23~~");

        // T4: scrub reverse, tier 0 -> two arrows, and reversed glyphs.
        scrub_dir = 0; scrub_tier = 2'd0;
        check_line("T4 rev tier0 = 2 arrows", "<<    0:12:34/1:37:05 CH 12/23~~");

        // T4b: the two ends of the ladder, so a count that ignored the tier or
        // saturated at one end cannot pass. Tier 0 is 2 arrows (T4); tier 3 is 5,
        // which is the case that cost the extra column.
        scrub_dir = 1; scrub_tier = 2'd3;
        check_line("T4b ffwd tier3 = 5 arrows", ">>>>> 0:12:34/1:37:05 CH 12/23~~");
        scrub_tier = 2'd1;
        check_line("T4c ffwd tier1 = 3 arrows", ">>>   0:12:34/1:37:05 CH 12/23~~");
        scrub_tier = 2'd2;
        scrub_held = 0; bar_active = 0;

        // T5: CH hidden when unresolved
        cur_pgm = 8'd0;
        check_line("T5 no chapter", ">     0:12:34/1:37:05         ~~");
        cur_pgm = 8'd12;

        // T6: menu suppression (persist survives)
        menu_active = 1;
        check_vis("T6a menu hides", 1'b0);
        menu_active = 0;
        check_vis("T6b resume shows", 1'b1);

        // T7: timer arm + expiry (persist off first)
        @(posedge clk); display_edge = 1; @(posedge clk); display_edge = 0;
        // T7a0 -- the Display off-press fix, and the RED arm for it. Turning
        // persistence OFF must hide the line AT ONCE. Pre-fix, display_edge
        // re-armed show_tmr on EVERY press, so an off-press left the status
        // line up for the full SHOW_TICKS (~2.5 s) and the button read as
        // "only turns on, never off" -- the reported defect. Note the drain
        // below USED to be load-bearing here ("drain the toggle's own timer
        // arm"): the old bench worked around the bug rather than catching it,
        // which is why this arm had to be added rather than just fixed.
        check_vis("T7a0 off hides", 1'b0);
        repeat (2100) @(posedge clk);      // still hidden once the timer drains
        check_vis("T7a hidden (persist off)", 1'b0);
        @(posedge clk); show_evt = 1; @(posedge clk); show_evt = 0;
        check_vis("T7b event shows", 1'b1);
        repeat (2100) @(posedge clk);
        check_vis("T7c timer expired", 1'b0);

        // T8: load clears persist
        @(posedge clk); display_edge = 1; @(posedge clk); display_edge = 0;
        check_vis("T8a persist on", 1'b1);
        @(posedge clk); load_evt = 1; @(posedge clk); load_evt = 0;
        repeat (2100) @(posedge clk);      // the toggle also armed the timer
        check_vis("T8b load cleared", 1'b0);

        // T9: audio popup
        aud_no = 4'd2; aud_cnt = 4'd4; aud_lang = "fr";
        @(posedge clk); aud_evt = 1; @(posedge clk); aud_evt = 0;
        if (dut.pop_vis !== 1'b1) begin errors = errors+1; $display("  FAIL T9a popup not visible"); end
        check_popup("T9b audio popup", "AUDIO  2/ 4 FR~~~~~~~~~~~~~~~~~~");

        // T10: subtitle popup (on, then OFF variant)
        sub_enabled = 1; sub_no = 6'd1; sub_cnt = 6'd3; sub_lang = "en";
        @(posedge clk); sub_evt = 1; @(posedge clk); sub_evt = 0;
        check_popup("T10a sub popup", "SUB    1/ 3 EN~~~~~~~~~~~~~~~~~~");
        // T10c: two-digit track numbers past 8 and up to the spec maximum 32
        sub_no = 6'd12; sub_cnt = 6'd32; sub_lang = "ja";
        @(posedge clk); sub_evt = 1; @(posedge clk); sub_evt = 0;
        check_popup("T10c sub 12/32", "SUB   12/32 JA~~~~~~~~~~~~~~~~~~");
        sub_enabled = 0;
        @(posedge clk); sub_evt = 1; @(posedge clk); sub_evt = 0;
        check_popup("T10b sub off", "SUB   OFF~~~~~~~~~~~~~~~~~~~~~~~");

        // T11: angle + chapter popups (no language field)
        ang_no = 4'd2; ang_cnt = 4'd3;
        @(posedge clk); angle_evt = 1; @(posedge clk); angle_evt = 0;
        check_popup("T11a angle popup", "ANGLE  2/ 3~~~~~~~~~~~~~~~~~~~~~");
        @(posedge clk); chap_evt = 1; @(posedge clk); chap_evt = 0;
        check_popup("T11b chapter popup", "CH    12/23~~~~~~~~~~~~~~~~~~~~~");

        // T12: popup expires independently of the (hidden) status line
        repeat (2100) @(posedge clk);
        @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T12 popup did not expire"); end
        else $display("  ok  T12 popup expired");

        // T13: CSS warning — persistent, menu-proof, yields to user popups
        css_warn = 1;
        repeat (4) @(posedge clk);
        if (dut.pop_vis !== 1'b1) begin errors = errors+1; $display("  FAIL T13a css popup not visible"); end
        check_popup("T13b css text", "CSS ENCRYPTED~~~~~~~~~~~~~~~~~~~");
        menu_active = 1;
        @(posedge clk); @(posedge clk);
        if (dut.pop_vis !== 1'b1) begin errors = errors+1; $display("  FAIL T13c css popup hidden in menu"); end
        else $display("  ok  T13c css popup survives menu");
        menu_active = 0;
        // user popup takes the slot for SHOW_TICKS, then CSS re-arms. (Checked on
        // pop_type, not the rendered plane: the TB's shrunk SHOW_TICKS is shorter
        // than a formatter pass period, so the transient text never renders here.)
        @(posedge clk); aud_evt = 1; @(posedge clk); aud_evt = 0;
        @(posedge clk);
        if (dut.pop_type !== 3'd0) begin errors = errors+1; $display("  FAIL T13d user popup did not take the slot"); end
        else $display("  ok  T13d user popup wins the slot");
        repeat (2100) @(posedge clk);
        check_popup("T13e css re-arms", "CSS ENCRYPTED~~~~~~~~~~~~~~~~~~~");
        // cleared latch (new mount) -> popup expires for good
        css_warn = 0;
        repeat (2100) @(posedge clk);
        @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T13f css popup did not clear"); end
        else $display("  ok  T13f css popup cleared");

        // ------------------------------------------------------------------
        // T14: unplayable image — persistent + menu-proof, like CSS
        // ------------------------------------------------------------------
        menu_active = 0;
        img_warn = 1;
        repeat (60) @(posedge clk);
        check_popup("T14a image text", "UNSUPPORTED IMAGE~~~~~~~~~~~~~~~");
        menu_active = 1;
        repeat (10) @(posedge clk);
        if (dut.pop_vis !== 1'b1) begin errors = errors+1; $display("  FAIL T14b image popup hidden in menu"); end
        else $display("  ok  T14b image popup survives menu");
        menu_active = 0;
        img_warn = 0;
        repeat (2100) @(posedge clk);
        @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T14c image popup did not clear"); end
        else $display("  ok  T14c image popup cleared");

        // ------------------------------------------------------------------
        // T14x: "DRIVE BUSY" (rig, 2026-12-12: a CD-i disc put in while the core
        // ran; udev held the drive ~90 s and UNSUPPORTED IMAGE came up over a disc
        // that then played). Persistent, menu-proof, and it OUTRANKS the image
        // warning -- a busy drive is why there is no picture yet.
        // ------------------------------------------------------------------
        busy_warn = 1;
        repeat (60) @(posedge clk);
        check_popup("T14xa busy text", "DRIVE BUSY~~~~~~~~~~~~~~~~~~~~~~");
        menu_active = 1;
        repeat (10) @(posedge clk);
        if (dut.pop_vis !== 1'b1) begin errors = errors+1; $display("  FAIL T14xb busy popup hidden in menu"); end
        else $display("  ok  T14xb busy popup survives menu");
        menu_active = 0;
        img_warn = 1;                      // already showing busy: the image must not take it
        repeat (2100) @(posedge clk);
        repeat (60) @(posedge clk);
        check_popup("T14xc busy>image", "DRIVE BUSY~~~~~~~~~~~~~~~~~~~~~~");
        busy_warn = 0;                     // drive free: the image warning may speak
        repeat (2100) @(posedge clk);
        repeat (60) @(posedge clk);
        check_popup("T14xd image back", "UNSUPPORTED IMAGE~~~~~~~~~~~~~~~");
        // ...and busy preempts it MID-SHOW. Judged on pop_type a few cycles in, not
        // on the rendered plane: read_line waits out a formatter pass, which is
        // longer than the shrunk SHOW_TICKS, so the image popup would have expired
        // on its own by then and a missing preemption would pass.
        img_warn = 1;
        @(posedge clk); wait (dut.pop_type == 4'd5 && dut.pop_tmr > 27'd1500);
        busy_warn = 1;
        repeat (4) @(posedge clk);
        if (dut.pop_type !== 4'd13) begin errors = errors+1; $display("  FAIL T14xe busy did not preempt the image popup"); end
        else $display("  ok  T14xe busy preempts the image popup mid-show");
        busy_warn = 0; img_warn = 0;
        repeat (2100) @(posedge clk);
        @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T14xf busy popup did not clear"); end
        else $display("  ok  T14xf busy popup cleared");

        // ------------------------------------------------------------------
        // T15: unsupported audio — and image OUTRANKS it (root-cause order)
        // ------------------------------------------------------------------
        aud_warn = 1;
        repeat (60) @(posedge clk);
        check_popup("T15a audio text", "AUDIO UNSUPPORTED~~~~~~~~~~~~~~~");
        img_warn = 1;                      // both asserted: image must win
        repeat (2100) @(posedge clk);
        repeat (60) @(posedge clk);
        check_popup("T15b image outranks audio", "UNSUPPORTED IMAGE~~~~~~~~~~~~~~~");
        img_warn = 0; aud_warn = 0;
        repeat (2100) @(posedge clk);

        // ------------------------------------------------------------------
        // T16: title-VTS notice — one-shot pulse, hidden in menus, expires
        // ------------------------------------------------------------------
        vts_no = 8'd21;
        vts_evt = 1; @(posedge clk); vts_evt = 0;
        repeat (60) @(posedge clk);
        check_popup("T16a vts text", "TITLE VTS 21~~~~~~~~~~~~~~~~~~~~");
        menu_active = 1;
        repeat (10) @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T16b vts notice should hide in menus"); end
        else $display("  ok  T16b vts notice hidden in menus");
        menu_active = 0;
        repeat (2100) @(posedge clk);
        @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin errors = errors+1; $display("  FAIL T16c vts notice did not expire"); end
        else $display("  ok  T16c vts notice expired");

        // ------------------------------------------------------------------
        // T17: warning PREEMPTION (HW round 1). A higher-priority warning must
        // take the slot from a lower one MID-SHOW, not wait for it to expire —
        // on a scrambled disc aud_warn (arms at nav_ready) beat css_warn (needs
        // 4 scrambled PES) to the slot and held it for the full 2.5 s.
        // ------------------------------------------------------------------
        aud_warn = 1;
        repeat (60) @(posedge clk);
        check_popup("T17a audio holds slot", "AUDIO UNSUPPORTED~~~~~~~~~~~~~~~");
        css_warn = 1;                      // arrives late, must preempt IMMEDIATELY
        repeat (60) @(posedge clk);
        check_popup("T17b css preempts audio", "CSS ENCRYPTED~~~~~~~~~~~~~~~~~~~");
        css_warn = 0; aud_warn = 0;
        repeat (2100) @(posedge clk);

        // img must likewise preempt aud, but NOT the other way round
        aud_warn = 1;
        repeat (60) @(posedge clk);
        img_warn = 1;
        repeat (60) @(posedge clk);
        check_popup("T17c image preempts audio", "UNSUPPORTED IMAGE~~~~~~~~~~~~~~~");
        img_warn = 0;                      // aud alone must retake it on expiry
        repeat (2100) @(posedge clk);
        repeat (60) @(posedge clk);
        check_popup("T17d audio retakes slot", "AUDIO UNSUPPORTED~~~~~~~~~~~~~~~");

        // a USER event must still win, and must NOT be preempted by a warning
        css_warn = 1;
        aud_evt = 1; @(posedge clk); aud_evt = 0;
        repeat (60) @(posedge clk);
        if (dut.pop_type !== 3'd0) begin errors = errors+1; $display("  FAIL T17e user popup was preempted by a warning"); end
        else $display("  ok  T17e user popup not preempted by warning");
        css_warn = 0; aud_warn = 0;
        repeat (2100) @(posedge clk);

        // ---- T18: O[45] D-pad seek popup ------------------------------
        // Both the 1-digit and 2-digit tens paths (leading-zero suppression)
        // and both direction words, which differ in width.
        css_warn = 0; img_warn = 0; aud_warn = 0; @(posedge clk);
        seek_fwd = 1; seek_min = 0; seek_sec = 3; seek_evt = 1; @(posedge clk); seek_evt = 0;
        check_popup("T18a seek fwd 0:30", "SEEK FWD  0:30~~~~~~~~~~~~~~~~~~");
        seek_fwd = 0; seek_min = 1; seek_sec = 0; seek_evt = 1; @(posedge clk); seek_evt = 0;
        check_popup("T18b seek back 1:00", "SEEK BACK 1:00~~~~~~~~~~~~~~~~~~");
        seek_fwd = 1; seek_min = 12; seek_sec = 3; seek_evt = 1; @(posedge clk); seek_evt = 0;
        check_popup("T18c seek fwd 12:30", "SEEK FWD  12:30~~~~~~~~~~~~~~~~~");
        seek_fwd = 0; seek_min = 99; seek_sec = 5; seek_evt = 1; @(posedge clk); seek_evt = 0;
        check_popup("T18d seek back 99:50", "SEEK BACK 99:50~~~~~~~~~~~~~~~~~");

        // ---- T19: the seek popup is a USER event, never preempted ------
        seek_fwd = 1; seek_min = 0; seek_sec = 1; seek_evt = 1; @(posedge clk); seek_evt = 0;
        css_warn = 1; @(posedge clk); @(posedge clk);
        if (dut.pop_type !== 4'd8) begin
            $display("  FAIL T19: css_warn preempted the seek popup (pop_type=%0d)",
                     dut.pop_type);
            errors = errors + 1;
        end else $display("  ok  T19 seek popup not preempted by a warning");
        css_warn = 0; @(posedge clk);

        // ---- T21: LINK FAIL popup (failed menu link, 2026-08-27) -------
        // Fires while a MENU is up (that's where the press happened), so it
        // must be menu-exempt like the warnings; digits = the failed PGCN.
        menu_active = 1; @(posedge clk);
        link_pgcn = 8'd10; link_evt = 1; @(posedge clk); link_evt = 0;
        repeat (4) @(posedge clk);     // sample BEFORE the shrunk timer expires
        if (dut.pop_vis !== 1'b1) begin
            errors = errors + 1;
            $display("  FAIL T21b link-fail popup hidden in menu");
        end else $display("  ok  T21b link-fail popup visible in menu");
        check_popup("T21a link fail 10", "LINK FAIL 10~~~~~~~~~~~~~~~~~~~~");
        // single digit keeps a leading space; >99 clamps to 99
        link_pgcn = 8'd7;  link_evt = 1; @(posedge clk); link_evt = 0;
        check_popup("T21c link fail 7", "LINK FAIL  7~~~~~~~~~~~~~~~~~~~~");
        link_pgcn = 8'd200; link_evt = 1; @(posedge clk); link_evt = 0;
        check_popup("T21d link fail clamp", "LINK FAIL 99~~~~~~~~~~~~~~~~~~~~");
        menu_active = 0;
        repeat (400) @(posedge clk);   // let the popup timer run well past
        wait (dut.pop_tmr == 27'd0);   // (SHOW_TICKS is seconds at sim rate? use wait)
        @(posedge clk);

        // ---- T20: the status-line icon field renders the tap count -----
        // emu drives scrub_held|dpad_pend / dpad_pend_n into these taps, so a
        // ⚠ A D-PAD GESTURE HAS NO SPEED TIER. emu.sv feeds this port 2'd0 on
        // that arm (it used to feed the TAP COUNT), so the icon is two plain
        // direction arrows and the magnitude is the popup's job -- checked below
        // as "SEEK FWD". Driving 2'd0 here is not a weaker test than the old
        // 2'd2: what emu puts on the wire is invisible to any module-level bench
        // (the issue #81 lesson), so run_scrub_tiers.sh greps emu.sv for it.
        scrub_held = 1; scrub_dir = 1; scrub_tier = 2'd0;
        cur_time = 32'h00123400; total_time = 32'h01370500;
        cur_pgm = 8'd12; nr_pgm = 8'd23; @(posedge clk);
        check_line("T20 dpad = direction only", ">>    0:12:34/1:37:05 CH 12/23~~");
        scrub_held = 0; scrub_tier = 2'd0; @(posedge clk);

        // ---- T22: STOP is a LEVEL, and names which stage it is in --------
        // Stage 1 keeps the position ("STOP"); stage 2 has forgotten it, so the
        // readout has to say the next PLAY restarts the disc -- otherwise the two
        // states are indistinguishable on screen and the button feels broken.
        $display("== T22: STOP indicator");
        css_warn = 0; menu_active = 0;
        repeat (2200) @(posedge clk);        // let any previous popup expire
        stop_on = 1;
        check_popup("T22a stop", "STOP~~~~~~~~~~~~~~~~~~~~~~~~~~~~");
        // There is deliberately no second caption: a FULL stop shows the bare
        // idle logo with no overlay, and emu gates stop_on off to get that. So
        // the two stages are told apart by presence, not by wording.
        stop_on = 0;
        repeat (2200) @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin
            errors = errors + 1;
            $display("  FAIL T22b full stop must show NO popup");
        end else $display("  ok  T22b full stop shows no popup");
        stop_on = 1;
        // It must PERSIST: a user popup expires after ~2.5 s, a stopped disc
        // does not stop being stopped.
        repeat (2200) @(posedge clk);
        if (dut.pop_vis !== 1'b1) begin
            errors = errors + 1;
            $display("  FAIL T22c stop popup expired (must hold while stopped)");
        end else $display("  ok  T22c stop indicator persists");
        stop_on = 0;
        repeat (2200) @(posedge clk);
        if (dut.pop_vis !== 1'b0) begin
            errors = errors + 1;
            $display("  FAIL T22d stop popup stuck after resume");
        end else $display("  ok  T22d stop indicator clears on resume");

        // ---- T23: ASPECT popup names WHICH control moved -----------------
        // The button drives two different settings depending on the live
        // output, so a popup that said only "AUTO" would be ambiguous and the
        // user could not find the setting again in the OSD.
        $display("== T23: ASPECT popup");
        stop_on = 0; repeat (2200) @(posedge clk);
        aspct_analog = 0; aspct_val = 2'd2;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23a hdmi 16:9", "ASPECT 16:9~~~~~~~~~~~~~~~~~~~~~");
        aspct_val = 2'd1;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23b hdmi 4:3", "ASPECT 4:3~~~~~~~~~~~~~~~~~~~~~~");
        aspct_val = 2'd3;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23b2 hdmi zoom", "ASPECT ZOOM~~~~~~~~~~~~~~~~~~~~~");
        aspct_analog = 1; aspct_val = 2'd2;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23c letterbox", "ANALOG LETTERBOX~~~~~~~~~~~~~~~~");
        aspct_val = 2'd3;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23d crop", "ANALOG CROP~~~~~~~~~~~~~~~~~~~~~");
        aspct_val = 2'd0;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23e analog auto", "ANALOG AUTO~~~~~~~~~~~~~~~~~~~~~");
        aspct_val = 2'd1;
        @(posedge clk); aspct_evt = 1; @(posedge clk); aspct_evt = 0;
        check_popup("T23f analog fit", "ANALOG FIT~~~~~~~~~~~~~~~~~~~~~~");

        // ---- T24: A-B repeat popup ---------------------------------------
        // The half-armed state must be distinguishable: a user who pressed once
        // and walked away needs to see the loop is not running yet.
        $display("== T24: A-B repeat popup");
        ab_state = 2'd1;
        @(posedge clk); ab_evt = 1; @(posedge clk); ab_evt = 0;
        check_popup("T24a A set", "A-B  A SET~~~~~~~~~~~~~~~~~~~~~~");
        ab_state = 2'd2;
        @(posedge clk); ab_evt = 1; @(posedge clk); ab_evt = 0;
        check_popup("T24b armed", "A-B  ON~~~~~~~~~~~~~~~~~~~~~~~~~");
        ab_state = 2'd0;
        @(posedge clk); ab_evt = 1; @(posedge clk); ab_evt = 0;
        check_popup("T24c cleared", "A-B  OFF~~~~~~~~~~~~~~~~~~~~~~~~");

        // ⚠ $fatal, NOT $finish: vvp exits 0 on $finish, so a runner that scores the
        // exit code sees a FAILING bench as a passing one -- which is exactly how the
        // bench/ac3 suites went silently red for weeks (docs/ac3_decoder_architecture.md
        // §4.11), and it makes every RED arm in bench/dvd/run_ov_geom.sh vacuous.
        // T6p: B9 IS A TRUE TOGGLE IN BOTH KINDS OF PAUSE (2026-09-17, user spec).
        //      frame step -> pause : no line initially, B9 toggles it on, off, on...
        //      B1         -> pause : line up initially, B9 toggles it off, on, off...
        //      While paused, `vis` is the pause latch ALONE -- not persist_q and not
        //      show_tmr. That is load-bearing: a B1 pause also arms show_tmr (pause_edge
        //      is in emu's hud_user_evt), so with an OR the first B9 press could hide
        //      nothing, which is the reported defect.
        persist_q_clear();
        pause_q = 0; @(posedge clk);

        // --- frame-step pause: starts CLEAN ---
        pause_seed = 0; pause_q = 1;
        check_vis("T6p-a step hide", 1'b0);
        press_display();
        check_vis("T6p-b B9 on", 1'b1);
        check_line("T6p-c icon PAUSE", "\"     0:12:34/1:37:05 CH 12/23~~");
        press_display();
        check_vis("T6p-d B9 off", 1'b0);
        press_display();
        check_vis("T6p-e B9 on 2", 1'b1);
        pause_q = 0; @(posedge clk);

        // --- B1 pause: starts VISIBLE, and B9 must be able to HIDE it ---
        // ⚠ show_evt IS PULSED HERE because emu does it: pause_edge is a term of
        // hud_user_evt, so a real B1 pause arms the ~2.5 s auto-show timer at the same
        // instant. Without this the arm is unfaithful AND toothless -- an OR-form `vis`
        // (pause_show | persist_q | show_tmr) is then indistinguishable from the
        // correct one, and the mutation that restores the reported defect passes.
        pause_seed = 1; pause_q = 1;
        @(posedge clk); show_evt = 1; @(posedge clk); show_evt = 0;
        check_vis("T6p-f B1 shown", 1'b1);
        press_display();
        check_vis("T6p-g B9 hides", 1'b0);
        press_display();
        check_vis("T6p-h B9 shows", 1'b1);
        pause_q = 0; @(posedge clk);

        // --- and with the PLAYBACK line pinned on, a pause can still be hidden ---
        // The other half of the same point: while paused the latch is the only term, so
        // persist_q cannot force the line up either.
        pause_q = 0; @(posedge clk);
        press_display();                       // persist ON for playback
        check_vis("T6p-j pinned", 1'b1);
        pause_seed = 1; pause_q = 1;
        check_vis("T6p-k pin show", 1'b1);
        press_display();
        check_vis("T6p-l pin hide", 1'b0);
        pause_q = 0; @(posedge clk);
        check_vis("T6p-m play kept", 1'b1);    // playback persistence survived
        press_display();                       // put it back for the final check
        @(posedge clk);

        // --- the PLAYBACK status line is not disturbed by pause-time presses ---
        // 6 presses were made above; persist_q must still be OFF, or pausing and
        // hiding would silently flip what playback shows.
        check_vis("T6p-i play clean", 1'b0);

        // ---- T25: an audio CD labels the field "TR" (track), not "CH" ------
        // Both the status line and the skip popup, and it must come BACK to
        // "CH" -- a label stuck on TR would pass a/b but fail c/d.
        trk_mode = 1; cur_pgm = 8'd3; nr_pgm = 8'd12; @(posedge clk);
        check_line("T25a track label", ">     0:12:34/1:37:05 TR  3/12~~");
        chap_evt = 1; @(posedge clk); chap_evt = 0;
        check_popup("T25b track popup", "TR     3/12~~~~~~~~~~~~~~~~~~~~~");
        trk_mode = 0; @(posedge clk);
        check_line("T25c CH restored", ">     0:12:34/1:37:05 CH  3/12~~");
        check_popup("T25d CH popup", "CH     3/12~~~~~~~~~~~~~~~~~~~~~");

        // ---- T25e-h: a DVD-VR disc counts TITLES (recordings): "TT n/N" on the
        // line and the skip popup, and "TITLE n/N" when a new recording begins.
        // And back: a stuck TT would pass e-g but fail h.
        ttl_mode = 1; cur_pgm = 8'd2; nr_pgm = 8'd6; @(posedge clk);
        check_line("T25e title label", ">     0:12:34/1:37:05 TT  2/ 6~~");
        chap_evt = 1; @(posedge clk); chap_evt = 0;
        check_popup("T25f title skip popup", "TT     2/ 6~~~~~~~~~~~~~~~~~~~~~");
        cur_pgm = 8'd3; ttl_evt = 1; @(posedge clk); ttl_evt = 0;
        check_popup("T25g new-title popup", "TITLE  3/ 6~~~~~~~~~~~~~~~~~~~~~");
        // T25i..k: recordings left out (CPRM). The mount's own TITLE popup must not take the
        // slot; with nothing to play the message stays.
        prot_no = 7'd12; prot_evt = 1; @(posedge clk); prot_evt = 0;
        repeat (5) @(posedge clk); ttl_evt = 1; @(posedge clk); ttl_evt = 0;
        check_popup("T25i protected popup", "PROTECTED 12~~~~~~~~~~~~~~~~~~~~");
        wait (dut.pop_tmr == 27'd0); @(posedge clk);
        ttl_evt = 1; @(posedge clk); ttl_evt = 0;
        check_popup("T25j title popup after it", "TITLE  3/ 6~~~~~~~~~~~~~~~~~~~~~");
        wait (dut.pop_tmr == 27'd0); prot_no = 7'd1; prot_hold = 1;
        repeat (5000) @(posedge clk);             // well past SHOW_TICKS
        check_popup("T25k held while nothing plays", "PROTECTED 01~~~~~~~~~~~~~~~~~~~~");
        prot_hold = 0; wait (dut.pop_tmr == 27'd0); @(posedge clk);
        ttl_mode = 0; cur_pgm = 8'd3; nr_pgm = 8'd12; @(posedge clk);
        check_line("T25h CH restored after TT", ">     0:12:34/1:37:05 CH  3/12~~");

        // ---- T26: show-first Audio/Subtitle ----------------------------------
        // A set-top player's contract: the first press SHOWS the current track,
        // a press while that popup is up CHANGES it. Every arm here is one way the
        // gate could be wrong in a way the user would feel.
        menu_active = 0; pause_q = 0;
        wait (dut.pop_tmr == 27'd0); @(posedge clk);
        if (aud_step_o !== 1'b0 || sub_step_o !== 1'b0) begin
            errors = errors + 1; $display("  FAIL T26 step outputs not 0 at rest (%b %b)", aud_step_o, sub_step_o);
        end
        check_step("T26a aud first press shows only", 1'b0, 1'b0);
        if (!(dut.pop_vis === 1'b1 && dut.pop_type === 4'd0)) begin
            errors = errors + 1; $display("  FAIL T26a the show press did not raise the AUDIO popup");
        end
        check_step("T26b aud press while shown steps", 1'b0, 1'b1);
        check_step("T26c aud steps again while shown", 1'b0, 1'b1);
        // the other button's popup does not count: its first press only shows
        check_step("T26d sub over the aud popup shows only", 1'b1, 1'b0);
        if (dut.pop_type !== 4'd1) begin
            errors = errors + 1; $display("  FAIL T26d the SUB popup did not take the slot");
        end
        check_step("T26e sub press while shown steps", 1'b1, 1'b1);
        check_step("T26f aud over the sub popup shows only", 1'b0, 1'b0);
        // a popup that EXPIRED is gone: the next press only shows again
        wait (dut.pop_tmr == 27'd0); @(posedge clk);
        check_step("T26g aud after expiry shows only", 1'b0, 1'b0);
        // a chapter popup taking the slot ends "shown" for Audio
        @(negedge clk); chap_evt = 1; @(negedge clk); chap_evt = 0;
        check_step("T26h aud over a chapter popup shows only", 1'b0, 1'b0);
        // a menu hides the popup, so presses there never change anything -- not
        // even a second one inside the (invisible) popup window
        wait (dut.pop_tmr == 27'd0); @(posedge clk);
        menu_active = 1; @(posedge clk);
        check_step("T26i aud in a menu shows only", 1'b0, 1'b0);
        check_step("T26j 2nd aud in a menu still no step", 1'b0, 1'b0);
        check_step("T26k sub in a menu shows only", 1'b1, 1'b0);
        check_step("T26l 2nd sub in a menu still no step", 1'b1, 1'b0);
        menu_active = 0; @(posedge clk);
        // the press itself is the step: a visible popup with no press is not
        @(posedge clk);
        if (aud_step_o !== 1'b0 || sub_step_o !== 1'b0) begin
            errors = errors + 1; $display("  FAIL T26m a visible popup stepped with no press");
        end else
            $display("  ok   T26m no press, no step");

        if (errors == 0) begin
            $display("TRANSPORT_HUD_TB: ALL TESTS PASSED");
            $finish;
        end else
            $fatal(1, "TRANSPORT_HUD_TB: FAILED (%0d errors)", errors);

    end
endmodule
