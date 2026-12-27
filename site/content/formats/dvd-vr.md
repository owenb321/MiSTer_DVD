# DVD recorder discs (DVD-VR)

Discs recorded on a set-top DVD recorder or a DVD camcorder in **VR mode** play their
recordings back to back, in the order they were recorded. VR mode is the one that let
you edit and erase on the recorder afterwards. These are usually DVD-RW or DVD-RAM, and
almost nothing modern plays them.

!!! note "A disc in the drive needs `MiSTer_DVDcss`"
    An image of a recorder disc plays with the stock MiSTer Main. A disc in a USB drive
    needs the custom Main, the same one every [physical disc](physical-discs.md) does.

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
- **Each recording is its own track.** The seek bar and the clock cover the recording
  you are watching, like a track on an audio CD: the clock starts at 0:00 at each
  recording and the total is that recording's length, read from the disc's index, so
  it is right from the first second even when the disc mixes recording modes.
  **Next** and **Previous** step between recordings and also stop at the chapter marks
  the recorder wrote (many recorders add one every 10 minutes, and any you placed
  yourself count too). **Previous** restarts the current one if you are more than about 3
  seconds in. Holding Fast Forward to the end of a recording carries on into the next.
- **The player tells you which title you are on.** The status line shows `TT 2/6`:
  recording 2 of 6. Each time a new recording begins, whether you skipped to it or
  it simply came next, the status line comes up by itself with `TITLE 3/6` beneath it
  and the clock back at 0:00. A disc with several titles says `TITLE 1/6` as it starts.
  Chapter marks are not numbered: a Next onto one just moves the clock and the bar
  forward. When you press Next several times quickly, the number updates when the
  player lands, not as you press.
- **Pause, seek, hold-to-scrub and [D-pad seek](../playback/controls.md#d-pad-seek)**
  work as they do for a `.mpg`, inside the current recording.
- **Widescreen camcorder footage shows as 16:9.** Many camcorders mark a 16:9 recording as
  4:3 inside the video itself and record the real shape only in the disc's index. The
  core takes the shape from the index.
- Expect a brief hiccup where one recording ends and the next begins. The recorder's
  clock jumps there, so the core resynchronises picture and sound, the same way it does
  after a seek.

## Limits

- **Inside a recording the clock is an estimate.** It is exact at the start and the end
  of each recording, but in between it assumes the recording ran at an even rate. A
  recorder spends more data on busy scenes than quiet ones, so partway through a long
  recording the clock can be ahead or behind: one 23-minute recording read about 15
  seconds ahead near its 20-minute mark, then caught up by the end. Like every
  linear file, it also runs a second or two ahead of the picture, so the clock resets
  for the next recording just before you see it begin.
- **No chapter notches on the seek bar.** The title counter shows two digits, so on a
  disc with more than 99 recordings it stays at 99, though Next still reaches them all.
- **The title popup comes a moment early.** Like the clock, it runs a second or two
  ahead of the picture, so `TITLE 3/6` can appear just before the old recording ends.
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
  still plays, and a message says how many were skipped (`PROTECTED 02`, or a longer one
  from `MiSTer_DVDcss`). If every recording is protected, the disc does not play at all
  and the message stays up.
- **DVD-R discs recorded in VR mode are not supported.** They use a filesystem layout
  the reader does not handle. With `MiSTer_DVDcss` the reason is written to
  `/tmp/dvd_report.log`. DVD-RW
  discs from a set-top recorder are supported, including the layout that lets the drive
  move worn sectors to spare areas.
- **Still photos and audio-only recordings** on the disc are not played.
- **The [support bundle](../reference/reporting-a-bug.md) chord does not work on a
  recorder disc.** Describe the problem in words instead.
