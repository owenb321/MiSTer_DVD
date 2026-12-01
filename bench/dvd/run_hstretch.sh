#!/usr/bin/env bash
# run_hstretch.sh -- dvd/disp_hstretch.sv, the overscan rewrite (docs/overscan.md §6).
# GREEN: bench/dvd/hstretch_tb.sv -- legacy geometries cycle-exact against main's frozen module
#        (bench/dvd/ref/disp_hstretch_ref.sv), overscan geometries against the exact walk.
# RED (--red): each mutation must fail exactly its own arms.
set -u
cd "$(dirname "$0")/../.."
fail=0
LIBS="bench/dvd/ref/disp_hstretch_ref.sv rtl/mpeg2/wrappers.v rtl/mpeg2/fwft.v rtl/mpeg2/xfifo_sc.v rtl/mpeg2/xilinx_fifo_dc.v"
run() {  # name dut want arm...
    local name=$1 dut=$2 want=$3; shift 3
    local d; d=$(mktemp -d)
    iverilog -g2012 -D__IVERILOG__ -I rtl/mpeg2 -o "$d/sim" "$dut" $LIBS bench/dvd/hstretch_tb.sv > "$d/build" 2>&1 \
        || { echo "  FAIL $name: did not build"; tail -5 "$d/build"; fail=1; rm -rf "$d"; return; }
    timeout 600 vvp "$d/sim" > "$d/log" 2>&1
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
    if python3 - "$d/disp_hstretch.sv" "$old" "$new" <<'PYEOF'
import sys
s = open('dvd/disp_hstretch.sv').read()
if s.count(sys.argv[2]) != 1:
    sys.exit("RED anchor moved: " + sys.argv[2])
open(sys.argv[1], 'w').write(s.replace(sys.argv[2], sys.argv[3]))
PYEOF
    then run "$name" "$d/disp_hstretch.sv" fail "$@"; else echo "  FAIL $name: mutation did not apply"; fail=1; fi
    rm -rf "$d"
}
echo "== GREEN"
run "hstretch_tb" dvd/disp_hstretch.sv pass
if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    mutant "R1 carry on >, not >= (the walk drifts)" \
        "wire        fcarry = (facc_p >= {1'b0, cfg_con});" \
        "wire        fcarry = (facc_p >  {1'b0, cfg_con});" ab val
    mutant "R2 the owed pop dropped (advance of 2 takes 1)" \
        "owed <= (k_adv == 2'd2) & ~h_last;" "owed <= 1'b0;" val
    mutant "R3 border Y = 0" \
        "s1_ay <= 8'd16;  s1_au" "s1_ay <= 8'd0;   s1_au" pad
    mutant "R4 hpad_l ignored at line start" \
        "seg <= (cfg_padl == 12'd0) ? SEG_CON : SEG_LPAD;" "seg <= SEG_CON;" pad val
    mutant "R5 a line one output short" \
        "wire        j_last = (j == cfg_dst - 12'd1);" "wire        j_last = (j == cfg_dst - 12'd2);" ab len
    mutant "R6 the walk divides by hdst, not hcon" \
        "wire        dv_ge   = (dv_sh >= {2'b00, cfg_con});" "wire        dv_ge   = (dv_sh >= {2'b00, cfg_dst});" val
fi
if [ $fail = 0 ]; then echo "PASS run_hstretch"; else echo "FAIL run_hstretch"; exit 1; fi
