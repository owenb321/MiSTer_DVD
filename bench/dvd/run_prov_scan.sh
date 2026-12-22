#!/usr/bin/env bash
# run_prov_scan.sh -- the provisional clock anchor after a flush (dvd/prov_scan.sv).
#
# The defect (docs/dvd_vr.md "A/V after a seek"): disp_sched anchored the clock on
# the first video PTS after a flush. On a stream with a PTS on every picture (a
# DVD-VR recorder disc, an ffmpeg .mpg) a seek lands mid-GOP and that PTS belongs to
# a picture the vld's realign drops, up to a GOP before the I shown first; audio
# then played late by the difference until the next discontinuity (measured
# +190..+440 ms on hardware). prov_scan anchors on the PTS of the first I instead.
#
#   ./bench/dvd/run_prov_scan.sh          # GREEN: every arm, pairing lag short and long
#   ./bench/dvd/run_prov_scan.sh --red    # also the mutants: each must FAIL its own arm
#
# Plus tools/check_prov_scan_wiring.py: the seam in rtl/mpeg2/mpeg2video.v (no bench
# instantiates the whole decoder around it).
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=.sim/prov_scan; mkdir -p "$SIM"
ARMS="1 2 3 4 5 6 7"
rc=0

run_all() {   # $1 = module source; prints one line per run; returns 1 on any FAIL
  local src="$1" bad=0
  iverilog -g2012 -o "$SIM/sim" "$src" bench/dvd/prov_scan_tb.sv
  for a in $ARMS; do for l in 3 400; do
    if out=$(vvp "$SIM/sim" +ARM=$a +LAG=$l 2>&1) && grep -q "^PASS" <<<"$out"; then
      echo "  ok   arm $a lag $l"
    else
      echo "  FAIL arm $a lag $l: $(grep -m1 FAIL <<<"$out" || echo no PASS marker)"; bad=1
    fi
  done; done
  return $bad
}

echo "== GREEN =="
run_all dvd/prov_scan.sv || rc=1

echo "== wiring: rtl/mpeg2/mpeg2video.v =="
python3 tools/check_prov_scan_wiring.py || rc=1

if [ "${1:-}" = "--red" ]; then
  # name | sed expression | the arm (arm:lag) that must fail
  MUT=(
    "R1 the old rule: first PTS after the flush|s/if (pic_type == 3'd1) begin/if (1'b1) begin/|1:3"
    "R2 decide without waiting for a pending mark|s/|| !mrk_le_i) begin/|| 1'b1) begin/|1:400"
    "R3 fallback takes an earlier picture's late stamp|s/end else if (stamp_valid \&\& !st_le_i) begin  \/\/ the next one/end else if (stamp_valid) begin  \/\/ the next one/|4:400"
    "R4 S_FALL takes any stamp|s/if (stamp_valid \&\& !st_le_i) begin\$/if (stamp_valid) begin/|5:400"
    "R5 rate limit never waived|s/assign gap_bypass = (state != S_DONE);/assign gap_bypass = 1'b0;/|6:3"
    "R6 no give-up without an I|s/if (n_hdr >= RA_CAP) begin/if (1'b0) begin/|5:3"
  )
  for m in "${MUT[@]}"; do
    name="${m%%|*}"; rest="${m#*|}"; expr="${rest%|*}"; must="${rest##*|}"
    cp dvd/prov_scan.sv "$SIM/mut.sv"; sed -i "$expr" "$SIM/mut.sv"
    if cmp -s dvd/prov_scan.sv "$SIM/mut.sv"; then
      echo "RED $name: the mutation did not apply -- this arm proves nothing"; rc=1; continue
    fi
    out=$(run_all "$SIM/mut.sv" || true)
    a="${must%%:*}"; l="${must##*:}"
    if grep -q "FAIL arm $a lag $l" <<<"$out"; then
      echo "RED $name: caught ($(grep -c FAIL <<<"$out") failing run(s), incl. arm $a lag $l)"
    else
      echo "RED $name: NOT CAUGHT by arm $a lag $l"; echo "$out"; rc=1
    fi
  done
  echo "== RED: wiring checker =="
  python3 tools/check_prov_scan_wiring.py --red || rc=1
fi

[ $rc -eq 0 ] && echo "PASS run_prov_scan" || { echo "FAIL run_prov_scan"; exit 1; }
