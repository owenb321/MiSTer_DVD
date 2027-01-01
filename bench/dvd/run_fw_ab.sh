#!/usr/bin/env bash
# run_fw_ab.sh -- A-B repeat as player firmware (dvd/fw/ab.h) against the RTL it replaced
# (dvd/ab_repeat.sv); docs/firmware_model.md 4b, "Eighth module".
#   [jump] [state] [evt] [seam] [ioerr] [pass] [xmem]
#               bench/dvd/fw_ab_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player_b1000.hex
#               behind dvd/fw_io.sv, beside ab_repeat.sv on the same title script
# Prints RESULT: PASS / FAIL. --red runs mutations (rebuilt via tools/fw_build.sh
# FW_DIR=...) that must each fail EXACTLY their own arms.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
SRCS="dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/ab_repeat.sv bench/dvd/fw_ab_tb.sv"
OUT="${FW_AB_OUT:-$ROOT/.sim/fw_ab}"
mkdir -p "$OUT"
ARMS="jump state evt seam ioerr pass xmem"
NSTEP="${NSTEP:-500}"
NSTEP_RED="${NSTEP_RED:-500}"   # Verilator: full size
NSTEP_X="${NSTEP_X:-20}"        # Icarus: the directed part and a few random steps
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_ab: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, steps $3
run_arms() {
    local d=$1 fw=$2 ns=$3 fails=""
    mkdir -p "$d"
    if fw_sim_build "$d" fw_ab_tb "FW_HEX=\"$fw/player_b1000.hex\" NSTEP=$ns" $SRCS; then
        fw_sim_run "$d" 2400 ${FW_SIM_FORCE:++xrun}
        grep -q '^fw_ab_tb: PASS' "$d/sim.log" || {
            for a in $ARMS; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails $ARMS"; fi
    # [xmem] where ab_press is linked. The bench counts line misses, and since the reader's jobs
    # moved there something always misses. The listing exists only where the firmware was built.
    if [ -s "$fw/player_b1000.lst" ]; then
        grep -qE '^4[0-9a-f]{7} <ab_press[^>]*>:' "$fw/player_b1000.lst" || case "$fails" in *xmem*) ;; *) fails="$fails xmem";; esac
    fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    ( FW_SIM_FORCE=iverilog run_arms "$OUT/green_x" dvd/fw "$NSTEP_X" | tail -1 >"$OUT/green_x.fails" ) &
    f=$(run_arms "$OUT/green" dvd/fw "$NSTEP" | tail -1)
    wait
    fx=$(cat "$OUT/green_x.fails")
    [ "$FW_SIM" = iverilog ] || echo "  simulator: $FW_SIM (+ iverilog X run: ${fx:-clean})"
    for a in $fx; do case " $f " in *" $a "*) ;; *) f="$f $a";; esac; done
    f="${f# }"
    grep -h "loop-backs\|marks \|\[pass\]" "$OUT/green/sim.log" | sed 's/^fw_ab_tb: /  /'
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
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_b1000.{elf,bin,hex,xbin,xhex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player_b1000.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$NSTEP_RED" | tail -1)" "$want"; }

# the stale-table trap ignored: marks and compares on a table a flush made stale
fw_par mut_fw no_fresh  player.c 's/(ev \& EV_AB) != 0, dp.fresh);/(ev \& EV_AB) != 0, 1u);/' "jump state evt"
# no lockout: the commit past B before the seek lands fires a second loop-back
fw_par mut_fw no_lock   ab.h     's/        a->lockout = 1;/        (void)0;/' "jump"
# an early second press does not re-mark A: the loop goes back to the old A, and the states
# part later ([state], [seam] at the evt where they do)
fw_par mut_fw remark    ab.h     's/            else a->pt_a = cur;/            else (void)0;/' "jump state seam"
# the mount does not cancel (once the states part, a later evt shows a different state: [seam])
fw_par mut_fw mount     player.c 's/ab_pass(\&ab, (ev \& (EV_AB_CXL | EV_MOUNT))/ab_pass(\&ab, (ev \& EV_AB_CXL)/' "jump state seam"
# menu_nav does not take A-B out of the title
fw_par mut_fw menu_nav  player.c 's/ \&\& !(fl \& SCR_F_MENU_NAV);/;/' "jump state evt"
# the loop-back's words written after the strobe: the jump lands on the previous operands
fw_par mut_fw words     player.c 's/            if (ab.fire) { FW_OUT(OUT_DPAD_BASE) = ab.jump_base; FW_OUT(OUT_DPAD_OFF) = ab.jump_off; }/            if (0) {}/; s/^            FW_PULSE = pul;/&\n            if (ab.fire) { FW_OUT(OUT_DPAD_BASE) = ab.jump_base; FW_OUT(OUT_DPAD_OFF) = ab.jump_off; }/' "jump"
# the state written after the strobe (the HUD reads a stale state at the evt)
fw_par mut_fw seam      player.c 's/                     | ab.state << DPAD_O_AB;/                     ;/; s/^        if (hud != dp_hud) { FW_OUT(OUT_DPAD) = hud; dp_hud = hud; }/        hud |= ab.state << DPAD_O_AB;\n&/' "state seam"
# XMEM (docs/firmware_model.md 4c): the xok guard dropped -- presses with the image
# unverified are taken (into garbage, on the board); the oracle ignores them
fw_par mut_fw noguard   ab.h     's/    if (press) { if (fw_xok()) ab_press(/    if (press) { if (1) ab_press(/' "jump state evt xmem"
# ab_press linked into the TCM: nothing runs from the window
fw_par mut_fw tcm       ab.h     's/^FW_XMEM static void ab_press(/__attribute__((noinline)) static void ab_press(/' "xmem"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
