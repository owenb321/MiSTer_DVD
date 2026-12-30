// dvd_vcd.cpp — see dvd_vcd.h.
//
// Self-contained on purpose, in the dvd_detect.cpp / dvd_css.cpp style: it
// finds its own drive and issues its own ioctls, with no dependency on stock
// Main's support/physical_disc/physical_disc.cpp. dvd_vcd_open() mirrors
// dvd_css_open()'s shape exactly (its own device scan, its own persistent
// fd) because it is called the same way -- from user_io_file_mount()'s
// dispatch, which has no fd to hand over. Only the READ CD (0xBE) CDB shape
// is adapted from the same command as the parked feature/cdda-physical
// branch's dvd_cdda.cpp (hardware-proven there) -- the one difference is the
// "expected sector type" and "main channel selection" fields, spelled out
// below, because a VCD/SVCD data track mixes Mode 2 Form 1 (filesystem) and
// Form 2 (MPEG payload) sectors while a CD-DA track is one uniform type
// throughout.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <fcntl.h>
#include <unistd.h>
#include <limits.h>          // INT_MAX -- CDSL_CURRENT expands to it via <linux/cdrom.h>
#include <sys/ioctl.h>
#include <scsi/sg.h>
#include <linux/cdrom.h>

#include "dvd_vcd.h"
#include "dvd_readahead.h"
#include "dvd_lin_toc.h"

static int vcd_src_read(void *buf, uint32_t lba, uint32_t cnt);

// Bursts are capped at what one 16 KB transfer could possibly touch:
// 16384/2352 rounds up to 7, +1 headroom. In practice dvd/emu.sv requests one
// 2048-byte block per sd_* round trip today, so most calls ask for a single
// frame's worth or less -- this just bounds the worst case a future change
// might ask for.
#define VCD_BURST_MAX   16
#define VCD_TIMEOUT_MS  3000

// A frame the drive hands back BLANK -- its sync and header right, every byte after
// the header (16..2351: subheader, data, EDC/ECC) zero -- with GOOD status. Served
// as read, blank frames starve the decoder; cold starts ended in UNSUPPORTED IMAGE
// (docs/vcd_svcd.md §3b "A drive that reads zeros"). A real disc can hold such frames
// too: sectors 0-15 of two of three White Book VCDs here (the empty area ahead of
// the volume descriptor), and one's last 150. See healthy() for how the two are told apart.
// MEASURED on the rig's drive (Dell DW316, the CD-i CD-R, 2026-12-13): after a read
// far out on the disc followed by ~6 s idle (4 of 4 trials), or after the probe's
// far samples, the sectors near the START of the disc read blank and STAY blank --
// far sectors still read, waiting does not help, a START UNIT does not help; a STOP
// then START UNIT (~3.2 s) cures it every time. And a second, milder mode: a read
// that STARTS at LBA 16 is blank, one starting at 15 is not.
// So a blank frame is re-read at once, starting ONE SECTOR EARLY; still blank, the
// disc is spun down and up (once per call) and the frame read again; then it is
// served as read, with a log line. A respin that did not help switches respins off
// for VCD_RESPIN_OFF calls, so a disc that really is blank somewhere costs one
// respin, not one per window. VCD_BLANK_BUDGET bounds the re-reads of one call.
#define VCD_BLANK_TRIES     3    // re-reads of one blank frame (the 2nd after a respin)
#define VCD_BLANK_BUDGET   12    // re-reads per vcd_src_read() call
#define VCD_RESPIN_OFF    256    // calls without respins after one that did not help
// The stuck mode blanks the whole start of the disc, so one frame there that a disc never
// leaves empty tells it from a frame AUTHORED blank: the span's 16th, a VCD's volume
// descriptor. It reads as data = the drive is well, and the blank frame is the disc's own:
// served at once. Without this the empty lead-in of a White Book VCD cost ~5 s each time
// the core read block 0 (HW, 2026-12-30: first picture 18 s, 29 s where it reads it thrice).
#define VCD_WITNESS        16
#define VCD_RUN_MS       1000    // an authored blank run goes on over calls this close

// The span's FIRST frame decides the whole mount: dvd_iso_reader.sv reads block 0
// once and takes the raw-CD path only if the CD sync is there. Served blank or
// zero-filled, the core takes it for a flat file and the disc never plays, with no
// message (HW, 2026-12-13, a mount that raced udev's storm). So that one frame is
// re-read, unreadable or blank, for up to VCD_FIRST_TRIES x VCD_FIRST_PAUSE_MS
// (~5 s; a blank one is respun first) before it is served as it is, with a log line.
#ifndef VCD_FIRST_PAUSE_MS
#define VCD_FIRST_PAUSE_MS 500
#endif
#define VCD_FIRST_TRIES    10

static dvd_vcd_track g_trk;
static int           g_fd   = -1;
static int           g_open = 0;
static char          g_dev[16] = {0};
static uint8_t      *g_scratch = 0;      // VCD_BURST_MAX frames
static int           g_readfail = 0;     // rate-limited logging
static int           g_blanklog = 0;     // rate-limited logging
static int           g_run_next = -1;    // the frame after an authored blank run...
static uint32_t      g_run_ms = 0;       // ...and when it was served (VCD_RUN_MS)
static int           g_respin_off = 0;   // calls left with respins off (VCD_RESPIN_OFF)
// A non-drive source (dvd_vcd_open_source). NULL = the drive.
static dvd_vcd_frames_fn g_src_rd = 0;
static void        (*g_src_close)(void) = 0;

// ---------------------------------------------------------------- pure helper

uint64_t dvd_vcd_image_size(const dvd_vcd_track *trk)
{
	if (!trk || trk->len <= 0) return 0;
	return (uint64_t)trk->len * DVD_VCD_RAW;
}

// ---------------------------------------------------------------- drive access

// READ CD (0xBE). cdb[1]=0x00 declares "expected sector type = any" (a VCD/
// SVCD data track mixes Mode 2 Form 1 filesystem sectors with Form 2 MPEG
// payload sectors, so nothing narrower is safe) and cdb[9]=0xF8 asks for the
// FULL RAW SECTOR -- Sync(1) + Header=11(header AND subheader) + UserData(1)
// + EDC/ECC(1) -- exactly 2352 bytes matching a .bin rip byte for byte.
// ⚠ This is DELIBERATELY NOT the CD-DA branch's cdb[9]=0x10 ("user data
// only"): a CD-DA sector's "user data" IS all 2352 bytes, but a Mode 2
// sector's is not -- dvd_iso_reader.sv's raw2352 detector reads the 12-byte
// sync pattern and the mode/submode bytes at fixed offsets 15/18, all of
// which sit OUTSIDE "user data" for this sector type and would be missing
// from a 0x10 read.
static int scsi_read_cd(int fd, int lba, int count, uint8_t *dst, int timeout_ms)
{
	uint8_t cdb[12] = { 0 }, sense[32] = { 0 };
	struct sg_io_hdr io;

	cdb[0]  = 0xBE;
	cdb[1]  = 0x00;
	cdb[2]  = (lba >> 24) & 0xFF; cdb[3] = (lba >> 16) & 0xFF;
	cdb[4]  = (lba >> 8)  & 0xFF; cdb[5] = lba & 0xFF;
	cdb[6]  = (count >> 16) & 0xFF; cdb[7] = (count >> 8) & 0xFF;
	cdb[8]  = count & 0xFF;
	cdb[9]  = 0xF8;
	cdb[10] = 0x00;

	memset(&io, 0, sizeof(io));
	io.interface_id    = 'S';
	io.cmd_len         = sizeof(cdb);
	io.cmdp            = cdb;
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.dxfer_len       = count * DVD_VCD_RAW;
	io.dxferp          = dst;
	io.sbp             = sense;
	io.mx_sb_len       = sizeof(sense);
	io.timeout         = timeout_ms;

	if (ioctl(fd, SG_IO, &io) < 0) return -1;
	if (io.status || io.host_status || io.driver_status) return -1;
	return 0;
}

// Per-sector MSF fallback, used only when a burst fails. A drive that
// refuses 0xBE mid-disc (a scratch) may still serve this one.
static int ioctl_read_raw(int fd, int lba, uint8_t *dst)
{
	union { struct cdrom_msf msf; uint8_t raw[DVD_VCD_RAW]; } req;
	int f = lba + 150;   // MSF is offset by the 2-second lead-in
	memset(&req, 0, sizeof(req));
	req.msf.cdmsf_min0   = f / (75 * 60);
	req.msf.cdmsf_sec0   = (f / 75) % 60;
	req.msf.cdmsf_frame0 = f % 75;
	if (ioctl(fd, CDROMREADRAW, &req) < 0) return -1;
	memcpy(dst, req.raw, DVD_VCD_RAW);
	return 0;
}

// The sector lines also go to /tmp/dvd_report.log, beside the DVD_PHYS lines a user
// pastes: the Main's stdout is /dev/console on a MiSTer, seen by no one.
static void vcd_log(const char *msg, int lba, int t)
{
	printf("DVD_VCD: sector %d %s %d\n", lba, msg, t);
	FILE *f = fopen("/tmp/dvd_report.log", "a");
	if (f) { fprintf(f, "DVD_VCD: sector %d %s %d\n", lba, msg, t); fclose(f); }
}

// Read `count` CONSECUTIVE disc sectors, clamped to the track by the caller.
#ifdef DVD_VCD_TEST
// The host test supplies its own, filling each frame from its disc LBA so
// every byte of the virtual image is traceable back to the sector it must
// have come from. This is the ONLY seam in the module: everything else is
// either pure arithmetic or the TOC read.
static int read_frames(int lba, int count, uint8_t *dst);
#else
static int read_frames(int lba, int count, uint8_t *dst)
{
	if (!scsi_read_cd(g_fd, lba, count, dst, VCD_TIMEOUT_MS)) return 0;

	// Burst failed: fall back per sector so one bad frame costs one frame of
	// video, not the whole window.
	for (int i = 0; i < count; i++)
	{
		uint8_t *p = dst + (size_t)i * DVD_VCD_RAW;
		if (!scsi_read_cd(g_fd, lba + i, 1, p, VCD_TIMEOUT_MS)) continue;
		if (!ioctl_read_raw(g_fd, lba + i, p)) continue;
		// Unreadable. Zero-fill so dvd_iso_reader.sv's mode/submode bytes read
		// as a harmless Form-1 sector (mode != 2, skipped by the deblocker)
		// rather than a plausible-looking wrong payload.
		memset(p, 0, DVD_VCD_RAW);
		if (g_readfail < 10)
		{
			g_readfail++;
			vcd_log("unreadable, zero-filled (sync too); read attempts:", lba + i, 2);
		}
	}
	return 0;
}
#endif

// 1 when the 12-byte CD sync is there: the drive READ the frame. read_frames()
// zero-fills a frame it could not read, sync and all.
static int frame_synced(const uint8_t *p)
{
	if (p[0] || p[11]) return 0;
	for (int i = 1; i <= 10; i++)
		if (p[i] != 0xFF) return 0;
	return 1;
}

// 1 for the drive's BLANK frame: read (sync there), everything after the 16-byte
// sync + header zero (see VCD_BLANK_*). An unreadable, zero-filled frame is NOT
// blank: re-reading what the drive refuses only multiplies its refusals. HW,
// 2026-12-13: a CD-i disc put in while the core ran, udev's storm, every read
// refused -- each refused frame drew 4 more refused re-reads, the core waited 28 s
// for one window, and the disc never played.
static int frame_blank(const uint8_t *p)
{
	if (!frame_synced(p)) return 0;
	for (int i = 16; i < DVD_VCD_RAW; i++)
		if (p[i]) return 0;
	return 1;
}

// STOP then START UNIT on the drive (see VCD_BLANK_*). Blocks ~3 s on the rig.
#ifdef DVD_VCD_TEST
static int drive_respin(void);     // the host test's seam
#else
static int ssu(int start)
{
	uint8_t cdb[6] = { 0x1B, 0, 0, 0, (uint8_t)(start ? 1 : 0), 0 }, sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id    = 'S';
	io.cmd_len         = sizeof(cdb);
	io.cmdp            = cdb;
	io.dxfer_direction = SG_DXFER_NONE;
	io.sbp             = sense;
	io.mx_sb_len       = sizeof(sense);
	io.timeout         = 20000;
	if (ioctl(g_fd, SG_IO, &io) < 0) return -1;
	return (io.status || io.host_status || io.driver_status) ? -1 : 0;
}
static int drive_respin(void)
{
	int r = ssu(0);
	return ssu(1) | r;
}
#endif

static uint32_t vcd_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint32_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
}

// One source call's allowance: re-reads left, whether it has respun the disc, and
// whether the witness frame read as data (VCD_WITNESS).
struct heal_state { int budget; int respun; int well; };

// 1 when the drive is reading the start of the disc, so a blank frame is the disc's own.
// Asked once per call when the answer is yes; again after a respin when it was no.
static int healthy(heal_state *h)
{
	static uint8_t w[2 * DVD_VCD_RAW];
	if (h->well) return 1;
	if (g_trk.len <= VCD_WITNESS) return 0;
	read_frames(g_trk.lba + VCD_WITNESS - 1, 2, w);     // one early: the start-LBA mode
	const uint8_t *p = w + DVD_VCD_RAW;
	h->well = frame_synced(p) && !frame_blank(p);
	return h->well;
}

// Respin once per call, unless one that did not help switched respins off.
static int may_respin(heal_state *h)
{
	if (h->respun || g_respin_off) return 0;
	h->respun = 1;
	drive_respin();
	return 1;
}

// Re-read the blank frames of a window just read from the drive.
static void heal_blank_frames(int lba, int count, uint8_t *dst, heal_state *h)
{
	static uint8_t two[2 * DVD_VCD_RAW];
	for (int i = 0; i < count; i++)
	{
		uint8_t *p = dst + (size_t)i * DVD_VCD_RAW;
		if (!frame_blank(p)) continue;

		// an authored blank run: this call's, or the last call's going on. Windows are not
		// whole frames, so a call often starts on the last one's final frame again.
		if ((lba + i == g_run_next || lba + i == g_run_next - 1) &&
		    (h->well || vcd_ms() - g_run_ms < VCD_RUN_MS))
		{
			g_run_next = lba + i + 1;
			g_run_ms = vcd_ms();
			continue;
		}

		int t = 0, healed = 0, respun = 0, own = 0;
		while (t < VCD_BLANK_TRIES && h->budget > 0)
		{
			if (t && (own = healthy(h))) break;
			if (t == 1) respun = may_respin(h);
			t++; h->budget--;
			int at = lba + i > 0 ? lba + i - 1 : 0;   // one sector early
			read_frames(at, lba + i - at + 1, two);
			const uint8_t *q = two + (size_t)(lba + i - at) * DVD_VCD_RAW;
			// refused now: the drive is busy, not blank -- stop re-reading this call
			if (!frame_synced(q)) { h->budget = 0; break; }
			if (!frame_blank(q)) { memcpy(p, q, DVD_VCD_RAW); healed = 1; break; }
		}
		if (own) { g_run_next = lba + i + 1; g_run_ms = vcd_ms(); }
		if (respun && !healed && !own) g_respin_off = VCD_RESPIN_OFF;
		if (g_blanklog < 20)
		{
			g_blanklog++;
			if (healed) vcd_log(respun ? "read back blank -- clean after a respin, re-reads:"
			                           : "read back blank -- clean on re-read", lba + i, t);
			else if (own) vcd_log("blank on the disc itself; re-reads:", lba + i, t);
			else        vcd_log("still blank, served as read; re-reads:", lba + i, t);
		}
	}
}

// See VCD_FIRST_*. `p` holds the span's first frame as read; re-read it in place.
static void first_frame_guard(uint8_t *p, heal_state *h)
{
	int t = 0;
	while (t < VCD_FIRST_TRIES && (!frame_synced(p) || frame_blank(p)))
	{
		if (frame_blank(p) && healthy(h)) break;     // the disc's own: a White Book VCD

		// blank: the stuck drive, a respin cures it; refused: busy, wait
		if (!(frame_blank(p) && may_respin(h)) && VCD_FIRST_PAUSE_MS)
			usleep(VCD_FIRST_PAUSE_MS * 1000);
		t++;
		read_frames(g_trk.lba, 1, p);
	}
	if (t)
		vcd_log(frame_synced(p) && (h->well || !frame_blank(p))
		            ? "(the first) read on re-read" : "(the first) still unreadable, served as read; re-reads:",
		        g_trk.lba, t);
}

// ---------------------------------------------------------------- open / close

// Find the first /dev/srN reporting a disc ready. Mirrors dvd_css.cpp's
// find_dvd_device() (its size-query and not-ready fallback are DVD-CSS-only
// concerns, not needed here -- dvd_vcd_open() is called moments after
// dvd_phys.cpp's own probe found the same drive ready, so the common case is
// an immediate re-hit).
#ifndef DVD_VCD_TEST
static int find_vcd_device(char *out, int outsz)
{
	for (int i = 0; i < 8; i++)
	{
		char path[32];
		snprintf(path, sizeof(path), "/dev/sr%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;
		int status = ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT);
		close(fd);
		if (status == CDS_DISC_OK)
		{
			snprintf(out, outsz, "%s", path);
			return 1;
		}
	}
	return 0;
}
#else
// The host test fakes open()/close() too and drives find_vcd_device() through
// its own fake_* state -- see dvd_vcd_test.cpp.
static int find_vcd_device(char *out, int outsz);
#endif

static int g_start_hint = -1;
void dvd_vcd_set_start(int lba) { g_start_hint = lba; }

// ---------------------------------------------------------------- track stops

#define VCD_MAX_TRACKS 99           // a CD's own limit (the TOC's track numbers)
static int g_toc = 0;               // this source queued the pending track table
static int g_src_start[VCD_MAX_TRACKS];
static int g_src_n = 0;
void dvd_vcd_set_tracks(const int *start, int n)
{
	g_src_n = 0;
	if (!start || n <= 0) return;
	if (n > VCD_MAX_TRACKS) n = VCD_MAX_TRACKS;     // a .cue's own bound, the same 99
	memcpy(g_src_start, start, (size_t)n * sizeof(int));
	g_src_n = n;
}

int dvd_vcd_toc_entries(const int *start, int n, int len, dvd_lin_toc_ent *out)
{
	if (!start || !out || n < 3 || start[0] != 0) return 0;
	for (int i = 1; i < n; i++)
		if (start[i] <= start[i - 1] || start[i] >= len) return 0;
	int k = 0;
	out[k].start = 0; out[k].blk10 = 0; out[k].rec = 1; k++;  // track 1 + the first movie
	for (int i = 2; i < n; i++)
	{
		out[k].start = (uint32_t)((uint64_t)start[i] * DVD_VCD_RAW / 2048);
		out[k].blk10 = 0;                  // the core's fixed CD rate is exact
		out[k].rec   = 1;
		k++;
	}
	return k;
}

static void queue_toc(const int *start, int n, int len)
{
	dvd_lin_toc_ent ent[VCD_MAX_TRACKS];
	int k = dvd_vcd_toc_entries(start, n, len, ent);
	if (!k)
	{
		if (n >= 3) printf("DVD_VCD: %d tracks, but their starts are out of order -- no track stops\n", n);
		return;
	}
	uint32_t total = (uint32_t)(((uint64_t)len * DVD_VCD_RAW + 2047) / 2048);
	if (dvd_lin_toc_set("DVD_VCD", DVD_LIN_TOC_VCD, ent, k, total) > 0)
	{
		g_toc = 1;
		printf("DVD_VCD: %d track stop(s) from %d data tracks\n", k, n);
	}
}

int dvd_vcd_open(void)
{
	int hint = g_start_hint;
	g_start_hint = -1;   // once: a later mount (another disc) never inherits it
	struct cdrom_tochdr hdr;
	struct cdrom_tocentry e;

	if (g_open) return 0;
	memset(&g_trk, 0, sizeof(g_trk));

	char dev[32];
	if (!find_vcd_device(dev, sizeof(dev)))
	{
		printf("DVD_VCD: no readable disc in an optical drive\n");
		return -1;
	}
	int fd = open(dev, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
	{
		printf("DVD_VCD: cannot open %s\n", dev);
		return -1;
	}

	if (ioctl(fd, CDROMREADTOCHDR, &hdr) < 0)
	{
		printf("DVD_VCD: CDROMREADTOCHDR failed\n");
		close(fd);
		return -1;
	}

	// The FIRST DATA track is where the image STARTS -- not necessarily
	// where the ISO9660 filesystem AND the movie both live; see the span
	// walk below for why a following data track is included, not skipped.
	int found = 0;
	for (int t = hdr.cdth_trk0; t <= hdr.cdth_trk1; t++)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track  = t;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0)
		{
			printf("DVD_VCD: CDROMREADTOCENTRY(%d) failed\n", t);
			close(fd);
			return -1;
		}
		if (e.cdte_ctrl & CDROM_DATA_TRACK)
		{
			g_trk.num = t;
			g_trk.lba = e.cdte_addr.lba;
			found = 1;
			break;
		}
	}
	if (!found)
	{
		printf("DVD_VCD: no data track\n");
		close(fd);
		return -1;
	}

	// End of the image: NOT simply "the next track's start". Standard VCD/
	// SVCD authoring commonly splits the disc's ISO9660 filesystem into a
	// SHORT first data track and puts the actual MPEG payload in the data
	// track(s) that follow -- one continuous LBA space that a whole-disc
	// .bin rip captures as ONE flat file, with track boundaries surviving
	// only as .cue metadata this project's raw-sector reader never reads.
	// (Measured on a real burned test disc: track 1 = 1275 sectors of
	// filesystem, track 2 = the video, running to the leadout -- mounting
	// track 1 alone served ~17 seconds of directory structure as "the
	// movie" and nothing ever decoded.) So walk forward past every
	// CONSECUTIVE data track and end at the first NON-data track (a
	// trailing CD-DA track on a hybrid disc) or the leadout.
	int end_track = g_trk.num + 1;
	int have_end  = 0;
	int tstart[VCD_MAX_TRACKS], ntrk = 0;      // the span's track starts (track stops)
	tstart[ntrk++] = 0;
	for (; end_track <= hdr.cdth_trk1; end_track++)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track  = end_track;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0)
		{
			printf("DVD_VCD: CDROMREADTOCENTRY(%d) failed\n", end_track);
			close(fd);
			return -1;
		}
		if (!(e.cdte_ctrl & CDROM_DATA_TRACK)) { have_end = 1; break; }   // a CD-DA track ends the image
		if (ntrk < VCD_MAX_TRACKS) tstart[ntrk++] = e.cdte_addr.lba - g_trk.lba;
	}
	if (!have_end)
	{
		memset(&e, 0, sizeof(e));
		e.cdte_track  = CDROM_LEADOUT;
		e.cdte_format = CDROM_LBA;
		if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0)
		{
			printf("DVD_VCD: CDROMREADTOCENTRY(end) failed\n");
			close(fd);
			return -1;
		}
	}
	g_trk.len = e.cdte_addr.lba - g_trk.lba;
	if (g_trk.len <= 0)
	{
		printf("DVD_VCD: degenerate track length\n");
		close(fd);
		return -1;
	}

	// A CD-i film's start (dvd_vcd_set_start): served from there, the span's end
	// unchanged. The core sees a shorter image whose first frame is the film's.
	if (hint > g_trk.lba && hint < g_trk.lba + g_trk.len)
	{
		printf("DVD_VCD: serving from LBA %d, %d sectors in (the film's start)\n",
		       hint, hint - g_trk.lba);
		g_trk.len -= hint - g_trk.lba;
		g_trk.lba  = hint;
		ntrk = 0;   // a CD-i disc's tracks are not movies: no track stops
	}

	g_scratch = (uint8_t *)malloc((size_t)VCD_BURST_MAX * DVD_VCD_RAW);
	if (!g_scratch)
	{
		printf("DVD_VCD: out of memory\n");
		close(fd);
		return -1;
	}

	g_fd = fd;
	g_open = 1;
	g_readfail = 0;
	g_blanklog = 0;
	g_respin_off = 0;
	g_run_next = -1;
	snprintf(g_dev, sizeof(g_dev), "%s", dev);

	printf("DVD_VCD: track %d, %d sectors, %llu-byte virtual image\n",
	       g_trk.num, g_trk.len, (unsigned long long)dvd_vcd_image_size(&g_trk));
	dvd_ra_start(vcd_src_read, (uint32_t)((dvd_vcd_image_size(&g_trk) + 2047) / 2048));
	queue_toc(tstart, ntrk, g_trk.len);
	return 0;
}

int dvd_vcd_open_source(int len, dvd_vcd_frames_fn rd, void (*on_close)(void))
{
	int nstart = g_src_n;
	g_src_n = 0;         // once: the next source brings its own
	if (g_open || len <= 0 || !rd) return -1;

	g_scratch = (uint8_t *)malloc((size_t)VCD_BURST_MAX * DVD_VCD_RAW);
	if (!g_scratch) { printf("DVD_VCD: out of memory\n"); return -1; }

	memset(&g_trk, 0, sizeof(g_trk));
	g_trk.num   = 1;
	g_trk.lba   = 0;             // the source numbers its own span from 0
	g_trk.len   = len;
	g_src_rd    = rd;
	g_src_close = on_close;
	g_fd        = -1;            // no drive: dvd_vcd_close() must not close anything
	g_open      = 1;
	g_readfail  = 0;
	snprintf(g_dev, sizeof(g_dev), "image");

	printf("DVD_VCD: image source, %d sectors, %llu-byte virtual image\n",
	       g_trk.len, (unsigned long long)dvd_vcd_image_size(&g_trk));
	dvd_ra_start(vcd_src_read, (uint32_t)((dvd_vcd_image_size(&g_trk) + 2047) / 2048));
	queue_toc(g_src_start, nstart, len);
	return 0;
}

int dvd_vcd_active(void) { return g_open; }
uint64_t dvd_vcd_size(void) { return g_open ? dvd_vcd_image_size(&g_trk) : 0; }

void dvd_vcd_close(void)
{
	dvd_ra_stop();   // FIRST: the worker owns g_fd and g_scratch, freed below
	if (g_scratch) { free(g_scratch); g_scratch = 0; }
	if (g_fd >= 0) close(g_fd);
	// An image source owns files, not a drive fd: hand them back to it.
	if (g_src_close) g_src_close();
	// A table still pending is this disc's: never send it for the next one.
	if (g_toc) { dvd_lin_toc_clear(); g_toc = 0; }
	g_src_rd = 0;
	g_src_close = 0;
	memset(&g_trk, 0, sizeof(g_trk));
	g_fd = -1;
	g_open = 0;
	g_dev[0] = 0;
	g_readfail = 0;
	g_blanklog = 0;
	g_respin_off = 0;
	g_run_next = -1;
}

// ---------------------------------------------------------------- the read hook

// The read-ahead worker's source (dvd_readahead.h). While the worker runs it is
// the only caller, so g_fd / g_scratch are touched by that one thread.
static int vcd_src_read(void *buf, uint32_t lba, uint32_t cnt)
{
	if (!g_open || !buf || !cnt) return -1;

	uint8_t *out = (uint8_t *)buf;
	uint64_t size = dvd_vcd_image_size(&g_trk);
	uint64_t b0   = (uint64_t)lba * 2048;
	uint64_t b1   = b0 + (uint64_t)cnt * 2048;

	if (b0 >= size) return -1;
	// Past EOF within the last window: serve what exists and zero the tail,
	// so the core still gets a full block.
	if (b1 > size) { memset(out, 0, (size_t)(b1 - b0)); b1 = size; }

	heal_state h = { VCD_BLANK_BUDGET, 0 };   // this call's blank-frame allowance
	if (g_respin_off) g_respin_off--;
	uint64_t b = b0;
	while (b < b1)
	{
		int frame = (int)(b / DVD_VCD_RAW);
		int off   = (int)(b % DVD_VCD_RAW);
		if (frame >= g_trk.len) break;   // size already clamped this away

		int room = g_trk.len - frame;    // never cross into the next track
		uint64_t need = b1 - b + off;    // bytes still wanted, from frame start
		int frames = (int)((need + DVD_VCD_RAW - 1) / DVD_VCD_RAW);
		if (frames > room)          frames = room;
		if (frames > VCD_BURST_MAX) frames = VCD_BURST_MAX;
		if (frames < 1)             frames = 1;

		if (g_src_rd) g_src_rd(g_trk.lba + frame, frames, g_scratch);
		else
		{
			read_frames(g_trk.lba + frame, frames, g_scratch);
			heal_blank_frames(g_trk.lba + frame, frames, g_scratch, &h);
			if (frame == 0) first_frame_guard(g_scratch, &h);
		}

		size_t avail = (size_t)frames * DVD_VCD_RAW - off;
		size_t want  = (size_t)(b1 - b);
		size_t n     = avail < want ? avail : want;
		memcpy(out + (b - b0), g_scratch + off, n);
		b += n;
	}

	return (int)cnt;
}

// Main's read hook (integration steps 46/47): a copy out of the read-ahead ring
// while it runs (step 48 checked the window is there), else the drive, as before.
int dvd_vcd_read(void *buf, uint32_t lba, uint32_t cnt)
{
	if (dvd_ra_active()) return dvd_ra_read(buf, lba, cnt);
	return vcd_src_read(buf, lba, cnt);
}
