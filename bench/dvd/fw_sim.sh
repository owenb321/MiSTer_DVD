# fw_sim.sh -- sourced by the firmware gates (run_fw_*.sh): build and run a CPU-in-the-loop
# bench under Verilator (default) or Icarus, and run --red mutants in parallel.
#
# WHY VERILATOR: these benches simulate VexRiscv executing the real player image for
# millions of cycles. Icarus took 5-10 min per run; Verilator takes seconds (fw_scrub_tb,
# 40 gestures: 3.7 s), which is what makes a module's --red run minutes instead of an hour
# (docs/firmware_model.md 8, "Simulators").
#
# WHAT VERILATOR CANNOT SEE: it is two-state. A bench's `!==` against X (a floating input,
# an X in an output) is vacuous under it. So the GREEN run also builds the bench under
# Icarus at a small size (the runner's *_X), with +xrun: the X checks are structural and
# need no length, so that run skips the bench's coverage floors (the main run owns them).
# --x-initial unique / --x-assign unique at least randomise what Verilator gives an X.
#
#   FW_SIM=verilator|iverilog   simulator for the main run (default: verilator if found)
#   FW_JOBS=N                   parallel --red mutants (default 4: memory, not cores, is
#                               the limit on a shared workstation)
#
#   fw_sim_build <dir> <top> "<NAME=VALUE ...>" <files...>   -> <dir>/sim, <dir>/build.log
#   fw_sim_run   <dir> <timeout-seconds> [plusargs...]       -> <dir>/sim.log
#                (adds +XHEX=<image>.xhex, the FW_HEX image's XMEM half, for fw_xmem_bm.svh)
#   fw_par <cmd...>              run in the background, at most FW_JOBS at once
#   fw_par_wait                  wait for all of them
#   fw_ov_xspan <lst>            the overlays' code is contiguous in XMEM

if [ -z "${FW_SIM:-}" ]; then
    if command -v verilator >/dev/null 2>&1; then FW_SIM=verilator; else FW_SIM=iverilog; fi
fi
FW_JOBS="${FW_JOBS:-4}"

fw_sim_build() {
    local d=$1 top=$2 params=$3 sim=${FW_SIM_FORCE:-$FW_SIM}; shift 3
    mkdir -p "$d"; rm -rf "$d/obj" "$d/sim" "$d/xhex"
    local p args=()
    for p in $params; do case $p in FW_HEX=*)
        p=${p#FW_HEX=}; p=${p//\\/}; p=${p//\"/}; p=${p%.hex}.xhex
        [ -s "$p" ] && echo "$p" >"$d/xhex";; esac; done
    if [ "$sim" = verilator ]; then
        for p in $params; do args+=("-G${p}"); done
        verilator --binary --timing -j 2 -Wno-fatal -Wno-lint -Wno-style -Wno-UNOPTPUBLIC \
            --x-initial unique --x-assign unique -Ibench/dvd --top-module "$top" \
            "${args[@]}" -Mdir "$d/obj" "$@" >"$d/build.log" 2>&1 || return 1
        [ -x "$d/obj/V$top" ] || return 1
        printf '#!/bin/sh\nexec "%s" +verilator+rand+reset+2 "$@"\n' "$(cd "$d" && pwd)/obj/V$top" >"$d/sim"
        chmod +x "$d/sim"
    else
        for p in $params; do args+=("-P${top}.${p}"); done
        iverilog -g2012 -Ibench/dvd -o "$d/sim.vvp" "${args[@]}" "$@" 2>"$d/build.log" || return 1
        printf '#!/bin/sh\nexec vvp -n "%s" "$@"\n' "$(cd "$d" && pwd)/sim.vvp" >"$d/sim"
        chmod +x "$d/sim"
    fi
}

fw_sim_run() { local d=$1 t=$2 x=(); shift 2
    [ -s "$d/xhex" ] && x=("+XHEX=$(cat "$d/xhex")")
    timeout "$t" "$d/sim" "${x[@]}" "$@" >"$d/sim.log" 2>&1; }

# the overlays' code (ov_*, hud_*: link.ld .xtext.ov) is in the XMEM window and contiguous, so a
# turn's lines never alias each other in the I-cache. $1 = lst; silent when it is absent (no
# toolchain here). The string tables are data and live elsewhere.
fw_ov_xspan() {
    [ -s "$1" ] || return 0
    python3 - "$1" <<'P'
import re, sys
f = sorted((int(m[1], 16), m[2]) for m in (re.match(r'^([0-9a-f]{8}) <(\S+)>:', l) for l in open(sys.argv[1])) if m)
ov = [i for i, (a, n) in enumerate(f) if re.match(r'(ov|hud)_', n) and not re.match(r'(hud_(lbl|asp|ab|ch|evt|lv[tm])|ov_turn)$', n)
      and a >= 0x40000000]
bad = [n for a, n in f if re.match(r'(ov|hud)_(?!(trk|unwanted|fill|wanted)\b)', n) and a < 0x40000000]
sys.exit(0 if len(ov) >= 20 and not bad and ov[-1] - ov[0] == len(ov) - 1 else 1)
P
}

fw_par() {
    while [ "$(jobs -rp | wc -l)" -ge "$FW_JOBS" ]; do wait -n; done
    "$@" &
}
fw_par_wait() { wait; }
