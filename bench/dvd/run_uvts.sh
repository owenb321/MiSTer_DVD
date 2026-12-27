#!/usr/bin/env bash
# run_uvts.sh -- a DVD-Video image with no ISO9660 file system (or whose ISO9660 leaves VIDEO_TS
# out) mounts from UDF exactly as the same disc does from ISO9660 (docs/firmware_model.md 4q,
# dvd/fw/rd_uvts.h; the images: tools/udf_dvd_fixture.py).
#   host   the file list the firmware takes from UDF, against the ISO9660 directory's
#   rtl    the reader and the CPU: after the directory walk, every sector read is the one the
#          ISO9660 mount reads, for Auto and chosen title sets; frag.img against its list
# --red: firmware mutants, each failing exactly the arms beside it.
# Usage: bench/dvd/run_uvts.sh [--red]
set -u
cd "$(dirname "$0")/../.."
OUT=".sim/uvts"; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
command -v genisoimage >/dev/null 2>&1 || { echo "run_uvts: SKIP (no genisoimage)"; exit 0; }
python3 tools/udf_dvd_fixture.py "$OUT" || exit 1
RD=dvd/dvd_iso_reader.sv TB=bench/dvd/iso_reader_uvts_tb.sv IMGS="udf hidden order frag big" SETS="0 1 2 99" ARMS="udf:0 udf:1 udf:99 hidden:2 order:2 frag:2"
T="$OUT/tree"; mkdir -p "$T/support/dvd"; cp main/support/dvd/*.cpp main/support/dvd/*.h "$T/support/dvd/"
for h in user_io menu video cfg hardware osd file_io spi audio charrom; do : > "$T/$h.h"; done
bhost() { g++ -O1 -fsanitize=address,undefined -fno-sanitize-recover -std=c++17 -Wall -Wno-unused-function -I "$2" \
          -I "$T/support/dvd" -o "$OUT/$1.host" bench/dvd/vr_fw_host.cpp -pthread 2>"$OUT/$1.hb" || { echo "  FAIL $1 (host build)"; grep error "$OUT/$1.hb" | head -4; return 1; }; }
brtl() { iverilog -g2012 "${@:2}" -y dvd -Y .sv -o "$OUT/$1" "$RD" "$TB" 2>"$OUT/$1.build" || { echo "  FAIL $1 (build)"; head -5 "$OUT/$1.build"; return 1; }; }
list() { case $1 in frag|big) echo "$OUT/$1.txt";; *) echo "$OUT/truth.txt";; esac; }
hostarm() { timeout 60 "$OUT/$1.host" "$OUT/$2.img" -dvd "$(list $2)" > "$OUT/$1.$2.hlog" 2>&1; }
run() { timeout 600 vvp -n "$OUT/$1" +IMG="$OUT/$2.img" +TSEL=$3 > "$OUT/$1.$2.$3.log" 2>&1; }
rtlarm() { # build, image, set: the reads from the first file on
    run $1 $2 $3 || return 1
    grep -q '^ISO_READER_UVTS_TB: PASS' "$OUT/$1.$2.$3.log" || return 1
    python3 - "$OUT/$1.$2.$3.log" "$OUT/green.iso.$3.log" "$(list $2)" $2 $3 <<'P'
import sys
got, iso = ([int(l.split()[1]) for l in open(f) if l.startswith('RD ')] for f in sys.argv[1:3])
want = [tuple(map(int, l.split())) for l in open(sys.argv[3])]
lo = min(t[2] for t in want)
got, iso = [x for x in got if x >= lo], [x for x in iso if x >= lo]
s = int(sys.argv[5])
if s == 0:                                      # Auto: the largest set
    size = {}
    for t in want:
        if t[0] and t[1] >= 3: size[t[0]] = size.get(t[0], 0) + t[4]
    s = max(size, key=size.get)
title = [x for t in want if t[0] == s and t[1] >= 3 for x in range(t[2], t[2] + t[3])]
if got[-len(title):] != title:
    print(f'  title set {s}: read {got[-len(title):][:6]}.., want {title[:6]}..'); sys.exit(1)
if sys.argv[4] != 'frag' and got != iso:
    print(f'  not the ISO9660 mount\'s reads: {got[:8]} / {iso[:8]}'); sys.exit(1)
P
}
green() { if "$1" green $2 ${3:-}; then echo "  PASS $1 $2 ${3:-}"; else echo "  FAIL $1 $2 ${3:-}"; tail -3 "$OUT/green.$2"*"log"; fail=1; fi; }
bhost green dvd/fw || exit 1; brtl green || exit 1
for s in $SETS; do par run green iso $s; done; join
for s in $SETS; do grep -q '^ISO_READER_UVTS_TB: PASS' "$OUT/green.iso.$s.log" || { echo "  FAIL the ISO9660 control, set $s"; fail=1; }; done
for i in $IMGS; do par green hostarm $i; done; for a in $ARMS; do par green rtlarm ${a%:*} ${a#*:}; done; join
red() { # name, "host arms", "rtl arms (image:set)", file, sed
    local n=$1 hw=$2 rw=$3 a got="" out defs; shift 3
    out=$(bench/dvd/fw_mut.sh "$OUT/$n.fw" "$@") || { echo "  FAIL $n: mutant not built"; fail=1; return; }
    mapfile -t defs <<< "$out"
    bhost $n "$OUT/$n.fw/fw" || { fail=1; return; }; brtl $n "${defs[@]}" || { fail=1; return; }
    for a in $IMGS; do hostarm $n $a || got="$got $a"; done
    [ "${got# }" = "$hw" ] || { echo "  FAIL $n: host arms [${got# }] failed, expected [$hw]"; fail=1; return; }
    got=""; for a in udf:0 udf:99 hidden:2 order:2 frag:2; do rtlarm $n ${a%:*} ${a#*:} >/dev/null 2>&1 || got="$got $a"; done
    [ "${got# }" = "$rw" ] && echo "  ok   $n -> fails host [$hw], rtl [$rw]" || { echo "  FAIL $n: rtl arms [${got# }] failed, expected [$rw]"; fail=1; }; }
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="; A="udf hidden order frag big"; R="udf:0 udf:99 hidden:2 order:2 frag:2"
    # never looks
    par red U1_no_vts "$A" "$R" rd_vr.h 's/return uv_open(icb) \&\& vt_walk() ? VR_DVD : VR_NOT;/return uv_open(icb) \&\& vt_walk() ? VR_NOT : VR_NOT;/'
    # an ISO9660 disc without VIDEO_TS gives up as it used to (the host never sees the ISO9660)
    par red U2_iso_gives_up "" "hidden:2" rd_mount.h 's/{ m->ph = M_VR; (void)vr_step(r, 1); }  .*$/{ RD_W(W_ISO) = 3u; RD_GO = GO_ERROR; r->live = 0; }/'
    # only the first piece of a file in two
    par red U3_first_piece "frag" "frag:2" rd_uvts.h 's/for (k = 0; k < uv.nfx; k++) {/for (k = 0; k < 1u; k++) {/'
    # the menu's places and the titles' off by one
    par red U4_part "$A" "$R" rd_uvts.h 's/what = VT_MENU + part;/what = VT_IFO + part;/'
    # one digit of the set's number: only a set past 9 can tell where the sectors are
    par red U5_set "$A" "udf:99" rd_uvts.h 's/set = a \* 10u + b;/set = b;/'
    # exactly 1 GiB read by the letter: a file with nothing in it
    par red U6_gib "big" "" rd_udf.h 's/if (raw == 0x40000000u) {/if (0) {/'
    # an empty file is a damaged one
    par red U7_empty "big" "" rd_uvts.h 's/if (k \&\& !uv.size_hi \&\& !uv.size) continue;/if (0) continue;/'
    join
fi
[ $fail -eq 0 ] && { echo "run_uvts: ALL PASS"; exit 0; } || { echo "run_uvts: FAILURES"; exit 1; }
