#!/usr/bin/env python3
"""check_vr_oracles.py — prove the DVD-VR fixtures against code we did not write.

main/tests/dvd_vr_test.cpp checks our reader against tools/vr_fixture.py's
expected.bin. That only means something if expected.bin is itself right, so this
script checks the fixture with two independent implementations (built by
tools/build_vr_oracles.sh):

  1. libudfread's udfcat must extract, from each fixture image, files
     byte-identical to the loose VR_MANGR.IFO / VR_MOVIE.VRO the generator wrote:
     the UDF structure says what the generator claims it says.
  2. pixelbeat dvd-vr must extract, from the loose IFO + VRO, recordings whose
     concatenation IS expected.bin: the IFO says what the generator claims.

Known, deliberate differences from the oracles -- each is a place where WE are
right and the oracle is not, and each is asserted here rather than hidden:
  - libudfread ignores the deleted bit on a directory entry and does not follow
    type-3 allocation-extent continuations, so it is not run on the "deleted" or
    "aed" variants (our reader is, by main/tests/dvd_vr_test.cpp);
  - dvd-vr applies the IFO aspect to an MPEG-1 recording's sequence header, where
    those four bits are a PIXEL aspect ratio; we leave MPEG-1 alone, so its one
    rewritten nibble is compared as the value dvd-vr writes, not ours;
  - dvd-vr extracts a CPRM-scrambled recording (with a warning); we skip it.

Usage: tools/check_vr_oracles.py [FIXTURE_ROOT]     (default: generate into a temp dir)
Exits non-zero on any disagreement.
"""

import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "bin")
BS = 2048

UDFCAT_VARIANTS = ["basic", "longad", "efe", "anchor_end", "videots"]
ALL_VARIANTS = UDFCAT_VARIANTS + ["aed", "deleted", "sparable", "spared", "vat", "allcprm"]

fails = 0

def check(what, ok, detail=""):
    global fails
    print(("  ok   " if ok else "  FAIL ") + what + (f"  ({detail})" if detail and not ok else ""))
    if not ok:
        fails += 1

def run(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, capture_output=True)

def read(p):
    with open(p, "rb") as f:
        return f.read()

def main():
    for tool in ("udfcat", "dvd-vr"):
        if not os.path.exists(os.path.join(BIN, tool)):
            sys.exit(f"{tool} not built -- run tools/build_vr_oracles.sh first")

    # absolute: dvd-vr runs in a temp dir of its own
    root = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else tempfile.mkdtemp(prefix="vr_oracles_")
    for v in ALL_VARIANTS:
        d = os.path.join(root, v)
        if not os.path.exists(os.path.join(d, "disc.img")):
            subprocess.run([sys.executable, os.path.join(HERE, "vr_fixture.py"), d,
                            "--variant", v], check=True)

    print("### libudfread: the UDF image holds the files the generator wrote")
    for v in UDFCAT_VARIANTS:
        d = os.path.join(root, v)
        for name in ("VR_MANGR.IFO", "VR_MOVIE.VRO"):
            r = run([os.path.join(BIN, "udfcat"), os.path.join(d, "disc.img"), "/DVD_RTAV/" + name])
            check(f"{v}: udfcat {name} == loose file", r.stdout == read(os.path.join(d, name)),
                  f"{len(r.stdout)} vs {len(read(os.path.join(d, name)))} bytes; {r.stderr[-120:]!r}")
    for v in ("sparable",):
        r = run([os.path.join(BIN, "udfcat"), os.path.join(root, v, "disc.img"), "/DVD_RTAV/VR_MOVIE.VRO"])
        check(f"{v}: libudfread refuses it too", r.returncode != 0 and not r.stdout)

    print("### dvd-vr: the IFO describes the recordings the generator intended")
    d = os.path.join(root, "basic")
    with tempfile.TemporaryDirectory() as t:
        r = run([os.path.join(BIN, "dvd-vr"), "-n", "prog", os.path.join(d, "VR_MANGR.IFO"),
                 os.path.join(d, "VR_MOVIE.VRO")], cwd=t)
        out = r.stdout.decode(errors="replace")
        err = r.stderr.decode(errors="replace")
        check("dvd-vr exits 0", r.returncode == 0, err[-200:])
        check("dvd-vr sees 4 programs", "Number of programs: 4" in out, out[-200:])
        check("dvd-vr flags exactly one encrypted program", err.count("program is encrypted") == 1, err)
        vobs = sorted(f for f in os.listdir(t) if f.endswith(".vob"))
        check("dvd-vr wrote 4 recordings", len(vobs) == 4, str(vobs))
        # Program 4 is the CPRM one; we skip it. Program 2 is MPEG-1: undo the one
        # nibble dvd-vr rewrites there (see the module docstring).
        parts = []
        for i, f in enumerate(vobs[:3]):
            data = bytearray(read(os.path.join(t, f)))
            if i == 1:
                for s in range(0, len(data), BS):
                    j = data.find(b"\x00\x00\x01\xB3", s, s + BS)
                    if j >= 0:
                        check("dvd-vr rewrote the MPEG-1 aspect (the known deviation)",
                              data[j + 7] >> 4 == 3)
                        data[j + 7] = (1 << 4) | (data[j + 7] & 0x0F)
            parts.append(bytes(data))
        got = b"".join(parts)
        exp = read(os.path.join(d, "expected.bin"))
        check("dvd-vr recordings 1..3 concatenated == expected.bin", got == exp,
              f"{len(got)} vs {len(exp)} bytes")

    d = os.path.join(root, "allcprm")
    with tempfile.TemporaryDirectory() as t:
        r = run([os.path.join(BIN, "dvd-vr"), "-n", "prog", os.path.join(d, "VR_MANGR.IFO"),
                 os.path.join(d, "VR_MOVIE.VRO")], cwd=t)
        err = r.stderr.decode(errors="replace")
        check("allcprm: dvd-vr flags all 4 programs encrypted", err.count("program is encrypted") == 4, err)

    print("oracles: " + ("PASS" if not fails else f"{fails} FAILED"))
    sys.exit(1 if fails else 0)

if __name__ == "__main__":
    main()
