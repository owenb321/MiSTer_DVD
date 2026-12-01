#!/usr/bin/env bash
# run_vscale_ab.sh -- dvd/disp_vscale.sv, the (N, D) rewrite (docs/overscan.md).
# GREEN: bench/dvd/vscale_ab_tb.sv -- legacy pairs cycle-exact against main's frozen module
#        (bench/dvd/ref/disp_vscale_ref.sv); overscan pairs against the exact walk.
# RED (--red): each mutation must fail exactly its own arms. (The frame/field/ratio arms and
# their own mutations stay in run_vscale_frame.sh; the pause still's in run_pause_still.sh.)
set -u
cd "$(dirname "$0")/../.."
fail=0
LIBS="rtl/mpeg2/wrappers.v rtl/mpeg2/fwft.v rtl/mpeg2/xfifo_sc.v rtl/mpeg2/xilinx_fifo_dc.v bench/dvd/ref/disp_vscale_ref.sv"
run() {  # name dut want arm...
    local name=$1 dut=$2 want=$3; shift 3
    local d; d=$(mktemp -d)
    iverilog -g2012 -I rtl/mpeg2 -o "$d/sim" $LIBS "$dut" bench/dvd/vscale_ab_tb.sv > "$d/build" 2>&1 \
        || { echo "  FAIL $name: did not build"; tail -5 "$d/build"; fail=1; rm -rf "$d"; return; }
    timeout 900 vvp "$d/sim" > "$d/log" 2>&1
    if [ "$want" = pass ]; then
        if grep -q '^PASS' "$d/log" && ! grep -q '^FAIL' "$d/log"; then echo "  PASS $name"
        else echo "  FAIL $name"; grep -v overflow "$d/log" | tail -8 | sed 's/^/      /'; fail=1; fi
    else
        local seen ok=1 a
        grep -q '^PASS' "$d/log" && ok=0
        seen=$(grep -oE '^FAIL \[[a-z]+\]' "$d/log" | sed -E 's/^FAIL \[(.*)\]/\1/' | sort -u)
        for a in "$@"; do echo "$seen" | grep -qx "$a" || ok=0; done
        for a in $seen; do case " $* " in *" $a "*) ;; *) ok=0 ;; esac; done
        if [ $ok = 1 ]; then echo "  PASS $name (failed as it must: $(echo $seen))"
        else echo "  FAIL $name: wanted only [$*], saw [$(echo $seen)]"; fail=1; fi
    fi
    rm -rf "$d"
}
mutant() {  # name old new arm...
    local name=$1 old=$2 new=$3; shift 3
    local d; d=$(mktemp -d)
    if python3 - "$d/disp_vscale.sv" "$old" "$new" <<'PYEOF'
import sys
s = open('dvd/disp_vscale.sv').read()
if s.count(sys.argv[2]) != 1:
    sys.exit("RED anchor moved: " + sys.argv[2])
open(sys.argv[1], 'w').write(s.replace(sys.argv[2], sys.argv[3]))
PYEOF
    then run "$name" "$d/disp_vscale.sv" fail "$@"; else echo "  FAIL $name: mutation did not apply"; fail=1; fi
    rm -rf "$d"
}
echo "== GREEN"
run "vscale_ab_tb" dvd/disp_vscale.sv pass
if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    mutant "R1 no r < D clamp (f = 128 below the half line)" \
        "f_q <= wd_low ? ((wd_qn > 9'd127) ? 8'd127 : wd_qn[7:0])" "f_q <= wd_low ? wd_qn[7:0]" val
    mutant "R2 the remainder step not doubled" \
        "scan_step <= {pq_num0 - pq_den0, 1'b0};" "scan_step <= {1'b0, pq_num0 - pq_den0};" ab count val
    mutant "R3 carry at D, not 2D" \
        "scan_d2   <= {pq_den0, 1'b0};" "scan_d2   <= {1'b0, pq_den0};" ab count val
    mutant "R4 the weight's divisor is D, not 2D" \
        "wire        wd_ge   = (wd_sh >= {1'b0, wd_d, 1'b0});" "wire        wd_ge   = (wd_sh >= {2'b0, wd_d});" ab val
fi
if [ $fail = 0 ]; then echo "PASS run_vscale_ab"; else echo "FAIL run_vscale_ab"; exit 1; fi
