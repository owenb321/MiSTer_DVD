#!/usr/bin/env bash
# Gate for "DRIVE BUSY" (2026-12-12; docs/vcd_svcd.md §3b "Physical CD-i discs").
#
# On a CD-i disc put in while the core runs, udev's blkid fails reads on it for
# ~60-90 s. The drive trickles data, so the core's UNSUPPORTED IMAGE watchdog
# (20 s of streaming without a picture) expired over a disc that then played, and
# the Main's OSD notice for the wait was clipped by later OSD updates. Now the Main
# pushes a drive_busy flag (EXT_BUS 0x7E, dvd/host_flags.sv); the core shows
# "DRIVE BUSY" and holds the watchdog while it is up.
#
# Three arms, one per layer:
#   host_flags_tb             THE PRODUCER: the bus decode, one word per transaction,
#                             and the DECAY that keeps a silent Main from leaving the
#                             flag stuck.
#   transport_hud_tb T14x     THE CONSUMER: text, menu-proof, outranks and preempts
#                             UNSUPPORTED IMAGE, clears.
#   check_drive_busy_wiring   THE SEAM in emu.sv (no bench): bus pins, busy_warn,
#                             the watchdog hold, and DVD.qsf.
#
# --red: one mutation per claim; each must fail its own arm.
#   bash bench/dvd/run_drive_busy.sh [--red]
set -u
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
rc=0

pass()   { echo "  ok   $1"; }
failed() { echo "  FAIL $1"; rc=1; }

mut() {   # $1 = source, $2 = sed program, $3 = destination
    sed "$2" "$1" > "$3"
    if cmp -s "$1" "$3"; then
        echo "  FAIL mutation did not apply (stale sed pattern): $2"; rc=1; return 1
    fi
}

run_hf() {    # $1 = host_flags.sv, $2 = label
    iverilog -g2012 -o "$TMP/h_$2" "$1" bench/dvd/host_flags_tb.sv > "$TMP/h_$2.log" 2>&1 \
        || { echo "  FAIL compile failed ($2)"; head "$TMP/h_$2.log"; rc=1; return 2; }
    vvp "$TMP/h_$2" > "$TMP/h_$2.out" 2>&1
    grep -q "HOST_FLAGS_TB: ALL TESTS PASSED" "$TMP/h_$2.out"
}
run_hud() {   # $1 = transport_hud.sv, $2 = label
    iverilog -g2012 -o "$TMP/t_$2" "$1" bench/dvd/transport_hud_tb.sv > "$TMP/t_$2.log" 2>&1 \
        || { echo "  FAIL compile failed ($2)"; head "$TMP/t_$2.log"; rc=1; return 2; }
    vvp "$TMP/t_$2" > "$TMP/t_$2.out" 2>&1
    grep -q "TRANSPORT_HUD_TB: ALL TESTS PASSED" "$TMP/t_$2.out"
}
run_wire() {  # $1 = emu.sv, $2 = DVD.qsf, $3 = label
    python3 tools/check_drive_busy_wiring.py "$1" "$2" > "$TMP/w_$3.out" 2>&1
}

echo "== GREEN"
if run_hf dvd/host_flags.sv green; then pass "host_flags_tb (H0-H7)"; else failed "host_flags_tb"; grep FAIL "$TMP/h_green.out"; fi
if run_hud dvd/transport_hud.sv green; then pass "transport_hud_tb (T14x = DRIVE BUSY)"; else failed "transport_hud_tb"; grep FAIL "$TMP/t_green.out" | head; fi
if run_wire dvd/emu.sv DVD.qsf green; then pass "$(cat "$TMP/w_green.out")"; else failed "check_drive_busy_wiring.py"; cat "$TMP/w_green.out"; fi

if [ "${1:-}" != "--red" ]; then
    [ $rc -eq 0 ] && echo "run_drive_busy: PASS" || echo "run_drive_busy: FAIL"
    exit $rc
fi

echo "== RED (each mutation must be caught by its own arm)"
hf_red() {    # $1 = label, $2 = sed, $3 = the bench line that must fail
    mut dvd/host_flags.sv "$2" "$TMP/$1.sv" || return
    if run_hf "$TMP/$1.sv" "$1"; then failed "$1 -- host_flags_tb PASSED a mutant"
    elif grep -q "FAIL $3" "$TMP/h_$1.out"; then pass "$1 caught by $3"
    else failed "$1 failed, but not in $3"; grep FAIL "$TMP/h_$1.out" | head -3; fi
}
hud_red() {
    mut dvd/transport_hud.sv "$2" "$TMP/$1.sv" || return
    if run_hud "$TMP/$1.sv" "$1"; then failed "$1 -- transport_hud_tb PASSED a mutant"
    elif grep -q "FAIL $3" "$TMP/t_$1.out"; then pass "$1 caught by $3"
    else failed "$1 failed, but not in $3"; grep FAIL "$TMP/t_$1.out" | head -3; fi
}
emu_red() {   # $1 = label, $2 = sed on emu.sv, $3 = the message the failure must name
    mut dvd/emu.sv "$2" "$TMP/$1.sv" || return
    if run_wire "$TMP/$1.sv" DVD.qsf "$1"; then failed "$1 -- the wiring check PASSED a mutant"
    elif grep -q -- "$3" "$TMP/w_$1.out"; then pass "$1 caught (names \"$3\")"
    else failed "$1 failed, but not for its own reason (wanted \"$3\")"; cat "$TMP/w_$1.out"; fi
}

# host_flags
hf_red R1 's@if (tmr == 11.d0) drive_busy <= 1.b0;@if (tmr == 11'"'"'d0) ;@'  '\[H3\]'
hf_red R2 's@active <= (io_din == CMD);@active <= 1'"'"'b1;@'                                    '\[H5\]'
hf_red R3 's@drive_busy <= io_din\[0\];@drive_busy <= drive_busy | io_din[0];@;s@tmr        <= io_din\[0\] ? HOLD : 11.d0;@tmr        <= HOLD;@' '\[H4\]'
hf_red R12 's@parameter \[10:0\] HOLD = 11.d1200@parameter [10:0] HOLD = 11'"'"'d300@' '\[H8\]'
hf_red R13 's@else if (tick)    tmr@else              tmr@'                                        '\[H2\]'
hf_red R4 's@active     <= 1.b0;          // one data word per transaction@;@'                 '\[H6\]'
# transport_hud
hud_red R5 's@else if (busy_warn \&\& (pop_tmr == 27.d0 || pop_type == 4.d13 ||@else if (1'"'"'b0 \&\& (pop_tmr == 27'"'"'d0 || pop_type == 4'"'"'d13 ||@' 'T14xa'
hud_red R6 's@                    pop_type == 4.d13);@                    1'"'"'b0);@'                 'T14xb'
hud_red R7 's@                                   pop_type == 4.d4 || pop_type == 4.d5 ||$@                                   pop_type == 4'"'"'d4 ||@' 'T14xe'
# emu.sv seam
emu_red R8  's@iso_mode_w, drive_busy_w, stopped_w@iso_mode_w, 1'"'"'b0, stopped_w@'                       'busy_warn'
emu_red R9  's@end else if (!img_streaming || drive_busy_w) begin@end else if (!img_streaming) begin@' 'does not hold on drive_busy_w'
emu_red R10 's@\.io_din     (ext_bus\[31:16\]),\n    .drive_busy@X@;s@    \.drive_busy (drive_busy_w)@    .drive_busy (dbg_unused)@' 'host_flags.drive_busy'
# DVD.qsf: a module Quartus is not told about does not exist
mut DVD.qsf '/dvd\/host_flags\.sv/d' "$TMP/R11.qsf" && {
    if run_wire dvd/emu.sv "$TMP/R11.qsf" R11; then failed "R11 -- the wiring check PASSED a qsf without host_flags.sv"
    elif grep -q "not in the build" "$TMP/w_R11.out"; then pass "R11 caught (names \"not in the build\")"
    else failed "R11 failed, but not for its own reason"; cat "$TMP/w_R11.out"; fi; }

[ $rc -eq 0 ] && echo "run_drive_busy: PASS (green + all mutations caught)" || echo "run_drive_busy: FAIL"
exit $rc
