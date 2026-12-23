#!/usr/bin/env bash
# run_lin_toc.sh -- the track table, format v2 (dvd/cdda_toc.sv + dvd/lin_rate.sv's
# host rate): DVD-VR recordings and chapter marks, VCD spans, a flat file's rate.
# docs/dvd_vr.md §8.
#
#   ./bench/dvd/run_lin_toc.sh          # GREEN: v2 arms, the v1 (audio CD) bench, lin_rate
#   ./bench/dvd/run_lin_toc.sh --red    # also the mutants: each must FAIL its own arm
#
# Plus tools/check_lin_toc_wiring.py: the emu.sv seams (emu has no bench).
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=.sim/lin_toc; mkdir -p "$SIM"
ARMS="1 2 3 4 5 6 7 8"
rc=0

python3 tools/lin_toc_ref.py bench/dvd/test_lintoc >/dev/null
python3 tools/cdda_toc_ref.py bench/dvd/test_cdda >/dev/null

run_v2() {   # $1 = cdda_toc source; one line per arm; returns 1 on any FAIL
  local src="$1" bad=0
  iverilog -g2012 -o "$SIM/sim" "$src" bench/dvd/lin_toc_tb.sv
  for a in $ARMS; do
    if out=$(timeout 600 vvp "$SIM/sim" +ARM=$a 2>&1) && grep -q "^PASS" <<<"$out"; then
      echo "  ok   arm $a"
    else
      echo "  FAIL arm $a: $(grep -m1 FAIL <<<"$out" || echo no PASS marker)"; bad=1
    fi
  done
  return $bad
}

run_v1() {
  iverilog -g2012 -o "$SIM/cd" "$1" bench/dvd/cdda_toc_tb.sv
  out=$(vvp "$SIM/cd" 2>&1 || true)
  grep -q "ALL TESTS PASSED" <<<"$out" && echo "  ok   v1 (cdda_toc_tb)" \
    || { echo "  FAIL v1: $(grep FAIL <<<"$out" | head -3)"; return 1; }
}

run_lr() {
  iverilog -g2012 -o "$SIM/lr" "$1" dvd/secs_bcd.sv bench/dvd/lin_rate_tb.sv
  out=$(vvp "$SIM/lr" 2>&1 || true)
  grep -q "ALL TESTS PASSED" <<<"$out" && echo "  ok   lin_rate_tb" \
    || { echo "  FAIL lin_rate_tb: $(grep FAIL <<<"$out" | head -3)"; return 1; }
}

echo "== GREEN: v2 arms =="
run_v2 dvd/cdda_toc.sv || rc=1
echo "== GREEN: v1 audio-CD bench =="
run_v1 dvd/cdda_toc.sv || rc=1
echo "== GREEN: lin_rate (host rate = TEST 15) =="
run_lr dvd/lin_rate.sv || rc=1
echo "== GREEN: transport_hud (TT / TITLE = T25e-h) =="
iverilog -g2012 -o "$SIM/th" dvd/transport_hud.sv bench/dvd/transport_hud_tb.sv \
  && vvp "$SIM/th" 2>&1 | grep -q "ALL TESTS PASSED" && echo "  ok   transport_hud_tb" \
  || { echo "  FAIL transport_hud_tb"; rc=1; }
echo "== wiring: dvd/emu.sv =="
python3 tools/check_lin_toc_wiring.py || rc=1

if [ "${1:-}" = "--red" ]; then
  # name | sed expression | the arm that must fail
  MUT=(
    "R1 a chapter mark opens a recording|s/wire        rec_le  = ev_rec \&\& /wire        rec_le  = /|1"
    "R2 a chapter mark closes a recording|s/wire        rec_gt  = ev_rec \&\& /wire        rec_gt  = /|1"
    "R3 the rate is never published|s/r_b10 <= n_b10;/r_b10 <= 16'd0;/|1"
    "R4 the walk stops at 1023|s/ra <= (ra >= n_ent) ? 11'd0/ra <= (ra >= 11'd1023) ? 11'd0/|2"
    "R5 no 1024 bound|s/n_raw <= MAXT\[15:0\]/n_raw <= 16'hFFFF/|3"
    "R6 v2 length rule as v1|s/(27'd16 + ({11'd0, n_raw} << 3))/(27'd16 + ({11'd0, n_raw} << 2))/|3"
    "R7 v1 entries not recording starts|s/ram_wd <= {1'b1, 16'd0, ioctl_dout/ram_wd <= {1'b0, 16'd0, ioctl_dout/|4"
    "R8 a flat file navigable|s/assign nav_on = toc_valid \&\& (kind != 2'd3);/assign nav_on = toc_valid;/|5"
    "R9 the restart window ignores the rate|s/wire \[31:0\] restart_blk = (r_b10 != 16'd0)/wire [31:0] restart_blk = (1'b0)/|6"
    "R10 chapter marks counted as titles|s/wire \[10:0\] n_cnt   = w_cnt + {10'd0, ev_rec};/wire [10:0] n_cnt   = w_cnt + 11'd1;/|1"
    "R11 the title number ignores the playhead|s/wire \[10:0\] n_cur   = rec_le ? n_cnt : w_cur;/wire [10:0] n_cur   = n_cnt;/|1"
  )
  for m in "${MUT[@]}"; do
    name="${m%%|*}"; rest="${m#*|}"; expr="${rest%|*}"; must="${rest##*|}"
    cp dvd/cdda_toc.sv "$SIM/mut.sv"; sed -i "$expr" "$SIM/mut.sv"
    if cmp -s dvd/cdda_toc.sv "$SIM/mut.sv"; then
      echo "RED $name: the mutation did not apply -- this arm proves nothing"; rc=1; continue
    fi
    out=$(run_v2 "$SIM/mut.sv" || true)
    if grep -q "FAIL arm $must" <<<"$out"; then
      echo "RED $name: caught ($(grep -c FAIL <<<"$out") failing arm(s), incl. arm $must)"
    else
      echo "RED $name: NOT CAUGHT by arm $must"; echo "$out"; rc=1
    fi
  done

  # lin_rate: the host rate must outrank the measurement (TEST 15)
  cp dvd/lin_rate.sv "$SIM/lr_mut.sv"
  sed -i "s/wire        host_rate  = (host_blk10 != 16'd0);/wire        host_rate  = 1'b0;/" "$SIM/lr_mut.sv"
  if cmp -s dvd/lin_rate.sv "$SIM/lr_mut.sv"; then
    echo "RED L1: the mutation did not apply"; rc=1
  else
    out=$(run_lr "$SIM/lr_mut.sv" || true)
    if grep -q "FAIL.*host" <<<"$out"; then echo "RED L1 host rate ignored: caught"
    else echo "RED L1 host rate ignored: NOT CAUGHT"; rc=1; fi
  fi

  # transport_hud: "TT n/N" and "TITLE n/N" (transport_hud_tb T25e-h)
  HMUT=(
    "H1 no TT label|s/f_tt    <= ttl_mode \& ~dbg_mode;/f_tt    <= 1'b0;/|T25e"
    "H2 no TITLE popup|s/else if (ttl_evt)   begin pop_type <= 4'd14;/else if (1'b0)      begin pop_type <= 4'd14;/|new-title"
    "H3 TITLE popup without its numbers|s/4'd3, 4'd14: begin/4'd3: begin/|new-title"
  )
  for m in "${HMUT[@]}"; do
    name="${m%%|*}"; rest="${m#*|}"; expr="${rest%|*}"; must="${rest##*|}"
    cp dvd/transport_hud.sv "$SIM/th_mut.sv"; sed -i "$expr" "$SIM/th_mut.sv"
    if cmp -s dvd/transport_hud.sv "$SIM/th_mut.sv"; then
      echo "RED $name: the mutation did not apply"; rc=1; continue
    fi
    iverilog -g2012 -o "$SIM/thm" "$SIM/th_mut.sv" bench/dvd/transport_hud_tb.sv >/dev/null 2>&1 \
      || { echo "RED $name: mutant did not compile"; rc=1; continue; }
    out=$(vvp "$SIM/thm" 2>&1 || true)
    if grep -q "FAIL.*$must" <<<"$out"; then echo "RED $name: caught ($must)"
    else echo "RED $name: NOT CAUGHT by $must"; rc=1; fi
  done

  echo "== RED: wiring checker =="
  python3 tools/check_lin_toc_wiring.py --red || rc=1
fi

[ $rc -eq 0 ] && echo "PASS run_lin_toc" || { echo "FAIL run_lin_toc"; exit 1; }
