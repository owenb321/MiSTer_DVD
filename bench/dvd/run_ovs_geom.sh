#!/usr/bin/env bash
# run_ovs_geom.sh -- the overscan geometry table (dvd/ovs_geom.sv + dvd/ovs_geom.mem) against its
# golden model tools/ovs_geom.py (docs/overscan.md §3, §13).
# GREEN: the model's self-test (docs/overscan.md's table); the committed dvd/ovs_geom.mem must be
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
python3 tools/ovs_geom.py --rom "$work/fresh.mem" > /dev/null
if cmp -s "$work/fresh.mem" dvd/ovs_geom.mem; then echo "  PASS dvd/ovs_geom.mem is the model's table"
else echo "FAIL run_ovs_geom: dvd/ovs_geom.mem is stale (python3 tools/ovs_geom.py --rom dvd/ovs_geom.mem)"; exit 1; fi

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
    mutant "R2 step_h doubled (leaves the border)" $G \
        "wire [11:0] hsh   = (hmag[1] ? {sth[10:0], 1'b0} : 12'd0) + (hmag[0] ? sth : 12'd0);" \
        "wire [11:0] hsh   = (hmag[1] ? {sth[9:0], 2'b0} : 12'd0) + (hmag[0] ? {sth[10:0], 1'b0} : 12'd0);" geom border
    mutant "R3 an unlisted width taken as 720" $G \
        "wire        key_ok = (s_lvl != 2'd0) & hc_ok & wc_ok & md_ok;" \
        "wire        key_ok = (s_lvl != 2'd0) & hc_ok & md_ok;" bad
    mutant "R4 a field committed early (torn)" $G \
        "h_val <= rq[39]; ph8 <= rq[20:13]; sth6 <= rq[5:0];" \
        "h_val <= rq[39]; ph8 <= rq[20:13]; sth6 <= rq[5:0]; hcon <= s_w - {4'd0, rq[20:13]};" torn
    mutant "R5 a mid-compute change swallowed" $G \
        "            st       <= S_IDLE;" "            st       <= S_IDLE; snap <= cur;" restart
    mutant "R6 the letterbox slack forgotten" $G \
        "wire [11:0] f_voff = f_top + {4'd0, slk};" "wire [11:0] f_voff = f_top;" geom
    mutant "R7 the two reciprocals swapped" $G \
        "rp <= rq[31:16]; rc <= rq[15:0];" "rp <= rq[15:0]; rc <= rq[31:16];" geom
    mutant "R8 the horizontal record of the wrong level" $G \
        "8'd144 + {1'b0, lm1, 5'b00000} - {5'd0, lm1, 1'b0}" "8'd144 + {1'b0, lm1, 4'b0000} - {5'd0, lm1, 1'b0}" geom aspect
fi
if [ $fail = 0 ]; then echo "PASS run_ovs_geom"; else echo "FAIL run_ovs_geom"; exit 1; fi
