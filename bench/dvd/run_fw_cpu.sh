#!/usr/bin/env bash
# run_fw_cpu.sh -- the firmware-model CPU spike gate (docs/firmware_model.md phase 1).
#
# One image (dvd/fw/selftest.hex), three executions that must agree:
#   [rtl_iss]  the RTL CPU (bench/dvd/fw_cpu_tb.sv) vs tools/rv32_iss.py: every TRACE
#              word, every RAM store (the word after it) and DONE, in order
#   [rtl_host] the RTL CPU's TRACE/DONE vs the host build of the same C
#   [ackwait]  the RTL CPU with 3 wait states on every bus ack: the same T/S/D lines
#   [iss]      rv32_iss.py --selftest (its hand-assembled encodings)
#   [pgc]      dvd/fw/bench_pgc.hex on the spec-maximum PGC (tools/fw_ifo.py --specmax:
#              255 cells, 99 programs, 128 commands): RTL vs ISS vs host, and the parse
#              must finish inside PGC_BUDGET cycles (one NTSC field at 27 MHz)
#   [sys]      dvd/fw_cpu_sys.sv (the module the core instantiates: the image in the TCM's
#              power-up contents, MMIO on io_*), bench/dvd/fw_sys_tb.sv, with 2 io wait
#              states: the selftest's and the spec-max parse's T/D lines == the host's
#   [xmem]     dvd/fw/bench_pgc_x.hex: the same parse with parse_pgc/fold (and fold's
#              constants, read as data) linked into XMEM, run in fw_sys_tb through the
#              window (fw_xmem_bm.svh) at XLAT 10 and 40: T/D == the host's, and the run
#              must actually miss in XMEM (the image's code is not in the TCM); its
#              xdata_test array sits in XDATA, the CPU's writable DDR3 (dvd/fw/xdata.h)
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
PGC_HEX=dvd/fw/bench_pgc.hex
PGCX_HEX=dvd/fw/bench_pgc_x.hex PGCX_XHEX=${PGCX_XHEX:-dvd/fw/bench_pgc_x.xhex}
PGC_BUDGET=${PGC_BUDGET:-450450}      # 16.68 ms x 27 MHz
python3 tools/fw_ifo.py --specmax -o "$OUT/specmax.hex" >/dev/null || exit 2
make -s -C dvd/fw bench_pgc.host CROSS=none >/dev/null 2>&1 || gcc -DFW_HOST -O1 -std=c11 -o dvd/fw/bench_pgc.host dvd/fw/bench_pgc.c
[ -s "$HEX" ] && [ -s "$HOST" ] || { echo "run_fw_cpu: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one full run in directory $1 with sources: $2 cpu, $3 bench, $4 iss, $5 hex, $6 host trace
run_arms() {
    local d=$1 cpu=$2 tb=$3 iss=$4 hex=$5 host=$6 fails=""
    mkdir -p "$d"
    if ! iverilog -g2012 -o "$d/sim" "$cpu" "$tb" 2>"$d/build.log"; then
        echo "  build failed"; echo "rtl_iss rtl_host ackwait pgc sys"; return
    fi
    timeout 300 vvp -n "$d/sim" +HEX="$hex" +TRACE="$d/rtl.trace" >"$d/rtl.log" 2>&1
    timeout 300 vvp -n "$d/sim" +HEX="$hex" +TRACE="$d/rtl3.trace" +ACKWAIT=3 >"$d/rtl3.log" 2>&1
    python3 "$iss" "$hex" -o "$d/iss.trace" >"$d/iss.log" 2>&1
    for t in rtl rtl3 iss; do grep -vE '^M' "$d/$t.trace" > "$d/$t.ts" 2>/dev/null || : > "$d/$t.ts"; done
    grep -qE '^D 00000001$' "$d/rtl.ts" && cmp -s "$d/rtl.ts" "$d/iss.ts"  || fails="$fails rtl_iss"
    grep -E '^(T|D) ' "$d/rtl.ts" | cmp -s - "$host" && [ -s "$host" ]   || fails="$fails rtl_host"
    grep -qE '^D 00000001$' "$d/rtl3.ts" && cmp -s "$d/rtl.ts" "$d/rtl3.ts" || fails="$fails ackwait"
    python3 "$iss" --selftest >"$d/isssel.log" 2>&1 || fails="$fails iss"
    timeout 300 vvp -n "$d/sim" +HEX="$PGC_HEX" +IFO="$OUT/specmax.hex" +TRACE="$d/pgc.trace" >"$d/pgc.log" 2>&1
    python3 "$iss" "$PGC_HEX" --ifo "$OUT/specmax.bin" -o "$d/pgc_iss.trace" >/dev/null 2>&1
    dvd/fw/bench_pgc.host "$OUT/specmax.bin" > "$d/pgc_host.trace" 2>/dev/null
    local pc; pc=$(awk '/^M 1 /{a=$3} /^M 2 /{print $3-a}' "$d/pgc.trace" 2>/dev/null)
    echo "${pc:-none}" > "$d/pgc.cycles"
    local sys=${SYS_SV:-dvd/fw_cpu_sys.sv} ok=1
    iverilog -g2012 -Ibench/dvd -o "$d/sys1" -Pfw_sys_tb.FW_HEX=\"$hex\" "$cpu" "$sys" bench/dvd/fw_sys_tb.sv 2>"$d/sys_build.log" \
      && iverilog -g2012 -Ibench/dvd -o "$d/sys2" -Pfw_sys_tb.FW_HEX=\"$PGC_HEX\" "$cpu" "$sys" bench/dvd/fw_sys_tb.sv 2>>"$d/sys_build.log" || ok=0
    if [ $ok = 1 ]; then
        timeout 300 vvp -n "$d/sys1" +TRACE="$d/sys1.trace" +IOWAIT=2 >"$d/sys1.log" 2>&1
        timeout 300 vvp -n "$d/sys2" +TRACE="$d/sys2.trace" +IOWAIT=2 +IFO="$OUT/specmax.hex" >"$d/sys2.log" 2>&1
        grep -E '^(T|D)' "$d/sys1.trace" 2>/dev/null | cmp -s - "$host" && [ -s "$host" ] \
          && grep -E '^(T|D)' "$d/sys2.trace" 2>/dev/null | cmp -s - "$d/pgc_host.trace" || ok=0
    fi
    [ $ok = 1 ] || fails="$fails sys"
    local xok=1 l
    iverilog -g2012 -Ibench/dvd -o "$d/sys3" -Pfw_sys_tb.FW_HEX=\"$PGCX_HEX\" "$cpu" "$sys" bench/dvd/fw_sys_tb.sv 2>>"$d/sys_build.log" || xok=0
    for l in 10 40; do
        [ $xok = 1 ] || break
        timeout 300 vvp -n "$d/sys3" +TRACE="$d/x$l.trace" +IOWAIT=2 +IFO="$OUT/specmax.hex" \
            +XHEX="$PGCX_XHEX" +XLAT=$l >"$d/x$l.log" 2>&1
        grep -E '^(T|D)' "$d/x$l.trace" 2>/dev/null | cmp -s - "$d/pgc_host.trace" || xok=0
        grep -qE 'DONE 00000001 after [0-9]+ cycles, [1-9][0-9]* XMEM line misses' "$d/x$l.log" || xok=0
        awk '/^M 1 /{a=$3} /^M 2 /{print $3-a}' "$d/x$l.trace" > "$d/x$l.cycles" 2>/dev/null
    done
    [ $xok = 1 ] || fails="$fails xmem"
    { grep -qE '^D 00000001$' "$d/pgc.trace" \
      && cmp -s <(grep -vE '^M' "$d/pgc.trace") <(grep -vE '^M' "$d/pgc_iss.trace") \
      && cmp -s <(grep -E '^(T|D)' "$d/pgc.trace") "$d/pgc_host.trace" \
      && [ -n "$pc" ] && [ "$pc" -le "$PGC_BUDGET" ]; } || fails="$fails pgc"
    echo "${fails# }"
}

CPU=dvd/cpu/VexRiscv_Lite.v TB=bench/dvd/fw_cpu_tb.sv ISS=tools/rv32_iss.py
if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" $CPU $TB $ISS $HEX $HOST | tail -1)
    grep -h "DONE" "$OUT/green/rtl.log" | sed 's/^/  selftest: /'
    echo "  spec-max PGC parse: $(cat "$OUT/green/pgc.cycles") cycles (budget $PGC_BUDGET)"
    echo "  the same parse from XMEM: $(cat "$OUT/green/x10.cycles" 2>/dev/null) cycles at XLAT 10, $(cat "$OUT/green/x40.cycles" 2>/dev/null) at XLAT 40 ($(grep -o '[0-9]* XMEM line misses' "$OUT/green/x10.log"))"
    # code size against the 16 KiB TCM: the on-chip-first decision (firmware_model.md 4a)
    for h in dvd/fw/*.hex; do
        echo "  image $(basename "$h" .hex): $(( $(grep -c . "$h") * 4 )) bytes of 16384"
    done
    for a in rtl_iss rtl_host ackwait iss pgc sys xmem; do
        case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac
    done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi

# --red: mutation | file it edits | sed expression | arms that must fail
R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"
fail=0; rc=0; source bench/dvd/par_arms.sh       # the mutants run side by side ($JOBS)
mut() {
    local name=$1 which=$2 expr=$3 want=$4 cpu=$CPU tb=$TB iss=$ISS hex=$HEX host=$HOST
    local m="$R/$name"; mkdir -p "$m"
    case $which in
        tb)   sed "$expr" $TB   > "$m/tb.sv";    tb="$m/tb.sv" ;;
        iss)  sed "$expr" $ISS  > "$m/iss.py";   iss="$m/iss.py" ;;
        hex)  sed "$expr" $HEX  > "$m/img.hex";  hex="$m/img.hex" ;;
        host) sed "$expr" $HOST > "$m/host.tr";  host="$m/host.tr" ;;
    esac
    if cmp -s $CPU "$cpu" && cmp -s $TB "$tb" && cmp -s $ISS "$iss" && cmp -s $HEX "$hex" && cmp -s $HOST "$host"; then
        echo "  red $name: the sed matched nothing"; fail=1; return; fi
    local got; got=$(run_arms "$m/run" $cpu $tb $iss $hex $host | tail -1)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; fail=1; fi
}
# the ISS's signed divide-by-zero rule: the lockstep compare sees it (selftest.c forces
# div with b = 0 in asm); the ISS's own encodings test divu by zero, not div
par mut iss_divzero  iss  's/r = -1 if sb == 0 else/r = 0 if sb == 0 else/'         "rtl_iss"
# the bench drops byte lane 1 on stores: the RTL's memory diverges from the ISS and the host
# (not [ackwait]: that arm compares the RTL with itself, and both runs share the bad lane)
par mut tb_lane      tb   's/if (d_sel\[1\]) nw\[15:8\]  = d_mosi\[15:8\];//'   "rtl_iss rtl_host pgc"
# the image's mul table: one instruction's rd changed (word 30, inside main)
par mut hex_bitflip  hex  '30s/^\(.\)\(.......\)$/\2\1/'                          "rtl_iss rtl_host ackwait sys"
# the host's expected trace is wrong in one word
par mut host_word    host '5s/^T ......../T deadbeef/'                            "rtl_host sys"
# wait states shift the read data a beat late: only the ACKWAIT run sees it
# the parse budget: a budget of one cycle must fail only [pgc]
mut_env() { local name=$1 want=$2; local m="$R/$name"; mkdir -p "$m"
    local got; got=$(PGC_BUDGET=1 run_arms "$m/run" $CPU $TB $ISS $HEX $HOST | tail -1)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; fail=1; fi; }
par mut_env budget_1 "pgc"
# the IFO window returns the wrong word: only the parse benchmark reads it
par mut tb_ifo       tb   's/d_miso <= ifo\[d_adr\[13:0\]\];/d_miso <= ifo[d_adr[13:0] ^ 14'"'"'d1];/' "pgc"
# the subsystem's TCM drops byte lane 2 on stores: only [sys] and [xmem] run that module
mut_sys() { local name=$1 expr=$2 want=$3; local m="$R/$name"; mkdir -p "$m"
    sed "$expr" dvd/fw_cpu_sys.sv > "$m/sys.sv"
    cmp -s dvd/fw_cpu_sys.sv "$m/sys.sv" && { echo "  red $name: the sed matched nothing"; fail=1; return; }
    local got; got=$(SYS_SV="$m/sys.sv" run_arms "$m/run" $CPU $TB $ISS $HEX $HOST | tail -1)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; fail=1; fi; }
par mut_sys sys_lane2 's/if (d_sel\[2\]) tcm\[t_a\]\[2\] <= d_mosi\[23:16\];//' "sys xmem"
# the arbiter grants the instruction bus over a data access: the data bus never gets
# the RAM while a refill is pending (wrong data or a hang)
par mut_sys sys_grant 's/wire       g_d   = d_req; /wire       g_d   = d_req \& ~i_req;/' "sys xmem"
# the io port acks with the TCM's data instead of io_rdata: only the IFO reads see it
par mut_sys sys_iomux 's/assign d_miso = d_tack ? d_tdata : x_dack ? x_data : io_rdata;/assign d_miso = d_tack ? d_tdata : x_dack ? x_data : d_tdata;/' "sys xmem"
# XMEM: a refill's word from the TCM's read instead of the window
par mut_sys sys_ximux 's/assign i_miso = x_iack ? x_data : q;/assign i_miso = q;/' "xmem"
# XMEM: a data read in the window answered with the io port's word (fold's constants)
par mut_sys sys_xdmux 's/assign d_miso = d_tack ? d_tdata : x_dack ? x_data : io_rdata;/assign d_miso = d_tack ? d_tdata : io_rdata;/' "xmem"
# XMEM: the window decoded one word off
par mut_sys sys_xaddr 's/x_a <= {4'"'"'d0, i_adr\[13:0\]};/x_a <= {4'"'"'d0, i_adr[13:0]} + 18'"'"'d1;/' "xmem"
# XDATA: a store reaches the read-only image (bench_pgc.c's xdata_test reads it back)
par mut_sys sys_xro 's/~(d_we \& d_xro) \&/1'"'"'b1 \&/' "xmem"
# XDATA: byte enables lost, so a byte store writes its whole word
par mut_sys sys_xsel 's/assign x_sel  = d_sel;/assign x_sel  = 4'"'"'hF;/' "xmem"
# the XMEM image differs from the build (one word of parse_pgc)
mut_x() { local name=$1 expr=$2 want=$3; local m="$R/$name"; mkdir -p "$m"
    sed "$expr" $PGCX_XHEX > "$m/x.xhex"
    cmp -s $PGCX_XHEX "$m/x.xhex" && { echo "  red $name: the sed matched nothing"; fail=1; return; }
    local got; got=$(PGCX_XHEX="$m/x.xhex" run_arms "$m/run" $CPU $TB $ISS $HEX $HOST | tail -1)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; fail=1; fi; }
par mut_x x_word '20s/^\(.\)\(.......\)$/\2\1/' "xmem"
par mut tb_ackdata   tb   's/i_miso <= (i_adr < WORDS) ? mem\[i_adr\] : 32.hxxxxxxxx;/i_miso <= (ackwait > 0) ? mem[i_adr + 1] : mem[i_adr];/' "ackwait"
join
[ $fail = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
