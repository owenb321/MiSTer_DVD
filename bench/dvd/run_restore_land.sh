#!/usr/bin/env bash
# run_restore_land.sh -- a save-state restore's title jump lands where the state was
# (2026-10-31, Mad Dog's hideout shootout restarted from its first frame on every load).
#
# bench/dvd/iso_reader_restore_tb.sv drives the reader with the restore's jump shape (TTN
# hint + exact PGCN + saved cell) on a title with a real VTS_PTT_SRPT and a two-cell PGC 2:
#   A  PGC 2 cell 1 -> 0xB3, PGC 2      B  PGC 2 cell 0 -> 0xB2, PGC 2
#   C  PGC 1 cell 0 -> 0xB0, PGC 1 (the control)
#   D  an unhinted chapter jump (ttn 1 ptt 3) -> PGC 2: the real PTT resolve still works
# The bug: the hint's PTT resolve (now vt_part) read title 1's FIRST part and overwrote the
# jump's PGCN and start program, so A and B landed in PGC 1.
#
# --red mutates the firmware's part resolve (dvd/fw/rd_vtsi.h, phase 3 job 4); each must fail exactly its own arms:
#   M1  the resolve ignores the hint again                         -> A B
#   M2  the hint skips the chapter resolve for EVERY jump          -> D
#   M3  the hint keeps the PGCN but still sets the start program   -> A (cell overridden)
#
# Usage: bench/dvd/run_restore_land.sh [--red]     (exit 0 = ALL GREEN)
set -uo pipefail
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
RED=0; [ "${1:-}" = "--red" ] && RED=1
rc=0
TB=bench/dvd/iso_reader_restore_tb.sv
RD=dvd/dvd_iso_reader.sv

run() {   # <reader.sv> [iverilog defines] -> the arms that FAILed, or PASS
    local rd=$1 out sim; shift; sim=$(mktemp "$TMP/simXXXX")
    iverilog -g2012 "$@" -I rtl/mpeg2 -y dvd -Y .sv -o "$sim" "$rd" $TB 2>"$sim.log" \
        || { grep -v 'sorry\|warning\|Padding' "$sim.log" | head -3; echo "BUILD-FAILED"; return; }
    out=$(timeout 900 vvp -n "$sim" 2>&1)
    if echo "$out" | grep -q "ISO_READER_RESTORE_TB: ALL TESTS PASSED"; then echo PASS; return; fi
    echo "$out" | grep -oE '^FAIL [A-D]' | awk '{print $2}' | sort -u | tr '\n' ' ' | sed 's/ $//'
}

got=$(run $RD)
if [ "$got" = PASS ]; then echo "  PASS iso_reader_restore_tb (A B C D)"
else echo "  FAIL iso_reader_restore_tb: [$got]"; rc=1; fi

if [ $RED = 1 ]; then
    echo "== RED (each mutation must fail exactly its own arms)"
    mut() {   # <name> <expected arms> <sed-expr on rd_vtsi.h>
        local name=$1 want=$2 out g defs
        out=$(bench/dvd/fw_mut.sh ".sim/restore_land/$name.fw" rd_vtsi.h "$3") \
            || { echo "  FAIL $name: firmware mutant not built"; return; }
        mapfile -t defs <<< "$out"
        g=$(run $RD "${defs[@]}")
        if [ "$g" = "$want" ]; then echo "  ok   $name -> fails [$g]"
        else echo "  FAIL $name: failed [$g], expected [$want]"; fi
    }
    mkdir -p .sim/restore_land
    mut M1 "A B" 's/if (!(RD_R(R_JPTT) >> 31)) {/if (1) {/' > "$TMP/M1.res" 2>&1 &
    mut M2 "D"   's/if (!(RD_R(R_JPTT) >> 31)) {/if (0) {/' > "$TMP/M2.res" 2>&1 &
    mut M3 "A"   's/^    RD_W(W_PTTRES) = 0;/&\n    if (RD_R(R_JPTT) >> 31) RD_W(W_JPGN) = pgn;/' > "$TMP/M3.res" 2>&1 &
    wait                                   # the mutants are independent: side by side
    for m in M1 M2 M3; do cat "$TMP/$m.res"; grep -q "^  ok " "$TMP/$m.res" || rc=1; done
fi
[ $rc = 0 ] && echo "run_restore_land: ALL GREEN" || echo "run_restore_land: FAILURES"
exit $rc
