// dvd_flat_test.cpp — host test for dvd_flat.cpp: a plain .mpg/.VOB's running
// time from its PTS, sent as a one-entry v2 track table (kind 3).
//
// Streams are synthesised here, one 2048-byte pack per picture, so every expected
// number is arithmetic on the generator's own parameters, not on the parser's
// output: N pictures at 3003 ticks run N x 3003 ticks, and N packs are N blocks.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>

static int fail = 0;
static void check(const char *what, long long got, long long want)
{
	if (got != want) { printf("  FAIL %-52s got %lld want %lld\n", what, got, want); fail = 1; }
	else               printf("  ok   %-52s %lld\n", what, got);
}

// ---- the upload seam (index 250), as dvd_vr_test ----
static uint8_t  up_blob[64];
static uint32_t up_len = 0;
static int      up_index = -1, up_sends = 0;
void user_io_set_index(unsigned char i)             { up_index = i; }
void user_io_set_download(unsigned char, int = 0)   {}
void user_io_file_tx_data(const uint8_t *a, uint32_t n)
{
	if (n <= sizeof(up_blob)) { memcpy(up_blob, a, n); up_len = n; }
	up_sends++;
}
char *getFullPath(const char *p) { static char b[1024]; snprintf(b, sizeof(b), "%s", p); return b; }
#define DVD_LIN_TOC_LOG_PATH "/dev/null"
#define DVD_FLAT_LOG_PATH    "/dev/null"
#include "dvd_lin_toc.cpp"
#include "dvd_flat.cpp"

// ============================================================ the generator

#define PACK 2048
static const uint64_t WRAP = 1ull << 33;

static void put_pts(uint8_t *p, uint64_t v, uint8_t prefix)
{
	v &= WRAP - 1;
	p[0] = (uint8_t)(prefix | ((v >> 29) & 0x0E) | 1);
	p[1] = (uint8_t)(v >> 22);
	p[2] = (uint8_t)(((v >> 14) & 0xFE) | 1);
	p[3] = (uint8_t)(v >> 7);
	p[4] = (uint8_t)(((v << 1) & 0xFE) | 1);
}

// Picture k's PTS in decode order I P B B ...: display offsets 0, 3, 1, 2 per four.
static uint64_t pic_pts(uint64_t base, int k)
{
	static const int off[4] = { 0, 3, 1, 2 };
	return base + (uint64_t)((k / 4) * 4 + off[k % 4]) * 3003;
}

// `n` packs of MPEG-2 PS, one video PES (with a PTS) per pack; a sequence header
// (29.97 Hz) in the first. restart > 0: the clock starts again at picture `restart`.
// mpeg1: MPEG-1 packs and PES headers (stuffing + STD + PTS), 25 Hz.
static uint8_t *make_ps(int n, uint64_t base, int restart, int mpeg1, int bad_markers)
{
	uint8_t *f = (uint8_t *)calloc((size_t)n, PACK);
	for (int k = 0; k < n; k++)
	{
		uint8_t *p = f + (size_t)k * PACK;
		int pk = restart > 0 && k >= restart ? k - restart : k;
		uint64_t pts = mpeg1 ? base + (uint64_t)pk * 3600 : pic_pts(base, pk);
		p[0] = 0; p[1] = 0; p[2] = 1; p[3] = 0xBA;
		int h;
		if (mpeg1) { p[4] = 0x21; h = 12; }
		else       { p[4] = 0x44; p[13] = 0xF8; h = 14; }
		uint8_t *e = p + h;
		e[0] = 0; e[1] = 0; e[2] = 1; e[3] = 0xE0;
		int plen = PACK - h - 6;
		e[4] = (uint8_t)(plen >> 8); e[5] = (uint8_t)plen;
		uint8_t *q;
		if (mpeg1)
		{
			e[6] = 0xFF; e[7] = 0xFF;                 // stuffing
			e[8] = 0x40 | 0x20; e[9] = 0x00;          // STD buffer
			put_pts(e + 10, pts, 0x20);
			q = e + 15;
		}
		else
		{
			e[6] = 0x81; e[7] = 0x80; e[8] = 0x05;
			put_pts(e + 9, pts, 0x20);
			q = e + 14;
		}
		if (bad_markers) (mpeg1 ? e[14] : e[13]) &= 0xFE;
		if (k == 0)
		{
			q[0] = 0; q[1] = 0; q[2] = 1; q[3] = 0xB3;
			q[4] = 0x2D; q[5] = 0x01; q[6] = 0xE0;
			q[7] = mpeg1 ? 0x13 : 0x14;               // aspect 1, frame rate 3 / 4
		}
	}
	return f;
}

struct mem { const uint8_t *b; uint64_t n; };
static size_t mem_read(void *ctx, uint64_t off, size_t len, uint8_t *dst)
{
	mem *m = (mem *)ctx;
	if (off >= m->n) return 0;
	if (off + len > m->n) len = (size_t)(m->n - off);
	memcpy(dst, m->b + off, len);
	return len;
}

static uint16_t want_blk10(uint64_t blocks, uint64_t ticks)
{
	return (uint16_t)((blocks * 900000ull + ticks / 2) / ticks);
}

int main(void)
{
	static uint64_t pts[4096];
	char why[200];

	printf("=== dvd_flat: the PTS scan ===\n");
	{
		uint8_t *f = make_ps(8, 90000, 0, 0, 0);
		uint32_t ft = 0;
		int n = dvd_flat_scan(f, 8 * PACK, pts, 4096, &ft);
		check("[1] MPEG-2: one PTS per pack", n, 8);
		check("[1a] decode order kept (picture 1 = P, +3 frames)", (long long)pts[1], 90000 + 3 * 3003);
		check("[1b] frame period from the sequence header", ft, 3003);
		free(f);

		f = make_ps(8, 1000, 0, 1, 0);
		ft = 0;
		n = dvd_flat_scan(f, 8 * PACK, pts, 4096, &ft);
		check("[2] MPEG-1 PES (stuffing, STD, PTS)", n, 8);
		check("[2a] ...values", (long long)pts[7], 1000 + 7 * 3600);
		check("[2b] ...25 Hz", ft, 3600);
		free(f);

		// [3] the first video stream id only: a second stream's PTS ignored.
		f = make_ps(4, 5000, 0, 0, 0);
		f[2 * PACK + 14 + 3] = 0xE1;
		n = dvd_flat_scan(f, 4 * PACK, pts, 4096, &ft);
		check("[3] a second video stream is not counted", n, 3);
		free(f);

		f = make_ps(4, 5000, 0, 0, 1);
		check("[4] PTS without its marker bits: not a PTS", dvd_flat_scan(f, 4 * PACK, pts, 4096, &ft), 0);
		free(f);
	}

	printf("=== dvd_flat: running time ===\n");
	{
		uint64_t h[4] = { 100 + 3 * 3003, 100, 100 + 3003, 100 + 2 * 3003 };   // B-pictures first
		uint64_t t[3] = { 100 + 50 * 3003, 100 + 52 * 3003, 100 + 51 * 3003 };
		check("[5] earliest head to latest tail, plus a frame",
		      (long long)dvd_flat_duration(h, 4, t, 3, 3003), 53 * 3003);
		uint64_t hw[2] = { WRAP - 3003, WRAP - 2 * 3003 };
		uint64_t tw[2] = { 5 * 3003, 4 * 3003 };
		check("[5a] across the 2^33 wrap", (long long)dvd_flat_duration(hw, 2, tw, 2, 3003), 8 * 3003);
		check("[5b] an empty side: 0", (long long)dvd_flat_duration(h, 4, t, 0, 3003), 0);
	}

	printf("=== dvd_flat: the probe ===\n");
	{
		const int N = 2000;                    // 4 MB: past the 1 MB sample threshold
		uint8_t *f = make_ps(N, 900000, 0, 0, 0);
		mem m = { f, (uint64_t)N * PACK };
		uint16_t b = 0;
		check("[6] a straight file: timed", dvd_flat_probe(mem_read, &m, m.n, &b, why, sizeof(why)), 1);
		check("[6a] ...rate = blocks over running time", b, want_blk10(N, (uint64_t)N * 3003));
		free(f);

		f = make_ps(N, WRAP - 700 * 3003, 0, 0, 0);
		m.b = f;
		check("[6b] wrapping mid-file: timed", dvd_flat_probe(mem_read, &m, m.n, &b, why, sizeof(why)), 1);
		check("[6c] ...same rate", b, want_blk10(N, (uint64_t)N * 3003));
		free(f);

		f = make_ps(N, 900000, N / 2, 0, 0);   // two halves, the clock restarting
		m.b = f;
		check("[7] a restarting clock: refused", dvd_flat_probe(mem_read, &m, m.n, &b, why, sizeof(why)), 0);
		check("[7a] ...and says so", strstr(why, "straight through") != 0, 1);
		free(f);

		f = (uint8_t *)calloc(N, PACK);        // an elementary stream / no PES
		m.b = f;
		check("[8] no PTS: refused", dvd_flat_probe(mem_read, &m, m.n, &b, why, sizeof(why)), 0);
		check("[8b] ...for want of a PTS", strstr(why, "no video PTS") != 0, 1);
		free(f);

		// [8a] 20 packs over 60 s: 3 blocks per 10 s, under lin_rate's band.
		f = make_ps(20, 0, 0, 1, 0);
		for (int k = 1; k < 20; k++) put_pts(f + (size_t)k * PACK + 12 + 10, (uint64_t)k * 90000 * 3, 0x20);
		m.b = f; m.n = 20 * PACK;
		check("[8a] a rate outside the band: refused", dvd_flat_probe(mem_read, &m, m.n, &b, why, sizeof(why)), 0);
		check("[8c] ...for its rate", strstr(why, "rate band") != 0, 1);
		free(f);
	}

	printf("=== dvd_flat: the mount hook ===\n");
	{
		const int N = 600;
		uint8_t *f = make_ps(N, 0, 0, 0, 0);
		char path[] = "/tmp/dvd_flat_test_XXXXXX";
		int fd = mkstemp(path);
		if (fd < 0 || write(fd, f, (size_t)N * PACK) != (ssize_t)N * PACK) { printf("FAIL tmp\n"); return 1; }
		close(fd);
		char mpg[64], iso[64];
		snprintf(mpg, sizeof(mpg), "%s.MPG", path);
		snprintf(iso, sizeof(iso), "%s.iso", path);
		rename(path, mpg);
		symlink(mpg, iso);

		up_sends = 0;
		dvd_flat_note(0, 1, 0, mpg);
		dvd_lin_toc_service();
		check("[9] a plain .MPG: one table goes out", up_sends, 1);
		check("[9a] ...v2, kind 3 (flat)", up_index == 250 && up_blob[4] == 2 && up_blob[5] == 3, 1);
		check("[9b] ...one entry", up_blob[6] | (up_blob[7] << 8), 1);
		check("[9c] ...its rate", up_blob[20] | (up_blob[21] << 8), want_blk10(N, (uint64_t)N * 3003));
		check("[9d] ...the file's blocks", up_blob[8] | (up_blob[9] << 8), N);

		up_sends = 0;
		dvd_flat_note(0, 1, 1, mpg);  dvd_lin_toc_service();
		check("[9e] taken by one of our sources: nothing", up_sends, 0);
		dvd_flat_note(1, 1, 0, mpg);  dvd_lin_toc_service();
		check("[9f] another slot: nothing", up_sends, 0);
		dvd_flat_note(0, 1, 0, iso);  dvd_lin_toc_service();
		check("[9g] not .mpg/.vob: nothing", up_sends, 0);
		dvd_flat_note(0, 0, 0, mpg);  dvd_lin_toc_service();
		check("[9h] a failed mount: nothing", up_sends, 0);

		// [9i] remounted before the poll: the first file's table never goes out.
		dvd_flat_note(0, 1, 0, mpg);
		dvd_flat_note(0, 0, 0, 0);    // an unmount
		dvd_lin_toc_service();
		check("[9i] unmounted before the poll: nothing", up_sends, 0);

		unlink(iso); unlink(mpg);
		free(f);
	}

	printf("\n=== dvd_flat tests: %s ===\n", fail ? "FAILED" : "ALL GREEN");
	return fail;
}
