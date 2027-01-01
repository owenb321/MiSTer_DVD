#!/usr/bin/env bash
# fw_hang_rbf.sh -- cores whose player CPU can be stopped on purpose, to see it recover on a board
# (docs/firmware_model.md 4r).
#
#   USE_DOCKER=1 tools/fw_hang_rbf.sh 1 2 3 6      -> .sim/hang/DVD_hang<n>.rbf
#
# Takes the last full compile (db/, output_files/DVD.sof) as it is and swaps only the firmware in a
# copy of the project, so the logic under test is the shipped build's, bit for bit. 1..5 stop on the
# A-B Repeat key, 6 at every mount (dvd/fw/player.c hang). NEVER ship one: they go to .sim/, not releases/.
# Build the images first (outside the Quartus image): the script does it when it starts on the host.
set -euo pipefail
cd "$(dirname "$0")/.."; ROOT=$PWD; O=.sim/hang
if [ -z "${IN_QUARTUS_DOCKER:-}" ]; then
    for k in "$@"; do
        rm -rf "$O/fw$k"; mkdir -p "$O/fw$k"
        cp dvd/fw/*.[chS] dvd/fw/*.ld dvd/fw/Makefile "$O/fw$k/"
        FW_DIR="$O/fw$k" tools/fw_build.sh HANG="$k" tcm.mif xmem.mif xmem2.mif >"$O/fw$k.log" 2>&1 || { tail -5 "$O/fw$k.log"; exit 1; }
    done
fi
source tools/docker_reexec.sh
maybe_reexec_in_docker "$0" "$@"
P="$O/proj"; rm -rf "$P"; mkdir -p "$P"
cp -r db incremental_db output_files DVD.q?? files.qip sys rtl dvd "$P/" 2>/dev/null || true
cp ./*.sdc ./*.v ./*.vh "$P/" 2>/dev/null || true
for k in "$@"; do
    cp "$O/fw$k/tcm.mif" "$O/fw$k/xmem.mif" "$O/fw$k/xmem2.mif" "$P/dvd/fw/"   # all three, or the image's sum is wrong
    ( cd "$P"; quartus_cdb DVD -c DVD --update_mif; quartus_asm DVD -c DVD ) >"$O/asm$k.log" 2>&1 || { tail -5 "$O/asm$k.log"; exit 1; }
    quartus_cpf -c -o bitstream_compression=on "$P/output_files/DVD.sof" "$O/DVD_hang$k.rbf" >>"$O/asm$k.log" 2>&1
    echo "$O/DVD_hang$k.rbf: $(cmp -l "$P/output_files/DVD.sof" output_files/DVD.sof | wc -l) .sof bytes differ from the build"
done
