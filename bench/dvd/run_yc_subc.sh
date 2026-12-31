#!/bin/bash
# run_yc_subc.sh -- the external encoder's colour subcarrier (dvd/yc_subc.sv). --red: mutants.
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
run() { iverilog -g2012 -o "$T/$2" "$1" bench/dvd/yc_subc_tb.sv || return 9
	timeout 120 vvp "$T/$2" +inc="$3" > "$T/$2.log" 2>&1; grep -q '^PASS$' "$T/$2.log"; }
fail=0
if [ "${1:-}" != --red ]; then
	run dvd/yc_subc.sv ntsc 145768587016 || fail=1
	run dvd/yc_subc.sv pal 180548717361 || fail=1
	grep -h "^inc\|FAIL" "$T"/*.log
else
	mut() { sed "$2" dvd/yc_subc.sv > "$T/$1.sv"; cmp -s "$T/$1.sv" dvd/yc_subc.sv && { echo "STALE $1"; fail=1; return; }
		run "$T/$1.sv" "$1" 145768587016 && { echo "SURVIVED $1"; fail=1; return; }
		grep -q "FAIL: $3" "$T/$1.log" && echo "killed $1" || { echo "WRONG ARM $1"; cat "$T/$1.log"; fail=1; }; }
	mut one_edge 's/h1   <= mid\[41\]/h1   <= acc[41]/' 'edges spread'
	mut wrong_half 's/n <= h1d ^ p/n <= h0 ^ p/' 'edges spread'
	mut half_rate "s/{1'b0, phase_inc, 1'b0};/{2'b00, phase_inc};/" 'edges spread.*wrong rate'
	mut idle_low 's/~en_r | (p ^ n)/en_r \& (p ^ n)/' 'disabled output'
fi
[ $fail = 0 ] && echo "RESULT: PASS" || { echo "RESULT: FAIL"; exit 1; }
