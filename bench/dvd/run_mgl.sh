#!/usr/bin/env bash
#
# run_mgl.sh — the issue #48 gate ("MGL loading not working").
#
# Two core-side defects that an MGL launch exposes, both of which end in a picture
# that never recovers:
#
#   iso_reader_mount_tb   an empty/failed mount must stop the reader, not send it
#                         walking LBA 0,1,2,... of an empty slot for ever
#   ps_demux_esrecover_tb the raw-elementary-stream verdict must not be a one-way
#                         door: a flush that lands mid-PES must re-sync on the next
#                         pack instead of shoving PES/audio/nav at the video decoder
#
# The Main-side half of the fix (the InfoMessage-during-MGL freeze) is not
# simulatable here -- it lives in main/support/dvd/dvd_launch.cpp and is gated on
# hardware. Design: docs/mgl_launch.md.
#
# Default: the GREEN suite; everything must pass.
#
# --red: runs the remount mutation (3. below, a firmware mutant). There is no plusarg model for the first two -- the pre-fix behaviour is three
# reverted RTL lines, and modelling it in the bench would just restate the RTL. The
# measured RED numbers are recorded in each bench's header, and reproducing them
# means reverting those lines by hand. Both benches measure a property of what the
# hardware DOES (requests issued, bytes demuxed onto which port), not a signal the
# fix names, so neither can become a golden model that agrees with its own RTL.
#
set -e
cd "$(dirname "$0")/../.."

echo "### build"
iverilog -g2012 -o bench/dvd/iso_reader_mount_sim \
  dvd/dvd_iso_reader.sv dvd/bcd_time_add.sv bench/dvd/iso_reader_mount_tb.sv
iverilog -g2012 -o bench/dvd/ps_demux_esrecover_sim \
  dvd/ps_demux.sv bench/dvd/ps_demux_esrecover_tb.sv

echo
echo "### 1. mount: empty image, re-mount, mount-over-in-flight-read"
vvp bench/dvd/iso_reader_mount_sim

echo
echo "### 2. ps_demux: raw-ES verdict must be escapable"
vvp bench/dvd/ps_demux_esrecover_sim

echo
echo "### 3. mount on top of a firmware READ: the new disc is judged, not the old one"
iverilog -g2012 -y dvd -Y .sv -o bench/dvd/iso_reader_remount_sim \
  dvd/dvd_iso_reader.sv bench/dvd/iso_reader_remount_tb.sv
vvp bench/dvd/iso_reader_remount_sim | tee /dev/stderr | grep -q "ISO_READER_REMOUNT_TB: ALL TESTS PASSED"

if [ "${1:-}" = "--red" ]; then
  # The probe judges what is already in the reader's buffer instead of reading byte 0 of the
  # disc just mounted: [P] must fail (a plain image after a raw one). (Until job 9 the arm was the reader's stale
  # pb_skip, which made the RTL's probe do exactly that, on [B] only. The probe is firmware
  # now and reads through parse_buf, so the reader's rbuf options no longer reach it; the
  # mount still clears them.)
  mkdir -p .sim/mgl
  defs=$(bench/dvd/fw_mut.sh .sim/mgl/fw rd_mount.h '/case M_START:/,/return;/s/RD_READ = 0u;//') \
    || { echo "RED: stale anchor"; exit 1; }
  mapfile -t defs <<< "$defs"
  iverilog -g2012 -y dvd -Y .sv "${defs[@]}" -o .sim/mgl/remount dvd/dvd_iso_reader.sv bench/dvd/iso_reader_remount_tb.sv
  timeout 300 vvp .sim/mgl/remount > .sim/mgl/remount.log || true
  got=$(grep -oE "FAIL \[[APB]\]" .sim/mgl/remount.log | sort -u | tr '\n' ' ')
  [ "$got" = "FAIL [P] " ] || { echo "RED remount: got '$got', expected FAIL [P]"; exit 1; }
  echo "### red: a probe that does not read byte 0 fails [P] as expected"
fi

echo
echo "### run_mgl.sh: ALL GREEN"
