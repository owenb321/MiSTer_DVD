#!/usr/bin/env bash
# run_chap_edge.sh — Next/Prev chapter at the TITLE EDGE (audit item 7).
#
# With Disc Menus on, a chapter burst with nowhere left to go in the title is
# handed to the VM instead of clamping (libdvdnav vm_jump_next_pg/prev_pg):
#   Next from the last chapter      -> the VM runs the PGC's POST
#   Prev at the start of chapter 1  -> the VM follows prev_pgcn to its LAST
#                                      program (a prev_pgcn naming this PGC, or
#                                      0, restarts chapter 1 as before)
# See docs/dvd_nav.md "Chapter skip at the title's edges".
#
# GREEN: iso_reader_chapedge_tb (the reader side, arms A-L)
#        dvd_vm_tb              (the VM side, S27 arms V1-V7)
#        + the chapter/PTT regressions that share the resolve path:
#          iso_reader_chapter_tb, iso_reader_ptt_tb, iso_reader_linkptt_tb,
#          iso_reader_autoptt_tb
#        + tools/check_chap_edge_wiring.py --red (the emu.sv seam)
# RED  : sed-mutated copies of the RTL. Each must fail exactly its own arms.
#   reader (iso_reader_chapedge_tb):
#     R1 no-gr-emit   : CH_GR legacy branch never emits      -> A D E J
#     R2 no-vm-gate   : emits with Disc Menus off            -> B
#     R3 overshoot    : an overshooting Next is an edge      -> C
#     R4 no-self      : prev_pgcn == this PGC is followed    -> F
#     R5 no-prev0     : prev_pgcn == 0 is followed           -> G
#     R6 no-dec       : one Prev mid-chapter 1 is an edge    -> H
#     R7 no-sentinel  : pgn 0xFF is not "the last program"   -> I
#     R8 no-arm       : single-chapter titles never arm      -> J
#     R9 no-r-emit    : CH_R (no PTT table) never emits      -> K L
#   VM (dvd_vm_tb, S27 arms; any non-S27 failure reads as X):
#     N1 natural      : the edge chain is tagged natural     -> V1 V2 V7
#     N2 no-mask      : the chain's no-op pulses vm_adv      -> V3 V4
#     N3 no-next      : a fall-through ignores next_pgcn     -> V2 V7
#     N4 first-pg     : Prev lands on prev_pgcn's FIRST pg   -> V5
#     N5 in-menu      : the key acts while a menu is up      -> V6
#     N6 mask-stuck   : usr_edge never clears                -> V8
#
# Usage: bench/dvd/run_chap_edge.sh [--red]
set -u
cd "$(dirname "$0")/../.."
RED=0; [ "${1:-}" = "--red" ] && RED=1
RD="dvd/dvd_iso_reader.sv"
VM="dvd/dvd_vm.sv"
OUT=".sim/chap_edge"; mkdir -p "$OUT"
fail=0
source bench/dvd/par_arms.sh

# run <name> <pass-string> <tb> <rtl...>
run() {
    local name=$1 pass=$2 tb=$3; shift 3
    if iverilog -g2012 -y dvd -Y .sv -o "$OUT/$name" "$@" "$tb" 2>"$OUT/$name.build"; then
        if timeout 900 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1 && grep -q "$pass" "$OUT/$name.log"; then
            echo "  PASS $name"
        else
            echo "  FAIL $name"; grep -E "FAIL|TIMEOUT" "$OUT/$name.log" | head -20; fail=1
        fi
    else
        echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head -20; fail=1
    fi
}

echo "== GREEN =="
par run chapedge "ISO_READER_CHAPEDGE_TB: ALL TESTS PASSED" bench/dvd/iso_reader_chapedge_tb.sv $RD
par run vm       "ALL TESTS PASS (dvd_vm_tb)"               bench/dvd/dvd_vm_tb.sv $VM
par run chapter  "ISO_READER_CHAPTER_TB: ALL TESTS PASSED"  bench/dvd/iso_reader_chapter_tb.sv $RD
par run ptt      "ISO_READER_PTT_TB: ALL TESTS PASSED"      bench/dvd/iso_reader_ptt_tb.sv $RD
par run linkptt  "ALL TESTS PASSED"                         bench/dvd/iso_reader_linkptt_tb.sv $RD
par run autoptt  "ISO_READER_AUTOPTT_TB: ALL TESTS PASSED"  bench/dvd/iso_reader_autoptt_tb.sv $RD
join
grep -E 'PASS$' "$OUT/chapedge.log" | sed 's/^/    /'
grep -E '^ *(ok|PASS).*S27' "$OUT/vm.log" | sed 's/^/    /'
# emu.sv has no bench: the reader -> VM seam is read out of the file
if python3 tools/check_chap_edge_wiring.py --red > "$OUT/wiring.log" 2>&1; then
    echo "  PASS check_chap_edge_wiring (+ its red self-test)"
else
    echo "  FAIL check_chap_edge_wiring"; sed 's/^/      /' "$OUT/wiring.log"; fail=1
fi

if [ $RED -eq 1 ]; then
    echo "== RED (each mutation must fail exactly its arms) =="
    # mutate <name> <rtl> <tb> <arm-regex> <expected arms> <sed-expr>
    mutate() {
        local name=$1 rtl=$2 tb=$3 rx=$4 want=$5 expr=$6
        local src="$OUT/$name.sv" out="" defs=()
        if [ "${fw:-}" ]; then              # fw=<file in dvd/fw>: a firmware mutant
            src="$RD"
            out=$(bench/dvd/fw_mut.sh "$OUT/$name.fw" "$fw" "$expr") \
                || { echo "  FAIL $name: firmware mutant not built"; fail=1; return; }
            mapfile -t defs <<< "$out"
        else
            sed "$expr" "$rtl" > "$src"
            if cmp -s "$rtl" "$src"; then
                echo "  FAIL $name: the sed matched nothing (mutation is stale)"; fail=1; return
            fi
        fi
        if ! iverilog -g2012 ${defs[@]+"${defs[@]}"} -y dvd -Y .sv -o "$OUT/$name" "$src" "$tb" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -oE "^FAIL $rx" "$OUT/$name.log" | awk '{print $2}' | sed 's/:$//' \
              | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    RTB=bench/dvd/iso_reader_chapedge_tb.sv
    RX='[A-L]'
    par mutate R1_no_gr_emit  $RD $RTB "$RX" "A D E J" \
        "s/^                    if (chap_edge_go) begin/                    if (1'b0) begin/"
    par mutate R2_no_vm_gate  $RD $RTB "$RX" "B" \
        "s/wire       chap_edge_go  = vm_mode \&\&/wire       chap_edge_go  = 1'b1 \&\&/"
    par mutate R3_overshoot   $RD $RTB "$RX" "C" \
        "s/chap_nx_edge  = chap_dir_l \&\& !(chap_best + 7'd1 < cmd_nr_pgm\[6:0\]);/chap_nx_edge  = chap_dir_l \&\& (chap_next_sum > {1'b0, chap_last});/"
    par mutate R4_no_self     $RD $RTB "$RX" "F" \
        "s/ \&\& (prev_pgcn != cur_pgcn)//"
    par mutate R5_no_prev0    $RD $RTB "$RX" "G" \
        "s/(prev_pgcn != 16'd0) \&\& (prev_pgcn != cur_pgcn)/(prev_pgcn != cur_pgcn)/"
    par mutate R6_no_dec      $RD $RTB "$RX" "H" \
        "s/(chap_best == 7'd0) \&\& (chap_dec != 5'd0) \&\&/(chap_best == 7'd0) \&\&/"
    # the program map's walk is firmware (phase 3 job 2): both of its copies
    fw=rd_walk.h par mutate R7_no_sentinel $RD $RTB "$RX" "I" \
        "s/ || (k->jpgn == 0xFFu \&\& \(last\|n == 1u\))//"
    par mutate R8_no_arm      $RD $RTB "$RX" "J" \
        "s/ || (vm_mode \&\& cmd_nr_pgm != 8'd0)//"
    par mutate R9_no_r_emit   $RD $RTB "$RX" "K L" \
        "s/^                end else if (chap_edge_go) begin/                end else if (1'b0) begin/"

    join
    # VM: dvd_vm_tb prints "FAIL: S27-Vn: ..." for its own arms; any OTHER
    # failure (another scenario disturbed) reads as X, so a mutation that
    # leaks outside S27 cannot pass as "exactly its arms".
    mutate_vm() {
        local name=$1 want=$2 expr=$3
        local src="$OUT/$name.sv"
        if [ -n "$expr" ]; then
            sed "$expr" "$VM" > "$src"
            if cmp -s "$VM" "$src"; then
                echo "  FAIL $name: the sed matched nothing (mutation is stale)"; fail=1; return
            fi
        else
            cp "$VM" "$src"            # a firmware arm: the mutation is in $VMDEFS' image
        fi
        if ! iverilog -g2012 -o "$OUT/$name" ${VMDEFS[@]+"${VMDEFS[@]}"} "$src" bench/dvd/dvd_vm_tb.sv 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -E '^FAIL:' "$OUT/$name.log" \
              | sed -E 's/^FAIL: S27-(V[0-9]+):.*/\1/; t; s/.*/X/' \
              | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    # The VM is firmware (dvd/fw/vm.h, docs/firmware_model.md 4m): the chain itself is
    # tools/vm_host.py MUT arms, built by fw_mut.sh; the vm_adv mask stays wrapper RTL.
    mutate_uc() {   # $1 name, $2 expected arms, $3 the arm
        local out VMDEFS=()
        if ! out=$(bench/dvd/fw_mut.sh ".sim/chap_edge_fw/$1" vm.h "@$3" 2>"$OUT/$1.asm"); then
            echo "  FAIL $1: arm $3 not built (stale, or a build error)"; fail=1; return
        fi
        mapfile -t VMDEFS <<< "$out"
        mutate_vm "$1" "$2" ""
    }
    par mutate_uc N1_natural    "V1 V2 V7" chnat
    par mutate_vm N2_no_mask    "V3 V4"    "s/vm_adv_q <= !flags\[UFL_USR\];/vm_adv_q <= 1'b1;/"
    par mutate_uc N3_no_next    "V2 V7"    chnext
    par mutate_uc N4_first_pg   "V5"       chfirst
    par mutate_uc N5_in_menu    "V6"       chmenu
    par mutate_uc N6_mask_stuck "V8"       usrstuck
    join
fi

if [ $fail -eq 0 ]; then echo "RUN_CHAP_EDGE: PASS"; else echo "RUN_CHAP_EDGE: FAIL"; exit 1; fi
