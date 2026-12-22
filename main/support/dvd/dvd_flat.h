// dvd_flat.h — the exact running time of a plain .mpg / .VOB, from its PTS.
//
// A file the stock path mounts (FileOpen) plays on the core's flat path, where the
// HUD's clock and total come from dvd/lin_rate.sv measuring the bitrate as it
// plays: the total wanders for the first minutes and is never exact on a VBR file.
// The Main can do better at mount, for a few hundred KB of reads: the first and
// last video PTS give the running time, and running time over file size is the
// rate the clock needs. It goes to the core as a one-entry track table, format v2,
// kind 3 ("flat": a rate only, no skip stops) -- dvd_lin_toc.h, docs/dvd_vr.md §8.
//
// What it refuses (sends nothing, logs why, the core keeps measuring):
//   - no video PTS in the head or the tail (.m2v, a damaged file, a non-PS file)
//   - a running time <= 0 or over 24 h, or a rate outside lin_rate's own band
//   - a file whose PTS does not run straight through: three samples inside the
//     file (1/4, 1/2, 3/4 of its bytes) must each sit within a quarter of the
//     running time of where the bytes put them. A concatenation whose clock
//     restarts fails this, where head + tail alone would give a confident wrong
//     total.
//
// Only slot 0 of the DVD core, only `.mpg`/`.mpeg`/`.vob`, only a mount none of our
// own sources claimed (sd_type DEFAULT). Runs inside the mount (user_io_file_mount,
// integration step 72), never a poll tick; the table itself goes out on the next
// poll (dvd_lin_toc_service).

#ifndef MISTER_DVD_FLAT_H
#define MISTER_DVD_FLAT_H

#include <stdint.h>
#include <stddef.h>

#define DVD_FLAT_HEAD   (256 * 1024)     // bytes read at each end
#define DVD_FLAT_SAMPLE (64 * 1024)      // bytes read at each inside sample

// --- pure (the host test's surface) ------------------------------------------

// Every video PES PTS in `buf` (MPEG-1 or MPEG-2 PES, stream 0xE0-0xEF; the first
// video stream id seen is the only one taken), in file order, up to `max`.
// *frame_ticks gets the frame period from a sequence header if one is in `buf`
// (left alone otherwise). Returns the count.
int dvd_flat_scan(const uint8_t *buf, size_t len, uint64_t *pts, int max, uint32_t *frame_ticks);

// The running time in 90 kHz ticks from a head and a tail scan: the earliest
// head PTS (B-pictures come out of order) to the latest tail PTS, modulo 2^33
// (a wrap is fine), plus one frame. 0 if either side is empty.
uint64_t dvd_flat_duration(const uint64_t *head, int nh, const uint64_t *tail, int nt,
                           uint32_t frame_ticks);

// The whole decision from the reads alone: `rd(off, len, dst)` returns the bytes
// read. Fills *blk10 and returns 1, or returns 0 with a reason in `why`.
typedef size_t (*dvd_flat_read_fn)(void *ctx, uint64_t off, size_t len, uint8_t *dst);
int dvd_flat_probe(dvd_flat_read_fn rd, void *ctx, uint64_t size, uint16_t *blk10,
                   char *why, int whysz);

// --- the hook (integration step 72) ----------------------------------------------

// Called on every slot mount/unmount, after the dispatch. `ours` = one of our own
// sources took the slot (drive, .iso, .cue, VR). Drops a table of its own still
// pending, then queues a new one when the mount is a plain .mpg/.vob it can time.
void dvd_flat_note(int index, int ret, int ours, const char *path);

#endif
