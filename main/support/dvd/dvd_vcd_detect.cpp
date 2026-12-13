// dvd_vcd_detect.cpp — see dvd_vcd_detect.h.

#include <stdint.h>
#include <string.h>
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
static void cdi_respin(int fd)
{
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

int dvd_cdi_probe(int fd, char *label, size_t n)
{
	static uint8_t raw[DVD_CDI_RAW];
	if (label && n) label[0] = 0;

	// The CD-i disc label (Green Book): record type 1, "CD-I ", at the sector an
	// ISO9660 PVD would occupy, keeping the PVD's field offsets.
	// Every "could not read" is -1, not 0: dvd_phys.cpp latches a 0 until the
	// disc is ejected, and asks again on the next scan after a -1.
	int r = cdi_read_label(fd, raw);
	if (r) return r > 0 ? 0 : -1;
	const uint8_t *lab = raw + 24;
	if (lab[0] != 1 || memcmp(lab + 1, "CD-I ", 5)) return 0;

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

	// A movie, but is the drive serving it yet? The core decides the whole mount
	// from the span's FIRST frame (the CD sync, dvd_iso_reader.sv's raw2352), so
	// mount only once that frame reads as data. HW, 2026-12-13: the label read in a
	// gap in udev's storm, the disc mounted, its first frame was refused, and the
	// core sat at the idle logo for good. -1 = busy: the next scan asks again.
	// ⚠ Read right after the samples far out on the disc: exactly what leaves the
	// rig's drive serving the start blank (cdi_respin), so a blank first frame is
	// respun and read once more before it counts as busy.
	if (cdi_read_raw(fd, span_lba, raw) || !cdi_synced(raw))
		return -1;
	if (cdi_payload_zero(raw))
	{
		cdi_respin(fd);
		if (cdi_read_raw(fd, span_lba, raw) || !cdi_synced(raw) || cdi_payload_zero(raw))
			return -1;
	}

	// The label sector again for the OSD name (the buffer now holds a sample).
	if (label && n && !cdi_read_label(fd, raw))
		dvd_mountname_from_pvd(raw + 24, label, n);
	return 1;
}
