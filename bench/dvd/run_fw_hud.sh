#!/usr/bin/env bash
# run_fw_hud.sh -- the status line and popups as player firmware (dvd/fw/hud.h) + dvd/ov_draw.sv
# against the module they replaced (dvd/transport_hud.sv); docs/firmware_model.md 7d.
#   [svis] [pvis] [stat] [pop] [step] [draw] [ioerr] [pass]   bench/dvd/fw_hud_tb.sv, eight
#             seeds, FW_JOBS at once (~1 min each)
#   [xspan]   the ov_* and hud_* code is linked in the XMEM window, contiguous
# Prints RESULT: PASS / FAIL. --red (ONLY="names" for some) runs mutations that must each fail EXACTLY their arms (a
# wrong cell is a wrong pixel, so [stat] and [pop] mutants fail [draw] too).
# Needs the firmware built: tools/fw_build.sh (the committed player_ov.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${FW_HUD_OUT:-$ROOT/.sim/fw_hud}"
mkdir -p "$OUT"
ARMS="svis pvis stat pop step draw ioerr pass xspan"
SEEDS="${SEEDS:-1 2 3 4 5 6 7 8}"
NSTEP="${NSTEP:-100}"
[ -s dvd/fw/player_ov.hex ] || { echo "run_fw_hud: build the firmware first (tools/fw_build.sh)"; exit 2; }

one() {   # dir fwdir seed nstep ov_draw.sv [plusargs]
    local d=$1 fw=$2 s=$3 n=$4 ov=$5; shift 5
    mkdir -p "$d"; rm -f "$d/sim.log"
    fw_sim_build "$d" fw_hud_tb "FW_HEX=\"$fw/player_ov.hex\" SEED=$s NSTEP=$n" dvd/cpu/VexRiscv_Lite.v \
        dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/transport_hud.sv "$ov" bench/dvd/fw_hud_tb.sv \
        && fw_sim_run "$d" 600 "$@"
}
arms_of() {   # the arms the given run dirs failed
    local f="" a d
    for a in $ARMS; do for d in "$@"; do
        [ "$a" = xspan ] && continue
        grep -q '^fw_hud_tb: PASS' "$d/sim.log" 2>/dev/null && continue
        grep -q "^\[$a\] PASS" "$d/sim.log" 2>/dev/null || { f="$f $a"; break; }
    done; done
    echo "${f# }"
}

if [ "${1:-}" != "--red" ]; then
    dirs=()
    for s in $SEEDS; do dirs+=("$OUT/g$s"); fw_par one "$OUT/g$s" dvd/fw "$s" "$NSTEP" dvd/ov_draw.sv; done
    FW_SIM_FORCE=iverilog fw_par one "$OUT/gx" dvd/fw 9 0 dvd/ov_draw.sv +xrun
    fw_par_wait
    f=$(arms_of "${dirs[@]}" "$OUT/gx")
    fw_ov_xspan dvd/fw/player_ov.lst || f="$f xspan"
    grep -h "scans\|^\[pass\]" "$OUT"/g*/sim.log | sed 's/^fw_hud_tb: /  /; s/^\[pass\]/   pass/'
    for a in $ARMS; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    # bench validity: every kind of step and every popup type reached, over all the seeds
    cat "$OUT"/g[0-9]*/sim.log | awk '
        BEGIN { split("lit=1000000 audstep=8 substep=8 scrub=16 dpad=16 trick=10 ab=8 lin=16 menu=16 pause=20 disp=20 dbg=4 narrow=8 multi=16", w, " ")
                for (i in w) { split(w[i], p, "="); want[p[1]] = p[2] }
                for (i = 0; i < 16; i++) want["t" i] = 2 }
        /^reached:/ { for (i = 2; i <= NF; i++) { split($i, p, "="); got[p[1]] += p[2] } }
        END { bad = 0; for (k in want) if (got[k] < want[k]) { printf "  bench invalid: %s reached %d, want %d\n", k, got[k], want[k]; bad = 1 }
              exit bad }' || f="$f invalid"
    [ -z "${f// }" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
judge() { local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; touch "$R/$name.bad"; fi; }
few() { local s; for s in 1 2 3; do one "$1/r$s" "$2" $s "$NSTEP" "$3" & done; wait; }
want_mut() { [ -z "${ONLY:-}" ] || case " $ONLY " in *" $1 "*) ;; *) false;; esac; }
mut_fw() { want_mut "$1" || return 0; local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.{elf,bin,hex,xbin,xhex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_ov.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    ( few "$m" "$m/fw" dvd/ov_draw.sv )
    judge "$name" "$(arms_of "$m"/r[123])" "$want"; }
mut_rtl() { want_mut "$1" || return 0; local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/ov_draw.sv >"$m/ov_draw.sv"
    cmp -s dvd/ov_draw.sv "$m/ov_draw.sv" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    ( few "$m" dvd/fw "$m/ov_draw.sv" )
    judge "$name" "$(arms_of "$m"/r[123])" "$want"; }

FW_JOBS="${RED_JOBS:-3}"
# Display pressed while paused also flips the playing toggle
fw_par mut_fw pdisp    hud.h 's/if (o->paused) disp = 0; /if (0) disp = 0; /' "svis draw"
# a pause shows the line whoever caused it (a Frame Step must not)
fw_par mut_fw pseed    hud.h 's/o->pshow = (g \& OVG_SEED) != 0;/o->pshow = 1;/' "svis"
# a popup never expires
fw_par mut_fw popend   hud.h 's/now - o->pt_t0 >= OV_POP/0/' "pvis pop step draw"
# every popup is allowed over a menu
fw_par mut_fw menuok   hud.h 's/(!menu || (PT_MENU_OK >> o->pt \& 1u))/1/' "pvis draw"
# a warning retakes the slot from anything, a user's popup included (and its press then steps nothing)
fw_par mut_fw warn     hud.h 's/(!o->pt_on || (hud_lvm\[i\] >> o->pt \& 1u))/1/' "pvis pop step draw"
# a press steps the track under any popup, not its own
fw_par mut_fw step     hud.h 's/(ev \& EV_AUD) \&\& o->pt == PT_AUD/(ev \& EV_AUD)/' "step"
# while the scrub is open the clock stays the playhead's ([draw] scans no moving clock)
fw_par mut_fw clock    player.c 's/if (hold || tok ? 1u :/if (hold ? 1u :/' "stat"
# the length of a file is its playhead's
fw_par mut_fw total    player.c 's/return lin.time_ok ? secs_bcd(lin.total_secs)/return lin.time_ok ? secs_bcd(lin.cur_secs)/' "stat draw"
# a leading zero drawn
fw_par mut_fw lead     hud.h 's/hud_two(b + 12, n, G_SPACE);/hud_two(b + 12, n, 0);/' "stat draw"
# a language code outside A-Z drawn
fw_par mut_fw lang     hud.h 's/if (ch < 26u) {/if (1) {/' "pop draw"
# the overlays never give way
fw_par mut_fw greedy   ov.h 's/#define OV_BUSY      3700u/#define OV_BUSY      99999u/' "pass"
# the RTL: the text one pixel early
fw_par mut_rtl lead1   's/h_pos + HUD_QX_ADJ\[11:0\]/h_pos + HUD_QX_ADJ[11:0] + 12'"'"'d1/' "draw"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && { echo "RESULT: FAIL (red)"; exit 1; }
echo "RESULT: PASS (red)"
