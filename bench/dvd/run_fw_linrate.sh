#!/usr/bin/env bash
# run_fw_linrate.sh -- the linear-stream clock as player firmware (dvd/fw/linrate.h)
# against the RTL it replaced (dvd/lin_rate.sv); docs/firmware_model.md 4b.
#   [constants] tools/fw_linrate_consts.py: linrate.h's windows, guards, fixed rates,
#               rejection bounds and engine multipliers equal lin_rate.sv's
#   [order] [outputs] [bcd] [ioerr]
#               bench/dvd/fw_linrate_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player.hex
#               behind dvd/fw_io.sv, beside lin_rate.sv (+ secs_bcd) on the same PTS
#               stream, mounts, flushes, ticks and previews
# Prints RESULT: PASS / FAIL. --red runs mutations (firmware ones rebuilt in the pinned
# image via tools/fw_build.sh FW_DIR=...) that must each fail EXACTLY their own arms;
# they use NSEG_RED segments (default 6) to keep the run short.
#
# Needs the firmware built: tools/fw_build.sh (the committed player.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${FW_LINRATE_OUT:-$ROOT/.sim/fw_linrate}"
mkdir -p "$OUT"
ARMS="constants order outputs bcd ioerr"
NSEG="${NSEG:-10}"
NSEG_RED="${NSEG_RED:-6}"
[ -s dvd/fw/player.hex ] || { echo "run_fw_linrate: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, linrate.h for [constants] $3, segments $4
run_arms() {
    local d=$1 fw=$2 hdr=$3 ns=$4 fails=""
    mkdir -p "$d"
    python3 tools/fw_linrate_consts.py --fw "$hdr" >"$d/consts.log" 2>&1 || fails="$fails constants"
    if iverilog -g2012 -o "$d/sim" -Pfw_linrate_tb.FW_HEX=\"$fw/player.hex\" -Pfw_linrate_tb.NSEG=$ns \
            dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/lin_rate.sv dvd/secs_bcd.sv \
            bench/dvd/fw_linrate_tb.sv 2>"$d/build.log"; then
        timeout 1500 vvp -n "$d/sim" >"$d/sim.log" 2>&1
        grep -q '^fw_linrate_tb: PASS' "$d/sim.log" || {
            for a in order outputs bcd ioerr; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails order outputs bcd ioerr"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw/linrate.h "$NSEG" | tail -1)
    grep -h "segments" "$OUT/green/sim.log" | sed 's/^fw_linrate_tb: /  /'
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
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player.{elf,bin,hex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; bad=1; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; bad=1; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" "$m/fw/linrate.h" "$NSEG_RED" | tail -1)" "$want"; }

# a rejection bound changed in the firmware only: no stream hits 12001 exactly
mut_fw bound     linrate.h 's/#define LIN_BLK10_MAX  12000u/#define LIN_BLK10_MAX  12001u/' "constants"
# the EMA's weight: every refined rate drifts
mut_fw ema       linrate.h 's/+ (q >> 2)) \& 0xffffffu)/+ (q >> 1)) \& 0xffffffu)/' "order outputs bcd"
# events taken in a fixed order instead of the order they happened
mut_fw order     player.c  's/age\[i\] = now - FW_EV_STAMP(order\[i\]\[1\]);/age[i] = 0u * (now - FW_EV_STAMP(order[i][1]));/' "order outputs"
# the > 20 s discontinuity guard dropped: a PTS jump measures a bogus window
mut_fw guard     linrate.h 's/int bad = p < p0 || (p - p0) > LIN_PTS_MAX ||/int bad = p < p0 ||/' "outputs"
# positions past 24 bits not saturated: only the conversions see a position (the clock
# words), the rate's measurement windows are bounded far below 2^24
mut_fw sat24     linrate.h 's/return v > 0xffffffu ? 0xffffffu : v;/return v;/' "bcd"
# the first arm no longer converts at once: the clock waits for the next tick
mut_fw firstarm  linrate.h 's/if (ok \&\& !l->ok_d) l->req |= LIN_J_CUR | LIN_J_TOT;/(void)l->ok_d;/' "order outputs bcd"
# the preview's validity kept after the preview ends
mut_fw prev_ok   linrate.h 's/if (!in->prev_req) { l->prev_new = 0; l->prev_ok = 0; }/if (!in->prev_req) { l->prev_new = 0; }/' "outputs"
# a mount that drops nothing (the directed [order] phase starts from reset, so its own
# mount drops nothing either way)
mut_fw mount     player.c  's/case EV_MOUNT: lin_mount(\&lin); break;/case EV_MOUNT: (void)lin_mount; break;/' "outputs bcd"
# a PTS measured while lin_mode is off (both guards: the event's and the per-pass close)
mut_fw en        player.c  's/case EV_PTS:   if (in->en) lin_pts/case EV_PTS:   lin_pts/; s/if (!li.en) lin.win_open = 0;//' "outputs bcd"
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
