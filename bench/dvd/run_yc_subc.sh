#!/bin/bash
# run_yc_subc.sh -- the external encoder's colour subcarrier (dvd/yc_exact.sv, its fallback dvd/yc_subc.sv). --red: mutants.
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
run() { iverilog -g2012 -o "$T/$2" "$1" bench/dvd/yc_subc_tb.sv || return 9
	timeout 120 vvp "$T/$2" +inc="$3" > "$T/$2.log" 2>&1; grep -q '^PASS$' "$T/$2.log"; }
ex() { iverilog -g2012 -o "$T/$2" "$1" dvd/yc_subc.sv bench/dvd/yc_exact_tb.sv || return 9
	timeout 120 vvp "$T/$2" > "$T/$2.log" 2>&1; grep -q '^PASS$' "$T/$2.log"; }
fail=0
python3 tools/check_yc_subc_wiring.py ${1:-} || fail=1
if [ "${1:-}" != --red ]; then
	run dvd/yc_subc.sv ntsc 145768587016 || fail=1
	run dvd/yc_subc.sv pal 180548717361 || fail=1
	ex dvd/yc_exact.sv exact || fail=1
	grep -h "^inc\|MHz\|FAIL" "$T"/*.log
else
	mut() { sed "$2" dvd/yc_subc.sv > "$T/$1.sv"; cmp -s "$T/$1.sv" dvd/yc_subc.sv && { echo "STALE $1"; fail=1; return; }
		run "$T/$1.sv" "$1" 145768587016 && { echo "SURVIVED $1"; fail=1; return; }
		grep -q "FAIL: $3" "$T/$1.log" && echo "killed $1" || { echo "WRONG ARM $1"; cat "$T/$1.log"; fail=1; }; }
	mut one_edge 's/h1   <= mid\[41\]/h1   <= acc[41]/' 'edges spread'
	mut wrong_half 's/n <= h1d ^ p/n <= h0 ^ p/' 'edges spread'
	mut half_rate "s/{1'b0, phase_inc, 1'b0};/{2'b00, phase_inc};/" 'edges spread.*wrong rate'
	mex() { sed "$2" dvd/yc_exact.sv > "$T/$1.sv"; cmp -s "$T/$1.sv" dvd/yc_exact.sv && { echo "STALE $1"; fail=1; return; }
		ex "$T/$1.sv" "$1" && { echo "SURVIVED $1"; fail=1; return; }
		grep -q "$3" "$T/$1.log" && echo "killed $1" || { echo "WRONG ARM $1"; cat "$T/$1.log"; fail=1; }; }
	mex no_ntsc 's/sel_n ? dn/1'"'"'b0 ? dn/' 'FAIL ntsc: evenness'
	mex no_pal 's/sel_p ? dp/1'"'"'b0 ? dp/' 'FAIL pal: evenness'
	mex wide_band 's/>> 11/>> 9/g' 'FAIL pal-m: rate'
	mex narrow_band 's/>> 11/>> 13/g' 'FAIL ntsc+125ppm'
	mex uneven 's/dn\[2\]/(dn < 3)/' 'FAIL ntsc: evenness'
	mex exact_idle_low 's/~en_r | (sel_n/en_r \& (sel_n/' 'disabled output'
	mut idle_low 's/~en_r | (p ^ n)/en_r \& (p ^ n)/' 'disabled output'
fi
[ $fail = 0 ] && echo "RESULT: PASS" || { echo "RESULT: FAIL"; exit 1; }
