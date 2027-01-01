#!/usr/bin/env bash
# run_fw_hli.sh -- the menus' buttons as player firmware (dvd/fw/hli.h behind dvd/nav_pci.sv)
# against the RTL that decided them (bench/dvd/ref/nav_pci_hw.sv); docs/firmware_model.md 4n.
#   [event] [state] [early] [reset] [ovr]
#               bench/dvd/fw_hli_tb.sv, hli.h compiled natively on the window: $SEEDS seeds
#               (default 3) of $NSTEP random steps (default 3000)
#   [cpu]       the same bench with the real image on the real CPU behind fw_io, as emu.sv
#               wires it, at the board's timing: every arm above, plus no io_err and every
#               main-loop pass inside the budget (fw_pass.svh)
#   [xrun]      the CPU build under Icarus, a few steps: the X checks Verilator cannot make
#   [wire]      tools/check_fw_reader_wiring.py: emu.sv's window, hli.h's map against nav_pci's
# Prints RESULT: PASS / FAIL. --red: every mutation must fail exactly its own arms.
# The authored-window suites (run_hli_window, run_link_button, run_cmd_hold, run_still_off,
# run_kbd) run the same C through bench/dvd/hli_sim.sh.
#
# Needs the firmware built: tools/fw_build.sh (the committed player_b1000.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${FW_HLI_OUT:-$ROOT/.sim/fw_hli}"; mkdir -p "$OUT"
. bench/dvd/par_arms.sh
SEEDS=${SEEDS:-3}; NSTEP=${NSTEP:-3000}; NSTEP_CPU=${NSTEP_CPU:-1000}; NSTEP_RED=${NSTEP_RED:-2500}
ARMS="event state early reset ovr"
RTL="bench/dvd/ref/nav_pci_hw.sv bench/dvd/fw_hli_tb.sv"
CPU="dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv"
fail=0; rc=0
[ -s dvd/fw/player_b1000.hex ] || { echo "run_fw_hli: build the firmware first (tools/fw_build.sh)"; exit 2; }

# native <dir> <hli.h> <nav_pci.sv> <steps> -> <dir>/obj; then sim <dir> <seed> -> failed arms
native() {
    mkdir -p "$1"
    verilator --binary --timing -j 2 -Wno-fatal -Wno-lint -Wno-style --x-initial unique --x-assign unique \
        -CFLAGS "-DHLI_H='\"$2\"' -DHLI_FALLBACK=270000u -DHLI_FLASH=160000u" -GNSTEP="$4" \
        --top-module fw_hli_tb -Mdir "$1/obj" "$3" $RTL "$ROOT/tools/hli_host.c" >"$1/build.log" 2>&1
}
arms_of() {     # the arms a log does not report PASS
    local f=""; for a in $ARMS; do grep -q "^\[$a\] PASS" "$1" || f="$f $a"; done
    # a bench that stopped itself (coverage) is not a pass of anything
    grep -q "bench invalid" "$1" && f="$f invalid"
    echo "${f# }"
}
green_native() {
    local s=$1 d="$OUT/n$1" f
    timeout 900 "$OUT/native/obj/Vfw_hli_tb" +verilator+rand+reset+2 +SEED="$s" >"$OUT/n$s.log" 2>&1
    f=$(arms_of "$OUT/n$s.log")
    if [ -z "$f" ] && grep -q "^fw_hli_tb: PASS" "$OUT/n$s.log"; then
        echo "  ok   seed $s: $(grep -h "dark" "$OUT/n$s.log" | sed 's/fw_hli_tb: //')"
    else echo "  FAIL seed $s: [$f]"; grep -h ": \[" "$OUT/n$s.log" | head -4; fail=1; fi
}
cpu() {         # <label> <simulator> <steps> <plusargs>
    local d="$OUT/$1" a f=""
    if FW_SIM_FORCE=$2 fw_sim_build "$d" fw_hli_tb "FW_HEX=\"dvd/fw/player_b1000.hex\" NSTEP=$3" \
            $( [ "$2" = verilator ] && echo +define+HLI_CPU || echo -DHLI_CPU ) $CPU dvd/nav_pci.sv $RTL; then
        fw_sim_run "$d" 1200 $4
        for a in $ARMS ioerr pass; do grep -q "^\[$a\] PASS" "$d/sim.log" || f="$f $a"; done
        grep -q "^fw_hli_tb: PASS" "$d/sim.log" || f="$f end"
    else f=" build"; tail -3 "$d/build.log"; fi
    if [ -z "$f" ]; then echo "[$1] PASS ($(grep -h '^\[pass\]' "$d/sim.log" | sed 's/.*(//; s/)//'), $(grep -ho 'worst event latency [0-9]*' "$d/sim.log"))"
    else echo "[$1] FAIL:$f"; grep -h ": \[\|^\[pass\] cyc" "$d/sim.log" | head -4; fail=1; fi
}

if [ "${1:-}" != "--red" ]; then
    native "$OUT/native" "$ROOT/dvd/fw/hli.h" dvd/nav_pci.sv "$NSTEP" || { echo "  FAIL native build"; tail -5 "$OUT/native/build.log"; exit 1; }
    par cpu cpu "$FW_SIM" "$NSTEP_CPU" ""
    par cpu xrun iverilog 25 +xrun
    for ((s = 1; s <= SEEDS; s++)); do par green_native "$s"; done
    join
    if python3 tools/check_fw_reader_wiring.py >"$OUT/wire.log" 2>&1; then echo "[wire] PASS"
    else echo "[wire] FAIL"; cat "$OUT/wire.log"; fail=1; fi
    # hli_ovr's power-up value: simulation honours it wherever it is written, Quartus does not
    if python3 tools/check_port_init.py >"$OUT/init.log" 2>&1 && python3 tools/check_port_init.py --red >>"$OUT/init.log" 2>&1
    then echo "[init] PASS"; else echo "[init] FAIL"; cat "$OUT/init.log"; fail=1; fi
    [ $fail = 0 ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

R="$OUT/red"
red() {         # <name> <fw|rtl> <perl expr> <arms that must fail>
    local d="$R/$1" h="$ROOT/dvd/fw/hli.h" v=dvd/nav_pci.sv got
    mkdir -p "$d"
    if [ "$2" = fw ]; then perl -0pe "$3" "$h" >"$d/hli.h"; cmp -s "$h" "$d/hli.h" && { echo "  FAIL $1: matched nothing"; fail=1; return; }; h="$d/hli.h"
    else perl -0pe "$3" "$v" >"$d/nav_pci.sv"; cmp -s "$v" "$d/nav_pci.sv" && { echo "  FAIL $1: matched nothing"; fail=1; return; }; v="$d/nav_pci.sv"; fi
    native "$d" "$h" "$v" "$NSTEP_RED" || { echo "  FAIL $1: no build"; tail -3 "$d/build.log"; fail=1; return; }
    # the arms any of three seeds fails: one stream alone may miss a rare case, or a symptom of it
    local s a all=""
    for s in 1 2 3; do
        timeout 900 "$d/obj/Vfw_hli_tb" +verilator+rand+reset+2 +SEED=$s >"$d/sim$s.log" 2>&1
        all="$all $(arms_of "$d/sim$s.log") "
    done
    got=""; for a in $ARMS invalid; do case "$all" in *" $a "*) got="$got $a";; esac; done; got=${got# }
    if [ "$got" = "$4" ]; then echo "  red $1: fails [$got] as expected"
    else echo "  red $1: FAILS [$got], expected [$4]"; fail=1; fi
}
. bench/dvd/fw_hli_red.sh
join
[ $fail = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
