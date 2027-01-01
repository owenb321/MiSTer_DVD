#!/usr/bin/env bash
# run_ram2_arb.sh -- dvd/ram2_arb.sv (two masters on ram2; docs/firmware_model.md 4c).
#   [data] [write] [hold] [fair] [proto]: bench/dvd/ram2_arb_tb.sv
# Prints RESULT: PASS / FAIL. --red runs RTL mutations that must each fail EXACTLY their arms.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${RAM2_ARB_OUT:-$ROOT/.sim/ram2_arb}"
mkdir -p "$OUT"
ARMS="data write hold fair proto"
run_arms() {  # dir rtl
    local d=$1 rtl=$2 fails=""
    mkdir -p "$d"
    if iverilog -g2012 -o "$d/sim.vvp" "$rtl" bench/dvd/ram2_arb_tb.sv 2>"$d/build.log"; then
        timeout 600 vvp -n "$d/sim.vvp" >"$d/sim.log" 2>&1
        grep -q '^ram2_arb_tb: PASS' "$d/sim.log" || {
            for a in $ARMS; do grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"; done; }
    else fails="$fails $ARMS"; fi
    echo "${fails# }"
}
if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/ram2_arb.sv)
    grep -h "^ram2_arb_tb: A\|invalid" "$OUT/green/sim.log" | sed 's/^/  /'
    for a in $ARMS; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi
R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"; bad=0
mut() { local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/ram2_arb.sv >"$m/ram2_arb.sv"
    cmp -s dvd/ram2_arb.sv "$m/ram2_arb.sv" && { echo "  red $name: sed matched nothing"; bad=1; return; }
    local got; got=$(run_arms "$m" "$m/ram2_arb.sv")
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; bad=1; fi; }
# responses routed by the grant, not by the owner FIFO (a lost response's watchdog lets
# that master issue again with its old read still queued, so the FIFO overflows too)
mut route  's/assign a_rvalid = ddr_rvalid \& ~empty \& ~head_b;/assign a_rvalid = ddr_rvalid \& ~g;/; s/assign b_rvalid = ddr_rvalid \& ~empty \&  head_b;/assign b_rvalid = ddr_rvalid \& g;/' "data proto"
# a burst counted as one beat: B's later beats go to the wrong owner
mut beats  's/own\[wp\[OW-1:0\]\] <= {g, ddr_burstcnt};/own[wp[OW-1:0]] <= {g, 8'"'"'d1};/' "data"
# the grant re-chosen while the slave stalls the command
mut nohold 's/wire g = held ? held_g : /wire g = /' "hold"
# fixed priority to A: B starves behind A's stream
mut prio   's/(b_req \& (~a_req | ~last))/(b_req \& ~a_req)/' "fair"
# a one-deep owner FIFO: an A read and a B read in flight overflow it
mut depth  's/parameter integer OWN_DEPTH = 4/parameter integer OWN_DEPTH = 2/; s/wire       full  = (wp\[OW\] != rp\[OW\]) \&\& (wp\[OW-1:0\] == rp\[OW-1:0\]);/wire       full  = !empty;/' "data proto"
# B's write data taken from A (wrong memory, wrong reads, and the stalled command's data
# moves with A's)
mut wdata  's/assign ddr_wdata    = g ? b_wdata    : a_wdata;/assign ddr_wdata    = a_wdata;/' "data write hold"
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
