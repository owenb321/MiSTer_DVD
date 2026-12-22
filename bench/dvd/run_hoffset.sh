#!/usr/bin/env bash
#
# run_hoffset.sh — Analog H Offset (docs/overscan.md §16; bench/dvd/hoffset_tb.sv)
#
#   bash bench/dvd/run_hoffset.sh          every raster (480i 576i 240p 288p 480p 576p film)
#   bash bench/dvd/run_hoffset.sh --red    every mutation must fail exactly its own arm
#
# Also in this gate: csync_field_tb at hoff = +-14 (run_csync_field.sh) and cc_e2e_tb
# across offsets (run_cc_extract.sh), which carry the composite-sync and caption claims.
set -e
cd "$(dirname "$0")/../.."
SIM=bench/dvd/hoffset_sim
CC_SIM=bench/dvd/cc_e2e_sim
cc_build() {   # $1 = hoff_ctl source
  iverilog -g2012 -I rtl/mpeg2 -o "$CC_SIM" rtl/mpeg2/synchronizer.v rtl/mpeg2/syncgen_intf.v \
    rtl/mpeg2/syncgen.v "$1" dvd/cc_vbi.sv dvd/cc_line21.sv rtl/mpeg2/wrappers.v \
    rtl/mpeg2/xilinx_fifo_dc.v rtl/mpeg2/xfifo_sc.v rtl/mpeg2/xilinx_fifo_sc.v bench/dvd/cc_e2e_tb.sv
}
SRCS="rtl/mpeg2/synchronizer.v rtl/mpeg2/syncgen.v bench/dvd/hoffset_tb.sv"
build() {   # $1 = syncgen_intf source, $2 = hoff_ctl source
  iverilog -g2012 -I rtl/mpeg2 -o "$SIM" "$1" "$2" $SRCS
}
names=(480i 576i 240p 288p 480p 576p film)

if [ "${1:-}" = "--red" ]; then
  fails=0
  # $1 label, $2 file to mutate (or ""), $3 sed program, $4 raster, $5 plusargs, $6 arm tag
  red() {
    local sgi=rtl/mpeg2/syncgen_intf.v ctl=dvd/hoff_ctl.sv mut=""
    echo "== RED [$1] =="
    if [ -n "$2" ]; then
      mut=bench/dvd/hoffset_red_$(basename "$2")
      sed "$3" "$2" > "$mut"
      if cmp -s "$mut" "$2"; then echo "  FAIL: the mutation did not apply"; fails=$((fails+1)); return; fi
      [ "$2" = "$sgi" ] && sgi=$mut || ctl=$mut
    fi
    build "$sgi" "$ctl"
    if timeout 600 vvp -n "$SIM" +raster=$4 $5 > bench/dvd/hoffset_red.log 2>&1; then
      echo "  FAIL: the RED arm PASSED"; fails=$((fails+1))
    elif ! grep -q "^FAIL.*\[$6\]" bench/dvd/hoffset_red.log; then
      echo "  FAIL: failed, but not in its own arm [$6]:"; grep "^FAIL" bench/dvd/hoffset_red.log | head -3
      fails=$((fails+1))
    elif grep "^FAIL @" bench/dvd/hoffset_red.log | grep -vq "\[$6\]"; then
      echo "  FAIL: failed outside its own arm [$6] too:"; grep "^FAIL @" bench/dvd/hoffset_red.log | grep -v "\[$6\]" | head -3
      fails=$((fails+1))
    else
      echo "  failed as required:"; grep "^FAIL @" bench/dvd/hoffset_red.log | head -2 | sed 's/^/    /'
    fi
    if [ -n "$mut" ]; then rm -f "$mut"; fi   # NOT `[ ] && rm`: false under set -e ends the suite silently
  }
  # Decode sign flipped in the RTL (Right would move the picture left).
  red "sign: Right adds instead of subtracts" dvd/hoff_ctl.sv \
      "s/hs_adj <= 12'd0 - {7'd0, code\[2:0\], 1'b0};/hs_adj <= {7'd0, code[2:0], 1'b0};/" 0 "+lines=40" A
  # The analog_want gate dropped: an HDMI-only rig would move its sync.
  red "gate: analog_want ignored" dvd/hoff_ctl.sv \
      "s/wire center = !analog_want || /wire center = /" 0 "+lines=40" A
  # The overlap blank dropped.
  red "blank: overlap not blanked" dvd/hoff_ctl.sv \
      "s/assign blank   = nz \& h_sync;/assign blank   = 1'b0;/" 0 "+lines=40" A
  # syncgen_intf ignores hs_adj on the end of the window: the pulse widens instead of moving.
  red "width: only the start moves" rtl/mpeg2/syncgen_intf.v \
      "s/hs_end_adj   = dot_horizontal_sync_end   + hs_adj;/hs_end_adj   = dot_horizontal_sync_end;/" 0 "+lines=40" B2
  # The port unwired (bench-side): every offset collapses onto the reference.
  red "noadj: hs_adj not reaching syncgen" "" "" 4 "+lines=40 +mut_noadj=1" B2
  # The bench's own reference flips Right/Left: proves [A] compares against the model.
  red "model: bench reference sign flipped" "" "" 0 "+lines=40 +mut_sign=1" A
  # The caption not compensated: line 21 stays put while the sync moves (cc_e2e_tb).
  echo "== RED [cc: caption h_pos not compensated] =="
  sed "s/assign cc_hpos = h_pos - {hs_adj\[10:0\], 1'b0};/assign cc_hpos = h_pos;/" dvd/hoff_ctl.sv > bench/dvd/hoffset_red_cc.sv
  if cmp -s bench/dvd/hoffset_red_cc.sv dvd/hoff_ctl.sv; then echo "  FAIL: the mutation did not apply"; fails=$((fails+1))
  else
    cc_build bench/dvd/hoffset_red_cc.sv
    if timeout 900 vvp -n "$CC_SIM" +hoff=7 > bench/dvd/hoffset_red.log 2>&1; then echo "  FAIL: the RED arm PASSED"; fails=$((fails+1))
    elif grep -q "did not move with the sync" bench/dvd/hoffset_red.log; then echo "  failed as required:"; grep "^FAIL @" bench/dvd/hoffset_red.log | head -1 | sed 's/^/    /'
    else echo "  FAIL: failed for another reason:"; grep "^FAIL" bench/dvd/hoffset_red.log | head -3; fails=$((fails+1)); fi
  fi
  rm -f bench/dvd/hoffset_red_cc.sv
  rm -f bench/dvd/hoffset_red.log
  if [ "$fails" -ne 0 ]; then echo "RED SUITE FAILED: $fails arm(s)"; exit 1; fi
  echo "RED suite OK: every mutation was caught in its own arm."
  exit 0
fi

build rtl/mpeg2/syncgen_intf.v dvd/hoff_ctl.sv
fails=0
for r in 0 1 2 3 4 5 6; do
  echo "== ${names[$r]} =="
  if timeout 900 vvp -n "$SIM" +raster=$r > bench/dvd/hoffset_green.log 2>&1; then :; else fails=$((fails+1)); fi
  grep -E "^(PASS|FAIL)" bench/dvd/hoffset_green.log | head -5
done
# Line-21 captions through the real raster + hoff_ctl: Center, Right 7, Left 7. The caption
# must demodulate and start the same 139 dots after the previous hsync at every offset.
cc_build dvd/hoff_ctl.sv
for code in 0 7 8; do
  echo "== cc_e2e H Offset code $code =="
  if timeout 900 vvp -n "$CC_SIM" +hoff=$code > bench/dvd/hoffset_green.log 2>&1; then :; else fails=$((fails+1)); fi
  grep -E "^(PASS|FAIL)" bench/dvd/hoffset_green.log | head -3
done
rm -f bench/dvd/hoffset_green.log
[ "$fails" -ne 0 ] && { echo "hoffset: $fails raster(s) FAILED"; exit 1; }
echo "hoffset: all 7 rasters and 3 caption offsets green."
