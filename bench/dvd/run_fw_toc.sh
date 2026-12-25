#!/usr/bin/env bash
# run_fw_toc.sh -- the track table's walk and skip resolver as player firmware
# (dvd/fw/toc.h, behind dvd/toc_store.sv) against the RTL they replaced (dvd/cdda_toc.sv);
# docs/firmware_model.md 4b, "Sixth module".
#   [store] [outputs] [skip] [seam] [settle] [err] [lin] [ioerr] [pass]
#               bench/dvd/fw_toc_tb.sv: dvd/fw_cpu_sys.sv running dvd/fw/player.hex behind
#               dvd/fw_io.sv and dvd/toc_store.sv, beside cdda_toc.sv on the same downloads,
#               mounts, playheads and chapter bursts
# Prints RESULT: PASS / FAIL. --red runs mutations (firmware ones rebuilt in the pinned
# image via tools/fw_build.sh FW_DIR=...; RTL ones on a copy of toc_store.sv) that must each
# fail EXACTLY their own arms.
#
# Needs the firmware built: tools/fw_build.sh (the committed player.hex is used).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
. bench/dvd/fw_sim.sh
OUT="${FW_TOC_OUT:-$ROOT/.sim/fw_toc}"
mkdir -p "$OUT"
ARMS="store outputs skip seam settle err lin ioerr pass"
NSEG="${NSEG:-40}"
NSEG_RED="${NSEG_RED:-40}"
[ -s dvd/fw/player.hex ] || { echo "run_fw_toc: build the firmware first (tools/fw_build.sh)"; exit 2; }

# one run in $1 with firmware dir $2, toc_store source $3, segments $4
run_arms() {
    local d=$1 fw=$2 store=$3 ns=$4 fails=""
    mkdir -p "$d"
    if fw_sim_build "$d" fw_toc_tb "FW_HEX=\"$fw/player.hex\" NSEG=$ns" \
        dvd/cpu/VexRiscv_Lite.v dvd/fw_cpu_sys.sv dvd/fw_io.sv dvd/cdda_toc.sv "$store" \
        dvd/lin_rate.sv dvd/secs_bcd.sv \
        bench/dvd/fw_toc_tb.sv; then
        fw_sim_run "$d" 2400 ${FW_SIM_FORCE:++xrun}
        grep -q '^fw_toc_tb: PASS' "$d/sim.log" || {
            for a in $ARMS; do
                grep -q "^\[$a\] PASS" "$d/sim.log" || fails="$fails $a"
            done; }
    else fails="$fails $ARMS"; fi
    echo "${fails# }"
}

if [ "${1:-}" != "--red" ]; then
    # Icarus, directed cases only, beside the main run: the X checks Verilator cannot see
    ( FW_SIM_FORCE=iverilog run_arms "$OUT/green_x" dvd/fw dvd/toc_store.sv 0 | tail -1 >"$OUT/green_x.fails" ) &
    f=$(run_arms "$OUT/green" dvd/fw dvd/toc_store.sv "$NSEG" | tail -1)
    wait
    fx=$(cat "$OUT/green_x.fails")
    [ "$FW_SIM" = iverilog ] || echo "  simulator: $FW_SIM (+ iverilog X run: ${fx:-clean})"
    for a in $fx; do case " $f " in *" $a "*) ;; *) f="$f $a";; esac; done
    f="${f# }"
    grep -h "^fw_toc_tb: [0-9]" "$OUT/green/sim.log" | sed 's/^fw_toc_tb: /  /'
    grep -h "bench invalid" "$OUT/green/sim.log" | sed 's/^/  /'
    grep -h "^\[pass\]" "$OUT/green/sim.log" | sed 's/^\[pass\] [A-Z]* /  pass: /'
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
# a firmware mutation: copy dvd/fw, apply a sed to one file, rebuild the image
mut_fw() { local name=$1 file=$2 expr=$3 want=$4 m="$R/$1"
    mkdir -p "$m"; cp -r dvd/fw "$m/fw"; rm -f "$m/fw"/player.{elf,bin,hex}
    sed -i "$expr" "$m/fw/$file"
    cmp -s "dvd/fw/$file" "$m/fw/$file" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    FW_DIR="$m/fw" tools/fw_build.sh player.hex >"$m/build.log" 2>&1 \
      || { echo "  red $name: firmware build failed (see $m/build.log)"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" "$m/fw" dvd/toc_store.sv "$NSEG_RED" | tail -1)" "$want"; }
# an RTL mutation of the store
mut_rtl() { local name=$1 expr=$2 want=$3 m="$R/$1"
    mkdir -p "$m"; cp dvd/toc_store.sv "$m/toc_store.sv"
    sed -i "$expr" "$m/toc_store.sv"
    cmp -s dvd/toc_store.sv "$m/toc_store.sv" && { echo "  red $name: sed matched nothing"; touch "$R/$name.bad"; return; }
    judge "$name" "$(run_arms "$m/run" dvd/fw "$m/toc_store.sv" "$NSEG_RED" | tail -1)" "$want"; }

# ---- the walk (toc.h) ----
# the binary search takes the entry whose start is AFTER the playhead's block as its own
fw_par mut_fw search    toc.h    's/if (v <= lin) { lo = mid + 1; v_k = v; }/if (v < lin) { lo = mid + 1; v_k = v; }/' "outputs skip seam"
# Previous's window inclusive
fw_par mut_fw past      toc.h    's/return lin - t->s_lo > t->w;/return lin - t->s_lo >= t->w;/' "outputs skip"
# the no-rate window one block wider
fw_par mut_fw restart   toc.h    's/#define TOC_RESTART    258u/#define TOC_RESTART    259u/' "outputs skip"
# the recording's rate never published
fw_par mut_fw rec_b10   toc.h    's/t->r_b10 = h \& 0xffffu;/t->r_b10 = 0;/' "outputs skip seam"
# a recording counted from the entry AFTER the playhead's (its rate then sets Previous's window)
fw_par mut_fw rec_cnt   toc.h    's/if ((uint32_t)toc_rec\[m\] + 1u <= lo) a = m + 1;/if ((uint32_t)toc_rec[m] <= lo) a = m + 1;/' "outputs skip seam"
# the HUD numbers not saturated at 99 (seven bits wrap)
fw_par mut_fw sat       toc.h    's/uint32_t cur = t->r_cur > 99u ? 99u : t->r_cur, ntr = t->n_rec > 99u ? 99u : t->n_rec;/uint32_t cur = t->r_cur \& 127u, ntr = t->n_rec \& 127u;/' "outputs seam"
# the current entry not held before the table (the RTL's cur_ent is sticky)
fw_par mut_fw hold      toc.h    's/t->ivl_lo = 0; t->ivl_len = v_n;/t->ivl_lo = 0; t->ivl_len = v_n; t->cur_ent = 0;/' "skip"
# ---- the skip resolver ----
# Previous ignores the 3 s rule
fw_par mut_fw back      toc.h    's/uint32_t back = toc_past(t, lin) ? mag1 - 1u : mag1;/uint32_t back = toc_past(t, lin) ? mag1 : mag1;/' "skip"
# the last entry counted as past the end
fw_par mut_fw end       toc.h    's/if (fwd \&\& sum > last_i)/if (fwd \&\& sum >= last_i)/' "skip"
# ---- the order the consumers depend on ----
# the skip's fire in a store of its own, before the strobe that carries the jump ack
fw_par mut_fw strobe    player.c 's/        if (tc.pulse) toc_recheck(\&tc);/        if (tc.pulse) { toc_recheck(\&tc); FW_PULSE = tc.pulse; tc.pulse = 0; }/' "seam"
# START and END written after TRK and the echo (emu's toc_rec_chg then reads the old bounds)
fw_par mut_fw trk_order toc.h    '/    FW_OUT(OUT_TOC_START) = t->o_start = t->r_lo;   \/\* before TRK/d; /    FW_OUT(OUT_TOC_END)   = t->o_end   = t->r_hi;/d; s/^    if (t->recent) t->recent--;/    FW_OUT(OUT_TOC_START) = t->o_start = t->r_lo; FW_OUT(OUT_TOC_END) = t->o_end = t->r_hi;\n&/' "outputs seam"
# ---- the clock's track-relative inputs (read_lin_in, toc_bounds) ----
# the preview not floored at the track start (a previous-track target wraps to ~2^32)
fw_par mut_fw lin_floor player.c 's/in->prev_rbn  = prev <= s ? 0u : prev - s;/in->prev_rbn  = prev - s;/' "lin"
# the bounds used before the firmware has published for this table (toc_store masks them)
fw_par mut_fw lin_fresh toc.h    's/((hdr >> TOC_H_GEN_SH) \& 15u) == t->echo;/1;/' "lin"
# re-based on any valid table, a flat file's too (toc_store's nav_on excludes it)
fw_par mut_fw lin_nav   toc.h    's/return (hdr \& TOC_H_NAV) != 0;/return (hdr \& TOC_H_VALID) != 0;/' "lin"
# ---- never silent ----
# a dropped skip does not set toc_err
fw_par mut_fw err_drop  toc.h    '/^FW_COLD static void toc_skip/,/^}/s/        if (!t->err) { t->err = 1; toc_put_addr(t); }/        ;/' "err"
# a table whose starts do not ascend is served anyway
fw_par mut_fw err_order toc.h    's/if (lo < prev \&\& i) {/if (0) {/' "err"
# ---- the budget ----
# the scan reads the whole table in one pass
fw_par mut_fw chunk     toc.h    's/#define TOC_SCAN_CHUNK 16u/#define TOC_SCAN_CHUNK 1024u/' "pass"
# a scan so slow a big table is not served in time (its numbers read 0, and its skips are
# dropped, past the bench's delay)
fw_par mut_fw slow      toc.h    's/#define TOC_SCAN_CHUNK 16u/#define TOC_SCAN_CHUNK 2u/' "outputs skip settle"
# ---- the store (toc_store.sv) ----
# not masked until the firmware has published for this table ([lin] too: the store's bounds
# then disagree with the firmware's own copy of the rule, toc_bounds)
fw_par mut_rtl mask     's/assign fresh      = toc_valid \&\& (fw_echo == gen);/assign fresh      = toc_valid;/' "outputs seam err lin"
# the skip's target one block off
fw_par mut_rtl tgt      's/assign skip_tgt   = fw_fire_end ? total_blk : rdata\[31:0\];/assign skip_tgt   = fw_fire_end ? total_blk : rdata[31:0] + 32'"'"'d1;/' "skip"
# the commit checks (run_lin_toc.sh R5, R7, R8 and the length rule, on the shipped copy). A
# refused table takes bursts the oracle never sees, so [skip] fails beside [store]; with no
# length rule a truncated download is served, which every arm sees.
fw_par mut_rtl maxt     's/n_raw <= MAXT\[15:0\]/n_raw <= 16'"'"'hFFFF/' "store"
fw_par mut_rtl length   's/(last_addr + 27'"'"'d1) == want_len \&\& tot_raw/1'"'"'b1 \&\& tot_raw/' "store outputs skip seam settle err"
fw_par mut_rtl v1flag   's/ram_wd <= {1'"'"'b1, 16'"'"'d0, ioctl_dout/ram_wd <= {1'"'"'b0, 16'"'"'d0, ioctl_dout/' "outputs seam"
fw_par mut_rtl flatnav  's/assign nav_on = toc_valid \&\& (kind != 2'"'"'d3);/assign nav_on = toc_valid;/' "store skip"
fw_par_wait
ls "$R"/*.bad >/dev/null 2>&1 && bad=1
[ $bad = 0 ] && { echo "RESULT: PASS (red)"; exit 0; } || { echo "RESULT: FAIL (red)"; exit 1; }
