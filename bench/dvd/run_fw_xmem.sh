#!/usr/bin/env bash
# run_fw_xmem.sh -- dvd/fw_xmem.sv (the firmware's code in DDR3; docs/firmware_model.md 4c),
# through dvd/ram2_arb.sv beside DTS-like traffic.
#   [copy] [sum] [scrub] [read] [xdata] [dts] [cmd]: bench/dvd/fw_xmem_tb.sv, in six modes:
#   0 normal, 1 host all zeros (init file dropped), 2 reset mid-copy, 3 reset mid-scrub,
#   4 one image byte corrupt, 5 core resets during line fills and stalled commands.
#   Then modes 0 2 3 again with the real hosts, spu_decode's spubuf and bitmap (-DSPU_HOST),
#   and mode 0 at the core's sizes (-DFULL: 80 KB, the second host's 114,688 entries).
# Prints RESULT: PASS / FAIL. --red runs RTL mutations that must each fail EXACTLY their arms
# (the union over the modes a mutant runs in). XDATA reads share the image's line buffer, so a
# fault in the line or the copy fails [xdata] with [read].
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="${FW_XMEM_OUT:-$ROOT/.sim/fw_xmem}"
mkdir -p "$OUT"
ARMS="copy sum scrub read xdata dts cmd"
run_arms() {  # dir xmem_rtl arb_rtl modes... (a mode "s<n>" runs n with the real host, "f<n>" at full size)
    local d=$1 rtl=$2 arb=$3; shift 3; local fails="" m
    mkdir -p "$d"
    iverilog -g2012 -o "$d/sim.vvp" "$arb" "$rtl" bench/dvd/fw_xmem_tb.sv 2>"$d/build.log" || { echo "$ARMS"; return; }
    case " $* " in *" s"*)
        iverilog -g2012 -DSPU_HOST -o "$d/spu.vvp" "$arb" "$rtl" "${SPU_RTL:-dvd/spu_decode.sv}" bench/dvd/fw_xmem_tb.sv \
            2>>"$d/build.log" || { echo "$ARMS"; return; };; esac
    case " $* " in *" f"*)
        iverilog -g2012 -DSPU_HOST -DFULL -o "$d/full.vvp" "$arb" "$rtl" "${SPU_RTL:-dvd/spu_decode.sv}" bench/dvd/fw_xmem_tb.sv \
            2>>"$d/build.log" || { echo "$ARMS"; return; };; esac
    for m in "$@"; do
        local v="$d/sim.vvp" n=$m
        case $m in s*) v="$d/spu.vvp"; n=${m#s};; f*) v="$d/full.vvp"; n=${m#f};; esac
        timeout 900 vvp -n "$v" +MODE=$n >"$d/sim$m.log" 2>&1
        grep -q '^fw_xmem_tb: PASS' "$d/sim$m.log" || {
            for a in $ARMS; do grep -q "^\[$a\] PASS" "$d/sim$m.log" || fails="$fails $a"; done; }
    done
    local u=""; for a in $ARMS; do case " $fails " in *" $a "*) u="$u $a";; esac; done
    echo "${u# }"
}
if [ "${1:-}" != "--red" ]; then
    f=$(run_arms "$OUT/green" dvd/fw_xmem.sv dvd/ram2_arb.sv 0 1 2 3 4 5 s0 s2 s3 f0)
    for m in 0 1 2 3 4 5 s0 s2 s3 f0; do grep -h "^fw_xmem_tb: mode\|invalid" "$OUT/green/sim$m.log" | sed 's/^/  /'; done
    for a in $ARMS; do case " $f " in *" $a "*) echo "[$a] FAIL";; *) echo "[$a] PASS";; esac; done
    [ -z "$f" ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
fi
R="$OUT/red"; rm -rf "$R"; mkdir -p "$R"; bad=0
mut() { local name=$1 expr=$2 want=$3 modes=$4 f=${5:-dvd/fw_xmem.sv} m="$R/$1"
    mkdir -p "$m"; sed "$expr" "$f" >"$m/$(basename "$f")"
    cmp -s "$f" "$m/$(basename "$f")" && { echo "  red $name: sed matched nothing"; bad=1; return; }
    local x=dvd/fw_xmem.sv a=dvd/ram2_arb.sv s=dvd/spu_decode.sv
    case $f in *fw_xmem*) x="$m/fw_xmem.sv";; *ram2_arb*) a="$m/ram2_arb.sv";; *) s="$m/spu_decode.sv";; esac
    local got; got=$(SPU_RTL="$s" run_arms "$m" "$x" "$a" $modes)
    if [ "$got" = "$want" ]; then echo "  red $name: fails [$got] as expected"
    else echo "  red $name: FAILS [$got], expected [$want]"; bad=1; fi; }
# one edge of host latency assumed (the first build's bug): every byte shifted by one
mut lat1    's/h_raddr <= two ? e2 : i; ph <= 2'"'"'d1;/h_raddr <= two ? e2 : i; ph <= 2'"'"'d2;/' "copy sum read xdata" "0"
# the sum taken big-endian
mut endian  's/s <= s + {hb, w32\[31:8\]};/s <= s + {w32[31:8], hb};/' "sum" "0"
# xok without the check: a dropped init file (all zeros) passes
mut magic   's/xok <= (s == SUM_MAGIC);/xok <= 1'"'"'b1;/' "sum" "1 4"
# no scrub: firmware bytes left where spu_decode can read them
mut noscrub 's/h_we <= i < HBYTES;/h_we <= 1'"'"'b0;/' "scrub" "0"
# the second host left holding firmware in the bitmap
mut noscrb2 's/h_we2 <= i < H2ENT;/h_we2 <= 1'"'"'b0;/' "scrub" "0 s0"
# its four entries gathered high bits first
mut order2  's/p2 <= {h_q2, p2\[5:2\]};/p2 <= {p2[3:0], h_q2};/' "copy sum read xdata" "0"
# the real bitmap's write port left with the decoder
mut bmpwe   's/if (h_own ? h_we2 : bmp_we) bmp/if (bmp_we) bmp/' "scrub" "s0" dvd/spu_decode.sv
# the CPU let out of reset before the copy
mut hold    's/assign cpu_hold = ~copied;/assign cpu_hold = 1'"'"'b0;/' "scrub" "0"
# (no mutant for "a CPU read served before the copy": the port lives inside the copied
# branch, so it cannot be cut out by one edit; the early read in mode 0 still scores it)
# a beat written one slot off
mut beat    's/ddr_addr  <= DDR_BASE + {15'"'"'d0, beat};/ddr_addr  <= DDR_BASE + {15'"'"'d0, beat + 14'"'"'d1};/' "copy read xdata" "0"
# a beat's high word filed as its low word
mut fillw   's/line\[{fbeat, 1'"'"'b1}\] <= ddr_rdata\[63:32\];/line[{fbeat, 1'"'"'b1}] <= ddr_rdata[31:0];/' "read xdata" "0"
# a hit on the tag alone, before the word has arrived
mut nohave  's/wire        hit   = tvalid \&\& tag == c_tag \&\& have\[c_w\];/wire        hit   = tvalid \&\& tag == c_tag;/' "read xdata" "0"
# a store that leaves the buffered line as it was: the next read is stale
mut xdstale 's/if (tag == c_tag) tvalid <= 1'"'"'b0;/;/' "xdata" "0"
# every store a whole beat
mut xdlane  's/ddr_be    <= c_addr\[2\] ? {c_sel, 4'"'"'d0} : {4'"'"'d0, c_sel};/ddr_be    <= 8'"'"'hFF;/' "xdata" "0"
# a store acked before the port can take it (the command it replaces is lost)
mut xdbusy  's/^                if (cmd_free) begin$/                if (1'"'"'b1) begin/' "xdata cmd" "0"
# the window one line short of its top bits: XDATA aliases onto the image
mut xdalias 's/ddr_addr  <= DDR_BASE + {12'"'"'d0, c_addr\[19:3\]};/ddr_addr  <= DDR_BASE + {18'"'"'d0, c_addr[13:3]};/' "read xdata" "0"
# the flags given a reset term (D4 rule 1): a reset mid-scrub copies the half-zeroed host
mut rstflag 's/i <= 17'"'"'d0; ph <= 2'"'"'d0;/i <= 17'"'"'d0; ph <= 2'"'"'d0; copied <= 1'"'"'b0; scrubbed <= 1'"'"'b0;/' "copy sum read xdata" "3"
# the line fill dropped by a core reset: the fill's late beats land in the next line
mut fillrst 's/i <= 17'"'"'d0; ph <= 2'"'"'d0; nb <= 3'"'"'d0;/fill <= 1'"'"'b0; tvalid <= 1'"'"'b0; i <= 17'"'"'d0; ph <= 2'"'"'d0; nb <= 3'"'"'d0;/' "read" "5"
# the command withdrawn by a core reset (a read the slave never saw: the fill waits forever)
mut cmdrst  's/i <= 17'"'"'d0; ph <= 2'"'"'d0; nb <= 3'"'"'d0;/ddr_read <= 1'"'"'b0; ddr_write <= 1'"'"'b0; i <= 17'"'"'d0; ph <= 2'"'"'d0; nb <= 3'"'"'d0;/' "read xdata cmd" "5"
# the arbiter's owner FIFO given a reset term: accepted reads lose their owner
mut arbfifo 's/if (acc \&\& ddr_read \&\& !full) begin own/if (!rst_n) begin wp <= 0; rp <= 0; end else if (acc \&\& ddr_read \&\& !full) begin own/' "read xdata" "5" dvd/ram2_arb.sv
# the real host's write port left with the decoder (the scrub writes nothing)
mut spuwe   's/if (h_own ? h_we : spu_we) spubuf/if (spu_we) spubuf/' "scrub" "s0" dvd/spu_decode.sv
# the second host's address one bit short: right in a small image, wrong at 80 KB
mut wide2   's/h_raddr <= two ? e2 : i;/h_raddr <= two ? {1'"'"'b0, e2[15:0]} : i;/' "copy sum read xdata" "0 f0"
mut widew   's/, h_waddr} : bmp_waddr/, 1'"'"'b0, h_waddr[15:0]} : bmp_waddr/' "scrub" "s0 f0" dvd/spu_decode.sv
# the decoder not held while the copier owns spubuf
mut spuhold 's/wire fsm_rst_n = rst_n \& ~h_own;/wire fsm_rst_n = rst_n;/' "scrub" "s0" dvd/spu_decode.sv
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
