// dvd_chd.h -- CHD images (MAME's compressed disc images): DVD, audio CD, Video CD.
//
// The core never sees a CHD. Like a .cue, it is turned here into one of the byte streams
// the core already plays, and read by the read-ahead worker through stock Main's libchdr
// (zlib, LZMA, zstd, FLAC). What it holds is decided by its metadata, never its name:
//
//   no CD track metadata, 2048-byte units   a DVD image        -> dvd_css (sectors)
//   one MODE1 track of 2048-byte sectors    the same, made with `createcd` -> dvd_css
//   CD tracks                               a .cue sheet with one FILE per track ->
//                                           dvd_cue, which decides audio CD / Video CD
//
// Going through dvd_cue_build() keeps the pregap, hybrid-disc and 2336-byte rules in one
// place. What is particular to a CHD:
//   - a frame is 2448 bytes (2352 of sector plus subcode) whatever the track's type, and
//     each track is padded to a multiple of 4 frames;
//   - audio is big-endian (a MOTOROLA file, in the sheet's terms);
//   - a pregap is in the file only when PGTYPE starts with 'V'.
//
// Refused with a message: a CHD that needs its parent, hard disk, GD-ROM and LaserDisc
// images, versions libchdr cannot read. Not recognised: a DVD-VR recorder disc.

#ifndef MISTER_DVD_CHD_H
#define MISTER_DVD_CHD_H

#include "dvd_cue.h"

// What sd_type[] the mount wants: DISC = SD_TYPE_DVDCSS (a DVD or an audio CD).
enum { DVD_CHD_NONE = 0, DVD_CHD_DISC = 1, DVD_CHD_VCD = 2 };

int dvd_chd_mount(const char *path);

// --- pure, for the host test -------------------------------------------------
// Add the track described by one CHT2 / CHTR metadata line to `s`, as one more FILE.
// `frames` gets what it stores, `fbytes` its payload. 0, or -1 with a reason.
int dvd_chd_add_track(const char *meta, dvd_cue_sheet *s, int *frames, uint64_t *fbytes,
                      char *err, int errsz);

#endif
