#!/usr/bin/env bash
# run_geom_stale.sh [--red] -- a held picture is not shown at another picture's line stride
# (bench/dvd/geom_stale_tb.sv; docs/vcd_svcd.md "The old picture at the new width").
# --red: each mutation must fail exactly its own arms.
set -u; cd "$(dirname "$0")/../.."; D=${SIM_DIR:-.sim/geom_stale}; mkdir -p "$D"; rc=0
one() { # name picbuf addrgen
  iverilog -g2012 -D__IVERILOG__ -I rtl/mpeg2 -o "$D/$1.vvp" "$2" "$3" rtl/mpeg2/mem_addr.v bench/dvd/geom_stale_tb.sv 2> "$D/$1.build" || { cat "$D/$1.build"; return 1; }
  timeout 300 vvp "$D/$1.vvp" > "$D/$1.log" 2>&1; }
red() { # name want-arms p|a old new
  local s=rtl/mpeg2/motcomp_picbuf.v p a; [ "$3" = a ] && s=dvd/resample_addrgen.v
  python3 - "$s" "$D/$1.v" "$4" "$5" <<'PY' || { echo "  FAIL $1: anchor moved"; return 1; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], 'w').write(s.replace(sys.argv[3], sys.argv[4]))
PY
  p=rtl/mpeg2/motcomp_picbuf.v; a=dvd/resample_addrgen.v; [ "$3" = a ] && a="$D/$1.v" || p="$D/$1.v"
  one "$1" "$p" "$a"
  local got; got=$(sed -nE 's/^FAIL: \[ *([A-E])\].*/\1/p' "$D/$1.log" | sort -u | tr -d '\n')
  if [ "$got" = "$2" ]; then echo "  ok   $1 fails [$got]"; else echo "  FAIL $1: failed [$got], want [$2]"; return 1; fi; }
one green rtl/mpeg2/motcomp_picbuf.v dvd/resample_addrgen.v; out=$(cat "$D/green.log")
case "$out" in *"geom_stale_tb: PASS"*) echo "  ok   green";; *) echo "$out"; rc=1;; esac
if [ "${1:-}" = --red ]; then
  j=(); 
  red m1_never ABDE a "geom_stale <= (disp_mbw != 8'd0) && (disp_mbw != mb_width);" "geom_stale <= 1'b0;" & j+=($!)
  red m2_live_at_output ADE p "(next == STATE_IP_FRAME_0)) output_mbw <= prev_i_p_frame_mbw;" "(next == STATE_IP_FRAME_0)) output_mbw <= mb_width;" & j+=($!)
  red m3_last_frame E p "(state == STATE_LAST_FRAME)) output_mbw <= prev_i_p_frame_mbw;" "(state == STATE_LAST_FRAME)) output_mbw <= output_mbw;" & j+=($!)
  red m4_b_picture A p "output_mbw <= current_frame_mbw;" "output_mbw <= output_mbw;" & j+=($!)
  red m5_flush_clears D p "if (~rst) current_frame_mbw <= 8'd0;" "if (~rst || vbuf_flush) current_frame_mbw <= 8'd0;" & j+=($!)
  for p in "${j[@]}"; do wait "$p" || rc=1; done
fi
python3 tools/check_geom_stale_wiring.py "$@" || rc=1
[ $rc = 0 ] && echo "run_geom_stale: PASS" || { echo "run_geom_stale: FAIL"; exit 1; }
