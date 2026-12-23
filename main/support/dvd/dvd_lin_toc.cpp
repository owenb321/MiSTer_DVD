// dvd_lin_toc.cpp — see dvd_lin_toc.h.

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "dvd_lin_toc.h"
#include "../../user_io.h"

#ifndef DVD_LIN_TOC_LOG_PATH
#define DVD_LIN_TOC_LOG_PATH "/tmp/dvd_report.log"   // shared with dvd_vr / dvd_phys
#endif

#define LT_HDR 16
#define LT_ENT 8

static uint8_t g_blob[LT_HDR + LT_ENT * DVD_LIN_TOC_MAX];
static int     g_len = 0;       // >0 = a blob is waiting for the next poll

static void lt_log(const char *fmt, ...)
{
	va_list ap;
	FILE *f = fopen(DVD_LIN_TOC_LOG_PATH, "a");
	if (!f) return;
	va_start(ap, fmt);
	vfprintf(f, fmt, ap);
	va_end(ap);
	fprintf(f, "\n");
	fclose(f);
}

static void put_le16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put_le32(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

uint16_t dvd_lin_toc_blk10(uint64_t blocks, uint64_t ticks)
{
	if (!ticks || !blocks) return 0;
	uint64_t r = (blocks * 900000ull + ticks / 2) / ticks;
	return (r < 100 || r > 12000) ? 0 : (uint16_t)r;
}

int dvd_lin_toc_encode(uint8_t *out, int cap, int kind,
                       const dvd_lin_toc_ent *e, int n, uint32_t total_blocks)
{
	if (n < 1 || n > DVD_LIN_TOC_MAX || !e[0].rec || !total_blocks) return 0;
	if (cap < LT_HDR + LT_ENT * n) return 0;
	for (int i = 1; i < n; i++)
		if (e[i].start <= e[i - 1].start) return 0;   // the core's walk needs them ascending
	if (e[n - 1].start >= total_blocks) return 0;

	memset(out, 0, LT_HDR);
	memcpy(out, "CDTC", 4);
	out[4] = 2;
	out[5] = (uint8_t)kind;
	put_le16(out + 6, (uint16_t)n);
	put_le32(out + 8, total_blocks);
	for (int i = 0; i < n; i++)
	{
		uint8_t *p = out + LT_HDR + LT_ENT * i;
		put_le32(p, e[i].start);
		put_le16(p + 4, e[i].blk10);
		p[6] = e[i].rec ? 1 : 0;
		p[7] = 0;
	}
	return LT_HDR + LT_ENT * n;
}

int dvd_lin_toc_set(const char *who, int kind, const dvd_lin_toc_ent *e, int n,
                    uint32_t total_blocks)
{
	g_len = 0;
	if (n > DVD_LIN_TOC_MAX)
	{
		// CLAUDE.md "never truncate silently": the stops past the bound are lost to
		// Next/Prev (and the recording holding them keeps its last in-table bounds).
		lt_log("%s: %d table entries, the core holds %d -- the rest are not skip stops",
		       who, n, DVD_LIN_TOC_MAX);
		n = DVD_LIN_TOC_MAX;
	}
	g_len = dvd_lin_toc_encode(g_blob, (int)sizeof(g_blob), kind, e, n, total_blocks);
	if (!g_len) lt_log("%s: table of %d entries refused (unsorted or empty)", who, n);
	return g_len ? n : 0;
}

void dvd_lin_toc_clear(void) { g_len = 0; }

void dvd_lin_toc_service(void)
{
	if (!g_len) return;
	user_io_set_index(DVD_LIN_TOC_INDEX);
	user_io_set_download(1);
	user_io_file_tx_data(g_blob, (uint32_t)g_len);
	user_io_set_download(0);
	printf("DVD_LIN_TOC: sent kind %u, %u entries, %u blocks\n", g_blob[5],
	       g_blob[6] | (g_blob[7] << 8),
	       g_blob[8] | (g_blob[9] << 8) | (g_blob[10] << 16) | ((uint32_t)g_blob[11] << 24));
	g_len = 0;
}
