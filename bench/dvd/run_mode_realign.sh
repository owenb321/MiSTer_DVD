#!/usr/bin/env bash
#
# run_mode_realign.sh — the issue #42 gate: a mid-title `Video Output` change must
# re-align the reader instead of flushing mid-parse, and a garbage sequence header must
# not flip the PAL/NTSC verdict.
#
# Design: docs/single_raster_analog.md §6.  Modules: dvd/mode_realign.sv, dvd/pal_detect.sv.
#
# Default: the GREEN suite (the shipped RTL). Everything must pass.
#
# --red: run the PRE-FIX variants FIRST (failures EXPECTED, printed for reference), then
# the GREEN suite. The pre-fix behaviour is modelled inside each bench and selected by a
# plusarg, so one compile covers both arms:
#   mode_realign_tb       +realign=0  -> mode_switch straight into flush_ctl, no seek
#   mode_realign_chain_tb +realign=0  -> the reader never moves; the flush lands mid-VOBU
#   pal_detect_tb         +hyst=0     -> the old two-line verdict rule, verbatim
#
set -e
cd "$(dirname "$0")/../.."

echo "### build"
iverilog -g2012 -o bench/dvd/mode_realign_sim \
  dvd/mode_realign.sv bench/dvd/mode_realign_tb.sv
iverilog -g2012 -o bench/dvd/mode_realign_chain_sim \
  dvd/dvd_iso_reader.sv dvd/bcd_time_add.sv dvd/flush_ctl.sv dvd/mode_realign.sv \
  bench/dvd/mode_realign_chain_tb.sv
iverilog -g2012 -I rtl/mpeg2 -o bench/dvd/held_raster_sim \
  dvd/resample_addrgen.v rtl/mpeg2/mem_addr.v bench/dvd/held_raster_tb.sv
iverilog -g2012 -o bench/dvd/pal_detect_sim \
  dvd/pal_detect.sv bench/dvd/pal_detect_tb.sv
# The re-align rides the reader's existing raw-RBN seek + VOBU-snap contract, so that
# bench is part of this gate: TEST9 is the one-probe cost claim the design leans on.
iverilog -g2012 -o bench/dvd/iso_reader_seek_sim \
  dvd/dvd_iso_reader.sv dvd/bcd_time_add.sv bench/dvd/iso_reader_seek_tb.sv
# flush_ctl is unchanged by this work; its matrix (rows [7]-[9] = the fallback leg) is a
# regression, not a new test.
iverilog -g2012 -o bench/dvd/flush_ctl_sim \
  dvd/flush_ctl.sv bench/dvd/flush_ctl_tb.sv

if [ "$1" = "--red" ]; then
  echo
  echo "### RED — pre-fix variants, FAILURES EXPECTED"
  echo "--- mode_realign_tb +realign=0"
  vvp bench/dvd/mode_realign_sim +realign=0 || true
  echo "--- mode_realign_chain_tb +realign=0"
  vvp bench/dvd/mode_realign_chain_sim +realign=0 || true
  echo "--- pal_detect_tb +hyst=0"
  vvp bench/dvd/pal_detect_sim +hyst=0 || true

  # THE MOUNT WINDOW (issue #205; dvd/mode_realign.sv header). One mutation per claim,
  # each must fail EXACTLY its own arms of mode_realign_tb (the set is compared).
  echo
  echo "### RED — mount-window mutations, each must fail exactly its arms"
  md=$(mktemp -d)
  mw_red() {  # name want-arms old1 new1 [old2 new2 ...]
    local name=$1 want=$2; shift 2
    python3 - dvd/mode_realign.sv "$md/mode_realign.sv" "$@" <<'PYEOF' || { echo "  FAIL $name: mutation did not apply"; mw_fail=1; return; }
import sys
src, out, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for old, new in zip(pairs[0::2], pairs[1::2]):
    if s.count(old) != 1:
        sys.exit("RED anchor moved (%d hits): %s" % (s.count(old), old))
    s = s.replace(old, new)
open(out, 'w').write(s)
PYEOF
    iverilog -g2012 -o "$md/sim" "$md/mode_realign.sv" bench/dvd/mode_realign_tb.sv || { echo "  FAIL $name: did not build"; mw_fail=1; return; }
    timeout 300 vvp "$md/sim" > "$md/log" 2>&1 || true   # a mutant $fatal-s: expected
    local got exp
    got=$(grep -oE '^FAIL: *\[[0-9a-z]+\]' "$md/log" | grep -oE '\[[0-9a-z]+\]' | sort -u | tr '\n' ' ')
    exp=$(echo "$want" | tr ' ' '\n' | grep . | sort -u | tr '\n' ' ')
    if grep -q "ALL TESTS PASSED" "$md/log"; then echo "  FAIL $name: passed -- the bench cannot see it"; mw_fail=1
    elif [ "$got" = "$exp" ]; then echo "  PASS $name (failed exactly $got)"
    else echo "  FAIL $name: failed {$got}, want {$exp}"; mw_fail=1; fi
  }
  mw_fail=0
  # [10] also fails under W2/W4, rightly: it runs straight after [9]'s mount with
  # video_live held HIGH, so it is a second stuck-HIGH case besides [20].
  mw_red "W1 the window never opens" "[18a] [21] [22] [23]" \
    "mount_win <= 1'b1;" "mount_win <= 1'b0;"
  mw_red "W2 the first picture does not close it" "[10a] [10b] [19a] [19b] [20] [22]" \
    "if (~|mw_tail)  mount_win <= 1'b0;" "if (1'b0)       mount_win <= 1'b0;"
  mw_red "W3 no settle time (the old content's stale HIGH closes it)" "[18a]" \
    "mw_settle <= MOUNT_SETTLE;" "mw_settle <= 16'd0;"
  mw_red "W4 closes only after a drop (a stuck HIGH holds it open)" "[10a] [10b] [20]" \
    "reg  [15:0] mw_settle;" "reg  [15:0] mw_settle; reg mw_low = 1'b0;
always @(posedge clk) if (start_streaming) mw_low <= 1'b0; else if (~video_live) mw_low <= 1'b1;" \
    "else if (video_live) begin" "else if (video_live && mw_low) begin"
  mw_red "W5 a play item does not open it" "[21] [22] [23]" \
    "if (start_streaming || item_start) begin" "if (start_streaming) begin"
  mw_red "W6 a mount raises item_win too" "[22]" \
    "mw_item   <= ~start_streaming;" "mw_item   <= 1'b1;"
  mw_red "W7 the window ends with the last item's pictures" "[23]" \
    "ITEM_TAIL[IW-1:0];" "{IW{1'b0}};"
  mw_red "W8 the item's blank waits for a drop that never comes" "[23] [24]" \
    "? ITEM_BLANK[BW-1:0] :" "? BLANK_MAX[BW-1:0] :"
  mw_red "W9 a flush at an item's end" "[24]" "&& ~parked) begin" ") begin"
  for m in "p2i@interlaced ? [TOPBM]* *: \([A-Z_]*\);@\1;" "i2p@wire to_frame = deinterlace \&\& ~interlaced@wire to_frame = 1'b0"; do
    IFS='@' read -r arm a b <<<"$m"
    sed "s/$a/$b/" dvd/resample_addrgen.v > "$md/ra.v"
    cmp -s dvd/resample_addrgen.v "$md/ra.v" && { echo "  FAIL held $arm: mutation did not apply"; mw_fail=1; }
    iverilog -g2012 -I rtl/mpeg2 -o "$md/ra" "$md/ra.v" rtl/mpeg2/mem_addr.v bench/dvd/held_raster_tb.sv
    vvp "$md/ra" > "$md/ralog" 2>&1 || true
    got=$(grep -oE '^FAIL: \[ *[a-z0-9]+\]' "$md/ralog" | tr -dc 'a-z0-9\n' | sort -u | tr '\n' ' ')
    if [ "$got" = "$arm " ]; then echo "  PASS held picture $arm (failed exactly [$arm])"; else echo "  FAIL held $arm: failed {$got}"; mw_fail=1; fi
  done
  # the verdict waits half a second at a play item too: the still's picture is flushed (rig, 2026-12-28)
  sed 's/else if (fresh) begin/else if (1'"'"'b0) begin/' dvd/pal_detect.sv > "$md/pd.sv"
  cmp -s dvd/pal_detect.sv "$md/pd.sv" && { echo "  FAIL PD: mutation did not apply"; mw_fail=1; }
  iverilog -g2012 -o "$md/pd" "$md/pd.sv" bench/dvd/pal_detect_tb.sv; vvp "$md/pd" > "$md/pdlog" 2>&1 || true
  if [ "$(grep -oE '\[[0-9]+[a-z]\]' "$md/pdlog" | sort -u | tr '\n' ' ')" = "[14c] " ]; then echo "  PASS PD fresh ignored (failed exactly [14c])"
  else echo "  FAIL PD fresh ignored:"; grep -i fail "$md/pdlog"; mw_fail=1; fi
  rm -rf "$md"
  [ "$mw_fail" = "0" ] || { echo "run_mode_realign.sh: RED mount-window FAILURES"; exit 1; }
fi

echo
echo "### GREEN"
fail=0
for t in mode_realign mode_realign_chain pal_detect held_raster iso_reader_seek flush_ctl; do
  echo "--- $t"
  vvp "bench/dvd/${t}_sim" || fail=1
done
if [ "$fail" != "0" ]; then echo; echo "run_mode_realign.sh: FAILURES"; exit 1; fi
echo
echo "run_mode_realign.sh: all green"
