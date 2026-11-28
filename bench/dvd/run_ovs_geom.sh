#!/usr/bin/env bash
# run_ovs_geom.sh -- the overscan geometry (dvd/ovs_geom.sv + dvd/ovs_muldiv.sv) against its
# golden model tools/ovs_geom.py (docs/overscan.md §3).
# GREEN: the model's self-test (docs/overscan.md's table), then bench/dvd/ovs_geom_tb.sv over
#        every vector. RED (--red): each mutation must fail exactly its own arms.
set -u
cd "$(dirname "$0")/../.."
fail=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 tools/ovs_geom.py --selftest --vectors "$work/vec.txt" | sed 's/^/  /' \
    || { echo "FAIL run_ovs_geom: model"; exit 1; }
grep -q '^  PASS ovs_geom selftest' <(python3 tools/ovs_geom.py --selftest | sed 's/^/  /') \
    || { echo "FAIL run_ovs_geom: model selftest"; exit 1; }

run() {  # name geom.sv muldiv.sv want arm...
    local name=$1 g=$2 m=$3 want=$4; shift 4
    local d; d=$(mktemp -d)
    iverilog -g2012 -o "$d/sim" "$m" "$g" bench/dvd/ovs_geom_tb.sv > "$d/build" 2>&1 \
        || { echo "  FAIL $name: did not build"; tail -5 "$d/build"; fail=1; rm -rf "$d"; return; }
    timeout 300 vvp "$d/sim" +vec="$work/vec.txt" > "$d/log" 2>&1
    if [ "$want" = pass ]; then
        if grep -q '^PASS' "$d/log" && ! grep -q '^FAIL' "$d/log"; then echo "  PASS $name"
        else echo "  FAIL $name"; tail -8 "$d/log" | sed 's/^/      /'; fail=1; fi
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
mutant() {  # name file old new arm...
    local name=$1 file=$2 old=$3 new=$4; shift 4
    local d; d=$(mktemp -d)
    if python3 - "$d/m.sv" "$file" "$old" "$new" <<'PYEOF'
import sys
s = open(sys.argv[2]).read()
if s.count(sys.argv[3]) != 1:
    sys.exit("RED anchor moved: " + sys.argv[3])
open(sys.argv[1], 'w').write(s.replace(sys.argv[3], sys.argv[4]))
PYEOF
    then
        if [ "$file" = dvd/ovs_geom.sv ]; then run "$name" "$d/m.sv" dvd/ovs_muldiv.sv fail "$@"
        else run "$name" dvd/ovs_geom.sv "$d/m.sv" fail "$@"; fi
    else echo "  FAIL $name: mutation did not apply"; fail=1; fi
    rm -rf "$d"
}

G=dvd/ovs_geom.sv
echo "== GREEN"
run "ovs_geom_tb" $G dvd/ovs_muldiv.sv pass
if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    mutant "R1 u = 2 on interlaced (odd pads)" $G \
        "pv   <= s_il ? {md_q[9:0], 2'b00} : {md_q[10:0], 1'b0};" \
        "pv   <= {md_q[10:0], 1'b0};" geom even bad
    # R1 and R8 also fail [bad], legitimately: both shrink P_v, so the P_h > 255 guard
    # vector no longer reaches its bound.
    mutant "R2 P_h floored (aspect)" $G \
        "md_b = pv; md_c = {1'b0, s_h}; end" \
        "md_b = pv; md_c = {1'b0, s_h}; md_rnd = 1'b0; end" geom aspect
    mutant "R3 step_h not reduced (leaves the border)" $G \
        "md_c = 13'd3; end" "md_c = 13'd1; end" geom border
    mutant "R4 no bound guard" $G \
        "wire        f_bad  = (s_lvl != 2'd0) & (" "wire        f_bad  = 1'b0 & (" bad
    mutant "R5 a field committed early (torn)" $G \
        "sth  <= md_q[11:0];" "sth  <= md_q[11:0]; hcon <= s_w - ph;" torn
    mutant "R6 a mid-compute change swallowed" $G \
        "            st       <= S_IDLE;" "            st       <= S_IDLE; snap <= cur;" restart
    mutant "R7 interlaced voff slack halved, not quartered" $G \
        "(s_il ? {slack[11:2], 1'b0} : {1'b0, slack[11:1]})" "{1'b0, slack[11:1]}" geom even
    mutant "R8 muldiv never rounds" dvd/ovs_muldiv.sv \
        "(r_rnd ? {13'd0, r_c} : 26'd0)" "26'd0" geom aspect bad
    mutant "R9 picture reciprocal over N, not H" $G \
        "md_a = hp_w; md_b = 12'd2048; md_c = {1'b0, s_h}; end" \
        "md_a = hp_w; md_b = 12'd2048; md_c = {1'b0, s_n}; end" geom
fi
if [ $fail = 0 ]; then echo "PASS run_ovs_geom"; else echo "FAIL run_ovs_geom"; exit 1; fi
