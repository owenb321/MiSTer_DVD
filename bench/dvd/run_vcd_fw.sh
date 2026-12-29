#!/usr/bin/env bash
# run_vcd_fw.sh -- the firmware's VCD/SVCD tables and menus (dvd/fw/rd_vcd.h, pbc.h;
# docs/vcd_svcd.md) on the host, against tools/vcd_model.py's own reading of the White Book:
# random small discs of twelve kinds, each with a random run of keys, skips and seeks. The two
# traces must be the same text.
# Real discs: VCD_IMAGES (space separated, whole-disc .bin files), three key runs each.
# SEEDS=<n>: discs of each kind (24). --red: mutants of the C, each caught by some disc.
set -u
cd "$(dirname "$0")/../.."
OUT=.sim/vcdfw_gate; rm -rf "$OUT"; mkdir -p "$OUT"; fail=0; export OUT
trap 'rm -rf "$OUT"' EXIT
J=${VCD_JOBS:-8}; SEEDS=${SEEDS:-24}
KINDS="plain svcd badsearch nopregap audio nopsd extended badentries badpsd badinfo track2 unsorted"
build() { g++ -O1 -g -fsanitize=address,undefined -fno-sanitize-recover -std=c++17 -Wall -Wno-unused-function \
          -I "$2" -o "$OUT/$1" bench/dvd/vcd_fw_host.cpp 2>"$OUT/$1.build" \
          || { echo "  FAIL $1 (build)"; grep -E "error" "$OUT/$1.build" | head; return 1; }; }
arm() { # kind seed: one line, "ok" or what differs. The disc itself goes, its two traces stay
    local d=$OUT/$1$2
    python3 tools/vcd_model.py make "$d" "$2" "$1" || { echo "FAIL $1 $2 (make)"; return; }
    timeout 100 python3 tools/vcd_model.py run "$d/disc.bin" "$d/script.txt" >"$d/model" 2>&1
    grep -q "^tables\|^no tables" "$d/model" || { echo "FAIL $1 $2 (the model broke)"; return; }
    for h in $HOSTS; do
        timeout 60 "$OUT/$h" "$d/disc.bin" "$d/script.txt" >"$d/$h.txt" 2>&1
        if cmp -s "$d/model" "$d/$h.txt"; then echo "ok $h $1 $2"
        else echo "DIFF $h $1 $2: $(diff "$d/model" "$d/$h.txt" | sed -n 2,4p | tr '\n' ' ' | cut -c1-160)"; fi
    done
    rm -rf "$d"
}
export -f arm
build host dvd/fw || exit 1
HOSTS="host"
MUT=()
mutant() { # name, file, sed
    mkdir -p "$OUT/$1.fw"; cp dvd/fw/rd_udf.h dvd/fw/rd_uvts.h dvd/fw/rd_vr.h dvd/fw/rd_vcd.h dvd/fw/pbc.h "$OUT/$1.fw/"
    sed -i -e "$3" "$OUT/$1.fw/$2"
    cmp -s "dvd/fw/$2" "$OUT/$1.fw/$2" && { echo "  FAIL $1: the sed matched nothing"; fail=1; return; }
    build "$1" "$OUT/$1.fw" || { fail=1; return; }
    HOSTS="$HOSTS $1"; MUT+=("$1"); }
if [ "${1:-}" = "--red" ]; then
    mutant R1_delta_once    rd_vcd.h 's/        s += lsn - l;/        return VC_NONE;/'                # gaps left out
    mutant R2_audio_tail    rd_vcd.h 's/if (vc_hdr(hi) != VC_NONE) return hi;/return hi;/'              # mixed discs
    mutant R3_no_extended   rd_vcd.h 's/(b\[43\] & 0x80u)/0/'
    mutant S1_blind_factor  rd_vcd.h 's/vc.srq = h\[12\] \* 8u;/vc.srq = 8u;/'                         # the specification's 1, whatever the disc says
    mutant S2_one_delta     rd_vcd.h 's/a -= xd_vtrk\[t\].delta;/a -= xd_vtrk[vc.first].delta;/'       # rips without the gaps
    mutant S3_no_fall       rd_vcd.h 's/ || a < prev) return;/) return;/'
    mutant S4_any_speed     rd_vcd.h 's/<= 170u \*/<= 170000u */'
    mutant S5_file_start    rd_vcd.h 's/t = vc.srte; }/t = sr_time(SR_SEC(b)) + 16u; }/'
    mutant S6_low_sector    rd_vcd.h 's/((b) \* 128u + 127u)/((b) * 128u)/'
    mutant S7_no_tail       rd_vcd.h 's/if (k >= vc.srn) k = vc.srn - 1u;/if (k >= vc.srn) return sr_at(vc.srn - 1u);/'
    mutant S8_stale_hint    rd_vcd.h 's/if (sr_at(lo) > s) lo = 0;/if (0) ;/'
    mutant S9_one_sector    rd_vcd.h 's/vc_at(lsn + (o >> 11)), k/vc_at(lsn), k/'
    mutant S10_size         rd_vcd.h 's/size < 13u + 3u \* n/0/'
    mutant S11_no_rate      rd_vcd.h 's/ | r << 10 | i);/ | i);/'
    mutant R4_entry_end     pbc.h    's/xd_vtrk\[xd_ventt\[id\]\].end, 0, xd_ventt/id + 1u < vc.nent ? xd_vent[id + 1u] : xd_vtrk[xd_ventt[id]].end, 0, xd_ventt/'
    mutant R5_not_delayed   pbc.h    's/(p8(pb.o + 17u) & 0x80u)/0/'
    mutant R6_wait_scale    pbc.h    's/w <= 60u ? w/w <= 255u ? w/'
    mutant R7_loops         pbc.h    's/if (pb.loops) pb.loops--;/pb.loops = 1u;/'
    mutant R8_no_aim        pbc.h    's/if (t == pb.trk) return;/return;/'
    mutant R9_stale_digit   pbc.h    's/pb.type = pb.num = pb.dig = 0; pb.pend = PB_OFF; pb.trk/pb.type = 0; pb.trk/'
    mutant R10_sid          pbc.h    's/v == 3u || v == 7u ? 0u : v \& 3u/0u/'
    mutant R11_first_digit  pbc.h    's/d \* 10u < max/0/'
    mutant R12_lone_stream  pbc.h    's/(pb.seen \& 1u) || pb.t < PB_LOOK/1/'                         # silence where it is absent
    mutant R13_seen_stays   pbc.h    's/if (!trk || trk != pb.trk) pb.seen = 0;//'
    mutant R14_channel      pbc.h    's/w |= a << VCD_O_CH;//'
    mutant R15_box_720      pbc.h    's/pb_ends(a, 11u, 2u)/pb_ends(a, 720u, 8u)/'                         # not the plane's 704
    mutant R19_wait_runs    pbc.h    's/if (pb.st == PS_WAIT) pb_wait();//'
    mutant R18_box_lines    pbc.h    's/s = pb.sid == 2u || vc.svcd ? 3u : 4u;/s = 3u;/'
    mutant R16_no_cone      pbc.h    's/if (dx <= dy) continue;/if (dx <= 0) continue;/'                # up along an uneven row
    mutant R17_arrow_stuck  pbc.h    's/} else pb_num(k == K_UP || k == K_RT);/} else if (!a) pb_num(k == K_UP || k == K_RT);/'
    mutant R20_list_left    pbc.h    's/if (next ? pb.i + 1u < pb.n : pb.i) {/if (0) {/'                    # Next leaves a list's other items unplayed
    mutant R21_svcd_entries pbc.h    's/if (vc.svcd \&\& pb_step/if (0 \&\& pb_step/'
    mutant R22_vcd_entries  pbc.h    's/if (vc.svcd \&\& pb_step/if (pb_step/'
    mutant R23_before_item  pbc.h    's/== pb.trk ? t : 0u, 0))/== pb.trk ? 0u : 0u, 0))/'
    mutant R24_first_time   pbc.h    's/pb.lim = t ? t/pb.lim = t \&\& !i ? t/'
    mutant A1_at_once       pbc.h    's/if (d & 4096u) { pb.ta = 1; return; }/if (d \& 4096u) { pb.ta = 1; }/'   # before its picture is up
    mutant A2_stale_clock   pbc.h    's/if (!pb.ta \&\& ++pb.tage < PB_STALE) return;//'                      # by the last stream's clock
    mutant A3_never_late    pbc.h    's/if (!pb.ta \&\& ++pb.tage < PB_STALE) return;/if (!pb.ta) return;/'
    mutant A4_two_of_one    pbc.h    's/if (d \&\& w != pb.tl) {/if (d) {/'                                   # a picture's two marked sectors
    mutant A5_item_wait     pbc.h    's/VC_NONE : pb_secs(13u);/VC_NONE : pb_secs(12u);/'
    mutant A6_menu_timed    pbc.h    's/pb.apw = PB_SEL ? VC_NONE : pb_secs(13u);/pb.apw = pb_secs(13u);/'
    mutant A7_kept_by_jump  pbc.h    's/if (!s || pb.mode != PB_LIST || pb.st != PS_PLAY) { pb.tn = 0; return; }/if (!s) return;/;s/pb.cut = pb.tn = pb.ap = 0/pb.cut = pb.ap = 0/'
    mutant A8_cut_short     pbc.h    's/(pb.dry >= PB_DRY \&\& !pb.tn)/pb.dry >= PB_DRY/'                      # the item over before its last pause
    mutant A9_deaf_paused   pbc.h    's/if (d \&\& w != pb.tl) {/if (d \&\& !paused \&\& w != pb.tl) {/'
    mutant A10_no_end       pbc.h    's/ || (pb.apw != VC_NONE \&\& !--pb.apw)//'
    mutant A11_queue_of_one pbc.h    's/else { if (!pb.tn)/else if (!pb.tn) { if (!pb.tn)/'
    mutant A12_digit_stops  pbc.h    's/ else if (pb.ap) pb_digt();//'
fi
export HOSTS
for k in $KINDS; do for s in $(seq "$SEEDS"); do echo "$k $s"; done; done \
    | xargs -P "$J" -L1 bash -c 'arm "$0" "$1"' >"$OUT/log"
n=$(grep -c "^ok host " "$OUT/log"); want=$(( $(wc -w <<<"$KINDS") * SEEDS ))
grep -E "^FAIL|^DIFF host " "$OUT/log" | head -20
if [ "$n" = "$want" ]; then echo "  ok   $n random discs, $(wc -w <<<"$KINDS") kinds"; else echo "  FAIL $n of $want random discs agree"; fail=1; fi
for m in "${MUT[@]:-}"; do [ -n "$m" ] || continue
    c=$(grep -c "^DIFF $m " "$OUT/log")
    if [ "$c" -gt 0 ]; then echo "  ok   $m -> $c discs differ ($(grep "^DIFF $m " "$OUT/log" | cut -d' ' -f3 | sort -u | tr '\n' ' '))"
    else echo "  FAIL $m: every disc agrees"; fail=1; fi; done
for f in ${VCD_IMAGES:-}; do for s in 1 2 3; do
    python3 tools/vcd_model.py script "$f" $s "$OUT/real" && python3 tools/vcd_model.py run "$f" "$OUT/real" >"$OUT/real.m"
    "$OUT/host" "$f" "$OUT/real" >"$OUT/real.h" 2>&1
    if [ -s "$OUT/real.m" ] && cmp -s "$OUT/real.m" "$OUT/real.h"; then echo "  ok   a real disc, run $s ($(wc -l <"$OUT/real.m") lines)"
    else echo "  FAIL a real disc, run $s"; fail=1; fi; done; done
[ $fail = 0 ] && echo "run_vcd_fw: ALL PASS" || echo "run_vcd_fw: FAILED"
exit $fail
