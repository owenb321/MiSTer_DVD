#!/usr/bin/env bash
# run_vcd_sub.sh -- a VCD/SVCD's subtitles (dvd/fw/pbsub.h, dvd/cd_sub.sv; docs/vcd_svcd.md 3e).
#   host   the firmware's converter over random units, OGT and CVD, whole and damaged: the DVD unit
#          it writes, decoded by tools/spu_ref.py, is the picture tools/vcd_sub.py drew
#   disc   reader, demux, mailbox, the firmware on its CPU and spu_decode over a small raw image
# SEEDS=<n>: random runs (60). --red: mutants of the C and of the RTL, each caught.
# Two-state (Verilator) only: half a second of film is out of Icarus's reach.
set -u
cd "$(dirname "$0")/../.."
. bench/dvd/fw_sim.sh
OUT=.sim/vcdsub_gate; rm -rf "$OUT"; mkdir -p "$OUT"; fail=0; export OUT
trap 'rm -rf "$OUT"' EXIT
SEEDS=${SEEDS:-60}; HOSTS="host"; MUT=()
build() { g++ -O1 -g -fsanitize=address,undefined -fno-sanitize-recover -std=c++17 -Wall -Wno-unused-function \
          -I "$2" -I dvd/fw -o "$OUT/$1" bench/dvd/vcd_sub_host.cpp 2>"$OUT/$1.build" \
          || { echo "  FAIL $1 (build)"; grep error "$OUT/$1.build" | head; return 1; }; }
arm() { local p=$OUT/s$1 h r
    python3 tools/vcd_sub.py make "$1" "$p" || { echo "host MAKE $1"; return; }
    for h in $HOSTS; do timeout 100 "$OUT/$h" "$p" >"$p.$h" 2>&1
        r=$(python3 tools/vcd_sub.py check "$p" "$p.$h" 2>&1 | tail -1); echo "$h ${r:-DIED} (seed $1)"; done
    rm -f "$p" "$p".*; }
export -f arm
mutant() { mkdir -p "$OUT/$1.fw"; sed -e "$2" dvd/fw/pbsub.h >"$OUT/$1.fw/pbsub.h"
    cmp -s dvd/fw/pbsub.h "$OUT/$1.fw/pbsub.h" && { echo "  FAIL $1: the sed matched nothing"; fail=1; return; }
    build "$1" "$OUT/$1.fw" && { HOSTS="$HOSTS $1"; MUT+=("$1"); } || fail=1; }
RTL="dvd/dvd_iso_reader.sv dvd/toc_store.sv dvd/ps_demux.sv dvd/cd_sub.sv dvd/spu_decode.sv"
sim() { # name, kind, picture width, file to mutate, sed -> $OUT/<name>/verdict
    local d=$OUT/$1 f files=""; mkdir -p "$d"
    for f in $RTL; do
        if [ "$f" = "${4:-}" ]; then sed -e "$5" "$f" >"$d/$(basename "$f")"; cmp -s "$f" "$d/$(basename "$f")" && { echo "NOMATCH" >"$d/verdict"; return; }; f=$d/$(basename "$f"); fi
        files="$files $f"; done
    fw_sim_build "$d" vcd_sub_tb "FW_HEX=\"dvd/fw/player_ov.hex\"" dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv \
        $files bench/dvd/vcd_sub_tb.sv -y dvd || { echo "BUILD" >"$d/verdict"; grep %Error "$d/build.log" | head -3; return; }
    fw_sim_run "$d" 300 +DISC="$OUT/$2/disc.bin" +LOG="$d/log" +UNTIL=48000 +WIDTH="$3"
    grep -q "vcd_sub_tb: done" "$d/sim.log" || { echo "[died]" >"$d/verdict"; tail -2 "$d/sim.log"; return; }
    python3 tools/vcd_sub.py disccheck "$OUT/$2" "$d/log" >"$d/verdict" 2>&1; rm -rf "$d/obj" "$d/log"; }

build host dvd/fw || exit 1
if [ "${1:-}" = "--red" ]; then
    mutant R1_lost_packet   's/else if (!si.on || b != si.pkt + 1u) si.on = 0, si.skip = 1;//'
    mutant R2_other_stream  's/si.skip = b != sel - 1u;/si.skip = 0;/'
    mutant R3_odd_lines     's/if (sb.o2) sc.p = sb.o2;//'
    mutant R4_to_the_edge   's/if (eol \&\& n >= 64u)/if (n >= 64u)/'
    mutant R5_same_byte     's/n ? n : 0x33u/n ? n : 0x00u/'
    mutant R6_no_halving    's/sb.wd > w;/0;/;s/sc.wd > w;/0;/'
    mutant R7_early         's/(int32_t)(e < SB_LEAD ? e : SB_LEAD)/(int32_t)SB_LEAD/'
    mutant R8_too_big       's/if (sc.n > SB_CAP) .*//'
    mutant R9_command       's/i += sb_b(i) ? 5u : 1u;/i += 1u;/'
    mutant R10_ring         's/return (uint8_t \*)xd_run + (i >= SB_RING ? i - SB_RING : i);/return (uint8_t *)xd_run + i % 65536u;/'
    mutant R11_colours      's/sb.set ? 8u : 4u) + i/sb.set ? 4u : 8u) + i/;s/k = sb.set ? 8u : 4u/k = 4u/'
fi
export HOSTS
seq "$SEEDS" | xargs -P "${VCD_JOBS:-8}" -I{} bash -c 'arm {}' >"$OUT/log"
n=$(grep -c "^host ok" "$OUT/log"); grep "^host" "$OUT/log" | grep -v "^host ok" | head
if [ "$n" = "$SEEDS" ]; then echo "  ok   $n random runs"; else echo "  FAIL $n of $SEEDS random runs"; fail=1; fi
for m in "${MUT[@]:-}"; do [ -n "$m" ] || continue
    c=$(grep "^$m " "$OUT/log" | grep -vc "^$m ok")
    if [ "$c" -gt 0 ]; then echo "  ok   $m -> $c runs ($(grep "^$m " "$OUT/log" | grep -v "^$m ok" | head -1 | cut -d' ' -f2- | cut -c1-90))"
    else echo "  FAIL $m: no run differs"; fail=1; fi; done

python3 tools/vcd_sub.py disc ogt "$OUT/ogt"; python3 tools/vcd_sub.py disc cvd "$OUT/cvd"
RED=()
red() { RED+=("$1"); fw_par sim "$@"; }
fw_par sim svcd ogt 480
fw_par sim cvd2 cvd 352
if [ "${1:-}" = "--red" ]; then
    red D1_no_wait   ogt 480 dvd/cd_sub.sv   's/~cd | ~full;/1'"'"'b1;/'
    red D2_first     ogt 480 dvd/cd_sub.sv   's/cd ? out_sub\[8\]              : d_first/cd ? 1'"'"'b0 : d_first/'
    red D3_last      ogt 480 dvd/ps_demux.sv "s/assign sp_last .*/assign sp_last = 1'b0;/"
    red D4_kind      cvd 352 dvd/ps_demux.sv "s/sp_track\[4\] ? (in_byte == 8'h70)/1'b1 ? (in_byte == 8'h70)/"
    red D5_seen      ogt 480 dvd/ps_demux.sv "s/strm_seen\[4'd1 + /strm_seen[4'd2 + /"
fi
fw_par_wait
for a in svcd cvd2; do v=$(cat "$OUT/$a/verdict"); case $v in *PASS*) echo "  ok   $a: $v";; *) echo "  FAIL $a: "$v; fail=1;; esac; done
for m in "${RED[@]:-}"; do [ -n "$m" ] || continue; v=$(cat "$OUT/$m/verdict" | tr '\n' ' ')
    case $v in "["*) echo "  ok   $m -> $v";; *) echo "  FAIL $m: $v"; fail=1;; esac; done
[ $fail = 0 ] && echo "run_vcd_sub: ALL PASS" || echo "run_vcd_sub: FAILED"
exit $fail
