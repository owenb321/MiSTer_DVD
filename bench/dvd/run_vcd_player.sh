#!/usr/bin/env bash
# run_vcd_player.sh -- a VCD with menus, played end to end in simulation: the reader, the track
# table and the player firmware on its CPU (bench/dvd/vcd_player_tb.sv), over the small disc and
# keys of `tools/vcd_model.py demo`, held against that model: every item's first and last
# sector, byte count, video stream and menu flag, every number the popup shows, and whose track
# table is in force after the Main's has come too.
# A second disc, an SVCD whose rate changes, checks its clock, D-pad jumps and scrubs against SEARCH.DAT.
# The menu engine's rules have their own gate, run_vcd_fw.sh; this one is the wires.
# --red: mutants of the firmware and the RTL, each failing exactly the checks beside it.
# Needs the firmware built (tools/fw_build.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="$ROOT/.sim/vcd_player"; rm -rf "$OUT"; mkdir -p "$OUT"; fail=0
python3 tools/vcd_model.py demo "$OUT/disc" || exit 1
python3 tools/vcd_model.py clockdisc "$OUT/clock" || exit 1
one() { # dir fwdir rdr.sv store.sv [clock]
    local disc=$OUT/disc chk=check arg=
    [ "${5:-}" = clock ] && { disc=$OUT/clock; chk=clockcheck; arg=+CLOCK; }
    mkdir -p "$1"
    fw_sim_build "$1" vcd_player_tb "FW_HEX=\"$2/player_ov.hex\"" dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv \
        dvd/fw_io.sv "$3" "$4" bench/dvd/vcd_player_tb.sv -y dvd || { echo "[build]" >"$1/verdict"; return; }
    fw_sim_run "$1" 300 +DISC="$disc/disc.bin" +KEYS="$disc/script.txt" +LOG="$1/log" $arg
    if grep -q '^end' "$1/log" 2>/dev/null; then python3 tools/vcd_model.py $chk "$disc" "$1/log" >"$1/verdict"
    else { echo "[stall]"; tail -2 "$1/sim.log"; } >"$1/verdict"; fi; }
RD=dvd/dvd_iso_reader.sv; ST=dvd/toc_store.sv
fw_par one "$OUT/green" dvd/fw $RD $ST
fw_par one "$OUT/greenc" dvd/fw $RD $ST clock
red() { # name, checks that must fail, firmware file or rd/st, sed [, clock]
    local m="$OUT/$1" fw=dvd/fw rd=$RD st=$ST; mkdir -p "$m"; echo "$2" >"$m/want"
    case $3 in
        rd) sed -e "$4" $RD >"$m/rd.sv"; rd=$m/rd.sv; cmp -s $RD "$rd" && { echo "[nomatch]" >"$m/verdict"; return; };;
        st) sed -e "$4" $ST >"$m/st.sv"; st=$m/st.sv; cmp -s $ST "$st" && { echo "[nomatch]" >"$m/verdict"; return; };;
        *)  cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.*; fw=$m/fw; sed -i -e "$4" "$fw/$3"
            cmp -s "dvd/fw/$3" "$fw/$3" && { echo "[nomatch]" >"$m/verdict"; return; }
            FW_DIR="$fw" tools/fw_build.sh player_ov.hex >"$m/fw.log" 2>&1 || { echo "[fwbuild]" >"$m/verdict"; return; };;
    esac
    one "$m" "$fw" "$rd" "$st" "${5:-}"; }
if [ "${1:-}" = "--red" ]; then
    fw_par red P1_end_early  "bytes last"       rd_vcd.h 's/vc_msf(b + 48);/vc_msf(b + 48); vc.nsec -= 1u;/'
    # a wrong start finds no header, so the item's length and the keys' answers go with it
    fw_par red P2_pos        "bytes count first last popup sid" pbc.h    's/RD_W(W_IT_POS) = ph ? 2352u - ph : 0u;/RD_W(W_IT_POS) = ph \& 0u;/'
    fw_par red P3_sid        "sid"              pbc.h    's/uint32_t w = pb.sid | /uint32_t w = /'
    fw_par red P4_popup      "popup"            hud.h    's/1u << 13 | 1u << PT_NUM)/1u << 13)/'
    fw_par red P5_wake       "popup"            pbc.h    's/return pb.pop != pb.popped ? ev | EV_LINK : ev;/return ev;/'
    # refused, the firmware offers it again at every visit; at this bench's tick the keys still get through
    fw_par red P7_no_retake  "table"            rd       's/(fw_own || (raw_mode \&\& !fw_on)) \&\& rw_addr\[13\]/fw_own \&\& rw_addr[13]/'
    fw_par red P13_same_length "clock scrub total" pbc.h 's/(pb.gen < 16u \&\& g != pb.gen)/0/' clock
    fw_par red P8_flat_clock "clock scrub total"      player.c 's/if (vcd_on == 2u) return own_secs/if (vcd_on == 9u) return own_secs/' clock
    fw_par red P9_flat_jump  "jump"             player.c 's/dp_fire(\&dp, vcd_on == 2u \&\& vc.srn ?/dp_fire(\&dp, 0 ?/' clock
    fw_par red P10_flat_scrub "scrub"           pbc.h    's/^    own_scrub();/    if (0) own_scrub();/' clock
    fw_par red P12_film_start "clock total"         rd_vcd.h 's/if (s != vc.sr0) {/if (vc.sr0 == VC_NONE) {/' clock
    fw_par red P6_no_take    "table"            st       's/wire fw_take = .*/wire fw_take = 1'"'"'b0 \& fw_wdata[31];/'
fi
fw_par_wait
for g in green greenc; do
    if grep -q "^vcd_player: PASS" "$OUT/$g/verdict"; then echo "  ok   $(cat "$OUT/$g/verdict")"
    else echo "  FAIL $g"; cat "$OUT/$g/verdict"; fail=1; fi; done
for w in "$OUT"/P*/want; do [ -f "$w" ] || continue; d=$(dirname "$w")
    got=$(grep -oE '^\[[a-z]+\]' "$d/verdict" | tr -d '[]' | sort -u | tr '\n' ' '); got=${got% }
    if [ "$got" = "$(cat "$w")" ]; then echo "  ok   $(basename "$d") -> fails [$got]"
    else echo "  FAIL $(basename "$d"): failed [$got], expected [$(cat "$w")]"; fail=1; fi; done
[ $fail = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $fail
