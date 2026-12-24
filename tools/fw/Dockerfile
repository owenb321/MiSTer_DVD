# The firmware toolchain (docs/firmware_model.md phase 1): a pinned Debian image with
# its packaged bare-metal RISC-V gcc and picolibc. Built and run by tools/fw_build.sh,
# the same way tools/docker_reexec.sh runs the pinned Quartus. The built image under
# dvd/fw/ is committed, so a Quartus build never needs this.
#
# Pinned: the base by digest, every package by version. Changing either changes the
# code the CPU runs; rebuild dvd/fw and commit the new image with it.
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends \
      gcc-riscv64-unknown-elf=12.2.0-14+deb12u1+11+b2 \
      binutils-riscv64-unknown-elf=2.40-2+4+b1 \
      picolibc-riscv64-unknown-elf=1.8-1 \
      gcc=4:12.2.0-3 libc6-dev=2.36-9+deb12u15 \
      make python3 \
 && rm -rf /var/lib/apt/lists/*
