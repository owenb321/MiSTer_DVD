# MiSTer DVD Player Core

This is a DVD player for the MiSTer. Put a DVD image on the SD card and it plays the way a
set-top player would: the disc's own menus, chapters, subtitles and surround sound, on an
HDMI TV or a CRT.

All the decoding happens in the FPGA. The MiSTer's Linux side only reads the disc for it,
as it would for any other core. Add the optional `MiSTer_DVDcss` Main and it also plays
encrypted images and real discs from a USB drive, and sends surround sound to a receiver
over HDMI.

Built as a fork of [`mrchrisster/MiSTer_MPEG2`](https://github.com/mrchrisster/MiSTer_MPEG2),
itself a MiSTer port of **Koen De Vleeschauwer's `mpeg2fpga`** hardware MPEG-2 decoder
(2007). The video decode datapath is theirs and is largely unmodified; this project adds
everything needed to turn a decoder into a player.

📖 **[Read the manual](https://owenb321.github.io/MiSTer_DVD)** — install, controls, every setting, CRT and
captions, physical discs, troubleshooting.

## How this was built

The RTL in this repository was written by an LLM working under human direction. The
human contribution was research, architecture direction, and hardware QA — reading the
DVD-Video specification and libdvdnav's source to establish correct behaviour, deciding
what to build and in what order, and then running each build on real hardware, finding
what broke, and narrowing it down to a root cause.

That last part is the bulk of the work, and there has been a great deal of it since
development began in June 2026. The `docs/` directory records the reasoning behind most
non-trivial decisions, including the long diagnostic hunts (A/V drift, film cadence,
field-coded discs) where the root cause turned out to be several layers away from the
symptom.

This is stated up front because it is a fair thing for anyone evaluating the code to
know. It is not an endorsement of the approach — draw your own conclusions.

## What works

- **DVD-Video** from a decrypted `.iso` — the disc's own menus, First Play, button
  highlights, chapters, subtitles, multi-angle and still frames, driven by a real
  [DVD virtual machine](https://owenb321.github.io/MiSTer_DVD/reference/compatibility/#navigation)
  validated against libdvdnav. Up to 32 subtitle tracks, with a disc's forced subtitles
  shown even when subtitles are off.
- **A set-top player's transport** — a status line and seek bar, chapter skip, hold
  Fast Forward / Rewind to play a film at 16× up to 480×, frame step, A-B repeat, and
  Stop that remembers your place. See
  [Controls](https://owenb321.github.io/MiSTer_DVD/playback/controls/).
- **[Save states](https://owenb321.github.io/MiSTer_DVD/playback/save-states/)** — eight
  slots per disc plus an autosave, for game discs that keep progress or as a bookmark in a
  film (needs `MiSTer_DVDcss`).
- **Physical discs and CSS-encrypted images** with the optional
  [`MiSTer_DVDcss`](https://owenb321.github.io/MiSTer_DVD/formats/physical-discs/) add-on — no PC decrypt step, and
  encrypted images need no optical drive at all. Images are read about 25 seconds ahead,
  so a network share that stalls doesn't interrupt the film.
- **Video** — MPEG-2 and MPEG-1, NTSC and PAL auto-detected, progressive or native
  480i/576i, [3:2 pulldown for film](https://owenb321.github.io/MiSTer_DVD/video/film-24p/),
  [Weave, Bob or Blend](https://owenb321.github.io/MiSTer_DVD/video/interlaced/#deinterlace)
  for video-sourced material, PAL discs
  [converted to NTSC](https://owenb321.github.io/MiSTer_DVD/video/film-24p/#standard-convert) for 60 Hz-only TVs, and one clock for
  picture, sound, subtitles and captions — so lip sync holds across seeks, menus and mode changes.
- **Audio** — AC-3 (every channel mode), DTS (the core stream, up to 5.1), MP2, and LPCM (up to
  96 kHz and 8 channels, downmixed) decoded
  [entirely in fabric](https://owenb321.github.io/MiSTer_DVD/audio/formats/), with a
  [Night mode](https://owenb321.github.io/MiSTer_DVD/playback/settings/#dynamic-range) for Dolby Digital; AC-3 and DTS as
  [IEC 61937 bitstream](https://owenb321.github.io/MiSTer_DVD/audio/passthrough/) to a receiver — over optical S/PDIF,
  or over HDMI with the custom Main, so 5.1 needs no add-on board. Tracks with no bitstream
  format still play as PCM in that mode, and DTS plays as PCM on a TV that accepts only AC-3.
- **Analog / CRT** — a native 15 kHz 480i/576i raster built from the disc's
  [authored fields](https://owenb321.github.io/MiSTer_DVD/video/analog-crt/), with broadcast-standard composite
  sync: the presentation a set-top player feeds a TV. VCD and MPEG-1 SIF content gets a
  genuine **240p/288p** raster instead of being line-doubled. An adjustable
  [overscan border](https://owenb321.github.io/MiSTer_DVD/video/analog-crt/#overscan-if-your-set-hides-the-pictures-edges)
  brings back edges a CRT hides, and
  [H Offset](https://owenb321.github.io/MiSTer_DVD/video/analog-crt/#h-offset-if-the-picture-is-off-centre)
  centres a picture the set shows off to one side. Engages from `MiSTer.ini` like any other core.
- **[Closed captions](https://owenb321.github.io/MiSTer_DVD/video/closed-captions/)** re-modulated onto line 21 of the
  analog output for your television to decode, exactly as a real player does.
- **[Video CD / SVCD](https://owenb321.github.io/MiSTer_DVD/formats/vcd-svcd/)** — bin/cue rips play directly, with the disc's
  menus, chapters and sound tracks, and so does the disc itself in a drive (needs `MiSTer_DVDcss`). Philips'
  [CD-i Digital Video](https://owenb321.github.io/MiSTer_DVD/formats/vcd-svcd/#cd-i-digital-video-discs)
  movie discs play too, from a `.cue` or the drive.
- **[Audio CDs](https://owenb321.github.io/MiSTer_DVD/formats/physical-discs/#audio-cds)** — put a music CD in
  the drive and it plays, with track skip, a per-track clock and the track names when they are known, the way a DVD player always
  did (needs `MiSTer_DVDcss`). A ripped CD plays the same way from its
  [`.cue` sheet](https://owenb321.github.io/MiSTer_DVD/getting-started/loading/#playing-a-cue), and a
  [`.wav` file](https://owenb321.github.io/MiSTer_DVD/getting-started/loading/#playing-a-wav) plays
  from the bare core.
- **[CHD images](https://owenb321.github.io/MiSTer_DVD/getting-started/loading/#playing-a-chd)** — a decrypted DVD, an audio CD or a
  Video CD / SVCD in one compressed file (needs `MiSTer_DVDcss`).
- **[DVD recorder discs](https://owenb321.github.io/MiSTer_DVD/formats/dvd-vr/)** — DVD-RW and DVD-RAM
  recorded in VR mode, as an image or in the drive, with `MiSTer_DVDcss`. The recordings play
  back to back, with anything erased on the recorder left out; Next/Previous step by recording
  and chapter mark, and the clock runs per recording.
- **Gamepad, keyboard or infrared remote** — every transport action has a
  [built-in key](https://owenb321.github.io/MiSTer_DVD/playback/controls/). With
  `MiSTer_DVDcss`, a USB IR receiver that shows up as a keyboard lets a media remote's
  Play, Stop, Chapter and Menu keys work with nothing to map.

## Known limitations

- **The bare `.rbf` plays decrypted images only.** Physical discs and CSS-encrypted images
  need `MiSTer_DVDcss` plus a user-supplied libdvdcss — as do the Eject and Volume
  buttons, which the core cannot service by itself.
- **DTS decodes as its core stream only** — extensions (DTS-ES 6.1, 96/24) reach a receiver
  through passthrough.
- **Bitstream passthrough over HDMI needs `MiSTer_DVDcss`**; over optical S/PDIF the
  bare `.rbf` is enough.
- **Closed captions are analog-only** and need a television that decodes them. About
  6 NTSC discs in 10 carry them.
- **Interactive DVD games are incomplete.** Most play, but some game discs mis-navigate.
  Film and TV discs are the supported path.

[Full list, with the reasoning →](https://owenb321.github.io/MiSTer_DVD/reference/compatibility/)

## Getting started

1. **Install** — download **`MiSTer_DVD_v<version>.zip`** from the
   [latest release](https://github.com/owenb321/MiSTer_DVD/releases/latest) and extract it
   to the root of your SD card (`/media/fat`).
2. **Add two lines** at the end of `/media/fat/MiSTer.ini` (add the section, don't replace
   the file):

   ```ini
   [DVD]
   main=MiSTer_DVDcss
   ```

3. **Run `install_dvdcss`** once from the MiSTer Scripts menu — it fetches the library that
   decrypts CSS, which nearly every commercial DVD uses.

Then launch **DVD**, and load a disc or an image from `Load Video`.

Steps 2 and 3 are one-time — **updating later is just the new zip.**

> **If a network share gives you a black screen and no error, it is mounted read-only.**
> The framework opens images read-write regardless, so a read-only mount fails silently.
> Only an `.iso` with `MiSTer_DVDcss` installed plays from one.

[Full installation guide →](https://owenb321.github.io/MiSTer_DVD/getting-started/install/)

## Documentation

- **[User manual](https://owenb321.github.io/MiSTer_DVD)** — everything above, properly. Source in [`site/content/`](site/content/).
- **[`docs/`](docs/)** — engineering design notes: the *why* behind the RTL, including the
  long diagnostic hunts and the theories that turned out wrong. **Not a manual.**
- Historical note: `fj#NN` references and quoted commit SHAs come from a pre-publication
  private repository and do not resolve here.

## Building from source

Requires **Quartus 17.0.2 exactly** — newer versions break MiSTer project compatibility.

```bash
./build_release.sh --compile              # native Quartus
USE_DOCKER=1 ./build_release.sh --compile # pinned container
```

The build names itself after the `dev-<slug>` in `CORE_VERSION`, so the `.rbf`, the zip
and the OSD line all identify the same build.

Always use `build_release.sh` rather than `quartus_cpf` directly: MiSTer's loader needs a
*compressed* `.rbf` (~4.3 MB). An uncompressed one (~7 MB) silently fails to configure —
the core appears to load but produces no video on any output.

Module testbenches run under Icarus Verilog; see `bench/dvd/`.
[Full build docs, including `MiSTer_DVDcss` and packaging →](https://owenb321.github.io/MiSTer_DVD/about/building/)

## Licensing

The project as a whole is **GPL-3.0-or-later** — see [LICENSE](LICENSE), with the
component breakdown in [NOTICE](NOTICE).

That falls out of what it is built from rather than being a preference:

| Component | Licence |
|---|---|
| `sys/` — MiSTer framework | GPL, mixed "v2 or later" and "v3 or later" |
| `rtl/` — MPEG-2 decoder, © 2007 Koen De Vleeschauwer | **BSD** ([`mpeg2fpga`](https://opencores.org/projects/mpeg2fpga)) |
| `dvd/`, `bench/dvd/`, `tools/`, `docs/`, `site/` | Original to this project — GPL-3.0-or-later |
| `dvd/ac3/` — the AC-3 decoder | Original RTL, but a **derivative work of liba52** (GPL-2.0-or-later) — see [NOTICE](NOTICE) |

The `sys/` files that are "v2 or later" can be taken to v3, but the "v3 or later" ones
cannot go down to v2, so the combination resolves to GPLv3-or-later. BSD is
GPL-compatible, so `rtl/` folds in while remaining BSD in its own right; its copyright
headers must be retained.

> One wrinkle worth recording: the `rtl/` file headers as vendored carry only the BSD
> *warranty disclaimer* — the grant clauses are not reproduced in them, and no upstream
> distribution in the chain ships a LICENSE file. The licence is established by the
> author's own publication of `mpeg2fpga` on OpenCores, which states "License: BSD".

**Patents are separate, and the MPEG-2 ones have expired.** `rtl/LICENSE-MPEG2` is a
patent notice, not a copyright licence, and it is retained from upstream unchanged. It
warns that commercial use may require a licence from MPEG LA — that warning is now
**stale**: the last US patent in MPEG LA's MPEG-2 portfolio expired in February 2018 and
the licensing programme was wound down, so there is no longer an MPEG-2 pool licence to
take. The other formats this core decodes are in the same position — the AC-3 (Dolby
Digital) patents ran out in 2017, and MPEG-1/MP2 earlier still. None of this is affected
by, and does not affect, the copyright position above.

## Acknowledgements

This core is built on **Koen De Vleeschauwer's** [`mpeg2fpga`](https://opencores.org/projects/mpeg2fpga)
MPEG-2 decoder (2007), ported to MiSTer by **mrchrisster** as
[`MiSTer_MPEG2`](https://github.com/mrchrisster/MiSTer_MPEG2), on the **MiSTer-devel**
framework. Much of what looks like original engineering here is the result of having good
references — libdvdnav, libdvdread and others — to check against. The AC-3 decoder goes
further than checking: it follows **liba52** closely enough to be a derivative work of it,
as [NOTICE](NOTICE) records.

[Full credits, specs and verification oracles →](https://owenb321.github.io/MiSTer_DVD/about/acknowledgements/)
