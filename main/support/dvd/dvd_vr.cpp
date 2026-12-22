// dvd_vr.cpp — see dvd_vr.h.
//
// The VR_MANGR.IFO layout below is dvd-vr's (github.com/pixelb/dvd-vr, dvd-vr.c),
// field for field; its struct names are kept in the comments so the two can be
// read side by side. Everything in the IFO is BIG-endian (UDF, underneath, is
// little-endian -- see dvd_udf.cpp).

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <scsi/sg.h>
#include <linux/cdrom.h>
#include <linux/fs.h>

#include "dvd_vr.h"
#include "dvd_udf.h"
#include "dvd_launch.h"
#include "dvd_readahead.h"
#include "../../menu.h"      // InfoMessage()
#include "../../file_io.h"   // getFullPath()

#define VR_BS          2048
#define VR_MAX_IFO     (4u << 20)   // a VMGI is tens of KB; refuse anything absurd
#define VR_CPRM_PROBE  8            // sectors sampled per recording for scrambling

#ifndef DVD_VR_LOG_PATH
#define DVD_VR_LOG_PATH "/tmp/dvd_report.log"   // shared with dvd_phys / dvd_report
#endif

static void vr_log(const char *fmt, ...)
{
	va_list ap;
	FILE *f = fopen(DVD_VR_LOG_PATH, "a");
	if (!f) return;
	va_start(ap, fmt);
	fprintf(f, "DVD_VR: ");
	vfprintf(f, fmt, ap);
	va_end(ap);
	fprintf(f, "\n");
	fclose(f);
}

static inline uint16_t be16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static inline uint32_t be32(const uint8_t *p)
{
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// ---------------------------------------------------------------------------
// Sector sources: an image file, or the optical drive
// ---------------------------------------------------------------------------

typedef struct { int fd; int is_drive; } vr_src;

#ifndef DVD_VR_TEST
// READ(10), the same command dvd_detect / dvd_css use on this drive; the kernel's
// block path is avoided for the same reasons they avoid it.
static int drive_read10(int fd, uint32_t lba, uint8_t *buf, uint32_t count)
{
	while (count)
	{
		uint32_t n = count > 32 ? 32 : count;
		uint8_t cdb[10] = { 0x28, 0,
			(uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
			0, (uint8_t)(n >> 8), (uint8_t)n, 0 };
		uint8_t sense[32];
		struct sg_io_hdr io;
		memset(&io, 0, sizeof(io));
		io.interface_id = 'S';
		io.dxfer_direction = SG_DXFER_FROM_DEV;
		io.cmd_len = sizeof(cdb);
		io.cmdp = cdb;
		io.dxfer_len = n * VR_BS;
		io.dxferp = buf;
		io.sbp = sense;
		io.mx_sb_len = sizeof(sense);
		io.timeout = 5000;
		if (ioctl(fd, SG_IO, &io) < 0 || io.status || io.host_status) return -1;
		lba += n; buf += (size_t)n * VR_BS; count -= n;
	}
	return 0;
}

// First /dev/srN holding a ready disc; returns an fd (caller closes) or -1.
static int find_drive(char *out, int out_sz)
{
	for (int i = 0; i < 8; i++)
	{
		char path[16];
		snprintf(path, sizeof(path), "/dev/sr%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;
		if (ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT) == CDS_DISC_OK)
		{
			snprintf(out, out_sz, "%s", path);
			return fd;
		}
		close(fd);
	}
	return -1;
}

static uint32_t drive_sectors(int fd)
{
	uint64_t bytes = 0;
	if (ioctl(fd, BLKGETSIZE64, &bytes) < 0) return 0;
	return (uint32_t)(bytes / VR_BS);
}
#endif

static int src_read(void *ctx, uint32_t lba, uint32_t count, uint8_t *buf)
{
	vr_src *s = (vr_src *)ctx;
	if (s->is_drive) return drive_read10(s->fd, lba, buf, count);

	size_t want = (size_t)count * VR_BS;
	off_t  off  = (off_t)lba * VR_BS;
	size_t got  = 0;
	while (got < want)
	{
		ssize_t r = pread(s->fd, buf + got, want - got, off + (off_t)got);
		if (r < 0) { if (errno == EINTR) continue; return -1; }
		if (r == 0) return -1;   // past the end of the image
		got += (size_t)r;
	}
	return 0;
}

// ---------------------------------------------------------------------------
// Session state
// ---------------------------------------------------------------------------

typedef struct
{
	uint32_t virt;    // first sector of this recording in the virtual stream
	uint32_t vro;     // first sector of it in VR_MOVIE.VRO
	uint32_t count;
	uint8_t  aspect;  // MPEG-2 aspect_ratio_information to force (2 = 4:3, 3 = 16:9), 0 = leave
} vr_seg;

static vr_src   g_src = { -1, 0 };
static udf_vol  g_vol;
static udf_file g_vro;
static vr_seg  *g_seg = NULL;
static uint32_t g_nseg = 0;
static uint32_t g_total = 0;    // virtual stream length, sectors
static int      g_active = 0;
static int      g_ra = 0;       // 1 while the read-ahead ring is OURS (dvd_vr_close stops it)

static char     notice[96] = "";
static time_t   notice_until = 0;
static time_t   notice_shown = 0;   // second of the last InfoMessage (once-a-second pacing)

static void set_notice(const char *msg)
{
	snprintf(notice, sizeof(notice), "%s", msg);
	notice_until = time(NULL) + 8;
	notice_shown = 0;   // a NEW notice shows at the next tick, not after the old one's second
}

void dvd_vr_close(void)
{
	// FIRST: the ring's worker reads g_vol / g_vro / g_seg / g_src.fd, freed below.
	// Only a ring we started: a failed VR claim on a DVD-Video .iso runs this too,
	// and the ring then belongs to (or is about to belong to) another source.
	if (g_ra) { dvd_ra_stop(); g_ra = 0; }
	udf_file_free(&g_vro);
	udf_unmount(&g_vol);
	free(g_seg);
	g_seg = NULL;
	g_nseg = 0;
	g_total = 0;
	if (g_src.fd >= 0) close(g_src.fd);
	g_src.fd = -1;
	g_src.is_drive = 0;
	g_active = 0;
}

// ---------------------------------------------------------------------------
// VR_MANGR.IFO -> the recording list
// ---------------------------------------------------------------------------

typedef struct
{
	uint32_t vro;
	uint32_t count;
	uint8_t  aspect;
	uint8_t  fmt;
} vr_prog;

#define NEED(off, n) do { if ((uint64_t)(off) + (n) > len) { \
	vr_log("IFO truncated at offset %llu", (unsigned long long)(off)); goto bad; } } while (0)

// Parse the RTR_VMGI. Fills *progs (malloc'd, program order) and returns the
// number of programs, or -1. *cprm is the "CPRM supported" flag.
static int parse_ifo(const uint8_t *ifo, uint64_t len, uint64_t vro_sectors,
                     vr_prog **progs, int *cprm)
{
	vr_prog *p = NULL;
	*progs = NULL;

	// rtav_vmgi_t: 512 bytes, id "DVD_RTR_VMG0"
	if (len < 512 || memcmp(ifo, "DVD_RTR_VMG0", 12)) { vr_log("not a DVD-VR IFO"); return -1; }
	{
		*cprm = ifo[267] != 0;                 // mat.cprm.supported
		uint32_t pgit = be32(ifo + 256);       // mat.pgit_sa

		// pgiti_t: zero1[2] nr_of_pgi nr_of_vob_formats pgit_ea[4]
		NEED(pgit, 8);
		uint8_t nr_pgi = ifo[pgit + 2];
		uint8_t nfmt   = ifo[pgit + 3];
		if (nr_pgi == 0) { vr_log("IFO has no program info table"); return -1; }
		if (nr_pgi > 1) vr_log("IFO has %u VRO info tables; using the first, as dvd-vr does", nr_pgi);

		// vob_format_t[nfmt], 60 bytes each: video_attr[2] ...
		uint64_t fmts = pgit + 8;
		NEED(fmts, 60u * nfmt);

		// pgi_gi_t: nr_of_programs[2], then vvobi_sa[4] per program (relative to pgiti)
		uint64_t gi = fmts + 60u * nfmt;
		NEED(gi, 2);
		uint16_t nprog = be16(ifo + gi);
		NEED(gi + 2, 4u * nprog);

		p = (vr_prog *)calloc(nprog ? nprog : 1, sizeof(vr_prog));
		if (!p) return -1;

		for (uint16_t i = 0; i < nprog; i++)
		{
			uint64_t vvob = pgit + be32(ifo + gi + 2 + 4u * i);
			// vvob_t: vob_attr[2] timestamp[5] data1 vob_format_id s_ptm[6] e_ptm[6] = 21
			NEED(vvob, 21);
			uint16_t vob_attr = be16(ifo + vvob);
			uint8_t  fmt      = ifo[vvob + 8];

			// "adjacent VOB" info follows when bit 0x80 is set, then 2 unknown bytes
			uint64_t map = vvob + 21 + ((vob_attr & 0x80) ? 12 : 0) + 2;
			// vobu_map_t: nr_of_time_info[2] nr_of_vobu_info[2] time_offset[2] vob_offset[4]
			NEED(map, 10);
			uint16_t ntime = be16(ifo + map);
			uint16_t nvobu = be16(ifo + map + 2);
			uint32_t vob   = be32(ifo + map + 6);

			// time_info_t[ntime] (7 bytes), then vobu_info_t[nvobu] (3 bytes, size & 0x3FF)
			uint64_t info = map + 10 + 7u * ntime;
			NEED(info, 3u * nvobu);
			uint32_t sectors = 0;
			for (uint16_t k = 0; k < nvobu; k++) sectors += be16(ifo + info + 3u * k + 1) & 0x03FF;

			p[i].vro   = vob;
			p[i].count = sectors;
			p[i].fmt   = fmt;

			// Aspect to force: dvd-vr's fix_mpeg2_aspect(). Only for MPEG-2 -- in
			// MPEG-1 the same four bits are a PIXEL aspect and mean something else.
			if (fmt >= 1 && fmt <= nfmt)
			{
				uint16_t va = be16(ifo + fmts + 60u * (fmt - 1));
				int aspect      = (va >> 10) & 3;
				int compression = (va >> 14) & 3;
				if (compression == 1 && aspect <= 1) p[i].aspect = (uint8_t)(aspect + 2);
			}

			if ((uint64_t)vob + sectors > vro_sectors)
			{
				vr_log("recording %u (VRO %u+%u) runs past the VRO (%llu sectors) -- skipped",
				       i + 1, vob, sectors, (unsigned long long)vro_sectors);
				p[i].count = 0;
			}
		}
		*progs = p;
		return nprog;
	}
bad:
	free(p);
	return -1;
}
#undef NEED

// Is this recording CPRM-scrambled? dvd-vr's check_mpeg_encryption(): the PES
// scrambling bits of a video (E0) or private-1 (BD) packet. Returns 1/0, -1 on a
// read error.
static int prog_scrambled(uint32_t vro, uint32_t count)
{
	uint8_t buf[VR_CPRM_PROBE * VR_BS];
	uint32_t n = count < VR_CPRM_PROBE ? count : VR_CPRM_PROBE;
	if (udf_file_read(&g_vol, &g_vro, vro, n, buf)) return -1;
	for (uint32_t s = 0; s < n; s++)
	{
		const uint8_t *b = buf + (size_t)s * VR_BS;
		for (int i = 0; i + 7 <= VR_BS; i++)
		{
			if (b[i] || b[i + 1] || b[i + 2] != 1) continue;
			if (b[i + 3] != 0xE0 && b[i + 3] != 0xBD) continue;
			uint8_t f = b[i + 6];
			if ((f & 0xC0) == 0x80) return (f & 0x30) != 0;   // MPEG-2 PES header
		}
	}
	return 0;
}

// ---------------------------------------------------------------------------
// Open
// ---------------------------------------------------------------------------

// Mount the UDF volume and decide whether this is a DVD-VR disc. Returns 1 and
// leaves g_vol / the IFO+VRO file entries loaded, or 0.
static int recognise(vr_src *src, uint32_t total_sectors, const char *what, udf_file *ifo)
{
	udf_unmount(&g_vol);   // a previous claim's sparing remaps (g_vol is static: safe on the first)
	int r = udf_mount(&g_vol, src_read, src, total_sectors);
	if (r == 0) return 0;   // not UDF at all: not ours, and not worth a log line
	if (r < 0) { vr_log("%s: UDF not usable (%s)", what, g_vol.err); return 0; }

	udf_file f;
	// A disc that also carries VIDEO_TS is DVD-Video first: the menus live there.
	if (udf_lookup(&g_vol, "VIDEO_TS", &f) == 1) { udf_file_free(&f); return 0; }

	r = udf_lookup(&g_vol, "DVD_RTAV/VR_MANGR.IFO", ifo);
	if (r == 0) return 0;
	if (r < 0) { vr_log("%s: DVD_RTAV/VR_MANGR.IFO: %s", what, g_vol.err); return 0; }

	r = udf_lookup(&g_vol, "DVD_RTAV/VR_MOVIE.VRO", &g_vro);
	if (r != 1)
	{
		vr_log("%s: DVD-VR disc with no VR_MOVIE.VRO (%s)", what, r < 0 ? g_vol.err : "absent");
		udf_file_free(ifo);
		return 0;
	}
	return 1;
}

static int vr_src_read(void *buf, uint32_t lba, uint32_t count);   // the ring's source

static int open_common(const char *what, uint32_t total_sectors)
{
	udf_file ifo_f;
	if (!recognise(&g_src, total_sectors, what, &ifo_f)) { dvd_vr_close(); return 0; }

	if (ifo_f.size < 512 || ifo_f.size > VR_MAX_IFO)
	{
		vr_log("%s: VR_MANGR.IFO size %llu is implausible", what, (unsigned long long)ifo_f.size);
		udf_file_free(&ifo_f);
		dvd_vr_close();
		return 0;
	}
	uint32_t ifo_sec = (uint32_t)((ifo_f.size + VR_BS - 1) / VR_BS);
	uint8_t *ifo = (uint8_t *)malloc((size_t)ifo_sec * VR_BS);
	if (!ifo || udf_file_read(&g_vol, &ifo_f, 0, ifo_sec, ifo))
	{
		vr_log("%s: cannot read VR_MANGR.IFO", what);
		free(ifo);
		udf_file_free(&ifo_f);
		dvd_vr_close();
		return 0;
	}

	uint64_t vro_sectors = (g_vro.size + VR_BS - 1) / VR_BS;
	vr_prog *prog = NULL;
	int cprm = 0;
	int nprog = parse_ifo(ifo, ifo_f.size, vro_sectors, &prog, &cprm);
	free(ifo);
	udf_file_free(&ifo_f);
	if (nprog < 0) { dvd_vr_close(); return 0; }

	g_seg = (vr_seg *)calloc(nprog ? nprog : 1, sizeof(vr_seg));
	if (!g_seg) { free(prog); dvd_vr_close(); return 0; }

	int protected_n = 0;
	for (int i = 0; i < nprog; i++)
	{
		if (!prog[i].count) continue;

		// The IFO flag says only that the disc CAN carry CPRM; whether a given
		// recording is scrambled is in its packets. A scrambled recording is left
		// out of the stream altogether: served, it would trip the core's CSS
		// detector, which would name the wrong scheme and mute the audio.
		if (cprm)
		{
			int s = prog_scrambled(prog[i].vro, prog[i].count);
			if (s != 0)
			{
				if (s > 0) protected_n++;
				vr_log("%s: recording %d %s -- skipped", what, i + 1,
				       s > 0 ? "is CPRM-protected" : "could not be read");
				continue;
			}
		}

		vr_seg *g = &g_seg[g_nseg++];
		g->virt   = g_total;
		g->vro    = prog[i].vro;
		g->count  = prog[i].count;
		g->aspect = prog[i].aspect;
		g_total  += prog[i].count;
	}
	free(prog);

	vr_log("%s: %d recording(s), %u playable, %d CPRM-protected, %u MB", what, nprog,
	       g_nseg, protected_n, (unsigned)(((uint64_t)g_total * VR_BS) >> 20));
	// A Sparable (DVD-RW) volume: say how many packets the drive had spared, so a
	// report from a worn disc shows the remap path was taken.
	if (g_vol.spare_plen)
		vr_log("%s: sparable partition, packet %u, %u packet(s) remapped", what,
		       g_vol.spare_plen, g_vol.n_spare);

	if (!g_nseg)
	{
		if (protected_n) set_notice("DVD-VR disc\n\nAll recordings are copy-\nprotected (CPRM)");
		else vr_log("%s: nothing playable", what);
		dvd_vr_close();
		return 0;
	}
	if (protected_n)
	{
		char msg[96];
		snprintf(msg, sizeof(msg), "DVD-VR disc\n\n%d protected recording%s\nskipped (CPRM)",
		         protected_n, protected_n == 1 ? "" : "s");
		set_notice(msg);
	}
	g_active = 1;
	// Behind the read-ahead ring, like every other slot-0 source (a plain .iso, a
	// drive, a VCD): one worker thread owns the source, the poll thread copies out
	// of the ring, and integration step 49 defers a request the ring does not hold
	// yet. A stall on a network share or a re-spinning drive is then absorbed
	// instead of freezing the core's data and the OSD. If the worker fails to
	// start, dvd_vr_read() reads synchronously, as before. docs/dvd_vr.md §5.
	g_ra = dvd_ra_start(vr_src_read, g_total) == 0;
	if (!g_ra) vr_log("%s: no read-ahead ring, reading synchronously", what);
	return 1;
}

int dvd_vr_open_image(const char *path)
{
	if (g_active || !path) return 0;

	// getFullPath() returns a shared static buffer: copy it.
	char full[1024];
	snprintf(full, sizeof(full), "%s", getFullPath(path));

	int fd = open(full, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return 0;
	struct stat st;
	if (fstat(fd, &st) != 0 || st.st_size < 258 * VR_BS) { close(fd); return 0; }

	// As open_plain_image() in dvd_css.cpp: the ring is the read-ahead, and the
	// kernel's own (4 MB at a time on CIFS) is a transfer a jump has to wait out.
	posix_fadvise(fd, 0, 0, POSIX_FADV_RANDOM);
	g_src.fd = fd;
	g_src.is_drive = 0;
	return open_common(path, (uint32_t)(st.st_size / VR_BS));
}

int dvd_vr_open_drive(void)
{
	if (g_active) return 0;
	char dev[16] = "";
	int fd = find_drive(dev, sizeof(dev));
	if (fd < 0) { vr_log("no ready drive"); return 0; }
	g_src.fd = fd;
	g_src.is_drive = 1;
	return open_common(dev, drive_sectors(fd));
}

int dvd_vr_probe(int fd)
{
	// Mounting leaves state in g_vol / g_vro; never probe over a live session.
	if (g_active) return 0;
	vr_src s = { fd, 1 };
	udf_file ifo;
	int yes = recognise(&s, drive_sectors(fd), "probe", &ifo);
	if (yes) udf_file_free(&ifo);
	udf_file_free(&g_vro);
	udf_unmount(&g_vol);
	return yes;
}

int dvd_vr_active(void) { return g_active; }

uint64_t dvd_vr_size(void) { return g_active ? (uint64_t)g_total * VR_BS : 0; }

// ---------------------------------------------------------------------------
// Serving sectors
// ---------------------------------------------------------------------------

// dvd-vr's fix_mpeg2_aspect(): a camcorder codes a 16:9 recording's sequence
// header as 4:3 and signals widescreen only in the IFO (and a pan-scan size the
// core does not use). The core's Auto aspect follows the sequence header, so the
// header is corrected in flight. Byte 7 of a sequence header is
// aspect_ratio_information << 4 | frame_rate_code.
//
// Only inside a VIDEO PES PAYLOAD. The elementary stream cannot contain 00 00 01
// except as a start code, but a whole sector can: a PES header ending in two zero
// bytes (flags2, header_data_length = 0), then a payload that opens with 01 B3
// mid-slice, reads as a sequence header. A whole-sector scan rewrote slice data
// there -- 8 times in a real recorder disc's 448 MB (Sylvania DVR90DEA,
// 2026-12-20), each a corrupt macroblock until the next I-picture. A header
// whose start code straddles two packets is missed: its aspect stays as
// recorded, which costs one header's Auto aspect and nothing else.
static void fix_aspect(uint8_t *b, uint8_t code)
{
	if (b[0] || b[1] || b[2] != 1 || b[3] != 0xBA || (b[4] & 0xC0) != 0x40) return;   // MPEG-2 packs only
	int p = 14 + (b[13] & 7);
	while (p + 9 <= VR_BS && !b[p] && !b[p + 1] && b[p + 2] == 1)
	{
		uint8_t sid = b[p + 3];
		int end = p + 6 + ((b[p + 4] << 8) | b[p + 5]);
		if (end > VR_BS) end = VR_BS;
		if (sid >= 0xE0 && sid <= 0xEF)
		{
			for (int i = p + 9 + b[p + 8]; i + 8 <= end; i++)
				if (!b[i] && !b[i + 1] && b[i + 2] == 1 && b[i + 3] == 0xB3)
					b[i + 7] = (uint8_t)((b[i + 7] & 0x0F) | (code << 4));
		}
		p = end;
	}
}

// The segment holding virtual sector `lba`, or NULL past the end.
static const vr_seg *seg_of(uint32_t lba)
{
	uint32_t lo = 0, hi = g_nseg;
	while (lo < hi)
	{
		uint32_t mid = (lo + hi) / 2;
		if (lba < g_seg[mid].virt) hi = mid;
		else if (lba >= g_seg[mid].virt + g_seg[mid].count) lo = mid + 1;
		else return &g_seg[mid];
	}
	return NULL;
}

// The read-ahead worker's source (dvd_readahead.h's contract, the same one
// dvd_css_read / dvd_vcd_read keep): fill ALL `count` sectors, unreadable ones
// zero-filled, or return -1 only when the FIRST cannot be read. While the worker
// runs it is the only caller, so g_vol / g_vro / g_src are touched by one thread.
static int vr_src_read(void *buf, uint32_t lba, uint32_t count)
{
	if (!g_active) return -1;
	uint8_t *out = (uint8_t *)buf;
	uint32_t left = count;

	// Every sector of the request is filled, across recording joins and UDF
	// extent joins alike: the caller serves the whole buffer.
	while (left)
	{
		const vr_seg *g = seg_of(lba);
		if (!g) { memset(out, 0, (size_t)left * VR_BS); break; }

		uint32_t off = lba - g->virt;
		uint32_t n   = g->count - off;
		if (n > left) n = left;

		if (udf_file_read(&g_vol, &g_vro, (uint64_t)g->vro + off, n, out))
		{
			static int errs = 0;
			if (errs < 10) { errs++; vr_log("read %u@%u failed: %s", n, lba, g_vol.err); }
			if (left == count) return -1;   // the first sector: Main retries the window
			memset(out, 0, (size_t)left * VR_BS);   // later: zero-fill, never short
			break;
		}
		if (g->aspect)
			for (uint32_t s = 0; s < n; s++) fix_aspect(out + (size_t)s * VR_BS, g->aspect);

		out  += (size_t)n * VR_BS;
		lba  += n;
		left -= n;
	}
	return (int)count;
}

// Main's read hook (integration step 70): a copy out of the ring while it runs
// (step 49 checked the window is there), else the source, synchronously.
int dvd_vr_read(void *buf, uint32_t lba, uint32_t count)
{
	if (g_ra && dvd_ra_active()) return dvd_ra_read(buf, lba, count);
	return vr_src_read(buf, lba, count);
}

// ---------------------------------------------------------------------------
// Notice
// ---------------------------------------------------------------------------

// Same discipline as dvd_css_tick(): never raise InfoMessage while an MGL launch
// is pending (it pins menustate and freezes the launch -- issue #48), and push the
// window along instead of spending it.
void dvd_vr_tick(void)
{
	if (!notice_until) return;
	time_t now = time(NULL);
	if (now >= notice_until) { notice_until = 0; return; }
	if (dvd_launch_ui_busy()) { notice_until = now + 2; return; }

	if (now != notice_shown)
	{
		notice_shown = now;
		InfoMessage(notice, 2000, "DVD");
	}
}
