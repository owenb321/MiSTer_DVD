#!/usr/bin/env bash
# run_vm_ab.sh -- the DVD VM (dvd/fw/vm.h, firmware since 2026-12-26) against the hardwired
# FSM and the microcode it replaced (docs/firmware_model.md 4m, docs/nav_engine.md "Gates").
#
#   bench/dvd/run_vm_ab.sh          GREEN: generated files current; the A/B
#   bench/dvd/run_vm_ab.sh --red    + every firmware arm diverges; the wrapper's and the
#                                     bus port's mutations are caught
#
# GREEN, tools/vm_ab.py over generated scripts of commands, loads and key presses: the old
# FSM (bench/dvd/ref/dvd_vm_hw.sv), the microcode (dvd/nav/vm.uasm in tools/nav_isa.py's
# emulator, under the wrapper model) and vm.h compiled natively under the same model emit
# the same pulses with the same fields in the same order, the same SPRM changes, and the
# same state at every rest ($VM_AB_SEEDS x $VM_AB_STEPS, default 300 x 120). Then the CORE:
# dvd/dvd_vm.sv with the simulated CPU running the player image, over $VM_AB_RTL_SEEDS
# (default 40 x 60: Icarus runs the CPU at ~18k cycles/s). The generator biases a few
# commands (SetGPRMMD counters, JumpSS/CallSS VTSM) so every arm bites even at 60 x 80; the
# corpus is deterministic per seed. YIELD=1 reruns the native arm with a yield at every
# command boundary: a long block gives the CPU back and must come out the same.
#
# STATE SNAPSHOTS: every script also carries `pulse snap` steps (docs/nav_engine.md
# "State snapshot"). The old FSM has no snapshot, so old = the rest proves a snapshot
# changes nothing the VM does; the snapshot's words are compared with the microcode's.
#
# RED: (a) every arm of tools/vm_host.py's MUT table diverges from the old FSM somewhere in
# the corpus (BLIND = FAIL) -- a `snap*` arm, which the old FSM cannot see, must change the
# snapshot's words instead; (b) mutations of the wrapper's RTL diverge in the RTL A/B; (c)
# the port's `own` guard, which the A/B cannot see (it mounts only at rest): dvd_vm_tb S29.
set -u
cd "$(dirname "$0")/../.."
SEEDS=${VM_AB_SEEDS:-300}
STEPS=${VM_AB_STEPS:-120}
RSEEDS=${VM_AB_RTL_SEEDS:-40}
rc=0
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
OUT=$TMP; . bench/dvd/par_arms.sh
JOBS=${VM_AB_ARMS:-4}; export VM_AB_JOBS=${VM_AB_JOBS:-4}   # arms side by side x scripts each
pass()   { echo "  ok   $*"; }
failed() { echo "  FAIL $*"; rc=1; }

echo "== GREEN"
if python3 tools/nav_isa.py --asm --check > .sim/vm_ab_check.txt 2>&1; then
    pass "tools/nav_isa.py --asm --check: the generated files are current"
else failed "stale generated files"; cat .sim/vm_ab_check.txt; fi
mkdir -p .sim/vm_ab
ab() {   # $1 label, then vm_ab.py's arguments
    local l=$1 log; shift; log=".sim/vm_ab/${l%% *}.txt"
    if python3 tools/vm_ab.py "$@" > "$log" 2>&1; then pass "$l: $(grep '^vm_ab:' "$log")"
    else failed "$l"; grep -A2 "^FAIL" "$log" | head -12; fi
}
roundtrip() {
    if python3 tools/vm_restore_check.py --seeds "$SEEDS" > .sim/vm_ab/roundtrip.txt 2>&1; then
        pass "$(grep '^vm_restore_check:' .sim/vm_ab/roundtrip.txt): a restore puts back what the snapshot took"
    else failed "vm_restore_check"; grep "FAIL" .sim/vm_ab/roundtrip.txt | head -8; fi
}
par ab "green old = uc = fw" --seeds "$SEEDS" --steps "$STEPS"
par ab "restore uc = fw" --restore --seeds "$SEEDS" --steps "$STEPS"
YIELD=1 par ab "yield old = fw, a yield at every command" --seeds 60 --steps 80
par roundtrip
par ab "rtl old = the core (wrapper, port, CPU)" --new --seeds "$RSEEDS" --steps 60
par ab "rtlrst uc = the core, with restores" --new --restore --first 500 --seeds "$((RSEEDS / 2))" --steps 60
join

if [ "${1:-}" != "--red" ]; then
    [ $rc -eq 0 ] && echo "run_vm_ab: ALL GREEN" || echo "run_vm_ab: FAILURES"
    exit $rc
fi

echo "== RED (a): every firmware arm diverges from the old FSM"
reda() {
if python3 tools/vm_ab.py --red --seeds "$SEEDS" --steps "$STEPS" > .sim/vm_ab/red.txt 2>&1; then
    grep "RED " .sim/vm_ab/red.txt | sed 's/^ */  ok   /'
else failed "vm_ab --red"; grep "RED \|^FAIL" .sim/vm_ab/red.txt | head -20; fi
}
# every rst* arm breaks the round trip
redrst() {
if python3 tools/vm_restore_check.py --red --seeds 150 > .sim/vm_ab/roundtrip_red.txt 2>&1; then
    grep "RED " .sim/vm_ab/roundtrip_red.txt | sed 's/^ */  ok   /'
else failed "vm_restore_check --red"; grep "RED \|FAIL" .sim/vm_ab/roundtrip_red.txt | head -10; fi
}
# a yield that loses its place (only a yielding run can see it)
redyield() {
    if YIELD=1 python3 tools/vm_ab.py --mutate yieldlost --first-fail --seeds 40 --steps 80 > .sim/vm_ab/yieldlost.txt 2>&1; then
        failed "yieldlost: the A/B PASSED the mutant"
    else pass "RED yieldlost -> $(grep -m1 -o '\[fw vs old\]: step [0-9]*' .sim/vm_ab/yieldlost.txt || echo diverged)"; fi
}
par reda; par redrst; par redyield
join

echo "== RED (b): the wrapper's RTL"
# Each mutant is a COPY in $TMP, compiled through vm_ab.py --vm-src: the tree's
# dvd/dvd_vm.sv is never edited, so a killed run cannot leave a mutant behind.
wrap() {   # $1 label, $2 sed expression on dvd/dvd_vm.sv
    local src="$TMP/dvd_vm_$1.sv"
    sed "$2" dvd/dvd_vm.sv > "$src"
    if cmp -s dvd/dvd_vm.sv "$src"; then failed "$1: the mutation did not apply (anchor moved)"; return; fi
    if python3 tools/vm_ab.py --new --vm-src "$src" --first-fail --seeds 40 --steps 80 > ".sim/vm_ab/$1.txt" 2>&1; then
        failed "$1: the A/B PASSED the mutant"
    else pass "$1 -> $(grep -m1 -o '\[new vs [a-z]*[^]]*\]: step [0-9]* [A-Z][^:]*\|\[hang\]' ".sim/vm_ab/$1.txt" || echo diverged)"; fi
}
# the event priority: Return ahead of Menu
par wrap W1-priority "s/for (ei = UEV_N - 1; ei >= 0; ei = ei - 1)/for (ei = 0; ei < UEV_N; ei = ei + 1)/"
# (A clear losing to a same-cycle latch is NOT an arm: the A/B applies stimulus only
#  at rest, so no event can share a cycle with a firmware clear. Outside its model --
#  docs/nav_engine.md "What the A/B cannot see".)
# the SPRM8 activation latch forgets to freeze
par wrap W2-no-freeze "s/                sprm8_frozen <= 1'b1;/                sprm8_frozen <= 1'b0;/"
# pre_done ignores a pending load
par wrap W3-pre-early "s/else if (pre_armed \&\& !ev\[UEV_LOADED\] \&\& (v_idle || jump_pulse)) begin/else if (pre_armed \&\& (v_idle || jump_pulse)) begin/"
# the menu-load latch takes the live cur_vts instead of the VM's domain VTS
par wrap W4-lm-vts "s/            last_menu_vts  <= vm_vts;/            last_menu_vts  <= cur_vts;/"
# SPRM6 never follows a title PGC load (the pre-2026-10-08 behaviour)
par wrap W5-sprm6-load "s/        if (pgc_loaded \&\& vm_dom == DOM_TT) sprm6 <= cur_pgcn;/        if (1'b0) sprm6 <= cur_pgcn;/"
# SPRM7 takes a part outside the title domain
par wrap W6-ptt-dom "s/        if (ptt_upd \&\& vm_dom == DOM_TT) begin/        if (ptt_upd) begin/"
# SPRM7 lands mid-PRE (libdvdnav's set_PGN runs after the PRE)
par wrap W7-ptt-pre "s/        end else if (ptt_pend \&\& !pre_armed \&\& !pgc_loaded \&\& vm_rest) begin/        end else if (ptt_pend) begin/"
# the snapshot is offered with events still pending (it must wait for rest)
par wrap W8-snap-busy "s/if (!ev_valid \&\& snap_pend \&\& !ptt_pend) begin/if (snap_pend \&\& !ptt_pend) begin/"
# the snapshot does not wait for a held SPRM7 part to land (a cycle race)
par wrap W9-snap-ptt "s/if (!ev_valid \&\& snap_pend \&\& !ptt_pend) begin/if (!ev_valid \&\& snap_pend) begin/"
# taking the snapshot does not clear the request (it would run forever)
par wrap W10-snap-held "s/else if (wev_take \&\& !wev_mode \&\& ev_idx == UWEV_SNAP) snap_pend <= 1'b0;/else if (1'b0) snap_pend <= 1'b0;/"
# the restore's arms run on restore scripts (uc vs new)
wrapr() {   # $1 label, $2 sed expression on dvd/dvd_vm.sv
    local src="$TMP/dvd_vm_$1.sv"
    sed "$2" dvd/dvd_vm.sv > "$src"
    if cmp -s dvd/dvd_vm.sv "$src"; then failed "$1: the mutation did not apply (anchor moved)"; return; fi
    if python3 tools/vm_ab.py --new --restore --vm-src "$src" --first-fail --seeds 40 --steps 120 > ".sim/vm_ab/$1.txt" 2>&1; then
        failed "$1: the A/B PASSED the mutant"
    else pass "$1 -> $(grep -m1 -o '\[new vs uc\]: step [0-9]* [A-Z][^:]*\|\[hang\]' ".sim/vm_ab/$1.txt" || echo diverged)"; fi
}
# the restore writes the wrapper's registers in the wrong order (domain <-> VTS)
par wrapr W11-rstw-order "s/                3'd1: vm_dom         <= od\[1:0\];/                3'd1: vm_vts         <= od[7:0];/"
# a restore is taken with Disc Menus off (the VM is inert then)
par wrapr W12-rst-menus-off "s/if (!ev_valid \&\& rst_pend \&\& enable \&\& !ptt_pend) begin/if (!ev_valid \&\& rst_pend \&\& !ptt_pend) begin/"
# the blob is readable outside a restore (a snapshot would copy it)
par wrap W13-rstq-open "s/        UIN_RSTQ:          in_data = rst_active ? rst_q : 16'd0;/        UIN_RSTQ:          in_data = rst_q;/"
# the wait timer wraps past its end (the sequencer caught the one-cycle match; a polled
# program does not, and the give-up is lost)
par wrap W14-timer-wraps "s/ \&\& !(\&wait_tmr)) wait_tmr/) wait_tmr/"
# the firmware's EV read does not take the event (it would be handled forever)
par wrap W15-ev-not-taken "s/^assign wev_take = act \&\& !vw_we \&\& a_ev \&\& ev_ok;/assign wev_take = 1'b0;/"
join

echo "== RED (c): a mount interrupts a handler (dvd_vm_tb S29)"
sed "s/if (restart)  begin own <= 1'b0; parked/if (restart)  begin parked/" dvd/dvd_vm.sv > "$TMP/own.sv"
if cmp -s dvd/dvd_vm.sv "$TMP/own.sv"; then failed "own: the mutation did not apply (anchor moved)"
elif ! iverilog -g2012 -I dvd -o "$TMP/own" "$TMP/own.sv" bench/dvd/dvd_vm_tb.sv > "$TMP/own.log" 2>&1; then failed "own: does not compile"
else vvp "$TMP/own" +only=29 > "$TMP/own.out" 2>&1
     if grep -q "^FAIL: S29: an interrupted" "$TMP/own.out"; then pass "own survives a mount -> S29"
     else failed "own: S29 did not catch it"; tail -3 "$TMP/own.out"; fi; fi

[ $rc -eq 0 ] && echo "run_vm_ab: ALL GREEN" || echo "run_vm_ab: FAILURES"
exit $rc
