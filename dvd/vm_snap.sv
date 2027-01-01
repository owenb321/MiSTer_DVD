//============================================================================
// vm_snap.sv -- the DVD VM's state snapshot, buffered for the HPS (EXT_BUS 0x7D).
//
// WHAT IT IS FOR. Save states, step 2 (docs/nav_engine.md "State snapshot"): read the
// whole navigation state out of the running core -- the VM's data RAM (GPRMs, counter
// modes, RSM, the fallback chain), every SPRM as a command would read it, the wrapper's
// own state, and the playback position -- consistently, without changing anything the
// VM does. On its own it lets nav_diff compare the full state at a park and lets a bug
// report carry it; step 3 (restore) will read the same words back.
//
// HOW. The HPS asks (control word bit 0 of a 0x7D transaction); when that transaction
// ENDS, this module raises snap_req. dvd_vm's microcode (vm.uasm E_SNAP) takes it the
// next time the VM is at rest -- nothing pending, so no word can change while the
// stream runs -- and writes USNAP_WORDS words here, one per snap_we, then snap_done.
// The position is latched on snap_done, so it is the position of the same instant.
// The HPS polls until `seq` moves and `busy` is clear, then reads the words.
//
// ★ WHY THE REQUEST WAITS FOR THE TRANSACTION'S END. The stream takes ~300 clk_sys
// cycles; a request raised mid-transaction would overwrite the buffer while the same
// transaction reads it. Requesting and reading are therefore always separate
// transactions, and a reader that sees busy = 0 and a new seq has a whole snapshot.
//
// READOUT (the dvd_telem / nav_trace protocol: io_enable frames, io_strobe clocks one
// word, the first strobe carries the command, the word answered at strobe k is word k;
// io_din at strobe 1 is the host's control word)
//   word 0  MAGIC 0x5E03 -- bit 15 clear: a core without this module never drives the
//           bus for 0x7D and hps_io answers 0, so 0 = ABSENT
//   word 1  seq      completed snapshots (wrapping)
//   word 2  {busy, vm_en, slot[2:0], load_n[1:0], save_n[1:0], len[6:0]}  busy =
//           requested, not yet complete; len = words in the last completed snapshot
//           (0 = none yet). The OSD's Save State rows (save states step 4,
//           docs/nav_engine.md §11): save_n / load_n count "Save to Slot" / "Load
//           Slot" presses (2-bit, wrapping: the Main acts when one MOVES, from a
//           baseline it latches first), slot = the Slot row AT the last press, vm_en =
//           Disc Menus is on (the VM runs; a restore needs it). 8 slots (2026-10-30):
//           slot took len's top bit (len <= 127: the buffer is 128 words) and MAGIC
//           went 0x5E02 -> 0x5E03, so a Main built for the 4-slot layout refuses this
//           core rather than reading its counters off the wrong bits.
//   word 3  fmt      the layout id the words follow (tools/nav_isa.py snap_fmt())
//   word 4  {verdict[2:0], rcount[4:0], 4'd0, auto, hl_armed, pos_fresh, has_video}: auto = the Slot
//           row was "Autosave" at the last press (autosave, docs/nav_engine.md §11i); the last LOAD's
//           verdict (0 none, 1 pending -- checked, waiting for the VM to rest, 2 applied,
//           3 refused: format, 4 refused: length, 5 refused: checksum, 6 refused: a
//           restore or a snapshot was still pending, 7 refused: Disc Menus is off --
//           the VM is disabled and would never take it) and a wrapping count of
//           applied restores.
//           pos_fresh = a NAV pack has been parsed since
//           the last flush (else the position below is stale); has_video = that VOBU's
//           1stref_ea != 0, i.e. it carries a picture (docs/save_states.md §5g: a
//           restore must not land in a VOBU without one); hl_armed = buttons were armed
//           when the snapshot was taken (nav_pci btns_armed, latched at snap_done): the
//           Main then saves no exact time and a load lands at the cell's start, because
//           a shootout's reticle bitmap arrives with the window's first frames and an
//           exact landing skips it (docs/nav_engine.md 11g)
//   word 5,6    nv_pck_lbn[31:16], [15:0]   the playhead: the VOBU on screen
//   word 7,8    prev_video[31:16], [15:0]   VOBU_SRI prev_video: the last VOBU with video
//   word 9,10   c_eltm[31:16], [15:0]       cell elapsed time (BCD)
//   word 11     vob_idn
//   word 12     {8'd0, c_idn}
//   word 13,14  eltm[31:16], [15:0]   the HUD clock's PGC time (BCD dvd_time) -- at the
//               DEMUX front: it leads the picture by the decoder's buffer
//   word 15,16  sptm[31:16], [15:0]   that front VOBU's vobu_s_ptm (nav_pci)
//   word 17,18  stc[31:16], [15:0]    the STC = the displayed picture's PTS
//               -> the host's displayed time = eltm - (sptm - stc) / 90000 (§10)
//   words 19 .. 19+len-1   the snapshot, tools/nav_isa.py snap_layout() order
//   any further word: 0
//   control word (io_din at strobe 1): bit 0 = take a new snapshot when this
//   transaction ends; bit 1 = LOAD: the words that follow are a blob to restore --
//   strobe 2 fmt, 3 len, 4 checksum, 5 tm (PGC seconds to land at, 0xFFFF = the
//   saved cell's start), 6/7 the fallback RBN (hi, lo) for a disc without a time
//   map, 8.. the blob; the checksum is the 16-bit sum of the words from strobe 5 on
//   -- and the replies to them are the header words as usual (the host ignores them)
//
// ★ EXACT LANDING (docs/nav_engine.md §10). The VM's restore lands at the saved CELL's
// start. With a time target, rst_seek_pulse fires ONE time seek (the D-pad's own path:
// the disc's time map, the RBN as its fallback) at the landing's FIRST NAV PACK
// (pos_commit after its pgc_loaded): the reader is streaming by then, as a D-pad seek
// always finds it, and the NAV pack leads its VOBU, so the seek's flush comes before
// the cell start's first picture is decoded -- one visible transition, not a flash of
// the cell start (§10a). Not at pgc_loaded itself: seek_jump is not gated by the
// reader's state and would pre-empt its post-load steps (S_CELL_LOAD, the angle scan).
// The first picture is the fallback trigger. Abandoned if another PGC loads first, a
// disc is mounted, a menu is what landed, or ~3 s pass.
//
// ★ RESTORE (save states step 3, docs/nav_engine.md §9). A LOAD writes the blob into the
// same buffer. When its transaction ends the blob is CHECKED -- fmt = snap_fmt, len =
// WORDS, every word arrived, the checksum -- and only then is restore_req raised; a
// refused blob never reaches the VM (the shelved save-state branch wrote the VM's
// registers as the words arrived, before its checksum, docs/save_states.md §5c). The VM
// reads the blob through rst_ra / rst_q (this buffer's read port, switched to it while a
// restore is pending) and pulses rst_done when it has jumped. A load or snapshot request
// while a restore is pending is refused: the VM may be mid-read.
//
// ★ M10K READ-AHEAD, as nav_trace: the buffer's read port runs free on raddr, set one
// strobe ahead, so strobes must be >= 2 clk_sys cycles apart (the HPS's are us apart).
//
// LIMITS
//   * A mount (dvd_vm `start`) aborts a running stream: snap_done never comes, busy
//     stays set. The host times out and asks again; a new request restarts the buffer.
//   * A request while the VM never comes to rest (a jump waiting on its verdict) waits
//     for the VM's own give-up timer (~0.62 s).
//============================================================================

module vm_snap #(
    parameter [15:0] CMD   = 16'h007D,   // free: Main 0x00-0x44, 0x61-63, 0xF0-F9; 0x7A/0x7B dvd_telem, 0x7C nav_trace
    parameter [15:0] MAGIC = 16'h5E03,
    parameter [7:0]  WORDS = 8'd96,      // = USNAP_WORDS (check_vm_snap_wiring.py pins it)
    parameter [8:0] SEEK_WD = 9'd300      // ~3 s, in ticks: give the landing up
) (
    input         clk,                   // clk_sys
    input         rst_n,                 // core reset only
    input         tick,                  // emu's 10 ms tick, one cycle

    // --- EXT_BUS side (from hps_io) -------------------------------------
    input         io_enable,
    input         io_strobe,
    input  [15:0] io_din,
    output        drive,
    output [15:0] dout,

    // --- dvd_vm ------------------------------------------------------------
    output reg    snap_req,              // pulse: take a snapshot at the next rest
    input         snap_we,
    input  [15:0] snap_d,
    input         snap_done,
    input  [15:0] snap_fmt,
    output reg    restore_req,           // pulse: a checked blob is in the buffer
    input   [6:0] rst_ra,
    output [15:0] rst_q,
    input         rst_done,

    // --- the position (nav_dsi, clk_sys; on pipe_rst_n) ------------------------
    input         pos_clr,               // load_flush: nav_dsi's fields go stale
    input         pos_commit,            // dsi_commit: a NAV pack was parsed
    input  [31:0] nv_pck_lbn,
    input  [31:0] first_ref_ea,          // dsi_1stref_ea: 0 = no picture in this VOBU
    input  [31:0] prev_video,
    input  [31:0] c_eltm,
    input  [15:0] vob_idn,
    input   [7:0] c_idn,
    input  [31:0] eltm,                  // the HUD clock (whole_eltm): PGC time at the front
    input  [31:0] vobu_sptm,             // nav_pci: the front VOBU's start PTS
    input  [32:0] stc,                   // av_stc: the displayed picture's PTS

    // --- the OSD's Save State rows (save states step 4) -------------------------
    input         ui_save,               // pulse: "Save to Slot" pressed
    input         ui_load,               // pulse: "Load Slot" pressed
    input   [2:0] ui_slot,               // the Slot row (0 = slot 1 .. 7 = slot 8)
    input         ui_auto,               // the Slot row's ninth value: the Autosave (ui_slot is 0)
    input         vm_en,                 // Disc Menus on: dvd_vm's enable

    // --- the landing's time seek (emu ORs it into the scrub seek) ---------------
    input         pgc_loaded,            // the reader loaded a PGC
    input         video_live,            // the display shows a decoded picture
    input         menu_active,           // the loaded PGC is a menu
    input         hl_armed_in,           // nav_pci: buttons are armed now (latched into the header at snap_done)
    input         mount,                 // start_streaming: a new disc
    output reg        rst_seek_pulse,
    output     [16:0] rst_seek_secs,
    output     [31:0] rst_seek_rbn,

    // --- the restored highlight (nav_pci) ----------------------------------------
    input         hli_arm,               // nav_pci: an HLI with buttons was promoted
    output reg    keep_sel               // the restored SPRM8 beats the HLI's forced select
);

    localparam [7:0] HDR = 8'd19;        // header words; the payload follows

    // ---- the buffer: one write port (the VM's snapshot, or the host's load -- never
    //      both: the VM writes only at rest, a load only lands while it is not
    //      restoring), one read port (the host's readout, or the VM's restore) ------
    (* ramstyle = "M10K, no_rw_check" *) reg [15:0] buf_m [0:127];
    integer     bi;
    initial for (bi = 0; bi < 128; bi = bi + 1) buf_m[bi] = 16'd0;
    reg  [6:0]  wa, raddr;
    reg  [15:0] q;
    reg         h_we;
    reg  [6:0]  h_wa;
    reg  [15:0] h_wd;
    reg         rbusy;                   // a restore is pending: the VM owns the read port
    // The position (header words 5..18) sits past the payload, at 96 + its word index: a
    // copy of the live values, taken when the snapshot completes (see "the position").
    reg         cp;                      // the copy is running
    reg  [4:0]  cp_w;                    // the header word it writes
    reg  [15:0] cp_d;
    wire        m_we = snap_we | h_we | cp;
    wire [6:0]  m_wa = snap_we ? wa : cp ? {2'b11, cp_w} : h_wa;
    wire [15:0] m_wd = snap_we ? snap_d : cp ? cp_d : h_wd;
    always @(posedge clk) begin
        if (m_we) buf_m[m_wa] <= m_wd;
        q <= buf_m[rbusy ? rst_ra : raddr];
    end
    assign rst_q = q;

    // ---- the snapshot's bookkeeping and its position ----------------------------
    reg         busy, req_l, fresh;
    reg         load_l;                  // this transaction carries a blob
    // A load is judged as its words arrive. The format, the length, the sum and the target were
    // staged in 96 flops, and the target copied again when the load was applied (until 2026-12-28).
    reg         h_fok, h_lok;            // the format / the length word is right
    reg  [15:0] h_acc;                   // the sum over the words less the one it carries: 0 = good
    reg  [15:0] l_tm;                    // the target, once the load is applied: 0xFFFF = none
    reg  [31:0] l_rbn;
    wire        h_take = !rbusy && !busy;    // a load may touch the buffer and the target
    reg         ld_new;                  // one has begun: the last landing's seek is off
    reg  [7:0]  h_cnt;
    reg  [2:0]  verdict;
    reg  [4:0]  rcount;
    reg  [15:0] seq;
    reg  [7:0]  len;
    reg  [1:0]  sv_n, ld_n;              // the OSD's presses
    reg  [2:0]  slot_l;                  // ...and the slot at the last one
    reg         auto_l;                  // ...and whether it was the Autosave (word 4 bit 3)
    reg         p_fresh, p_video, p_armed;

    // ---- the position ----------------------------------------------------------------
    // Fourteen cycles, one word each, right after snap_done; `busy` stays up until the last,
    // so a reader never sees half of one. It held 224 flops and their mux until 2026-12-26.
    // A 32-bit value is whole: its low half is latched as the high half is written. A NAV
    // pack that lands during the copy starts it again, so the words are one VOBU's.
    reg  [15:0] cp_lo;
    reg  [31:0] cp_src;
    always @* begin
        case (cp_w)
            5'd5, 5'd6:   cp_src = nv_pck_lbn;
            5'd7, 5'd8:   cp_src = prev_video;
            5'd9, 5'd10:  cp_src = c_eltm;
            5'd13, 5'd14: cp_src = eltm;
            5'd15, 5'd16: cp_src = vobu_sptm;
            default:      cp_src = stc[31:0];
        endcase
        case (cp_w)
            5'd11:   cp_d = vob_idn;
            5'd12:   cp_d = {8'd0, c_idn};
            5'd5, 5'd7, 5'd9, 5'd13, 5'd15, 5'd17:
                     cp_d = cp_src[31:16];
            default: cp_d = cp_lo;
        endcase
    end
    always @(posedge clk) cp_lo <= cp_src[15:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            snap_req <= 1'b0; busy <= 1'b0; wa <= 7'd0; seq <= 16'd0; len <= 8'd0;
            restore_req <= 1'b0; rbusy <= 1'b0; verdict <= 3'd0; rcount <= 5'd0;
            fresh <= 1'b0; p_fresh <= 1'b0; p_video <= 1'b0; p_armed <= 1'b0;
            cp <= 1'b0; cp_w <= 5'd5;
            sv_n <= 2'd0; ld_n <= 2'd0; slot_l <= 3'd0; auto_l <= 1'b0;
        end else begin
            if (ui_save) sv_n <= sv_n + 2'd1;
            if (ui_load) ld_n <= ld_n + 2'd1;
            if (ui_save | ui_load) begin slot_l <= ui_slot; auto_l <= ui_auto; end
            snap_req <= 1'b0;
            restore_req <= 1'b0;
            if (pos_clr)         fresh <= 1'b0;
            else if (pos_commit) fresh <= 1'b1;
            // the request fires when the transaction that carried it ends (never while
            // a restore is pending: the VM may be reading this buffer)
            if (!io_enable && req_l && !rbusy) begin
                snap_req <= 1'b1; busy <= 1'b1; wa <= 7'd0;
            end else if (snap_we && wa != 7'd127) wa <= wa + 7'd1;
            // a load is checked when its transaction ends; only a good one is applied
            if (!io_enable && load_l) begin
                if (rbusy || busy)              verdict <= 3'd6;   // a restore or snapshot pending
                else if (!vm_en)                verdict <= 3'd7;   // Disc Menus off: never taken
                else if (!h_fok)                verdict <= 3'd3;
                else if (!h_lok || h_cnt != WORDS) verdict <= 3'd4;
                else if (h_acc != 16'd0)        verdict <= 3'd5;
                else begin
                    verdict <= 3'd1; rbusy <= 1'b1; restore_req <= 1'b1;
                end
                if (!rbusy && !busy) len <= 8'd0;   // the buffer no longer holds a snapshot
            end
            if (rst_done && rbusy) begin
                rbusy <= 1'b0; verdict <= 3'd2; rcount <= rcount + 5'd1;
            end
            if (snap_done) begin
                len  <= {1'b0, wa};          // snap_done trails the last word by a cycle
                p_armed <= hl_armed_in;
                cp <= 1'b1; cp_w <= 5'd5;
            end else if (cp) begin
                if (cp_w == 5'd5) begin p_fresh <= fresh; p_video <= |first_ref_ea; end
                if (snap_req || mount) cp <= 1'b0;               // a new snapshot, or a new disc
                else if (pos_commit || pos_clr) cp_w <= 5'd5;    // the position moved: again
                else if (cp_w == 5'd18) begin
                    cp <= 1'b0; busy <= 1'b0; seq <= seq + 16'd1;
                end else cp_w <= cp_w + 5'd1;
            end
        end
    end

    assign rst_seek_secs = {1'b0, l_tm};     // the applied load's, stable until the next one
    assign rst_seek_rbn  = l_rbn;

    // ---- the landing's time seek (§10) ----------------------------------------------
    localparam [1:0] RS_IDLE = 2'd0, RS_LOAD = 2'd1, RS_LIVE = 2'd2;
    reg  [1:0]  rs;
    reg  [8:0]  rs_tmr;
    reg         live_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rs <= RS_IDLE; rs_tmr <= 9'd0; live_d <= 1'b0;
            rst_seek_pulse <= 1'b0;
        end else begin
            rst_seek_pulse <= 1'b0;
            live_d <= video_live;
            if (tick && rs != RS_IDLE) rs_tmr <= rs_tmr + 9'd1;
            if (mount || ld_new || (rs != RS_IDLE && rs_tmr == SEEK_WD))
                rs <= RS_IDLE;                         // a new disc, another load, or never landed
            else case (rs)
            RS_IDLE: if (rst_done && rbusy && l_tm != 16'hFFFF) begin
                         rs <= RS_LOAD; rs_tmr <= 9'd0;
                     end
            RS_LOAD: if (pgc_loaded) rs <= menu_active ? RS_IDLE : RS_LIVE;
            default: if (pgc_loaded) rs <= RS_IDLE;    // something else loaded first
                     else if (pos_commit || (video_live && !live_d)) begin
                         rst_seek_pulse <= 1'b1;         // the landing's first NAV pack
                         rs <= RS_IDLE;
                     end
            endcase
        end
    end

    // ---- the restored highlight -------------------------------------------------
    // A save on a menu stores the live selection in SPRM8 (dvd_vm's sprm8_eff), and the
    // restore writes it back; nav_pci re-seeds from it after the flush. But the landing
    // re-presents the menu's HLI to a fresh nav_pci, and an HLI authoring a forced select
    // (fosl) takes the highlight there, as on any entry: Mad Dog's route menu (VTS 12,
    // fosl 1) saved on button 2 loaded on button 1 (2026-10-30, maintainer's report).
    // keep_sel tells nav_pci the restored selection wins, for the landing's HLI only:
    // set as the restore issues its jump; held through the restore's own PGC load and
    // the landing's time seek (an HLI armed before that seek is not the landing's);
    // dropped by the first HLI armed after it, or by any later PGC load (something else
    // came first: every other entry keeps libdvdnav's forced select).
    reg own_pgc;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            keep_sel <= 1'b0; own_pgc <= 1'b0;
        end else if (mount) begin
            keep_sel <= 1'b0; own_pgc <= 1'b0;
        end else if (rst_done && rbusy) begin
            keep_sel <= 1'b1; own_pgc <= 1'b0;
        end else if (keep_sel) begin
            if (pgc_loaded) begin
                if (own_pgc) keep_sel <= 1'b0;   // a later PGC: not the landing's
                own_pgc <= 1'b1;
            end else if (hli_arm && own_pgc && rs == RS_IDLE)
                keep_sel <= 1'b0;                // the landing's HLI took it
        end
    end

    // ---- readout ---------------------------------------------------------------
    reg  [7:0]  bcnt;                    // strobes in this transaction, saturating: the word index
    reg         active;
    reg  [15:0] dout_r;
    reg  [7:0]  left;                    // payload words still to send
    // latched at the command. seq and len are read live: they only move while busy, and a
    // host that is told busy asks again.
    reg         busy_s;
    // 0 while a restore has the read port
    wire [15:0] pos_q = rbusy ? 16'd0 : q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0; dout_r <= 16'd0; left <= 8'd0; raddr <= 7'd0; busy_s <= 1'b0; req_l <= 1'b0;
            load_l <= 1'b0; h_we <= 1'b0; h_wa <= 7'd0; h_wd <= 16'd0;
            h_fok <= 1'b0; h_lok <= 1'b0; h_acc <= 16'd0; h_cnt <= 8'd0;
            l_tm <= 16'hFFFF; l_rbn <= 32'd0; ld_new <= 1'b0;
            bcnt <= 8'd0;
        end else if (!io_enable) begin
            active <= 1'b0; dout_r <= 16'd0; left <= 8'd0; req_l <= 1'b0;
            load_l <= 1'b0; h_we <= 1'b0; bcnt <= 8'd0; ld_new <= 1'b0;
        end else if (!io_strobe) begin
            h_we <= 1'b0; ld_new <= 1'b0;    // one write per strobe
        end else begin
            h_we <= 1'b0; ld_new <= 1'b0;
            if (bcnt != 8'hFF) bcnt <= bcnt + 8'd1;
            // a load's words: strobe 2 fmt, 3 len, 4 sum, then the blob (k = strobe - 5)
            if (active && load_l) begin
                case (bcnt)
                    8'd2: h_fok <= (io_din == snap_fmt);
                    8'd3: h_lok <= (io_din == {8'd0, WORDS});
                    8'd4: h_acc <= 16'd0 - io_din;
                    8'd5: begin if (h_take) l_tm <= io_din;         h_acc <= h_acc + io_din; end
                    8'd6: begin if (h_take) l_rbn[31:16] <= io_din; h_acc <= h_acc + io_din; end
                    8'd7: begin if (h_take) l_rbn[15:0]  <= io_din; h_acc <= h_acc + io_din; end
                    default:
                        if (bcnt >= 8'd8 && h_cnt < WORDS && !rbusy && !busy) begin
                            h_we  <= 1'b1;
                            h_wa  <= h_cnt[6:0];
                            h_wd  <= io_din;
                            h_acc <= h_acc + io_din;
                            h_cnt <= h_cnt + 8'd1;
                        end
                endcase
            end
            if (bcnt >= 8'd4 && bcnt < HDR - 8'd1) raddr <= {2'b11, bcnt[4:0] + 5'd1};   // read-ahead: the position
            if (bcnt == 8'd0) begin
                active <= (io_din == CMD);
                if (io_din == CMD) begin
                    busy_s <= busy;
                    left   <= busy ? 8'd0 : len;   // never stream a buffer being written
                    dout_r <= MAGIC;
                end
            end else if (active) begin
                case (bcnt)
                    8'd1: begin
                        dout_r <= seq; req_l <= io_din[0]; load_l <= io_din[1];
                        h_fok <= 1'b0; h_lok <= 1'b0; h_cnt <= 8'd0;
                        if (io_din[1] && h_take) begin l_tm <= 16'hFFFF; ld_new <= 1'b1; end
                    end
                    8'd2: dout_r <= {busy_s, vm_en, slot_l, ld_n, sv_n, len[6:0]};
                    8'd3: dout_r <= snap_fmt;
                    8'd4: dout_r <= {verdict, rcount, 4'd0, auto_l, p_armed, p_fresh, p_video};
                    8'd18: begin dout_r <= pos_q; raddr <= 7'd0; end   // read-ahead: the payload
                    8'd5, 8'd6, 8'd7, 8'd8, 8'd9, 8'd10, 8'd11, 8'd12, 8'd13, 8'd14, 8'd15,
                    8'd16, 8'd17: dout_r <= pos_q;
                    default:
                        if (left != 8'd0) begin
                            dout_r <= q;
                            left   <= left - 8'd1;
                            raddr  <= raddr + 7'd1;
                        end else dout_r <= 16'd0;
                endcase
            end
        end
    end

    assign drive = active;
    assign dout  = dout_r;

endmodule
