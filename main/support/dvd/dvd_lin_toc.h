// dvd_lin_toc.h — the track table, format v2, for a linear stream the Main lays out.
//
// The core's dvd/cdda_toc.sv began as the audio CD's track table (format v1,
// dvd_cdda.cpp). Format v2 generalises it to any source the Main serves as ONE flat
// stream (docs/dvd_vr.md §8):
//
//   DVD-VR   each recording (a start, with its exact rate from the IFO) and the
//            recorder's chapter marks inside it (stops for Next/Prev)
//   VCD      each track of a multi-track span (no rate: the CD geometry is exact)
//   flat     a plain .mpg/.VOB: one entry, carrying the rate its PTS span implies
//
// Wire format v2 (little-endian; the independent statement is tools/lin_toc_ref.py):
//   0..3 "CDTC"  4 version=2  5 kind  6..7 n_entries  8..11 total_blocks  12..15 0
//   16.. entry[n]: start_blk u32 | blk10 u16 | flags u8 (b0 = recording start) | 0
//
// ⚠ The audio CD still sends v1 (dvd_cdda_toc_upload): the core accepts both, and
// v1 keeps track skips working when this Main runs with an older core, which
// refuses v2 on its version byte (and so simply ignores a VR or VCD table).
//
// The upload is DEFERRED to the first poll after the mount (dvd_lin_toc_service,
// from dvd_css_tick): user_io_file_mount() sends UIO_SET_SDSTAT last and the core
// clears its table on that mount, so an upload from inside the dispatch is lost --
// the same reason as dvd_cdda_toc_service().

#ifndef MISTER_DVD_LIN_TOC_H
#define MISTER_DVD_LIN_TOC_H

#include <stdint.h>

#define DVD_LIN_TOC_INDEX 250      // shared with the v1 table (DVD_CDDA_TOC_INDEX)
#define DVD_LIN_TOC_MAX   1024     // the core's bound (dvd/cdda_toc.sv MAXT)

enum { DVD_LIN_TOC_CDDA = 0, DVD_LIN_TOC_VR = 1, DVD_LIN_TOC_VCD = 2, DVD_LIN_TOC_FLAT = 3 };

typedef struct
{
	uint32_t start;    // first 2048-byte block of the stream this entry begins at
	uint16_t blk10;    // its recording's blocks per 10 s; 0 = none (the core's own rate)
	uint8_t  rec;      // 1 = a recording / track start; 0 = a chapter mark inside one
} dvd_lin_toc_ent;

// The rate the core's lin_rate takes, for `blocks` lasting `ticks` of 90 kHz time,
// rounded to nearest. 0 when it falls outside lin_rate's own plausibility band
// ([100, 12000] blocks per 10 s): an impossible rate is a misread, and 0 hands the
// clock back to the core's measurement rather than showing a confident wrong time.
uint16_t dvd_lin_toc_blk10(uint64_t blocks, uint64_t ticks);

// Encode a v2 blob. Entries must ascend with entry 0 a recording start. Returns
// the byte count, or 0 if the table is unusable (empty, unsorted, cap too small).
// More than DVD_LIN_TOC_MAX entries is the CALLER's to truncate (and log).
int dvd_lin_toc_encode(uint8_t *out, int cap, int kind,
                       const dvd_lin_toc_ent *e, int n, uint32_t total_blocks);

// Queue a table for the next poll (copied), replacing any pending one. Truncates
// past DVD_LIN_TOC_MAX and says so in /tmp/dvd_report.log, never silently.
// `who` names the source in that log ("DVD_VR", ...). Returns entries queued.
int  dvd_lin_toc_set(const char *who, int kind, const dvd_lin_toc_ent *e, int n,
                     uint32_t total_blocks);
// Forget a pending table (the source closed before it went out).
void dvd_lin_toc_clear(void);
// Send a pending table. Cheap when nothing is pending: call every poll.
void dvd_lin_toc_service(void);

#endif
