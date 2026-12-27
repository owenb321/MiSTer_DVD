`include "bench/dvd/reader_fw_mods.svh"   // the CPU box behind reader_fw.svh
// dvd_vm_tb.sv - unit test for dvd/dvd_vm.sv (the Phase-4 DVD-VM interpreter).
//
// PART 1 - fixture vectors: every case from tools/dvd_vm_ref.py selftest
//   (bench/dvd/test_vobs/vm_selftest_{cmds,expect}.txt, COMMITTED - synthetic,
//   regenerate with `python3 tools/dvd_vm_ref.py selftest --emit`). Each case
//   is loaded as a PRE block and run via pgc_loaded; final GPRM/SPRM state is
//   compared bit-exactly (incl. the rnd LFSR) and the terminating link is
//   checked against the ACTION the RTL must emit (replay/seek/jump/adv).
//
// PART 2 - scenario tests (the vm.c dispatch semantics):
//   [S1] boot: nav_ready rise -> FP jump; FP pre {SetGPRM, JumpTT 4} ->
//        TT jump with jump_ttn=4 and SPRM4=4 (the BBB boot shape).
//   [S2] menu key in a title -> VTSM Root jump + RSM saved; the menu's
//        0-cell root stub pre LinkPGCN 2 -> chained jump pgcn=2 (MiB shape).
//   [S3] menu key in the menu -> RSM resume jump back to the saved
//        {vts,pgcn,cell} AND the next pgc_loaded does NOT run pre commands
//        (skip_pre - a poisoned pre table proves it).
//   [S4] cell command LinkTopC -> vm_replay (the menu loop, no flush).
//   [S5] pgc end -> POST block runs; post JumpSS VMGM menu -> VMGM jump.
//   [S6] post falls through -> vm_adv (authored next_pgcn policy).
//   [S7] fallback chain: menu jump errors walk own-VTSM -> best_menu_vts
//        VTSM -> VMGM Title -> RSM resume.
//   [S8] SetSTN -> sprm_astn/sprm_spstn outputs (the emu track mux source).
//   [S9] button activate: SetGPRM g14 + LinkTailPGC (MiB Play shape) ->
//        POST block runs -> its JumpSS lands (g14 checked via the dispatch).
//   [S10] CallSS_VTSM stays in the current VTS (white-rabbit boot regression).
//   [S11] HL_BTNN durable latch: activate button 2, dispatch PRE reads
//         `g15 = HL_BTNN` after menu teardown -> must resolve button 2, not the
//         reset default (TP Star Wars / Atmosfear "always option 1" fix).
//   [S12] LinkTailPGC dispatch with the menu STILL armed: activate button 2,
//         btn_sel drifts to 1 (re-arm) -> the POST's `g0 = HL_BTNN` must still
//         resolve button 2 (sprm8_frozen fix; Atmosfear menu selection).
//   [S15] tail-drain Phase B provenance (vm_from_wait): 1 on a CELL-command
//         jump/seek and on a POST jump; 0 on button/PRE jumps and - the
//         stale-blk fix - on a Menu-key jump issued AFTER a prior CELL
//         dispatch left blk=BLK_CELL (the V_IDLE event arms force BLK_BTN).
//   [S16] RSM gated on came_via_menukey: the Menu key in a DISC-driven menu
//         (RSM filled by the disc's own CallSS) re-invokes Root instead of
//         resuming the stub (Cluedo intro -> "Please Wait" park); the user
//         Menu-from-a-title toggle still resumes.
//   [S17] key_title (B12 "Top Menu"): VMGM Title (entry 2) jump; from a title
//         saves RSM + sets came_via_menukey (Select resumes back); from a
//         disc-driven menu jumps WITHOUT touching RSM/toggle (the boot-stub
//         RSM must not be re-blessed).
//   [S18] key_return (B13 "Return"): GoUp = in-domain jump to the loaded
//         PGC's authored goup_pgcn (dvdnav_go_up); goup==0 = strict no-op.
//   [S27] key_chedge (audit item 7, a chapter skip at the TITLE's edge):
//         Next runs POST as a USER chain (immediate jump), a fall-through
//         follows next_pgcn, a chain with no jump is a strict no-op with
//         vm_adv masked; Prev jumps to prev_pgcn's LAST program (pgn 0xFF).
//         Arms V1-V8, mutated by bench/dvd/run_chap_edge.sh --red.
//   [S28] SPRM6 (TT_PGCN) / SPRM7 (PTTN) follow a title as it plays (libdvdnav
//         set_PGCN / set_PGN; docs/nav_engine.md 5a). a: a title load sets SPRM6,
//         its own PRE sees it; b: a menu load does not; c: the reader's part lands
//         in SPRM7; d: a part with the load waits out that PRE; e: a part outside a
//         title is ignored; f: a part of 0 (no PTT entry) is stored. The wrapper
//         arms are bench/dvd/run_vm_ab.sh --red W5-W7.
//
// Run: iverilog -g2012 -o /tmp/vmtb dvd/dvd_vm.sv bench/dvd/dvd_vm_tb.sv && vvp /tmp/vmtb

`include "bench/dvd/dvd_vm_peek.svh"   // the VM state in its data RAM
`timescale 1ns/1ps

module dvd_vm_tb;

    reg clk = 0;
    always #18.5 clk = ~clk;      // ~27 MHz

    reg rst_n  = 0;
    reg enable = 1;
    reg start  = 0;
    reg nav_ready = 0;
    reg [7:0] auto_vts = 8'd5;
    reg [7:0] best_menu_vts = 8'd2;

    reg        cmd_we = 0;
    reg [11:0] cmd_waddr = 0;
    reg [7:0]  cmd_wdata = 0;
    reg [7:0]  nr_pre = 0, nr_post = 0, nr_cell = 0;
    reg        pm_we = 0;
    reg [6:0]  pm_waddr = 0;
    reg [7:0]  pm_wdata = 0;
    reg [7:0]  nr_pgms = 0;

    reg        pgc_loaded = 0, pgc_error = 0;
    reg        vm_cell_cmd = 0;
    reg [7:0]  cell_cmd_nr = 0;
    reg        vm_pgc_end = 0;
    reg        menu_active = 0;
    reg [7:0]  cur_vts = 8'd5, cur_cell = 8'd0;
    reg [15:0] cur_pgcn = 16'd1;
    reg [7:0]  cell_count = 8'd3;
    reg [15:0] next_pgcn = 0, prev_pgcn = 0, goup_pgcn = 0;

    reg        key_menu = 0, key_title = 0, key_return = 0;
    reg        key_cmenu = 0;
    reg        key_chedge = 0, key_chedge_dir = 0;
    reg [63:0] btn_cmd = 0;
    reg        btn_cmd_valid = 0;
    reg [5:0]  btn_sel = 6'd1;
    reg        sel_moved = 1'b0;   // nav_pci user_move (S12c/S12d)
    reg        btns_armed = 0;

    wire        btn_force;
    wire [5:0]  btn_force_val;
    wire [5:0]  hl_btnn;       // SPRM8 button export (nav_pci re-seed), part 3 T6
    // Camera angle (SPRM3/AGLN) export + the user's write-back, part 3 T7.
    wire [7:0]  sprm_agln;
    wire        pre_done;
    reg         agl_set = 0;
    reg  [3:0]  agl_set_val = 4'd1;
    reg         ptt_upd = 0;              // SPRM7 from the reader (S28)
    reg  [10:0] ptt_val = 11'd0;
    integer     pre_done_n = 0;
    integer     t7_err0 = 0;
    always @(posedge clk) if (pre_done) pre_done_n = pre_done_n + 1;
    reg  [6:0]  cap_jttn;      // declared before the DUT: feeds res_ttn
    wire        jump_pulse;
    wire [1:0]  jump_domain;
    wire [7:0]  jump_vts, jump_cell, jump_pgn;
    wire [15:0] jump_pgcn;
    wire [3:0]  jump_entry;
    wire [6:0]  jump_ttn;
    wire        seek_pulse;
    wire [7:0]  seek_cell;
    wire        vm_replay, vm_adv;
    wire        vm_from_wait;             // Phase B natural-jump provenance
    wire        link_fail_w;              // S22: failed-menu-link popup pulse
    wire [7:0]  link_fail_pgcn_w;
    wire [7:0]  sprm_astn, sprm_spstn;
    wire [7:0]  dbg_state;

    // DVD-game entropy inputs. Existing vectors drive the fixed 0xACE1 seed
    // and no ticks/stir -> bit-exact with the pre-entropy behaviour. PART 3
    // exercises sec_tick / rnd_seed / entropy_stir.
    reg [15:0] rnd_seed  = 16'hACE1;
    reg        sec_tick  = 1'b0;
    reg        ent_stir  = 1'b0;
    reg [15:0] ent_val   = 16'd0;

    // Player parameters (feature/player-regs). The old constants by default, which the
    // golden fixture cases of part 1 were captured with; [S26] drives other values.
    reg [15:0] cfg14 = 16'h0100, cfg15 = 16'h7CFC, cfg20 = 16'h0001;

    `include "bench/dvd/reader_fw.svh"   // the player CPU: the VM (4m)

    dvd_vm dut (
        `VM_FW_PORTS
        .cfg_sprm14(cfg14), .cfg_sprm15(cfg15), .cfg_sprm20(cfg20),
        // new VM ports tied off (a floating input is X).
        .agl_set(agl_set), .agl_set_val(agl_set_val), .ast_set(1'b0), .ast_set_val(8'd0), .spst_set(1'b0), .spst_set_val(8'd0),
        .ptt_upd(ptt_upd), .ptt_val(ptt_val), .snap_req(1'b0), .restore_req(1'b0), .rst_q(16'd0),
        .sprm_agln(sprm_agln), .pre_done(pre_done),
        .clk(clk), .rst_n(rst_n), .enable(enable), .start(start), .cfg_lang(16'h656E),
        .rnd_seed(rnd_seed), .sec_tick(sec_tick),
        .entropy_stir(ent_stir), .entropy_val(ent_val),
        .nav_ready(nav_ready), .auto_vts(auto_vts),
        .best_menu_vts(best_menu_vts),
        .res_ttn(cap_jttn),   // "resolved" ttn = the requested one (tb model)
        .cmd_we(cmd_we), .cmd_waddr(cmd_waddr), .cmd_wdata(cmd_wdata),
        .nr_pre(nr_pre), .nr_post(nr_post), .nr_cell(nr_cell),
        .pm_we(pm_we), .pm_waddr(pm_waddr), .pm_wdata(pm_wdata),
        .nr_pgms(nr_pgms),
        .pgc_loaded(pgc_loaded), .pgc_error(pgc_error),
        .vm_cell_cmd(vm_cell_cmd), .cell_cmd_nr(cell_cmd_nr),
        .vm_pgc_end(vm_pgc_end), .menu_active(menu_active),
        .cur_vts(cur_vts), .cur_pgcn(cur_pgcn), .cur_cell(cur_cell),
        .cell_count(cell_count),
        .next_pgcn(next_pgcn), .prev_pgcn(prev_pgcn), .goup_pgcn(goup_pgcn),
        .key_menu(key_menu), .key_title(key_title), .key_return(key_return), .key_cmenu(key_cmenu),
        .key_chedge(key_chedge), .key_chedge_dir(key_chedge_dir),
        .btn_cmd(btn_cmd), .btn_cmd_valid(btn_cmd_valid),
        .btn_sel(btn_sel), .btns_armed(btns_armed), .sel_moved(sel_moved),
        .btn_force(btn_force), .btn_force_val(btn_force_val),
        .hl_btnn(hl_btnn),
        .jump_pulse(jump_pulse), .jump_domain(jump_domain),
        .jump_vts(jump_vts), .jump_pgcn(jump_pgcn), .jump_entry(jump_entry),
        .jump_ttn(jump_ttn), .jump_pgn(jump_pgn), .jump_cell(jump_cell),
        .seek_pulse(seek_pulse), .seek_cell(seek_cell),
        .vm_replay(vm_replay), .vm_adv(vm_adv), .wait_hold(1'b0),
        .vm_from_wait(vm_from_wait),
        .sprm_astn(sprm_astn), .sprm_spstn(sprm_spstn),
        .dbg_state(dbg_state),
        .link_fail(link_fail_w), .link_fail_pgcn(link_fail_pgcn_w)
    );

    integer errors = 0;
    integer n_cases = 0;

    // ---- action capture (latched between clear_actions() calls) ----------
    reg        saw_jump, saw_seek, saw_replay, saw_adv, saw_btnf;
    reg        saw_linkfail;
    reg [7:0]  cap_lfpgcn;
    reg [1:0]  cap_jdom;
    reg [7:0]  cap_jvts, cap_jcell, cap_jpgn;
    reg [15:0] cap_jpgcn;
    reg [3:0]  cap_jentry;
    reg [7:0]  cap_scell;
    reg [5:0]  cap_btnf;
    reg        cap_natural, cap_snat;   // vm_from_wait sampled on the pulse cycle
    always @(posedge clk) begin
        if (jump_pulse) begin
            saw_jump  <= 1'b1;
            cap_jdom  <= jump_domain;  cap_jvts  <= jump_vts;
            cap_jpgcn <= jump_pgcn;    cap_jentry<= jump_entry;
            cap_jttn  <= jump_ttn;     cap_jpgn  <= jump_pgn;
            cap_jcell <= jump_cell;
            cap_natural <= vm_from_wait;
        end
        if (seek_pulse) begin
            saw_seek <= 1'b1; cap_scell <= seek_cell;
            cap_snat <= vm_from_wait;
        end
        if (vm_replay)  saw_replay <= 1'b1;
        if (vm_adv)     saw_adv    <= 1'b1;
        if (btn_force)  begin saw_btnf <= 1'b1; cap_btnf <= btn_force_val; end
        if (link_fail_w) begin saw_linkfail <= 1'b1; cap_lfpgcn <= link_fail_pgcn_w; end
    end

    task clear_actions;
    begin
        @(negedge clk);
        saw_jump = 0; saw_seek = 0; saw_replay = 0; saw_adv = 0; saw_btnf = 0;
        saw_linkfail = 0; cap_lfpgcn = 0;
        cap_jdom = 0; cap_jvts = 0; cap_jpgcn = 0; cap_jcell = 0; cap_jpgn = 0;
        cap_jentry = 0; cap_jttn = 0; cap_scell = 0; cap_btnf = 0;
        cap_natural = 1'bx; cap_snat = 1'bx;
    end
    endtask

    task fail(input [511:0] msg);
    begin
        $display("FAIL: %0s", msg);
        errors = errors + 1;
    end
    endtask

    // ---- helpers ----------------------------------------------------------
    // write one 8-byte command into the cmd BRAM at command index idx
    task wr_cmd(input [7:0] idx, input [63:0] c);
        integer b;
    begin
        for (b = 0; b < 8; b = b + 1) begin
            @(negedge clk);
            cmd_we    = 1;
            cmd_waddr = {idx, 3'b000} + b[10:0];
            cmd_wdata = c[63 - b*8 -: 8];
        end
        @(negedge clk);
        cmd_we = 0;
    end
    endtask

    // write one program-map entry (pm[idx] = 1-based entry cell of program idx+1)
    task wr_pm(input [6:0] idx, input [7:0] v);
    begin
        @(negedge clk); pm_we = 1; pm_waddr = idx; pm_wdata = v;
        @(negedge clk); pm_we = 0;
    end
    endtask

    task pulse_loaded;
    begin
        @(negedge clk); pgc_loaded = 1;
        @(negedge clk); pgc_loaded = 0;
    end
    endtask

    task pulse_error;
    begin
        @(negedge clk); pgc_error = 1;
        @(negedge clk); pgc_error = 0;
    end
    endtask

    // any event latched but not yet consumed = the VM is still busy
    wire vm_pending = dut.vw_want;   // an event waits, or the firmware is running

    // wait for the VM to return to V_IDLE with nothing pending
    task wait_idle;
        integer t;
    begin
        repeat (4) @(negedge clk);   // let a just-pulsed event get latched
        t = 0;
        // dbg_state[3:0] = state; V_IDLE = 0, V_WAIT = 10
        while ((dbg_state[3:0] != 4'd0 || vm_pending) && t < 200000) begin
            @(negedge clk);
            t = t + 1;
        end
        if (t >= 200000) fail("wait_idle timeout");
        repeat (64) @(negedge clk);  // the handler's last RAM stores
    end
    endtask

    // wait until the VM is either settled idle or parked in V_WAIT (jump out)
    task wait_settled;
        integer t;
    begin
        repeat (4) @(negedge clk);
        t = 0;
        while (((dbg_state[3:0] != 4'd0 && dbg_state[3:0] != 4'd10) ||
                vm_pending) && t < 200000) begin
            @(negedge clk);
            t = t + 1;
        end
        if (t >= 200000) fail("wait_settled timeout");
        repeat (64) @(negedge clk);  // the handler's last RAM stores
    end
    endtask

    // reset the whole VM between fixture cases (fresh registers)
    task vm_restart;
    begin
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        // The GPRMs are a RAM (2026-09-26): a mount clears them with a 16-cycle
        // walk, so a GPRM poked before it finishes is overwritten. Wait for the
        // VM to say it is done rather than counting its cycles.
        wait (!dut.clr_busy);
        repeat (2) @(negedge clk);
    end
    endtask

    // ========================================================================
    // PART 1: fixture vectors
    // ========================================================================
    integer fh_c, fh_e, rc;
    reg [8*32-1:0]  cname, ename;
    integer         cn;
    reg [15:0]      g9init;
    reg [63:0]      cmds [0:7];
    reg [15:0]      e_g3, e_g4, e_g5, e_g9, e_s1, e_s2, e_s8;
    reg [8*24-1:0]  e_link;
    integer         e_d1, e_d2, e_d3;
    integer         ci;
    reg [1023:0]    line_c;

    task run_fixture_case;
        integer i;
    begin
        n_cases = n_cases + 1;
        vm_restart;
        // preload g9 (the only setup the selftest uses)
        `VM_GPRM(dut, 9) = g9init;
        // load as a PRE block
        for (i = 0; i < cn; i = i + 1) wr_cmd(i[7:0], cmds[i]);
        nr_pre = cn[7:0]; nr_post = 0; nr_cell = 0;
        cell_count = 8'd3;           // nonzero: pre fall-through = play
        clear_actions;
        pulse_loaded;
        wait_settled;

        // register state must match the golden model bit-exactly
        if (`VM_GPRM(dut, 3) !== e_g3) begin fail(cname); $display("  g3=%04x exp %04x", `VM_GPRM(dut, 3), e_g3); end
        if (`VM_GPRM(dut, 4) !== e_g4) begin fail(cname); $display("  g4=%04x exp %04x", `VM_GPRM(dut, 4), e_g4); end
        if (`VM_GPRM(dut, 5) !== e_g5) begin fail(cname); $display("  g5=%04x exp %04x", `VM_GPRM(dut, 5), e_g5); end
        if (`VM_GPRM(dut, 9) !== e_g9) begin fail(cname); $display("  g9=%04x exp %04x", `VM_GPRM(dut, 9), e_g9); end
        if ({8'd0, sprm_astn}  !== e_s1) begin fail(cname); $display("  sprm1=%02x exp %04x", sprm_astn, e_s1); end
        if ({8'd0, sprm_spstn} !== e_s2) begin fail(cname); $display("  sprm2=%02x exp %04x", sprm_spstn, e_s2); end
        // sprm8: the golden fixture is eval-level (no dispatch), but the RTL
        // dispatch applies a link's button field to SPRM8 - skip the check
        // when the expected link carries a button.
        if (!(e_link == "LinkTopC" && e_d1 != 0) &&
            dut.sprm8 !== e_s8) begin fail(cname); $display("  sprm8=%04x exp %04x", dut.sprm8, e_s8); end

        // terminating link -> expected RTL action
        if (e_link == "None") begin
            if (saw_jump || saw_seek || saw_replay)
                begin fail(cname); $display("  unexpected action (link=None)"); end
        end else if (e_link == "LinkTopC") begin
            if (!saw_replay) begin fail(cname); $display("  expected vm_replay"); end
            if (e_d1 != 0 && (!saw_btnf || cap_btnf != e_d1[5:0]))
                begin fail(cname); $display("  expected btn_force %0d", e_d1); end
        end else if (e_link == "LinkTailPGC") begin
            // fixture blocks have nr_post=0 -> authored policy = vm_adv
            if (!saw_adv) begin fail(cname); $display("  expected vm_adv (TailPGC, no post)"); end
        end else if (e_link == "LinkPGCN") begin
            if (!saw_jump || cap_jpgcn != e_d1[15:0])
                begin fail(cname); $display("  expected jump pgcn=%0d got %0d (saw=%0d)", e_d1, cap_jpgcn, saw_jump); end
        end else if (e_link == "JumpTT") begin
            if (!saw_jump || cap_jdom != 2'd3 || {25'd0, cap_jttn} != e_d1)
                begin fail(cname); $display("  expected TT jump ttn=%0d", e_d1); end
            if (`VM_SPRM(dut, 4) != e_d1[15:0]) begin fail(cname); $display("  SPRM4 != ttn"); end
        end else if (e_link == "JumpSS_VTSM") begin
            if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != e_d1[7:0] ||
                cap_jentry != e_d3[3:0])
                begin fail(cname); $display("  expected VTSM jump vts=%0d menu=%0d", e_d1, e_d3); end
            if (`VM_SPRM(dut, 5) != e_d2[15:0]) begin fail(cname); $display("  SPRM5 != title"); end
        end else if (e_link == "CallSS_VTSM") begin
            if (!saw_jump || cap_jdom != 2'd2 || cap_jentry != e_d1[3:0])
                begin fail(cname); $display("  expected CallSS VTSM menu=%0d", e_d1); end
            // rsm_cell field d2 (1-based) -> saved cell d2-1
            if (e_d2 != 0 && `VM_RSM_CELL(dut) != (e_d2[7:0] - 8'd1))
                begin fail(cname); $display("  rsm_cell=%0d exp %0d", `VM_RSM_CELL(dut), e_d2-1); end
        end else begin
            $display("NOTE: no action mapping for link %0s (case %0s) - state-only check", e_link, cname);
        end
        // release a V_WAIT (the fixture jumps get answered so the next case
        // starts clean; skip pre: nr_pre=0)
        if (dbg_state[3:0] == 4'd10) begin
            nr_pre = 0;
            pulse_loaded;
            wait_idle;
        end
        nr_pre = 0;
    end
    endtask

    task part1;
        integer i;
        reg [63:0] cw;
        reg [1023:0] hexs;
        integer nb;
    begin
        fh_c = $fopen("bench/dvd/test_vobs/vm_selftest_cmds.txt", "r");
        fh_e = $fopen("bench/dvd/test_vobs/vm_selftest_expect.txt", "r");
        if (fh_c == 0 || fh_e == 0) begin
            $display("NOTE: vm_selftest fixtures missing - regenerate with");
            $display("      python3 tools/dvd_vm_ref.py selftest --emit");
            fail("fixtures missing");
        end else begin
            while (!$feof(fh_c)) begin
                rc = $fscanf(fh_c, "%s %d %h", cname, cn, g9init);
                if (rc == 3) begin
                    for (i = 0; i < cn; i = i + 1) begin
                        rc = $fscanf(fh_c, "%s", hexs);
                        cw = 64'd0;
                        for (nb = 0; nb < 16; nb = nb + 1)
                            cw = (cw << 4) | hex_nib(hexs[8*(16-nb)-1 -: 8]);
                        cmds[i] = cw;
                    end
                    rc = $fscanf(fh_e, "%s %h %h %h %h %h %h %h %s %d %d %d",
                                 ename, e_g3, e_g4, e_g5, e_g9, e_s1, e_s2,
                                 e_s8, e_link, e_d1, e_d2, e_d3);
                    if (rc != 12) begin
                        fail("expect-file parse");
                    end else if (cname != ename) begin
                        fail("fixture name mismatch");
                    end else begin
                        run_fixture_case;
                    end
                end
            end
            $fclose(fh_c);
            $fclose(fh_e);
        end
    end
    endtask

    function [3:0] hex_nib(input [7:0] ch);
        if (ch >= "0" && ch <= "9")      hex_nib = ch - "0";
        else if (ch >= "a" && ch <= "f") hex_nib = ch - "a" + 10;
        else if (ch >= "A" && ch <= "F") hex_nib = ch - "A" + 10;
        else                             hex_nib = 4'd0;
    endfunction

    // ========================================================================
    // PART 2: scenario tests
    // ========================================================================
    task part2;
    begin
        // ---------------- [S1] BOOT: FP -> JumpTT 4 -------------------------
        vm_restart;
        clear_actions;
        @(negedge clk); nav_ready = 1;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd0)
            fail("S1: expected FP jump on nav_ready");
        // reader answers: FP PGC with pre = {g14 = 0x3500; JumpTT 4}
        wr_cmd(0, 64'h71_00_0E_35_00_00_00_00);  // hmm: type3 mov g14? see below
        // type 3 mov: 71 00 00 0E 35 00 00 00 = g[14] = 0x3500
        wr_cmd(0, 64'h7100000E35000000);
        wr_cmd(1, 64'h3002000000040000);         // JumpTT 4
        nr_pre = 2; nr_post = 0; nr_cell = 0;
        cell_count = 0;                          // FP: no cells
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jttn != 7'd4)
            fail("S2: expected TT jump ttn=4 from FP pre");
        if (`VM_GPRM(dut, 14) !== 16'h3500) fail("S1: g14 != 0x3500");
        if (`VM_SPRM(dut, 4) !== 16'd4) fail("S1: SPRM4 != 4");
        // reader answers: the title loaded (no pre), 3 cells
        nr_pre = 0; cell_count = 8'd3;
        cur_vts = 8'd4; cur_pgcn = 8'd1; cur_cell = 8'd0;
        pulse_loaded;
        wait_idle;
        $display("S1 boot chain PASS");

        // ---------------- [S2] MENU KEY in a title --------------------------
        // This is the FIRST menu invocation of the mount (no menu-domain PGC has
        // loaded yet), so the BOOT-CHAIN MENU SHORTCUT applies: the target is
        // best_menu_vts (2), NOT the playing title's own VTS (4). See the
        // FB_BOOTM note in dvd_vm.sv. RSM still records the playing title.
        menu_active = 0;
        cur_vts = 8'd4; cur_pgcn = 8'd1; cur_cell = 8'd2;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != best_menu_vts ||
            cap_jentry != 4'd3)
            fail("S2: expected boot-shortcut VTSM Root jump to best_menu_vts");
        if (`VM_FB(dut) !== 3'd7) fail("S2: expected fb = FB_BOOTM");
        if (`VM_RSM_VTS(dut) !== 8'd4 || `VM_RSM_CELL(dut) !== 8'd2)
            fail("S2: RSM not saved");
        // reader answers: 0-cell root stub, pre = LinkPGCN 2
        wr_cmd(0, 64'h2004000000000002);         // LinkPGCN 2
        nr_pre = 1; cell_count = 0;
        menu_active = 1;
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd2 || cap_jdom != 2'd2)
            fail("S2: expected chained LinkPGCN 2 jump");
        // reader answers: the real menu PGC (2 cells, no pre)
        nr_pre = 0; cell_count = 8'd2;
        cur_pgcn = 8'd2; cur_cell = 8'd0;
        pulse_loaded;
        wait_idle;
        $display("S2 menu-key chain PASS");

        // ---------------- [S3] MENU KEY in the menu -> RSM ------------------
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jvts != 8'd4 ||
            cap_jpgcn != 8'd1 || cap_jcell != 8'd2)
            fail("S3: expected RSM resume jump to vts4/pgcn1/cell2");
        // POISONED pre table: if skip_pre fails this would jump to PGC 99
        wr_cmd(0, 64'h2004000000000063);         // LinkPGCN 99
        nr_pre = 1; cell_count = 8'd3;
        menu_active = 0;
        cur_vts = 8'd4; cur_pgcn = 8'd1; cur_cell = 8'd2;
        clear_actions;
        pulse_loaded;
        wait_idle;
        if (saw_jump) fail("S3: resume ran PRE commands (skip_pre broken)");
        $display("S3 RSM resume (pre skipped) PASS");

        // ---------------- [S4] cell command LinkTopC -> vm_replay -----------
        // cell cmds live after pre+post: nr_pre=0, nr_post=0, cell cmd 1 @0
        wr_cmd(0, 64'h2001000000000001);         // LinkTopC (button 0)
        nr_pre = 0; nr_post = 0; nr_cell = 1;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_replay) fail("S4: expected vm_replay from LinkTopC cell cmd");
        if (saw_seek || saw_jump) fail("S4: unexpected seek/jump");
        $display("S4 cell-cmd replay PASS");

        // ---------------- [S4b] MiB root-menu loop: LinkTopPG / LinkPGN -----
        // The MiB root menu (VTSM PGCN 5, program map [1..6]) loops its montage:
        // cell 1's cell-cmd = LinkPGN 3 (-> seek to program 3 = cell 2), cell 2's
        // cell-cmd = LinkTopPG (-> restart the CURRENT program = replay cell 2).
        // Both resolve through the program-map walk (V_PGSCAN/V_PMRD), which S4's
        // LinkTopC does NOT exercise. nr_pgms=6 (> the current program) is what
        // triggers the V_PGSCAN off-by-one bug: pmem_q is a registered read, so
        // pg_hit used to compare pm[pg_i-1] and over-counted cur_pg, making
        // LinkTopPG SEEK to cell 3 instead of replaying cell 2 (MiB montage ->
        // parks on the still -> black). Must be vm_replay. (With the pre-fix code
        // and nr_pgms<=current-program the stale value happened to be correct, so
        // this MUST use nr_pgms>cur-program to catch the regression.)
        wr_pm(0, 8'd1); wr_pm(1, 8'd2); wr_pm(2, 8'd3);
        wr_pm(3, 8'd4); wr_pm(4, 8'd5); wr_pm(5, 8'd6);   // pm[p] = cell p (1-based)
        nr_pgms = 8'd6;
        // LinkTopPG at cell 2 (= program 3's first cell) -> vm_replay
        wr_cmd(0, 64'h2001000000000005);         // LinkTopPG
        nr_pre = 0; nr_post = 0; nr_cell = 1; cur_cell = 8'd2; cell_count = 8'd8;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_replay) fail("S4b: LinkTopPG@cell2 expected vm_replay (loop)");
        if (saw_seek || saw_jump) fail("S4b: LinkTopPG unexpected seek/jump");
        // LinkPGN 3 at cell 1 -> seek to program 3's first cell (cell 2)
        wr_cmd(0, 64'h2006000000000003);         // LinkPGN 3
        nr_pre = 0; nr_post = 0; nr_cell = 1; cur_cell = 8'd1; cell_count = 8'd8;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_seek || cap_scell != 8'd2) fail("S4b: LinkPGN 3@cell1 expected seek to cell 2");
        if (saw_replay || saw_jump) fail("S4b: LinkPGN 3 unexpected replay/jump");
        nr_pgms = 8'd0;                          // restore for later cases
        $display("S4b MiB montage loop (LinkTopPG replay / LinkPGN seek) PASS");

        // ---------------- [S5] pgc end -> POST JumpSS VMGM menu -------------
        wr_cmd(0, 64'h7100000411110000);         // pre[0] g4=0x1111 (not run)
        wr_cmd(1, 64'h30060000000C0000);
        // ^ type1 jump op6 dom=? bits23:22: byte5=0x0C ->'b00001100: bits23:22=11?
        // byte5 bits are ins[23:16]=0x0C -> ins[23:22]=2'b00 -> FP. Want VMGM
        // menu (dom=1, menu=2): ins[23:22]=01, ins[19:16]=2 -> byte5=0x42.
        wr_cmd(1, 64'h3006000000420000);         // JumpSS VMGM (menu 2)
        nr_pre = 1; nr_post = 1; nr_cell = 0;
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;
        @(negedge clk); vm_pgc_end = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jentry != 4'd2)
            fail("S5: expected VMGM menu-2 jump from POST");
        if (`VM_GPRM(dut, 4) === 16'h1111) fail("S5: PRE ran instead of POST");
        nr_pre = 0; cell_count = 8'd2;
        pulse_loaded;
        wait_idle;
        $display("S5 post-command jump PASS");

        // ---------------- [S6] post falls through -> vm_adv -----------------
        wr_cmd(0, 64'h7100000400010000);         // post[0]: g4 = 1 (no link)
        nr_pre = 0; nr_post = 1; nr_cell = 0;
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;
        @(negedge clk); vm_pgc_end = 0;
        wait_idle;
        if (!saw_adv) fail("S6: expected vm_adv on post fall-through");
        if (saw_jump) fail("S6: unexpected jump");
        if (`VM_GPRM(dut, 4) !== 16'd1) fail("S6: post did not execute");
        $display("S6 post fall-through PASS");

        // ---------------- [S7] fallback chain -------------------------------
        // S5 left vm_dom = VMGM. Use the Menu key to get back to the title domain
        // first (also re-checks resume from VMGM). NB the Menu key's resume arm is
        // gated on came_via_menukey (the toggle is covered by S2/S3; TP-Star-Wars
        // "no toggle -> re-invoke Root" is S13) -- force the toggle flag here so the
        // resume goes through. (This step used the retired key_resume until
        // 2026-09-17; it is a bench CONVENIENCE, not a claim, and ev_menu case (a)
        // performs the identical LinkRSM.)
        `VM_CVM(dut) = 1'b1;
        menu_active = 0;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3)
            fail("S7-pre: expected resume-to-title from the VMGM domain");
        nr_pre = 0; cell_count = 8'd8;
        pulse_loaded;
        wait_idle;
        // now press Menu from the title (fresh resume point)
        cur_vts = 8'd7; cur_pgcn = 8'd3; cur_cell = 8'd5;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != 8'd7)
            fail("S7: expected own-VTSM jump");
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != best_menu_vts ||
            cap_jentry != 4'd3)
            fail("S7: expected best_menu_vts VTSM fallback");
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jentry != 4'd2)
            fail("S7: expected VMGM Title fallback");
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jvts != 8'd7 ||
            cap_jpgcn != 8'd3 || cap_jcell != 8'd5)
            fail("S7: expected RSM resume fallback");
        nr_pre = 0; cell_count = 8'd8;
        pulse_loaded;
        wait_idle;
        $display("S7 fallback chain PASS");

        // ---------------- [S8] SetSTN -> stream-select outputs --------------
        wr_cmd(0, 64'h51000083C1810000);         // SetSTN a=3 sp=0x41 ang=1
        nr_pre = 1; nr_post = 0; nr_cell = 0;
        cell_count = 8'd3;
        clear_actions;
        pulse_loaded;
        wait_idle;
        if (sprm_astn !== 8'd3)    fail("S8: sprm_astn != 3");
        if (sprm_spstn !== 8'h41)  fail("S8: sprm_spstn != 0x41");
        $display("S8 SetSTN PASS");

        // ---------------- [S9] button: SetGPRM + LinkTailPGC (MiB Play) -----
        // post block dispatches on g14: if (g14 == 0xABCD) JumpSS VMGM pgc 1
        // button: type 4 set: g14 = 0xABCD ALWAYS, if (g14==0xABCD) LinkTailPGC
        // build: byte0 = 100 1 0001 = 0x91 (type4, imm, mov)
        //        byte1 = 1 010 1110 = 0xAE (cmp-imm, op2 ==, reg=14)
        //        bytes2-3 = set imm 0xABCD; bytes4-5 = cmp imm 0xABCD
        //        byte6 = btn 0; byte7 = 0x0D LinkTailPGC
        menu_active = 1;
        wr_cmd(0, 64'h7100000400020000);         // post[0]: g4 = 2 (marker)
        // post[1]: if (g14 == 0xABCD) JumpSS VMGM pgc 1:
        //   type1 jump: byte0=0x30|imm? jumps need bit60=1 -> 0x30. compare
        //   if_v2 compares regs; simpler: unconditional JumpSS VMGM pgc 1.
        wr_cmd(1, 64'h30060000_01_C0_0000 | 64'h0);
        // JumpSS VMGM pgc: op6, ins[23:22]=3 -> byte5[7:6]=11, pgc@ins[46:32]
        //   byte3..4 = pgc (15b): pgc 1 -> byte4=0x01; byte5=0xC0
        wr_cmd(1, 64'h3006000001C00000);
        nr_pre = 0; nr_post = 2; nr_cell = 0;
        clear_actions;
        @(negedge clk);
        btn_cmd = 64'h91AEABCDABCD000D;          // g14=0xABCD, LinkTailPGC
        btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (`VM_GPRM(dut, 14) !== 16'hABCD) fail("S9: button set g14 failed");
        if (`VM_GPRM(dut, 4)  !== 16'd2)    fail("S9: TailPGC did not run POST");
        if (!saw_jump || cap_jdom != 2'd1 || cap_jpgcn != 8'd1)
            fail("S9: expected VMGM pgc-1 jump from POST after TailPGC");
        nr_pre = 0; nr_post = 0; cell_count = 8'd2;
        pulse_loaded;
        wait_idle;
        $display("S9 button TailPGC dispatch PASS");

        // ---------------- [S10] CallSS_VTSM stays in the current VTS --------
        // Matrix "Follow the White Rabbit" BOOT regression. The bumper title's
        // POST runs `CallSS VTSM (menu=3, rsm_cell=1)`. The shared JumpSS/CallSS
        // VTSM handler used to apply JumpSS_VTSM's field layout to CallSS too,
        // reading the rsm_cell byte (ins[31:24]=1) as a TARGET VTS -> jump to
        // VTS 1, whose VTSM Root is a command stub that trampolines JumpSS VMGM
        // PGC19 -> JumpTT 6 -> the rabbit branch PGCN 6, so the rabbit played
        // the whole movie. Correct (libdvdnav): CallSS_VTSM has NO vts field ->
        // STAY in the current VTS (2) and open menu 3. This asserts cap_jvts,
        // which the fixture CallSS_VTSM check never covered (how the bug slipped).
        vm_restart;
        clear_actions;
        @(negedge clk); nav_ready = 1;
        wait_settled;                              // FP jump (DOM_FP)
        wr_cmd(0, 64'h3002000000020000);           // FP pre: JumpTT 2 (bumper title)
        nr_pre = 1; nr_post = 0; nr_cell = 0; cell_count = 0;
        clear_actions; pulse_loaded; wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jttn != 7'd2)
            fail("S10: expected FP JumpTT 2");
        // reader answers: bumper loaded in VTS 2, 1 cell, POST = CallSS VTSM
        wr_cmd(0, 64'h3008000001830000);           // POST[0]: CallSS VTSM menu=3, rsm_cell=1
        nr_pre = 0; nr_post = 1; nr_cell = 0; cell_count = 8'd1;
        cur_vts = 8'd2; cur_pgcn = 8'd2; cur_cell = 8'd0;
        pulse_loaded; wait_idle;                   // bumper plays out
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;            // bumper end -> run POST
        @(negedge clk); vm_pgc_end = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jentry != 4'd3)
            fail("S10: CallSS_VTSM expected VTSM menu-3 jump");
        if (cap_jvts != 8'd2) begin
            fail("S10: CallSS_VTSM must STAY in VTS 2 (rsm_cell mis-read as VTS)");
            $display("      cap_jvts=%0d expected 2", cap_jvts);
        end
        if (`VM_RSM_VTS(dut) !== 8'd2)
            fail("S10: CallSS_VTSM resume (vts=2) not saved");
        $display("S10 CallSS_VTSM stay-in-VTS (white-rabbit boot) PASS");

        // ---------------- [S11] HL_BTNN durable latch across menu teardown ---
        // Trivial Pursuit Star Wars / Atmosfear game-menu shape: every button
        // carries the SAME link (here LinkPGCN 2) - the SELECTION is read by the
        // TARGET PGC's PRE via `g[15] = HL_BTNN; if (g[15]==0x400) ...`. That PRE
        // runs AFTER the menu tears down (btns_armed low), so SPRM8 must have been
        // DURABLY latched at activation; otherwise it reads the reset default
        // 0x0400 (button 1) and every selection collapses to option 1 (the HW
        // symptom). Real encodings extracted from TP_SW VTS_01 PGCN2.
        vm_restart;                                // sprm8 = reset default 0x0400
        menu_active = 1;
        // activate BUTTON 2 while armed; its command jumps to the dispatch PGC.
        btns_armed = 1; btn_sel = 6'd2;
        clear_actions;
        @(negedge clk);
        btn_cmd = 64'h2004000000000002;            // LinkPGCN 2 (btn field 0)
        btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        btns_armed = 0;                            // menu tears down before the PRE
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd2)
            fail("S11: button LinkPGCN 2 dispatch jump");
        if (dut.sprm8 !== 16'h0800)
            fail("S11: HL_BTNN (SPRM8) not latched to activated button 2 (0x0800)");
        // reader answers with the dispatch PGC: PRE reads HL_BTNN and branches.
        wr_cmd(0, 64'h6100000f00880000);           // pre[0]: g[15] = HL_BTNN
        wr_cmd(1, 64'h20a4000f04000014);           // pre[1]: if (g15==0x400) LinkPGCN 20 (btn1)
        wr_cmd(2, 64'h20a4000f08000015);           // pre[2]: if (g15==0x800) LinkPGCN 21 (btn2)
        nr_pre = 3; nr_post = 0; nr_cell = 0; cur_pgcn = 8'd2; cell_count = 8'd6;
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (`VM_GPRM(dut, 15) !== 16'h0800)
            fail("S11: g15 = HL_BTNN read the wrong button after teardown");
        if (!saw_jump || cap_jpgcn != 8'd21)
            fail("S11: dispatch collapsed to button-1 default (LinkPGCN 20) not 2 (21)");
        $display("S11 HL_BTNN durable latch (TP_SW/Atmosfear always-first fix) PASS");

        // ---------------- [S12] Atmosfear LinkTailPGC dispatch (menu ARMED) --
        // Atmosfear's menu buttons are all LinkTailPGC -> the SAME PGC's POST
        // reads HL_BTNN and dispatches per button. Unlike S11 (LinkPGCN tears
        // the menu down so the dispatch reads the LATCHED sprm8), LinkTailPGC
        // runs the POST while the menu is STILL armed. HW: highlight moves but
        // every option -> the SAME clip, because the live btn_sel shadow (which
        // drifts after activation on a menu re-arm) wins over the latch. The
        // sprm8_frozen fix makes the dispatch read the ACTIVATED button. Real
        // Atmosfear VTSM PGC7 POST encodings.
        vm_restart;
        menu_active = 1;
        wr_cmd(0, 64'h7100000300000000);   // post[0]: g3 = 0
        wr_cmd(1, 64'h6100000000880000);   // post[1]: g0 = HL_BTNN
        wr_cmd(2, 64'h7600000004000000);   // post[2]: g0 /= 0x400
        wr_cmd(3, 64'h00b1000000010008);   // post[3]: if (g0 != 1) Goto 8
        wr_cmd(4, 64'h200400000000003a);   // post[4]: LinkPGCN 58 (button 1)
        wr_cmd(5, 64'd0); wr_cmd(6, 64'd0);
        wr_cmd(7, 64'h00b100000002000c);   // post[7]: if (g0 != 2) Goto 12
        wr_cmd(8, 64'h2004000000000054);   // post[8]: LinkPGCN 84 (button 2)
        nr_pre = 0; nr_post = 9; nr_cell = 0; cur_pgcn = 8'd7; cell_count = 8'd1;
        // S12a BASELINE: btn_sel held at 2 through the POST -> dispatch btn 2.
        btns_armed = 1; btn_sel = 6'd2;
        clear_actions;
        @(negedge clk);
        btn_cmd = 64'h200100000000000d;    // LinkTailPGC
        btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (`VM_GPRM(dut, 0) !== 16'd2 || !saw_jump || cap_jpgcn != 8'd84)
            fail("S12a: LinkTailPGC dispatch != button 2 (LinkPGCN 84)");
        // S12b BUG CASE: after activating button 2, btn_sel drifts to 1 (a menu
        // re-arm reset) while btns_armed stays 1. The dispatch must STILL be
        // button 2 (activation froze the selection). Fails without sprm8_frozen.
        vm_restart;
        menu_active = 1;
        wr_cmd(0, 64'h7100000300000000);
        wr_cmd(1, 64'h6100000000880000);
        wr_cmd(2, 64'h7600000004000000);
        wr_cmd(3, 64'h00b1000000010008);
        wr_cmd(4, 64'h200400000000003a);
        wr_cmd(5, 64'd0); wr_cmd(6, 64'd0);
        wr_cmd(7, 64'h00b100000002000c);
        wr_cmd(8, 64'h2004000000000054);
        nr_pre = 0; nr_post = 9; nr_cell = 0; cur_pgcn = 8'd7; cell_count = 8'd1;
        btns_armed = 1; btn_sel = 6'd2;
        clear_actions;
        @(negedge clk);
        btn_cmd = 64'h200100000000000d;    // activate button 2 (LinkTailPGC)
        btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        btn_sel = 6'd1;                     // btn_sel drifts to 1 (menu re-arm)
        wait_settled;
        if (`VM_GPRM(dut, 0) !== 16'd2 || !saw_jump || cap_jpgcn != 8'd84)
            fail("S12b: dispatch collapsed to button 1 (LinkPGCN 58) on btn_sel drift");
        $display("S12 Atmosfear LinkTailPGC dispatch survives btn_sel drift PASS");

        // ---------------- [S12c] a MOVE after an activation ends the freeze ----
        // Mad Dog's shootouts (2026-10-30): a hit's button command only sets a GPRM
        // and the scene plays on, so the player keeps aiming. Frozen until the next
        // PGC load, SPRM8 (hl_btnn, nav_pci's re-seed after the segment's jump) held
        // the SHOT's square: the reticle snapped back. libdvdnav's HL_BTNN follows
        // every move. S12b above is the control: drift with no move stays frozen.
        vm_restart;
        menu_active = 0;
        nr_pre = 0; nr_post = 0; nr_cell = 0; cur_pgcn = 8'd1; cell_count = 8'd1;
        btns_armed = 1; btn_sel = 6'd20;
        @(negedge clk);
        btn_cmd = 64'h5300001400000000;     // the hit: SetMode g[0] = 0x14 (no jump)
        btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (hl_btnn !== 6'd20) fail("S12c: the activation did not latch the shot's button");
        btn_sel = 6'd27;                    // the player aims down...
        @(negedge clk); sel_moved = 1; @(negedge clk); sel_moved = 0;
        repeat (4) @(negedge clk);
        if (hl_btnn !== 6'd27) fail("S12c: SPRM8 stayed on the shot's square after a move");
        btn_sel = 6'd28;                    // ...and keeps aiming: SPRM8 follows live
        @(negedge clk); sel_moved = 1; @(negedge clk); sel_moved = 0;
        repeat (4) @(negedge clk);
        if (hl_btnn !== 6'd28) fail("S12c: SPRM8 does not follow the selection after the freeze ended");
        $display("S12c a move after an activation ends the SPRM8 freeze PASS");

        // ---------------- [S12d] ...but never a restore's freeze ----------------
        // A restore writes SPRM8 and freezes it until its landing's load (UPB_FRZ8):
        // a D-pad press on the old menu meanwhile must not hand SPRM8 back to the
        // live selection.
        vm_restart;
        btns_armed = 1; btn_sel = 6'd5;
        @(negedge clk);
        dut.sprm8 = 16'h0C00; dut.sprm8_frozen = 1'b1; dut.sprm8_frz_btn = 1'b0;   // = FRZ8's state
        @(negedge clk); sel_moved = 1; @(negedge clk); sel_moved = 0;
        repeat (4) @(negedge clk);
        if (hl_btnn !== 6'd3) fail("S12d: a move ended a restore's SPRM8 freeze");
        btns_armed = 0;
        $display("S12d a move leaves a restore's SPRM8 freeze PASS");

        // ---------------- [S13] 15-bit PGCN: LinkPGCN / JumpSS_VMGM_PGC ------
        // REGRESSION for the Weakest Link root cause (docs/disc_sweep.md): the
        // DVD LinkPGCN operand is a 15-BIT field (libdvdnav decoder.c
        // eval_link_instruction: getbits(14,15)) and JumpSS_VMGM_PGC's pgcN is
        // getbits(46,15). We took ins[7:0] / ins[39:32], so a disc with a big
        // PGCIT aliased: Weakest Link's VTS_02 has 1394 PGCs and its jump to
        // PGC 1381 (0x565) landed on PGC 101 -- deterministically, which is why
        // EVERY menu option ended on the same wrong screen.
        vm_restart;
        wr_cmd(0, 64'h2004000000000565);   // pre[0]: LinkPGCN 1381
        nr_pre = 1; nr_post = 0; nr_cell = 0; cur_pgcn = 16'd1; cell_count = 8'd1;
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (!saw_jump || cap_jpgcn !== 16'd1381)
            begin fail("S13a: LinkPGCN 1381 truncated"); $display("  got pgcn=%0d", cap_jpgcn); end
        // a small PGCN must be unaffected (no regression on normal discs)
        vm_restart;
        wr_cmd(0, 64'h200400000000001b);   // LinkPGCN 27
        nr_pre = 1; nr_post = 0; nr_cell = 0; cur_pgcn = 16'd1; cell_count = 8'd1;
        clear_actions; pulse_loaded; wait_settled;
        if (!saw_jump || cap_jpgcn !== 16'd27)
            begin fail("S13b: small LinkPGCN regressed"); $display("  got pgcn=%0d", cap_jpgcn); end
        // JumpSS_VMGM_PGC with a >255 pgcN (field at ins[46:32])
        vm_restart;
        wr_cmd(0, 64'h3006056500c00000);   // JumpSS_VMGM_PGC 1381 (pgcN @ ins[46:32])
        nr_pre = 1; nr_post = 0; nr_cell = 0; cur_pgcn = 16'd1; cell_count = 8'd1;
        clear_actions; pulse_loaded; wait_settled;
        if (!saw_jump || cap_jpgcn !== 16'd1381)
            begin fail("S13c: JumpSS_VMGM_PGC 1381 truncated"); $display("  got pgcn=%0d", cap_jpgcn); end
        $display("S13 15-bit PGCN (LinkPGCN + JumpSS_VMGM_PGC) PASS");

        // ---------------- [S13] Trivial Pursuit Star Wars menu-key fix ------
        // TP_SW is a SINGLE-VTS disc whose VTS1/title1 IS the First-Play
        // copyright+intro (FP does JumpTT 1 -> intro -> menu), and boot's
        // CallSS_VMGM_PGC leaves RSM pointing at that intro. So a Menu press in
        // one of the game's authored menus used to LinkRSM back to the intro =
        // "hitting Menu in a question replays the copyright". Fix: a Menu press
        // in a menu we did NOT enter via the Menu key (came_via_menukey=0)
        // RE-INVOKES the Root menu instead of resuming the FP intro.

        // S13: in a menu (VMGM), RSM = the FP intro (vts1/pgc1), reached NOT via
        // the Menu key. A Menu press must re-invoke VTSM Root, not resume.
        nav_ready = 0;            // drop the leftover boot request before restarting
        vm_restart;
        wait_idle;
        `VM_CVM(dut) = 1'b0;
        `VM_RSM_VTS(dut) = 8'd1; `VM_RSM_PGCN(dut) = 8'd1; `VM_RSM_CELL(dut) = 8'd0;
        dut.vm_dom = 2'd1;                 // DOM_VMGM
        dut.vm_vts = 8'd0;
        `VM_FB(dut) = 3'd0;                     // FB_NONE
        menu_active = 1;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (cap_jdom == 2'd3)
            fail("S13a: menu key RESUMED the FP intro (the copyright bug)");
        if (!saw_jump || cap_jdom != 2'd2 || cap_jentry != 4'd3)
            fail("S13a: menu key in a non-toggle menu must re-invoke VTSM Root");
        nr_pre = 0; cell_count = 8'd2; cur_pgcn = 8'd1; cur_cell = 8'd0;
        pulse_loaded; wait_idle;
        $display("S13 menu-key re-invokes Root (no copyright resume) PASS");

        // ---------------- [S14] 0-cell menu dead-end -> menu, not copyright --
        // A menu PGC that arrives 0-cell with nr_pre==0 (its command table's
        // nr_pre was delivered as 0 -- the reveal-return stub, TP Star Wars
        // symptom 1) is a dead-end. It must recover through the MENU fallback
        // chain (best_menu_vts VTSM Root -> ...), NOT the auto-title (= VTS1/
        // title1 = the copyright). Also latches VM_DE_* = the failing PGC.
        nav_ready = 0; vm_restart; wait_idle;
        dut.vm_dom = 2'd2;                 // DOM_VTSM
        dut.vm_vts = 8'd1;
        `VM_CVM(dut) = 1'b0;
        cur_vts = 8'd1; cur_pgcn = 8'd27; cur_cell = 8'd0;   // the dead-end stub
        nr_pre = 0; nr_post = 0; nr_cell = 0; cell_count = 8'd0;
        menu_active = 1;
        clear_actions;
        pulse_loaded;                      // reader-internal load while idle
        wait_settled;
        if (cap_jdom == 2'd3 && cap_jvts == auto_vts)
            fail("S14: 0-cell menu dead-end fell to the auto-title (copyright)");
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != best_menu_vts ||
            cap_jentry != 4'd3)
            fail("S14: dead-end must recover via best_menu_vts VTSM Root");
        if (`VM_DE_PGCN(dut) !== 8'd27 || `VM_DE_VTS(dut) !== 8'd1)
            fail("S14: VM_DE_* did not latch the failing PGC {01,27}");
        nr_pre = 0; cell_count = 8'd2; pulse_loaded; wait_idle;
        $display("S14 0-cell menu dead-end recovers to a menu + latches PGC PASS");

        // ---------------- [S15] Phase-B provenance (vm_from_wait) -----------
        // Natural = the jump/seek is the verdict on a CELL or POST command
        // block (the reader is parked in S_VM_WAIT). User/boot/menu event
        // jumps must sample 0 - including AFTER a prior CELL/POST dispatch
        // left a stale blk (the V_IDLE arms force blk <= BLK_BTN).
        nav_ready = 0; vm_restart; wait_idle;
        menu_active = 0;
        cur_vts = 8'd5; cur_pgcn = 8'd1; cur_cell = 8'd0; cell_count = 8'd3;
        // (a) CELL-command jump -> natural = 1
        wr_cmd(0, 64'h2004000000000003);         // cell cmd 1: LinkPGCN 3
        nr_pre = 0; nr_post = 0; nr_cell = 1;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd3)
            fail("S15a: cell-cmd LinkPGCN 3 jump missing");
        if (cap_natural !== 1'b1)
            fail("S15a: cell-cmd jump must sample vm_from_wait=1");
        nr_pre = 0; nr_cell = 0; cell_count = 8'd3;
        pulse_loaded; wait_idle;                 // answer; blk stays BLK_CELL
        // (b) Menu key AFTER the CELL dispatch -> natural must read 0
        // (without the BLK_BTN discipline the stale BLK_CELL leaks through
        // and a user Menu jump would tail-drain-gate for seconds).
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2)
            fail("S15b: menu-key VTSM jump missing");
        if (cap_natural !== 1'b0)
            fail("S15b: menu-key jump misclassified natural (stale CELL blk)");
        nr_pre = 0; cell_count = 8'd2; menu_active = 1;
        pulse_loaded; wait_idle;
        // (c) POST jump -> natural = 1
        wr_cmd(0, 64'h3006000000420000);         // post[0]: JumpSS VMGM menu 2
        nr_pre = 0; nr_post = 1; nr_cell = 0;
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;
        @(negedge clk); vm_pgc_end = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd1)
            fail("S15c: POST JumpSS jump missing");
        if (cap_natural !== 1'b1)
            fail("S15c: POST jump must sample vm_from_wait=1");
        nr_pre = 0; nr_post = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;                 // answer; blk stays BLK_POST
        // (d) button jump (stale BLK_POST from (c)) -> natural = 0
        clear_actions;
        @(negedge clk); btn_cmd = 64'h2004000000000002; btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd2)
            fail("S15d: button LinkPGCN 2 jump missing");
        if (cap_natural !== 1'b0)
            fail("S15d: button jump must sample vm_from_wait=0");
        nr_pre = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;
        // (e) CELL-command SEEK -> natural = 1
        wr_cmd(0, 64'h2007000000000002);         // cell cmd 1: LinkCN 2
        nr_pre = 0; nr_post = 0; nr_cell = 1; cur_cell = 8'd0; cell_count = 8'd3;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_seek || cap_scell != 8'd1)
            fail("S15e: cell-cmd LinkCN 2 seek missing");
        if (cap_snat !== 1'b1)
            fail("S15e: cell-cmd seek must sample vm_from_wait=1");
        // (f) PRE-block jump -> natural = 0
        wr_cmd(0, 64'h2004000000000004);         // pre[0]: LinkPGCN 4
        nr_pre = 1; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd4)
            fail("S15f: PRE LinkPGCN 4 jump missing");
        if (cap_natural !== 1'b0)
            fail("S15f: PRE jump must sample vm_from_wait=0");
        nr_pre = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;
        // (g) BUTTON LinkTailPGC -> POST jump: natural = 0 (the Tomb Raider
        // Select scene-skip regression: the POST reads blk=BLK_POST, but the
        // chain was USER-started, so nat_src must keep vm_from_wait low -
        // gating here tail-drained the whole VBUF before the skip landed).
        wr_cmd(0, 64'h2004000000000007);         // post[0]: LinkPGCN 7
        nr_pre = 0; nr_post = 1; nr_cell = 0; cell_count = 8'd3;
        clear_actions;
        @(negedge clk); btn_cmd = 64'h200100000000000d; btn_cmd_valid = 1;  // LinkTailPGC
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd7)
            fail("S15g: button TailPGC -> POST LinkPGCN 7 jump missing");
        if (cap_natural !== 1'b0)
            fail("S15g: button-initiated POST jump must sample vm_from_wait=0 (TR skip)");
        nr_pre = 0; nr_post = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;
        // (h) control for (g): the SAME POST reached via a natural PGC end
        // must still sample 1 (nat_src distinguishes the two).
        wr_cmd(0, 64'h2004000000000007);         // post[0]: LinkPGCN 7
        nr_pre = 0; nr_post = 1; nr_cell = 0;
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;
        @(negedge clk); vm_pgc_end = 0;
        wait_settled;
        if (!saw_jump || cap_jpgcn != 8'd7)
            fail("S15h: PGC-end POST LinkPGCN 7 jump missing");
        if (cap_natural !== 1'b1)
            fail("S15h: PGC-end POST jump must sample vm_from_wait=1");
        nr_pre = 0; nr_post = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;
        $display("S15 Phase-B vm_from_wait provenance (stale-blk + TR-skip fixes) PASS");

        // ---------------- [S16] Cluedo: a DISC-driven menu must not RSM --------
        // Cluedo's boot: FP JumpTT 1 -> VTS1 PGC1 PRE dispatches on g5 then
        // CallSS VMGM pgc2 (saves RSM = VTS1 PGC1 cell 1) -> copyright/logos/
        // intro (VMGM PGC2-5, ZERO HLI buttons) -> game menu. Resuming that RSM
        // lands in VTS1 PGC1's lone 3 s cell (the "Please Wait, Processing" card;
        // skip_pre correctly skips the dispatch PRE), whose PGC has no POST and no
        // next -> park forever. The guard is came_via_menukey: RSM is only a valid
        // USER destination if the USER put us in this menu.
        //
        // ⚠ HISTORY, because this arm nearly went vacuous (2026-09-17). It used to
        // drive `key_resume` -- emu's "Select with no buttons armed = resume". That
        // whole path is DELETED: a menu transition is a no-buttons-armed window, so
        // an impatient Select during one was re-interpreted as Resume and (because
        // ev_resume, unlike ev_btn, survived a PGC load) LinkRSM'd out of the menu
        // that had just arrived. With the stimulus gone, a mechanical port-removal
        // edit would have left S16 asserting nothing while still printing PASS.
        // It is re-pointed at the surviving key instead: ev_menu case (a) is the
        // same LinkRSM, under the same guard, so the Cluedo claim stays executable.
        //
        // (a) disc-driven menu (came_via_menukey=0, RSM filled by the disc's own
        //     CallSS): the Menu key must NOT resume the stub. It re-invokes Root.
        nav_ready = 0; vm_restart; wait_idle;
        `VM_CVM(dut) = 1'b0;
        `VM_RSM_VTS(dut) = 8'd1; `VM_RSM_PGCN(dut) = 8'd1; `VM_RSM_CELL(dut) = 8'd1;
        dut.vm_dom = 2'd1;                 // DOM_VMGM (the intro chain)
        dut.vm_vts = 8'd0;
        menu_active = 1;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (saw_seek || saw_replay)
            fail("S16a: Menu in a disc-driven menu must not seek/replay");
        if (saw_jump && cap_jdom == 2'd3)
            fail("S16a: Menu in a disc-driven menu must NOT RSM (Cluedo park)");
        if (!saw_jump || cap_jdom != 2'd2 || cap_jentry != 4'd3)
            fail("S16a: Menu in a disc-driven menu must re-invoke VTSM Root");
        nr_pre = 0; cell_count = 8'd2;
        pulse_loaded; wait_idle;
        // (b) the USER toggle still resumes: same RSM but came_via_menukey=1.
        nav_ready = 0; vm_restart; wait_idle;
        `VM_CVM(dut) = 1'b1;
        `VM_RSM_VTS(dut) = 8'd1; `VM_RSM_PGCN(dut) = 8'd1; `VM_RSM_CELL(dut) = 8'd1;
        dut.vm_dom = 2'd1;                 // DOM_VMGM
        dut.vm_vts = 8'd0;
        menu_active = 1;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jvts != 8'd1 ||
            cap_jpgcn != 8'd1 || cap_jcell != 8'd1)
            fail("S16b: menu-key-entered resume broken (must still LinkRSM)");
        nr_pre = 0; cell_count = 8'd2; menu_active = 0;
        cur_vts = 8'd1; cur_pgcn = 8'd1; cur_cell = 8'd1;
        pulse_loaded; wait_idle;
        $display("S16 disc-driven menu must not RSM (Cluedo intro park) PASS");

        // ---------------- [S17] TITLE key (B12 "Top Menu") ------------------
        // (a) From a playing title: jump VMGM Title (entry 2), save RSM and
        //     set came_via_menukey (Menu/Select toggle back, like the Menu key).
        nav_ready = 0; vm_restart; wait_idle;
        menu_active = 0;
        cur_vts = 8'd3; cur_pgcn = 8'd2; cur_cell = 8'd4; cell_count = 8'd6;
        clear_actions;
        @(negedge clk); key_title = 1;
        @(negedge clk); key_title = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jentry != 4'd2)
            fail("S17a: title key must jump VMGM Title (entry 2)");
        if (`VM_RSM_VTS(dut) !== 8'd3 || `VM_RSM_PGCN(dut) !== 8'd2 || `VM_RSM_CELL(dut) !== 8'd4)
            fail("S17a: title key from a title must save RSM");
        if (`VM_CVM(dut) !== 1'b1)
            fail("S17a: title key from a title must set came_via_menukey");
        nr_pre = 0; cell_count = 8'd2; menu_active = 1;
        cur_vts = 8'd0; cur_pgcn = 8'd1; cur_cell = 8'd0;
        pulse_loaded; wait_idle;
        // (b) Menu in that menu -> resumes the title (the toggle rides the Title
        //     key exactly like the Menu key). Drove key_resume until 2026-09-17.
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jvts != 8'd3 ||
            cap_jpgcn != 8'd2 || cap_jcell != 8'd4)
            fail("S17b: Menu after Title key must resume the saved title");
        nr_pre = 0; cell_count = 8'd6; menu_active = 0;
        cur_vts = 8'd3; cur_pgcn = 8'd2; cur_cell = 8'd4;
        pulse_loaded; wait_idle;
        // (c) From a DISC-driven menu (came_via_menukey=0, RSM = the boot
        //     trampoline stub): jump VMGM Title but do NOT touch RSM or the
        //     toggle flag - the stub RSM must not be re-blessed (see S16).
        nav_ready = 0; vm_restart; wait_idle;
        `VM_CVM(dut) = 1'b0;
        `VM_RSM_VTS(dut) = 8'd1; `VM_RSM_PGCN(dut) = 8'd1; `VM_RSM_CELL(dut) = 8'd1;
        dut.vm_dom = 2'd1;                 // DOM_VMGM
        dut.vm_vts = 8'd0;
        menu_active = 1;
        cur_vts = 8'd1; cur_pgcn = 8'd2; cur_cell = 8'd0;
        clear_actions;
        @(negedge clk); key_title = 1;
        @(negedge clk); key_title = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jentry != 4'd2)
            fail("S17c: title key in a menu must jump VMGM Title (entry 2)");
        if (`VM_RSM_VTS(dut) !== 8'd1 || `VM_RSM_PGCN(dut) !== 8'd1 || `VM_RSM_CELL(dut) !== 8'd1)
            fail("S17c: title key in a menu must not clobber RSM");
        if (`VM_CVM(dut) !== 1'b0)
            fail("S17c: title key in a disc-driven menu must not set came_via_menukey");
        nr_pre = 0; cell_count = 8'd2; menu_active = 1;
        cur_vts = 8'd0; cur_pgcn = 8'd1; cur_cell = 8'd0;
        pulse_loaded; wait_idle;
        $display("S17 Title key (VMGM Top Menu + RSM toggle discipline) PASS");

        // ---------------- [S18] RETURN key (B13, GoUp) ----------------------
        // (a) Loaded menu PGC authors goup_pgcn -> in-domain jump to it
        //     (mirrors the LinkGoUpPGC command exec; libdvdnav dvdnav_go_up).
        nav_ready = 0; vm_restart; wait_idle;
        dut.vm_dom = 2'd2;                 // DOM_VTSM
        dut.vm_vts = 8'd5;
        menu_active = 1;
        cur_vts = 8'd5; cur_pgcn = 8'd9; cur_cell = 8'd0; cell_count = 8'd2;
        goup_pgcn = 8'd4;
        clear_actions;
        @(negedge clk); key_return = 1;
        @(negedge clk); key_return = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != 8'd5 ||
            cap_jpgcn != 8'd4)
            fail("S18a: Return must jump in-domain to the authored goup_pgcn");
        nr_pre = 0; cell_count = 8'd2; cur_pgcn = 8'd4;
        pulse_loaded; wait_idle;
        // (b) goup_pgcn == 0 (no authored parent - most movie titles): a
        //     strict no-op, VM stays idle.
        goup_pgcn = 8'd0;
        clear_actions;
        @(negedge clk); key_return = 1;
        @(negedge clk); key_return = 0;
        wait_settled;
        if (saw_jump || saw_seek || saw_replay)
            fail("S18b: Return with goup_pgcn==0 must be a no-op");
        if (dut.state !== 4'd0)
            fail("S18b: VM not back in V_IDLE after the gated Return");
        goup_pgcn = 8'd0;
        $display("S18 Return key (GoUp jump / no-op without a parent) PASS");

        // ---------------- [S24] CHAPTER MENU key (B16) -----------------------
        // The disc's scene-selection page: VTSM entry 7 (PTT menu). The point
        // of the arm is the DOMAIN and the ENTRY -- the chapter menu belongs to
        // the title set, so aiming it at VMGM (where the Title key goes) would
        // land on the wrong menu on every disc that authors both.
        // nav_ready stays 0 (as in S17/S18): its RISING edge is the boot event,
        // and letting the VM run the boot chain here would consume the key.
        nav_ready = 0; vm_restart; wait_idle;
        dut.vm_dom = 2'd3;                 // DOM_TT (=3; 0 is DOM_FP): playing a title
        dut.vm_vts = 8'd5;
        menu_active = 0;
        cur_vts = 8'd5; cur_pgcn = 8'd9; cur_cell = 8'd3; cell_count = 8'd2;
        clear_actions;
        @(negedge clk); key_cmenu = 1;
        @(negedge clk); key_cmenu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jentry != 4'd7)
            fail("S24a: Chapter Menu must jump to VTSM entry 7 (PTT menu)");
        // and it must save RSM from a playing title, like the other menu keys,
        // so Menu/Select can toggle back to the movie afterwards.
        if (`VM_RSM_VTS(dut) !== 8'd5 || `VM_RSM_PGCN(dut) !== 16'd9 || `VM_RSM_CELL(dut) !== 8'd3)
            fail("S24b: Chapter Menu from a title must save RSM");
        if (`VM_CVM(dut) !== 1'b1)
            fail("S24b: Chapter Menu must set came_via_menukey");
        $display("S24 Chapter Menu key (VTSM entry 7 + RSM discipline) PASS");

        // ---------------- [S19] Hobbit PGCN3 POST trampoline (real block) ----
        // THE_HOBBIT_UNEXPECTED_JOURNEY boots FP -> warnings -> VTSM pre
        // JumpVTS_TT 3 -> TT PGCN 3 (a settings-trampoline title whose only
        // cell is zero-backed on this pressing) -> this 34-command POST:
        // language-pref GPRM setup, ★g[6]=1 at post[28] (the flag that stops
        // the VTSM pre from re-running JumpVTS_TT 3 = the infinite-boot-loop
        // guard), CallSS_VMGM_PGC 1 at post[33]. Golden model
        // (tools/dvd_vm_ref.py, captured from the full runboot chain): enters
        // all-gprm-zero, exits with ONLY g[6]=1, sprm1 15->0, link
        // CallSS_VMGM_PGC 1. Exotic ops on the path: type-3 compare-gated
        // sets (71 a0 .. vs ASCII 'fr'/'es'), indirect SetSTN (41 ..).
        nav_ready = 1; vm_restart; wait_idle;
        dut.vm_dom = 2'd3;                 // DOM_TT (title domain)
        dut.vm_vts = 8'd1;
        menu_active = 0;
        cur_vts = 8'd1; cur_pgcn = 8'd3; cur_cell = 8'd0; cell_count = 8'd1;
        begin : s19_init integer i;
            for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        end
        dut.sprm1 = 16'd15; dut.sprm2 = 16'd0;  dut.sprm3 = 16'd1;
        `VM_SPRM(dut, 4) = 16'd4;  `VM_SPRM(dut, 5) = 16'd3;  dut.sprm6 = 16'd3;
        dut.sprm7 = 16'd1;  dut.sprm8 = 16'h0400;    // 6/7 are wrapper registers
        wr_cmd(0,  64'h00a1000600010009);   // if (g6 == 1) Goto 9
        wr_cmd(1,  64'h00a100050001000d);   // if (g5 == 1) Goto 13
        wr_cmd(2,  64'h6100000300920000);   // g3 = SPRM18 (subp pref = 'en')
        wr_cmd(3,  64'h7100000500000000);   // g5 = 0
        wr_cmd(4,  64'h71a0030500016672);   // if (g3 == 'fr') g5 = 1
        wr_cmd(5,  64'h71a0030500026573);   // if (g3 == 'es') g5 = 2
        wr_cmd(6,  64'h4100000085000000);   // SetSTN SPSTN = g0 (indirect)
        wr_cmd(7,  64'h000100000000000d);   // Goto 13
        wr_cmd(8,  64'h00a100040001001a);   // if (g4 == 1) Goto 26
        wr_cmd(9,  64'h00b1000b0001001a);   // if (g11 != 1) Goto 26  <- path
        wr_cmd(10, 64'h4100008d00000000);
        wr_cmd(11, 64'h000100000000001a);
        wr_cmd(12, 64'h00a100040001001a);
        wr_cmd(13, 64'h6100000300900000);   // g3 = SPRM16 (audio pref)
        wr_cmd(14, 64'h7100000400000000);
        wr_cmd(15, 64'h00a1000366720014);
        wr_cmd(16, 64'h00a1000365730017);
        wr_cmd(17, 64'h4100008400000000);
        wr_cmd(18, 64'h000100000000001a);
        wr_cmd(19, 64'h5100008100000000);
        wr_cmd(20, 64'h51000000c3000000);
        wr_cmd(21, 64'h000100000000001a);
        wr_cmd(22, 64'h5100008200000000);
        wr_cmd(23, 64'h51000000c4000000);
        wr_cmd(24, 64'h000100000000001a);
        wr_cmd(25, 64'h7100000300000000);   // g3 = 0
        wr_cmd(26, 64'h7100000400000000);   // g4 = 0
        wr_cmd(27, 64'h7100000500000000);   // g5 = 0
        wr_cmd(28, 64'h7100000600010000);   // ★ g6 = 1
        wr_cmd(29, 64'h7100000800000000);   // g8 = 0
        wr_cmd(30, 64'h7100000b00000000);   // g11 = 0
        wr_cmd(31, 64'h7100000e00000000);   // g14 = 0
        wr_cmd(32, 64'h7100000700000000);   // g7 = 0
        wr_cmd(33, 64'h3008000101c00000);   // CallSS_VMGM_PGC 1 (rsm cell 1)
        nr_pre = 0; nr_post = 34; nr_cell = 0;
        clear_actions;
        @(negedge clk); vm_pgc_end = 1;
        @(negedge clk); vm_pgc_end = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jpgcn != 16'd1)
            fail("S19: expected CallSS_VMGM_PGC 1 jump");
        if (`VM_GPRM(dut, 6) !== 16'd1)
            fail("S19: g6 != 1 - the boot-loop guard flag was NOT set");
        if (`VM_GPRM(dut, 3) !== 16'd0 || `VM_GPRM(dut, 4) !== 16'd0 ||
            `VM_GPRM(dut, 5) !== 16'd0 || `VM_GPRM(dut, 11) !== 16'd0 ||
            `VM_GPRM(dut, 14) !== 16'd0)
            fail("S19: g3/g4/g5/g11/g14 not zeroed per the golden model");
        if (dut.sprm1 !== 16'd0)
            fail("S19: sprm1 != 0 (SetSTN ASTN path diverged)");
        $display("S19 Hobbit PGCN3 POST trampoline (g6=1 + CallSS) PASS");

        // ---------------- [S20] Hobbit VTSM PGC1 PRE (both rounds) ----------
        // Round 1 (g6=0): pre[0] Goto 11 -> pre[10] JumpVTS_TT 3 (the
        // trampoline dispatch). Round 2 (g6=1 after S19's block, g11=0):
        // pre[1] Goto 6 -> g13=ASTN -> g10=1 -> pre[8] LinkCN 1 (button 1)
        // = the menu finally plays. An RTL divergence in EITHER round loops
        // the boot forever = the HW black screen.
        nav_ready = 1;
        dut.vm_dom = 2'd2;                 // DOM_VTSM
        dut.vm_vts = 8'd1;
        menu_active = 1;
        cur_vts = 8'd1; cur_pgcn = 8'd1; cur_cell = 8'd0; cell_count = 8'd3;
        begin : s20_init integer i;
            for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        end
        wr_cmd(0,  64'h00a100060000000b);   // if (g6 == 0) Goto 11
        wr_cmd(1,  64'h00a1000b00000006);   // if (g11 == 0) Goto 6
        wr_cmd(2,  64'h00a1000a0001000a);   // if (g10 == 1) Goto 10
        wr_cmd(3,  64'h7100000a00010000);   // g10 = 1
        wr_cmd(4,  64'h2007000000000401);   // LinkCN 1 (button 1)
        wr_cmd(5,  64'h6100000d00810000);   // g13 = ASTN
        wr_cmd(6,  64'h00a1000a0001000a);   // if (g10 == 1) Goto 10
        wr_cmd(7,  64'h7100000a00010000);   // g10 = 1
        wr_cmd(8,  64'h2007000000000401);   // LinkCN 1 (button 1)
        wr_cmd(9,  64'h2007000000000403);   // LinkCN 3 (button 1)
        wr_cmd(10, 64'h3003000000030000);   // JumpVTS_TT 3
        nr_pre = 11; nr_post = 1; nr_cell = 0;
        // round 1: fresh boot state, g6=0 -> JumpVTS_TT 3
        clear_actions;
        pulse_loaded;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3 || cap_jttn != 7'd3)
            fail("S20a: round-1 pre must dispatch JumpVTS_TT 3");
        // round 2: g6=1 (the S19 flag) -> LinkCN 1 = play the menu
        dut.vm_dom = 2'd2;
        dut.vm_vts = 8'd1;
        `VM_GPRM(dut, 6) = 16'd1;
        `VM_GPRM(dut, 10) = 16'd0;
        clear_actions;
        pulse_loaded;
        wait_settled;
        // LinkCN 1 with cur_cell==0 legitimately answers vm_replay (gapless
        // replay of the just-loaded menu cell) instead of a seek - both mean
        // "play the menu". The failure mode being guarded is a JUMP (loop).
        if (!(saw_replay || (saw_seek && cap_scell === 8'd0)))
            fail("S20b: round-2 pre must play the menu (replay/seek cell 0)");
        if (saw_jump)
            fail("S20b: round-2 pre must NOT jump (infinite boot loop)");
        $display("S20 Hobbit VTSM PGC1 pre (trampoline round + menu round) PASS");

        // -------- [S21] BOOT-CHAIN MENU SHORTCUT (Atmosfear, 2026-08-25) -----
        // Three properties of the deviation documented at FB_BOOTM in dvd_vm.sv:
        //   (a) the FIRST menu invocation of a mount targets best_menu_vts, not
        //       the playing title's own VTS  (also covered inline by S2);
        //   (b) if that target has no Root menu, FB_BOOTM falls back to the SPEC
        //       path -- this title's own VTSM Root -- BEFORE widening to VMGM, so
        //       a bad best_menu_vts guess can never cost a menu that used to work;
        //   (c) it is SELF-LIMITING: once a menu-domain PGC has loaded
        //       (menu_seen), every later Menu press is the unmodified spec path.
        menu_active = 0;
        vm_restart;
        nav_ready = 1;
        nr_pre = 0; nr_post = 0; nr_cell = 0;
        cur_vts = 8'd7; cur_pgcn = 8'd3; cur_cell = 8'd1; cell_count = 8'd4;
        dut.vm_dom = 2'd3;                       // DOM_TT: a title is playing
        // (a) first Menu press of the mount -> best_menu_vts (2), not cur_vts (7)
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != best_menu_vts ||
            cap_jentry != 4'd3)
            fail("S21a: first Menu press must target best_menu_vts Root");
        // (b) that VTS has no Root menu -> fall back to the OWN-VTS Root (7)
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != 8'd7 ||
            cap_jentry != 4'd3)
            fail("S21b: FB_BOOTM must fall back to the own-VTS Root");
        // ... and only then widen to the VMGM Title menu
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd1 || cap_jentry != 4'd2)
            fail("S21b: FB_BOOTM -> VMGM Title fallback");
        // the VMGM menu loads: menu_seen latches here
        nr_pre = 0; cell_count = 8'd2;
        menu_active = 1;
        cur_vts = 8'd0; cur_pgcn = 8'd1; cur_cell = 8'd0;
        pulse_loaded;
        wait_idle;
        if (dut.menu_seen !== 1'b1) fail("S21c: menu_seen must latch on a menu load");
        // (c) back to a title, press Menu again -> spec path, targets cur_vts (7)
        menu_active = 0;
        dut.vm_dom = 2'd3;
        `VM_CVM(dut) = 1'b0;             // a title played: toggle dropped
        cur_vts = 8'd7; cur_pgcn = 8'd3; cur_cell = 8'd1; cell_count = 8'd4;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != 8'd7 ||
            cap_jentry != 4'd3)
            fail("S21c: after a menu was seen, Menu must use the spec path (cur_vts)");
        if (`VM_FB(dut) !== 3'd2) fail("S21c: expected fb = FB_VTSM (spec path)");
        $display("S21 boot-chain menu shortcut (target/fallback/self-limit) PASS");

        // -------- [S22] FAILED MENU LINK -> re-enter the menu (2026-08-27) ---
        // The Blade Runner arrow: a menu button's LinkPGCN names a PGCN out of
        // the selected language unit's range -> the reader answers pgc_error.
        // Pre-fix, the FB_NONE fallthrough ran the AUTO-TITLE fallback =
        // pressing "next page" LAUNCHED THE MOVIE. Contract now:
        //   (a) link_fail pulses (HUD "LINK FAIL nn") and the VM re-enters the
        //       LAST successfully loaded menu PGC — same page, buttons re-arm;
        //   (b) a second failure walks the EXISTING recovery chain unchanged;
        //   (c) a failed jump whose DESTINATION is a title (JumpTT off a menu
        //       button) keeps today's auto-title behaviour, no link_fail.
        // S21c left a VTSM Root jump to vts 7 pending: complete it as PGCN 5.
        nr_pre = 0; nr_post = 0; nr_cell = 0; cell_count = 8'd2;
        menu_active = 1;
        cur_vts = 8'd7; cur_pgcn = 16'd5; cur_cell = 8'd0;
        clear_actions;
        pulse_loaded;                    // menu loads -> last_menu = {VTSM,7,5}
        wait_idle;
        if (dut.last_menu_v !== 1'b1 || dut.last_menu_pgcn !== 16'd5 ||
            dut.last_menu_vts !== 8'd7)
            fail("S22: last_menu not latched on the menu load");
        // (a) button LinkPGCN 10 -> jump 10; reader: pgc_error
        clear_actions;
        @(negedge clk); btn_cmd = 64'h200400000000000A; btn_cmd_valid = 1;
                        btn_sel = 6'd3; btns_armed = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jpgcn != 16'd10)
            fail("S22a: expected the LinkPGCN 10 jump");
        clear_actions;
        pulse_error;
        wait_settled;
        if (!saw_linkfail || cap_lfpgcn != 8'd10)
            fail("S22a: expected link_fail pulse with pgcn 10");
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != 8'd7 ||
            cap_jpgcn != 16'd5)
            fail("S22a: must RE-ENTER the last menu (VTSM 7 PGCN 5), not auto-title");
        if (`VM_FB(dut) !== 3'd2) fail("S22a: fb must advance to FB_VTSM");
        // (b) the re-enter itself fails -> the EXISTING FB_VTSM chain
        clear_actions; pulse_error; wait_settled;
        if (!saw_jump || cap_jdom != 2'd2 || cap_jvts != best_menu_vts ||
            cap_jentry != 4'd3)
            fail("S22b: second failure must walk the existing FB_VTSM chain");
        // recover: the chain's menu loads (last_menu re-latches here)
        cur_vts = best_menu_vts; cur_pgcn = 16'd1;
        clear_actions; pulse_loaded; wait_idle;
        // (c) menu button JumpTT 3 (destination = TITLE) fails -> auto-title
        clear_actions;
        @(negedge clk); btn_cmd = 64'h3002000000030000; btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        wait_settled;
        if (!saw_jump || cap_jdom != 2'd3)
            fail("S22c: expected the JumpTT title jump");
        clear_actions; pulse_error; wait_settled;
        if (saw_linkfail)
            fail("S22c: link_fail must NOT pulse for a title-destination failure");
        if (!saw_jump || cap_jdom != 2'd3 || cap_jvts != auto_vts ||
            cap_jpgcn != 16'd1)
            fail("S22c: title-destination failure must keep the auto-title fallback");
        // settle: the auto title loads
        menu_active = 0; cur_vts = auto_vts; cur_pgcn = 16'd1; cell_count = 8'd3;
        pulse_loaded; wait_idle;
        $display("S22 failed-menu-link re-enter (a/b/c) PASS");

        // -------- [S23] POST-ONLY 0-CELL PGC = a button DISPATCHER ----------
        // The Residents Commercial DVD / Dinosaur pathology (2026-08-30). A
        // menu whose buttons ALL carry the same LinkPGCN target, where the
        // target PGC has 0 cells AND 0 pre-commands and does its entire
        // dispatch in POST off HL_BTNN. libdvdnav play_PGC() runs POST when a
        // PGC has no programs; we used to call it a dead end, which collapsed
        // every menu option onto ONE destination and raised LINK FAIL
        // ("picks Play All whatever you choose"; 15/122 library discs).
        // Bytes below are the REAL VTSM vts1 PGCN 81 POST block, verbatim.
        nav_ready = 1;
        dut.vm_dom = 2'd2;                 // DOM_VTSM
        dut.vm_vts = 8'd1;
        menu_active = 1;
        cur_vts = 8'd1; cur_pgcn = 16'd81; cur_cell = 8'd0;
        cell_count = 8'd0;                 // <-- 0 cells
        btns_armed = 0;                    // the LinkPGCN tore the menu down
        begin : s23_init integer i;
            for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        end
        wr_cmd(0,  64'h7100000300000000);  // g[3] = 0
        wr_cmd(1,  64'h6100000000880000);  // g[0] = HL_BTNN
        wr_cmd(2,  64'h7600000004000000);  // g[0] /= 0x400
        wr_cmd(3,  64'h00b1000000010008);  // if (g[0] != 1) Goto 8
        wr_cmd(4,  64'h2004000000000052);  // LinkPGCN 82
        wr_cmd(5,  64'h0000000000000000);
        wr_cmd(6,  64'h0000000000000000);
        wr_cmd(7,  64'h00b100000002000c);  // if (g[0] != 2) Goto 12
        wr_cmd(8,  64'h2004000000000053);  // LinkPGCN 83
        wr_cmd(9,  64'h0000000000000000);
        wr_cmd(10, 64'h0000000000000000);
        wr_cmd(11, 64'h00b1000000030010);  // if (g[0] != 3) Goto 16
        wr_cmd(12, 64'h2004000000000054);  // LinkPGCN 84
        wr_cmd(13, 64'h0000000000000000);
        wr_cmd(14, 64'h0000000000000000);
        wr_cmd(15, 64'h00b1000000040014);  // if (g[0] != 4) Goto 20
        wr_cmd(16, 64'h2004000000000055);  // LinkPGCN 85
        wr_cmd(17, 64'h0000000000000000);
        wr_cmd(18, 64'h0000000000000000);
        wr_cmd(19, 64'h0000000000000000);
        nr_pre = 0; nr_post = 20; nr_cell = 0;
        begin : s23_run integer b;
            for (b = 1; b <= 4; b = b + 1) begin
                dut.sprm8 = b << 10;       // the activation-latched HL_BTNN
                clear_actions;
                pulse_loaded;
                wait_settled;
                if (!saw_jump || cap_jdom != 2'd2 ||
                    cap_jpgcn != (16'd81 + b))
                    fail("S23: POST-only 0-cell PGC must dispatch each button");
            end
        end
        // A 0-cell PGC with NO post is still a genuine dead end -> FB_VTSM
        // (the TP_SW selector-with-no-matching-case path must not regress).
        nr_pre = 0; nr_post = 0; nr_cell = 0; cell_count = 8'd0;
        `VM_DE_SEEN(dut) = 1'b0;           // fb moves on once the chain runs,
        clear_actions;                     // so latch the dead-end itself
        pulse_loaded;
        wait_settled;
        if (`VM_DE_SEEN(dut) !== 1'b1)
            fail("S23: 0-cell PGC with no POST must still take the dead-end chain");
        if (saw_jump && cap_jpgcn >= 16'd82 && cap_jpgcn <= 16'd85)
            fail("S23: a no-POST stub must not dispatch like a POST dispatcher");
        $display("S23 POST-only 0-cell dispatcher (btn 1-4 -> PGCN 82-85) PASS");
    end
    endtask

    // ========================================================================
    // [S25] a button press latched during V_WAIT must die with that wait
    // ========================================================================
    // ev_btn_cmd is a command out of the OUTGOING PGC's button record. The
    // ev_loaded exit from V_WAIT has cleared it since Phase 4; the OTHER TWO exits
    // (ev_error, and the ~0.62 s give-up timer) did not, so a press that landed
    // while a jump was in flight executed against whatever PGCIT was loaded by the
    // time the VM reached V_IDLE - a link into another PGC's numbering.
    //
    // ★ The command is LinkTopC (-> vm_replay), NOT a LinkPGCN, and that is what
    //   makes arm (b) possible at all: the ev_error exit legitimately runs the
    //   fallback chain, which JUMPS. It never replays. So `saw_replay` scores the
    //   stale press for both doors while staying blind to the recovery around it.
    task run_s25;
    begin
        // ---- (a) the give-up timer door -----------------------------------
        nav_ready = 0; vm_restart; wait_idle;
        menu_active = 0;
        cur_vts = 8'd3; cur_pgcn = 8'd2; cur_cell = 8'd4; cell_count = 8'd6;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (dbg_state[3:0] !== 4'd10)
            fail("S25a: setup - expected V_WAIT after the menu-key jump");
        // the user presses a button while that jump is still in flight
        clear_actions;
        btn_cmd = 64'h2001000000000001;        // Link sub-instruction: LinkTopC
        @(negedge clk); btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        repeat (4) @(negedge clk);
        if (dut.ev_btn !== 1'b1)
            fail("S25a: setup - the press did not latch during V_WAIT");
        // the reader never answers: the give-up timer expires
        @(negedge clk); dut.wait_tmr = 24'hFFFFFF;
        wait_settled;
        if (saw_replay)
            fail("S25a: a press latched during V_WAIT executed after the give-up");
        // ---- (b) the ev_error door ----------------------------------------
        nav_ready = 0; vm_restart; wait_idle;
        menu_active = 0;
        cur_vts = 8'd3; cur_pgcn = 8'd2; cur_cell = 8'd4; cell_count = 8'd6;
        clear_actions;
        @(negedge clk); key_menu = 1;
        @(negedge clk); key_menu = 0;
        wait_settled;
        if (dbg_state[3:0] !== 4'd10)
            fail("S25b: setup - expected V_WAIT after the menu-key jump");
        clear_actions;
        btn_cmd = 64'h2001000000000001;        // LinkTopC
        @(negedge clk); btn_cmd_valid = 1;
        @(negedge clk); btn_cmd_valid = 0;
        repeat (4) @(negedge clk);
        if (dut.ev_btn !== 1'b1)
            fail("S25b: setup - the press did not latch during V_WAIT");
        // The reader rejects the jump. ⚠ fb = FB_GAVEUP is what makes this arm
        // REACH the door rather than merely knock on it: the V_WAIT ev_error exit
        // does not consume ev_error, so V_IDLE dispatches the fallback chain FIRST
        // (it outranks ev_btn), and every other arm of that chain issues a jump ->
        // V_WAIT -> ev_loaded, whose exit clears ev_btn in fixed and mutated builds
        // alike. FB_GAVEUP is the chain's one NO-JUMP arm, so the stale press is
        // left as the only thing that can still act. Without this the arm passes
        // against the un-cleared door (measured).
        @(negedge clk); `VM_FB(dut) = 3'd6;         // FB_GAVEUP
        pulse_error;
        wait_settled;
        if (saw_replay)
            fail("S25b: a press latched during V_WAIT executed after pgc_error");
        $display("S25 stale button press dies with the V_WAIT it landed in PASS");
    end
    endtask

    // ========================================================================
    // PART 3: DVD-game entropy (counter-mode GPRM tick, rnd seed, entropy stir)
    // Encodings are real, decode_vmcmd-validated commands (from SCENEIT_JR).
    // ========================================================================
    task do_ticks(input integer n);   // apply n one-second ticks (idle-gated)
        integer k;
    begin
        for (k = 0; k < n; k = k + 1) begin
            @(negedge clk); sec_tick = 1;
            @(negedge clk); sec_tick = 0;
            // let V_IDLE apply tick_pending. The tick is a WALK (16 cycles,
            // plus two per counter-mode GPRM since the GPRMs became a RAM), so
            // wait for the VM to finish it rather than counting cycles -- a
            // fixed count encoded the old walk's length and broke with it.
            // Real ticks are 27 million cycles apart.
            @(negedge clk);
            wait (!dut.tick_pending);
            @(negedge clk);
        end
    end
    endtask

    task part3;
    begin
        // ---- T1: counter-mode GPRM 1 Hz tick + harvest (Scene It mechanism) --
        vm_restart;                          // rnd_seed = 0xACE1 (default)
        wr_cmd(0, 64'h53000005008d0000);     // SetMode Counter g[13] = 5
        wr_cmd(1, 64'h5300006400050000);     // SetMode Register g[5]  = 100
        nr_pre = 2; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 13)      !== 16'd5) fail("T1: counter g13 initial != 5");
        if (((`VM_GMODE(dut) >> 13) & 1) !== 1)  fail("T1: g13 not in counter mode");
        do_ticks(3);
        if (`VM_GPRM(dut, 13) !== 16'd8)   fail("T1: g13 != 8 after 3 ticks");
        if (`VM_GPRM(dut, 5)  !== 16'd100) fail("T1: register g5 ticked (must not)");
        // harvest the ticked counter into g4 (like PGCN8 pre#0 'g[14] += g[13]')
        wr_cmd(0, 64'h63000004000d0000);     // g[4] += g[13]
        nr_pre = 1; clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 4) !== 16'd8) fail("T1: harvest g4 != ticked counter (8)");
        $display("T1 counter tick + harvest PASS");

        // ---- T2: rnd seeded from rnd_seed -> different seed, different rnd ---
        // rnd result = 1 + (lfsr_next(seed) % K); seed 0xACE1,K=31 -> 26;
        // seed 0x1234,K=31 -> 6 (precomputed, deterministic).
        rnd_seed = 16'hACE1; vm_restart;
        if (dut.lfsr !== 16'hACE1) fail("T2: lfsr != seed 0xACE1 at mount");
        wr_cmd(0, 64'h78000002001f0000);     // g[2] rnd 0x1f
        nr_pre = 1; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 2) !== 16'd26) fail("T2: rnd(seed=ACE1,K=31) != 26");
        rnd_seed = 16'h1234; vm_restart;
        if (dut.lfsr !== 16'h1234) fail("T2: lfsr != seed 0x1234 at mount");
        wr_cmd(0, 64'h78000002001f0000);
        nr_pre = 1; clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 2) !== 16'd6)  fail("T2: rnd(seed=1234,K=31) != 6");
        $display("T2 rnd seed variation PASS");
        rnd_seed = 16'hACE1;                 // restore default

        // ---- T3: entropy_stir folds user-input timing into the LFSR --------
        vm_restart;                          // lfsr = 0xACE1
        @(negedge clk); ent_val = 16'h00FF; ent_stir = 1;
        @(negedge clk); ent_stir = 0;
        repeat (3) @(negedge clk);
        if (dut.lfsr !== (16'hACE1 ^ 16'h00FF))
            fail("T3: entropy_stir did not XOR the LFSR");
        ent_val = 16'd0;
        $display("T3 entropy stir PASS");

        // ---- T4: a zero seed must not lock the LFSR at 0 -------------------
        rnd_seed = 16'h0000; vm_restart;
        if (dut.lfsr === 16'd0) fail("T4: zero seed locked the LFSR at 0");
        rnd_seed = 16'hACE1;
        $display("T4 nonzero-seed guard PASS");

        // ---- T6s: SWAP writes TWO registers (2026-09-26) --------------------
        // With the GPRMs in a RAM a swap is two writes through one port, the
        // second a cycle later (sw_pend). No other arm executed a swap, so
        // dropping that second write passed the whole bench. Expected values
        // are tools/dvd_vm_ref.py's, not restated from the RTL.
        vm_restart;
        `VM_GPRM(dut, 1) = 16'h1111; `VM_GPRM(dut, 2) = 16'h2222; `VM_GPRM(dut, 5) = 16'h5555;
        wr_cmd(0, 64'h6200000100020000);     // g[1] <-> g[2]
        wr_cmd(1, 64'h6200000500050000);     // g[5] <-> g[5] (self-swap: unchanged)
        nr_pre = 2; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 1) !== 16'h2222) fail("T6s: swap g1 != 0x2222 (the second write)");
        if (`VM_GPRM(dut, 2) !== 16'h1111) fail("T6s: swap g2 != 0x1111 (the first write)");
        if (`VM_GPRM(dut, 5) !== 16'h5555) fail("T6s: self-swap g5 changed");
        $display("T6s swap PASS");

        // ---- T7c: a mount CLEARS the GPRMs (vm_reset) ----------------------
        // The RAM cannot be reset in one cycle, so the clear is a 16-cycle walk
        // started by `start`. Without an arm of its own, skipping it was caught
        // only by later vectors tripping over leftover values.
        `VM_GPRM(dut, 0) = 16'h7777; `VM_GPRM(dut, 7) = 16'h7777; `VM_GPRM(dut, 15) = 16'h7777;
        vm_restart;
        if (`VM_GPRM(dut, 0) !== 16'd0 || `VM_GPRM(dut, 7) !== 16'd0 || `VM_GPRM(dut, 15) !== 16'd0)
            fail("T7c: a mount did not clear the GPRMs");
        $display("T7c mount clear PASS");

        // ---- T5: a stir that XORs the LFSR to ZERO must not lock it --------
        // entropy_val is the free-running entropy counter, so it lands on the
        // LFSR's own value eventually (1 in 65536 per stir). An all-zero LFSR
        // never leaves 0, and every later rnd would return 1 forever.
        vm_restart;                          // lfsr = 0xACE1
        @(negedge clk); ent_val = 16'hACE1; ent_stir = 1;   // XOR -> 0
        @(negedge clk); ent_stir = 0;
        repeat (3) @(negedge clk);
        if (dut.lfsr === 16'd0) fail("T5: self-XOR stir locked the LFSR at 0");
        ent_val = 16'd0;
        $display("T5 stir zero-lock guard PASS (lfsr=%04h)", dut.lfsr);

        // ---- T6: HL_BTNN export (Scooby-Doo 2 Wickles Manor grid, 2026-09-14) --
        // The disc re-parks the cursor with the LINK's button field, and the
        // link is what fires the seek whose flush resets nav_pci. The VM must
        // therefore hold the button in SPRM8 (libdvdnav HL_BTNN_REG, never
        // cleared by a jump) and export it on hl_btnn so nav_pci can re-seed
        // after its reset (nav_pci_tb T19 is the consumer side of this seam).
        // (a) the trap exit, verbatim: LinkCN 26 (button 16) -> seek to cell
        //     index 25 AND hl_btnn == 16 once the command has run.
        vm_restart;
        wr_cmd(0, 64'h200700000000401a);     // LinkCN 26 (button 16)
        nr_pre = 0; nr_post = 0; nr_cell = 1; cur_cell = 8'd4; cell_count = 8'd27;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd1;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_seek || cap_scell != 8'd25) fail("T6a: LinkCN 26 expected a seek to cell index 25");
        if (hl_btnn !== 6'd16) fail("T6a: hl_btnn != 16 after LinkCN 26 (button 16)");
        // (b) shadow write-back: a selection MOVED while armed but never activated
        //     is remembered once the HLI tears down (libdvdnav writes
        //     HL_BTNN_REG on SELECT, highlight.c dvdnav_button_select).
        btns_armed = 1; btn_sel = 6'd4;
        repeat (3) @(negedge clk);
        btns_armed = 0;
        repeat (3) @(negedge clk);
        if (hl_btnn !== 6'd4) fail("T6b: hl_btnn != 4 after an un-activated D-pad move");
        // (c) but the write-back must NOT run while SPRM8 is frozen by an
        //     activation: the activated button stays put through a btn_sel drift
        //     (the S12b dispatch contract). LinkNoLink keeps the VM idle.
        btns_armed = 1; btn_sel = 6'd2;
        @(negedge clk); btn_cmd = 64'h2001000000000000; btn_cmd_valid = 1;   // LinkNoLink
        @(negedge clk); btn_cmd_valid = 0;
        btn_sel = 6'd1;                       // drift after activation
        repeat (6) @(negedge clk);
        wait_idle;
        if (hl_btnn !== 6'd2) fail("T6c: frozen SPRM8 overwritten by a btn_sel drift");
        btns_armed = 0;
        $display("T6 HL_BTNN export (link button / select write-back / frozen) PASS");

        // ---- T7: SPRM3 / AGLN export + write-back + pre_done ---------------
        t7_err0 = errors;
        // CASTLE_IN_THE_SKY picks its own camera angle: the boot chain sets
        // g[14]=2 and the feature PGC's PRE runs the REAL instruction below,
        // "SetSTN ASTN = g[12] SPSTN = g[13] AGLN = g[14]".  Angle 1 is the
        // Japanese title cards, angle 2 the English ones.  Before sprm_agln
        // existed the VM latched SPRM3 and nobody read it, so angle 1 always
        // played.
        // (a) the disc's own instruction, verbatim from the disc.
        vm_restart;
        wr_cmd(0, 64'h7100000e00020000);     // g[14] = 2
        wr_cmd(1, 64'h4100008c8d8e0000);     // SetSTN ASTN=g[12] SPSTN=g[13] AGLN=g[14]
        nr_pre = 2; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pre_done_n = 0; pulse_loaded; wait_idle;
        if (sprm_agln !== 8'd2)
            fail("T7a: SetSTN AGLN=g[14] did not export angle 2 on sprm_agln");
        // (b) pre_done must pulse ONCE per PGC load, and only AFTER the PRE
        //     block has run - the whole point is the ordering.  If it fired
        //     before the SetSTN, the reader would pick the cell with the old
        //     angle, which is the defect this signal exists to remove.
        if (pre_done_n !== 1) begin
            $display("   pre_done pulsed %0d times", pre_done_n);
            fail("T7b: pre_done must pulse exactly once per PGC load");
        end
        // (c) a PGC with NO pre commands must still resolve, or the reader
        //     would sit in S_ANGLE_PRE until its watchdog on every such PGC.
        pre_done_n = 0;
        vm_restart; pre_done_n = 0;
        nr_pre = 0; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (pre_done_n < 1) fail("T7c: pre_done never pulsed for a PGC with nr_pre==0");
        // (d) the user's B6 press writes SPRM3 BACK.  CASTLE's VTSM PGCs
        //     19/20/21/24 all execute "g[14] = AGLN" and the feature PGC
        //     re-applies g[14] on entry, so a stale SPRM3 silently undoes the
        //     user's choice at the next title start.
        @(negedge clk); agl_set_val = 4'd2; agl_set = 1;
        @(negedge clk); agl_set = 0;
        repeat (3) @(negedge clk);
        if (sprm_agln !== 8'd2) fail("T7d: a B6 press did not write SPRM3 back");
        // (e) and the disc can read it: "g[5] = AGLN" must see the user's 2.
        vm_restart;
        @(negedge clk); agl_set_val = 4'd2; agl_set = 1;
        @(negedge clk); agl_set = 0;
        repeat (3) @(negedge clk);
        wr_cmd(0, 64'h6100000500830000);     // g[5] = AGLN (SPRM3)
        nr_pre = 1; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 5) !== 16'd2) begin
            $display("   g[5] = %0d", `VM_GPRM(dut, 5));
            fail("T7e: the disc read AGLN back as something other than the user's 2");
        end
        if (errors == t7_err0)
            $display("T7 SPRM3/AGLN export + write-back + pre_done PASS");
    end
    endtask

    // ---------------- [S26] player parameters SPRM14/15/20 ------------------
    // feature/player-regs: the three SPRMs read the cfg ports (emu: player_regs),
    // not constants. The block is the region-check shape real discs use
    // (if (SPRM20 & mask) Goto ...), plus plain reads of all three. Round 2 changes
    // the config and re-runs it: the reads must follow, so the value is read live
    // and not latched at mount.
    task run_s26;
        integer i;
    begin
        nav_ready = 1; vm_restart; wait_idle;
        wr_cmd(0, 64'h61000001008E0000);   // g1 = SPRM14
        wr_cmd(1, 64'h61000002008F0000);   // g2 = SPRM15
        wr_cmd(2, 64'h6100000300940000);   // g3 = SPRM20
        wr_cmd(3, 64'h0091009400040006);   // if (SPRM20 & 4) Goto 6   (region 3 allowed)
        wr_cmd(4, 64'h71000004DEAD0000);   // g4 = 0xDEAD              (the "wrong region" arm)
        wr_cmd(5, 64'h7100000500010000);   // g5 = 1
        // round 1: a region-3 player on HDMI with DTS
        cfg14 = 16'h0C00; cfg15 = 16'h5800; cfg20 = 16'h0004;
        for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        nr_pre = 6; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 1) !== 16'h0C00) begin fail("S26: SPRM14 read != cfg (0C00)"); $display("  g1=%04x", `VM_GPRM(dut, 1)); end
        if (`VM_GPRM(dut, 2) !== 16'h5800) begin fail("S26: SPRM15 read != cfg (5800)"); $display("  g2=%04x", `VM_GPRM(dut, 2)); end
        if (`VM_GPRM(dut, 3) !== 16'h0004) begin fail("S26: SPRM20 read != cfg (0004)"); $display("  g3=%04x", `VM_GPRM(dut, 3)); end
        if (`VM_GPRM(dut, 4) !== 16'h0000) fail("S26: region-3 player took the wrong-region arm");
        if (`VM_GPRM(dut, 5) !== 16'h0001) fail("S26: block did not run to its end (round 1)");
        // round 2: region 1, analog letterbox, no DTS -> the reads follow
        cfg14 = 16'h0200; cfg15 = 16'h5000; cfg20 = 16'h0001;
        for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        clear_actions; pulse_loaded; wait_idle;
        if (`VM_GPRM(dut, 1) !== 16'h0200 || `VM_GPRM(dut, 2) !== 16'h5000 || `VM_GPRM(dut, 3) !== 16'h0001)
            begin fail("S26: round 2 reads did not follow the cfg"); $display("  g1=%04x g2=%04x g3=%04x", `VM_GPRM(dut, 1), `VM_GPRM(dut, 2), `VM_GPRM(dut, 3)); end
        if (`VM_GPRM(dut, 4) !== 16'hDEAD) fail("S26: region-1 player missed the wrong-region arm");
        if (`VM_GPRM(dut, 5) !== 16'h0001) fail("S26: block did not run to its end (round 2)");
        cfg14 = 16'h0100; cfg15 = 16'h7CFC; cfg20 = 16'h0001;   // back to the defaults
        $display("S26 player parameters SPRM14/15/20 read live from cfg PASS");
    end
    endtask

    // ---------------- [S28] SPRM6/7 follow a title as it plays ---------------
    task ptt_pulse(input [10:0] v);
    begin
        @(negedge clk); ptt_upd = 1; ptt_val = v;
        @(negedge clk); ptt_upd = 0;
    end
    endtask

    task run_s28;
        integer i;
    begin
        nav_ready = 1; vm_restart; wait_idle;
        for (i = 0; i < 16; i = i + 1) `VM_GPRM(dut, i) = 16'd0;
        wr_cmd(0, 64'h6100000100860000);   // g1 = SPRM6
        wr_cmd(1, 64'h6100000200870000);   // g2 = SPRM7
        nr_pre = 2; nr_post = 0; nr_cell = 0; cell_count = 8'd3;
        menu_active = 0;
        if (dut.sprm6 !== 16'd0 || dut.sprm7 !== 16'd1) fail("S28: mount values != 0 / 1");
        // (a) a title PGC load: SPRM6 = its PGCN, already set for its own PRE
        dut.vm_dom = 2'd3; cur_pgcn = 16'd7;
        clear_actions; pulse_loaded; wait_idle;
        if (dut.sprm6 !== 16'd7) begin fail("S28a: SPRM6 != the title PGCN"); $display("  sprm6=%0d", dut.sprm6); end
        if (`VM_GPRM(dut, 1) !== 16'd7) begin fail("S28a: the PRE read SPRM6 != its own PGCN"); $display("  g1=%0d", `VM_GPRM(dut, 1)); end
        // (c) the reader's part, at rest
        ptt_pulse(11'd3); wait_idle;
        if (dut.sprm7 !== 16'd3) begin fail("S28c: SPRM7 != the reader's part"); $display("  sprm7=%0d", dut.sprm7); end
        // (d) a part arriving with the next load: that PGC's PRE reads the OLD part
        cur_pgcn = 16'd8;
        @(negedge clk); pgc_loaded = 1; ptt_upd = 1; ptt_val = 11'd5;
        @(negedge clk); pgc_loaded = 0; ptt_upd = 0;
        wait_idle;
        if (`VM_GPRM(dut, 2) !== 16'd3) begin fail("S28d: the PRE read the part that arrived with its load"); $display("  g2=%0d", `VM_GPRM(dut, 2)); end
        if (dut.sprm7 !== 16'd5) begin fail("S28d: the held part never landed"); $display("  sprm7=%0d", dut.sprm7); end
        if (`VM_GPRM(dut, 1) !== 16'd8) fail("S28d: SPRM6 != the second title PGCN");
        // (b) a menu PGC load leaves SPRM6; (e) a part in a menu is ignored
        dut.vm_dom = 2'd2; menu_active = 1; cur_pgcn = 16'd9;
        clear_actions; pulse_loaded; wait_idle;
        if (dut.sprm6 !== 16'd8) begin fail("S28b: a menu load changed SPRM6"); $display("  sprm6=%0d", dut.sprm6); end
        if (`VM_GPRM(dut, 2) !== 16'd5) fail("S28b: the menu's PRE did not see the title's part");
        ptt_pulse(11'd9); wait_idle;
        if (dut.sprm7 !== 16'd5) begin fail("S28e: a part outside a title changed SPRM7"); $display("  sprm7=%0d", dut.sprm7); end
        // (f) back in a title, a cell no PTT entry names: 0, as libdvdnav writes
        dut.vm_dom = 2'd3; menu_active = 0;
        ptt_pulse(11'd0); wait_idle;
        if (dut.sprm7 !== 16'd0) begin fail("S28f: a part of 0 was not stored"); $display("  sprm7=%0d", dut.sprm7); end
        $display("S28 SPRM6/7 follow a title as it plays PASS");
    end
    endtask

    // ---------------- [S27] chapter skip at the TITLE's edge -----------------
    // The reader decides the edge and pulses key_chedge (its own bench is
    // iso_reader_chapedge_tb); here the VM's half. A title is playing
    // (menu_active = 0) and the reader is STREAMING, not waiting - which is
    // why a chain that ends without a jump must not pulse vm_adv.
    task edge_key(input dir);
    begin
        @(negedge clk); key_chedge = 1; key_chedge_dir = dir;
        @(negedge clk); key_chedge = 0;
    end
    endtask

    // Isolation for the "nothing happens" arms: if a mutation made one jump,
    // answer it so the VM is back in V_IDLE before the next arm starts.
    task s27_recover;
    begin
        if (saw_jump) begin nr_pre = 0; nr_post = 0; pulse_loaded; wait_idle; end
    end
    endtask

    task run_s27;
    begin
        nav_ready = 0; vm_restart; wait_idle;
        menu_active = 0; enable = 1;
        cur_vts = 8'd5; cur_pgcn = 16'd2; cur_cell = 8'd2; cell_count = 8'd3;
        next_pgcn = 16'd0; prev_pgcn = 16'd0; goup_pgcn = 16'd0;

        // V1: Next, POST = JumpSS VMGM menu 2 -> that jump, IMMEDIATE (a user
        // chain: vm_from_wait = 0, so the reader does not tail-drain it).
        wr_cmd(0, 64'h3006000000420000);
        nr_pre = 0; nr_post = 1; nr_cell = 0;
        clear_actions; edge_key(1'b1); wait_settled;
        if (!saw_jump || cap_jdom !== 2'd1) fail("S27-V1: Next did not run POST's JumpSS");
        else if (cap_natural !== 1'b0)      fail("S27-V1: the POST jump sampled natural (must be immediate)");
        else $display("  ok  S27 V1 Next runs POST, immediate");
        nr_post = 0; pulse_loaded; wait_idle;

        // V2: Next, POST falls through (a Set only), next_pgcn = 9 -> LinkNextPGC
        wr_cmd(0, 64'h71000004DEAD0000);         // g4 = 0xDEAD
        nr_pre = 0; nr_post = 1; next_pgcn = 16'd9;
        clear_actions; edge_key(1'b1); wait_settled;
        if (!saw_jump || cap_jdom !== 2'd3 || cap_jpgcn !== 16'd9 || cap_jvts !== 8'd5)
            fail("S27-V2: POST fall-through did not follow next_pgcn 9 in VTS 5");
        else if (cap_natural !== 1'b0) fail("S27-V2: the next_pgcn jump sampled natural");
        else $display("  ok  S27 V2 POST fall-through follows next_pgcn");
        nr_post = 0; next_pgcn = 16'd0; pulse_loaded; wait_idle;

        // V3: Next, POST falls through, next_pgcn = 0 -> nothing at all
        wr_cmd(0, 64'h71000004DEAD0000);
        nr_pre = 0; nr_post = 1; next_pgcn = 16'd0;
        clear_actions; edge_key(1'b1); wait_settled;
        if (saw_jump || saw_seek) fail("S27-V3: a fall-through with no next_pgcn moved");
        else if (saw_adv)         fail("S27-V3: the fall-through pulsed vm_adv (reader is streaming)");
        else $display("  ok  S27 V3 fall-through, no next_pgcn: strict no-op");
        s27_recover;

        // V4: Next, POST = Exit -> a strict no-op (libdvdnav: a stopped VM is a
        // failed next_pg_search, playback continues)
        wr_cmd(0, 64'h3001000000000000);
        nr_pre = 0; nr_post = 1;
        clear_actions; edge_key(1'b1); wait_settled;
        if (saw_jump || saw_seek) fail("S27-V4: Exit in POST moved");
        else if (saw_adv)         fail("S27-V4: Exit in POST pulsed vm_adv");
        else $display("  ok  S27 V4 Exit in POST: strict no-op");
        s27_recover;

        // V5: Prev, prev_pgcn = 4 -> jump to PGC 4 at its LAST program
        nr_pre = 0; nr_post = 0; prev_pgcn = 16'd4;
        clear_actions; edge_key(1'b0); wait_settled;
        if (!saw_jump || cap_jdom !== 2'd3 || cap_jvts !== 8'd5 ||
            cap_jpgcn !== 16'd4 || cap_jpgn !== 8'hFF)
            fail("S27-V5: Prev did not jump to prev_pgcn 4, pgn 0xFF");
        else if (cap_natural !== 1'b0) fail("S27-V5: the Prev jump sampled natural");
        else $display("  ok  S27 V5 Prev -> prev_pgcn at its last program");
        prev_pgcn = 16'd0; pulse_loaded; wait_idle;

        // V6: a menu is up -> the key is ignored (POST would be the MENU's)
        wr_cmd(0, 64'h3006000000420000);
        nr_pre = 0; nr_post = 1; menu_active = 1;
        clear_actions; edge_key(1'b1); wait_settled;
        if (saw_jump || saw_seek || saw_adv) fail("S27-V6: the edge key acted in a menu");
        else $display("  ok  S27 V6 ignored while a menu is up");
        menu_active = 0;
        s27_recover;

        // V7: Next with NO POST block, next_pgcn = 6 -> straight to next_pgcn
        nr_pre = 0; nr_post = 0; next_pgcn = 16'd6;
        clear_actions; edge_key(1'b1); wait_settled;
        if (!saw_jump || cap_jdom !== 2'd3 || cap_jpgcn !== 16'd6)
            fail("S27-V7: no-POST Next did not follow next_pgcn 6");
        else if (cap_natural !== 1'b0) fail("S27-V7: the next_pgcn jump sampled natural");
        else $display("  ok  S27 V7 no POST: follows next_pgcn");
        next_pgcn = 16'd0; pulse_loaded; wait_idle;

        // V8: the mask is the edge chain's alone. After a masked no-op chain
        // (V3's shape), the reader's next ordinary wait - a cell command with
        // no command - must still get its vm_adv verdict.
        wr_cmd(0, 64'h71000004DEAD0000);
        nr_pre = 0; nr_post = 1; nr_cell = 0;
        clear_actions; edge_key(1'b1); wait_idle;
        clear_actions;
        @(negedge clk); vm_cell_cmd = 1; cell_cmd_nr = 8'd0;
        @(negedge clk); vm_cell_cmd = 0;
        wait_idle;
        if (!saw_adv) fail("S27-V8: a cell-command verdict was masked after an edge chain");
        else $display("  ok  S27 V8 vm_adv mask released after the edge chain");
        nr_post = 0;
        $display("S27 chapter skip at the title edge (POST / next_pgcn / prev_pgcn) PASS");
    end
    endtask

    // ========================================================================
    // S29: a mount lands in the middle of a running handler (docs/firmware_model.md 4m).
    // The program is firmware, so the wrapper cannot reset it mid-command: vm_fw_port
    // drops its writes until it claims again, and it starts from a cleared state. A block
    // of sixteen SetGPRMs and a JumpTT is interrupted at 40 points across its run; the old
    // block's jump must never escape after the mount, and no GPRM or SPRM may survive.
    task run_s29;
        integer d, i, n_mid; reg bad;
    begin
        for (i = 0; i < 16; i = i + 1)
            wr_cmd(i[7:0], {24'h710000, 4'h0, i[3:0], 16'hBEE0 + i[15:0], 16'h0000});
        wr_cmd(8'd16, 64'h3002000000070000);              // JumpTT 7
        n_mid = 0; bad = 0;
        for (d = 0; d < 40 && !bad; d = d + 1) begin
            vm_restart; wait_idle;
            nr_pre = 8'd17; nr_post = 0; nr_cell = 0;
            clear_actions; pulse_loaded;
            repeat (4000 + d * 120) @(negedge clk);   // a pass takes ~2,300 to see it
            if (`VM_GPRM(dut, 0) === 16'hBEE0 && !saw_jump) n_mid = n_mid + 1;
            @(negedge clk); start = 1; clear_actions;
            @(negedge clk); start = 0;
            wait_idle;
            repeat (2000) @(negedge clk);
            if (saw_jump) bad = 1;
            for (i = 0; i < 16; i = i + 1) if (`VM_GPRM(dut, i) !== 16'd0) bad = 1;
            if (`VM_SPRM(dut, 4) !== 16'd1) bad = 1;
        end
        if (n_mid < 10 && !bad) fail("S29: the mounts did not land inside the handler (vacuous)");
        if (bad) fail("S29: an interrupted handler leaked past a mount");
        else $display("  ok  S29 a mount in mid-handler: %0d of 40 landed inside it, nothing leaked", n_mid);
        nr_pre = 0;
    end
    endtask

    // ========================================================================
    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);

        if (!$test$plusargs("only=29")) begin     // +only=29: the mount arm alone (run_vm_ab.sh)
        part1;
        $display("PART 1: %0d fixture cases run", n_cases);
        part2;
        run_s25;
        run_s26;
        run_s27;
        run_s28;
        part3;
        end
        run_s29;

        if (errors == 0) $display("ALL TESTS PASS (dvd_vm_tb)");
        else             $display("%0d ERRORS (dvd_vm_tb)", errors);
        $finish;
    end

endmodule
