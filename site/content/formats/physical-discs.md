# Physical discs and encrypted ISOs

Playing a **physical DVD** from a USB optical drive, or a **CSS-encrypted image** with no
PC decrypt step, uses two pieces alongside the core: a small custom MiSTer *Main* called
**`MiSTer_DVDcss`**, and **libdvdcss**. The
[install guide](../getting-started/install.md) covers setting both up in two short steps;
this page is the detail, plus the drive region tool.

Both feed decrypted sectors to the core over the same path a mounted image already uses, so
the FPGA side is unchanged — and a decrypted image still takes the fast direct path, so
having them installed costs nothing.

`MiSTer_DVDcss` also reads **DVD recorder discs** (VR mode), in the drive or as an image;
libdvdcss is not involved there. See [DVD recorder discs](dvd-vr.md).

## 1. Install the binary

If you extracted the release zip, `MiSTer_DVDcss` is already at your SD-card root — skip to
step 2. Otherwise download the `MiSTer_DVDcss` release asset and put it at:

```
/media/fat/MiSTer_DVDcss
```

!!! danger "Do not overwrite the stock `/media/fat/MiSTer`"
    Both files live side by side. `MiSTer_DVDcss` is an *additional* Main used only by this
    core, not a replacement for the one that boots your MiSTer.

## 2. Point the DVD core at it

Add this at the end of `/media/fat/MiSTer.ini`, after everything already there. Add the
section, do not replace the file:

```ini
[DVD]
main=MiSTer_DVDcss
```

`main=` is a stock MiSTer feature: whenever the DVD core is loaded, MiSTer runs
`MiSTer_DVDcss` instead of the stock Main. Every other core is unaffected.

With that in place: open the core with a disc in the drive and it plays; insert a disc while
the core is open and it plays; eject to stop, with **Eject** (B19) or the drive's own button. Remove the `[DVD]` section, or the binary, and
the core reverts to image-only playback with the stock Main — nothing else changes.

While a disc from the drive is loaded, the OSD's `Load Video` row starts with a small
**disc icon** and shows the disc's volume label, the name its maker gave it (for example
`STAR_WARS_TFA`). A disc with no usable label reads `DVD in drive`, `Video CD in drive` or
`Audio CD in drive`. An image or file loaded from storage keeps the usual arrow and its
file name, so the row always tells you which of the two is playing.

A scratch over the disc's navigation data is read around: when a sector of a menu or
chapter file can't be read, the same sector of its backup copy is used instead (see
[Troubleshooting](../reference/troubleshooting.md#a-scratched-disc-has-no-menus-or-chapters)).

This also plays a physical **[Video CD or Super Video CD](vcd-svcd.md)**, or a CD-i Digital
Video disc, from the same drive — see the next section, since it needs none of the CSS/libdvdcss steps below.

## Video CD / Super Video CD from the drive

VCD and SVCD carry no copy protection of any kind, so playing one from the drive needs
nothing past step 2 above — no libdvdcss, no region. Insert the disc and it plays, exactly
like a DVD-Video disc.

[Menus, chapters, sound tracks and subtitles](vcd-svcd.md#menus) work as they do from an image. CD audio
tracks on a mixed disc do not play.

Philips' earlier **[CD-i Digital Video](vcd-svcd.md#cd-i-digital-video-discs)** movie discs,
labelled "Compact Disc Digital Video", play from the drive in the same way. Before mounting
one, the player reads a few places on the disc to check that it holds a movie, which adds a
moment to the start. Playback then begins at the disc's first movie file (the opening
warning card), skipping the program a CD-i player would load first. A CD-i game disc is not
mounted. Insert a CD-i disc before loading
the core: put in while the core runs, it shows `DRIVE BUSY` for a minute or two first.

## 3. libdvdcss

Most commercial discs — and raw image rips of them — are CSS-encrypted. Decrypting them
needs **libdvdcss**, which is **not part of MiSTer and is not shipped here**. It is loaded
at runtime from a copy you provide. Unencrypted discs and already-decrypted images need
nothing.

The release zip puts the installer in your MiSTer **Scripts** menu — run **install_dvdcss**
there. If you did not use the zip, download the `install_dvdcss.sh` asset and drop it in
`/media/fat/Scripts/`.

It fetches a prebuilt glibc/armhf `libdvdcss.so.2` and installs it to
`/media/fat/dvdcss/libdvdcss.so.2`. Override the download source with `DVDCSS_URL=...`, or
place a glibc/armhf `libdvdcss.so.2` there by hand.

If an encrypted disc or image is loaded without libdvdcss present, the core shows
[`CSS ENCRYPTED`](../playback/on-screen-messages.md) and mutes rather than playing static —
that is your cue to run the script.

### Key recovery and caching

The first time an encrypted disc's keys are needed they may take a few seconds to recover.
Recovered keys are cached under `/media/fat/dvdcss/cache`, so the same disc is instant next
time.

All of that happens **while the disc loads**. Once it is playing, skipping chapters and
seeking cost nothing extra, however far you jump.

For a **physical disc**, how long that first recovery takes depends on whether the drive has
a region set — see below. For an **image**, keys are always cracked from the data, so the
region makes no difference; images also crack noticeably faster than physical discs, because
the process is seek-heavy and random reads from a file beat optical seek latency.

!!! note "Legal note"
    Cracking CSS may be regulated where you live; check the laws that apply to you. This
    project neither distributes libdvdcss nor contains any CSS circumvention code.

## Audio CDs

Put a music CD in the drive and the core plays it, the way a DVD player always
did. There is nothing to configure — it is detected and starts on its own.

There is no picture on the disc, so the screen shows the bouncing logo:

- **The status line and progress bar are shown to begin with.** Press
  **Display** (B9) to hide them and again to bring them back, while playing or
  while paused. They also pop up for a couple of seconds whenever you pause,
  skip or seek, even if you have hidden them.
- **Track number and track time.** `TR 3/12` with the elapsed time counting
  *within* the current track, like a CD player's front panel.
- **The progress bar shows the current track**, not the whole disc.
- **Next / Previous Chapter skip tracks.** Press either several times in quick
  succession to skip that many tracks in one go — the status line counts
  through them as you press, just like chapters on a DVD. Previous restarts the
  current track unless you press it within the first few seconds, so a
  double-press goes to the track before — again, what a CD player does.
- **Fast Fwd / Rewind stay inside the track.** Rewinding stops at the start of
  the track; fast-forwarding all the way to its end carries on into the next
  track. The D-pad time jumps follow the same track edges.
- Pause works exactly as it does for video.

`Audio Out` can be left on either setting: CD audio is PCM, so it plays as PCM
on both outputs even in `Passthru`.

### Album, artist and track titles

When the disc's names are known, three lines above the progress bar show the **track title**,
the **artist** and the **album**. They come and go with the status line (**B9**). A line too
long for the screen waits two seconds, then scrolls.

The names come from the first of these that has any:

1. **A file of your own** on the SD card, `games/DVD/cdinfo/<disc id>.txt`.
2. **The `.cue` sheet**, for a ripped disc.
3. **CD-Text**, which some CDs carry and most drives can read. Many albums have none, and
   then nothing extra is shown. The player asks the drive once some music is buffered, so
   these names take 10 to 20 seconds to appear. Skipping far ahead in that moment can pause
   the music for a few seconds, once per disc.
4. **An online lookup**, if you turn it on (below).

Accents are dropped (`Beyoncé` shows as `Beyonce`), and names in scripts the on-screen font
has no letters for, such as Japanese, are left out.

#### Looking a disc up online

**CD Lookup** on the [Playback page](../playback/settings.md#playback-page) is **Off** unless
you turn it on. When it is On and nothing on the disc or the card names the tracks, the player
asks [MusicBrainz](https://musicbrainz.org), a free public music database, once per disc
inserted. The names appear a few seconds after the drive has
answered for CD-Text. The answer is saved as the file above, so the
same disc needs no network the next time.

What is sent is the disc's table of contents (the number of tracks and where each one starts,
which is how MusicBrainz recognises a disc) and the name of this player. As with any web
request, the site also sees your internet address.

#### Correcting the names

Edit the file the lookup saved, or write one. `/tmp/dvd_cdinfo.log` on the MiSTer gives the
disc ID of the CD you last played. It is plain text:

```
album=The Album
artist=The Band
1.title=First Song
2.title=Second Song
2.artist=A Guest
```

It always wins over the other sources and is never overwritten. Put the disc in again to see
the change; delete the file to go back.

**Enhanced and mixed-mode CDs** — discs with a data track alongside the music —
play their audio tracks. The data track is skipped.

A **ripped** audio CD plays the same way from its `.cue` sheet, with no drive at all — see
[Playing a `.cue`](../getting-started/loading.md#playing-a-cue).

!!! note "Launching from the menu on the Physical Disc fork"
    The core plays a CD you insert **while it is already running** on any setup.
    If you use the Physical Disc fork of the Main and want inserting a CD *at the
    menu* to launch this core, set `AUDIOCD=DVD` in the `[physical_disc]` section
    of `MiSTer.ini`. Without it that fork sends audio CDs to its default, which
    is the PSX core.

!!! warning "Drive noise"
    The core caps the drive at 4× on an audio CD. A CD only needs 172 KB/s, and
    an uncapped modern drive spins up loudly enough to be distracting in a quiet
    room.

## Set the drive region

*Physical discs only — this makes them start faster.*

Most USB DVD drives ship with **no region set**. In that state the drive refuses the CSS key
exchange, so libdvdcss has to crack every key out of the disc data — that is the
several-second wait before a title starts, shown on screen as `No drive region: cracking`.
Set the drive's region to match your discs and it hands the keys over directly, so playback
starts almost immediately.

A region also makes key recovery **dependable**. Cracking is a statistical attack, and on a
few discs it cannot recover a key by itself. One example is a clip too short to give it
enough to work with. When a cracked key turns out not to decrypt the disc, the core checks
the picture data and tries the disc's other keys, and it uses one only if the data proves it
right. That rescues the cases seen so far. If none proves right, you get
[`CSS ENCRYPTED`](../playback/on-screen-messages.md) for that part of the disc. With a
region set, the drive hands over every key and none of this arises.

Some drives are **region-free** (the "RPC-1" drives, usually sold that way or reflashed to
be). Those need nothing: they answer for any disc whatever region it is from, which is the
best case. The script recognises one and tells you there is nothing to set.

An encrypted *image* is always cracked from the data, so this only affects physical discs.

### Put a disc in the drive first

!!! warning "The disc in the drive usually has to allow the region you are setting"
    Many drives take their new region **from the disc in the tray**, the same way Windows
    offers to switch a drive when you insert a disc from elsewhere. On such a drive the
    change is refused outright unless a disc is loaded *and* that disc allows the region you
    asked for. Plenty of discs allow several regions at once, so this is usually easier than
    it sounds — but if nothing you own allows the region you want, that drive will not switch
    to it.

    Not every drive behaves this way. Some accept the change with an empty tray. The tool
    cannot tell which kind yours is in advance, so it warns rather than refusing.

**From the MiSTer:** run **set_dvd_region** from the **Scripts** menu (it is in the release
zip; otherwise grab the `set_dvd_region.sh` asset and drop it in `/media/fat/Scripts/`).
Setting a region is a menu you drive with the **D-pad and B1** — no keyboard needed. Nothing
changes until you confirm, and the cursor starts on *Cancel*.

The first screen tells you where you stand:

```
  DVD drive region                    /dev/sr0

  Current region : 1  (US, Canada)
  Changes left   : 3       (vendor resets: 4)
  RPC state      : 71 fe 01   (RPC-2, region set)
  Disc in drive  : regions 1-6,8
```

**`Disc in drive`** is the loaded disc's own region — `regions 1-6,8` above means that disc
allows every region except 7, so it would satisfy a switch to any of them. If you pick a
region the loaded disc bars, the confirm screen says so before you commit.

#### If the drive refuses

The tool prints what the drive actually said. The two common ones are about the disc, not
about the drive being broken:

| It says | What to do |
|---|---|
| `no disc in the drive` | Put in a disc that allows the region you want, and try again |
| `the disc in the drive is from a different region` | Swap it for one that allows that region — `Disc in drive` on the first screen tells you what the current one allows |
| `the drive will not accept another region change` | The drive is out of changes; nothing can be done |

Every screen waits for a button before it closes, and everything it prints is also written
to `DVD_reports/set_dvd_region.log` on the SD card (or `/tmp` if the SD card is not
writable) — so if something goes wrong you can read what happened afterwards, and paste it
into a bug report. The script names the file on its last line.

!!! danger "A region change is close to permanent"
    Drives allow only a handful of user changes — typically five — and when the counter runs
    out the region is **locked to whatever was set last**. The counter lives in the drive's
    own firmware, so it is not reset by a different PC, a reformat, or a different operating
    system. Pick the region matching the discs you own and set it once.

**Region codes:** **1** US/Canada · **2** Europe/Japan/Middle East/South Africa ·
**3** SE Asia · **4** Latin America/Australia/NZ · **5** Africa/Russia/South Asia ·
**6** China.

**On a PC instead:** the same setting is reachable there, and the region travels with the
drive, so a drive set on a PC arrives at the MiSTer ready.

- **Linux** — `sudo regionset /dev/sr0`, which prints the current region and remaining
  changes, then prompts.
- **Windows** — Device Manager → DVD/CD-ROM drives → the drive → Properties → DVD Region,
  which shows the remaining count before you commit.

!!! note "Region mismatch still cracks"
    A drive set to one region asked to play a disc from *another* falls back to cracking.
    Matching the drive to your library is what makes discs start quickly.

## Playing an encrypted image without a drive

This needs no optical drive attached to the MiSTer at all. Install `MiSTer_DVDcss` and
libdvdcss as above, then select the encrypted `.iso` from `Load Video` like any other image.
It is opened through libdvdcss and decrypted as it plays.

A decrypted image takes the fast direct-file path instead, so clean rips pay nothing for
having the add-ons installed.

!!! note
    A physical disc and an encrypted image are mutually exclusive — the last one mounted
    wins. This is not a limitation you are likely to notice in normal use.
