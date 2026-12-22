#!/usr/bin/env bash
# =============================================================================
# build_vr_oracles.sh -- build the two INDEPENDENT oracles for DVD-VR support
# =============================================================================
# main/support/dvd/dvd_udf.* and dvd_vr.* are checked against code we did not
# write, so a fixture generator and a reader that share one misunderstanding
# cannot agree their way past the tests (docs/dvd_vr.md "Verification"):
#
#   udfls / udfcat  VideoLAN libudfread 1.1.2 (LGPL-2.1+) -- lists and extracts
#                   files from a UDF image: the filesystem oracle
#   dvd-vr          Pádraig Brady's dvd-vr (GPL-2.0+)     -- parses VR_MANGR.IFO
#                   and extracts each recording from VR_MOVIE.VRO: the IFO oracle
#
# Both are fetched at a PINNED revision into tools/.vr_oracles/ (gitignored) and
# built with plain gcc into tools/bin/ (gitignored), like build_dvd_trace.sh.
# Nothing here ships: these run on a development machine only.
#
# Usage: tools/build_vr_oracles.sh      then: tools/check_vr_oracles.sh
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.vr_oracles"
OUT="$HERE/bin"
mkdir -p "$SRC" "$OUT"

DVDVR_REV="f4cba008bbbd3bd237c1cdd99d1b8356521d377e"   # pixelb/dvd-vr master, 2022-08-23
UDFREAD_TAG="1.1.2"
# GitLab re-generates archive tarballs, so a changed hash is a warning, not an
# error; the tag is what pins the source.
UDFREAD_SHA256="2bf16726ac98d093156195bb049a663e07d3323e079c26912546f4e05c77bac5"

fetch() {   # url dest
    [[ -s "$2" ]] || curl -fsSL -o "$2" "$1"
}

# ---- dvd-vr -----------------------------------------------------------------
fetch "https://codeload.github.com/pixelb/dvd-vr/tar.gz/$DVDVR_REV" "$SRC/dvd-vr.tar.gz"
rm -rf "$SRC/dvd-vr" && mkdir -p "$SRC/dvd-vr"
tar xzf "$SRC/dvd-vr.tar.gz" -C "$SRC/dvd-vr" --strip-components=1
echo "cc  dvd-vr"
gcc -O2 -w -DVERSION='"oracle"' -o "$OUT/dvd-vr" "$SRC/dvd-vr/dvd-vr.c"

# ---- libudfread -------------------------------------------------------------
fetch "https://code.videolan.org/videolan/libudfread/-/archive/$UDFREAD_TAG/libudfread-$UDFREAD_TAG.tar.gz" \
      "$SRC/libudfread.tar.gz"
got="$(sha256sum "$SRC/libudfread.tar.gz" | cut -d' ' -f1)"
[[ "$got" == "$UDFREAD_SHA256" ]] || echo "warning: libudfread tarball hash changed ($got)"
rm -rf "$SRC/libudfread" && mkdir -p "$SRC/libudfread"
tar xzf "$SRC/libudfread.tar.gz" -C "$SRC/libudfread" --strip-components=1
U="$SRC/libudfread/src"
for ex in udfls udfcat; do
    echo "cc  $ex"
    # The HAVE_* macros autoconf would have written into config.h.
    gcc -O2 -w -DHAVE_UNISTD_H -DHAVE_FCNTL_H -DHAVE_PTHREAD_H -pthread \
        -I "$U" -o "$OUT/$ex" "$SRC/libudfread/examples/$ex.c" \
        "$U/udfread.c" "$U/ecma167.c" "$U/default_blockinput.c"
done

echo "built -> $OUT/{dvd-vr,udfls,udfcat}"
