# Video CD and Super Video CD

VCD and SVCD rips play directly from the bin/cue rip — no conversion step. No CSS is ever
involved, so nothing beyond the bare `.rbf` is needed.

A **physical VCD or SVCD disc** plays the same way straight from a USB optical drive — see
[Physical discs](physical-discs.md#video-cd-super-video-cd-from-the-drive). Everything on
this page (what to select does not apply there; everything else — playback, seeking, the
limitations below) is identical either way, since the disc, a `.cue` and a `.bin` rip all
present the core with the same bytes.

## Which file to select

**With [`MiSTer_DVDcss`](../getting-started/what-you-need.md), select the rip's `.cue`.** The
player reads the sheet and plays the disc's data tracks as one, so it does not matter which
`.bin` holds the movie, and any audio tracks on a mixed disc are left out cleanly. Rips
with the sync bytes stripped (**`MODE2/2336`** in the sheet) play this way too. See
[Playing a `.cue`](../getting-started/loading.md#playing-a-cue). A rip packed into a
[`.chd`](../getting-started/loading.md#playing-a-chd) plays the same way.

**On the bare core,** a rip that is one whole-disc `.bin` has everything on this page: just select
it. A rip split into several files gives you the movie only: select the **data-track `.bin`**,
usually the one labelled **"Track 2"**. The small Track 1 is the disc's filesystem, so with
the files apart the player cannot read the menus, and Track 2 plays straight through.

Also accepted, on either:

- **Single-file whole-disc `.bin`** images
- Raw **`.img`** files
- Extracted **`.DAT`** files (the `MPEGAV/AVSEQ01.DAT` from a mounted VCD)

## What happens

The core detects the raw CD sector format by content, strips the sector framing in fabric,
and demuxes the MPEG-1 (VCD) or MPEG-2 (SVCD) system stream inside. Audio plays at the
correct 44.1 kHz pitch, and seeking, pause and A/V sync all work.

SVCD's 480-wide picture fills the screen on both HDMI and the analog CRT output.

## Menus

Many VCDs and SVCDs have menus: a picture with numbered choices. With **Disc Menus** On (the default) the
disc starts at its menu, and it is worked like this:

| To | Gamepad | Keyboard or remote |
|---|---|---|
| Step through the numbers | D-pad ↑ ↓, the popup shows `SELECT n` | Arrow keys |
| Take the number shown | Select | ++enter++ |
| Take a number directly | | ++0++ – ++9++; type two digits for 10 and up |
| Next or previous page | Next / Prev Chapter | ++page-down++ / ++page-up++ |
| Go up a level | Return | ++esc++ |
| Back to the last menu | Menu | ++"M"++ |
| Back to the disc's first screen | Title | ++"T"++ |

Pressing Select before choosing a number takes the disc's own default, if it has one. Some
menus go on by themselves after a while, as the disc's author set; any menu key starts that time again. On discs whose menus say where their choices are on
the screen, the chosen one is highlighted and the arrows move by position.

With **Disc Menus** Off, or on a disc without menus, the films play one after another.

## Chapters and films

Films and the entry points inside them are stops for **Next** and **Previous**. On a disc with menus the disc
decides: a choice can play several parts in a row, and Next and Previous step through those (an SVCD's
through the entry points first) before moving on to the next page. The stops are marked on the seek
bar. The bar and the clock cover the film you are watching. On a disc with several, the status line shows
`TR n/N` and comes up by itself as each new one begins; on a disc with one film it counts the entry points, `CH n/N`.

## Fast forward and rewind

Hold **Fast Fwd** or **Rewind** in a film and it plays at speed, exactly as a DVD does: see
[Controls](../playback/controls.md#during-playback). In a menu the buttons scrub instead.

## When the disc pauses itself

Some discs stop on a picture by themselves: a slide show, a lesson, a quiz. The film goes on after the time
the disc's author chose, or when you press **Play/Pause** or, in a menu, make a choice. Nothing is shown on screen for such a pause.

## Audio: two languages on one disc

Video CDs often put one language on the left channel and another on the right, or a karaoke
song's backing on one side and the singer on the other. Each press of **Audio** while its popup is up steps on:

`AUDIO 1/1 STEREO` → `LEFT` → `RIGHT` → and so on

Left or Right plays that channel from both speakers. A film with a second sound track (some
SVCDs) offers the same three for `2/2` after it.

## Subtitles

An SVCD or CVD can carry up to four subtitle tracks. **Subtitle** shows and steps through them
as on a DVD (`SUB 1/2`, then `SUB OFF`). They are off when a disc is loaded. The lit-up words of a karaoke
SVCD are shown too. These discs are rare and the
player's support is written without one to test on: if yours shows subtitles
wrongly, please [report it](../reference/reporting-a-bug.md).

## Picture

A **VCD is 352×240 (352×288 on PAL)**, so with the analog output running the core gives it a
[native 240p raster](../video/analog-crt.md#native-240p-for-vcds-and-mpeg-1) rather than
doubling every line to reach 480i. It happens automatically and there is nothing to set.

The [status line and seek bar](../playback/controls.md) are drawn to fit the picture, and look
the same as on a DVD. On an SVCD with **Video Output** on Progressive the letters are narrower.

## CD-i Digital Video discs

Philips' early movie discs, labelled **"Compact Disc Digital Video"** (for example the
Paramount titles of 1993–94), play the same way. They open with a short logo that has its
own soundtrack, then start the film. The player finishes the logo first and then starts the
film in sync, holding the logo's last picture for about a third of a second in between. The
same happens wherever one MPEG stream ends and another begins, for example between the
movie tracks of a disc played as one through its `.cue`.

Their `.cue` sheets name the track **`CDI/2352`**, and they are accepted like a VCD's. The
original discs also play from a [USB drive](physical-discs.md#video-cd-super-video-cd-from-the-drive).
The player checks that a CD-i disc actually holds a movie before it plays it, so a CD-i game
in the drive is left alone.

Put a CD-i disc in the drive **before** loading the core. Inserted while the core runs, it
keeps the drive busy for a minute or two: `DRIVE BUSY` shows, and the film starts once
the drive is free (see [Troubleshooting](../reference/troubleshooting.md#drive-busy)).

## Limitations

- **CD audio tracks on a mixed disc do not play.**
- **2336-byte-sector images need their `.cue`.** Selected directly, only the common
  2352-byte raw format is recognised.
- **Damaged or unusual menu tables fall back to straight playback**: the films play one after
  another, as if the disc had no menus.
- **The clock** is exact on a VCD. On an SVCD it comes from the disc's own time table and is right to about a second.
  An SVCD without that table, or one ripped as a lone "Track 2" file, shows times up to twice too long.
- **No [save states](../playback/save-states.md).**
