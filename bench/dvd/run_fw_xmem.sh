#!/usr/bin/env bash
# run_fw_xmem.sh -- dvd/fw_xmem.sv (the firmware's code in DDR3; docs/firmware_model.md 4c),
# through dvd/ram2_arb.sv beside DTS-like traffic.
#   [copy] [sum] [scrub] [read] [dts]: bench/dvd/fw_xmem_tb.sv, in five modes:
#   0 normal, 1 host all zeros (init file dropped), 2 reset mid-copy, 3 reset mid-scrub,
#   4 one image byte corrupt.
# Prints RESULT: PASS / FAIL. --red runs RTL mutations that must each fail EXACTLY their arms
# (the union over the modes a mutant runs in).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${FW_XMEM_OUT:-$ROOT/.sim/fw_xmem}"
mkdir -p "$OUT"
ARMS="copy sum scrub read dts"
run_arms() {  # dir rtl modes...
    local d=$1 rtl=$2; shift 2; local fails="" m
    mkdir -p "$d"
    if iverilog -g2012 -o "$d/sim.vvp" dvd/ram2_arb.sv "$rtl" bench/dvd/fw_xmem_tb.sv 2>"$d/build.log"; then
        for m in "$@"; do
            timeout 600 vvp -n "$d/sim.vvp" +MODE=$m >"$d/sim$m.log" 2>&1
            grep -q '^fw_xmem_tb: PASS' "$d/sim$m.log" || {
                for a in $ARMS; do grep -q "^\[$a\] PASS" "$d/sim$m.log" || fails="$fails $a"; done; }
        done
    else fails="$ARMS"; fi
    local u=""; for a in $ARMS; do case " $fails " in *" $a "*) u="$u $a";; esac; done
    echo "${u# }"
}
if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/fw_xmem.sv 0 1 2 3 4)
    for m in 0 1 2 3 4; do grep -h "^fw_xmem_tb: mode\|invalid" "$OUT/green/sim$m.log" | sed 's/^/  /'; done
    for a in $ARMS; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi
R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"; bad=0
mut() { local name=$1 expr=$2 want=$3 modes=$4 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/fw_xmem.sv >"$m/fw_xmem.sv"
    cmp -s dvd/fw_xmem.sv "$m/fw_xmem.sv" && { echo "  red $name: sed matched nothing"; bad=1; return; }
    local got; got=$(run_arms "$m" "$m/fw_xmem.sv" $modes)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; bad=1; fi; }
# one edge of host latency assumed (the first build's bug): every byte shifted by one
mut lat1    's/h_raddr <= i\[15:0\]; ph <= 2'"'"'d1;/h_raddr <= i[15:0]; ph <= 2'"'"'d2;/' "copy sum read" "0"
# the sum taken big-endian
mut endian  's/s <= s + {h_q, w32\[31:8\]};/s <= s + {w32[31:8], h_q};/' "sum" "0"
# xok without the check: a dropped init file (all zeros) passes
mut magic   's/xok <= (s == SUM_MAGIC);/xok <= 1'"'"'b1;/' "sum" "1 4"
# no scrub: firmware bytes left where spu_decode can read them
mut noscrub 's/h_we <= 1'"'"'b1; h_waddr <= i\[15:0\];/h_we <= 1'"'"'b0; h_waddr <= i[15:0];/' "scrub" "0"
# the CPU let out of reset before the copy
mut hold    's/assign cpu_hold = ~copied;/assign cpu_hold = 1'"'"'b0;/' "scrub" "0"
# the CPU port served before the copy: the early read returns DDR3's old contents
mut early   's/^            if (copied) begin$/            if (1'"'"'b1) begin/' "scrub read" "0"
# a beat written one slot off
mut beat    's/ddr_addr  <= DDR_BASE + {16'"'"'d0, beat};/ddr_addr  <= DDR_BASE + {16'"'"'d0, beat + 13'"'"'d1};/' "copy read" "0"
# a beat's high word filed as its low word
mut fillw   's/line\[{fbeat, 1'"'"'b1}\] <= ddr_rdata\[63:32\];/line[{fbeat, 1'"'"'b1}] <= ddr_rdata[31:0];/' "read" "0"
# a hit on the tag alone, before the word has arrived
mut nohave  's/wire        hit   = tvalid \&\& tag == c_tag \&\& have\[c_w\];/wire        hit   = tvalid \&\& tag == c_tag;/' "read" "0"
# the flags given a reset term (D4 rule 1): a reset mid-scrub copies the half-zeroed host
mut rstflag 's/i <= 17'"'"'d0; ph <= 2'"'"'d0;/i <= 17'"'"'d0; ph <= 2'"'"'d0; copied <= 1'"'"'b0; scrubbed <= 1'"'"'b0;/' "copy sum read" "3"
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
