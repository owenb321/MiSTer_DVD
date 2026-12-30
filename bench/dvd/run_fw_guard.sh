#!/usr/bin/env bash
# run_fw_guard.sh -- the player CPU's watchdog and what it recovers from (docs/firmware_model.md 4r).
#   [policy] fw_guard_tb: dvd/fw_guard.sv alone, on a fast tick (when it bites, mounts, gives up)
#   [k0]     fw_guard_cpu_tb: the shipped player on the real CPU is never bitten
#   [k1..k5] the same with an image that stops on the A-B Repeat key: 1 a loop, 2 an illegal
#            instruction, 3 a stack overflow, 4 a stray store into the code (dropped and flagged,
#            the CPU runs on), 5 a jump to an address nothing answers
#   [stack]  tools/check_fw_stack.py --selftest, and the built player's depth when its .lst is here
#   [wiring] tools/check_fw_guard_wiring.py
# --red: mutants, each failing EXACTLY the arms named beside it.
# The HANG images are built from copies of dvd/fw (tools/fw_build.sh), so this needs Docker.
set -uo pipefail
cd "$(dirname "$0")/../.."; ROOT=$PWD
. bench/dvd/fw_sim.sh
FW_JOBS=${FW_JOBS:-4}
OUT="${FW_GUARD_OUT:-$ROOT/.sim/fw_guard}"; REL=${OUT#"$ROOT"/}; mkdir -p "$OUT"
RTL=(dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/fw_guard.sv)

# image <dir> <kind> [file sed-expression]: a player image in <dir>/fw
image() {
    local d=$1 k=$2; rm -rf "$d/fw"; mkdir -p "$d/fw"; cp dvd/fw/*.[chS] dvd/fw/*.ld dvd/fw/Makefile "$d/fw/"
    if [ -n "${3:-}" ]; then sed -i -E "$4" "$d/fw/$3"
        cmp -s "$d/fw/$3" "dvd/fw/$3" && { echo "  mutation did not apply: $d"; return 1; }; fi
    FW_DIR="$d/fw" tools/fw_build.sh $([ "$k" != 0 ] && echo HANG="$k") player.hex >"$d/fw.log" 2>&1
}
# cpu <dir> <kind> <hex> <rtl...>
cpu() {
    local d=$1 k=$2 h=$3; shift 3
    fw_sim_build "$d" fw_guard_cpu_tb "FW_HEX=\"$h\" KIND=$k" "$@" bench/dvd/fw_guard_cpu_tb.sv || return 1
    fw_sim_run "$d" 300; grep -q '^fw_guard_cpu_tb: PASS' "$d/sim.log"
}
policy() { fw_sim_build "$1" fw_guard_tb "" "$2" bench/dvd/fw_guard_tb.sv && { fw_sim_run "$1" 120; grep -q '^fw_guard_tb: PASS' "$1/sim.log"; }; }
arms() { grep -oE '^\[[a-z]+\] FAIL' "$1/sim.log" 2>/dev/null | tr -d '[]' | awk '{print $1}' | sort | xargs; }

for k in 1 2 3 4 5; do fw_par image "$REL/h$k" $k; done; fw_par_wait
for k in 1 2 3 4 5; do [ -s "$OUT/h$k/fw/player.hex" ] || { echo "HANG=$k image: build failed"; grep -E "error|fail" "$OUT/h$k/fw.log" | head -3; echo "RESULT: FAIL"; exit 1; }; done
if [ "${1:-}" != --red ]; then
    one() { local n=$1; shift; "$@" && echo PASS >"$OUT/$n.res" || echo "FAIL ($(arms "$OUT/$n"))" >"$OUT/$n.res"; }
    fw_par one policy policy "$REL/policy" dvd/fw_guard.sv
    fw_par one k0 cpu "$REL/k0" 0 dvd/fw/player.hex "${RTL[@]}"
    for k in 1 2 3 4 5; do fw_par one k$k cpu "$REL/k$k" $k "$REL/h$k/fw/player.hex" "${RTL[@]}"; done; fw_par_wait
    python3 tools/check_fw_stack.py --selftest >"$OUT/stack.log" 2>&1 && { [ ! -s dvd/fw/player.lst ] || \
        python3 tools/check_fw_stack.py dvd/fw/player.lst dvd/fw/player.map >>"$OUT/stack.log" 2>&1; } && echo PASS >"$OUT/stack.res" || echo FAIL >"$OUT/stack.res"
    python3 tools/check_fw_guard_wiring.py >"$OUT/wiring.log" 2>&1 && echo PASS >"$OUT/wiring.res" || { echo FAIL >"$OUT/wiring.res"; cat "$OUT/wiring.log"; }
    rc=0
    for a in policy k0 k1 k2 k3 k4 k5 stack wiring; do echo "[$a] $(cat "$OUT/$a.res")"; grep -q '^PASS' "$OUT/$a.res" || rc=1; done
    [ $rc = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"; exit $rc
fi

# mut <name> <policy|kind> <file> <sed> <arms>
mut() {
    local n=$1 k=$2 f=$3 e=$4 want=$5 d="$REL/m_$1" got hex src=() x
    rm -rf "$d"; mkdir -p "$d"
    case $f in
    dvd/fw/*) image "$d" "$k" "${f#dvd/fw/}" "$e" || { echo "FAIL $n: image" >"$OUT/$n.red"; return; }
              hex="$d/fw/player.hex"; src=("${RTL[@]}");;
    *) sed -E "$e" "$f" >"$d/$(basename "$f")"
       cmp -s "$f" "$d/$(basename "$f")" && { echo "FAIL $n: the mutation did not apply" >"$OUT/$n.red"; return; }
       hex="$REL/h$k/fw/player.hex"; for x in "${RTL[@]}"; do [ "$x" = "$f" ] && src+=("$d/$(basename "$f")") || src+=("$x"); done;;
    esac
    if [ "$k" = policy ]; then policy "$d/s" "$d/$(basename "$f")"; else cpu "$d/s" "$k" "$hex" "${src[@]}"; fi
    got=$(arms "$d/s"); want=$(echo $want | tr ' ' '\n' | sort | xargs)
    [ -n "$got" ] && [ "$got" = "$want" ] && echo "ok   $n: $got" >"$OUT/$n.red" || echo "FAIL $n: failed '$got', want '$want'" >"$OUT/$n.red"
}
rm -f "$OUT"/*.red
G=dvd/fw_guard.sv
fw_par mut early     policy $G 's/still == LIMIT - 1/still == LIMIT \/ 2/' "quiet bite repeat"
fw_par mut noremount policy $G 's/(again <= media \&\& )!no_remount \&\& /\1/' "remount"
fw_par mut anymedia  policy $G 's/again <= media \&\& /again <= /' "remount"
fw_par mut always    policy $G 's/ \&\& bites == 2.d0;/;/' "repeat"
fw_par mut forever   policy $G 's/ \&\& bites != 2.d3;/;/' "repeat"
fw_par mut forget    policy $G 's/assign bitten   = seen;/assign bitten   = seen \& (well != HEALTHY);/' "sticky"
# 2: without the trap vector an exception restarts the firmware with nobody told: no bite
fw_par mut notrap 2 dvd/fw/start.S 's/^( *)\.word +0x30529073/\1nop/' "bite back"
# 3: without the stack check the overflow runs into the data and the CPU carries on with it. What it
# hits depends on the image's layout: here a later access goes wrong too, and is flagged
fw_par mut nocheck 3 dvd/fw/player.c 's/if \((\(g\[0\] \^ m\).*)\) for/if (0 \&\& (\1)) for/' "bite back flag"
# 4: a TCM that takes every store
fw_par mut writable 4 dvd/fw_cpu_sys.sv "s/TCM_RO *= *16'h2800/TCM_RO = 16'h0/" "code flag"
fw_par_wait
python3 tools/check_fw_guard_wiring.py --red >"$OUT/wiring_red.log" 2>&1 && echo "ok   wiring --red" >"$OUT/wiring.red" || { tail -5 "$OUT/wiring_red.log"; echo "FAIL wiring --red" >"$OUT/wiring.red"; }
cat "$OUT"/*.red
grep -q '^FAIL' "$OUT"/*.red && { echo "RED: FAIL"; exit 1; }; echo "RED: PASS"
