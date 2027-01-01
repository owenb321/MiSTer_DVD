#!/usr/bin/env bash
# run_maxvob.sh -- the title VOB table at the spec's maximum (99 sets x 9 = 891), which the
# firmware keeps in DDR3 (docs/firmware_model.md 4q; bench/dvd/iso_reader_maxvob_tb.sv has
# the arms). --red: firmware and RTL mutants, each failing exactly the arms beside it.
# Usage: bench/dvd/run_maxvob.sh [--red]
set -u
cd "$(dirname "$0")/../.."
OUT=".sim/maxvob"; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
RD=dvd/dvd_iso_reader.sv TB=bench/dvd/iso_reader_maxvob_tb.sv ARMS="largest first last dup over"
build() { iverilog -g2012 "${@:3}" -y dvd -Y .sv -o "$OUT/$1" "$2" "$TB" 2>"$OUT/$1.build" \
          || { echo "  FAIL $1 (build)"; head -5 "$OUT/$1.build"; return 1; }; }
arm() { timeout 900 vvp -n "$OUT/$1" +ARM=$2 > "$OUT/$1.$2.log" 2>&1 && grep -q '^ISO_READER_MAXVOB_TB: PASS' "$OUT/$1.$2.log"; }
green() { if arm green $1; then echo "  PASS $(grep '^arm' "$OUT/green.$1.log")"
          else echo "  FAIL $1"; grep -E 'FAIL|FATAL' "$OUT/green.$1.log" | head -5; fail=1; fi; }
red() { # name, arms that must fail, rtl, iverilog flags...
    local n=$1 want=$2 rtl=$3 got="" a; shift 3
    build $n "$rtl" "$@" || { fail=1; return; }
    for a in $ARMS; do arm $n $a & done; wait
    for a in $ARMS; do grep -q '^ISO_READER_MAXVOB_TB: PASS' "$OUT/$n.$a.log" || got="$got $a"; done
    if [ "${got# }" = "$want" ]; then echo "  ok   $n -> fails [$want]"
    else echo "  FAIL $n: failed [${got# }], expected [$want]"; fail=1; fi; }
redfw() { local n=$1 want=$2 out defs; shift 2
    out=$(bench/dvd/fw_mut.sh "$OUT/$n.fw" "$@") || { echo "  FAIL $n: mutant not built"; fail=1; return; }
    mapfile -t defs <<< "$out"; red $n "$want" $RD "${defs[@]}"; }
build green $RD || exit 1
for a in $ARMS; do par green $a; done; join
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="; JOBS=2
    # the RTL's old table size: every set past the 100th VOB is lost, and the fault is raised
    par redfw V1_old_100 "largest first last over" xdata.h 's/#define MAXEXT 891u/#define MAXEXT 100u/'
    # one entry short of the spec
    par redfw V2_one_short "largest first last over" xdata.h 's/#define MAXEXT 891u/#define MAXEXT 890u/'
    # the overflow is dropped without a word
    par redfw V3_silent "dup over" rd_mount.h 's/{ RD_W(W_FAULT) = 1u; return; }/return;/'
    # no bound on one set: the count wraps in its four bits
    par redfw V4_set_wrap "dup" rd_mount.h 's/m->all_n - m->grp_base >= SETMAX/0/'
    # the set's entries copied from the table's start
    par redfw V5_base "largest last over" rd_sel.h 's/&xd_ext\[r->s.cur_bc >> 4\]/\&xd_ext[0]/'
    # the reader's fault register deaf
    sed "s/11'h417: fw_bad <= 1'b1;/11'h417: ;/" $RD > "$OUT/V6.sv"; cmp -s $RD "$OUT/V6.sv" && { echo "  FAIL V6 anchor"; fail=1; }
    par red V6_deaf "dup over" "$OUT/V6.sv"
    join
fi
[ $fail = 0 ] && echo "run_maxvob: ALL PASS" || { echo "run_maxvob: FAILURES"; exit 1; }
