#!/usr/bin/env bash
# run_wav.sh — WAV / CD-DA PCM playback verification suite (feature/wav-audio).
#
# Fixtures + PCM goldens are GENERATED here by tools/wav_ref.py into the
# gitignored bench/dvd/test_wav/ (synthetic + deterministic, so nothing large
# needs committing — the model itself is the artifact under review).
#
# Runs:
#   1. wav_probe_tb   — RIFF/WAVE probe + chunk walk + payload streaming through
#                       the REAL dvd_iso_reader: accepts byte-exact, all five
#                       reject shapes refused with zero bytes out, flat/small-
#                       file regressions, seek pair-phase alignment
#   2. cdda_audio_tb  — end-to-end reader -> dvd_audio_decode(cdda) -> AUDIO_L/R:
#                       PCM BIT-EXACT vs the golden, 44.1/48 kHz NCO cadence,
#                       pause continuity, post-seek channel-swap guard, the
#                       and the RED-first `le` proof
#   3. regressions    — the paths this feature touched must be unchanged:
#                       lpcm_unpack (DVD LPCM BE), dvd_audio_decode (AC-3+LPCM),
#                       transport_hud + hud_frame (persist_set/persist_o), and the
#                       whole VCD/MP2 suite (reader raw mode + MP2 chain)
#   4. audio CD       — cdda_toc (the track table + the skip resolver)

#   --red: the byte-0 probe and the chunk walk are the firmware's (dvd/fw/rd_mount.h); each
#          mutant of it must fail exactly its own cases, and nothing else is run

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
rc=0

echo "== fixtures + goldens (tools/wav_ref.py) =="
python3 tools/wav_ref.py gen bench/dvd/test_wav

if [ "${1:-}" = "--red" ]; then
    echo "== RED (each firmware mutant must fail exactly its cases) =="
    OUT="$ROOT/bench/dvd/.wav_red"; mkdir -p "$OUT"
    source bench/dvd/par_arms.sh; set +e       # an arm that fails is a verdict, not an exit
    # mut <name> <cases that must fail> <bench> <sed on rd_mount.h>
    mut() {
        local name=$1 want=$2 tb=$3 expr=$4 out defs got
        if ! out=$(bench/dvd/fw_mut.sh "$OUT/$name.fw" rd_mount.h "$expr"); then
            echo "  FAIL $name: mutant not built"; fail=1; return
        fi
        mapfile -t defs <<< "$out"
        if ! iverilog -g2012 "${defs[@]}" -o "$OUT/$name" dvd/dvd_iso_reader.sv \
                dvd/bcd_time_add.sv "bench/dvd/$tb.sv" 2>"$OUT/$name.build"; then
            echo "  FAIL $name (build)"; fail=1; return
        fi
        timeout 900 vvp -n "$OUT/$name" +FIXES +PROBE +PROBE_ONLY > "$OUT/$name.log" 2>&1
        grep -qE "FAILED|TIMEOUT|TESTS PASS" "$OUT/$name.log" || { echo "  FAIL $name: cut off"; fail=1; return; }
        got=$(awk '/^ *TEST/{t=$1} /ERR|MISMATCH/{print t}' "$OUT/$name.log" | sort -u | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" = "$want" ]; then echo "  ok   $name -> fails [$got]"
        else echo "  FAIL $name: failed [$got], expected [$want]"; fail=1; fi
    }
    par mut W1_no_eof_clamp "TEST4b TEST4c" wav_probe_tb 's/left = left > start ? left - start : 0;/left = 0xFFFFFFFFu - start;/'
    par mut W2_no_pad_byte "TEST4" wav_probe_tb 's/off += 8u + size + (size \& 1u);/off += 8u + size;/'
    par mut W3_mid_pair_end "TEST4e" wav_probe_tb 's/(left \& ~3u)/left/'
    par mut W4_any_fmt "TEST5a TEST5b TEST5c TEST5d" wav_probe_tb \
        '/good = sh32(r, 8) ==/s/good = .*/good = 1;/; /&& (rate == 44100u/d'
    par mut W5_wrap "TEST5f" wav_probe_tb 's/if (size > WAV_LAST) return 0;/if (size > WAV_LAST \&\& size < 0xFFFFFFF0u) return 0;/'
    par mut W6_size_32bit "TEST4d" wav_probe_tb 's/if (RD_R(R_SIZE_HI) == 0) left/left/'
    par mut W7_small_is_iso "TEST6b" wav_probe_tb 's/RD_R(R_SIZE_LO) > 16u \* 2048u/RD_R(R_SIZE_LO) > 0u/'
    par mut W8_cdxa_phase "TEST0a" iso_reader_raw_tb 's/RD_W(W_RAW) = 2352u - 44u;/RD_W(W_RAW) = 0;/'
    par mut W9_any_sync "TEST0b" iso_reader_raw_tb 's/ \&\& sh8(r, 15) == 2u)/)/'
    join
    rm -rf "$OUT"/*.fw
    if [ $rc -eq 0 ]; then echo "WAV RED PASS"; else echo "WAV RED FAILED"; fi
    exit $rc
fi

echo "== 1. WAV probe + payload streaming (dvd_iso_reader) =="
iverilog -g2012 -o bench/dvd/wav_probe_sim \
    dvd/dvd_iso_reader.sv dvd/bcd_time_add.sv bench/dvd/wav_probe_tb.sv 2>/dev/null
out=$(vvp bench/dvd/wav_probe_sim +FIXES) || rc=1; tail -21 <<<"$out"
grep -q "TEST5f" <<<"$out" || { echo "FAIL the FIXES cases did not run"; rc=1; }

echo "== 2. end-to-end PCM chain (reader -> dvd_audio_decode -> AUDIO_L/R) =="
iverilog -g2012 -I dvd/ac3 -o bench/dvd/cdda_audio_sim \
    dvd/dvd_iso_reader.sv dvd/bcd_time_add.sv dvd/dvd_audio_decode.sv \
    dvd/lpcm_unpack.sv dvd/lpcm_hb.sv dvd/dts/cb_host_ram.sv dvd/ac3/*.sv dvd/dts/dts_seq.sv dvd/dts/dts_vec.sv dvd/dts/dts_top.sv dvd/audio_engine.sv \
    bench/dvd/cdda_audio_tb.sv 2>/dev/null
vvp bench/dvd/cdda_audio_sim | tail -12 || rc=1

echo "== 3a. regression: lpcm_unpack (DVD LPCM big-endian path) =="
iverilog -g2012 -o bench/dvd/lpcm_sim \
    dvd/lpcm_unpack.sv dvd/lpcm_hb.sv bench/dvd/lpcm_unpack_tb.sv 2>/dev/null
vvp bench/dvd/lpcm_sim | tail -2 || rc=1

echo "== 3b. regression: dvd_audio_decode (AC-3 + LPCM + drain gate) =="
iverilog -g2012 -I dvd/ac3 -o bench/dvd/dad_sim \
    dvd/dvd_audio_decode.sv dvd/lpcm_unpack.sv dvd/lpcm_hb.sv dvd/dts/cb_host_ram.sv \
    dvd/ac3/*.sv dvd/dts/dts_seq.sv dvd/dts/dts_vec.sv dvd/dts/dts_top.sv dvd/audio_engine.sv bench/dvd/dvd_audio_decode_tb.sv 2>/dev/null
vvp bench/dvd/dad_sim | tail -2 || rc=1

echo "== 3c-pre. linear time/rate model (the CD-DA fixed-rate bypass) =="
iverilog -g2012 -o bench/dvd/lin_rate_sim \
    dvd/lin_rate.sv dvd/secs_bcd.sv bench/dvd/lin_rate_tb.sv
vvp bench/dvd/lin_rate_sim | tail -2 || rc=1

echo "== 3c-bar. progress bar (seek_bar force_show) =="
iverilog -g2012 -o bench/dvd/seek_bar_sim \
    dvd/seek_bar.sv bench/dvd/seek_bar_tb.sv
vvp bench/dvd/seek_bar_sim | tail -2 || rc=1

echo "== 3c. regression: transport HUD (persist_set / persist_o) =="
iverilog -g2012 -o bench/dvd/transport_hud_sim \
    dvd/transport_hud.sv bench/dvd/transport_hud_tb.sv 2>/dev/null
vvp bench/dvd/transport_hud_sim | tail -2 || rc=1
iverilog -g2012 -o bench/dvd/hud_frame_sim \
    dvd/transport_hud.sv dvd/subpic_blend.sv bench/dvd/hud_frame_tb.sv
vvp bench/dvd/hud_frame_sim | tail -2 || rc=1

# 4a prints a PASS/FAIL banner rather than relying on vvp's exit status.
passed() { grep -q "ALL TESTS PASSED" <<<"$1"; }

echo "== 4a. audio-CD track table (cdda_toc) =="
python3 tools/cdda_toc_ref.py bench/dvd/test_cdda >/dev/null
iverilog -g2012 -o bench/dvd/cdda_toc_sim dvd/cdda_toc.sv bench/dvd/cdda_toc_tb.sv
out=$(vvp bench/dvd/cdda_toc_sim || true); tail -2 <<<"$out"; passed "$out" || rc=1

echo "== 4b. track table format v2 (DVD-VR / VCD / flat; run_lin_toc.sh) =="
./bench/dvd/run_lin_toc.sh | tail -1 | grep -q "PASS run_lin_toc" || { echo "FAIL run_lin_toc"; rc=1; }

echo "== 3d. regression: VCD/SVCD suite (reader raw mode + MP2 chain) =="
./bench/dvd/run_vcd.sh | tail -3 || rc=1

if [ $rc -eq 0 ]; then echo "ALL WAV TESTS PASS"; else echo "WAV SUITE FAILED"; fi
exit $rc
