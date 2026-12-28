#!/usr/bin/env bash
# run_fw_logo.sh -- the idle logo and the palette as player firmware (dvd/fw/logo.h, pal.h) with
# dvd/logo_draw.sv, against dvd/idle_logo.sv and dvd/pgc_palette.sv; docs/firmware_model.md 7d.
#   [step] [rnd] [lag] [show] [draw] [ioerr] [pass]   bench/dvd/fw_logo_tb.sv, four seeds
#   [pal]     pal_rgb, compiled for the host, equals pgc_palette on 57,600 entries, and the
#             mount's ramp is its reset table (the reader benches check the firmware's writes)
#   [xspan]   the overlays' code is linked in the XMEM window, contiguous
# Prints RESULT: PASS / FAIL. --red (ONLY="names" for some) runs mutations that must each fail
# EXACTLY their arms. Needs the firmware built: tools/fw_build.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${FW_LOGO_OUT:-$ROOT/.sim/fw_logo}"
mkdir -p "$OUT"
ARMS="step rnd lag show draw ioerr pass"
SEEDS="${SEEDS:-1 2 3 4}"
NSTEP="${NSTEP:-1000}"
[ -s dvd/fw/player_ov.hex ] || { echo "run_fw_logo: build the firmware first (tools/fw_build.sh)"; exit 2; }

one() {   # dir fwdir seed nstep logo_draw.sv
    local d=$1 fw=$2 s=$3 n=$4 ld=$5; shift 5
    mkdir -p "$d"; rm -f "$d/sim.log"
    fw_sim_build "$d" fw_logo_tb "FW_HEX=\"$fw/player_ov.hex\" SEED=$s NSTEP=$n" dvd/cpu/VexRiscv_Lite.v \
        dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/idle_logo.sv "$ld" bench/dvd/fw_logo_tb.sv \
        && fw_sim_run "$d" 400 "$@"
}
arms_of() {
    local f="" a d
    for a in $ARMS; do for d in "$@"; do
        grep -q '^fw_logo_tb: PASS' "$d/sim.log" 2>/dev/null && continue
        grep -q "^\[$a\] PASS" "$d/sim.log" 2>/dev/null || { f="$f $a"; break; }
    done; done
    echo "${f# }"
}
pal() {   # dir pal.h: 0 = equal
    local d=$1 h=$2; mkdir -p "$d"
    cat >"$d/pal.c" <<C
#include <stdio.h>
#include "$h"
int main(void) {
    static const int q[15] = {0,1,15,16,17,64,100,127,128,129,200,239,240,254,255};
    for (unsigned i = 0; i < 16; i++) { unsigned e = (i ? 16 + 15 * i : 0) << 16 | 0x8080; printf("%08x %06x\n", e, pal_rgb(e)); }
    for (int y = 0; y < 256; y++) for (int a = 0; a < 15; a++) for (int b = 0; b < 15; b++) {
        unsigned e = (unsigned)y << 16 | q[a] << 8 | q[b]; printf("%08x %06x\n", e, pal_rgb(e)); }
}
C
    cc -std=gnu11 -Wall -o "$d/pal" "$d/pal.c" && "$d/pal" >"$d/pal.txt" \
        && iverilog -g2012 -Pfw_pal_tb.TXT="\"$d/pal.txt\"" -o "$d/pal_sim" dvd/pgc_palette.sv bench/dvd/fw_pal_tb.sv \
        && vvp -n "$d/pal_sim" >"$d/pal.log" 2>&1 && grep -q "fw_pal_tb: PASS" "$d/pal.log"
}

if [ "${1:-}" != "--red" ]; then
    dirs=()
    for s in $SEEDS; do dirs+=("$OUT/g$s"); fw_par one "$OUT/g$s" dvd/fw "$s" "$NSTEP" dvd/logo_draw.sv; done
    FW_SIM_FORCE=iverilog fw_par one "$OUT/gx" dvd/fw 9 14 dvd/logo_draw.sv      # X checks only
    fw_par_wait
    f=$(arms_of "${dirs[@]}" "$OUT/gx")
    pal "$OUT/pal" "$ROOT/dvd/fw/pal.h" || f="$f pal"
    fw_ov_xspan dvd/fw/player_ov.lst || f="$f xspan"
    grep -h "refreshes\|^\[pass\]\|^fw_logo_tb: \[" "$OUT"/g*/sim.log | sed 's/^fw_logo_tb: /  /; s/^\[pass\]/   pass/'
    for a in $ARMS pal xspan; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    # bench validity: every kind of event reached, over all the seeds
    cat "$OUT"/g[0-9]*/sim.log | awk '
        BEGIN { split("file=40 bad=10 x2=100 demoted=20 wall=200 corner=6 nudge=80 speed=10 fixed=10 lit=100000 reset=8 window=40 near=8", w, " ")
                for (i in w) { split(w[i], p, "="); want[p[1]] = p[2] } }
        /^reached:/ { for (i = 2; i <= NF; i++) { split($i, p, "="); got[p[1]] += p[2] } }
        END { bad = 0; for (k in want) if (got[k] < want[k]) { printf "  bench invalid: %s reached %d, want %d\n", k, got[k], want[k]; bad = 1 }
              exit bad }' || f="$f invalid"
    [ -z "${f// }" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
want_mut() { [ -z "${ONLY:-}" ] || case " $ONLY " in *" $1 "*) ;; *) false;; esac; }
judge() { local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; touch "$R/$name.bad"; fi; }
two() { local s; for s in 1 2; do one "$1/r$s" "$2" $s "$NSTEP" "$3" & done; wait; }
mut_fw() { want_mut "$1" || return 0; local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.{elf,bin,hex,xbin,xhex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_ov.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    ( two "$m" "$m/fw" dvd/logo_draw.sv )
    judge "$name" "$(arms_of "$m"/r[12])" "$want"; }
mut_rtl() { want_mut "$1" || return 0; local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/logo_draw.sv >"$m/logo_draw.sv"
    cmp -s dvd/logo_draw.sv "$m/logo_draw.sv" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    ( two "$m" dvd/fw "$m/logo_draw.sv" )
    judge "$name" "$(arms_of "$m"/r[12])" "$want"; }
mut_pal() { want_mut "$1" || return 0; local name=$1 expr=$2 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/fw/pal.h >"$m/pal.h"
    cmp -s dvd/fw/pal.h "$m/pal.h" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    if pal "$m" "$m/pal.h"; then judge "$name" "" pal; else judge "$name" pal pal; fi; }

FW_JOBS="${RED_JOBS:-4}"
# a file of the wrong length is shown
fw_par mut_fw len      logo.h 's/ \&\& ((a >> 20) \& 0xffu) == (fh << fmt) - 1u)/)/' "step draw"
# a 2x logo that cannot fit the window is drawn 2x
fw_par mut_fw demote   logo.h 's/if (!one \&\& w << 1 <= aw \&\& h << 1 <= ah)/if (!one)/' "step draw"
# the forgiving corner for a screen nobody touched
fw_par mut_fw ctol     logo.h 's/(l.man \&\& ((hx/(1 \&\& ((hx/' "step draw"
# a press re-rolls instead of stepping: the speeds stay the machine's
fw_par mut_fw nudge    logo.h 's/o->nud = 0; l.man = 1;/o->nud = 0;/' "step draw"
# a file's speeds only stop the re-roll (what idle_logo did)
fw_par mut_fw speed    logo.h 's/(uint8_t)(spd ? spd \& 15u : 14u)/14u/' "step draw"
# the re-roll leaves its range
fw_par mut_fw roll     logo.h 's/12u + (now \& 3u)/8u + (now \& 3u)/' "step rnd draw"
# shown at once after a reset
fw_par mut_fw early    logo.h 's/now - l.t0 >= LG_DLY/1/' "show"
# a refresh missed when it comes with nothing else
fw_par mut_fw tick     ov.h   's/if ((g ^ o->g) \& OVG_TICK) o->lgt = 1;//' "step rnd lag show"
# the RTL: format 0's rows at the wrong stride; the bitmap one pixel out; still drawn when hidden
fw_par mut_rtl stride  's/f_fl\[0\] ? pb\[10:1\] : {1.b0, pb\[8:4\], 1.b0, pb\[3:1\]}/pb[10:1]/' "draw"
fw_par mut_rtl lead    's/h_pos - LOGO_QX_LEAD/h_pos - LOGO_QX_LEAD + 12'"'"'d1/' "draw"
fw_par mut_rtl hide    's/<= vis \&\& on/<= on/' "show draw"
# the palette's arithmetic
fw_par mut_pal cr      's/409 \* v/408 * v/'
fw_par mut_pal clamp   's/y < 0 ? 0 : 298 \* y/298 * y/'
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && { echo "RESULT: FAIL (red)"; exit 1; }
echo "RESULT: PASS (red)"
