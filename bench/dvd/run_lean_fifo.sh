#!/usr/bin/env bash
# run_lean_fifo.sh -- gate for the lean decoder FIFOs: xfifo_sc whose dout holds between
# reads and has no reset, and the smaller fwft readers built on it
# (docs/logic_reclaim.md §12). Upstream's versions are bench/dvd/ref/{xfifo_sc,fwft}_ref.v.
#
# WHAT IS PROVEN, at MLAB and M10K depths, under mixed / filling / draining random traffic
#   [fifo]    every output against a queue model each clock: order, full, overflow, underflow,
#             thresholds, empty, dout holding between reads; no slot is read in the cycle it is
#             written (what makes no_rw_check true)
#   [fiforst] [fifo] with resets of 1..n clocks mid-stream
#   [reader]  fwft and fwft2: order, nothing lost or stuck, an untaken word does not move
#   [clken]   the same with a random clk_en
#   [rate]    one word per clock (upstream's manage 3 in 5)
#   [rdrst]   [reader] with resets mid-stream
# Mutations (--red): each must fail exactly the arms it names.
#
# Usage: bench/dvd/run_lean_fifo.sh [--red]     (exit 0 = ALL GREEN)
set -uo pipefail
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
RED=0; [ "${1:-}" = "--red" ] && RED=1
rc=0
ARMS=(fifo fiforst reader clken rate rdrst)
build() {   # <out> <xfifo_sc.v> <fwft.v>
    iverilog -g2012 -I rtl/mpeg2 -o "$1" "$2" "$3" bench/dvd/ref/xfifo_sc_ref.v bench/dvd/ref/fwft_ref.v \
        bench/dvd/lean_fifo_tb.sv 2>"$1.log" || { cat "$1.log"; return 1; }
}
# every arm of one build at the same time; results in <sim>.<arm>
run_all() { local a; for a in "${ARMS[@]}"; do timeout 300 vvp -n "$1" +arm="$a" > "$1.$a" 2>&1 & done; wait; }
pass() { grep -q "^LEAN_FIFO PASS $2\$" "$1.$2"; }

build "$TMP/base" rtl/mpeg2/xfifo_sc.v rtl/mpeg2/fwft.v || exit 1
run_all "$TMP/base"
for a in "${ARMS[@]}"; do
    if pass "$TMP/base" "$a"; then echo "[$a] PASS  $(grep '^arm' "$TMP/base.$a")"
    else echo "[$a] FAIL"; tail -8 "$TMP/base.$a"; rc=1; fi
done

if [ $RED = 1 ]; then
    mut() {   # <name> <expected failed arms> <file> <old> <new>
        local name=$1 want=$2 f=$3 got=() a x=rtl/mpeg2/xfifo_sc.v w=rtl/mpeg2/fwft.v
        python3 - "rtl/mpeg2/$f" "$TMP/$name.v" "$4" "$5" <<'EOF' || { echo "  $name: anchor not found"; rc=1; return; }
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s: sys.exit(1)
open(sys.argv[2], 'w').write(s.replace(sys.argv[3], sys.argv[4]))
EOF
        [ "$f" = fwft.v ] && w="$TMP/$name.v" || x="$TMP/$name.v"
        build "$TMP/$name" "$x" "$w" || { rc=1; return; }
        run_all "$TMP/$name"
        for a in "${ARMS[@]}"; do pass "$TMP/$name" "$a" || got+=("$a"); done
        if [ "${got[*]}" = "$want" ]; then echo "  $name: fails [${got[*]}] as expected"
        else echo "  $name: WRONG -- failed [${got[*]}], expected [$want]"; rc=1; fi
    }
    echo "mutations:"
    # M1 empty falls one clock late: every word still arrives, in order
    mut M1 "fifo fiforst" xfifo_sc.v "empty <= (next_wr_addr == next_rd_addr);" "empty <= (wr_addr == next_rd_addr);"
    # M2 dout follows the head again instead of holding
    mut M2 "fifo fiforst reader clken rdrst" xfifo_sc.v "if (rd_en && ~empty) dout" "if (~empty) dout"
    # M3 the reader forgets a word still in the fifo's output register
    mut M3 "reader clken rdrst" fwft.v "else held <= ready & ~take;" "else held <= 1'b0;"
    # M4 asks for the next word only after the register is free: right data, lower rate
    mut M4 "rate" fwft.v "rst & (take | ~ready)" "rst & ~ready"
    # M5 a take that ignores clk_en
    mut M5 "clken" fwft.v "clk_en & ready" "ready"
    # M6 the double reader's halves swapped
    mut M6 "reader clken rdrst" fwft.v "{dta_0, dta_1}" "{dta_1, dta_0}"
    # M8 a fifo that takes a word when full
    mut M8 "fifo fiforst" xfifo_sc.v "if (wr_en && ~full) ram" "if (wr_en) ram"
    # M7 reset does not clear the held flag
    mut M7 "rdrst" fwft.v "if (~rst) held <= 1'b0;" "if (~rst) held <= (held === 1'b1);"
fi

[ $rc = 0 ] && echo "run_lean_fifo: ALL GREEN" || echo "run_lean_fifo: FAILURES"
exit $rc
