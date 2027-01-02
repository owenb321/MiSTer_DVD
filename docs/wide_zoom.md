# Zoom: a letterboxed 4:3 film fills a 16:9 display

**Status (2027-01-01):** ✅ HW on the rig over HDMI; fit PASS, 35,067 ALMs (+291), M10K and
DSP unchanged, SEED 7. ✅ by eye (Army of Darkness, maintainer, 2027-01-01).

`Aspect Ratio = Zoom` (`O[20:19]` value 3, unused before, so no config-version bump).

## The rule

Many older DVDs store a 16:9 or wider film letterboxed in a 4:3 picture, so a 16:9 display
shows black on all four sides. The middle three quarters of a 4:3 picture's rows are exactly
16:9. `dvd/zoom_ctl.sv` takes `z = h >> 3` lines off the top and the bottom (60 of 480, 72 of
576, 30 of 240) and `emu.sv` reports 16:9 to the scaler, which fills the screen. The HDHR core
ships the same rule, as a crop in its fit stage.

**Why VGA_DE and not the decoder's crop.** This core has no fit stage: HDMI's scaler is given
the raster. Dropping DE on the cut lines makes those lines blanking to `ascal`, at no cost to
the decoder or the display path.

## When it applies

`zoom_ok` in `dvd/emu.sv`, and each term's reason:

| Term | Why |
|---|---|
| a disc is in (`media_seen`) | the idle screen has its own 16:9 rule |
| Progressive raster | at 480i the same signal feeds the CRT. HDHR's 480i case re-fits the picture, which needs the fit stage |
| not Direct Video | the display would lose lines of its mode |
| the picture is 4:3 (`~ar_wide_auto_eff`) | on 16:9 content, Zoom is Auto |
| no disc menu, no VCD list | menus keep their edges |
| no Letterbox/Crop, no Overscan | they already own the picture's rows |

Analog pins on a 31 kHz display: the cut lines are black, the picture keeps its shape.

**Buttons over a film** (`in_title_hli`, or a menu HLI parsed and about to arm) suspend Zoom,
and it stays off for 20 s after the last one. Every change of the aspect re-initialises the
scaler, and a game's buttons come and go between clips, so following them would flap. A disc
that keeps buttons armed through a whole film never zooms.

A menu's buttons stay armed for a moment after it is left. They only count once they have
lasted 2 s into the film (`STALE`), or every film started from a menu would begin with 20 s
unzoomed, as the first build did on the rig.

Everything changes at a frame boundary.

## What follows the cut

- **HUD, seek bar, track names, logo:** the Overscan translation (`ov_vy`, `ov_ah`) with
  Zoom's top and height.
- **Subtitles:** `dvd/sub_anchor.sv` at scale 1 (`rcp` 65535, which places every row on
  itself) with 16 rows above the last one shown as the picture's bottom. A line in the
  bottom bar moves up only as far as that. One in the top bar is cut.
- **Not moved:** the `O[2]` diagnostic blocks at the top of the raster. Turn Zoom off to read
  them.

## The Aspect button

`dvd/aspect_ctl.sv` cycles four values now. It is the control on Progressive, so it reaches
Zoom. The popup reads `ASPECT ZOOM` (`dvd/fw/hud.h`).

## Gate

`bench/dvd/run_zoom.sh --red`, which includes `tools/check_zoom_wiring.py`.

## Not built

Zooming 480i, a 2.35:1 zoom, pan, and reading the picture's own bars to switch by itself.
