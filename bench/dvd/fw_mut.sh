#!/usr/bin/env bash
# fw_mut.sh -- build a mutant of the player firmware for a reader bench's --red arm.
#
#   out=$(bench/dvd/fw_mut.sh <dir> <file in dvd/fw> <sed-expr>) || <the arm fails>
#   out=$(bench/dvd/fw_mut.sh <dir> vm.h @<arm>)      a tools/vm_host.py MUT arm (the VM)
#   mapfile -t defs <<< "$out"; iverilog "${defs[@]}" ...
#
# Copies dvd/fw to <dir>/fw, applies <sed-expr> to <file>, builds player.hex (which also
# writes player.xhex), and prints, one per line (each a single argument, quotes included:
# the macros are string literals), the iverilog defines that make bench/dvd/reader_fw.svh
# load the mutant: -DRFW_HEX (the TCM image) and -DFW_XHEX_DEF (the XMEM image). Both are
# needed: a changed XMEM function moves addresses the TCM code calls.
#
# Why: since phase 3 the reader's parse decisions are C (docs/firmware_model.md §4d-§4f), so
# a runner whose mutation used to patch dvd_iso_reader.sv patches the firmware instead.
# <dir> must be inside the repository (tools/fw_build.sh mounts only the repository).
# Exit 2 when the sed matched nothing (a stale mutation), 3 when the build failed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$1 file=$2 expr=$3
rm -rf "$dir"; mkdir -p "$dir"
cp -r "$ROOT/dvd/fw" "$dir/fw"
rm -f "$dir/fw"/player.{elf,bin,hex,xbin,xhex}
if [[ $expr == @* ]]; then
    python3 "$ROOT/tools/vm_host.py" --mutate "${expr#@}" "$dir/fw/$file" || exit 2
else
    sed -i -e "$expr" "$dir/fw/$file"
fi
if cmp -s "$ROOT/dvd/fw/$file" "$dir/fw/$file"; then
    echo "fw_mut: the sed matched nothing in $file (mutation is stale)" >&2; exit 2
fi
if ! FW_DIR="$dir/fw" "$ROOT/tools/fw_build.sh" player.hex >"$dir/build.log" 2>&1; then
    echo "fw_mut: build failed, see $dir/build.log" >&2; exit 3
fi
printf '%s\n' "-DRFW_HEX=\"$dir/fw/player.hex\"" "-DFW_XHEX_DEF=\"$dir/fw/player.xhex\""
