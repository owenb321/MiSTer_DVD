#!/usr/bin/env bash
# run_fw_dpad.sh -- the D-pad fixed-time seek as player firmware (dvd/fw/dpad.h) against
# the RTL it replaced (dvd/dpad_seek.sv); docs/firmware_model.md 4b.
#   [constants] tools/fw_dpad_consts.py: dpad.h's window, freshness timeout, unit cap,
#               term bound and END_OF_CELL equal dpad_seek.sv's (the bench runs both at
#               1/1000 time scale, so it cannot see a constant changed on one side)
#   [outcome] [evt] [hud] [retry] [ioerr] [pass] [prev] [seam]
#               bench/dvd/fw_dpad_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player_b1000.hex
#               behind dvd/fw_io.sv, beside dpad_seek.sv, both reading real nav_dsi.sv
#               instances fed the same DSI packets; the seek preview (dvd/fw/seek.h,
#               dvd/seek_map.sv) beside dvd/seek_time.sv on the same map streams
# Prints RESULT: PASS / FAIL. --red runs mutations (firmware ones rebuilt in the pinned
# image via tools/fw_build.sh FW_DIR=...) that must each fail EXACTLY their own arms;
# they use NGEST_RED random gestures (default 20) to keep the run short.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
SRCS="dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/dpad_seek.sv dvd/lin_rate.sv dvd/nav_dsi.sv dvd/seek_time.sv dvd/seek_map.sv bench/dvd/fw_dpad_tb.sv"
OUT="${FW_DPAD_OUT:-$ROOT/.sim/fw_dpad}"
mkdir -p "$OUT"
ARMS="constants outcome evt hud retry ioerr pass prev seam"
SIM_ARMS="outcome evt hud retry ioerr pass prev seam"
NGEST="${NGEST:-60}"
NGEST_RED="${NGEST_RED:-60}"   # Verilator: full size
NGEST_X="${NGEST_X:-8}"
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_dpad: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, dpad.h for [constants] $3, gestures $4
run_arms() {
    local d=$1 fw=$2 hdr=$3 ng=$4 fails=""
    mkdir -p "$d"
    python3 tools/fw_dpad_consts.py --fw "$hdr" >"$d/consts.log" 2>&1 || fails="$fails constants"
    if fw_sim_build "$d" fw_dpad_tb "FW_HEX=\"$fw/player_b1000.hex\" NGEST=$ng" $SRCS; then
        fw_sim_run "$d" 2400 ${FW_SIM_FORCE:++xrun}
        grep -q '^fw_dpad_tb: PASS' "$d/sim.log" || {
            for a in $SIM_ARMS; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails $SIM_ARMS"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    # Icarus at the red size, beside the main run: the X checks Verilator cannot see
    ( FW_SIM_FORCE=iverilog run_arms "$OUT/green_x" dvd/fw dvd/fw/dpad.h "$NGEST_X" | tail -1 >"$OUT/green_x.fails" ) &
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw/dpad.h "$NGEST" | tail -1)
    wait
    fx=$(cat "$OUT/green_x.fails")
    [ "$FW_SIM" = iverilog ] || echo "  simulator: $FW_SIM (+ iverilog X run: ${fx:-clean})"
    for a in $fx; do case " $f " in *" $a "*) ;; *) f="$f $a";; esac; done
    f="${f# }"
    grep -h "outcomes\|paths:\|preview:" "$OUT/green/sim.log" | sed 's/^fw_dpad_tb: /  /'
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
    else echo "  red $name: FAILS [$got], expected [$want]"; touch "$R/$name.bad"; fi; }
# a firmware mutation: copy dvd/fw, apply a sed to one file, rebuild the bench image
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_b1000.{elf,bin,hex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_b1000.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$m/fw/dpad.h" "$NGEST_RED" | tail -1)" "$want"; }

# the freshness timeout changed in the firmware only: the bench scales what it is given
fw_par mut_fw fresh_to  dpad.h   's/#define DP_FRESH_TO (54000000u/#define DP_FRESH_TO (54000100u/' "constants"
# the greedy ladder's 120 s threshold off by one: 120 s requests take two 60 s rungs (some
# gestures then fail where the RTL fires, which shifts [seam]'s queue of fires too)
fw_par mut_fw ladder    dpad.h   's/return u >= 12 ? 0u :/return u >= 13 ? 0u :/' "outcome seam"
# the backward mirror off by one address: -10 s reads the -15 s entry
fw_par mut_fw mirror    dpad.h   's/return dir ? r : 37u - r;/return dir ? r : 36u - r;/' "outcome"
# the term bound one later: a 70-press gesture takes a 65th rung
fw_par mut_fw maxterms  dpad.h   's/cap = DP_MAXTERMS - terms;/cap = DP_MAXTERMS + 1u - terms;/' "outcome"
# the accumulate not saturated: 2^24 offsets wrap past the 24-bit field
fw_par mut_fw sat       dpad.h   's/return s > 0xffffffu ? 0xffffffu : (uint32_t)s;/return (uint32_t)s;/' "outcome"
# the stale-table trap: a resolve after a flush, against base 0 and the old table (the HUD's
# pending flag clears at the wrong time with it, and the seek preview, which reads the
# pending request, with it: so for cancel and minutes below)
fw_par mut_fw fresh     player.c 's/    if (!dp.fresh) return;//' "outcome hud prev"
# no check after the reads: a resolve inside a packet pairs its new base with the old table
fw_par mut_fw busy      player.c 's/if ((FW_IN(IN_SCR_FLAGS) \& SCR_F_DSI_BUSY) || (FW_EVENTS \& (EV_DSI | EV_FLUSH))) {/if (0) {/' "retry"
# a jump ack or chapter skip no longer cancels: the gesture fires anyway. The claim is
# [outcome hud]. [prev] sees it too when the stale preview outlives LAG before the fire,
# which sits at the window's edge: in on the 2 KiB cache, out on the 4 KiB one, in again
# with D0t's shifted timing and the trick+toc pass. Expect it to move with pass timing.
fw_par mut_fw cancel    player.c 's/if ((ev \& (EV_CANCEL | EV_MOUNT)) || want || !seek_ok)/if ((ev \& EV_MOUNT) || want || !seek_ok)/' "outcome hud prev"
# the strobe before the jump's words: emu's mux latches the previous jump ([retry] knows the
# values the jump should carry)
fw_par mut_fw strobe    player.c 's/if (dp.fire) { FW_OUT(OUT_DPAD_BASE) = dp.jump_base; FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }/if (0) {}/; s/            scr.pulse = 0; dp.fire = 0; dp.evt = 0; dp.fail = 0;/            if (dp.fire) { FW_OUT(OUT_DPAD_BASE) = dp.jump_base; FW_OUT(OUT_DPAD_OFF) = dp.jump_off; }\n&/' "outcome retry"
# a linear gesture keeps the previous base
fw_par mut_fw lin_base  player.c 's/        if (lin) dp.base = FW_IN(IN_CUR_RBN);//' "outcome"
# no HUD pop per press
fw_par mut_fw evt       dpad.h   's/    d->evt = 1;//' "evt"
# the HUD word written once, after the strobe would clear pend (the pre-fix player.c):
# emu's time-seek latch sees dpad_pend low at the fire (HIL 2026-12-25)
fw_par mut_fw seam      player.c 's/hud_pre = (dp.fire || dp.fail) ? hud | 1u << DPAD_O_PEND : hud;/hud_pre = hud;/' "seam"
# the MM:SS readout's minutes wrong (units / 5): past 127 it also spills into the HUD word's
# jump-direction bit, which the outcome record reads
fw_par mut_fw minutes   dpad.h   's|d->pend_min = (a \* 10923u) >> 16;|d->pend_min = a / 5u;|' "outcome hud prev seam"
# the seek preview (dvd/fw/seek.h):
# the forward answer not capped at the title
fw_par mut_fw prev_cap  seek.h   's/uint32_t s = dir ? (lv + d > title ? title : lv + d)/(void)title; uint32_t s = dir ? (lv + d)/' "prev seam"
# a chapter past the program map read anyway (its entry is a stale or unwritten word)
fw_par mut_fw prev_pm   seek.h   's/if (pgm == 0 || pgm > pm_n) { k->ok = 0; return; }/(void)pm_n; if (pgm == 0) { k->ok = 0; return; }/' "prev"
# the entry cell's start read one index late
fw_par mut_fw prev_cell seek.h   's/k->secs = sk_map(cell - 1u) \& 0xffffu;/k->secs = sk_map(cell) \& 0xffffu;/' "prev"
# the live second not part of the D-pad question: a tick after the last press is not
# re-answered (directed D0t, inside a title so the preview can move: [prev] sees the stale
# value, and [seam] sees it still up at the fire, the latch's contract)
fw_par mut_fw prev_key  seek.h   's/(dir << 27 | min << 20 | sec << 17 | lv)/(dir << 27 | min << 20 | sec << 17)/' "prev seam"
# the preview written between dpad_pass and the strobe: on the fire's pass the gesture is
# already over, so the latch takes ok = 0 (the [seam] lesson, for the preview word)
fw_par mut_fw prev_seam player.c 's|^        uint32_t pul = scr.pulse \| (dp.fire ? PULSE_DPAD_FIRE : 0u)|        seek_pass(FW_IN(IN_CHAP), dp.state != DP_IDLE);\n&|' "seam"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
