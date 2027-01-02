// dvd_css.h — CSS-decrypted reads for a physical DVD-Video disc.
//
// The FPGA DVD core reads plaintext 2048-byte sectors over the generic sd_*
// block interface. This module supplies those sectors from the optical drive,
// decrypting CSS on the way, using a *user-supplied* libdvdcss that is loaded at
// runtime with dlopen(). No CSS code lives in this repository, and there is no
// build-time dependency on libdvdcss: if it is absent, dvd_css_open()
// simply fails and the caller falls back to a raw (scrambled) read, at which
// point the core shows its "CSS ENCRYPTED" notice — the user's cue to install
// the library (Scripts/install_dvdcss.sh).

#ifndef MISTER_PHYSICAL_DISC_CSS_H
#define MISTER_PHYSICAL_DISC_CSS_H

#include <stdint.h>
#include "dvd_cdda.h"

// Locate the DVD in the optical drive, open it through libdvdcss (running the
// CSS authentication handshake), and keep the handle for reads. Returns 1 on
// success, 0 if libdvdcss is unavailable or no readable DVD is present.
int dvd_css_open(void);

// Open a DVD-Video ISO *image file* (no drive needed). A scrambled image with libdvdcss
// present is decrypted (keys cracked from the data, cached under DVDCSS_CACHE); any other
// image is served as it is. Either way reads go via dvd_css_read, behind the read-ahead.
// Returns 0 only when the file cannot be opened: the caller keeps the direct-file mount.
int dvd_css_open_image(const char *path);

// The same front door for a container that hands out 2048-byte sectors itself: a DVD .chd
// (dvd_chd.cpp). `rd` returns the sectors read, or -1. Not decrypted: a scrambled disc trips
// the core's CSS ENCRYPTED notice. 1, or 0 when a source is open (`on_close` not called).
typedef int (*dvd_css_sectors_fn)(uint32_t lba, void *buf, int count);
int dvd_css_open_sectors(const char *path, uint64_t size, dvd_css_sectors_fn rd, void (*on_close)(void));

// An audio CD image (a .cue sheet, dvd_cue.cpp): serve `toc`'s virtual WAV with
// the frames supplied by `rd`, through this same front door -- so the slot is
// SD_TYPE_DVDCSS and the read path, read-ahead and close need no new integration
// step. Returns 1 on success, 0 on failure (dvd_css_open()'s convention).
int dvd_css_open_cdda_source(const dvd_cdda_toc *toc, dvd_cdda_frames_fn rd, void (*on_close)(void));

// True while a libdvdcss handle is open.
int dvd_css_active(void);

// Disc data size in bytes (sector count * 2048), reported to the core as the
// mounted-image size. 0 if unknown/closed.
uint64_t dvd_css_size(void);

// Read `count` 2048-byte sectors starting at `lba`, CSS-decrypted, into `buf`.
// Returns the number of sectors read (>0), or -1 on error.
int dvd_css_read(void *buf, uint32_t lba, uint32_t count);

// Called once per DVD source as it opens, with a reader of the source itself. It runs just
// before the read-ahead starts, which is the only time a sector can be read from elsewhere:
// afterwards dvd_css_read() refuses what the ring doesn't hold, and every read moves it.
extern void (*dvd_css_opened)(int (*rd)(void *buf, uint32_t lba, uint32_t count));

void dvd_css_close(void);

// Call every user_io_poll: surfaces a deferred "encrypted disc, install
// libdvdcss" popup once the launch settles (the mount runs too early to show
// it). No-op unless such a warning is pending.
void dvd_css_tick(void);

// 1 when the open source is a physical AUDIO CD rather than a DVD. dvd_report
// consults this: its bundle tool walks 2048-byte ISO sectors off /dev/srN, which
// on a music disc yields a broken bundle instead of an honest refusal.
int dvd_css_is_cdda(void);

#endif
