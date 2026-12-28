#!/usr/bin/env bash
# run_fw_ov.sh -- the seek bar as player firmware (dvd/fw/ov.h) + dvd/ov_draw.sv against the
# module they replaced (dvd/seek_bar.sv); docs/firmware_model.md 7c "the overlays".
#   [draw] [vis] [cols] [chap] [ioerr] [pass]   bench/dvd/fw_ov_tb.sv, six seeds at once
#   [xspan]   the ov_* code is linked in the XMEM window, contiguous (link.ld .xtext.ov)
# Prints RESULT: PASS / FAIL. --red runs mutations that must each fail EXACTLY their arms.
# Needs the firmware built: tools/fw_build.sh (the committed player_ov.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${FW_OV_OUT:-$ROOT/.sim/fw_ov}"
mkdir -p "$OUT"
ARMS="draw vis cols chap ioerr pass xspan"
SEEDS="${SEEDS:-1 2 3 4 5 6}"
NSTEP="${NSTEP:-100}"
[ -s dvd/fw/player_ov.hex ] || { echo "run_fw_ov: build the firmware first (tools/fw_build.sh)"; exit 2; }

one() {   # dir fwdir seed nstep ov_draw.sv [plusargs]
    local d=$1 fw=$2 s=$3 n=$4 ov=$5; shift 5
    mkdir -p "$d"; rm -f "$d/sim.log"
    fw_sim_build "$d" fw_ov_tb "FW_HEX=\"$fw/player_ov.hex\" SEED=$s NSTEP=$n" dvd/cpu/VexRiscv_Lite.v \
        dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/seek_map.sv dvd/seek_bar.sv "$ov" bench/dvd/fw_ov_tb.sv \
        && fw_sim_run "$d" 600 "$@"
}
arms_of() {   # the arms the given run dirs failed
    local f="" a d
    for a in $ARMS; do for d in "$@"; do
        [ "$a" = xspan ] && continue
        grep -q '^fw_ov_tb: PASS' "$d/sim.log" 2>/dev/null && continue
        grep -q "^\[$a\] PASS" "$d/sim.log" 2>/dev/null || { f="$f $a"; break; }
    done; done
    echo "${f# }"
}
xspan() {     # $1 = lst; silent when the listing is absent (no toolchain here)
    [ -s "$1" ] || return 0
    python3 - "$1" <<'P'
import re, sys
f = [(int(m[1], 16), m[2]) for m in (re.match(r'^([0-9a-f]{8}) <(\S+)>:', l) for l in open(sys.argv[1])) if m]
f.sort()
ov = [i for i, (a, n) in enumerate(f) if re.match(r'ov_(pass|ctl|fill|curs|cols|col|ticks|geo)\b', n)]
ok = len(ov) >= 6 and f[ov[0]][0] >= 0x40000000 and ov[-1] - ov[0] < len(ov) + 1
sys.exit(0 if ok else 1)
P
}

if [ "${1:-}" != "--red" ]; then
    dirs=()
    for s in $SEEDS; do dirs+=("$OUT/g$s"); one "$OUT/g$s" dvd/fw "$s" "$NSTEP" dvd/ov_draw.sv & done
    ( FW_SIM_FORCE=iverilog one "$OUT/gx" dvd/fw 9 0 dvd/ov_draw.sv +xrun ) &
    wait
    f=$(arms_of "${dirs[@]}" "$OUT/gx")
    xspan dvd/fw/player_ov.lst || f="$f xspan"
    grep -h "scans\|PGCs\|bench invalid" "$OUT"/g*/sim.log | sed 's/^fw_ov_tb: /  /'
    for a in $ARMS; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    # bench validity: every kind of step reached, over all the seeds
    cat "$OUT"/g[0-9]*/sim.log | awk '
        BEGIN { split("lit=100000 hicell=40 scrub=12 chap=16 pop=16 menu=8 narrow=8 track=4 pgc=20 nochap=2", w, " ")
                for (i in w) { split(w[i], p, "="); want[p[1]] = p[2] } }
        /^reached:/ { for (i = 2; i <= NF; i++) { split($i, p, "="); got[p[1]] += p[2] } }
        END { bad = 0; for (k in want) if (got[k] < want[k]) { printf "  bench invalid: %s reached %d, want %d\n", k, got[k], want[k]; bad = 1 }
              exit bad }' || f="$f invalid"
    [ -z "${f// }" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
judge() { local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; touch "$R/$name.bad"; fi; }
two() { one "$1/r1" "$2" 1 "$NSTEP" "$3" & one "$1/r2" "$2" 2 "$NSTEP" "$3" & wait; }
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.{elf,bin,hex,xbin,xhex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_ov.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    ( two "$m" "$m/fw" dvd/ov_draw.sv )
    judge "$name" "$(arms_of "$m/r1" "$m/r2")" "$want"; }
mut_rtl() { local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/ov_draw.sv >"$m/ov_draw.sv"
    cmp -s dvd/ov_draw.sv "$m/ov_draw.sv" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    ( two "$m" dvd/fw "$m/ov_draw.sv" )
    judge "$name" "$(arms_of "$m/r1" "$m/r2")" "$want"; }

# seek_bar's own flaw, a 7-bit cell index: programs past cell 128 land elsewhere
fw_par mut_fw cell7    ov.h 's/xd_cfirst\[cell ? cell - 1u : 0u\]/xd_cfirst[cell ? (cell - 1u) \& 127u : 0u]/' "draw chap"
# the notch is one column, not a pair
fw_par mut_fw pair     ov.h 's/x < c + 2u \&\& x < 512u/x < c + 1u \&\& x < 512u/' "draw"
# the bar over a menu
fw_par mut_fw menu     ov.h 's/ \&\& !(g \& OVG_MENU);/;/' "draw vis"
# the popup never expires
fw_par mut_fw popend   ov.h 's/now - o->pop_t0 >= OV_POP/0/' "draw vis"
# the bar shown before its columns are worked out
fw_par mut_fw track    ov.h 's/{ first = ts; if (te < last) last = te; }/{ }/' "draw cols"
# the fill follows the playhead during a scrub, not the scrub's base
fw_par mut_fw base     ov.h 's/in->bar_active ? in->base : in->cur/in->cur/' "draw cols"
# notches and the chapter cursor kept on a track table / an audio CD
fw_par mut_fw notick   ov.h 's/ \&\& !(g \& OVG_NOTICK) ? OV_F_TICKS/ ? OV_F_TICKS/' "draw"
# the box's height ignored
fw_par mut_fw geo      ov.h 's/(h - 78u)/(480u - 78u)/' "draw"
# the overlays never give way
fw_par mut_fw greedy   ov.h 's/#define OV_BUSY      3950u/#define OV_BUSY      99999u/' "pass"
# the RTL: the narrow box drops a notch whose pair starts odd; the last columns' notch
# word read from the wrong place; the bar one pixel early
fw_par mut_rtl sibling 's/ | (~s_wide \& s_nw\[{s_x\[3:1\], 1.b1}\])//' "draw"
fw_par mut_rtl lead    's/h_pos + BAR_QX_ADJ\[11:0\]/h_pos + BAR_QX_ADJ[11:0] + 12'"'"'d1/' "draw"
fw_par mut_rtl notchw  's/s_nw <= notch\[bcol\[8:4\]\]/s_nw <= notch[s_x[8:4]]/' "draw"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && { echo "RESULT: FAIL (red)"; exit 1; }
echo "RESULT: PASS (red)"
