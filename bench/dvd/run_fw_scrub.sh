#!/usr/bin/env bash
# run_fw_scrub.sh -- hold-to-seek as player firmware (dvd/fw/scrub.h) against the RTL it
# replaced (dvd/scrub_ctrl.sv); docs/firmware_model.md 4b.
#   [constants] tools/fw_scrub_consts.py: scrub.h's dwells, tick, linger, ladders and
#               time rates equal scrub_ctrl.sv's parameter defaults (the bench below runs
#               both at 1/1000 time scale, so it cannot see a constant changed on one side)
#   [seek] [outputs] [bcd] [ack] [ioerr]
#               bench/dvd/fw_scrub_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player_b1000.hex
#               behind dvd/fw_io.sv, beside scrub_ctrl.sv on the same random gestures
# Prints RESULT: PASS / FAIL. --red runs mutations (firmware ones rebuilt in the pinned
# image via tools/fw_build.sh FW_DIR=...) that must each fail EXACTLY their own arms;
# they use NGEST_RED gestures (default 16) to keep the run short.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
SRCS="dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/scrub_ctrl.sv dvd/secs_bcd.sv dvd/lin_rate.sv bench/dvd/fw_scrub_tb.sv"
OUT="${FW_SCRUB_OUT:-$ROOT/.sim/fw_scrub}"
mkdir -p "$OUT"
ARMS="constants seek outputs bcd ack ioerr pass"
NGEST="${NGEST:-40}"
NGEST_RED="${NGEST_RED:-40}"   # Verilator: full size
NGEST_X="${NGEST_X:-6}"
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_scrub: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, scrub.h for [constants] $3, gestures $4
run_arms() {
    local d=$1 fw=$2 hdr=$3 ng=$4 fails=""
    mkdir -p "$d"
    python3 tools/fw_scrub_consts.py --fw "$hdr" >"$d/consts.log" 2>&1 || fails="$fails constants"
    if fw_sim_build "$d" fw_scrub_tb "FW_HEX=\"$fw/player_b1000.hex\" NGEST=$ng" $SRCS; then
        fw_sim_run "$d" 1200 ${FW_SIM_FORCE:++xrun}
        grep -q '^fw_scrub_tb: PASS' "$d/sim.log" || {
            for a in seek outputs bcd ack ioerr pass; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails seek outputs bcd ack ioerr pass"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    # Icarus at the red size, beside the main run: the X checks Verilator cannot see
    ( FW_SIM_FORCE=iverilog run_arms "$OUT/green_x" dvd/fw dvd/fw/scrub.h "$NGEST_X" | tail -1 >"$OUT/green_x.fails" ) &
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw/scrub.h "$NGEST" | tail -1)
    wait
    fx=$(cat "$OUT/green_x.fails")
    [ "$FW_SIM" = iverilog ] || echo "  simulator: $FW_SIM (+ iverilog X run: ${fx:-clean})"
    for a in $fx; do case " $f " in *" $a "*) ;; *) f="$f $a";; esac; done
    f="${f# }"
    grep -h "gestures" "$OUT/green/sim.log" | sed 's/^fw_scrub_tb: /  /'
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
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$m/fw/scrub.h" "$NGEST_RED" | tail -1)" "$want"; }

# a tier dwell changed in the firmware only: the bench runs both at the scaled value it
# is given, so only [constants] sees it (the image is rebuilt from the unscaled define)
fw_par mut_fw dwell     scrub.h  's/#define SCR_T2      (121500000u/#define SCR_T2      (121400000u/' "constants"
# the tier-1 dwell confused with tier 2 in the logic: whole holds land elsewhere
fw_par mut_fw tier      scrub.h  's/return h >= SCR_T2 ? 2 : h >= SCR_T1 ? 1 : 0;/return h >= SCR_T2 ? 2 : h >= SCR_T2 ? 1 : 0;/' "seek outputs bcd"
# the program-end crossing rule dropped (2f): a gesture runs past the program's end
fw_par mut_fw cross     scrub.h  's/int hi = s->dir \&\& b <= in->end \&\& acc > in->end;/int hi = 0;/' "seek outputs"
# the edge handled at the time the loop noticed it, not at its stamp
fw_par mut_fw stamp     player.c 's/scr_edge(\&scr, \&in, e, /scr_edge(\&scr, \&in, now, /' "seek outputs bcd"
# the strobe before the data: the seek pulse fires with the previous target
fw_par mut_fw strobe    player.c 's|            if (scr.pulse) vc_rbn(OUT_SEEK_RBN, scr.seek_rbn);|            if (0) {}|; s|            FW_PULSE = pul;|            { uint32_t sp = scr.pulse; FW_PULSE = pul; if (sp) vc_rbn(OUT_SEEK_RBN, scr.seek_rbn); }|' "seek"
# a jump outside a title is taken (its target then shows in the third clock slot too)
fw_par mut_fw jump_gate scrub.h  's/if (!in->in_title || s->want) return;/if (s->want) return;/' "seek outputs bcd ack"
# a refused or taken jump never acknowledged: emu's CD window would never close
fw_par mut_fw no_ack    player.c 's/scr.pulse |= PULSE_JUMP_ACK;/(void)0;/' "ack"
# the ack sent at once, ahead of the seek it causes: emu's D-pad time window closes first
fw_par mut_fw ack_early player.c 's/scr.pulse |= PULSE_JUMP_ACK;/FW_PULSE = PULSE_JUMP_ACK;/' "ack"
# the third clock slot never shows the scrub's target
fw_par mut_fw slot2     player.c 's/ov.tsec = tok ? ts : lin.prev_secs;/ov.tsec = lin.prev_secs;/' "bcd"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
