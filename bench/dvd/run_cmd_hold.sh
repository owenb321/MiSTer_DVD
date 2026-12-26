#!/usr/bin/env bash
# run_cmd_hold.sh -- a title cell command waits for the displayed cell end while
# buttons are up (issue #176, docs/dvd_nav.md "A cell command with buttons up").
#
# GREEN: iso_reader_cmdhold_tb (the reader + dvd_vm, arms A1 A2 B C D E G H I P1-P4)
#        + the benches that share the drain gate and the cell-end dispatch:
#          iso_reader_celldur_tb, iso_reader_vm_tb, iso_reader_auddrain_tb,
#          iso_reader_stilloff_tb
#        + nav_pci_rejudge_tb (a window arms at its authored start; a window whose
#          PTS restarted is re-judged at the clock's re-anchor; arms a-e)
#        + tools/check_cmd_hold_wiring.py --red (the emu.sv seam: .cc_btns is
#          nav_pci's armed | pend, .vbuf_empty is the low-water mark, and the
#          nav_trace X0-X1 hooks)
#        bench/dvd/run_hli_window.sh --red (nav_pci_tb + the window sequences) is
#        the other gate nav_pci's promotion must keep green; run it too.
#        Bit-identity of every other reader bench with the hold tied off is
#        run_reader_regress.sh --baseline <main>; it is not repeated here.
# RED  : perl-mutated copies of the reader. Each must fail exactly its own arms.
#     R1 no-hold      : the cell end never holds              -> A1 A2 B C D E G H I P3
#                       (B rides on A2: a missed shot never reaches cell 1)
#     (H runs straight after G and counts commands from G's baseline, so any
#      mutation that breaks G also fails H.)
#     R2 no-buttons   : the hold ignores cc_btns              -> B
#     R3 jump-stale   : jump_go leaves the hold latched       -> D P4
#                       (the stale latch is still up when P4 starts)
#     R4 no-watchdog  : DRAIN_WD's timer never runs for it    -> E
#     R5 cache-only   : the hold waits for the cache only,    -> A1 A2 B E G H I P3
#                       not the VBUF
#     R6 vbuf-only    : the hold dispatches with the reader's -> C H
#                       cache still full (H's still is then
#                       served from an undrained cell)
#   the FIXED-command classifier (fx_mem / cmd_fixed_w):
#     R7 all-held     : nothing is fixed                      -> P1 P2
#     R8 tail-fixed   : LinkTailPGC classed as fixed          -> P3
#     R9 no-nr-guard  : an invalid cmd_nr reads fx_mem        -> G H P3 P4
#                       (P4's cell holds, so P3's sequence runs a cell late)
#     R10 set-fixed   : a Set (types 2-6) classed as fixed    -> C G H I
#                       (titles 4 and 5 carry Set cell commands)
#     R11 cond-fixed  : the compare op ignored                -> A1 A2 B D E
#     R13 dur-first   : the authored-duration still takes a   -> G H
#                       buttons-up video cell's end (the
#                       whole-second overshoot: VTS 15 cell 1)
#     R14 no-residual : after the drain, a still cell's        -> H
#                       unspent seconds are not served
#     R15 angle-out   : angle blocks excluded from the hold    -> I
#                       (hold1-12: Time Traveler unwinnable)
#     R16 sibling     : a continue verdict in an angle block   -> I
#                       plays the next ANGLE, not the cell after
#                       the block
#   the re-judge at a re-anchor (nav_pci, nav_pci_rejudge_tb):
#     N1 no-coherent  : a re-judged pending stays untrusted    -> b c e
#     N2 no-pre       : a re-judged pending keeps nxt_pre = 0  -> b e
#     N3 no-tol-guard : any pending is taken, however far      -> d
#                       behind the new clock
#     N4 tol-zero     : RJ_TOL = 0                             -> e
#     N5 lead-back    : windows arm 1 s before s_ptm (the      -> a c d
#                       retired EARLY_LEAD; d's pending then arms
#                       before the re-anchor)
#     N6 arm-at-once  : a commit past its start arms at once   -> b
#                       (dev-cellcmdhold5's rule)
#     N7 too-soon     : re-judge 255 cycles after the pulse    -> b d e
#                       (hold7-9), before the mirror's new clock
#                       has landed (the HIL race)
#
# Usage: bench/dvd/run_cmd_hold.sh [--red]
set -u
cd "$(dirname "$0")/../.."
RED=0; [ "${1:-}" = "--red" ] && RED=1
RD="dvd/dvd_iso_reader.sv"
TB="bench/dvd/iso_reader_cmdhold_tb.sv"
OUT=".sim/cmd_hold"; mkdir -p "$OUT"
fail=0
source bench/dvd/par_arms.sh

# run <name> <pass-string> <tb> <rtl...>
run() {
    local name=$1 pass=$2 tb=$3; shift 3
    if iverilog -g2012 -y dvd -Y .sv -o "$OUT/$name" "$@" "$tb" 2>"$OUT/$name.build"; then
        if timeout 900 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1 && grep -q "$pass" "$OUT/$name.log"; then
            echo "  PASS $name"
        else
            echo "  FAIL $name"; grep -E "FAIL|ERR|TIMEOUT" "$OUT/$name.log" | head -20; fail=1
        fi
    else
        echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head -20; fail=1
    fi
}

echo "== GREEN =="
par run cmdhold  "ISO_READER_CMDHOLD_TB: ALL TESTS PASSED" $TB $RD
par run celldur  "ALL TESTS PASSED"     bench/dvd/iso_reader_celldur_tb.sv $RD
par run vm       "ALL TESTS PASSED"     bench/dvd/iso_reader_vm_tb.sv $RD
par run auddrain "RESULT: PASS"         bench/dvd/iso_reader_auddrain_tb.sv $RD
par run stilloff "ISO_READER_STILLOFF_TB: ALL TESTS PASSED" bench/dvd/iso_reader_stilloff_tb.sv $RD
par run navrejudge "NAV_PCI_REJUDGE_TB: ALL TESTS PASSED" bench/dvd/nav_pci_rejudge_tb.sv dvd/nav_pci.sv
join
grep -E '^(A1|A2|B|C|D|E|F|G|H|I|P[1-4]) PASS' "$OUT/cmdhold.log" | sed 's/^/    /'
grep -E '^[a-e] PASS' "$OUT/navrejudge.log" | sed 's/^/    /'
# emu.sv has no bench: the seam is read out of the file
if python3 tools/check_cmd_hold_wiring.py --red > "$OUT/wiring.log" 2>&1; then
    echo "  PASS check_cmd_hold_wiring (+ its red self-test)"
else
    echo "  FAIL check_cmd_hold_wiring"; sed 's/^/      /' "$OUT/wiring.log"; fail=1
fi

if [ $RED -eq 1 ]; then
    echo "== RED (each mutation must fail exactly its arms) =="
    # mutate <name> <expected arms> <perl -0pe expression>
    mutate() {
        local name=$1 want=$2 expr=$3
        local src="$OUT/$name.sv" out="" defs=()
        if [ "${fw:-}" ]; then              # fw=<file in dvd/fw>: a firmware mutant
            src="$RD"
            out=$(bench/dvd/fw_mut.sh "$OUT/$name.fw" "$fw" "$expr") \
                || { echo "  FAIL $name: firmware mutant not built"; fail=1; return; }
            mapfile -t defs <<< "$out"
        else
            perl -0pe "$expr" "$RD" > "$src"
            if cmp -s "$RD" "$src"; then
                echo "  FAIL $name: the expression matched nothing (mutation is stale)"; fail=1; return
            fi
        fi
        if ! iverilog -g2012 ${defs[@]+"${defs[@]}"} -y dvd -Y .sv -o "$OUT/$name" "$src" "$TB" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 900 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -oE '^(A1|A2|B|C|D|E|F|G|H|I|P[1-4]) FAIL' "$OUT/$name.log" | awk '{print $1}' \
              | sort | tr '\n' ' ' | sed 's/ $//')
        want=$(echo "$want" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')
        if grep -q "ALL TESTS PASSED" "$OUT/$name.log"; then got="(none)"; fi
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    par mutate R1_no_hold     "A1 A2 B C D E G H I P3" 's/end else if \(cmd_hold_w\) begin/end else if (1'"'"'b0) begin/'
    par mutate R2_no_buttons  "B"           's/(cmd_hold_w = vm_mode && !menu_dom && )cc_btns &&/$1/'
    par mutate R3_jump_stale  "D P4"         's/vmw_cmd_pend <= 1'"'"'b0;\n(\s*jump_ack     <= 1'"'"'b1;)/$1/'
    par mutate R4_no_watchdog "E"           's/\(vmw_pgc_pend \|\| vmw_cmd_pend \|\| \(jump_pending/(vmw_pgc_pend || (jump_pending/'
    par mutate R5_cache_only  "A1 A2 B E G H I P3" 's/\(vmw_cmd_pend && ~vbuf_empty\)\)/(1'"'"'b0))/'
    par mutate R6_vbuf_only   "C H"         's/if \(strm_done && !blk_inflight && !cache_has_data && !tail_wait\)/if (strm_done \&\& !blk_inflight \&\& (!cache_has_data || vmw_cmd_pend) \&\& !tail_wait)/'
    par mutate R7_all_held    "P1 P2"       's/!fx_rd && \(cm_rd/(cm_rd/'
    # the FIXED-command classifier is firmware (phase 3 job 2: cmd_fixed, rd_walk.h)
    fw=rd_walk.h par mutate R8_tail_fixed "P3" 's/ && s != 13 / /'
    par mutate R9_no_nr_guard "G H P3 P4"      's/!fx_rd && \(cm_rd\[7:0\] <= cmd_nr_cell\)/!fx_rd/'
    fw=rd_walk.h par mutate R10_set_fixed "C G H I" 's/if ((b0 >> 5) == 0) return 1;/if ((b0 >> 5) != 1) return 1;/'
    fw=rd_walk.h par mutate R11_cond_fixed "A1 A2 B D E" 's/if (((b1 >> 4) \& 7u) != 0) return 0;//'
    par mutate R13_dur_first  "G H"         's/if \(dur_hold_w && !cmd_hold_w\) begin/if (dur_hold_w) begin/'
    par mutate R14_no_residual "H"          's/end else if \(vmw_cmd_pend && dur_hold_w\) begin/end else if (1'"'"'b0) begin/'
    par mutate R15_angle_out  "I"           's/cmd_hold_w = vm_mode && !menu_dom && cc_btns && !seamless_active &&/cmd_hold_w = vm_mode \&\& !menu_dom \&\& cc_btns \&\& !angle_active \&\& !seamless_active \&\&/'
    par mutate R16_sibling    "I"           's/wire \[7:0\] cell_after = angle_active \? \(block_last \+ 8.d1\) : \(cell_i \+ 8.d1\);/wire [7:0] cell_after = cell_i + 8'"'"'d1;/'
    # nav_pci mutations, scored on nav_pci_rejudge_tb's arms a-e
    nmutate() {
        local name=$1 want=$2 expr=$3
        local src="$OUT/$name.sv"
        perl -0pe "$expr" dvd/nav_pci.sv > "$src"
        if cmp -s dvd/nav_pci.sv "$src"; then
            echo "  FAIL $name: the expression matched nothing (mutation is stale)"; fail=1; return
        fi
        if ! iverilog -g2012 -o "$OUT/$name" "$src" bench/dvd/nav_pci_rejudge_tb.sv 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; sed 's/^/      /' "$OUT/$name.build" | head; fail=1; return
        fi
        timeout 300 vvp "$OUT/$name" > "$OUT/$name.log" 2>&1
        local got
        got=$(grep -oE '^[a-e] FAIL' "$OUT/$name.log" | awk '{print $1}' | sort | tr '\n' ' ' | sed 's/ $//')
        if grep -q "ALL TESTS PASSED" "$OUT/$name.log"; then got="(none)"; fi
        if [ "$got" = "$want" ]; then
            echo "  ok   $name -> fails [$got]"
        else
            echo "  FAIL $name: failed [$got], expected [$want]"; fail=1
        fi
    }
    par nmutate N1_no_coherent "b c e" "s/    else if \(rj_go && rj_ok\) hli_coherent <= 1'b1;[^\n]*\n//"
    par nmutate N2_no_pre      "b e"   "s/        if \(rj_go && rj_ok\)  nxt_pre <= 1'b1;\n//"
    par nmutate N3_no_tol_guard "d"    "s/\(rj_d  >= -\\\$signed\(RJ_TOL\)\)/1'b1/"
    par nmutate N4_tol_zero    "e"     "s/parameter \[31:0\] RJ_TOL          = 32'd9_000/parameter [31:0] RJ_TOL          = 32'd0/"
    par nmutate N5_lead_back   "a c d" "s/wire nxt_sched = nxt_v && nxt_pre && !nxt_dist\[31\] && stc_trusted;/wire nxt_sched = nxt_v \&\& nxt_pre \&\& (nxt_dist >= -32'sd90000) \&\& stc_trusted;/"
    par nmutate N6_arm_at_once "b"     "s/wire nxt_sched = nxt_v && nxt_pre && !nxt_dist\[31\] && stc_trusted;/wire nxt_sched = nxt_v \&\& stc_trusted \&\& ((nxt_pre \&\& !nxt_dist[31]) || !nxt_pre);/"
    par nmutate N7_too_soon    "b d e" "s/else if \(stc_reanchor\)    rj_cnt <= 12'd4095;/else if (stc_reanchor)    rj_cnt <= 12'd255;/"
    join
fi

if [ $fail -eq 0 ]; then echo "run_cmd_hold: PASS"; else echo "run_cmd_hold: FAIL"; exit 1; fi
