// dvd_cdinfo.h — an audio CD's text: album, artist and track titles, for the core to
// draw beside the clock (docs/cdda.md "Names on screen").
//
// Sources, the first that names anything wins as a whole (they are never mixed, so a
// wrong name always has one place to correct it):
//   1. games/DVD/cdinfo/<disc id>.txt   a file the user can write or edit, and where an
//                                       online lookup keeps its answer
//   2. the .cue sheet's TITLE / PERFORMER (dvd_cue.cpp hands them over)
//   3. CD-Text, read from the disc's lead-in
// When none of them names a track and the OSD's CD Lookup is On, tools/cd_lookup.py asks
// MusicBrainz in a child process and its answer arrives as file 1.
//
// The WHOLE disc's text goes to the core once, and the core picks the line for the track
// it is playing: this Main never has to know which one that is.
//
// Wire format (ioctl index 249; the independent statement is tools/cdtext_ref.py):
//   0..3 "CDTX"  4 version=1  5 n tracks  6..7 total bytes (little-endian)
//   8..  NUL-terminated strings: album, album artist, then title, artist of each served
//        track in order. Zero-padded to a multiple of 6, which is how the core stores it
//        (dvd/toc_store.sv: the entries past the track table). At most DVD_CDINFO_MAX_BLOB.
//   Characters are printable ASCII, with 0x7F standing for '@': the glyph bank has no
//   other room for it (tools/hud_font.py). An empty track artist means the album's.

#ifndef MISTER_DVD_CDINFO_H
#define MISTER_DVD_CDINFO_H

#include <stdint.h>
#include <stddef.h>

#define DVD_CDINFO_INDEX    249
#define DVD_CDINFO_MAX_BLOB 5376    // entries 128..1023 of the core's table, 6 bytes each
#define DVD_CDINFO_STR      160     // longest string kept, NUL included
#define DVD_CDINFO_TRACKS   99      // the CD's maximum

// Index 0 is the disc itself, 1..99 the track NUMBER printed on the sleeve (an enhanced
// or mixed-mode disc's audio tracks need not start at 1).
typedef struct {
	char title[DVD_CDINFO_TRACKS + 1][DVD_CDINFO_STR];
	char artist[DVD_CDINFO_TRACKS + 1][DVD_CDINFO_STR];
} dvd_cdinfo_text;

// The disc as its table of contents describes it, data tracks included: what the disc ID
// is computed from. Offsets are LBAs (the 150-sector lead-in is added by the ID).
typedef struct {
	int first, last;                        // track numbers
	int leadout;
	int lba[DVD_CDINFO_TRACKS + 1];         // by track number
	uint8_t data[DVD_CDINFO_TRACKS + 1];    // 1 = a data track
} dvd_cdinfo_toc;

// --- pure (no files, no drive) -- the host test's main surface ---------------

// `in` as ASCII the font can draw: UTF-8 when it is valid UTF-8 and `latin1` is 0, else
// ISO-8859-1. Accents are dropped (É -> E); what has no equivalent becomes '?', and a
// string that is mostly '?' comes out empty rather than as noise.
void dvd_cdinfo_ascii(const char *in, int latin1, char *out, size_t n);

// Parse a READ TOC/PMA/ATIP format 5 response, its 4-byte header included. Packs with a
// bad CRC are skipped. Takes the English block if there is one, else the first in a
// character set this can read. Returns the number of strings found; `why` says what was
// wrong when it is 0.
int dvd_cdinfo_parse_cdtext(const uint8_t *buf, size_t len, dvd_cdinfo_text *out,
                            char *why, int whysz);

// The user's file: "album=", "artist=", "<n>.title=", "<n>.artist=", '#' comments,
// UTF-8. Returns the number of strings found.
int dvd_cdinfo_parse_file(const char *text, size_t len, dvd_cdinfo_text *out);

// The MusicBrainz disc ID: 28 characters + NUL. 0 on success, -1 if the table is unusable.
int dvd_cdinfo_disc_id(const dvd_cdinfo_toc *toc, char id[29]);

int dvd_cdinfo_any(const dvd_cdinfo_text *t);

// Build the blob for the served tracks `num[0..n-1]`. Strings are shortened, the longest
// first, when they do not all fit (*cut = the length kept, 0 = nothing was shortened).
// Returns the byte count, 0 if there is nothing to send.
int dvd_cdinfo_encode(const dvd_cdinfo_text *t, const int *num, int n,
                      uint8_t *out, int cap, int *cut);

// --- the live side --------------------------------------------------------------

// A disc was opened. `fd` is the drive (CD-Text is read from it once, later, by the
// read-ahead's thread; it must stay open until dvd_ra_stop()) or -1; `sheet` is a .cue's own text
// or NULL; `toc` may be NULL when the layout is not known.
void dvd_cdinfo_open(int fd, const dvd_cdinfo_toc *toc, const dvd_cdinfo_text *sheet,
                     const int *num, int n);
void dvd_cdinfo_close(void);
// Every poll tick, after the track table went out. Cheap when nothing is pending.
void dvd_cdinfo_service(void);

#endif
