#!/bin/bash
# dv_clkfwd: the HDMI clock forwarded in Direct Video (docs/direct_video.md)
set -eu
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
run() { iverilog -g2012 -o "$T/s" "$1" bench/dvd/dv_clkfwd_tb.sv && timeout 60 vvp "$T/s" > "$T/log" 2>&1; }
run dvd/dv_clkfwd.sv || { cat "$T/log"; exit 1; }
grep -q "^PASS dv_clkfwd" "$T/log" || { cat "$T/log"; exit 1; }
cat "$T/log"
if [ "${1:-}" = "--red" ]; then
	mut() {
		sed "$2" dvd/dv_clkfwd.sv > "$T/m.sv"
		cmp -s dvd/dv_clkfwd.sv "$T/m.sv" && { echo "RED $1: mutation did not apply"; exit 1; }
		if run "$T/m.sv"; then echo "RED $1: survived"; exit 1; fi
		grep -q "FAIL $3" "$T/log" || { echo "RED $1: wrong arm"; cat "$T/log"; exit 1; }
		echo "RED $1: caught ($3)"
	}
	mut inverted 's/~(t2 ^ t3)/(t2 ^ t3)/' 'dv=1 2x=0'
	mut no_2x    's/dv & ~two_x/dv/' 'dv=1 2x=1'
	mut no_dv    's/dv & ~two_x/~two_x/' 'dv=0 2x=0'
fi
