#!/usr/bin/env bash
# run_ovs_geom.sh -- the overscan geometry table (dvd/ovs_geom.sv + dvd/ovs_geom.mem) against its
# golden model tools/ovs_geom.py (docs/overscan.md §3, §13).
# GREEN: the model's self-test (docs/overscan.md's table); the committed dvd/ovs_geom_{v,h}.mem must be
#        exactly what the model generates (a stale table fails here, before any sim); then
#        bench/dvd/ovs_geom_tb.sv over every listed geometry x level x position and the unlisted
#        ones. RED (--red): each mutation must fail exactly its own arms.
set -u
cd "$(dirname "$0")/../.."
fail=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 tools/ovs_geom.py --selftest --vectors "$work/vec.txt" | sed 's/^/  /' \
    || { echo "FAIL run_ovs_geom: model"; exit 1; }
grep -q '^  PASS ovs_geom selftest' <(python3 tools/ovs_geom.py --selftest | sed 's/^/  /') \
    || { echo "FAIL run_ovs_geom: model selftest"; exit 1; }
python3 tools/ovs_geom.py --rom "$work" > /dev/null
for t in v h; do
    if cmp -s "$work/ovs_geom_$t.mem" dvd/ovs_geom_$t.mem; then echo "  PASS dvd/ovs_geom_$t.mem is the model's table"
    else echo "FAIL run_ovs_geom: dvd/ovs_geom_$t.mem is stale (python3 tools/ovs_geom.py --rom dvd)"; exit 1; fi
done

run() {  # name geom.sv want arm...
    local name=$1 g=$2 want=$3; shift 3
    local d; d=$(mktemp -d)
    iverilog -g2012 -o "$d/sim" "$g" bench/dvd/ovs_geom_tb.sv > "$d/build" 2>&1 \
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
    then run "$name" "$d/m.sv" fail "$@"
    else echo "  FAIL $name: mutation did not apply"; fail=1; fi
    rm -rf "$d"
}

G=dvd/ovs_geom.sv
echo "== GREEN"
run "ovs_geom_tb" $G pass
if [ "${1:-}" = "--red" ]; then
    echo "== RED"
    mutant "R1 interlaced read as progressive (odd pads)" $G \
        "(s_h == 12'd480) ? (s_il ? 3'd0 : 3'd1)" "(s_h == 12'd480) ? 3'd1" geom even
    mutant "R2 the horizontal step 2 px, not 4" $G \
        "wire [11:0] hsh   = {7'd0, hmag, 2'b00};" "wire [11:0] hsh   = {8'd0, hmag, 1'b0};" geom
    mutant "R3 an unlisted width taken as 720" $G \
        "wire        hkey_ok = (s_lvh != 4'd0) & hc_ok & wc_ok;" \
        "wire        hkey_ok = (s_lvh != 4'd0) & hc_ok;" geom aspect
    # R3, R11: an unlisted width now leaves the VERTICAL axis working (per-axis enables), so
    # those vectors are scored by [geom]/[aspect], not the all-off [bad] guard arm.
    mutant "R4 a field committed early (torn)" $G \
        "h_val <= hq[8];  ph8 <= hq[7:0];" "h_val <= hq[8];  ph8 <= hq[7:0]; hcon <= s_w - {4'd0, hq[7:0]};" torn
    mutant "R5 a mid-compute change swallowed" $G \
        "            st       <= S_IDLE;" "            st       <= S_IDLE; snap <= cur;" restart
    mutant "R6 the letterbox slack forgotten" $G \
        "wire [11:0] f_voff = f_top + {4'd0, slk};" "wire [11:0] f_voff = f_top;" geom
    mutant "R7 the two reciprocals swapped" $G \
        "rp <= vq[31:16]; rc <= vq[15:0];" "rp <= vq[15:0]; rc <= vq[31:16];" geom
    mutant "R8 the horizontal record of the wrong level" $G \
        "wire [8:0]  ha    = {hm1, 5'b00000} - {4'd0, hm1, 1'b0}" "wire [8:0]  ha    = {1'b0, hm1, 4'b0000} - {4'd0, hm1, 1'b0}" geom aspect
    mutant "R10 the horizontal border from the V level" $G \
        "wire [8:0]  ha    = {hm1, 5'b00000} - {4'd0, hm1, 1'b0}" "wire [8:0]  ha    = {lm1, 5'b00000} - {4'd0, lm1, 1'b0}" geom
    mutant "R11 the horizontal axis engaged when only V is on" $G \
        "            ok_h     <= f_okh;" "            ok_h     <= f_ok;" geom aspect
    mutant "R9 no clamp: Right 7 leaves the border" $G \
        "((hsum > ph) ? ph : hsum)" "hsum" geom border
fi
if [ $fail = 0 ]; then echo "PASS run_ovs_geom"; else echo "FAIL run_ovs_geom"; exit 1; fi
