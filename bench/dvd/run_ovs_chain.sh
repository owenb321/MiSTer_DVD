#!/usr/bin/env bash
# run_ovs_chain.sh -- Overscan through the real display chain (docs/overscan.md §10):
# resample_addrgen -> resample -> disp_vscale -> disp_hstretch -> pixel_queue -> mixer, against
# the real sync_gen (bench/dvd/resample_chain_tb.sv +ovs). Each arm gives the geometry ovs_geom
# would commit and is scored at the mixer output in exact mode: first/last line, D lines (D/2 per
# field), no hole, the picture from padl for hcon pixels with black either side. The verdict is
# the bench's VSCALE line (one start-up frame may be mid-scan, as for every vsmode).
# RED (--red): disp_hstretch's border ignored must fail its arm.
# ~9 minutes per arm (the full 720x480 chain); the arms run in parallel.
set -u
cd "$(dirname "$0")/../.."
OUT=.sim/ovs_chain; mkdir -p "$OUT"
SRC="rtl/mpeg2/resample.v dvd/resample_addrgen.v rtl/mpeg2/resample_dta.v rtl/mpeg2/resample_bilinear.v
     rtl/mpeg2/mem_addr.v rtl/mpeg2/mixer.v rtl/mpeg2/pixel_queue.v rtl/mpeg2/syncgen.v
     rtl/mpeg2/read_write.v rtl/mpeg2/wrappers.v rtl/mpeg2/fwft.v rtl/mpeg2/xilinx_fifo_dc.v
     rtl/mpeg2/xfifo_sc.v dvd/disp_vscale.sv bench/dvd/resample_chain_tb.sv"
build() {  # <name> <disp_hstretch.sv>
    iverilog -g2012 -D__IVERILOG__ -DOSDR=1 -DCHR=0 -I rtl/mpeg2 -o "$OUT/$1" $SRC "$2" 2>"$OUT/$1.build.log" \
        || { echo "  BUILD FAILED: $1 (see $OUT/$1.build.log)"; return 1; }
}
PENDING=()
run() {  # <sim> <label> <want pass|fail> <plusargs...>
    local sim=$1 label=$2 want=$3; shift 3
    ( timeout 2400 vvp -n "$OUT/$sim" "$@" +ovs=1 +exact=1 +frames=4 >"$OUT/$label.log" 2>&1 ) &
    PENDING+=("$label:$want")
}
fail=0
score() {
    wait
    local e label want got
    for e in "${PENDING[@]}"; do
        label=${e%%:*}; want=${e##*:}; got=fail
        grep -qE "^---- VSCALE .* => +PASS ----" "$OUT/$label.log" && got=pass
        if [ "$got" = "$want" ]; then echo "  ok    $label ($got)"
        else echo "  FAIL  $label: want $want, got $got (see $OUT/$label.log)"; fail=1; fi
    done
    PENDING=()
}
build green dvd/disp_hstretch.sv || exit 1
echo "== GREEN: the shrunk picture placed by the real chain"
run green p_fit5      pass +wide=1 +mbh=30                                     # 480p, 5 %, centred
run green p_edge      pass +wide=1 +mbh=30 +ovpadl=0 +ovvoff=0                 # 480p, picture at top-left
run green i_fit5      pass +crt=1  +mbh=30                                     # 480i, 5 %, centred
run green i_lb25      pass +crt=1  +mbh=30 +ovd=342 +ovvoff=68                 # 480i, Letterbox + 5 %
run green i_fit75_br  pass +crt=1  +mbh=30 +ovd=444 +ovhcon=666 +ovpadl=54 +ovvoff=36   # 7.5 %, bottom-right
if [ "${1:-}" = "--red" ]; then
    python3 - "$OUT/mut_padl.sv" <<'PYEOF'
import sys
s = open('dvd/disp_hstretch.sv').read()
o = "seg <= (cfg_padl == 12'd0) ? SEG_CON : SEG_LPAD;"
assert s.count(o) == 1, "RED anchor moved"
open(sys.argv[1], 'w').write(s.replace(o, "seg <= SEG_CON;"))
PYEOF
    build mut_padl "$OUT/mut_padl.sv" && run mut_padl R1_border_ignored fail +wide=1 +mbh=30
fi
score
[ $fail -eq 0 ] && echo "PASS run_ovs_chain" || { echo "FAIL run_ovs_chain"; exit 1; }
