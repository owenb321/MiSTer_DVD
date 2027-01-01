#!/usr/bin/env bash
# run_pts_assoc.sh — PTS -> picture association, measured against tools/pts_map.py.
#
# [A] POSITION: the vld's parse position at every picture header must place the
#     start code at the golden's byte offset EXACTLY (getbits_fifo.bitpos - 32).
# [B] TAG: (once dvd/pts_assoc.sv lands) every picture's {valid, pts} tag must
#     match the MPEG-rule assignment the golden makes from the PES PTS marks.
#
# Fixtures are cut from real media and are NOT committed (bench/dvd/test_vobs/
# is gitignored). Two are used because they mux differently:
#   pts_apollo  a DVD title (once-per-VOBU PTS, ~11 pictures per mark) —
#               needs DVD_ISO_DIR pointing at a library containing APOLLO_13
#   pts_sync    a Program Stream file (DVD_PTS_VOB, default releases/SYNC_FILM_AC3_P72.VOB)
#   pts_thayer  FIELD-CODED video: Thayer's Quest VTS_08 around the c2/c3 join, where a
#               mark lies between the two fields of a B pair. A second field begins no
#               access unit, so that mark must tag the NEXT frame (the I), never the B's
#               second field (docs/nonseamless_audio.md 2b). Found anywhere up to one
#               directory below DVD_ISO_DIR. Its RED arm restores the pre-fix rule.
# Without either source the corresponding arm SKIPS rather than silently passing.
#
# Slow: the real vld parses ~1.3 MB of ES per fixture, ~5 min wall each. So the green arms run in
# the background (bg) while the RED ones go; `reap` prints them at the end and takes their verdicts.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

ISO_DIR="${DVD_ISO_DIR:-$HOME/dvd-isos}"
VOB="${DVD_PTS_VOB:-releases/SYNC_FILM_AC3_P72.VOB}"
FIX=bench/dvd/test_vobs
rc=0
BG=$(mktemp -d); bgn=0
bg()   { bgn=$((bgn+1)); ( "$@" 2>&1 | grep -v '^VCD' >"$BG/$bgn.log" && : >"$BG/$bgn.ok" ) & }
reap() { local k; wait; for ((k=1; k<=bgn; k++)); do cat "$BG/$k.log"; [ -f "$BG/$k.ok" ] || { echo "  ^ arm FAILED"; rc=1; }; done; rm -rf "$BG"; bgn=0; }

APOLLO=$(ls "$ISO_DIR"/APOLLO_13*.iso "$ISO_DIR"/APOLLO_13*.ISO 2>/dev/null | head -1 || true)
if [ -n "$APOLLO" ]; then
  echo "== cutting pts_apollo from $(basename "$APOLLO") =="
  python3 tools/pts_map.py "$APOLLO" --start-frac 0.05 --sectors 900 --cut "$FIX/pts_apollo"
fi
if [ -f "$VOB" ]; then
  echo "== cutting pts_sync from $VOB =="
  python3 tools/pts_map.py --file "$VOB" --skip 4000000 --bytes 2000000 --cut "$FIX/pts_sync"
fi
THAYER=$(find "$ISO_DIR" -maxdepth 2 -iname "Thayer*Quest*.iso" 2>/dev/null | head -1 || true)
if [ -n "$THAYER" ]; then
  echo "== cutting pts_thayer from $(basename "$THAYER") =="
  python3 tools/pts_map.py "$THAYER" --vts 8 --start-sector 9300 --sectors 420 --cut "$FIX/pts_thayer"
fi

CHAIN_SRC="rtl/mpeg2/vld.v rtl/mpeg2/getbits.v rtl/mpeg2/vbuf.v rtl/mpeg2/framestore.v \
  rtl/mpeg2/framestore_request.v rtl/mpeg2/framestore_response.v rtl/mpeg2/synchronizer.v \
  rtl/mpeg2/wrappers.v rtl/mpeg2/fwft.v rtl/mpeg2/xfifo_sc.v rtl/mpeg2/xilinx_fifo_dc.v \
  rtl/mpeg2/read_write.v dvd/vbuf_pos.sv dvd/pts_assoc.sv dvd/mem_req_prefetch.sv"

# ---- [A] position, real vld over the ES ------------------------------------
iverilog -g2012 -D__IVERILOG__ -I rtl/mpeg2 -o bench/dvd/pts_assoc_sim \
    rtl/mpeg2/vld.v rtl/mpeg2/getbits.v dvd/pts_assoc.sv bench/dvd/pts_assoc_tb.sv
for stem in pts_apollo pts_sync pts_thayer; do
  if [ -f "$FIX/$stem.hex" ]; then
    echo "== pts_assoc_tb $stem: running =="
    bg vvp bench/dvd/pts_assoc_sim +STEM="$FIX/$stem"
  else
    echo "== pts_assoc_tb $stem: SKIPPED (no fixture) =="
  fi
done

# ---- [B'] RED: the pre-fix rule (a second field claims the mark) must FAIL [B] ----
if [ -f "$FIX/pts_thayer.hex" ]; then
  echo "== pts_assoc_tb pts_thayer (RED: second field claims the mark; must FAIL [B]) =="
  red=$(mktemp -d)
  python3 - "$red" <<'PYEOF'
import sys
s = open('dvd/pts_assoc.sv').read()
for old, new in (("wire hdr_frame = hdr_pulse && !hdr_second;", "wire hdr_frame = hdr_pulse;"),
                 ("if (!hdr_second) begin", "if (1'b1) begin"),
                 ("tag_valid  <= head_le_hdr && !hdr_second;", "tag_valid  <= head_le_hdr;")):
    assert old in s, "RED patch anchor moved -- update run_pts_assoc.sh: " + old
    s = s.replace(old, new)
open(sys.argv[1] + '/pts_assoc.sv', 'w').write(s)
PYEOF
  if ! iverilog -g2012 -D__IVERILOG__ -I rtl/mpeg2 -o "$red/sim" \
      rtl/mpeg2/vld.v rtl/mpeg2/getbits.v "$red/pts_assoc.sv" bench/dvd/pts_assoc_tb.sv; then
    echo "  RED arm BUILD FAILED -- the arm proves nothing"; rc=1
  else
    vvp "$red/sim" +STEM="$FIX/pts_thayer" 2>&1 | grep -v '^VCD' > "$red/red.log" || true
    if [ ! -s "$red/red.log" ]; then
      echo "  RED arm produced NO OUTPUT -- not a verdict"; rc=1
    elif grep -q "^FAIL \[B\] pic" "$red/red.log" && ! grep -q "^FAIL pos" "$red/red.log"; then
      echo "  RED arm failed as it must: $(grep -c '^FAIL \[B\] pic' "$red/red.log") picture(s) mis-tagged"
    else
      echo "  RED arm did NOT fail [B] -- the second-field rule is not load-bearing"; rc=1
    fi
  fi
  rm -rf "$red"
else
  echo "== pts_assoc_tb pts_thayer RED: SKIPPED (no fixture) =="
fi

# ---- [C] the VBUF path across a flush (epoch-tagged reads, vbuf_pos) --------
# A shorter cut: the real vld through the real framestore is slow, and the
# flush hazard needs only a few pictures either side of it.
if [ -n "$APOLLO" ]; then
  python3 tools/pts_map.py "$APOLLO" --start-frac 0.05 --sectors 330 --cut "$FIX/pts_apollo_s"
fi
if [ -f "$FIX/pts_apollo_s.hex" ]; then
  echo "== pts_chain_tb (GREEN) =="
  iverilog -g2012 -D__IVERILOG__ -I dvd/mem_override -I rtl/mpeg2 -o bench/dvd/pts_chain_sim \
      $CHAIN_SRC bench/dvd/pts_chain_tb.sv
  bg vvp bench/dvd/pts_chain_sim +STEM="$FIX/pts_apollo_s"

  # RED: framestore_response accepting BOTH epochs = the pre-fix routing (every
  # in-flight read lands in the read fifo after the flush). Rebuilt from the
  # shipping source so the arm cannot rot into a copy of an RTL that no longer
  # exists; it must FAIL [C2]/[C3].
  echo "== pts_chain_tb (RED: epoch compare removed; must FAIL) =="
  red=$(mktemp -d)
  python3 - "$red" <<'PYEOF'
import sys
s = open('rtl/mpeg2/framestore_response.v').read()
old = "vbr_wr_en <= (tag_rd_dta == (vbuf_epoch ? TAG_VBUF1 : TAG_VBUF)) && tag_rd_valid;"
assert old in s, "RED patch anchor moved -- update run_pts_assoc.sh"
s = s.replace(old, "vbr_wr_en <= ((tag_rd_dta == TAG_VBUF) || (tag_rd_dta == TAG_VBUF1)) && tag_rd_valid;")
open(sys.argv[1] + '/framestore_response.v', 'w').write(s)
PYEOF
  # ⚠ CHECK THE BUILD. Without this, a RED arm that fails to COMPILE produces no
  # output, the grep finds no FAIL line, and the arm reports "the epoch check is not
  # load-bearing" -- which is indistinguishable from the check genuinely being inert
  # and is exactly how a broken gate reads as a finding about the RTL. Same for a sim
  # that is killed: an empty log must be an ERROR, never a verdict.
  if ! iverilog -g2012 -D__IVERILOG__ -I dvd/mem_override -I rtl/mpeg2 -o "$red/pts_chain_red" \
      $(echo $CHAIN_SRC | sed "s#rtl/mpeg2/framestore_response.v#$red/framestore_response.v#") \
      bench/dvd/pts_chain_tb.sv; then
    echo "  RED arm BUILD FAILED -- the arm proves nothing; fix the build before reading this suite"; rc=1
    rm -rf "$red"; return 2>/dev/null || exit 1
  fi
  # ⚠ `|| true` IS LOAD-BEARING. This script runs under `set -euo pipefail` and the
  # RED sim is SUPPOSED to exit non-zero ($fatal) -- that is the whole point of the
  # arm. The original ran it inside an `if`, which set -e exempts; hardening it into
  # a bare statement made the script DIE SILENTLY here, before any verdict printed,
  # and the suite reported "== FAILURES ==" with nothing to point at. A gate that was
  # rewritten to stop it reporting a non-verdict was made to abort instead, which is
  # strictly worse. Measured 2026-09-07.
  vvp "$red/pts_chain_red" +STEM="$FIX/pts_apollo_s" 2>&1 | grep -v '^VCD' > "$red/red.log" || true
  if [ ! -s "$red/red.log" ]; then
    echo "  RED arm produced NO OUTPUT (killed, or the fixture is missing) -- not a verdict"; rc=1
  elif grep -q "^FAIL \[C[23]\]" "$red/red.log"; then
    echo "  RED arm failed as it must ($(grep -c '^FAIL' "$red/red.log") FAIL lines)"
  else
    echo "  RED arm did NOT fail -- the epoch check is not load-bearing"; rc=1
  fi
  rm -rf "$red"
else
  echo "== pts_chain_tb: SKIPPED (no fixture) =="
fi

reap
[ $rc -eq 0 ] && echo "== ALL GREEN ==" || echo "== FAILURES (rc=$rc) =="
exit $rc
