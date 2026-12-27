// nav_pci.sv - DVD NAV-pack PCI/HLI capture and the highlight's registers: the logic half of
// the disc-menu buttons. The decisions are firmware (dvd/fw/hli.h, docs/firmware_model.md §4n):
// which authored window is on screen, which button is selected, what fires. The RTL that made
// them until 2026-12-26 is bench/dvd/ref/nav_pci_hw.sv, the oracle bench/dvd/fw_hli_tb.sv runs
// beside the firmware, and it still carries the reasoning for every rule hli.h ports.
//
// Consumes the PCI byte stream ps_demux forwards for private_stream_2 substream 0x00
// (accept-always) and stores the HLI (PCI bytes 0x60..0x315) with vobu_s_ptm (0x0C..0x0F) in one
// of FIVE banks: the one on screen, two pending windows, one waiting for the firmware, one
// filling. At byte 0x315 the filled bank and that cycle's STC wait in the commit latch.
//
// The renderer gets REGISTERS ONLY (rect comparators + one 32-bit colour word) - display-hotspot
// safe; the 8-byte button command goes to dvd_vm on activation.
//
// Field layout (rel. to PCI data start; verified against libdvdread nav_types.h/nav_read.c and
// real discs via tools/nav_extract.py):
//   hl_gi:  hli_ss u16@0x60 (low 2 bits: 0=none 1=NEW 2=equal 3=equal-but-cmds)
//           hli_s_ptm@0x62 hli_e_ptm@0x66 (BE u32, 90 kHz; 0xFFFFFFFF = forever)
//           btn_ns@0x71 (low 6) fosl_btnn@0x74 foac_btnn@0x75
//   btn_coli @0x76: 3 groups x {sl u32, ac u32}, nibbles [Ci3..Ci0 A3..A0]
//   btni     @0x8E: 36 x 18 B: b0-2 coln[1:0]+x1[9:0]+zz+x2[9:0];
//           b3-5 auto[1:0]+y1+zz+y2; b6-9 up/dn/lf/rt (low 6); b10-17 command
//
// THE STORE: four byte lanes of 1K. Word address = {page[3:0], cur[7:2]}, page = 3*bank +
// cur[9:8], and the last 22 bytes (0x300..0x315) wrap to the bank's page 0, whose first 0x60
// bytes no HLI uses; vobu_s_ptm sits there too, at 0x4C. So the write address needs no
// subtractor and a bank is 768 bytes, not 1,024.

module nav_pci (
    input  wire        clk,           // clk_sys
    input  wire        rst_n,         // pipe_rst_n: a load/seek/jump clears nav state

    // PCI byte stream from ps_demux
    input  wire  [7:0] pci_byte,
    input  wire        pci_valid,
    input  wire        pci_frame_start,

    // presentation clock (av_sync STC, 90 kHz)
    input  wire [32:0] stc,

    // display-mode verdict for button-group selection (the PR #115 subpicture
    // signals, quasi-static): disp_wide = the content is 16:9 (emu
    // ar_wide_auto_eff — menu V_ATR while a menu is active, stream aspect in
    // titles); disp_mode = 16:9 presentation 0=wide 1=letterbox 2=pan&scan
    // (emu sp_disp_mode: Force-4:3-Subpics -> letterbox, O[4:3] analog
    // Letterbox/Crop -> letterbox/pan&scan, else wide).
    input  wire        disp_wide,
    input  wire  [1:0] disp_mode,

    // display is showing decoded video (av_sync video_live, clk_sys). Used as
    // the FALLBACK promotion trigger: after a keep_vbuf menu->menu transition the
    // STC (anchored on the demux parse-front, not the screen) can sit permanently
    // off the new menu's hli_s_ptm, so the STC compare below never fires and the
    // highlight never arms (HW: Mission Profiles / scene menus - no highlight).
    // If a pending ARM has waited > PROMOTE_FALLBACK with video live, promote it
    // anyway so the highlight ALWAYS appears. The STC path is kept for the
    // correctly-timed case (Matrix finite windows).
    input  wire        video_live,

    // MENU SETTLED (2026-08-05, highlight-early polish): the reader is parked on
    // the menu's still cell (S_STILL — the §5 still-park + cold-re-decode moment,
    // i.e. "the transition finished; the settled menu is what's on screen").
    // Promotes a waiting armed HLI IMMEDIATELY: later than the old ~1 s timer on
    // long fly-ins (no more highlight-over-the-animation) and FASTER on short
    // ones. Also covers in-title timed-still choices (Thayer: buttons at the
    // hold). Looping motion menus never park -> the PROMOTE_FALLBACK timer above
    // remains their safety net.
    input  wire        menu_settled,

    // STC FRESH (2026-08-05 round 2, the residual earliness): 1 = the load that
    // last reset this module FLUSHED the pipeline (keep_vbuf=0), so the STC
    // anchor and the display reset together — the clock is display-coherent and
    // scheduled crossings are meaningful. 0 = a keep_vbuf menu->menu hop:
    // load_flush re-anchored the STC on the NEW cell's parse-front PTS while
    // the display still plays the old tail, so the clock leads the screen by
    // the buffered depth and every window compare fires early. In that case
    // the scheduled path stays blocked until the display provably catches up
    // (settled_seen: a still park since the load) — promotion until then is
    // settle/timer only.
    input  wire        stc_fresh,
    // ★ THE CLOCK RE-ANCHORED ON A CONTENT PTS JUMP (dvd/disp_sched.sv anchor_disc,
    // crossed to clk_sys). An HLI's s_ptm belongs to the timeline its NAV pack was
    // parsed on; a re-anchor moves the clock ONTO A DIFFERENT ONE, so every PTM
    // committed before it is now being compared against a clock that no longer
    // measures the same thing. That is a property of the CLOCK, which is why it
    // replaces the old keep_vbuf guess: keep_vbuf asked "was this hop the kind that
    // usually skews the clock", this asks whether the clock actually moved.
    input  wire        stc_reanchor,

    // gamepad (1-cycle pulses from emu edge detect)
    // Phase-4 VM selection force (SetHL_BTNN / link button fields): sets the
    // selection like a D-pad landing would. Out-of-range against an armed
    // HLI = ignored; with no HLI armed the value is stored so the next arm's
    // persistence rule keeps it (discs SetHL_BTNN in pre-commands so the
    // remembered button is selected when the menu re-arms).
    input  wire        sel_force,
    input  wire  [5:0] sel_force_btn,
    // DVD-FORK FIX (2026-09-14): the VM's HL_BTNN (SPRM8 button number), which
    // lives on the HARD reset and so survives the pipe reset this module sits on.
    // The selection is re-seeded from it in the first cycle after rst_n releases.
    // Why: a link's button field (`LinkCN 26 (button 16)`) arrives as sel_force
    // in the SAME cycle as the seek that carries it; the seek's load_flush then
    // resets this module and the stored button went back to 1 -- the disc's
    // "re-park the cursor on the tile you fell from" came out as "upper-left
    // tile, every time" (Scooby-Doo 2, Wickles Manor). libdvdnav never clears
    // HL_BTNN_REG on a jump, and discs are authored against that: this disc
    // writes `(button 1)` explicitly on the links where it WANTS a reset.
    // 0 = no VM value (legacy / nav_pci_tb default): the reset default 1 stands.
    input  wire  [5:0] hl_btnn,

    // A save state's restore (vm_snap keep_sel, a level): the selection re-seeded from
    // the restored SPRM8 beats the next HLI's forced select (fosl), so a menu loads on
    // the button it was saved on. Every other entry keeps libdvdnav's fosl. 0 = off.
    input  wire        keep_sel,

    // NUMPAD select+activate (keyboard digit key = DVD-remote number shortcut):
    // a 1-cycle pulse forces the selection to `num_btn` (1-based) AND activates it
    // once the button record is fetched, so the fired btn_cmd is the freshly-loaded
    // command (no race with the fetch pipeline). Out-of-range / no-HLI = ignored.
    // btn_sel is set before the activate, so dvd_vm's sprm8_eff shadows the right
    // button. See emu.sv "NUMPAD MENU INPUT" and docs/dvd_nav.md "Numpad input".
    input  wire        num_sel,
    input  wire  [5:0] num_btn,

    input  wire        nav_up,
    input  wire        nav_dn,
    input  wire        nav_lf,
    input  wire        nav_rt,
    input  wire        nav_act,

    // renderer interface - ALL REGISTERS (hotspot-safe)
    output reg         hl_on,         // highlight active (draw the rect)
    output reg   [9:0] hl_x1,
    output reg   [9:0] hl_x2,
    output reg   [9:0] hl_y1,
    output reg   [9:0] hl_y2,
    output reg  [31:0] hl_coli,       // active colour word (ACT during the flash)

    // activation -> emu micro-bridge
    output reg  [63:0] btn_cmd,       // selected button's 8-byte VM command
    output reg         btn_cmd_valid, // pulse: activated (execute/flash)

    // (The 2026-08-05 dbg_promo promotion probe was RETIRED 2026-08-27 — its
    // question was answered by the HW rounds; overlay row 26 is now the reader's
    // pgc_error reason latch. pend_age stays: it drives PROMOTE_FALLBACK.)

    // state read-backs
    output reg         btns_armed,    // an HLI with buttons is committed
    // An HLI WITH BUTTONS is parsed and waiting to promote (either pending slot).
    // emu's user Still off needs "no buttons" to mean none on screen AND none on
    // the way: at a still's entry the menu's HLI is usually still pending until
    // menu_settled promotes it, and a press in that window must not skip the menu.
    output wire        btns_pend,
    output reg   [5:0] btn_sel,       // current button (1-based)
    output reg         user_move,     // pulse: a D-pad press moved btn_sel (dvd_vm: SPRM8 follows again)
    output reg   [5:0] dbg_btn_ns,
    // EARLY "a multi-button in-title menu HLI has been parsed" — asserts as soon
    // as the PCI (NAV pack) is parsed, i.e. BEFORE the promotion the display path
    // waits on, and stays through commit. emu uses this to open the subpicture
    // gate / force stream 0 in time: an in-title menu's highlight subpicture rides
    // substream 0x20 and arrives a few sectors AFTER the NAV pack in the SAME VOBU,
    // so a gate that waited on the promoted `btns_armed` would miss it (unlike a
    // menu-domain menu whose gate follows menu_active, or the white rabbit whose
    // SetSTN opens the gate in the PGC pre-command). The PCI byte path into nav_pci
    // is not itself subpicture-gated, so this is available regardless.
    output wire        hli_seen,
    // One pulse when an HLI with buttons is PROMOTED onto the screen (the display
    // reached it). emu's dvd/hl_mask.sv uses it to know the highlight now belongs
    // to the cell whose subpicture is up (2026-09-18, Harry Potter Player Mode).
    output reg         hli_arm,
    // DVD-FORK DEBUG (nav_trace, docs/hil_play_harness.md): the promoted HLI's
    // authored start PTS (hli_s_ptm), valid from the hli_arm pulse on, so the
    // event log can say how late a menu's buttons went live against the STC.
    output wire [31:0] dbg_h_sptm,     // = dbg_nxt_sptm: one register, written before either pulse
    // DVD-FORK DEBUG (nav_trace X0/X1, issue #176): a re-judge at a content
    // re-anchor (pulse; dbg_rj_ok = the pending window was taken onto the new
    // timeline) and a FALLBACK promotion (pulse), with the head pending's s_ptm.
    output reg         dbg_rj,
    output reg         dbg_rj_ok,
    output reg         dbg_fb_promo,
    output wire [31:0] dbg_nxt_sptm,
    // The newest PCI's vobu_s_ptm: the start PTS of the VOBU the demux front just
    // parsed. The VM snapshot latches it with the STC, so the host can take the demux
    // lead off the HUD clock and save the DISPLAYED picture's time (docs/nav_engine.md
    // §10). A debug-style read port: nothing in nav_pci changes.
    output reg  [31:0] vobu_sptm,

    // THE FIRMWARE'S WINDOW (docs/firmware_model.md §4n): fw_io's 0x2000_8000 range.
    input  wire        hw_stb,        // held until hw_ack
    input  wire        hw_we,
    input  wire [13:2] hw_addr,
    input  wire [31:0] hw_wdata,
    output wire        hw_ack,
    output reg  [31:0] hw_rdata,
    // Hold the demux's input: the next PCI byte would commit while the last commit still waits
    // for the firmware. From registers only (the demux's pci_valid is combinational from it).
    output wire        pci_hold,
    output wire        hw_want,       // latched work is waiting (the benches' clock gate)
    // Sticky, and it survives this module's reset: a commit arrived while one still waited
    // for the firmware, and was dropped (telemetry word 26 [5]).
    output reg         hli_ovr
);
// ⚠ Here and not in the port list: Quartus 17 silently ignores an initialiser on an ANSI
// output port. This register has no reset and only a set, so without a power-up value it
// became a constant 1 (map.rpt "Stuck at VCC") and buried every other fault in word 26 [5].
// tools/check_port_init.py.
initial hli_ovr = 1'b0;

// =========================================================================
// THE STORE AND THE FILL
// =========================================================================
(* ramstyle = "M10K, no_rw_check" *) reg [7:0] hb0 [0:1023];
(* ramstyle = "M10K, no_rw_check" *) reg [7:0] hb1 [0:1023];
(* ramstyle = "M10K, no_rw_check" *) reg [7:0] hb2 [0:1023];
(* ramstyle = "M10K, no_rw_check" *) reg [7:0] hb3 [0:1023];

reg  [9:0] fidx;                              // current PCI byte index (0..979)
wire [9:0] cur = pci_frame_start ? 10'd0 : fidx;
reg  [2:0] fill;                              // the bank being written
reg  [2:0] spare;                             // ... and the next one (valid while !cm_v)
wire       is_vptm = (cur[9:2] == 8'd3);      // 0x0C..0x0F -> 0x4C..0x4F
wire       f_store = pci_valid &&
                     (cur[9:8] == 2'd0 ? (is_vptm || cur[7:5] >= 3'd3) :
                      cur[9:8] == 2'd3 ? (cur[7:0] <= 8'h15) : 1'b1);
wire [3:0] f_page  = {fill, 1'b0} + {1'b0, fill} + ((cur[9:8] == 2'd3) ? 4'd0 : {2'd0, cur[9:8]});
wire [9:0] f_wa    = {f_page, cur[7], cur[6] | is_vptm, cur[5:2]};
reg [31:0] h_q;
always @(posedge clk) begin
    if (f_store && cur[1:0] == 2'd0) hb0[f_wa] <= pci_byte;
    if (f_store && cur[1:0] == 2'd1) hb1[f_wa] <= pci_byte;
    if (f_store && cur[1:0] == 2'd2) hb2[f_wa] <= pci_byte;
    if (f_store && cur[1:0] == 2'd3) hb3[f_wa] <= pci_byte;
    // big-endian, as the packet is: the firmware's fields are shifts of whole words
    h_q <= {hb0[hw_addr[11:2]], hb1[hw_addr[11:2]], hb2[hw_addr[11:2]], hb3[hw_addr[11:2]]};
end

// =========================================================================
// THE COMMIT LATCH, the latched inputs, the window
// =========================================================================
reg        own;                               // the firmware has claimed since the last reset
reg  [1:0] t = 2'd0;                          // cycles into the access
assign     hw_ack = hw_stb && (t == 2'd2);
wire       act    = hw_stb && (t == 2'd1);    // the access acts here, once
wire       w_reg  = act && hw_we && hw_addr[13];
wire       w_own  = w_reg && own;
wire [3:0] ra     = hw_addr[5:2];

reg        f_nz, f_btn, f_multi;              // the filling HLI: hli_ss != 0, ... with buttons, ... > 1
reg        cm_v, cm_btn, cm_multi;            // a commit waits for the firmware
reg  [2:0] cm_bank;
reg [31:0] cm_stc;                            // the STC at its commit ("before its window" is a fact
                                              // about that cycle, not about the firmware's look)
reg        fw_pend, fw_seen;                  // btns_pend / hli_seen as the firmware has them
wire       commit = pci_valid && (cur == 10'h315);
// TAKE (ra 1) frees the latch. A commit while one waits is dropped (hli_ovr) and its bank
// refilled; one in TAKE's own cycle is not.
wire       take   = w_own && (ra == 4'd1);

// ★ THE STREAM WAITS (docs/firmware_model.md 4n "Overrun"). Taking a commit is two passes or
// more, up to ~1.5 ms beside a reader job, and a menu's NAV packs can be 14 sectors (~1.1 ms at
// the demux's full rate) apart: Atmosfear lost one. The RTL took a commit in its own cycle, so
// the byte that would commit waits for TAKE instead. BOUNDED (131,072 cycles, 4.9 ms): a CPU
// that never answers costs an overrun, which hli_ovr reports, and never the picture.
reg  [17:0] ht;
wire        at_cm = cm_v && (fidx == 10'h315);
assign      pci_hold = at_cm && !ht[17];

// The latched inputs (STAT [8:0]); ACK clears, and a set in the same cycle wins.
//   {settled, re-anchor, force, num, act, rt, lf, dn, up}
reg  [8:0] lat;
// A park or a re-anchor that comes while a commit waits belongs AFTER it (the park promotes that
// window, not the one it replaces; the re-anchor is judged against it): held here, and latched
// when the firmware takes the commit.
reg        park_aft, ra_aft;
wire       park_set = (menu_settled && (!cm_v || take)) || (park_aft && take);
wire       ra_set   = (stc_reanchor && (!cm_v || take)) || (ra_aft && take);
wire [8:0] lat_set = {park_set, ra_set,
                      sel_force && (sel_force_btn != 6'd0), num_sel, nav_act, nav_rt, nav_lf, nav_dn, nav_up};
reg  [5:0] force_q, num_q;

wire [31:0] stat = {own, 5'd0, fill, cm_bank, disp_mode, disp_wide, 1'b0, keep_sel, stc_fresh, video_live,
                    1'b0, 1'b0, cm_v, 1'b0, lat};

// Early answers, both a superset for at most the pass that takes the commit: hli_seen must
// open the subpicture gate before the next sector (faster than a pass), and a waiting HLI
// with buttons already vetoes a user's Still off.
assign hli_seen  = fw_seen || (cm_v && cm_multi);
assign btns_pend = fw_pend || (cm_v && cm_btn);
assign hw_want   = !own || cm_v || (|lat[7:0]);

reg [31:0] trc_sptm;
assign dbg_h_sptm   = trc_sptm;
assign dbg_nxt_sptm = trc_sptm;

// ⚠ NOT RESET. The flag must outlive the seek or jump that resets everything else here; and the
// window must answer while rst_n is low, or the CPU (every transport function) stalls on it.
always @(posedge clk) begin
    if (rst_n && commit && cm_v && !take) hli_ovr <= 1'b1;
    t <= (hw_stb && !hw_ack) ? t + 2'd1 : 2'd0;
    if (act)
        hw_rdata <= !hw_addr[13] ? h_q :
                    (ra == 4'd0) ? stat :
                    (ra == 4'd1) ? stc[31:0] :
                    (ra == 4'd2) ? cm_stc : {14'd0, hl_btnn, num_q, force_q};
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        fidx <= 10'd0; fill <= 3'd0; spare <= 3'd1;
        f_nz <= 1'b0; f_btn <= 1'b0; f_multi <= 1'b0;
        cm_v <= 1'b0; cm_btn <= 1'b0; cm_multi <= 1'b0; cm_bank <= 3'd0; cm_stc <= 32'd0;
        lat <= 9'd0; park_aft <= 1'b0; ra_aft <= 1'b0; force_q <= 6'd0; num_q <= 6'd0;
        own <= 1'b0; ht <= 18'd0;
        fw_pend <= 1'b0; fw_seen <= 1'b0;
        hl_on <= 1'b0; hl_x1 <= 10'd0; hl_x2 <= 10'd0; hl_y1 <= 10'd0; hl_y2 <= 10'd0;
        hl_coli <= 32'd0; btn_cmd <= 64'd0; btn_cmd_valid <= 1'b0;
        btns_armed <= 1'b0; btn_sel <= 6'd1; user_move <= 1'b0; dbg_btn_ns <= 6'd0;
        hli_arm <= 1'b0; dbg_rj <= 1'b0; dbg_rj_ok <= 1'b0; dbg_fb_promo <= 1'b0;
        trc_sptm <= 32'd0; vobu_sptm <= 32'd0;
    end else begin
        // ---- fill ----
        if (pci_valid) begin
            fidx <= cur + 10'd1;
            if (cur == 10'h061) f_nz <= (pci_byte[1:0] != 2'd0);
            if (cur == 10'h071) begin
                f_btn   <= f_nz && (pci_byte[5:0] != 6'd0);
                f_multi <= f_nz && (pci_byte[5:1] != 5'd0);
            end
        end
        ht <= !at_cm ? 18'd0 : ht[17] ? ht : ht + 18'd1;
        // ---- the window ----
        if (w_reg && ra == 4'd9) own <= 1'b1;                          // CLAIM
        lat <= (lat & ~((w_own && ra == 4'd0) ? hw_wdata[8:0] : 9'd0)) | lat_set;
        park_aft <= (park_aft || (menu_settled && cm_v)) && !take;
        ra_aft   <= (ra_aft   || (stc_reanchor && cm_v)) && !take;
        if (lat_set[6]) force_q <= sel_force_btn;
        if (lat_set[5]) num_q   <= num_btn;
        // ---- the commit latch ----
        if (take) begin cm_v <= 1'b0; spare <= hw_wdata[2:0]; end
        if (commit && (!cm_v || take)) begin
            cm_v <= 1'b1; cm_bank <= fill; fill <= take ? hw_wdata[2:0] : spare; cm_stc <= stc[31:0];
            cm_btn <= f_btn; cm_multi <= f_multi;
        end
        // ---- the outputs ----
        if (w_own) case (ra)
            4'd2: {hl_x1, hl_x2} <= {hw_wdata[29:20], hw_wdata[17:8]};   // the record's bytes 0-3, raw
            4'd3: {hl_y1, hl_y2} <= {hw_wdata[21:12], hw_wdata[9:0]};    // ... and bytes 2-5
            4'd4: hl_coli        <= hw_wdata;
            4'd5: btn_cmd[63:32] <= hw_wdata;
            4'd6: btn_cmd[31:0]  <= hw_wdata;
            4'd7: trc_sptm       <= hw_wdata;
            4'd8: begin                                                // STATE
                btn_sel    <= hw_wdata[5:0];
                dbg_btn_ns <= hw_wdata[11:6];
                btns_armed <= hw_wdata[12];
                hl_on      <= hw_wdata[12];
                fw_pend    <= hw_wdata[13];
                fw_seen    <= hw_wdata[14];
            end
            4'd10: vobu_sptm     <= hw_wdata;
            default: ;
        endcase
        // one-cycle pulses, in the cycle STATE's levels change
        {dbg_fb_promo, dbg_rj_ok, dbg_rj, user_move, hli_arm, btn_cmd_valid} <=
            (w_own && ra == 4'd8) ? hw_wdata[21:16] : 6'd0;
    end
end

endmodule
