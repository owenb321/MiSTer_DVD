#!/usr/bin/env python3
"""make_overscan_pattern.py -- test patterns for Overscan (docs/overscan.md).

Writes MPEG-2 program streams (.mpg, which the core plays as a linear file) of a mid-grey field
with a 1-pixel white frame on the picture's outermost rows and columns, a 40-pixel grid and a
centred circle. Use them to see how much of the picture your set hides (the white frame shows
where the picture ends), and to measure the core's border: with Overscan on, every pixel
outside the shrunk picture is black, so the picture is the non-black rectangle and the white
frame must still be inside it.

  python3 tools/make_overscan_pattern.py [--out DIR] [--secs 30]

Writes ovs_ntsc_720x480.mpg, ovs_pal_720x576.mpg and ovs_sif_352x240.mpg. Needs ffmpeg.
"""
import argparse
import os
import subprocess
import sys

FORMATS = (
    ("ovs_ntsc_720x480.mpg", 720, 480, "30000/1001"),
    ("ovs_pal_720x576.mpg", 720, 576, "25"),
    ("ovs_sif_352x240.mpg", 352, 240, "30000/1001"),
)


def build(path, w, h, rate, secs):
    r = min(w, h) // 3
    vf = ",".join([
        f"drawgrid=w=40:h=40:t=1:c=0x707070",
        f"geq=lum='if(lte(abs(hypot(X-{w}/2,(Y-{h}/2)*{w}/{w})-{r}),1),235,lum(X,Y))':cb=128:cr=128",
        "drawbox=x=0:y=0:w=iw:h=ih:t=1:c=white",
    ])
    cmd = ["ffmpeg", "-y", "-loglevel", "error",
           "-f", "lavfi", "-i", f"color=c=0x606060:s={w}x{h}:r={rate}:d={secs}",
           "-f", "lavfi", "-i", f"anullsrc=r=48000:cl=stereo:d={secs}",
           "-vf", vf, "-pix_fmt", "yuv420p",
           "-c:v", "mpeg2video", "-b:v", "8M", "-maxrate", "9M", "-bufsize", "1835k", "-g", "15",
           "-aspect", "4:3",
           "-c:a", "mp2", "-b:a", "192k", "-f", "vob", path]
    subprocess.run(cmd, check=True)
    print(f"wrote {path} ({w}x{h} @ {rate}, {secs} s)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=".")
    ap.add_argument("--secs", type=int, default=30)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for name, w, h, rate in FORMATS:
        build(os.path.join(a.out, name), w, h, rate, a.secs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
