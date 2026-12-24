#!/usr/bin/env bash
# run_fw_bench_ev.sh -- the firmware-model bench events (dvd/fw_bench_ev.sv, nav_trace X2;
# docs/firmware_model.md §6).
#
#   GREEN  bench/dvd/fw_bench_ev_tb.sv: arms [rst] [sel] [noflush] [pic1] [during] [pl] [cdc]
#          tools/check_fw_bench_wiring.py: the emu.sv seam (emu.sv has no bench)
#   RED    (--red) every mutation must fail EXACTLY the arms listed beside it, and the
#          wiring check must catch each of its own mutations.
#
# The verdict is the bench's PASS/FAIL lines plus its RESULT marker, never vvp's exit code.
set -u
cd "$(dirname "$0")/../.."
fail=0
DUT=dvd/fw_bench_ev.sv
TB=bench/dvd/fw_bench_ev_tb.sv
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sim() {   # <dut.sv> -> sorted FAIL arm list ("-" when none), or BUILD/NOVERDICT
    local dut=$1 log="$tmp/log"
    if ! iverilog -g2012 -o "$tmp/sim" "$dut" "$TB" > "$tmp/build" 2>&1; then echo BUILD; return; fi
    timeout 60 vvp "$tmp/sim" > "$log" 2>&1
    if ! grep -q "^RESULT: " "$log"; then echo NOVERDICT; return; fi
    local arms; arms=$(grep -oE '^FAIL \[[a-z0-9]+\]' "$log" | sed 's/FAIL \[\(.*\)\]/\1/' | sort -u | tr '\n' ' ')
    echo "${arms:--}"
}

echo "== GREEN"
got=$(sim "$DUT")
if [ "$got" = "-" ]; then echo "  PASS fw_bench_ev_tb"; else echo "  FAIL fw_bench_ev_tb: $got"; fail=1; fi
if python3 tools/check_fw_bench_wiring.py > "$tmp/w" 2>&1; then echo "  PASS wiring"
else echo "  FAIL wiring"; sed 's/^/      /' "$tmp/w"; fail=1; fi

if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    # name | sed expression | arms that must fail (sorted, space-terminated)
    while IFS='|' read -r name expr want; do
        [ -z "$name" ] && continue
        sed -e "$expr" "$DUT" > "$tmp/mut.sv"
        if cmp -s "$tmp/mut.sv" "$DUT"; then echo "  FAIL $name: mutation did not apply"; fail=1; continue; fi
        got=$(sim "$tmp/mut.sv")
        if [ "$got" = "$want" ]; then echo "  PASS $name -> $got"
        else echo "  FAIL $name: want '$want' got '$got'"; fail=1; fi
    done <<'MUT'
arm never cleared|s/else if (pk_s2 ^ pk_s3)/else if (1'b0)/|cdc pic1 
pickup in flush counts|s/pk_edge \& armed \& ~flush_any/pk_edge \& armed/|cdc during 
sel never|s/wire sel_chg = rst_n \& (btn_sel != sel_q);/wire sel_chg = 1'b0;/|sel 
sel held high|0,/sel_q <= btn_sel;/!s/sel_q <= btn_sel;/sel_q <= sel_q;/|sel 
fires in reset|s/wire sel_chg = rst_n \& /wire sel_chg = /|pl rst 
flags swapped|s/assign pl = {sel_chg, pic1,/assign pl = {pic1, sel_chg,/|cdc during pic1 sel 
MUT
    if python3 tools/check_fw_bench_wiring.py --red > "$tmp/wr" 2>&1; then echo "  PASS wiring --red"
    else echo "  FAIL wiring --red"; sed 's/^/      /' "$tmp/wr"; fail=1; fi
fi
[ $fail = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $fail
