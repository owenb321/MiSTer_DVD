#!/usr/bin/env bash
# run_item.sh -- a VCD's play items in the reader (docs/firmware_model.md 4s): exact first
# and last sector, the park, and what a user's seek does to one. bench/dvd/iso_reader_item_tb.sv
# has the arms. --red: one mutant per claim, each failing exactly the arms beside it.
# Usage: bench/dvd/run_item.sh [--red]
set -u
cd "$(dirname "$0")/../.."
OUT=".sim/item"; mkdir -p "$OUT"; fail=0; rc=0
source bench/dvd/par_arms.sh
RD=dvd/dvd_iso_reader.sv; ARMS="mount itema itemb back cut seek wins clear"
build() { iverilog -g2012 -o "$OUT/$1" "$2" bench/dvd/iso_reader_item_tb.sv -y dvd -Y .sv 2>"$OUT/$1.build" ||
          { echo "  FAIL $1 (build)"; head -5 "$OUT/$1.build"; return 1; }; }
arm() { local l="$OUT/$1.$2$3.log"; timeout 300 vvp -n "$OUT/$1" +ARM=$2 +OFS=$3 ${4:-} > "$l" 2>&1
        grep -q '^ISO_READER_ITEM_TB: PASS' "$l"; }
green() { if arm green $1 $2; then echo "  PASS $1 +$2"; else echo "  FAIL $1 +$2"; grep FAIL "$OUT/green.$1$2.log" | head -4; fail=1; fi; }
red() { # name, arms that must fail, sed [, header bytes]
    local n=$1 want=$2 got="" a m="$OUT/$1.sv"
    sed "$3" $RD > "$m"; cmp -s $RD "$m" && { echo "  FAIL $n: the sed matched nothing"; fail=1; return; }
    build $n "$m" || { fail=1; return; }
    for a in $ARMS; do ( arm $n $a ${4:-0} +FEW=5 && : > "$OUT/$n.$a.ok" ) & done; wait
    for a in $ARMS; do [ -f "$OUT/$n.$a.ok" ] || got="$got $a"; rm -f "$OUT/$n.$a.ok"; done
    if [ "${got# }" = "$want" ]; then echo "  ok   $n -> fails [$want]"
    else echo "  FAIL $n: failed [${got# }], expected [$want]"; fail=1; fi; }
build green $RD || exit 1
for a in $ARMS; do par green $a 0; par green $a 44; done
dmx() { # name, demux source, tags that must fail ("" = pass)
    local l="$OUT/$1.dlog" got
    iverilog -g2012 -o "$OUT/$1.dmx" "$2" bench/dvd/ps_demux_item_tb.sv || { echo "  FAIL $1 (build)"; fail=1; return; }
    timeout 60 vvp -n "$OUT/$1.dmx" > "$l" 2>&1
    got=$(grep -oE '^FAIL: \[[a-z]+\]' "$l" | grep -oE '[a-z]+' | sort -u | tr '\n' ' ')
    [ -z "$3" ] && { grep -q '^PS_DEMUX_ITEM_TB: PASS' "$l" && echo "  PASS demux" || { echo "  FAIL demux"; head -5 "$l"; fail=1; }; return; }
    if [ "${got% }" = "$3" ]; then echo "  ok   $1 -> fails [$3]"; else echo "  FAIL $1: failed [${got% }], expected [$3]"; fail=1; fi; }
par dmx demux dvd/ps_demux.sv ""; join
if [ "${1:-}" = "--red" ]; then
    echo "== RED =="
    dred() { sed "$3" dvd/ps_demux.sv > "$OUT/$1.sv"; cmp -s dvd/ps_demux.sv "$OUT/$1.sv" && { echo "  FAIL $1: the sed matched nothing"; fail=1; return; }
             dmx $1 "$OUT/$1.sv" "$2"; }
    dred D1_only_e0  "again dry sid" "s/in_byte\[1:0\] == vid_sid/in_byte[1:0] == 2'd0/"
    dred D2_all_e    "sid" "s/in_byte\[1:0\] == vid_sid/1'b1/"
    dred D3_no_wait  "dry" "s/wire         it_go = .*$/wire it_go = it_end \&\& !it_done \&\& !in_valid;/"
    dred D4_repeats  "again end" "s/it_done <= 1'b1;/;/"
    dred D5_no_code  "end" "s/8'hB7 : 8'h00/8'h00 : 8'h00/"
    dred D6_always   "none" "s/if (!rst_n || !it_end) begin/if (!rst_n) begin/; s/it_go = it_end \&\& /it_go = /"
    JOBS=${RJOBS:-3}
    # the next sector's head, which shares the item's last block, is let through
    par red M1_no_gate "itema itemb back cut seek wins clear" 's/ \&\& !blk_last;/;/'
    # the end is not looked at: the stream runs on
    par red M2_no_end "itema itemb back cut seek wins clear" 's/if (raw_mode \&\& blk_last) begin/if (1'"'"'b0) begin/'
    # an item starts by the user's approximate sum
    par red M3_approx "itema itemb back cut clear" 's/raw_pos      <= it_l ? it_pos     : ls_pos;/raw_pos <= ls_pos;/'
    # the user's seek does not outrank an item just asked for
    par red M4_item_wins "seek wins" 's/^\( *\)it_l         <= 1.b0;          \/\/ the user.s seek outranks.*$//'
    # it_l stays up after the item has started
    par red M5_sticky_l "seek wins" 's/it_start_o   <= it_l \& ~seg_go;/it_start_o   <= it_l; it_stk <= it_stk | it_l;/; s/^reg         it_l; .*$/reg it_l; reg it_stk = 0;/; s/strm_blk     <= it_l ?/strm_blk     <= (it_l | it_stk) ?/'
    # a user's seek in a RIFF/CDXA file forgets its header (the bug this bench found)
    par red M7_riff "seek wins" 's/raw_riff <= |rw_wdata\[11:0\];//' 44
    # a mount's end does not show as parked
    par red M6_no_park "mount itema itemb back cut seek wins clear" 's/^assign it_end_o  .*$/assign it_end_o = 1'"'"'b0;/'
    join
fi
[ $fail -eq 0 ] && { echo "run_item: ALL PASS"; exit 0; } || { echo "run_item: FAILURES"; exit 1; }
