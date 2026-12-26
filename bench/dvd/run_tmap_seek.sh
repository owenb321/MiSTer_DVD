#!/usr/bin/env bash
#
# run_tmap_seek.sh -- TIME seek through the disc's VTS time map (Phase 8b reopened,
# issue #127; dvd/fw/rd_tmap.h, JOB_TMAP; docs/dvd_nav.md "Time map seek").
#
#   ./bench/dvd/run_tmap_seek.sh          # GREEN: the TMAP bench + the reader
#                                         # scrub/seek benches it must not disturb
#   ./bench/dvd/run_tmap_seek.sh --red    # ...then one mutation per claim
#
# iso_reader_tmap_tb scores the LANDING SECTOR, read out of the delivered bytes
# (every fixture sector carries its own RBN), never a signal the lookup names.
# Each mutant must fail, and must fail the check NAMED for it (memory:
# bench-that-cannot-fail). A mutant that does not compile is BROKEN, not caught.
set -u -o pipefail
cd "$(dirname "$0")/../.."

IV="iverilog -g2012"
rc=0
mkdir -p .sim; SCR=$(mktemp -d "$PWD/.sim/tmap_seek.XXXX")   # inside the repo: fw_mut.sh
trap 'rm -rf "$SCR"' EXIT
OUT="$SCR"; source bench/dvd/par_arms.sh
RD="dvd/dvd_iso_reader.sv -y dvd -Y .sv"

run_tb() {   # name -> passes if its own PASS banner prints
  local tb=$1 banner=$2
  if $IV -o "$SCR/$tb" $RD "bench/dvd/$tb.sv" > "$SCR/$tb.build" 2>&1 \
     && vvp "$SCR/$tb" > "$SCR/$tb.log" 2>&1 && grep -q "$banner" "$SCR/$tb.log"; then
    echo "  ok   $tb"
  else
    echo "  FAIL $tb"; grep -E "FAIL|TIMEOUT|error" "$SCR/$tb.log" "$SCR/$tb.build" | head -5; rc=1
  fi
}

echo "### GREEN"
$IV -DTMAP_RACE -o "$SCR/tm" $RD bench/dvd/iso_reader_tmap_tb.sv 2>/dev/null || rc=1
vvp "$SCR/tm" > "$SCR/tm.log" 2>&1 || rc=1
grep -E "ok:|FAIL|PASSED" "$SCR/tm.log"
echo "-- the reader seek benches it must not disturb"
run_tb iso_reader_scrub_tb "ALL TESTS PASSED"
run_tb iso_reader_seek_tb  "ALL TESTS PASSED"
run_tb iso_reader_chapter_tb "PASS"
echo "-- scrub_ctrl: the held scrub counts seconds (T21-T27)"
if $IV -o "$SCR/sc" dvd/scrub_ctrl.sv bench/dvd/scrub_ctrl_tb.sv > /dev/null 2>&1 \
   && vvp "$SCR/sc" > "$SCR/sc.log" 2>&1 && grep -q "ALL TESTS PASSED" "$SCR/sc.log"; then
  echo "  ok   scrub_ctrl_tb"
else
  echo "  FAIL scrub_ctrl_tb"; grep FAIL "$SCR/sc.log" | head -5; rc=1
fi

# emu.sv has no bench: the seam that hands the reader its time is read out of the file.
echo "-- emu wiring"
python3 tools/check_tmap_seek_wiring.py || rc=1

[ "${1:-}" = "--red" ] || exit $rc

echo "### RED: the wiring gate must fail main's emu.sv and each re-regression"
python3 tools/check_tmap_seek_wiring.py --red || rc=1

echo "### RED (each mutant must fail its own check)"
mutant() {   # label, "rtl" or a dvd/fw file, sed expression, the check that must fail
  local label=$1 tgt=$2 sedx=$3 want=$4 id=${1%% *} src=dvd/dvd_iso_reader.sv out defs=() race=()
  [ "$want" = "G " ] && race=(-DTMAP_RACE)
  if [ "$tgt" = rtl ]; then
    src="$SCR/$id.sv"; sed "$sedx" dvd/dvd_iso_reader.sv > "$src"
    if cmp -s "$src" dvd/dvd_iso_reader.sv; then
      echo "  BROKEN $label: the sed matched nothing"; fail=1; return
    fi
  elif out=$(bench/dvd/fw_mut.sh "$SCR/$id.fw" "$tgt" "$sedx"); then
    mapfile -t defs <<< "$out"
  else
    echo "  BROKEN $label: firmware mutant not built"; fail=1; return
  fi
  if ! $IV ${race[@]+"${race[@]}"} ${defs[@]+"${defs[@]}"} -y dvd -Y .sv -o "$SCR/$id" "$src" \
       bench/dvd/iso_reader_tmap_tb.sv > "$SCR/$id.build" 2>&1; then
    echo "  BROKEN $label: mutant does not compile (a build error is not a catch)"; fail=1; return
  fi
  timeout 900 vvp "$SCR/$id" > "$SCR/$id.log" 2>&1
  if grep -q "FAIL: $want" "$SCR/$id.log"; then
    echo "  ok     $label -> $(grep "FAIL: $want" "$SCR/$id.log" | head -1 | sed 's/^ *//' | cut -c1-110)"
  else
    echo "  MISSED $label: no 'FAIL: $want'"; grep FAIL "$SCR/$id.log" | head -3; fail=1
  fi
}

par mutant "M1 discontinuity bit not masked" rd_tmap.h 's/e = sh_be32(r, 0) & 0x7FFFFFFFu;/e = sh_be32(r, 0);/' "A1"
par mutant "M2 entry index off by one"       rd_tmap.h 's/: m->k - 1u;/: m->k;/' "A1"
par mutant "M3 no plausibility check"        rd_tmap.h 's/hi < lo || hi > r->k.tlast ||/hi < lo ||/' "D "
par mutant "M4 the header is never cached"   rd_tmap.h 's/if (m->v) {/if (0) {/' "A4"
par mutant "M5 the cache survives a remount" rd_walk.h '/^    r->t.v = 0;$/d' "B1"
par mutant "M6 no interpolation"             rd_tmap.h 's/+ (m->k >= m->nent ? 0u/+ (m->k < 65536u ? 0u/' "B1"
par mutant "M7 the time request is ignored"  rtl "s/seek_tm      <= seek_tm_req;/seek_tm      <= 1'b0;/" "A1"
par mutant "M8 t=0 lands on entry 0"         rd_tmap.h 's/lo = m->k == 0 ? r->k.tstart : e;/lo = e;/' "A2"
par mutant "M9 a stale result overwrites a newer seek" rtl "s/11'h490: if (!seek_pending) seek_rbn_l/11'h490: seek_rbn_l/" "G "
par mutant "M10 a newer seek leaves the job open" rtl "/fw_on        <= 1'b0;          \/\/ a newer seek/d" "G "
join

echo "### RED: scrub_ctrl's time accumulator (each must fail its own arm)"
smutant() {  # label, sed expression, grep for the arm that must fail
  local label=$1 sedx=$2 want=$3
  local mut="$SCR/scrub_ctrl.sv"
  sed -E "$sedx" dvd/scrub_ctrl.sv > "$mut"
  if cmp -s "$mut" dvd/scrub_ctrl.sv; then echo "  BROKEN $label: the sed matched nothing"; rc=1; return; fi
  if ! $IV -o "$SCR/sm" "$mut" bench/dvd/scrub_ctrl_tb.sv > "$SCR/smb.log" 2>&1; then
    echo "  BROKEN $label: mutant does not compile"; rc=1; return; fi
  vvp "$SCR/sm" > "$SCR/sm.log" 2>&1
  if grep -q "FAIL: $want" "$SCR/sm.log"; then
    echo "  ok     $label -> $(grep "FAIL: $want" "$SCR/sm.log" | head -1 | sed 's/^ *//')"
  else
    echo "  MISSED $label: no 'FAIL: $want'"; grep FAIL "$SCR/sm.log" | head -3; rc=1
  fi
}
smutant "S1 the tier-0 time rate is wrong"   "s/TR0 = 12'd14/TR0 = 12'd16/" "T21"
smutant "S2 time seek without a live clock"  's/seek_tm_req <= tm_title \&\& t_ok;/seek_tm_req <= tm_title;/' "T27"
smutant "S3 no clamp at the title's end"     's/\(t_fwd > t_cap\) \? t_cap\[16:0\] :/1'"'"'b0 ? t_cap[16:0] :/' "T24"
smutant "S4 a flip keeps the old time"       '/^                    pend_t <= 22.d0;$/d' "T26"
smutant "S5 a jump inherits the scrub time"  '/t_ok         <= 1.b0;            \/\/ a jump/d' "T25"

exit $rc
