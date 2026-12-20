// dvd_vcd_detect.h — detect a Video CD / Super Video CD in the optical drive.

#ifndef MISTER_DVD_VCD_DETECT_INCLUDED
#define MISTER_DVD_VCD_DETECT_INCLUDED

#include <stddef.h>
#include <stdint.h>

// True if the open drive fd holds a Video CD (2.0) or Super Video CD: an
// ISO9660 volume with an MPEGAV/ (VCD) or MPEG2/ (SVCD) directory in the root
// -- the ones that hold the playable MPEG streams, as opposed to VCD/ or
// SVCD/ (metadata only, INFO.VCD/INFO.SVD) or SEGMENT/ (still menus, not
// played). Uses READ(10), same as dvd_video_probe() -- a VCD/SVCD's ISO9660
// filesystem sectors are ordinary Mode 2 Form 1, which the drive's block
// layer already translates to plain 2048-byte reads; only the MOVIE DATA
// itself (read by dvd_vcd.cpp) is raw Mode 2 Form 2 and needs the dedicated
// READ CD path there.
//
// Checked from dvd_phys.cpp's mount dispatch AFTER dvd_video_probe() rejects
// a disc (no VIDEO_TS) -- see docs/physical_disc.md's detection table, which
// already lists this disc type as a known-rejected row.
int dvd_vcd_probe(int fd);

// True if the open drive fd holds a CD-i Digital Video disc (Philips' pre-White-
// Book movie format, issue #205): a CD-i disc label ("CD-I ") at sector 16 AND
// MPEG on the disc -- at least one Mode 2 Form 2 sector opening with a pack start
// code among DVD_CDI_RUN sectors at each of DVD_CDI_SAMPLES evenly spaced points
// of the span dvd_vcd_open() serves. The label alone would claim every CD-i game.
// Plays through the same raw-sector source as a VCD (DVD_PHYS_VCD_SENTINEL);
// the .cue route has served CDI/2352 tracks that way since issue #188.
// On success `label` (n bytes, may be NULL) gets the disc's volume identifier
// via dvd_mountname_from_pvd(), or "" when it is unusable.
// -> 1 a CD-i movie, 0 not one (a verdict), -1 COULD NOT TELL: the label, the TOC
// or every sample failed to read for a reason other than the drive refusing the
// command (ILLEGAL REQUEST). A busy drive is not a verdict; the caller retries.
#define DVD_CDI_RAW      2352
#define DVD_CDI_SAMPLES  3
#define DVD_CDI_RUN      16
// On 1, `start` (may be NULL) gets the absolute LBA the film starts at: the first
// file on the disc that opens with MPEG, read from the CD-i directory, so the core
// is not made to read through the player program in front of it (~18 s on HFRO).
// When that cannot be told, it is the span's first sector, and `why` (may be NULL)
// says why not ("" when it was found).
int dvd_cdi_probe(int fd, char *label, size_t n, int *start, const char **why);
int dvd_cdi_mpeg_sector(const uint8_t *raw);   // exposed for the host test

#endif
