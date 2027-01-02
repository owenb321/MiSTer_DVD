# On-screen messages

The core writes these over the picture when it needs to tell you something. Most clear
themselves; the ones that persist are describing a condition, not an event.

| Message | Meaning | What to do |
|---|---|---|
| `CSS ENCRYPTED` | The core is seeing scrambled sectors, so nothing available is decrypting this disc or image. Audio is muted to give you silence rather than static; video keeps playing so the disc stays identifiable. | Install libdvdcss, or use a decrypted rip — see [What you need](../getting-started/what-you-need.md). If the picture is perfect and only the sound is missing, the message is wrong — please [report it](../reference/reporting-a-bug.md). |
| `UNSUPPORTED IMAGE` | The file is not a DVD image the core can read, and not a playable stream either. Also a `.wav` the core cannot play (mono, 24-bit, floating point, 96 kHz). | Check the file is a whole-disc DVD image, or a 16-bit stereo 44.1/48 kHz `.wav`. See [Compatibility](../reference/compatibility.md). |
| `Cannot play this CUE sheet` | A [`.cue` sheet](../getting-started/loading.md#playing-a-cue) could not be played; the next line says why (a missing file, an unsupported file type, a data-only disc). | See [Troubleshooting](../reference/troubleshooting.md#cannot-play-this-cue-sheet). |
| `Cannot play this CHD` | A [`.chd` image](../getting-started/loading.md#playing-a-chd) could not be played; the next line says why (it needs a parent file, or it is not a DVD or CD). | See [Troubleshooting](../reference/troubleshooting.md#cannot-play-this-chd). |
| `A support bundle cannot` / `read a CHD image.` | The [support bundle](../reference/reporting-a-bug.md) buttons were pressed while a `.chd` plays. | Play the disc itself or its `.iso`, and try again. |
| `AUDIO UNSUPPORTED` | The selected audio track is in a format the core cannot decode. | Change track with B7 (press it twice: once to show the track, again to change it), or use [passthrough](../audio/passthrough.md). On a DTS track it means the DTS decoder could not load its tables at start-up — please report it. On an LPCM track it means the track's header declares a rate or word length DVD-Video does not allow (44.1/32 kHz, or an undefined word length). |
| `DRIVE BUSY` | The disc drive is too busy to answer quickly. On a CD-i Digital Video disc put in while the core is running, the MiSTer's own disc check keeps the drive busy for a minute or two. `UNSUPPORTED IMAGE` is held back while this shows. Needs `MiSTer_DVDcss`. | Wait — the film starts once the drive is free. Next time, insert the disc before you load the core. See [Troubleshooting](../reference/troubleshooting.md#drive-busy). |
| `TITLE VTS nn` | Which title was auto-selected. Only shown with **Disc Menus** off. | Informational. If it picked the wrong one, `Title VTS` on the Debug page forces a choice. |
| `LINK FAIL nn` | A menu button's jump failed and the core recovered by re-entering the last working menu. | Usually harmless. If a disc is consistently unnavigable, it is worth reporting. |
| `SEEK FWD 12:30` | How far the pending [D-pad seek](controls.md#d-pad-seek) will jump, while you are still tapping. | Informational — stop tapping and the jump happens. |
| `No drive region: cracking` | A physical disc is playing on a drive with no region set, so keys are being recovered from the disc data. | Playback starts in a few seconds. [Set the drive region](../formats/physical-discs.md#set-the-drive-region) to avoid the wait. |
| `Decrypting ISO` | An encrypted image's keys are being recovered on first play. | Wait. It is cached afterwards, so this happens once per disc. |
| `PROTECTED nn` | A [recorder disc](../formats/dvd-vr.md) image holds this many copy-protected (CPRM) recordings. They are left out. The message goes away when something else on the disc plays, and stays when there is nothing else. | Nothing to fix: CPRM recordings only play on a device that can decrypt them. |
| `DVD-VR disc` / `N protected recordings skipped (CPRM)` | A [recorder disc](../formats/dvd-vr.md) holds recordings made with copy protection. They are left out; everything else plays. | Nothing to fix: CPRM recordings only play on a device that can decrypt them. |
| `DVD-VR disc` / `All recordings are copy-protected (CPRM)` | Every recording on the recorder disc is protected, so there is nothing to play. | As above. The disc will not play on this core. |

!!! note "`UNSUPPORTED IMAGE` is patient by design"
    It is only raised after about 20 seconds of *actual streaming* with no picture. The
    timer counts delivered data, not wall-clock time, so slow media — a NAS spinning up, a
    cold USB drive — does not trigger it, and it clears itself if a picture appears.

    A consequence worth knowing: a mount that fails outright delivers no data at all, so it
    produces **no message**. Silence means the core never got the file; `UNSUPPORTED IMAGE`
    means it read the file and could not play it. See
    [Troubleshooting](../reference/troubleshooting.md#nothing-plays).

    **One exception, and it is immediate:** a `.wav` whose format the core cannot play is
    rejected the moment its header is read, with no 20-second wait. The header states the
    format, so there is nothing to be patient about — and the alternative would be playing
    it as noise.

## Support bundle

!!! note "Needs `MiSTer_DVDcss`"
    New in v0.4.0, and only with the custom Main installed.

Shown when you hold **Audio + Subtitle** for two seconds to write a
[support bundle](../reference/reporting-a-bug.md#or-make-one-on-the-mister-itself).

| Message | Meaning |
|---|---|
| `Generating support bundle...` | Started. It runs in the background, so playback carries on. |
| `Support bundle written to DVD_reports/…` | Done — that is the file to attach to an issue. |
| `Nothing to bundle` | No image or disc was found. The lines beneath say what was seen; `mounted: (not captured)` with a disc playing is a bug worth reporting. |
| `Support bundle needs dvd_report.py` | Put `dvd_report.py` in `/media/fat/Scripts/` — the release zip does this for you. |
| `Support bundle FAILED` | The collector errored. `/tmp/dvd_report_run.log` says why; the usual cause is a missing or very old python3. |
| `Could not start bundle generation` | The player could not spawn the collector at all. |

## Transport popups

These appear briefly when you change something, or when you press Audio or Subtitle to
check the current track, and are not errors:

| Popup | Meaning |
|---|---|
| `AUDIO 2/4 FR` | Audio track 2 of 4, French |
| `SUB 1/3 EN` / `SUB OFF` | Subtitle track, or subtitles disabled |
| `AUDIO 1/1 LEFT` | On a [Video CD or SVCD](../formats/vcd-svcd.md#audio-two-languages-on-one-disc): the sound track, and whether you hear it as recorded (`STEREO`) or only its `LEFT` or `RIGHT` channel |
| `SELECT 3` | The choice that Select will take in a [Video CD menu](../formats/vcd-svcd.md#menus) |
| `ANGLE 2/3` | Camera angle on a multi-angle disc |
| `CH 12/23` | Chapter, on a chapter step |
| `TR 3/12` | Track, on an audio CD — it replaces `CH`, since a CD has no chapters. A Video CD or SVCD counts its films and chapters the same way |
| `TT 2/6` | Title (recording) 2 of 6, on a [DVD recorder disc](../formats/dvd-vr.md) — it replaces `CH`. The recorder's chapter marks are skip stops but are not counted |
| `TITLE 3/6` | A new recording has begun on a recorder disc with several titles, whether you skipped to it or it came next. Shown with the status line, a second or two before the new recording is on screen |
| `►►►` | Speed while fast-forwarding or rewinding — two to five arrows, more the longer you hold (on a DVD, VCD or SVCD film: 16×, 40×, 120×, 480×) |


The status line along the bottom — `► 0:12:34/1:37:05 CH 12/23` — is toggled with **B9**
and also auto-shows for a couple of seconds on any of the above. `❚❚` replaces `►` when
paused.

On an audio CD whose names are known, the track title, artist and album sit above the
progress bar for as long as the line is up. See
[Album, artist and track titles](../formats/physical-discs.md#album-artist-and-track-titles).

In a pause, **B9 decides on its own**: a pause you start with **B1** brings the line and the
seek bar up, a pause you start with **Frame Step** leaves the picture clean, and B9 toggles
either of them as often as you like. See [Frame step](controls.md#frame-step).

**While a seek is pending the time shows where you are going, not where you are.** Hold
Fast Fwd or Rewind, step chapters, or tap out a D-pad seek and the elapsed time tracks the
seek bar's cursor, so the two always agree; it returns to the live position once the seek
lands. On a `.mpg` or `.VOB` the clock is an estimate worked out from how
fast the file is playing (for discs see [VCD & SVCD](../formats/vcd-svcd.md#limitations)). A
`.mpg`/`.VOB`'s total is exact from the start, and a recorder disc's clock runs per
recording ([DVD recorder discs](../formats/dvd-vr.md)).

## HDMI audio

!!! note "Needs `MiSTer_DVDcss`"
    Only the custom Main sends a bitstream over HDMI, so only it raises these. They appear
    in a popup titled `HDMI Audio` when `Audio Out` is `Passthru` but the HDMI bitstream
    cannot be switched on: the first two when a Dolby Digital or DTS track starts, the
    third as soon as Passthru is selected. Optical S/PDIF is not affected by any of them.

| Message | Meaning | What to do |
|---|---|---|
| `Sink does not list AC-3/DTS` | Your TV or receiver's EDID does not say it can decode Dolby Digital or DTS, so HDMI stays on PCM, which carries silence for that track. Common over ARC, which often misreports. | If the receiver can decode it, set `dvd_hdmi_bitstream=2` in `MiSTer.ini` to force it. Otherwise use `Decode PCM`. See [Troubleshooting](../reference/troubleshooting.md#no-audio-over-hdmi-in-passthru-but-optical-works). |
| `Bitstream disabled` | `dvd_hdmi_bitstream=1` in `MiSTer.ini` turns the HDMI bitstream off. | Set it back to `0` (auto) or `2` (force). See [Controlling the HDMI path](../audio/passthrough.md#controlling-the-hdmi-path-from-misterini). |
| `Core has no HDMI bitstream` | The `.rbf` is older than the custom Main and cannot send a bitstream over HDMI. | Update the core and `MiSTer_DVDcss` together from the same release. |

## Save states

These come from the MiSTer Main rather than the core, so they appear in the usual grey
notice box rather than over the picture.

| Message | Meaning |
|---|---|
| `Saved to slot N` | The state was written. |
| `Loaded slot N` | The state was restored; playback re-seeks. |
| `Slot N is empty` | Nothing has been saved there for this disc yet. |
| `Loaded autosave` / `Autosave is empty` | The autosave (the **Autosave** value of **Slot**) was restored, or the disc has none. |
| `Autosave is written for you` | **Save to Slot** was pressed on **Autosave**; pick a number to save by hand. |
| `That save is from a different disc` | The file was copied or renamed from another disc, and was refused. |
| `This disc has no save slots` | Nothing is loaded, or the loaded item is not a DVD-Video disc (VCD, SVCD, a video file). |
| `Save states need Disc Menus on` | Disc Menus is Off, so the disc's own program, which a save state holds, is not running. |
| `That save file is damaged` | The save file is truncated or corrupted, and was not loaded. |
| `That save is from another version of the core` | The save was made by a core whose internal state is laid out differently, and was refused. |
| `Could not save: the player stayed busy. Try again` / `Could not load: the player stayed busy. Try again` | The disc was mid-jump for the three seconds the player waited. |
| `Could not write the save file` / `Could not read the save file` | An SD card problem: full, read-only, or the file cannot be opened. |

With the stock Main none of these appear: nothing answers the Save State rows.

Full explanation: [Save states](save-states.md).
