#!/usr/bin/env bash
# run_vcd_trick.sh -- a VCD/SVCD's Auto Pause and its fast forward and rewind, end to end in simulation
# (docs/firmware_model.md 4s): reader, demux, ES filter, trigger marks and the player firmware on its CPU
# (bench/dvd/vcd_trick_tb.sv), over the MPEG discs of tools/vcd_trick_model.py: a menu disc, an SVCD with a
# SEARCH.DAT, a lone track, and that one again from a slow disc. Every segment's bytes must be exactly one
# whole I picture, the first at or after the place its speed goes to. Also dvd/cd_trig.sv alone.
# The filter has its own gate (run_trick_es_filter.sh), the auto pause's rules run_vcd_fw.sh's; emu.sv's wires are
# tools/check_vcd_wiring.py's.
# --red: mutants of the firmware and the RTL, each failing exactly the checks beside it.
# Needs the firmware built (tools/fw_build.sh). FW_JOBS=<n> at once (4).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="$ROOT/.sim/vcd_trick"; rm -rf "$OUT"; mkdir -p "$OUT"; fail=0
trap 'rm -rf "$OUT"/*/disc.bin' EXIT
KINDS="menus search lone slow"
for k in $KINDS; do fw_par python3 tools/vcd_trick_model.py make "$OUT/$k" $k; done; fw_par_wait
# the image is found in the directory the bench runs in: one build serves every firmware mutant
build() { # dir rdr.sv trig.sv
    fw_sim_build "$1" vcd_trick_tb 'FW_HEX="player_ov.hex"' dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv \
        "$2" "$3" dvd/toc_store.sv dvd/ps_demux.sv bench/dvd/vcd_trick_tb.sv -y dvd; }
run() { # dir simdir fwdir kind
    local d=$1/$4 x=; mkdir -p "$d"; [ "$4" = slow ] && x=+SLOW
    ( cd "$3" && timeout 280 "$2/sim" +XHEX="$3/player_ov.xhex" +DISC="$OUT/$4/disc.bin" +KEYS="$OUT/$4/script.txt" \
        +LOG="$d/log" +ES="$d/es" $x ) >"$d/sim.log" 2>&1
    if grep -q '^end' "$d/log" 2>/dev/null; then python3 tools/vcd_trick_model.py check "$OUT/$4" "$4" "$d/log" "$d/es" >"$d/verdict" 2>&1
    else { echo "[stall]"; tail -2 "$d/sim.log"; } >"$d/verdict"; fi
    grep -q "^vcd_trick\|^\[" "$d/verdict" || echo "[crash]" >>"$d/verdict"
    rm -f "$d/es"; }
RD=dvd/dvd_iso_reader.sv; TR=dvd/cd_trig.sv; FW="$ROOT/dvd/fw"
build "$OUT/base" $RD $TR || { echo "  FAIL the bench does not build"; tail -5 "$OUT/base/build.log"; exit 1; }
for k in $KINDS; do fw_par run "$OUT/green" "$OUT/base" "$FW" $k; done
trig() { iverilog -g2012 -o "$1/trig.vvp" "$2" bench/dvd/cd_trig_tb.sv && vvp -n "$1/trig.vvp" 2>&1; }
red() { # name, checks that must fail, disc, firmware file or rd/tr, sed
    local m="$OUT/$1" fw=$FW rd=$RD tr=$TR sim=$OUT/base; mkdir -p "$m/$3"; echo "$2" >"$m/want"; echo "$3" >"$m/kind"
    case $4 in
        rd) sed -e "$5" $RD >"$m/rd.sv"; rd=$m/rd.sv; cmp -s $RD "$rd" && { echo "[nomatch]" >"$m/$3/verdict"; return; };;
        tr) sed -e "$5" $TR >"$m/tr.sv"; tr=$m/tr.sv; cmp -s $TR "$tr" && { echo "[nomatch]" >"$m/$3/verdict"; return; };;
        *)  cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player_ov.*; fw=$m/fw; sed -i -e "$5" "$fw/$4"
            cmp -s "dvd/fw/$4" "$fw/$4" && { echo "[nomatch]" >"$m/$3/verdict"; return; }
            FW_DIR="$fw" tools/fw_build.sh player_ov.hex >"$m/fw.log" 2>&1 || { echo "[fwbuild]" >"$m/$3/verdict"; return; };;
    esac
    [ "$fw" = "$FW" ] && { sim=$m; build "$m" "$rd" "$tr" || { echo "[build]" >"$m/$3/verdict"; return; }; }
    run "$m" "$sim" "$fw" "$3"; }
if [ "${1:-}" = "--red" ]; then
    fw_par red T1_key_lost    "holds items" menus  pbc.h    's/if (c) return ev \& ~EV_TOC_SKIP;/if (c) return ev;/'
    fw_par red T2_over_edge   "clock landing step"       menus  player.c 's/vt.pos + o + 86u < vt.hi/1/'
    fw_par red T12_past_start "edge"      menus  player.c 's/vt.pos > vt.lo + o/vt.pos > o/'
    fw_par red T3_one_speed   "step"       lone   player.c 's/0x781E0A04u/0x04040404u/'
    fw_par red T4_not_done    "clock picture"       slow   player.c 's/(!(job \& (JOB_SEG | JOB_ITEM))/(!(job | 1u)/'
    fw_par red T5_old_clock   "clock"      lone   player.c 's/lin.req |= LIN_J_CUR;//'
    fw_par red T6_no_times    "pace step"       search player.c 's/o = vcd_on == 2u \&\& vc.srn ? sr_off/o = 0 ? sr_off/'
    fw_par red T7_in_a_menu   "holds"      menus  pbc.h    's/(pb.trk \&\& !PB_SEL)/pb.trk/'
    fw_par red T8_in_a_pause  "holds length viewer when"     menus  pbc.h    's/ \&\& !pb.ap \&\& (pb.mode/ \&\& (pb.mode/'
    fw_par red T9_low_landing "landing pace step"   menus  player.c 's/return vt.pos + (vt.pos >> 11) + (vt.pos >> 13);/return vt.pos;/'
    fw_par red T10_line_up    "hud"        menus  hud.h    's/if (vcd_on > 1u \&\& pb.ap) g \&= ~OVG_PAUSE;//'
    fw_par red T11_no_bounds  "step"       menus  player.c 's/SR_BLK(xd_vtrk\[l ? vc.last : pb.trk\].end)/SR_BLK(xd_vtrk[vc.last].end)/'
    fw_par red R1_never_done  "few pace"      lone   rd       "s/else if (raw_mode && seg_cut)        seg_done <= 1'b1;//"
    fw_par red R2_whole_flush "entry"      lone   rd       "s/seek_ack     <= ~seg_go;/seek_ack     <= 1'b1;/"
    fw_par red R3_item_starts "item items"      menus  rd       "s/it_start_o   <= it_l & ~seg_go;/it_start_o   <= it_l;/"
    fw_par red R4_any_sector  "pauses step +"    menus  rd       's/(&sd_buff_dout\[5:4\])/sd_buff_dout[5]/'
    fw_par red R5_done_stays  "clock picture"    lone   rd       "s/if (!trick_en || start || seek_jump) seg_done/if (!trick_en || start) seg_done/"
    fw_par red R6_last_time   "when"       menus  tr       's/if (arm && pts_valid)/if (trig)/;s/t <= pts;/t <= prev;/;s/arm <= trig/if (pts_valid) prev <= pts; arm <= trig/;s/reg        arm;/reg arm; reg [12:0] prev;/'
    sed -e "s/(&n) ? 4'd1 : n + 4'd1/n + 4'd1/" $TR >"$OUT/wrap.sv"; cmp -s $TR "$OUT/wrap.sv" && { echo "  FAIL C1: the sed matched nothing"; fail=1; }
    v=$(trig "$OUT" "$OUT/wrap.sv"); if grep -q "FAIL \[mark\]" <<<"$v"; then echo "  ok   C1_count_wraps -> fails [mark]"; else echo "  FAIL C1_count_wraps survived"; fail=1; fi
fi
v=$(trig "$OUT" $TR); if grep -q "^cd_trig: PASS" <<<"$v"; then echo "  ok   cd_trig alone"; else echo "  FAIL cd_trig alone"; fail=1; fi
fw_par_wait
for k in $KINDS; do v=$OUT/green/$k/verdict
    if grep -q "^vcd_trick $k: PASS" "$v"; then echo "  ok   $(cat "$v")"; else echo "  FAIL $k"; head -8 "$v"; fail=1; fi; done
for w in "$OUT"/[TR][0-9]*/want; do [ -f "$w" ] || continue; d=$(dirname "$w")
    got=$(grep -oE '^\[[a-z]+\]' "$d/$(cat "$d/kind")/verdict" | tr -d '[]' | sort -u | tr '\n' ' '); got=${got% }
    want=$(cat "$w")
    # "a b +": at least a and b. Only for a mutant whose damage lands on whatever key is next
    if [ "${want% +}" != "$want" ]; then want=${want% +}; for a in $want; do case " $got " in *" $a "*) ;; *) got="$got (no $a)";; esac; done
        case $got in *"(no "*) ;; *) want=$got;; esac; fi
    if [ "$got" = "$want" ]; then echo "  ok   $(basename "$d") -> fails [$got]"
    else echo "  FAIL $(basename "$d"): failed [$got], expected [$want]"; fail=1; fi; done
[ $fail = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $fail
