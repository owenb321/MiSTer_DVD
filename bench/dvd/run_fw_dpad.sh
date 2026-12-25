#!/usr/bin/env bash
# run_fw_dpad.sh -- the D-pad fixed-time seek as player firmware (dvd/fw/dpad.h) against
# the RTL it replaced (dvd/dpad_seek.sv); docs/firmware_model.md 4b.
#   [constants] tools/fw_dpad_consts.py: dpad.h's window, freshness timeout, unit cap,
#               term bound and END_OF_CELL equal dpad_seek.sv's (the bench runs both at
#               1/1000 time scale, so it cannot see a constant changed on one side)
#   [outcome] [evt] [hud] [retry] [ioerr]
#               bench/dvd/fw_dpad_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player_b1000.hex
#               behind dvd/fw_io.sv, beside dpad_seek.sv, both reading real nav_dsi.sv
#               instances fed the same DSI packets
# Prints RESULT: PASS / FAIL. --red runs mutations (firmware ones rebuilt in the pinned
# image via tools/fw_build.sh FW_DIR=...) that must each fail EXACTLY their own arms;
# they use NGEST_RED random gestures (default 20) to keep the run short.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${FW_DPAD_OUT:-$ROOT/.sim/fw_dpad}"
mkdir -p "$OUT"
ARMS="constants outcome evt hud retry ioerr"
SIM_ARMS="outcome evt hud retry ioerr"
NGEST="${NGEST:-60}"
NGEST_RED="${NGEST_RED:-20}"
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_dpad: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, dpad.h for [constants] $3, gestures $4
run_arms() {
    local d=$1 fw=$2 hdr=$3 ng=$4 fails=""
    mkdir -p "$d"
    python3 tools/fw_dpad_consts.py --fw "$hdr" >"$d/consts.log" 2>&1 || fails="$fails constants"
    if iverilog -g2012 -o "$d/sim" -Pfw_dpad_tb.FW_HEX=\"$fw/player_b1000.hex\" -Pfw_dpad_tb.NGEST=$ng \
            dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/dpad_seek.sv dvd/lin_rate.sv \
            dvd/nav_dsi.sv bench/dvd/fw_dpad_tb.sv 2>"$d/build.log"; then
        timeout 2400 vvp -n "$d/sim" >"$d/sim.log" 2>&1
        grep -q '^fw_dpad_tb: PASS' "$d/sim.log" || {
            for a in $SIM_ARMS; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails $SIM_ARMS"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw/dpad.h "$NGEST" | tail -1)
    grep -h "outcomes\|paths:" "$OUT/green/sim.log" | sed 's/^fw_dpad_tb: /  /'
    grep -h "bench invalid" "$OUT/green/sim.log" | sed 's/^/  /'
    echo "  image player: $(( $(grep -c . dvd/fw/player.hex) * 4 )) bytes of 16384"
    for a in $ARMS; do
        case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac
    done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
bad=0
judge() { local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; bad=1; fi; }
# a firmware mutation: copy dvd/fw, apply a sed to one file, rebuild the bench image
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_b1000.{elf,bin,hex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; bad=1; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_b1000.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; bad=1; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$m/fw/dpad.h" "$NGEST_RED" | tail -1)" "$want"; }

# the freshness timeout changed in the firmware only: the bench scales what it is given
mut_fw fresh_to  dpad.h   's/#define DP_FRESH_TO (54000000u/#define DP_FRESH_TO (54000100u/' "constants"
# the greedy ladder's 120 s threshold off by one: 120 s requests take two 60 s rungs
mut_fw ladder    dpad.h   's/return u >= 12 ? 0u :/return u >= 13 ? 0u :/' "outcome"
# the backward mirror off by one address: -10 s reads the -15 s entry
mut_fw mirror    dpad.h   's/return dir ? r : 37u - r;/return dir ? r : 36u - r;/' "outcome"
# the term bound one later: a 70-press gesture takes a 65th rung
mut_fw maxterms  dpad.h   's/terms + 1u >= DP_MAXTERMS/terms >= DP_MAXTERMS/' "outcome"
# the accumulate not saturated: 2^24 offsets wrap past the 24-bit field
mut_fw sat       dpad.h   's/return s > 0xffffffu ? 0xffffffu : s;/return s;/' "outcome"
# the stale-table trap: a resolve after a flush, against base 0 and the old table
mut_fw fresh     player.c 's/    if (!dp.fresh) return;//' "outcome"
# no check after the reads: a resolve inside a packet pairs its new base with the old table
mut_fw busy      player.c 's/if ((FW_IN(IN_SCR_FLAGS) \& SCR_F_DSI_BUSY) || (FW_EVENTS \& (EV_DSI | EV_FLUSH))) {/if (0) {/' "retry"
# a jump ack or chapter skip no longer cancels: the gesture fires anyway
mut_fw cancel    player.c 's/if ((ev \& (EV_CANCEL | EV_MOUNT)) || want || !seek_ok)/if ((ev \& EV_MOUNT) || want || !seek_ok)/' "outcome hud"
# the strobe before the jump's words: emu's mux latches the previous jump
mut_fw strobe    player.c 's/if (dp.fire) { FW_OUT(OUT_DPAD_BASE) = dp.jump_base; FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }/if (0) {}/; s/            scr.pulse = 0; dp.fire = 0; dp.evt = 0; dp.fail = 0;/            if (dp.fire) { FW_OUT(OUT_DPAD_BASE) = dp.jump_base; FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }\n&/' "outcome"
# a linear gesture keeps the previous base
mut_fw lin_base  player.c 's/        if (lin) dp.base = FW_IN(IN_CUR_RBN);//' "outcome"
# no HUD pop per press
mut_fw evt       dpad.h   's/    d->evt = 1;//' "evt"
# the MM:SS readout's minutes wrong (units / 5)
mut_fw minutes   dpad.h   's|d->pend_min = (a \* 10923u) >> 16;|d->pend_min = a / 5u;|' "hud"
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
