#!/usr/bin/env bash
# run_fw_trick.sh -- trick play's controller as player firmware (dvd/fw/trick.h) against
# the RTL it replaced (dvd/trick_ctrl.sv); docs/firmware_model.md 4b, "Seventh module".
#   [constants] tools/fw_trick_consts.py: trick.h's go period, tier dwells and TAIL_MAX
#               equal trick_ctrl.sv's parameter defaults (the bench below runs both at
#               1/100 time scale, so it cannot see a constant changed on one side)
#   [seek] [go] [levels] [tail] [seam] [ioerr] [pass]
#               bench/dvd/fw_trick_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player_b1000.hex
#               behind dvd/fw_io.sv and emu.sv's strobe-driven trick_active / trick_tail
#               flops, beside trick_ctrl.sv on the same gestures
# Prints RESULT: PASS / FAIL. --red runs mutations (rebuilt in the pinned image via
# tools/fw_build.sh FW_DIR=...) that must each fail EXACTLY their own arms.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
SRCS="dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/trick_ctrl.sv bench/dvd/fw_trick_tb.sv"
OUT="${FW_TRICK_OUT:-$ROOT/.sim/fw_trick}"
mkdir -p "$OUT"
ARMS="constants seek go levels tail seam ioerr pass"
SIM_ARMS="seek go levels tail seam ioerr pass"
NGEST="${NGEST:-24}"
NGEST_RED="${NGEST_RED:-24}"   # Verilator: full size
NGEST_X="${NGEST_X:-1}"        # Icarus: the short directed gestures and one random
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_trick: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, trick.h for [constants] $3, gestures $4
run_arms() {
    local d=$1 fw=$2 hdr=$3 ng=$4 fails=""
    mkdir -p "$d"
    python3 tools/fw_trick_consts.py --fw "$hdr" >"$d/consts.log" 2>&1 || fails="$fails constants"
    if fw_sim_build "$d" fw_trick_tb "FW_HEX=\"$fw/player_b1000.hex\" NGEST=$ng" $SRCS; then
        fw_sim_run "$d" 2400 ${FW_SIM_FORCE:++xrun}
        grep -q '^fw_trick_tb: PASS' "$d/sim.log" || {
            for a in $SIM_ARMS; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails $SIM_ARMS"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    # Icarus at a small size, beside the main run: the X checks Verilator cannot see
    ( FW_SIM_FORCE=iverilog run_arms "$OUT/green_x" dvd/fw dvd/fw/trick.h "$NGEST_X" | tail -1 >"$OUT/green_x.fails" ) &
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw/trick.h "$NGEST" | tail -1)
    wait
    fx=$(cat "$OUT/green_x.fails")
    [ "$FW_SIM" = iverilog ] || echo "  simulator: $FW_SIM (+ iverilog X run: ${fx:-clean})"
    for a in $fx; do case " $f " in *" $a "*) ;; *) f="$f $a";; esac; done
    f="${f# }"
    grep -h "entries\|exits:\|\[pass\]" "$OUT/green/sim.log" | sed 's/^fw_trick_tb: /  /'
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
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$m/fw/trick.h" "$NGEST_RED" | tail -1)" "$want"; }

# a tier dwell changed in the firmware only, by less than the bench's 1/100 resolution
# (it divides to the same cycle count), so only [constants] can see it
fw_par mut_fw dwell     trick.h  's/#define TRK_T2        (121500000u/#define TRK_T2        (121500099u/' "constants"
# the tier-1 dwell confused with tier 2: 40x comes late
fw_par mut_fw tier      trick.h  's/h >= TRK_T1 ? 1u : 0u;/h >= TRK_T2 ? 1u : 0u;/' "levels"
# the cadence gate never pulses
fw_par mut_fw go_never  trick.h  's/t->pulse |= PULSE_TRK_GO;/(void)0;/' "go"
# the next go scheduled from the pass that sent the last one: the pacing drifts late
fw_par mut_fw go_drift  trick.h  's/do t->next_go += TRK_GO_PERIOD; while ((int32_t)(now - t->next_go) >= 0);/t->next_go = now + TRK_GO_PERIOD;/' "go"
# the edge exit to the HUD's NAV pack, not the edge VOBU
fw_par mut_fw edge_tgt  trick.h  's/t->seek_rbn = edge ? tk_in_nav() : tk_in_cur();/t->seek_rbn = edge ? ((void)tk_in_nav(), tk_in_cur()) : tk_in_cur();/' "seek"
# a release exit to the reader's latest arm, not the HUD's NAV pack (dev-trickplay9's rule)
fw_par mut_fw rel_tgt   trick.h  's/t->seek_rbn = edge ? tk_in_nav() : tk_in_cur();/t->seek_rbn = edge ? tk_in_nav() : tk_in_nav();/' "seek"
# no release wait after an exit: a button still held re-enters at once ([seam]: need_rel
# is not up at the exit strobe; [go] is blind, the re-entered session paces like the RTL's
# next one)
fw_par mut_fw no_rel    trick.h  's/t->active = 0; t->need_rel = 1;/t->active = 0;/' "seek levels tail seam"
# a dip shorter than a pass ignored (EV_TRK_BRK dropped): the session runs on
# (the RTL's tail starts at its exit and ends at the firmware's later seek's flush, the
# same cycle as the firmware's: [tail] stays green)
fw_par mut_fw brk       player.c 's/tk_pass(\&tk, now, tf, tev);/tk_pass(\&tk, now, tf, 0);/' "seek go levels"
# both buttons at once is a gesture: a spurious session (no go yet in its short life)
fw_par mut_fw both      trick.h  's/!t->need_rel \&\& b != (TRK_F_FF | TRK_F_REW))/!t->need_rel)/' "seek levels tail"
# a press enters while not allowed (a menu, a still, Trick Play = Off): a spurious session,
# so its gos, levels and tail too
fw_par mut_fw allow_in  trick.h  's/else if ((f \& TRK_F_ALLOW) \&\& !t->need_rel/else if (!t->need_rel/' "seek go levels tail"
# TAIL_MAX never ends a tail the flush did not
fw_par mut_fw tailmax   trick.h  's/t->tail_on = 0; t->pulse |= PULSE_TRK_TAILEND;/t->tail_on = 0;/' "levels tail"
# the seek target written after the strobe: the seek lands on the previous target
fw_par mut_fw strobe    player.c 's/            if (tk.pulse \& (PULSE_TRK_ENTER | PULSE_TRK_EXIT)) FW_OUT(OUT_TRK_RBN) = tk.seek_rbn;/            if (0) {}/; s/            tk.pulse = 0;/            if (tk.pulse \& (PULSE_TRK_ENTER | PULSE_TRK_EXIT)) FW_OUT(OUT_TRK_RBN) = tk.seek_rbn;\n&/' "seek"
# the levels word written after the strobe: at an exit the claim dips (the scrub would
# take the held button), at an entry rev is the last session's for a few cycles; the claim's dip
# is also an owns value the RTL last held long before LAG, so [levels] sees it too
fw_par mut_fw seam      player.c 's/            if (tw != tk_outw) { FW_OUT(OUT_TRICK) = tw; tk_outw = tw; }/            (void)tw;/; s/^        if (hud != dp_hud) { FW_OUT(OUT_DPAD) = hud; dp_hud = hud; }/        { uint32_t tw2 = tk_word(\&tk); if (tw2 != tk_outw) { FW_OUT(OUT_TRICK) = tw2; tk_outw = tw2; } }\n&/' "levels seam"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
