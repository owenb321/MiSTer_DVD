#!/usr/bin/env bash
# run_fw_cpu.sh -- the firmware-model CPU spike gate (docs/firmware_model.md phase 1).
#
# One image (dvd/fw/selftest.hex), three executions that must agree:
#   [rtl_iss]  the RTL CPU (bench/dvd/fw_cpu_tb.sv) vs tools/rv32_iss.py: every TRACE
#              word, every RAM store (the word after it) and DONE, in order
#   [rtl_host] the RTL CPU's TRACE/DONE vs the host build of the same C
#   [ackwait]  the RTL CPU with 3 wait states on every bus ack: the same T/S/D lines
#   [iss]      rv32_iss.py --selftest (its hand-assembled encodings)
# Prints RESULT: PASS / FAIL. --red runs mutations that must each fail EXACTLY the
# arms listed beside them (and pass the rest).
#
# Needs the firmware built: tools/fw_build.sh (the committed .hex is used as is).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${FW_CPU_OUT:-$ROOT/.sim/fw_cpu}"
mkdir -p "$OUT"
HEX=dvd/fw/selftest.hex
HOST=dvd/fw/selftest.host.trace
[ -s "$HEX" ] && [ -s "$HOST" ] || { echo "run_fw_cpu: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one full run in directory $1 with sources: $2 cpu, $3 bench, $4 iss, $5 hex, $6 host trace
run_arms() {
    local d=$1 cpu=$2 tb=$3 iss=$4 hex=$5 host=$6 fails=""
    mkdir -p "$d"
    if ! iverilog -g2012 -o "$d/sim" "$cpu" "$tb" 2>"$d/build.log"; then
        echo "  build failed"; echo "rtl_iss rtl_host ackwait"; return
    fi
    timeout 300 vvp -n "$d/sim" +HEX="$hex" +TRACE="$d/rtl.trace" >"$d/rtl.log" 2>&1
    timeout 300 vvp -n "$d/sim" +HEX="$hex" +TRACE="$d/rtl3.trace" +ACKWAIT=3 >"$d/rtl3.log" 2>&1
    python3 "$iss" "$hex" -o "$d/iss.trace" >"$d/iss.log" 2>&1
    for t in rtl rtl3 iss; do grep -vE '^M' "$d/$t.trace" > "$d/$t.ts" 2>/dev/null || : > "$d/$t.ts"; done
    grep -qE '^D 00000001$' "$d/rtl.ts" && cmp -s "$d/rtl.ts" "$d/iss.ts"  || fails="$fails rtl_iss"
    grep -E '^(T|D) ' "$d/rtl.ts" | cmp -s - "$host" && [ -s "$host" ]   || fails="$fails rtl_host"
    grep -qE '^D 00000001$' "$d/rtl3.ts" && cmp -s "$d/rtl.ts" "$d/rtl3.ts" || fails="$fails ackwait"
    python3 "$iss" --selftest >"$d/isssel.log" 2>&1 || fails="$fails iss"
    echo "${fails# }"
}

CPU=dvd/cpu/VexRiscv_Lite.v TB=bench/dvd/fw_cpu_tb.sv ISS=tools/rv32_iss.py
if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" $CPU $TB $ISS $HEX $HOST | tail -1)
    grep -h "MARK\|DONE" "$OUT/green/rtl.log" | sed 's/^/  /'
    for a in rtl_iss rtl_host ackwait iss; do
        case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac
    done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

# --red: mutation | file it edits | sed expression | arms that must fail
R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
bad=0
mut() {
    local name=$1 which=$2 expr=$3 want=$4 cpu=$CPU tb=$TB iss=$ISS hex=$HEX host=$HOST
    local m="$R/$name"; mkdir -p "$m"
    case $which in
        tb)   sed "$expr" $TB   > "$m/tb.sv";    tb="$m/tb.sv" ;;
        iss)  sed "$expr" $ISS  > "$m/iss.py";   iss="$m/iss.py" ;;
        hex)  sed "$expr" $HEX  > "$m/img.hex";  hex="$m/img.hex" ;;
        host) sed "$expr" $HOST > "$m/host.tr";  host="$m/host.tr" ;;
    esac
    local got; got=$(run_arms "$m/run" $cpu $tb $iss $hex $host | tail -1)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; bad=1; fi
}
# the ISS's signed divide-by-zero rule: the lockstep compare sees it (selftest.c forces
# div with b = 0 in asm); the ISS's own encodings test divu by zero, not div
mut iss_divzero  iss  's/r = -1 if sb == 0 else/r = 0 if sb == 0 else/'         "rtl_iss"
# the bench drops byte lane 1 on stores: the RTL's memory diverges from the ISS and the host
# (not [ackwait]: that arm compares the RTL with itself, and both runs share the bad lane)
mut tb_lane      tb   's/if (d_sel\[1\]) nw\[15:8\]  = d_mosi\[15:8\];//'   "rtl_iss rtl_host"
# the image's mul table: one instruction's rd changed (word 30, inside main)
mut hex_bitflip  hex  '30s/^\(.\)\(.......\)$/\2\1/'                          "rtl_iss rtl_host ackwait"
# the host's expected trace is wrong in one word
mut host_word    host '5s/^T ......../T deadbeef/'                            "rtl_host"
# wait states shift the read data a beat late: only the ACKWAIT run sees it
mut tb_ackdata   tb   's/i_miso <= (i_adr < WORDS) ? mem\[i_adr\] : 32.hxxxxxxxx;/i_miso <= (ackwait > 0) ? mem[i_adr + 1] : mem[i_adr];/' "ackwait"
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
