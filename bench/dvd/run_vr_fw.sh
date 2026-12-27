#!/usr/bin/env bash
# run_vr_fw.sh -- the firmware's UDF reader and DVD-VR parser (dvd/fw/rd_udf.h, rd_vr.h;
# docs/firmware_model.md 4q) on the host, against the Main's own (dvd_udf.cpp, dvd_vr.cpp) and
# against the fixtures' manifests, which owe nothing to either (tools/check_vr_oracles.py).
# Images: every tools/vr_fixture.py variant, a genisoimage bridge disc where the tool exists,
# and any real ones named in DVD_VR_IMAGES (space separated).
# --red: mutants of the C, each caught by the images beside it.
set -u
cd "$(dirname "$0")/../.."
OUT=.sim/vrfw; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
V="basic longad efe aed anchor_end deleted videots sparable spared vat allcprm wrapmark"
T="$OUT/tree"; mkdir -p "$T/support/dvd"          # Main's includes, stubbed (main/tests does the same)
cp main/support/dvd/*.cpp main/support/dvd/*.h "$T/support/dvd/"
for h in user_io menu video cfg hardware osd file_io spi audio charrom; do : > "$T/$h.h"; done
for v in $V; do python3 tools/vr_fixture.py "$OUT/$v" --variant "$v" || exit 1; done
if command -v genisoimage >/dev/null 2>&1; then
    mkdir -p "$OUT/bridge/files/DVD_RTAV"; V="$V bridge"
    cp "$OUT/basic/VR_MANGR.IFO" "$OUT/basic/VR_MOVIE.VRO" "$OUT/bridge/files/DVD_RTAV/"
    cp "$OUT/basic/expected.bin" "$OUT/basic/manifest.txt" "$OUT/bridge/"
    genisoimage -udf -quiet -o "$OUT/bridge/disc.img" "$OUT/bridge/files"
fi
build() { g++ -O1 -g -fsanitize=address,undefined -fno-sanitize-recover -std=c++17 -Wall -Wno-unused-function \
          -I "$2" -I "$T/support/dvd" -o "$OUT/$1" bench/dvd/vr_fw_host.cpp -pthread 2>"$OUT/$1.build" \
          || { echo "  FAIL $1 (build)"; grep -E "error" "$OUT/$1.build" | head; return 1; }; }
build host dvd/fw || exit 1
for v in $V; do timeout 60 "$OUT/host" "$OUT/$v/disc.img" "$OUT/$v" 2>&1 | head -20; [ "${PIPESTATUS[0]}" = 0 ] || fail=1; done
for f in ${DVD_VR_IMAGES:-}; do timeout 300 "$OUT/host" "$f" 2>&1 | head -20; [ "${PIPESTATUS[0]}" = 0 ] || fail=1; done
red() { # name, variants that must fail, file, sed
    local n=$1 want=$2 got="" v; mkdir -p "$OUT/$n.fw"
    cp dvd/fw/rd_udf.h dvd/fw/rd_uvts.h dvd/fw/rd_vr.h "$OUT/$n.fw/"; sed -i -e "$4" "$OUT/$n.fw/$3"
    cmp -s "dvd/fw/$3" "$OUT/$n.fw/$3" && { echo "  FAIL $n: the sed matched nothing"; fail=1; return; }
    build "$n" "$OUT/$n.fw" || { fail=1; return; }
    for v in $V; do [ $v = bridge ] && continue
        timeout 60 "$OUT/$n" "$OUT/$v/disc.img" "$OUT/$v" >"$OUT/$n.$v.log" 2>&1 || got="$got $v"; done
    if [ "${got# }" = "$want" ]; then echo "  ok   $n -> fails [$want]"
    else echo "  FAIL $n: failed [${got# }], expected [$want]"; fail=1; fi; }
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="
    P="basic longad efe aed anchor_end deleted sparable spared"      # every image that plays
    par red R1_long_step "longad" rd_udf.h 's/step = ft ? 16u : 8u;/step = 8u;/'
    par red R2_efe "efe" rd_udf.h 's/l_ea = PB32(208); l_ad = PB32(212); base = 216;/l_ea = PB32(168); l_ad = PB32(172); base = 176;/'
    par red R3_no_aed "aed" rd_udf.h 's/if (raw >> 30 == 3u) {/if (raw >> 30 == 3u) break; if (0) {/'
    par red R4_anchor_256 "anchor_end" rd_udf.h 's/for (i = 0; i < 3; i++) {   /for (i = 0; i < 3; i += 3) { /;s/if (i == 3) UV_FAIL(UE_ANCHOR)/if (uv_tag() != TAG_AVDP) UV_FAIL(UE_ANCHOR)/'
    par red R5_deleted "deleted" rd_udf.h 's/h\[18\] & 0x0Cu/h[18] \& 0x08u/'
    par red R6_sparable_refused "sparable spared" rd_udf.h 's/if (type == 2u \&\& !spar) {/if (type == 2u) {/'
    par red R7_no_remap "spared" rd_udf.h 's/if (o == pkt) {/if (0) {/'
    par red R8_first_copy "spared" rd_udf.h 's/seq > bseq/seq < bseq/'
    par red R9_vat "vat" rd_udf.h 's/if (type == 2u \&\& !spar) { d->bad = UE_MAP; break; }/if (0) break;/;s/if (d->mapn) { d->bad = UE_MAP; break; }//'
    par red R10_videots "videots" rd_vr.h 's/if (uv_dir(VRN_VTS, 8, \&icb))  /if (0)  /'
    par red R11_serves_cprm "$P allcprm wrapmark" rd_vr.h 's/xd_ifo\[267\] \&\& vr_scrambled(p)/0/'
    par red R12_size_mask "$P allcprm wrapmark" rd_vr.h 's/sec += w \& 0x3FFu; fld += w >> 10;/sec += w; fld += w >> 10;/'
    par red R13_adjacent "$P wrapmark" rd_vr.h 's/((i16(v) \& 0x80u) ? 12u : 0u)/0u/'
    par red R14_mpeg1_aspect "$P wrapmark" rd_vr.h 's/if (va >> 14 == 1u \&\& asp <= 1u)/if (asp <= 1u)/'
    par red R15_mark_start "$P wrapmark" rd_vr.h 's/if (c->at == 0) return;.*$//'
    par red R16_mark_sectors "$P wrapmark" rd_vr.h 's/c->at = c->sec; c->cum += w >> 10;/c->at = c->sec; c->cum += w \& 0x3FFu;/'
    par red R17_cell_order "$P wrapmark" rd_vr.h 's/vr_mark(\&cur, vob - 1u,/vr_mark(\&cur, c < vr.nprog ? c : 0u,/'
    par red R18_stride "$P" rd_vr.h 's/stride = st = body/st = body/;s/stride = 7;/stride = 8;/'
    par red R20_stride_wraps "wrapmark" rd_vr.h 's/st > vr.len \/ nep/st > vr.len/'
    par red R19_run_join "$P wrapmark" rd_vr.h 's/n = xd_fx\[i\].n - off;/n = left;/'
    join
fi
[ $fail = 0 ] && echo "run_vr_fw: ALL PASS" || { echo "run_vr_fw: FAILURES"; exit 1; }
