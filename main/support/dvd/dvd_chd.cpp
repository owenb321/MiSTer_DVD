// dvd_chd.cpp -- see dvd_chd.h.

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include <libchdr/chd.h>

#include "dvd_chd.h"
#include "dvd_css.h"
#include "dvd_launch.h"
#include "../../menu.h"      // InfoMessage()
#include "../../file_io.h"   // getFullPath()

#define CHD_FRAME      2448   // sector + subcode, every CD track type
#define CHD_TRACK_PAD  4      // frames

static void chd_log(const char *fmt, ...)
{
	char buf[384];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	printf("DVD_CHD: %s\n", buf);
	FILE *f = fopen("/tmp/dvd_chd.log", "a");
	if (f) { fprintf(f, "%s\n", buf); fclose(f); }
}

// ------------------------------------------------------------------ the file
//
// libchdr reads a compressed hunk at a time, a few KB each. Over a network share that is
// a round trip per hunk, so the file is read through a window of its own. The kernel's
// read-ahead is turned off for the reason dvd_css.cpp gives for a plain .iso: after a jump
// it is a transfer to wait out.

#define CHD_WIN (128 * 1024)

typedef struct
{
	core_file cf;       // first: libchdr hands its address back
	int       fd;
	uint64_t  size, pos;
	uint64_t  wpos;
	size_t    wlen;
	uint8_t   win[CHD_WIN];
} chd_src;

static UINT64 src_size(core_file *c) { return ((chd_src *)c)->size; }

static size_t src_read(void *dst, size_t sz, size_t n, core_file *c)
{
	chd_src *s = (chd_src *)c;
	size_t want = sz * n, got = 0;
	while (got < want && s->pos < s->size)
	{
		if (s->pos < s->wpos || s->pos >= s->wpos + s->wlen)
		{
			ssize_t r;
			do r = pread(s->fd, s->win, CHD_WIN, (off_t)s->pos); while (r < 0 && errno == EINTR);
			if (r <= 0) { s->wlen = 0; break; }
			s->wpos = s->pos;
			s->wlen = (size_t)r;
		}
		size_t at = (size_t)(s->pos - s->wpos), k = s->wlen - at;
		if (k > want - got) k = want - got;
		memcpy((uint8_t *)dst + got, s->win + at, k);
		got += k;
		s->pos += k;
	}
	return sz ? got / sz : 0;
}

static int src_seek(core_file *c, INT64 off, int whence)
{
	chd_src *s = (chd_src *)c;
	int64_t p = off + (whence == SEEK_CUR ? (int64_t)s->pos : whence == SEEK_END ? (int64_t)s->size : 0);
	if (p < 0) return -1;
	s->pos = (uint64_t)p;
	return 0;
}

static int src_close(core_file *c)
{
	close(((chd_src *)c)->fd);
	free(c);
	return 0;
}

// ------------------------------------------------------------------ the image

static chd_file *g_chd = 0;
static uint8_t  *g_hunk = 0;      // the last hunk decompressed
static uint32_t  g_hunkno = 0;
static int       g_hunk_ok = 0;
static uint32_t  g_hunkbytes = 0, g_hunks = 0;
static uint64_t  g_logical = 0;
static int       g_fail = 0;

static int       g_start[DVD_CUE_MAX_TRACKS];    // CD: first frame of each track
static int       g_ssize[DVD_CUE_MAX_TRACKS];

static void chd_shut(void)
{
	if (g_chd) chd_close(g_chd);      // closes the file through src_close
	free(g_hunk);
	g_chd = 0;
	g_hunk = 0;
	g_hunk_ok = 0;
	g_fail = 0;
}

// `n` decompressed bytes at `off`; the count it could give.
static size_t chd_bytes(uint64_t off, uint8_t *dst, size_t n)
{
	size_t got = 0;
	while (got < n && off < g_logical)
	{
		uint32_t h = (uint32_t)(off / g_hunkbytes), at = (uint32_t)(off % g_hunkbytes);
		if (h >= g_hunks) break;
		if (!g_hunk_ok || g_hunkno != h)
		{
			g_hunk_ok = 0;
			chd_error e = chd_read(g_chd, h, g_hunk);
			if (e != CHDERR_NONE)
			{
				if (g_fail++ < 10) chd_log("hunk %u: %s", h, chd_error_string(e));
				break;
			}
			g_hunkno = h;
			g_hunk_ok = 1;
		}
		size_t k = g_hunkbytes - at;
		if (k > n - got) k = n - got;
		memcpy(dst + got, g_hunk + at, k);
		got += k;
		off += k;
	}
	return got;
}

// A DVD image: dvd_css's sector source.
static int dvd_sectors(uint32_t lba, void *buf, int count)
{
	size_t got = chd_bytes((uint64_t)lba * 2048, (uint8_t *)buf, (size_t)count * 2048);
	return got >= 2048 ? (int)(got / 2048) : -1;
}

// A track's payload, a whole number of its sectors at a time or any part of one.
static size_t track_payload(int f, uint64_t off, uint8_t *dst, size_t n)
{
	size_t got = 0;
	const int ss = g_ssize[f];
	while (got < n)
	{
		uint64_t frame = (uint64_t)g_start[f] + off / ss;
		size_t at = (size_t)(off % ss), k = ss - at;
		if (k > n - got) k = n - got;
		size_t r = chd_bytes(frame * CHD_FRAME + at, dst + got, k);
		got += r;
		off += r;
		if (r < k) break;
	}
	return got;
}

// A DVD image made with `chdman createcd`: one track of 2048-byte sectors in CD frames.
static int cd_sectors(uint32_t lba, void *buf, int count)
{
	size_t got = track_payload(0, (uint64_t)lba * 2048, (uint8_t *)buf, (size_t)count * 2048);
	return got >= 2048 ? (int)(got / 2048) : -1;
}

// ------------------------------------------------------------------ the tracks

static const struct { const char *name; int type, ssize; } k_types[] =
{
	{ "AUDIO",          DVD_CUE_TT_AUDIO, 2352 },
	{ "MODE2_RAW",      DVD_CUE_TT_MODE2, 2352 },
	{ "MODE2",          DVD_CUE_TT_MODE2, 2336 },
	{ "MODE2_FORM_MIX", DVD_CUE_TT_MODE2, 2336 },
	{ "MODE2_FORM1",    DVD_CUE_TT_OTHER, 2048 },
	{ "MODE2_FORM2",    DVD_CUE_TT_OTHER, 2324 },
	{ "MODE1",          DVD_CUE_TT_OTHER, 2048 },
	{ "MODE1_RAW",      DVD_CUE_TT_OTHER, 2352 },
};

int dvd_chd_add_track(const char *meta, dvd_cue_sheet *s, int *frames, uint64_t *fbytes,
                      char *err, int errsz)
{
	int num = 0, fr = 0, pregap = 0;
	char type[32] = { 0 }, sub[32] = { 0 }, pgtype[32] = { 0 };
	// CHT2 adds the pregap to CHTR's line; POSTGAP is silence that is not in the file.
	int got = sscanf(meta, "TRACK:%d TYPE:%31s SUBTYPE:%31s FRAMES:%d PREGAP:%d PGTYPE:%31s",
	                 &num, type, sub, &fr, &pregap, pgtype);
	if (got < 4 || num < 1 || num > 99 || fr < 1 || fr > 1000000 || pregap < 0)
	{
		snprintf(err, errsz, "track description not understood");
		return -1;
	}
	if (s->ntracks >= DVD_CUE_MAX_TRACKS)
	{
		snprintf(err, errsz, "more than %d tracks", DVD_CUE_MAX_TRACKS);
		return -1;
	}
	int k = -1;
	for (int i = 0; i < (int)(sizeof(k_types) / sizeof(k_types[0])); i++)
		if (!strcmp(type, k_types[i].name)) k = i;
	if (k < 0)
	{
		snprintf(err, errsz, "TRACK %02d: unknown type %s", num, type);
		return -1;
	}
	const int stored = got >= 6 && pgtype[0] == 'V';
	if (stored && pregap >= fr)
	{
		snprintf(err, errsz, "TRACK %02d: its pregap is longer than the track", num);
		return -1;
	}

	const int f = s->nfiles;
	dvd_cue_file *cf = &s->f[f];
	memset(cf, 0, sizeof(*cf));
	snprintf(cf->name, sizeof(cf->name), "track %d", num);
	cf->ftype = k_types[k].type == DVD_CUE_TT_AUDIO ? DVD_CUE_FT_MOTOROLA : DVD_CUE_FT_BINARY;

	dvd_cue_track *t = &s->t[s->ntracks];
	memset(t, 0, sizeof(*t));
	t->num       = num;
	t->type      = k_types[k].type;
	t->ssize     = k_types[k].ssize;
	t->idx0_file = (stored && pregap) ? f : -1;
	t->idx1_file = f;
	t->idx1      = stored ? pregap : 0;
	t->pregap    = stored ? 0 : pregap;

	*frames = fr;
	*fbytes = (uint64_t)fr * t->ssize;
	s->nfiles++;
	s->ntracks++;
	return 0;
}

// ------------------------------------------------------------------ the mount

static int chd_fail(const char *path, const char *why)
{
	chd_log("%s: %s", path, why);
	chd_shut();
	// As dvd_cue.cpp's cue_fail(): never while an MGL launch is in flight (issue #48).
	if (!dvd_launch_ui_busy())
	{
		char msg[200];
		snprintf(msg, sizeof(msg), "Cannot play this CHD\n\n%.150s", why);
		InfoMessage(msg, 4000, "DVD");
	}
	return DVD_CHD_NONE;
}

static int has_meta(uint32_t tag)
{
	char m[256];
	UINT32 len = 0;
	return chd_get_metadata(g_chd, tag, 0, m, sizeof(m), &len, NULL, NULL) == CHDERR_NONE;
}

int dvd_chd_mount(const char *path)
{
	chd_shut();
	char full[1024];
	snprintf(full, sizeof(full), "%s", getFullPath(path));

	chd_src *src = (chd_src *)calloc(1, sizeof(chd_src));
	if (!src) return chd_fail(path, "out of memory");
	struct stat st;
	src->fd = open(full, O_RDONLY | O_CLOEXEC);
	if (src->fd < 0 || fstat(src->fd, &st))
	{
		if (src->fd >= 0) close(src->fd);
		free(src);
		return chd_fail(path, "cannot open the file");
	}
	posix_fadvise(src->fd, 0, 0, POSIX_FADV_RANDOM);
	src->size = (uint64_t)st.st_size;
	src->cf.argp = src;
	src->cf.fsize = src_size;
	src->cf.fread = src_read;
	src->cf.fseek = src_seek;
	src->cf.fclose = src_close;

	chd_error e = chd_open_core_file(&src->cf, CHD_OPEN_READ, NULL, &g_chd);   // closes src on failure
	if (e != CHDERR_NONE)
	{
		g_chd = 0;
		return chd_fail(path, e == CHDERR_REQUIRES_PARENT ? "It holds only the changes to another CHD"
		                                                  : chd_error_string(e));
	}

	const chd_header *h = chd_get_header(g_chd);
	g_hunkbytes = h->hunkbytes;
	g_hunks     = h->totalhunks;
	g_logical   = h->logicalbytes;
	if (!g_hunkbytes || !(g_hunk = (uint8_t *)malloc(g_hunkbytes))) return chd_fail(path, "out of memory");

	if (has_meta(GDROM_OLD_METADATA_TAG) || has_meta(GDROM_TRACK_METADATA_TAG))
		return chd_fail(path, "It is a GD-ROM, not a DVD or CD");
	if (has_meta(HARD_DISK_METADATA_TAG) || has_meta(AV_METADATA_TAG) || has_meta(AV_LD_METADATA_TAG))
		return chd_fail(path, "It is not a DVD or CD image");

	// ---- its CD tracks, if it has any
	static dvd_cue_sheet sheet;       // ~60 KB: keep it off the stack
	static uint64_t fbytes[DVD_CUE_MAX_FILES];
	memset(&sheet, 0, sizeof(sheet));
	char err[200] = { 0 };
	int frame = 0;
	for (int i = 0; ; i++)
	{
		char m[256] = { 0 };
		if (chd_get_metadata(g_chd, CDROM_TRACK_METADATA2_TAG, i, m, sizeof(m) - 1, NULL, NULL, NULL) != CHDERR_NONE &&
		    chd_get_metadata(g_chd, CDROM_TRACK_METADATA_TAG,  i, m, sizeof(m) - 1, NULL, NULL, NULL) != CHDERR_NONE)
			break;
		int fr = 0;
		if (dvd_chd_add_track(m, &sheet, &fr, &fbytes[i < DVD_CUE_MAX_FILES ? i : 0], err, sizeof(err)))
			return chd_fail(path, err);
		g_start[i] = frame;
		g_ssize[i] = sheet.t[i].ssize;
		frame += (fr + CHD_TRACK_PAD - 1) / CHD_TRACK_PAD * CHD_TRACK_PAD;
	}

	chd_log("%s: v%u, %llu MB, %u-byte hunks of %u, %d CD track(s)", path, h->version,
	        (unsigned long long)(g_logical >> 20), g_hunkbytes, h->unitbytes, sheet.ntracks);

	if (!sheet.ntracks)
	{
		if (h->unitbytes != 2048) return chd_fail(path, "It is not a DVD or CD image");
		if (!dvd_css_open_sectors(path, g_logical, dvd_sectors, chd_shut))
			return chd_fail(path, "could not start the disc source");
		return DVD_CHD_DISC;
	}

	if ((uint64_t)frame * CHD_FRAME > g_logical + (uint64_t)CHD_TRACK_PAD * CHD_FRAME || h->unitbytes != CHD_FRAME)
		return chd_fail(path, "its tracks do not fit the image");

	if (sheet.ntracks == 1 && sheet.t[0].type == DVD_CUE_TT_OTHER && sheet.t[0].ssize == 2048)
	{
		if (!dvd_css_open_sectors(path, fbytes[0], cd_sectors, chd_shut))
			return chd_fail(path, "could not start the disc source");
		return DVD_CHD_DISC;
	}

	// dvd_cue owns the image from here: it calls chd_shut() on a refusal and on close.
	int kind = dvd_cue_mount_sheet(path, &sheet, fbytes, "CHD", track_payload, chd_shut);
	return kind == DVD_CUE_AUDIO ? DVD_CHD_DISC : kind == DVD_CUE_VCD ? DVD_CHD_VCD : DVD_CHD_NONE;
}
