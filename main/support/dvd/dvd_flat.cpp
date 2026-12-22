// dvd_flat.cpp — see dvd_flat.h.

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include "dvd_flat.h"
#include "dvd_lin_toc.h"
#include "../../file_io.h"   // getFullPath() -- MiSTer storage path -> absolute

#ifndef DVD_FLAT_LOG_PATH
#define DVD_FLAT_LOG_PATH "/tmp/dvd_report.log"   // the support bundle's log
#endif

#define PTS_WRAP  (1ull << 33)
#define PTS_MASK  (PTS_WRAP - 1)
#define MAX_PTS   4096                         // per read; a 256 KB head holds ~100
#define MAX_TICKS (24ull * 3600 * 90000)       // a day: anything longer is a misread

static void flat_log(const char *fmt, ...)
{
	va_list ap;
	FILE *f = fopen(DVD_FLAT_LOG_PATH, "a");
	if (!f) return;
	fprintf(f, "DVD_FLAT: ");
	va_start(ap, fmt);
	vfprintf(f, fmt, ap);
	va_end(ap);
	fprintf(f, "\n");
	fclose(f);
}

// A PES PTS field: '001x' / '0010' prefix nibble, then 33 bits around three marker
// bits. The markers are checked: a stray 00 00 01 Ex inside audio payload is far
// less likely to carry all three.
static int read_pts(const uint8_t *p, uint64_t *out)
{
	if (!(p[0] & 1) || !(p[2] & 1) || !(p[4] & 1)) return 0;
	*out = ((uint64_t)((p[0] >> 1) & 7) << 30) | ((uint64_t)p[1] << 22) |
	       ((uint64_t)(p[2] >> 1) << 15) | ((uint64_t)p[3] << 7) | (p[4] >> 1);
	return 1;
}

// Frame period by MPEG frame_rate_code (ISO 13818-2 table 6-4), in 90 kHz ticks,
// rounded: 23.976 and 59.94 are not whole.
static const uint32_t k_frame[16] = { 0, 3754, 3750, 3600, 3003, 3000, 1800, 1502, 1500 };

int dvd_flat_scan(const uint8_t *buf, size_t len, uint64_t *pts, int max, uint32_t *frame_ticks)
{
	int n = 0, sid = -1;
	for (size_t i = 0; i + 14 <= len && n < max; i++)
	{
		if (buf[i] || buf[i + 1] || buf[i + 2] != 1) continue;
		uint8_t c = buf[i + 3];
		if (c == 0xB3)                                    // sequence header
		{
			uint32_t f = k_frame[buf[i + 7] & 0x0F];
			if (f && frame_ticks) *frame_ticks = f;
			continue;
		}
		if ((c & 0xF0) != 0xE0) continue;
		if (sid >= 0 && c != sid) continue;
		size_t h = i + 6;
		uint64_t v;
		if ((buf[h] & 0xC0) == 0x80)                      // MPEG-2 PES
		{
			if (!(buf[h + 1] & 0x80)) continue;           // no PTS on this packet
			if ((buf[h + 3] & 0xE0) != 0x20 || !read_pts(buf + h + 3, &v)) continue;
		}
		else                                              // MPEG-1 PES
		{
			int k = 0;
			while (buf[h] == 0xFF && k < 16 && h + 1 < len) { h++; k++; }
			if ((buf[h] & 0xC0) == 0x40) h += 2;          // STD buffer size
			if (h + 5 > len || (buf[h] & 0xE0) != 0x20 || !read_pts(buf + h, &v)) continue;
		}
		sid = c;
		pts[n++] = v;
	}
	return n;
}

// The earliest of a run of PTS (B-pictures come out of order): "before" is a
// signed 33-bit delta, so a wrap inside the run is harmless.
static uint64_t earliest(const uint64_t *p, int n)
{
	uint64_t start = p[0];
	for (int i = 1; i < n; i++)
		if (((p[i] - start) & PTS_MASK) >= PTS_WRAP / 2) start = p[i];
	return start;
}

uint64_t dvd_flat_duration(const uint64_t *head, int nh, const uint64_t *tail, int nt,
                           uint32_t frame_ticks)
{
	if (nh <= 0 || nt <= 0) return 0;
	uint64_t start = earliest(head, nh);
	uint64_t last = 0;
	for (int i = 0; i < nt; i++)
	{
		uint64_t d = (tail[i] - start) & PTS_MASK;
		if (d >= PTS_WRAP / 2) continue;                  // before the start: not the end
		if (d > last) last = d;
	}
	if (!last) return 0;
	return last + (frame_ticks ? frame_ticks : 3003);
}

int dvd_flat_probe(dvd_flat_read_fn rd, void *ctx, uint64_t size, uint16_t *blk10,
                   char *why, int whysz)
{
	static uint8_t  buf[DVD_FLAT_HEAD];
	static uint64_t head[MAX_PTS], tail[MAX_PTS], mid[MAX_PTS];
	uint32_t ft = 0;

	if (size < 2048) { snprintf(why, whysz, "too small"); return 0; }
	size_t hl = size < DVD_FLAT_HEAD ? (size_t)size : DVD_FLAT_HEAD;
	size_t got = rd(ctx, 0, hl, buf);
	int nh = dvd_flat_scan(buf, got, head, MAX_PTS, &ft);
	got = rd(ctx, size - hl, hl, buf);
	int nt = dvd_flat_scan(buf, got, tail, MAX_PTS, &ft);
	if (!nh || !nt) { snprintf(why, whysz, "no video PTS at the %s", !nh ? "start" : "end"); return 0; }

	uint64_t dur = dvd_flat_duration(head, nh, tail, nt, ft);
	if (!dur || dur > MAX_TICKS)
	{
		snprintf(why, whysz, "running time %llu ticks is not plausible", (unsigned long long)dur);
		return 0;
	}
	uint64_t start = earliest(head, nh);

	// The PTS must run straight through: each inside sample within a quarter of the
	// running time of where its bytes sit.
	if (size > 4ull * DVD_FLAT_HEAD)
	{
		for (int s = 1; s <= 3; s++)
		{
			uint64_t off = size * s / 4;
			got = rd(ctx, off, DVD_FLAT_SAMPLE, buf);
			int nm = dvd_flat_scan(buf, got, mid, MAX_PTS, &ft);
			if (!nm) continue;                                // nothing to judge by
			uint64_t t    = (mid[0] - start) & PTS_MASK;
			uint64_t pred = dur * s / 4;
			uint64_t err  = t > pred ? t - pred : pred - t;
			if (err > dur / 4)
			{
				snprintf(why, whysz, "the clock does not run straight through (at %d/4 of the file: "
				         "%llu s, expected about %llu s)", s,
				         (unsigned long long)(t / 90000), (unsigned long long)(pred / 90000));
				return 0;
			}
		}
	}

	uint64_t blocks = (size + 2047) / 2048;
	uint16_t r = dvd_lin_toc_blk10(blocks, dur);
	if (!r)
	{
		snprintf(why, whysz, "%llu blocks in %llu s is outside the clock's rate band",
		         (unsigned long long)blocks, (unsigned long long)(dur / 90000));
		return 0;
	}
	*blk10 = r;
	snprintf(why, whysz, "%llu s, %u blocks per 10 s", (unsigned long long)(dur / 90000), r);
	return 1;
}

// ---------------------------------------------------------------- the hook

static int g_toc = 0;    // the pending track table is ours

static size_t fd_read(void *ctx, uint64_t off, size_t len, uint8_t *dst)
{
	int fd = *(int *)ctx;
	size_t n = 0;
	while (n < len)
	{
		ssize_t r = pread(fd, dst + n, len - n, (off_t)(off + n));
		if (r <= 0) break;
		n += (size_t)r;
	}
	return n;
}

static int timed_ext(const char *path)
{
	const char *dot = strrchr(path, '.');
	if (!dot) return 0;
	return !strcasecmp(dot, ".mpg") || !strcasecmp(dot, ".mpeg") || !strcasecmp(dot, ".vob");
}

void dvd_flat_note(int index, int ret, int ours, const char *path)
{
	if (index != 0) return;
	// A table of ours not yet sent belongs to the file this call replaces.
	if (g_toc) { dvd_lin_toc_clear(); g_toc = 0; }
	if (!ret || ours || !path || !*path || !timed_ext(path)) return;

	const char *full = getFullPath(path);
	int fd = open(full, O_RDONLY | O_CLOEXEC);
	if (fd < 0) { flat_log("%s: cannot open for timing", path); return; }   // e.g. inside a zip
	struct stat st;
	if (fstat(fd, &st) || st.st_size <= 0) { close(fd); return; }

	uint16_t blk10 = 0;
	char why[160];
	int ok = dvd_flat_probe(fd_read, &fd, (uint64_t)st.st_size, &blk10, why, sizeof(why));
	close(fd);
	if (!ok)
	{
		flat_log("%s: no exact running time (%s) -- the clock measures as it plays", path, why);
		return;
	}
	dvd_lin_toc_ent e = { 0, blk10, 1 };
	if (dvd_lin_toc_set("DVD_FLAT", DVD_LIN_TOC_FLAT, &e, 1,
	                    (uint32_t)(((uint64_t)st.st_size + 2047) / 2048)) > 0)
		g_toc = 1;
	flat_log("%s: %s", path, why);
}
