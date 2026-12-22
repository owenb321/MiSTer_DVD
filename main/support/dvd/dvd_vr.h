// dvd_vr.h — DVD-VR recorder discs, served to the core as one flat MPEG-PS stream.
//
// A disc recorded by a set-top recorder or camcorder in VR mode (DVD-RW / DVD-RAM,
// rarely DVD-R) has no VIDEO_TS. It carries DVD_RTAV/VR_MANGR.IFO (the navigation)
// and DVD_RTAV/VR_MOVIE.VRO (every recording in one MPEG-2 program stream file),
// on a UDF-only filesystem. The core can navigate neither.
//
// This module does the navigation on the HPS and hands the core something it
// already plays: a VIRTUAL image whose sectors are the disc's recordings joined
// back to back in recording order. The core sees an ordinary flat .mpg -- sector 16
// is not "CD001", so dvd_iso_reader takes its linear path -- and gets pause, seek,
// scrub and the HUD clock with no RTL change. Space the recorder freed by deleting
// a recording is never mapped, so it can never play.
//
// Reference: Pádraig Brady's dvd-vr (GPL-2.0+; Main is GPL-3.0), which is the
// reverse-engineered VR_MANGR.IFO layout -- the DVD-VR specification is not public.
// This module is dvd-vr parity: each program (recording) is its VOB's VOBU run,
// programs in table order, and the sequence-header aspect is rewritten from the IFO
// (camcorders code a 16:9 recording as 4:3 in the stream). Not done, as in dvd-vr:
// playlists, merged programs, PTM-accurate trims, stills. Design + limits:
// docs/dvd_vr.md.
//
// Same shape as dvd_css.*: open a source, report a size, serve 2048-byte LBAs.

#ifndef MISTER_DVD_VR_H
#define MISTER_DVD_VR_H

#include <stdint.h>

// The drive sentinel, DVD_PHYS_VR_SENTINEL, lives in dvd_phys.h with the others.

// Claim an image file (.iso / .img) if it is a DVD-VR disc. Returns 1 when the slot
// should be served by dvd_vr_read(); 0 otherwise, so the caller carries on with its
// other checks (a DVD-Video image, even one with a UDF bridge, returns 0 here).
// Reads a handful of sectors; the path is MiSTer's storage-relative mount path.
int dvd_vr_open_image(const char *path);

// Open the DVD-VR disc in the first ready optical drive. Returns 1 on success.
int dvd_vr_open_drive(void);

// Is the disc on this open drive fd a DVD-VR disc (and not DVD-Video)? For
// dvd_phys.cpp's probe, after dvd_video_probe() has said no. Reads the disc.
int dvd_vr_probe(int fd);

int      dvd_vr_active(void);
uint64_t dvd_vr_size(void);   // bytes of the virtual stream (a multiple of 2048)

// Fill ALL `count` sectors of the virtual stream starting at `lba` (the caller
// serves every sector of its buffer, so a short fill would replay stale data).
// Sectors past the end read as zeros. Returns `count`, or -1 on a read error.
int dvd_vr_read(void *buf, uint32_t lba, uint32_t count);

void dvd_vr_close(void);

// Called every user_io_poll: raises a deferred on-screen notice when a VR disc was
// recognised but could not be played in full (CPRM-protected recordings, an
// unsupported UDF flavour). Respects dvd_launch_ui_busy().
void dvd_vr_tick(void);

#endif
