#!/usr/bin/env bash
# run_vr_map.sh -- a DVD recorder disc's image played by the core alone: the firmware's parse,
# the reader's mapped linear stream, the track table and the aspect patch together
# (docs/firmware_model.md 4q; bench/dvd/iso_reader_vr_tb.sv has the modes). The parse alone,
# over more images and faster, is run_vr_fw.sh.
# --red: RTL and firmware mutants, each failing exactly the arms beside it.
# Usage: bench/dvd/run_vr_map.sh [--red]
set -u
cd "$(dirname "$0")/../.."
OUT=".sim/vrmap"; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
RD=dvd/dvd_iso_reader.sv SA=dvd/seq_aspect.sv TS=dvd/toc_store.sv TB=bench/dvd/iso_reader_vr_tb.sv
GREEN="${ONLY:-basic:play basic:seek spared:play spared:seek longad:play aed:play deleted:play allcprm:stop videots:flat vat:flat}"
RARMS="basic:play basic:seek spared:play allcprm:stop videots:flat"
for v in basic spared longad aed deleted allcprm videots vat; do
    python3 tools/vr_fixture.py "$OUT/$v" --variant $v || exit 1
    python3 - "$OUT/$v" <<'P' || exit 1
import sys
d = sys.argv[1]; m = dict(l.strip().split('=', 1) for l in open(d + '/manifest.txt') if '=' in l)
exp = open(d + '/expected.bin', 'rb').read(); vro = open(d + '/VR_MOVIE.VRO', 'rb').read()
toc = [t.split(':') for t in m.get('toc', '').split(',') if t]
# the headers a correct reader changes: this sector of expected.bin is not one of the VRO's
raw = {vro[i:i + 2048] for i in range(0, len(vro), 2048)}
n16 = sum(exp[i:i + 2048] not in raw for i in range(0, len(exp), 2048))
with open(d + '/facts.txt', 'w') as f:
    print(m.get('protected', 0), m.get('toc_total', 0), len(toc), n16, file=f)
    for t in toc: print(*t, file=f)
P
done
if command -v genisoimage >/dev/null 2>&1; then     # both file systems; and an ISO9660 with neither
    mkdir -p "$OUT/bridge/files/DVD_RTAV" "$OUT/bare/files"; cp "$OUT/basic/facts.txt" "$OUT/basic/expected.bin" "$OUT/bridge/"
    cp "$OUT/basic/VR_MANGR.IFO" "$OUT/basic/VR_MOVIE.VRO" "$OUT/bridge/files/DVD_RTAV/"
    genisoimage -udf -quiet -o "$OUT/bridge/disc.img" "$OUT/bridge/files" || exit 1
    head -c 400000 /dev/zero > "$OUT/bare/files/A.TXT"; : > "$OUT/bare/expected.bin"; echo "-1 0 0 0" > "$OUT/bare/facts.txt"
    genisoimage -udf -quiet -o "$OUT/bare/disc.img" "$OUT/bare/files" || exit 1
    [ -n "${ONLY:-}" ] || GREEN="$GREEN bridge:play bare:stop"
else echo "  SKIP bridge, bare: no genisoimage"; fi
build() { # name, reader, aspect, store, iverilog flags...
    iverilog -g2012 "${@:5}" -o "$OUT/$1" "$2" "$3" "$4" dvd/ps_demux.sv dvd/ps_stream_fifo.sv "$TB" -y dvd -Y .sv \
        2>"$OUT/$1.build" || { echo "  FAIL $1 (build)"; head -5 "$OUT/$1.build"; return 1; }; }
arm() { local l="$OUT/$1.${2/:/.}.log"; timeout 900 vvp -n "$OUT/$1" +DIR="$OUT/${2%:*}" +MODE=${2#*:} > "$l" 2>&1
        grep -q '^ISO_READER_VR_TB: PASS' "$l"; }
green() { if arm green $1; then echo "  PASS $1  $(grep -hE 'cycles|bytes,' "$OUT/green.${1/:/.}.log" | sed 's/^.*: //' | tr '\n' ' ')"
          else echo "  FAIL $1"; grep -E 'FAIL|FATAL' "$OUT/green.${1/:/.}.log" | head -6; fail=1; fi; }
red() { # name, arms that must fail
    local n=$1 want=$2 got="" a
    for a in $RARMS; do arm $n $a || got="$got $a"; done
    if [ "${got# }" = "$want" ]; then echo "  ok   $n -> fails [$want]"
    else echo "  FAIL $n: failed [${got# }], expected [$want]"; fail=1; fi; }
redrtl() { # name, arms, file, sed
    local n=$1 want=$2 file=$3 r=$RD s=$SA t=$TS m="$OUT/$1.sv"
    sed "$4" "$file" > "$m"; cmp -s "$file" "$m" && { echo "  FAIL $n: the sed matched nothing"; fail=1; return; }
    case $file in $RD) r=$m;; $SA) s=$m;; $TS) t=$m;; esac
    build $n $r $s $t || { fail=1; return; }; red $n "$want"; }
redfw() { local n=$1 want=$2 out defs; shift 2
    out=$(bench/dvd/fw_mut.sh "$OUT/$n.fw" "$@") || { echo "  FAIL $n: mutant not built"; fail=1; return; }
    mapfile -t defs <<< "$out"; build $n $RD $SA $TS "${defs[@]}" || { fail=1; return; }; red $n "$want"; }
build green $RD $SA $TS || exit 1
for a in $GREEN; do par green $a; done; join
python3 tools/check_vr_map_wiring.py ${1:+$1} || fail=1
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="; PL="basic:play basic:seek spared:play"
    # the run is never seen to end: the stream runs on into the next fragment's neighbours
    par redrtl M1_no_end "$PL" $RD 's/if (strm_blk + 32.d1 == map_end) map_ok <= 1.b0;.*$//'
    # a seek keeps the run it left
    par redrtl M2_seek_keeps "basic:seek" $RD 's/^\( *\)map_ok    <= 1.b0;          \/\/ a mapped stream asks.*$//'
    # a read goes out before the run is there
    par redrtl M3_no_wait "$PL" $RD 's/ \&\& (!map_on || map_ok)) begin/) begin/'
    # the aspect changes when the run is written, not when its bytes leave (a seek flushes the cache, so it cannot tell)
    par redrtl M4_early_aspect "basic:play spared:play" $RD 's/asp_pend \&\& rd_ptr == asp_at/asp_pend/'
    par redrtl M5_no_patch "$PL" $SA 's/cnt == 3.d4 \&\& force_asp/cnt == 3'"'"'d5 \&\& force_asp/'
    # an aspect that outlives its recording
    par redfw M6_aspect_stays "$PL" rd_vr.h 's/RD_W(W_MAP_ASP) = xd_run\[i\].asp;/if (xd_run[i].asp) RD_W(W_MAP_ASP) = xd_run[i].asp;/'
    par redrtl M7_table_flag "$PL" $TS 's/ram_wd <= {fw_wdata\[26:10\], word};/ram_wd <= {1'"'"'b0, fw_wdata[25:10], word};/'
    par redfw M8_not_an_error "allcprm:stop" rd_vr.h 's/return vr.nprot ? VR_NONE : VR_NOT;/return VR_NOT;/'
    join
fi
[ $fail -eq 0 ] && { echo "run_vr_map: ALL PASS"; exit 0; } || { echo "run_vr_map: FAILURES"; exit 1; }
