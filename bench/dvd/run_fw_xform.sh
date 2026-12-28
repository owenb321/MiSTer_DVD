#!/usr/bin/env bash
# run_fw_xform.sh -- the firmware-model phase 2 gate (docs/firmware_model.md): the
# transport layer's conversions, in C on the soft CPU, against the RTL they replace.
#   [io]       bench/dvd/fw_io_tb.sv: fw_io's register map (IN, OUT + byte selects,
#              CYCLES (TIME_US retired), the W1C event latch, IO_ERR, event stamps + data, EV_OVR)
#   [host]     dvd/fw/test_xform.c: xform.h exhaustively on the host (2^18 inputs)
#   [conv] [glitch] [latency] [ioerr]
#              bench/dvd/fw_xform_tb.sv: fw_cpu_sys running dvd/fw/player.hex behind
#              fw_io, with dvd/secs_bcd.sv on the same inputs as the oracle (slot 3
#              through the chapter preview and a real dvd/seek_map.sv)
#   [wiring]   tools/check_fw_io_wiring.py: emu.sv's slots match dvd/fw/io.h (its own
#              mutations run under --red)
# Prints RESULT: PASS / FAIL. --red runs mutations (of the firmware sources, rebuilt in
# the pinned image by tools/fw_build.sh FW_DIR=..., or of the RTL) that must each fail
# EXACTLY the arms listed beside them.
#
# Needs the firmware built: tools/fw_build.sh (the committed player.hex is used as is).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh   # fw_par only: this bench is short under Icarus
OUT="${FW_XFORM_OUT:-$ROOT/.sim/fw_xform}"
mkdir -p "$OUT"
ARMS="io host conv glitch latency ioerr wiring"
[ -s dvd/fw/player.hex ] || { echo "run_fw_xform: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2 (its player.hex, xform.h, test_xform.c) and fw_io $3
run_arms() {
    local d=$1 fw=$2 io=$3 fails=""
    mkdir -p "$d"
    if iverilog -g2012 -o "$d/io" "$io" bench/dvd/fw_io_tb.sv 2>"$d/io_build.log"; then
        timeout 60 vvp -n "$d/io" >"$d/io.log" 2>&1
        grep -q '^fw_io_tb: PASS' "$d/io.log" || fails="$fails io"
    else fails="$fails io"; fi
    gcc -O1 -std=c11 -Wall -o "$d/test_xform" "$fw/test_xform.c" 2>"$d/host_build.log" \
      && timeout 60 "$d/test_xform" >"$d/host.log" 2>&1 || fails="$fails host"
    rm -f "$d/xf" "$d/xf.log"   # a failed build must not leave the last run's PASS behind
    if iverilog -g2012 -Ibench/dvd -o "$d/xf" -Pfw_xform_tb.FW_HEX=\"$fw/player.hex\" dvd/cpu/VexRiscv_Lite.v \
            dvd/fw_cpu_sys.sv "$io" dvd/secs_bcd.sv dvd/seek_map.sv bench/dvd/fw_xform_tb.sv 2>"$d/xf_build.log"; then
        timeout 600 vvp -n "$d/xf" >"$d/xf.log" 2>&1
        grep -q '^fw_xform_tb: PASS' "$d/xf.log" || {
            for a in conv glitch latency ioerr; do
                grep -q "^\[$a\] PASS" "$d/xf.log" || fails="$fails $a"
            done; }
    else fails="$fails conv glitch latency ioerr"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/fw dvd/fw_io.sv | tail -1)
    python3 tools/check_fw_io_wiring.py >"$OUT/green/wiring.log" 2>&1 || f="$f wiring"
    grep -h "worst update" "$OUT/green/xf.log" | sed 's/^fw_xform_tb: /  /'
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
# a firmware mutation: copy dvd/fw, apply a sed to one file, rebuild player.hex
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player.{elf,bin,hex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" dvd/fw_io.sv | tail -1)" "$want"; }
mut_io() { local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; sed "$expr" dvd/fw_io.sv > "$m/fw_io.sv"
    cmp -s dvd/fw_io.sv "$m/fw_io.sv" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" dvd/fw "$m/fw_io.sv" | tail -1)" "$want"; }

# the 9:59:59 clamp moved to 10:59:59: the host test sees it (the digits are made only in the
# status line's turn, bench/dvd/run_fw_hud.sh)
fw_par mut_fw clamp   xform.h    's/35999u/39599u/g'                                       "host"
# the preview's cell start read one index late: the pure function is right, the lookup is not
fw_par mut_fw slot    seek.h     's/k->secs = sk_map(cell - 1u)/k->secs = sk_map(cell)/' "conv"
# an OUT word written as two bytes: the final value is right, a reader can see it torn
fw_par mut_fw torn    player.c   's|FW_OUT(OUT_SEC3) = sk.secs;|{ volatile uint8_t *p = (volatile uint8_t *)\&FW_OUT(OUT_SEC3); p[1] = sk.secs >> 8; p[0] = sk.secs; }|' "glitch"
# a busy-wait in every pass: right values, too late
fw_par mut_fw slow    player.c   's|FW_OUT(OUT_SEC0) = lin.cur_secs;|for (volatile uint32_t w = 0; w < 1000; w++) { } FW_OUT(OUT_SEC0) = lin.cur_secs;|' "latency"
# a read one slot past the map: fw_io acks it, reads 0 and raises IO_ERR
fw_par mut_fw oob     player.c   's/for (;;) {/for (;;) { (void)FW_IN(FW_NIN);/'           "ioerr"
# fw_io drops byte lane 1 on OUT writes: the register test and the firmware both see it
fw_par mut_io io_lane 's/if (io_sel\[b\])/if (io_sel[b] \&\& b != 1)/'                                "io conv"
# the W1C clear loses a pulse that lands in its own cycle (only the register test drives events)
fw_par mut_io io_w1c  's/ev *<= (ev \& ~clr) | ev_pulse;/ev <= (ev | ev_pulse) \& ~clr;/'   "io"
# an event's stamp follows every pulse, not just the taken one: a second pulse before the
# clear overwrites the stamp the firmware is about to read
fw_par mut_io io_stamp 's/if (ev_take\[e\]) ev_stamp\[e\] <= cycles;/if (ev_pulse[e]) ev_stamp[e] <= cycles;/' "io"
# a pulse on a set bit no longer raises EV_OVR: a lost event goes unseen
fw_par mut_io io_ovr  's/| (ev_pulse \& ev \& ~clr);/;/'                                  "io"
python3 tools/check_fw_io_wiring.py --red | sed 's/^/  wiring:/' | grep -v 'RESULT' ; python3 tools/check_fw_io_wiring.py --red >/dev/null || touch "$R/wiring.bad"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
