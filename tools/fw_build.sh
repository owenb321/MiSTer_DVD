#!/usr/bin/env bash
# fw_build.sh -- build the player firmware (dvd/fw) in the pinned toolchain image.
#
#   tools/fw_build.sh            # make -C dvd/fw
#   tools/fw_build.sh clean      # any make target
#
# The image is tools/fw/Dockerfile, tagged by the Dockerfile's hash so a change to the
# pins builds a new image. Runs as the caller's UID so outputs stay host-owned.
# FW_NATIVE=1 skips Docker and uses riscv64-unknown-elf-* from PATH (not pinned).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${FW_NATIVE:-0}" = "1" ]; then
    exec make -C "$ROOT/dvd/fw" "$@"
fi
TAG="mister-dvd-fw:$(sha256sum "$ROOT/tools/fw/Dockerfile" | cut -c1-12)"
if ! docker image inspect "$TAG" >/dev/null 2>&1; then
    docker build -q -t "$TAG" "$ROOT/tools/fw" >/dev/null
fi
exec docker run --rm -u "$(id -u):$(id -g)" -v "$ROOT:$ROOT" -w "$ROOT" "$TAG" \
    make -C "$ROOT/dvd/fw" "$@"
