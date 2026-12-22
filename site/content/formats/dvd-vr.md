# DVD recorder discs (DVD-VR)

Discs recorded on a set-top DVD recorder or a DVD camcorder in **VR mode** play their
recordings back to back, in the order they were recorded. VR mode is the one that let
you edit and erase on the recorder afterwards. These are usually DVD-RW or DVD-RAM, and
almost nothing modern plays them.

!!! note "Needs `MiSTer_DVDcss`"
    Recorder discs are read by the custom Main, the same one
    [physical discs](physical-discs.md) use. Install it first. The stock MiSTer Main
    cannot read a recorder disc's filesystem.

## Is my disc a VR disc?

Look at the disc on a PC:

| You see | What it is | On this core |
|---|---|---|
| A `DVD_RTAV` folder with `VR_MOVIE.VRO` inside | **VR mode**, what this page is about | Plays, as described below |
| A `VIDEO_TS` folder | Ordinary DVD-Video. **+R/+RW** recorder discs and **finalized** Video-mode −R/−RW discs are this. | Plays like any DVD, [with menus](../playback/controls.md) |
| Neither, or the PC cannot read it | Usually an **unfinalized** disc | Finalize it in the recorder that made it |

## Playing one

- **From an image:** copy the whole disc to a `.iso` or `.img` file (for example with
  `dd` or `ddrescue` on Linux, or ImgBurn's *Read* mode on Windows), put it in
  `/media/fat/games/DVD/`, and load it like any DVD image. A copy of the files alone is
  not enough, because the core needs the disc's filesystem to find the recordings. If
  all you have is a loose `VR_MOVIE.VRO`, renaming it to `.mpg` plays everything in it
  straight through, erased material included.
- **From the drive:** put the disc in a USB DVD drive while the core is running, the same
  as a [physical DVD](physical-discs.md). **DVD-RAM needs a drive that reads DVD-RAM.**
  Most multi-format drives do, and many older DVD-ROM drives do not. If the drive has
  been sitting idle, the start can freeze for about half a second and stutter for a few
  seconds while the disc spins up. Picture and sound stay in sync, and playback is
  smooth once the drive is up to speed.

## What you get

- **Every recording, in recording order, as one continuous programme.** A recording you
  erased on the recorder is gone here too.
- **Pause, seek, hold-to-scrub and [D-pad seek](../playback/controls.md#d-pad-seek)**
  work as they do for a `.mpg`, and the on-screen clock runs. As with a `.mpg`, the
  total running time is an estimate from how fast the stream is going, so it can read
  long for the first minute (a recorder's opening seconds are often a still screen) and
  settles as the disc plays.
- **Widescreen camcorder footage shows as 16:9.** Many camcorders mark a 16:9 recording as
  4:3 inside the video itself and record the real shape only in the disc's index. The
  core takes the shape from the index.
- Expect a brief hiccup where one recording ends and the next begins. The recorder's
  clock jumps there, so the core resynchronises picture and sound, the same way it does
  after a seek.

## Limits

- **No next-recording or chapter buttons.** The disc plays as one long stream. Use seek
  to move between recordings. Chapter marks the recorder wrote are ignored.
- **On a disc that mixes recording modes, the clock is unreliable.** The core estimates
  the time from how fast the stream is going, and each mode (XP, SP, LP, EP…) records at
  a different rate. So when the mode changes, both the elapsed and the total time jump
  and keep drifting. A disc recorded in one mode reads much closer.
- **Recordings made in different quality modes play, but the change is visible.** A disc
  can hold SP, LP and EP recordings at different resolutions and bitrates, and each plays
  at its own. Expect a hiccup at the boundary; on a CRT, a change between full-height and
  half-height recordings also switches the output mode, the same as changing it in the
  OSD would.
- **Whether recorded closed captions show depends on the recorder.** Some recorders
  store them the way a commercial DVD does, and the
  [caption support](../video/closed-captions.md) shows them. Others keep them only in a
  side channel the core skips, and then they do not show.
- **Only whole recordings are followed.** Playlists you built on the recorder are
  ignored, and so are scenes you *hid* inside a recording: you get the original
  recordings.
- **Copy-protected recordings are skipped.** Broadcasts marked "copy once" are recorded
  with CPRM protection, which cannot be played outside the recorder. The rest of the disc
  still plays, and a message says how many were skipped. If every recording is protected,
  the disc does not play at all and the message says so.
- **DVD-R discs recorded in VR mode are not supported.** They use a filesystem layout
  the reader does not handle. The reason is written to `/tmp/dvd_report.log`. DVD-RW
  discs from a set-top recorder are supported, including the layout that lets the drive
  move worn sectors to spare areas.
- **Still photos and audio-only recordings** on the disc are not played.
- **The [support bundle](../reference/reporting-a-bug.md) chord does not work on a
  recorder disc.** Describe the problem in words instead.
