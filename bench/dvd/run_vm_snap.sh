#!/usr/bin/env bash
# run_vm_snap.sh -- the VM state snapshot (dvd/vm_snap.sv + dvd_vm's E_SNAP;
# docs/nav_engine.md "State snapshot"). Save states, step 2.
#
#   GREEN  bench/dvd/vm_snap_tb.sv: arms [absent] [empty] [req] [words] [nochange]
#          [pos] [reread] [busy], the restore's [refuse] [load] [pending] [land], and the
#          OSD rows' [ui] [menusoff] (save states step 4) all PASS --
#          the VM (firmware, on the player CPU) and vm_snap together
#          tools/check_vm_snap_wiring.py: the emu.sv / dvd_vm / nav_dsi / qsf /
#          dvd_ctl.cpp seams (emu.sv has no bench)
#   RED    (--red) every mutation of dvd/vm_snap.sv must fail EXACTLY the arms listed
#          beside it, and the wiring check must catch each wiring mutation.
#
# The VM's own side -- a snapshot changes nothing the VM does, its words equal the
# microcode emulator's, and the firmware / wrapper arms -- is bench/dvd/run_vm_ab.sh. The
# Main's side is main/tests/run_tests.sh (dvd_ctl_test [6]..[11], ctl-vs-* arms).
#
# vvp exits 0 on a bench that only prints FAIL, so the verdict is the bench's own
# PASS/FAIL lines plus its RESULT marker, never the exit code alone.
set -u
cd "$(dirname "$0")/../.."
fail=0
TB=bench/dvd/vm_snap_tb.sv
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
OUT="$tmp"; JOBS=${JOBS:-10}
source bench/dvd/par_arms.sh        # the mutants run side by side, each in its own directory

# sim <vm_snap.sv> -> prints the sorted FAIL arm list ("-" when none), or BUILD/NOVERDICT
sim() {
    local dut=$1 log="$tmp/log"
    if ! iverilog -g2012 -I dvd -o "$tmp/sim" dvd/dvd_vm.sv "$dut" "$TB" > "$tmp/build" 2>&1; then
        echo BUILD; return; fi
    vvp "$tmp/sim" > "$log" 2>&1
    if ! grep -q "^RESULT: " "$log"; then echo NOVERDICT; return; fi
    local arms; arms=$(grep -oE '^FAIL \[[a-z]+\]' "$log" | sed 's/FAIL \[\(.*\)\]/\1/' | sort -u | tr '\n' ' ')
    echo "${arms:--}"
}

echo "== GREEN"
iverilog -g2012 -I dvd -o "$tmp/g" dvd/dvd_vm.sv dvd/vm_snap.sv "$TB" && vvp "$tmp/g" > "$tmp/glog" 2>&1
if grep -q "^RESULT: PASS" "$tmp/glog" && ! grep -q "^FAIL" "$tmp/glog"; then
    echo "  PASS vm_snap_tb"; grep "^PASS \[" "$tmp/glog" | sed 's/^/      /'
else
    echo "  FAIL vm_snap_tb"; tail -20 "$tmp/glog" | sed 's/^/      /'; fail=1
fi
if python3 tools/check_vm_snap_wiring.py > "$tmp/wlog" 2>&1; then
    echo "  PASS check_vm_snap_wiring"
else
    echo "  FAIL check_vm_snap_wiring"; grep FAIL "$tmp/wlog" | sed 's/^/      /'; fail=1
fi

if [ "${1:-}" = "--red" ]; then
    echo "== RED (RTL: each must fail exactly its arms)"
    # mut <name> <expected arms, space separated> <old> <new> [<old2> <new2>]
    mut() { par mut1 "$@"; }
    mut1() {
        local name=$1 want=$2 tmp; shift 2; tmp=$(mktemp -d "$OUT/m.XXXXXX")
        python3 - "$tmp/m.sv" "$@" <<'PYEOF'
import sys
dst, *pairs = sys.argv[1:]
s = open('dvd/vm_snap.sv').read()
for old, new in zip(pairs[0::2], pairs[1::2]):
    if s.count(old) != 1:
        sys.exit(f'anchor count {s.count(old)} != 1: {old!r}')
    s = s.replace(old, new)
open(dst, 'w').write(s)
PYEOF
        if [ $? != 0 ]; then echo "  FAIL $name: mutation did not apply -- its arm is VOID"; fail=1; return; fi
        local got; got=$(sim "$tmp/m.sv"); got=$(echo "$got" | xargs)
        if [ "$got" = "$want" ]; then echo "  ok   $name -> [$got]"
        else echo "  FAIL $name: failed [$got], must fail exactly [$want]"; fail=1; fi
    }
    mut "S1 command decoded on its low byte"     "absent" \
        "active <= (io_din == CMD);" "active <= (io_din[7:0] == CMD[7:0]);"
    # (the VM takes the re-fired request once more after the transaction, so the words are whole)
    mut "S2 request fires mid-transaction"       "req" \
        "if (!io_enable && req_l && !rbusy) begin" "if (req_l && !rbusy) begin"
    mut "S3 len one short"                       "busy req words" \
        "len  <= {1'b0, wa};" "len  <= {1'b0, wa} - 8'd1;"
    mut "S4 seq never moves"                     "busy req" \
        "cp <= 1'b0; busy <= 1'b0; seq <= seq + 16'd1;" "cp <= 1'b0; busy <= 1'b0; seq <= seq;"
    mut "S5 has_video stuck at 1"                "pos" \
        "p_video <= |first_ref_ea;" "p_video <= 1'b1;"
    mut "S6 freshness survives a flush"          "pos" \
        "if (pos_clr)         fresh <= 1'b0;" "if (1'b0)            fresh <= 1'b0;"
    # S7 also corrupts the reference blob the restore arms read back, and [wb]'s read
    mut "S7 no read-ahead restart"               "reread wb words" \
        "begin dout_r <= pos_q; raddr <= 7'd0; end" "begin dout_r <= pos_q; end"
    mut "S8 a busy buffer streamed"              "busy" \
        "left   <= busy ? 8'd0 : len;" "left   <= len;"
    mut "S9 position latched live, not at done"  "pos" \
        "8'd5, 8'd6, 8'd7, 8'd8, 8'd9," "8'd5: dout_r <= nv_pck_lbn[31:16]; 8'd6: dout_r <= nv_pck_lbn[15:0]; 8'd7, 8'd8, 8'd9,"
    mut "S9b a NAV pack inside the copy"         "pos" \
        "else if (pos_commit || pos_clr) cp_w <= 5'd5;" "else if (1'b0) cp_w <= 5'd5;"
    mut "S9c busy drops before the copy is done" "pos" \
        "p_armed <= hl_armed_in;" "p_armed <= hl_armed_in; busy <= 1'b0; seq <= seq + 16'd1;" \
        "cp <= 1'b0; busy <= 1'b0; seq <= seq + 16'd1;" "cp <= 1'b0; busy <= 1'b0;"
    mut "S9d the position read one word late"    "pos" \
        "raddr <= {2'b11, bcnt[4:0] + 5'd1};" "raddr <= {2'b11, bcnt[4:0]};"
    mut "S10 words past len not zero"            "busy" \
        "end else dout_r <= 16'd0;
                endcase" "end else dout_r <= q;
                endcase"
    # ---- the restore (save states step 3) ----
    # The restore arms share one VM in sequence: a blob wrongly ACCEPTED in [refuse] is
    # really applied, so the restore count [load] checks (and the landing count [land]
    # checks, one restore behind) moves with it. Those extra arms are this mutation's own consequence.
    mut "S11 the checksum is never checked"      "land load refuse" \
        "else if (h_acc != 16'd0)        verdict <= 3'd5;" "else if (1'b0)                  verdict <= 3'd5;"
    mut "S12 a refused format still restores"    "land load refuse" \
        "else if (!h_fok)                verdict <= 3'd3;" "else if (!h_fok)                begin verdict <= 3'd3; rbusy <= 1'b1; restore_req <= 1'b1; end"
    mut "S13 a load overwrites a pending blob"   "pending" \
        "if (bcnt >= 8'd8 && h_cnt < WORDS && !rbusy && !busy) begin" "if (bcnt >= 8'd8 && h_cnt < WORDS && !busy) begin"
    mut "S14 the VM reads the host's address"    "load" \
        "q <= buf_m[rbusy ? rst_ra : raddr];" "q <= buf_m[raddr];"
    mut "S15 applied restores not counted"       "load" \
        "rbusy <= 1'b0; verdict <= 3'd2; rcount <= rcount + 5'd1;" "rbusy <= 1'b0; verdict <= 3'd2; rcount <= rcount;"
    # ---- the exact landing (§10) ----
    # S16/S19/S41 also fail [keep]: keep_sel follows the landing (an HLI ends it only once the
    # seek has fired), so an early seek or a refused load moves it with them
    mut "S16 the seek fires before the NAV pack" "keep land" \
        "else if (pos_commit || (video_live && !live_d)) begin" "else begin"
    mut "S21 no picture fallback"                "land" \
        "else if (pos_commit || (video_live && !live_d)) begin" "else if (pos_commit) begin"
    mut "S17 a menu landing seeks"               "land" \
        "RS_LOAD: if (pgc_loaded) rs <= menu_active ? RS_IDLE : RS_LIVE;" "RS_LOAD: if (pgc_loaded) rs <= RS_LIVE;"
    mut "S18 another load does not abandon it"   "land" \
        "default: if (pgc_loaded) rs <= RS_IDLE;    // something else loaded first" "default: if (1'b0) rs <= RS_IDLE;"
    mut "S40 a new load leaves the last landing's seek armed" "land" \
        "if (mount || ld_new || (rs" "if (mount || (rs"
    mut "S41 the give-up counts clocks, not ticks" "keep land" \
        "if (tick && rs != RS_IDLE)" "if (rs != RS_IDLE)"
    mut "S42 the landing is never given up"      "land" \
        "if (tick && rs != RS_IDLE)" "if (1'b0)"
    # S19: every LOAD carries the target word, so with it outside the sum every load
    # is refused, and every restore arm fails with it ([menusoff]'s "back on" load too)
    mut "S19 the target not under the checksum"  "keep land load menusoff pending refuse" \
        "8'd5: begin if (h_take) l_tm <= io_din;         h_acc <= h_acc + io_din; end" "8'd5: if (h_take) l_tm <= io_din;"
    mut "S20 the cell clock latched, not the PGC's" "pos" \
        "5'd13, 5'd14: cp_src = eltm;" "5'd13, 5'd14: cp_src = c_eltm;"

    # ---- the OSD's Save State rows (save states step 4) ----
    mut "S22 the slot read live, not at the press" "ui" \
        "if (ui_save | ui_load) begin slot_l <= ui_slot; auto_l <= ui_auto; end" "begin slot_l <= ui_slot; auto_l <= ui_auto; end"
    mut "S23 a load press counted as a save"     "ui" \
        "if (ui_load) ld_n <= ld_n + 2'd1;" "if (ui_load) sv_n <= sv_n + 2'd1;"
    # [ui] runs with enable on, so a constant 1 only shows once Disc Menus goes off
    mut "S24 vm_en not reported"                 "menusoff" \
        "8'd2: dout_r <= {busy_s, vm_en, slot_l, ld_n, sv_n, len[6:0]};" "8'd2: dout_r <= {busy_s, 1'b1, slot_l, ld_n, sv_n, len[6:0]};"
    mut "S25 a load with Disc Menus off accepted" "menusoff" \
        "else if (!vm_en)                verdict <= 3'd7;   // Disc Menus off: never taken" "else if (1'b0)                  verdict <= 3'd7;"

    mut "S38 the autosave flag read live"         "ui" \
        "8'd4: dout_r <= {verdict, rcount, 4'd0, auto_l, p_armed, p_fresh, p_video};" "8'd4: dout_r <= {verdict, rcount, 4'd0, ui_auto, p_armed, p_fresh, p_video};"
    mut "S39 the autosave flag never latched"     "ui" \
        "begin slot_l <= ui_slot; auto_l <= ui_auto; end" "begin slot_l <= ui_slot; auto_l <= 1'b0; end"

    # ---- the armed bit (the Main lands at the cell start: Mad Dog's hideout reticle) ----
    mut "S36 hl_armed never latched"             "armed" \
        "p_armed <= hl_armed_in;" "p_armed <= 1'b0;"
    mut "S37 hl_armed read live, not at done"    "armed" \
        "8'd4: dout_r <= {verdict, rcount, 4'd0, auto_l, p_armed, p_fresh, p_video};" "8'd4: dout_r <= {verdict, rcount, 4'd0, auto_l, hl_armed_in, p_fresh, p_video};"

    # ---- the restored highlight (keep_sel -> nav_pci; Mad Dog's route menu) ----
    mut "S31 keep_sel never set"                 "keep" \
        "keep_sel <= 1'b1; own_pgc <= 1'b0;" "keep_sel <= 1'b0; own_pgc <= 1'b0;"
    mut "S32 an HLI before the seek takes it"    "keep" \
        "end else if (hli_arm && own_pgc && rs == RS_IDLE)" "end else if (hli_arm && own_pgc)"
    mut "S33 a later PGC does not end it"        "keep" \
        "if (own_pgc) keep_sel <= 1'b0;   // a later PGC: not the landing's" "if (1'b0) keep_sel <= 1'b0;"
    mut "S34 the restore's own PGC ends it"      "keep" \
        "if (own_pgc) keep_sel <= 1'b0;   // a later PGC: not the landing's" "keep_sel <= 1'b0;"
    mut "S35 a mount does not end it"            "keep" \
        "end else if (mount) begin
            keep_sel <= 1'b0; own_pgc <= 1'b0;" "end else if (1'b0) begin
            keep_sel <= 1'b0; own_pgc <= 1'b0;"

    # ---- the Audio / Subtitle write-back (dvd_vm.sv) ----
    vmmut() { par vmmut1 "$@"; }
    vmmut1() {   # like mut1, on dvd/dvd_vm.sv
        local name=$1 want=$2 old=$3 new=$4 tmp; tmp=$(mktemp -d "$OUT/m.XXXXXX")
        python3 - "$tmp/v.sv" "$old" "$new" <<'PYEOF'
import sys
dst, old, new = sys.argv[1:]
s = open('dvd/dvd_vm.sv').read()
if s.count(old) != 1: sys.exit(f'anchor count {s.count(old)} != 1')
open(dst, 'w').write(s.replace(old, new))
PYEOF
        [ $? != 0 ] && { echo "  FAIL $name: mutation did not apply"; fail=1; return; }
        local log="$tmp/vlog" arms
        if ! iverilog -g2012 -I dvd -o "$tmp/vsim" "$tmp/v.sv" dvd/vm_snap.sv "$TB" > "$tmp/vb" 2>&1; then arms=BUILD
        else vvp "$tmp/vsim" > "$log" 2>&1
             arms=$(grep -oE '^FAIL \[[a-z]+\]' "$log" | sed 's/FAIL \[\(.*\)\]/\1/' | sort -u | tr '\n' ' ' | xargs); fi
        if [ "${arms:--}" = "$want" ]; then echo "  ok   $name -> [$arms]"
        else echo "  FAIL $name: failed [${arms:--}], must fail exactly [$want]"; fail=1; fi
    }
    vmmut "S26 the audio write-back dropped" "wb" \
        "if (ast_set) sprm1 <= {8'd0, ast_set_val};" "if (1'b0) sprm1 <= {8'd0, ast_set_val};"
    vmmut "S27 the subtitle write-back dropped" "wb" \
        "if (spst_set) sprm2 <= {8'd0, spst_set_val};" "if (1'b0) sprm2 <= {8'd0, spst_set_val};"

    join

    echo "== RED (wiring: the checker must catch each)"
    python3 tools/check_vm_snap_wiring.py --red || fail=1
fi

[ $fail = 0 ] && echo "run_vm_snap: ALL PASS" || { echo "run_vm_snap: FAILURES"; exit 1; }
