#!/usr/bin/env bash
# run_flat.sh -- a plain .mpg/.VOB's exact running time, worked out by the core at the mount
# (docs/firmware_model.md 4q "Job 4", dvd/fw/rd_flat.h).
#   host   the probe against the Main's (dvd_flat.cpp) and the rate tools/flat_fixture.py knows;
#          real files too, named in DVD_FLAT_FILES (one a line)
#   rtl    the reader, the CPU and toc_store: the table, then the stream from byte 0; and the
#          Main's table arriving early, in the middle of the probe, unseen, and after it
# --red: mutants, each failing exactly the arms beside it.
# Usage: bench/dvd/run_flat.sh [--red]
set -u
cd "$(dirname "$0")/../.."
OUT=".sim/flat"; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
python3 tools/flat_fixture.py "$OUT" || exit 1
RD=dvd/dvd_iso_reader.sv TS=dvd/toc_store.sv TB=bench/dvd/iso_reader_flat_tb.sv
HOSTS="mpeg2 mpeg1 cross wrap small sparse tail second marks restart band"
ARMS="mpeg2 small restart mpeg2+MAIN=100 mpeg2+MAIN=60000 mpeg2+MAIN=60000+DEAF small+MAIN=400000"
T="$OUT/tree"; mkdir -p "$T/support/dvd"; cp main/support/dvd/*.cpp main/support/dvd/*.h "$T/support/dvd/"
for h in user_io menu video cfg hardware osd file_io spi audio charrom; do : > "$T/$h.h"; done
bhost() { g++ -O1 -fsanitize=address,undefined -fno-sanitize-recover -std=c++17 -Wall -Wno-unused-function -I "$2" \
          -I "$T/support/dvd" -o "$OUT/$1.host" bench/dvd/flat_fw_host.cpp 2>"$OUT/$1.hb" || { echo "  FAIL $1 (host build)"; grep error "$OUT/$1.hb" | head -4; return 1; }; }
brtl() { iverilog -g2012 "${@:3}" -y dvd -Y .sv -o "$OUT/$1" "$RD" "$2" "$TB" 2>"$OUT/$1.build" || { echo "  FAIL $1 (build)"; head -5 "$OUT/$1.build"; return 1; }; }
hostarm() { timeout 60 "$OUT/$1.host" "$OUT/$2.mpg" "$(cat "$OUT/$2.txt")" > "$OUT/$1.$2.hlog" 2>&1; }
rtlarm() { local v=${2%%+*} p=""; [ "$v" = "$2" ] || p="+${2#*+}"
    timeout 900 vvp -n "$OUT/$1" +IMG="$OUT/$v.mpg" +RATE="$(cat "$OUT/$v.txt")" ${p//+/ +} > "$OUT/$1.$2.log" 2>&1
    grep -q '^ISO_READER_FLAT_TB: PASS' "$OUT/$1.$2.log"; }
green() { if $1 green $2; then echo "  PASS $1 $2"; else echo "  FAIL $1 $2"; tail -3 "$OUT/green.$2".*log; fail=1; fi; }
bhost green dvd/fw || exit 1; brtl green $TS || exit 1
for v in $HOSTS; do par green hostarm $v; done; for a in $ARMS; do par green rtlarm $a; done; join
[ -z "${DVD_FLAT_FILES:-}" ] || while IFS= read -r f; do [ -z "$f" ] || timeout 60 "$OUT/green.host" "$f" || fail=1; done <<< "$DVD_FLAT_FILES"
red() { # name, "host arms", "rtl arms", file (dvd/fw/.. or toc_store), sed
    local n=$1 hw=$2 rw=$3 file=$4 a got="" out defs=() ts=$TS fw=dvd/fw
    if [ "$file" = "$TS" ]; then
        ts="$OUT/$n.sv"; sed "$5" "$TS" > "$ts"; cmp -s "$TS" "$ts" && { echo "  FAIL $n: the sed matched nothing"; fail=1; return; }
    else out=$(bench/dvd/fw_mut.sh "$OUT/$n.fw" "$file" "$5") || { echo "  FAIL $n: mutant not built"; fail=1; return; }
        mapfile -t defs <<< "$out"; fw="$OUT/$n.fw/fw"; fi
    bhost $n "$fw" || { fail=1; return; }; brtl $n "$ts" "${defs[@]}" || { fail=1; return; }
    for a in $HOSTS; do hostarm $n $a || got="$got $a"; done
    [ "${got# }" = "$hw" ] || { echo "  FAIL $n: host arms [${got# }] failed, expected [$hw]"; fail=1; return; }
    got=""; for a in $ARMS; do rtlarm $n $a || got="$got $a"; done
    [ "${got# }" = "$rw" ] && echo "  ok   $n -> fails host [$hw], rtl [$rw]" || { echo "  FAIL $n: rtl arms [${got# }] failed, expected [$rw]"; fail=1; }; }
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="; H=rd_flat.h
    # never timed: the stream still plays
    par red F1_untimed "" "mpeg2 small" rd_mount.h 's/if (m->vd == 16u \&\& m->ps)/if (0)/'
    # the clock is not checked inside
    par red F2_no_samples "restart" "restart" $H 's/if (blocks > 4u \* FL_WIN)/if (0)/'
    # the last stamp, not the latest: one frame, which shows in a rate only when the file is short
    par red F3_last_not_latest "cross small sparse tail" "small" $H 's/if (d < FL_HALF \&\& d > fl.last) fl.last = d;/if (d < FL_HALF) fl.last = d;/'
    # another video stream's clock
    par red F4_any_stream "second" "" $H 's/if (fl.sid \&\& c != fl.sid) return;//'
    # no marker bits
    par red F5_no_markers "marks" "" $H 's/ || !(b0 \& b2 \& b4 \& 1u)//'
    # headers that cross a sector end are not seen
    par red F6_no_carry "cross" "" $H 's/int o = fl.have ? -(int)FL_CARRY : 0/int o = 0/'
    # MPEG-1's stuffing taken for the stamp
    par red F7_no_stuffing "mpeg1 cross" "" $H 's/b == 0xFFu \&\& k < 16u/b == 0xFFu \&\& k < 1u/'
    # the tail is looked at once, 16 sectors
    par red F8_short_tail "tail" "" $H 's/at < win \&\& fl.n < FL_ENOUGH; )/at < FL_CHUNK; )/'
    # the frame the last picture stays up
    par red F9_no_frame "cross small sparse tail" "small" $H 's/dur = fl.last + fl.frame;/dur = fl.last;/'
    # reads on after the Main's table came
    par red F10_reads_on "" "mpeg2+MAIN=100 mpeg2+MAIN=60000" $H 's/if (fl_taken() || !uv_rd(lba))/if ((fl_taken() \&\& !n) || !uv_rd(lba))/'
    # writes over the Main's table
    par red F11_no_owner "" "mpeg2+MAIN=60000+DEAF" $TS 's/if (fw_w \&\& !dl_own \&\& /if (fw_w \&\& /'
    join
fi
[ $fail -eq 0 ] && { echo "run_flat: ALL PASS"; exit 0; } || { echo "run_flat: FAILURES"; exit 1; }
