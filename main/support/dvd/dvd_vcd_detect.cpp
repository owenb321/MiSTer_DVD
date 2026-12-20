// dvd_vcd_detect.cpp — see dvd_vcd_detect.h.

#include <stdint.h>
#include <string.h>
#include <stdlib.h>          // qsort
#include <limits.h>          // INT_MAX -- CDSL_CURRENT expands to it via <linux/cdrom.h>
#include <sys/ioctl.h>
#include <linux/cdrom.h>
#include <scsi/sg.h>

#include "dvd_vcd_detect.h"
#include "dvd_mountname.h"

// Read one 2048-byte data sector with READ(10) -- the same call
// dvd_detect.cpp's dvd_video_probe() uses. The drive's block layer
// translates whatever the underlying CD sector mode is (Mode 1, Mode 2
// Form 1) into 2048 bytes of user data for this command; VCD/SVCD's
// ISO9660 filesystem sectors are ordinary Mode 2 Form 1, so the same call
// that reads a DVD's PVD reads a CD's.
static int vcd_read10(int fd, uint32_t lba, uint8_t *buf)
{
	uint8_t cdb[10] = { 0x28, 0,
		(uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
		0, 0, 1, 0 };
	uint8_t sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = 2048;
	io.dxferp = buf;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;
	if (ioctl(fd, SG_IO, &io) < 0) return -1;
	if (io.status || io.host_status) return -1;
	return 0;
}

// True if the ISO9660 directory-record identifier at `name`/`nlen` matches
// `want` exactly (directory identifiers carry no ";1" version suffix, unlike
// file identifiers).
static int name_is(const uint8_t *name, uint8_t nlen, const char *want)
{
	size_t wlen = strlen(want);
	if (nlen != wlen) return 0;
	return !memcmp(name, want, wlen);
}

int dvd_vcd_probe(int fd)
{
	uint8_t sec[2048];
	if (vcd_read10(fd, 16, sec)) return 0;              // primary volume descriptor
	if (memcmp(sec + 1, "CD001", 5)) return 0;

	uint32_t root_lba = sec[158] | (sec[159] << 8) | (sec[160] << 16) | ((uint32_t)sec[161] << 24);
	uint32_t root_len = sec[166] | (sec[167] << 8) | (sec[168] << 16) | ((uint32_t)sec[169] << 24);
	uint32_t nsec = (root_len + 2047) / 2048;
	if (nsec > 8) nsec = 8;
	for (uint32_t s = 0; s < nsec; s++)
	{
		if (vcd_read10(fd, root_lba + s, sec)) break;
		uint32_t off = 0;
		while (off + 33 < 2048)
		{
			uint8_t rlen = sec[off];
			if (!rlen) break;
			uint8_t flags = sec[off + 25];
			uint8_t nlen = sec[off + 32];
			if ((flags & 0x02) && off + 33 + nlen <= 2048 &&
			    (name_is(sec + off + 33, nlen, "MPEGAV") ||
			     name_is(sec + off + 33, nlen, "MPEG2")))
				return 1;
			off += rlen;
		}
	}
	return 0;
}

// ---------------------------------------------------------------------------
// CD-i Digital Video (issue #205)
// ---------------------------------------------------------------------------

// READ CD (0xBE) of ONE raw sector: expected type "any", cdb[9]=0xF8 = sync +
// header + subheader + user data + EDC/ECC, 2352 bytes -- the CDB dvd_vcd.cpp's
// scsi_read_cd() sends, so a drive that serves the movie serves the probe.
// READ(10) is NOT enough here, for two reasons: it cannot return a Form 2 sector
// at all (the MPEG), and a drive may refuse it outright on a disc whose TOC says
// CD-i.
// -> 0 read, 1 REFUSED (the drive answered ILLEGAL REQUEST: this command or
// sector will never read), -1 anything else -- NOT READY, a timeout, a transport
// error. ⚠ The difference is the whole of the retry rule in dvd_cdi_probe(): on
// the rig a CD-i disc that went in while the core ran was refused for good,
// because udev's blkid hammered the drive with failing READ(10)s for ~90 s and
// the probe's READ CD failed inside that window.
static int cdi_read_raw_n(int fd, uint32_t lba, int k, uint8_t *raw)
{
	uint8_t cdb[12] = { 0xBE, 0x00,
		(uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
		0, 0, (uint8_t)k, 0xF8, 0, 0 };
	uint8_t sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = DVD_CDI_RAW * k;
	io.dxferp = raw;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;
	if (ioctl(fd, SG_IO, &io) < 0) return -1;
	if (!io.status && !io.host_status && !io.driver_status) return 0;
	if (io.status == 0x02 && io.sb_len_wr >= 3)   // CHECK CONDITION with sense
	{
		int key = (sense[0] & 0x7E) == 0x72 ? (sense[1] & 0x0F) : (sense[2] & 0x0F);
		if (key == 0x05) return 1;                  // ILLEGAL REQUEST
	}
	return -1;
}

static int cdi_read_raw(int fd, uint32_t lba, uint8_t *raw)
{
	return cdi_read_raw_n(fd, lba, 1, raw);
}

// The 12-byte CD sync is there.
static int cdi_synced(const uint8_t *raw)
{
	if (raw[0] || raw[11]) return 0;
	for (int i = 1; i <= 10; i++) if (raw[i] != 0xFF) return 0;
	return 1;
}

// Everything after the header (subheader, user data, EDC) is zero.
static int cdi_payload_zero(const uint8_t *raw)
{
	for (int i = 16; i < DVD_CDI_RAW; i++) if (raw[i]) return 0;
	return 1;
}

// STOP then START UNIT (~3.2 s on the rig). MEASURED, 2026-12-13, the rig's Dell
// DW316 with the CD-i CD-R: after a read far out on the disc (this probe's own
// samples) or a few seconds idle, sectors near the START of the disc read blank
// (header right, zeros after it, GOOD status) and stay blank; waiting does not cure
// it, nor does a START UNIT alone; this does, 4 of 4 trials. docs/vcd_svcd.md §3b.
static int g_cdi_respun;   // a respin happened in this dvd_cdi_probe() call
static void cdi_respin(int fd)
{
	g_cdi_respun = 1;
	for (int start = 0; start <= 1; start++)
	{
		uint8_t cdb[6] = { 0x1B, 0, 0, 0, (uint8_t)start, 0 }, sense[32];
		struct sg_io_hdr io;
		memset(&io, 0, sizeof(io));
		io.interface_id = 'S';
		io.dxfer_direction = SG_DXFER_NONE;
		io.cmd_len = sizeof(cdb);
		io.cmdp = cdb;
		io.sbp = sense;
		io.mx_sb_len = sizeof(sense);
		io.timeout = 20000;
		ioctl(fd, SG_IO, &io);
	}
}

// Sector 16 (the disc label), as cdi_read_raw() returns it -- except that a
// read the drive reports as GOOD but returns as zeros is not an answer.
// ⚠ HW, 2026-12-12 (rig's Dell DW316, the CD-i CD-R, after a day of swaps): every
// READ CD that STARTED at LBA 16 returned a correct header and an all-zero
// payload with GOOD status, so the probe refused the disc on a cold start. A
// read starting at 15 returned the real label, and from then on 16 read fine by
// any method -- as if the drive held a stale cache line keyed on the start LBA.
// No real sector 16 is all zeros after its header (a label or a PVD), so: re-read
// it from 15, and if that is zeros too, say "could not read" (-1, retried), never
// "not CD-i".
static int cdi_read_label(int fd, uint8_t *raw)
{
	static uint8_t two[2 * DVD_CDI_RAW];
	int r = cdi_read_raw(fd, 16, raw);
	if (r || !cdi_payload_zero(raw)) return r;
	r = cdi_read_raw_n(fd, 15, 2, two);
	if (r) return r;
	memcpy(raw, two + DVD_CDI_RAW, DVD_CDI_RAW);
	if (!cdi_payload_zero(raw)) return 0;
	// Still blank: the drive's stuck mode (see cdi_respin), cured by a respin.
	cdi_respin(fd);
	r = cdi_read_raw(fd, 16, raw);
	if (r) return r;
	return cdi_payload_zero(raw) ? -1 : 0;
}

// The span dvd_vcd_open() will serve: the first data track through the last
// consecutive data track (ending at a CD-DA track or the leadout). Same walk,
// so the probe samples exactly what would play. -> 0 and [*lba, *lba + *len).
static int cdi_span(int fd, int *lba, int *len)
{
	struct cdrom_tochdr hdr;
	struct cdrom_tocentry e;
	if (ioctl(fd, CDROMREADTOCHDR, &hdr) < 0) return -1;
	int t = hdr.cdth_trk0, start = -1;
	for (; t <= hdr.cdth_trk1; t++)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track = t;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0) return -1;
		if (e.cdte_ctrl & CDROM_DATA_TRACK) { start = e.cdte_addr.lba; break; }
	}
	if (start < 0) return -1;
	int end = -1;
	for (t++; t <= hdr.cdth_trk1; t++)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track = t;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0) return -1;
		if (!(e.cdte_ctrl & CDROM_DATA_TRACK)) { end = e.cdte_addr.lba; break; }
	}
	if (end < 0)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track = CDROM_LEADOUT;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0) return -1;
		end = e.cdte_addr.lba;
	}
	if (end <= start) return -1;
	*lba = start;
	*len = end - start;
	return 0;
}

static uint32_t cdi_be32(const uint8_t *p)
{
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// A sector read for the film-start walk below. -> 0 with the sector in raw, -1 when
// it cannot be trusted: refused, unreadable, no sync, or blank (the stuck drive)
// even after one respin. A blank sector AFTER this probe's one respin is taken as
// really blank: the respin cured the rig's drive 4 of 4 times, and reads here stay
// near the start of the disc, with no far read or idle to make it stick again.
static int cdi_read_known(int fd, uint32_t lba, uint8_t *raw)
{
	if (cdi_read_raw(fd, lba, raw) || !cdi_synced(raw)) return -1;
	if (!cdi_payload_zero(raw) || g_cdi_respun) return 0;
	cdi_respin(fd);
	if (cdi_read_raw(fd, lba, raw) || !cdi_synced(raw)) return -1;
	return 0;
}

static int cdi_cmp_int(const void *a, const void *b)
{
	int x = *(const int *)a, y = *(const int *)b;
	return x < y ? -1 : x > y;
}

// Where the film starts: the lowest-placed FILE on the disc whose first sector is an
// MPEG sector. Everything in front of it is the CD-i player program (HFRO: sectors
// 0-4248, ~18 s of black at the rig drive's ~230 sectors/s before the first
// picture, as the core reads through it). MEASURED on HFRO disc 1: CDI/BUMPER.DAT
// at 4249 is the intro and the disc's first MPEG sector; MPEGAV/MUSIC01.DAT at 5218
// is the film; in between, 202 sectors of Form 1 data (NINTRO/PINTRO menu files).
// So the start is read from the directory, not searched for by sampling: a sample
// landing in that 202-sector gap would skip the intro, and with it the intro->film
// junction (issue #188).
// The CD-i file system (Green Book) has no root record in the disc label, only a
// path table (size at label byte 136, BE; address at 148, BE). Its directory records
// keep ISO9660's layout (extent BE at 6, name length at 32, name at 33).
// -> the absolute LBA, or -1 with *why set: the caller then serves the span from its
// first sector, exactly as before this existed. Bounds are this walk's own, not the
// format's: past one, the walk gives up (and says so), never guesses.
#define DVD_CDI_FS_PT_MAX    2048   // path table bytes: one sector
#define DVD_CDI_FS_DIRS      64
#define DVD_CDI_FS_DIR_SECS  8      // sectors per directory
#define DVD_CDI_FS_FILES     512
static int cdi_film_start(int fd, uint32_t pt_size, uint32_t pt_lba, int span_lba, int span_len,
                          const char **why)
{
	static uint8_t raw[DVD_CDI_RAW];
	static uint8_t pt[DVD_CDI_FS_PT_MAX];
	static int     files[DVD_CDI_FS_FILES];
	uint32_t dirs[DVD_CDI_FS_DIRS];
	int nd = 0, nf = 0;

	if (!pt_size) { *why = "no path table"; return -1; }
	if (pt_size > DVD_CDI_FS_PT_MAX) { *why = "path table over one sector"; return -1; }
	if (cdi_read_known(fd, pt_lba, raw)) { *why = "path table unreadable"; return -1; }
	memcpy(pt, raw + 24, pt_size);
	for (uint32_t i = 0; i + 8 <= pt_size;)
	{
		uint32_t nl = pt[i];
		if (!nl || i + 8 + nl > pt_size) { *why = "path table malformed"; return -1; }
		if (nd == DVD_CDI_FS_DIRS) { *why = "more directories than the walk holds"; return -1; }
		dirs[nd++] = cdi_be32(pt + i + 2);
		i += 8 + nl + (nl & 1);
	}
	if (!nd) { *why = "path table empty"; return -1; }

	for (int d = 0; d < nd; d++)
	{
		int nsec = 1;
		for (int s = 0; s < nsec; s++)
		{
			if (cdi_read_known(fd, dirs[d] + s, raw)) { *why = "a directory unreadable"; return -1; }
			const uint8_t *u = raw + 24;
			if (!s)
			{
				// The first record is the directory itself: its size says how many
				// sectors the directory takes.
				if (u[0] < 34) { *why = "a directory malformed"; return -1; }
				uint32_t size = cdi_be32(u + 14);
				nsec = (int)((size + 2047) / 2048);
				if (nsec < 1) nsec = 1;
				if (nsec > DVD_CDI_FS_DIR_SECS) { *why = "a directory over the walk's size"; return -1; }
			}
			for (int j = 0; j < 2048 && u[j];)
			{
				int len = u[j];
				if (len < 34 || j + len > 2048) { *why = "a directory malformed"; return -1; }
				int nl = u[j + 32];
				if (33 + nl > len) { *why = "a directory malformed"; return -1; }
				const uint8_t *name = u + j + 33;
				int ext = (int)cdi_be32(u + j + 6);
				j += len;
				if (nl == 1 && name[0] <= 1) continue;               // itself, its parent
				// A subdirectory's record is read like a file below: it opens with
				// directory records, not MPEG, so it can never be taken as the start.
				if (ext < span_lba || ext >= span_lba + span_len) continue;
				if (nf == DVD_CDI_FS_FILES) { *why = "more files than the walk holds"; return -1; }
				files[nf++] = ext;
			}
		}
	}

	// In disc order: the first file to open with MPEG is the start. Each read is near
	// the start of the disc, one per record in front of the film (~12 on HFRO).
	qsort(files, nf, sizeof(files[0]), cdi_cmp_int);
	for (int f = 0; f < nf; f++)
	{
		if (cdi_read_known(fd, files[f], raw)) { *why = "a file's first sector unreadable"; return -1; }
		if (dvd_cdi_mpeg_sector(raw)) return files[f];
	}
	*why = "no file opens with MPEG";
	return -1;
}

// One MPEG sector of a CD-i Digital Video (or Video CD) stream: Mode 2, Form 2
// (subheader submode bit 5), and its user data opens with an MPEG pack start
// code -- each such sector carries exactly one pack. Raw layout: 12 sync, 4
// header (mode at 15), 8 subheader (submode at 18), user data from 24.
int dvd_cdi_mpeg_sector(const uint8_t *raw)
{
	if (raw[15] != 2) return 0;
	if (!(raw[18] & 0x20)) return 0;
	return raw[24] == 0x00 && raw[25] == 0x00 && raw[26] == 0x01 && raw[27] == 0xBA;
}

int dvd_cdi_probe(int fd, char *label, size_t n, int *start, const char **why)
{
	static uint8_t raw[DVD_CDI_RAW];
	if (label && n) label[0] = 0;
	if (start) *start = -1;
	if (why) *why = "";
	g_cdi_respun = 0;

	// The CD-i disc label (Green Book): record type 1, "CD-I ", at the sector an
	// ISO9660 PVD would occupy, keeping the PVD's field offsets.
	// Every "could not read" is -1, not 0: dvd_phys.cpp latches a 0 until the
	// disc is ejected, and asks again on the next scan after a -1.
	int r = cdi_read_label(fd, raw);
	if (r) return r > 0 ? 0 : -1;
	const uint8_t *lab = raw + 24;
	if (lab[0] != 1 || memcmp(lab + 1, "CD-I ", 5)) return 0;
	uint32_t pt_size = cdi_be32(lab + 136), pt_lba = cdi_be32(lab + 148);

	// A CD-i disc is not yet a movie: every CD-i GAME carries the same label, and
	// docs/physical_disc.md's rule is that no console disc auto-mounts as a movie.
	// So look for the MPEG itself. A feature film is MPEG for nearly all of its
	// length (HFRO: application data and a 10 s intro in the first ~5,200 of
	// ~330,000 sectors, docs/vcd_svcd.md §3b), so short runs at 1/4, 1/2 and 3/4
	// of the span land in it. A game with Digital Video clips may pass too, and
	// then it has MPEG to play. Bounded: 3 seeks, at most 48 sector reads, once
	// per insertion (dvd_phys.cpp's probed_unrecognized latch).
	int span_lba, span_len;
	if (cdi_span(fd, &span_lba, &span_len)) return -1;   // its label just read: transient
	int found = 0, answered = 0;
	for (int q = 1; q <= DVD_CDI_SAMPLES && !found; q++)
	{
		int at = span_lba + (int)((int64_t)span_len * q / (DVD_CDI_SAMPLES + 1));
		for (int i = 0; i < DVD_CDI_RUN && !found; i++)
		{
			if (at + i >= span_lba + span_len) break;
			r = cdi_read_raw(fd, at + i, raw);
			if (r < 0) continue;   // a scratch, or a busy drive: try the next
			answered = 1;
			if (!r) found = dvd_cdi_mpeg_sector(raw);
		}
	}
	// No sample read at all says nothing about the disc: ask again later.
	if (!found) return answered ? 0 : -1;

	// Where the film starts (cdi_film_start): the core is handed the disc from there,
	// so it does not read through the player program first. Unknown = the span's
	// first sector, as before.
	const char *no_start = "";
	int first = cdi_film_start(fd, pt_size, pt_lba, span_lba, span_len, &no_start);
	if (why) *why = no_start;
	if (first < 0) first = span_lba;

	// A movie, but is the drive serving it yet? The core decides the whole mount
	// from the FIRST frame it is served (the CD sync, dvd_iso_reader.sv's raw2352), so
	// mount only once that frame reads as data. HW, 2026-12-13: the label read in a
	// gap in udev's storm, the disc mounted, its first frame was refused, and the
	// core sat at the idle logo for good. -1 = busy: the next scan asks again.
	// ⚠ Read right after the samples far out on the disc: exactly what leaves the
	// rig's drive serving the start blank (cdi_respin), so a blank first frame is
	// respun and read once more before it counts as busy.
	if (cdi_read_raw(fd, first, raw) || !cdi_synced(raw))
		return -1;
	if (cdi_payload_zero(raw))
	{
		cdi_respin(fd);
		if (cdi_read_raw(fd, first, raw) || !cdi_synced(raw) || cdi_payload_zero(raw))
			return -1;
	}
	if (start) *start = first;

	// The label sector again for the OSD name (the buffer now holds a sample).
	if (label && n && !cdi_read_label(fd, raw))
		dvd_mountname_from_pvd(raw + 24, label, n);
	return 1;
}
