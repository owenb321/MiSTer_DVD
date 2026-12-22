// dvd_phys.cpp — see dvd_phys.h.
//
// Self-contained: opens /dev/srN read-only-nonblocking for status/probe only,
// and drives the mount through the public user_io_file_mount() entry point. The
// actual sector decryption lives in dvd_css.*; DVD-Video recognition in
// dvd_detect.*; VCD/SVCD recognition and its (decryption-free) reads in
// dvd_vcd_detect.*/dvd_vcd.*. This file adds only "when to mount / unmount /
// which of the two sources".

#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <sys/time.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <errno.h>
#include <limits.h>          // INT_MAX — CDSL_CURRENT expands to it via <linux/cdrom.h>
#include <sys/ioctl.h>
#include <linux/cdrom.h>
#include <scsi/sg.h>         // SG_IO -- the eject fallback that bypasses the cdrom layer
#include <dirent.h>
#include <stdlib.h>
#include <stdint.h>

#include "dvd_phys.h"
#include "dvd_detect.h"
#include "dvd_vcd_detect.h"
#include "dvd_cdda.h"
#include "dvd_css.h"
#include "dvd_vcd.h"
#include "dvd_vr.h"
#include "dvd_launch.h"
#include "dvd_readahead.h"
#include "../../user_io.h"   // user_io_file_mount(), is_dvd()
#include "../../spi.h"       // the drive_busy flag to the core (EXT_BUS 0x7E)

// Poll cadence: a full SCSI probe every tick would hammer the drive, so gate the
// scan to ~1 Hz. The optical drive can sit NOT_READY for a second or two while it
// spins up, so a freshly inserted disc is simply picked up on a later tick.
#define DVD_PHYS_SCAN_PERIOD_S 1

static int    mounted = 0;         // 1 while WE own slot 0 with the optical drive
static char   mounted_dev[16] = {0};  // its /dev/srN, exported by dvd_phys_device()
static char   drive_label[40] = {0};  // its OSD name, exported by dvd_phys_label()
static time_t last_scan = 0;
static time_t reset_release_at = 0; // >0 while an eject reset pulse is being held

// Slot 0 is shared with every image the user can load, and the drive is only one
// claimant. `foreign` means somebody else holds it: do not auto-mount over them,
// and do not treat their image as ours to tear down when a disc is removed.
//
// Cleared on a disc INSERTION edge, not on a timer -- putting a disc in is a
// deliberate act and the auto-mount is the only way to play one, so an insertion
// still wins. A disc merely SITTING in the drive never does.
static int    foreign = 0;
static int    prev_ready = 0;      // the drive reported a disc ready on the last scan
static int    probed_unrecognized = 0; // this disc was probed and is none of the
                                        // recognized types (DVD-Video / VCD / SVCD)
// A probe that could not READ the disc is not a verdict (dvd_cdi_probe() -> -1).
// Asked again on later scans, up to DVD_PHYS_UNREAD_RETRIES per insertion, then
// latched like any refusal so an unreadable disc is not read forever.
// ⚠ Rig, 2026-12-12: a CD-i disc that went in while the core ran was refused for
// good. udev's blkid spent ~90 s failing READ(10)s on it (ASC 0x64) and the probe's
// READ CD failed inside that window. At the backed-off scan period (up to
// DVD_PHYS_SCAN_MAX_S) 30 retries cover ~5 minutes.
#define DVD_PHYS_UNREAD_RETRIES 30
static int    unread_retries = 0;
// A drive that answers NOT READY while it holds a disc is BUSY, not empty. While we
// play from it that is not a removal: the rig's drive said so for minutes under the
// same blkid storm, and the scan tore playback down mid-film and remounted it.
// Only NO_DISC / TRAY_OPEN (or a drive that vanished) is a removal at once; NOT
// READY becomes one after DVD_PHYS_BUSY_HOLD_S, so a drive stuck busy for good
// still returns the core to idle.
#define DVD_PHYS_BUSY_HOLD_S 180
static time_t busy_since = 0;

// The disc we mounted, as its TOC says: first/last track and the leadout LBA.
// 0 = not read. A swap is a different fingerprint, never just the kernel's
// media-change flag (see the swap check in dvd_phys_tick()).
static uint64_t disc_fp = 0;
static int      swap_suspect = 0;     // flag seen, fingerprint not yet readable
static uint64_t toc_fingerprint(int fd)
{
	struct cdrom_tochdr h;
	struct cdrom_tocentry e;
	memset(&h, 0, sizeof(h));
	memset(&e, 0, sizeof(e));
	if (ioctl(fd, CDROMREADTOCHDR, &h) < 0) return 0;
	e.cdte_track  = CDROM_LEADOUT;
	e.cdte_format = CDROM_LBA;
	if (ioctl(fd, CDROMREADTOCENTRY, &e) < 0) return 0;
	return ((uint64_t)h.cdth_trk0 << 40) | ((uint64_t)h.cdth_trk1 << 32) |
	       (uint32_t)e.cdte_addr.lba | (1ull << 48);   // bit 48: never 0 when read
}

// "DRIVE BUSY": say on screen why nothing is happening. On a CD-i disc put in while
// the core runs, udev's blkid holds the drive for 60-90 s (the storm above): the film
// starts late, every scan stalls the OSD for 1-3 s, and the core's UNSUPPORTED IMAGE
// watchdog (20 s of streaming, no picture) expired on the trickle of data the drive
// still delivered. A drive this slow this soon after a disc went in is that, or
// something like it.
// The CORE draws the message: this pushes drive_busy over EXT_BUS 0x7E
// (dvd/host_flags.sv), and the core shows "DRIVE BUSY" in its HUD and holds that
// watchdog while it is up. ⚠ An InfoMessage() was tried first and did not survive
// on the rig: it drew correctly, then later OSD updates clipped it to a corner.
// ⚠ TWO slow scans, not one: a drive spinning up from idle answers one scan slowly
// (1-2 s on the rig), and that is not worth a notice. Only inside
// DVD_PHYS_INSERT_WINDOW_S of the disc arriving (a slow read mid-film is a scratch,
// and the ring absorbs it). Slow scans count only while NOTHING is mounted -- not
// ours, not the user's file (`foreign`): with a picture up, a slow scan says nothing
// about what the viewer sees. Re-sent every second until DVD_PHYS_BUSY_SHOW_S after
// the last slow scan (on the rig the backed-off scans came 12-14 s apart: 10 s period
// + a 2-3 s probe). Once mounted, the core's waits on the read-ahead ring decide
// instead (dvd_phys_tick, DVD_PHYS_RING_HOLD_S). The core lets the flag decay 12 s
// after the last refresh, so a Main that stops sending cannot leave it stuck; one
// clear is still sent at the end.
#define DVD_PHYS_BUSY_MSG_MS     1000
#define DVD_PHYS_INSERT_WINDOW_S 180
#define DVD_PHYS_BUSY_SHOW_S     (DVD_PHYS_SCAN_MAX_S + 8)   // a backed-off scan + a 3 s probe
#define DVD_PHYS_RING_HOLD_S     3   // mounted: kept up this long after the core's last real wait
#define UIO_DVD_HOSTFLAGS        0x7E   // must match dvd/host_flags.sv CMD
#define DVD_HOSTFLAG_DRIVE_BUSY  0x0001
static int    prev_present = 0;     // a disc was in the drive (ready OR busy) last scan
static time_t inserted_at = 0;      // when it went in (or the first scan saw it)
static int    slow_since_insert = 0;
static time_t busy_msg_until = 0;
static int    busy_flag_sent = 0;   // the core was last told "busy"

static void send_host_flags(uint16_t flags)
{
	spi_uio_cmd_cont(UIO_DVD_HOSTFLAGS);
	spi_w(flags);
	DisableIO();
}

static void busy_msg_pump(time_t now)
{
	if (busy_msg_until && now >= busy_msg_until) busy_msg_until = 0;
	if (!busy_msg_until)
	{
		if (busy_flag_sent) { send_host_flags(0); busy_flag_sent = 0; }
		return;
	}
	static time_t last = 0;
	if (now != last || !busy_flag_sent)   // ~1 Hz; the core holds it 12 s
	{
		last = now;
		send_host_flags(DVD_HOSTFLAG_DRIVE_BUSY);
		busy_flag_sent = 1;
	}
}

// ---------------------------------------------------------------------------
// The one teardown path: unmount, drop the CSS session, reset the core to idle
// ---------------------------------------------------------------------------
// Factored out of the disc-removal branch so the Eject BUTTON (B19, arriving
// via dvd_remote.cpp) runs byte-identical steps. Keeping it here rather than
// duplicating it in the caller is deliberate: `mounted` / `mounted_dev` /
// `reset_release_at` are this file's slot-ownership state, and issue #48 was
// exactly what happens when something else decides it owns slot 0.
static void teardown_to_idle(time_t now)
{
	user_io_file_mount("", 0);
	dvd_css_close();
	dvd_vcd_close();
	dvd_vr_close();
	mounted_dev[0] = 0;
	user_io_status_set("[0]", 1);   // OSD-reset: unload + VM reset -> idle logo
	reset_release_at = now + 1;     // release after ~1 s (see the tick top)
	mounted = 0;
}

// ---------------------------------------------------------------------------
// Scan backoff — the drive probe runs on the thread that feeds the decoder
// ---------------------------------------------------------------------------
// open_ready_drive() is BLOCKING I/O on the same thread as user_io_poll()'s SD
// block service, so however long it takes is time the core gets no data. With a
// settled drive that is microseconds and nobody notices. With an OPEN TRAY it is
// not: the kernel's sr driver answers TEST UNIT READY with a media-change unit
// attention and retries, which can run to hundreds of milliseconds -- every
// second, for as long as the tray stays open, because the state never settles.
//
// Field report that produced this: an MGL-loaded .mpg played fine, and ejecting an
// unrelated disc froze the picture for good while the OSD kept working. Main was
// alive; the core was being starved a large fraction of every second.
//
// So the probe is now self-limiting. A slow scan backs the period off (doubling,
// capped), a fast one restores it. Worst case is one hiccup per DVD_PHYS_SCAN_MAX_S
// instead of one per second, and a disc insertion is still noticed within that.
#define DVD_PHYS_SLOW_MS      50   // above this, the probe is disturbing playback
#define DVD_PHYS_SCAN_MAX_S   10   // hard cap on the backoff

static int    scan_period = DVD_PHYS_SCAN_PERIOD_S;
static int    slow_logged = 0;

static unsigned now_ms(void)
{
	struct timeval tv;
	gettimeofday(&tv, 0);
	return (unsigned)(tv.tv_sec * 1000u + tv.tv_usec / 1000u);
}

// Shares /tmp/dvd_report.log with dvd_report.cpp -- one file to ask a reporter for.
// Only decisions get a line, never the 1 Hz scan, so the log stays readable across
// a whole session. This exists because "eject froze playback" has two completely
// different causes depending on WHICH image was playing, and the console is not
// something most users can capture.
static void phys_log(const char *fmt, ...)
{
	va_list ap;
	FILE *f = fopen("/tmp/dvd_report.log", "a");
	if (!f) return;
	va_start(ap, fmt);
	vfprintf(f, fmt, ap);
	va_end(ap);
	fprintf(f, "\n");
	fclose(f);
}

// Find the first /dev/srN that currently holds a disc reported ready. Fills `out`
// (size >= 16) and returns an fd opened O_RDONLY|O_NONBLOCK, or -1. Mirrors the
// scan in dvd_css.cpp so the two agree on which drive is "the" drive.
//
// The one seam for main/tests/dvd_phys_test.cpp, which #includes this file and
// supplies its own: everything else the tick touches is an ordinary extern the
// test can stub at link time, but a real /dev/srN cannot be faked (a regular file
// opens fine and then fails CDROM_DRIVE_STATUS). Nothing else is conditional.
#ifndef DVD_PHYS_TEST
static int open_ready_drive(char *out, int out_sz, int *busy)
{
	*busy = 0;
	for (int i = 0; i < 8; i++)
	{
		char path[16];
		snprintf(path, sizeof(path), "/dev/sr%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;
		int status = ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT);
		if (status == CDS_DISC_OK)
		{
			if (out && out_sz > 0) { strncpy(out, path, out_sz - 1); out[out_sz - 1] = 0; }
			return fd;   // caller closes
		}
		if (status == CDS_DRIVE_NOT_READY) *busy = 1;
		close(fd);
	}
	return -1;
}
#endif

// ---------------------------------------------------------------------------
// Drive compatibility: the tray lock, the eject fallback, and who the drive is
// ---------------------------------------------------------------------------
// Everything below exists because the rig's drive is one drive. What it does
// not exercise, a user's drive will. See docs/physical_disc.md "Drive compatibility".

// ★ NOTHING MAY KEEP THE TRAY LOCKED WHILE THE DVD CORE OWNS THE DRIVE. Two
// things lock it, and the second is the one that matters on MiSTer:
//
//  1. The kernel. Any open of /dev/srN WITHOUT O_NONBLOCK (libdvdcss, the raw
//     fallback, the VCD source) sends PREVENT MEDIUM REMOVAL while the drive's
//     CDO_LOCK option is set, which register_cdrom() takes from dev.cdrom.lock
//     (default 1), and drops it only when the LAST handle closes.
//  2. udev. MiSTer's stock 60-cdrom_id.rules runs `cdrom_id --lock-media` on
//     EVERY media change. That clears CDO_LOCK (so 1 never fires once udev has
//     seen the drive) and then locks the tray itself with CDROM_LOCKDOOR(1),
//     "to enable eject request events": a locked drive turns a button press
//     into an eject REQUEST, and the same rule answers it with
//     `cdrom_id --eject-media`. That works only on a drive that REPORTS eject
//     requests (GET EVENT STATUS NOTIFICATION; /sys/block/srN/events lists
//     eject_request). A drive or USB bridge that does not has a DEAD BUTTON for
//     as long as a disc is in it.
//
// MEASURED on the second rig (LG GUD1N behind an Initio INIC-1618L, 2026-10-14):
// after insertion the drive reports Lock State = 1 (MODE SENSE page 2A); with
// udev's eject-request handling paused, the v0.9.1 Main played a disc and the
// button did nothing. The first rig's button "worked" only because udev answered
// its eject requests -- not, as first written here, because its drive ignores
// PREVENT.
//
// So: clear CDO_LOCK (for 1, and for a system without udev) and send
// CDROM_LOCKDOOR(0) on EVERY ready scan. Every scan, not once per insertion: udev
// locks on its own schedule after a media change and would otherwise win the
// race with the insertion edge. MEASURED cost on that drive, mid-playback: 1.3 ms
// median, 13 ms max over 20 (the scan is already skipped while a read is in
// flight). An unlocked drive's button ejects mechanically, whether or not it can
// report a request, and a disc vanishing mid-read is the handled, HW-tested
// teardown path below.
// ⚠ Per drive, never the global sysctl: that is copied into a drive only at
// registration, and udev clears the per-drive flag anyway.
static void drive_never_lock(int fd)
{
	ioctl(fd, CDROM_CLEAR_OPTIONS, CDO_LOCK);
	ioctl(fd, CDROM_LOCKDOOR, 0);
}

static void sysfs_str(const char *path, char *out, int out_sz)
{
	out[0] = 0;
	FILE *f = fopen(path, "r");
	if (!f) { snprintf(out, out_sz, "?"); return; }
	if (!fgets(out, out_sz, f)) out[0] = 0;
	fclose(f);
	int n = (int)strlen(out);
	while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == ' ')) out[--n] = 0;
	if (!out[0]) snprintf(out, out_sz, "?");
}

// One line per insertion naming the drive, its USB bridge and what the kernel
// believes it can do. "The tray will not open" has causes that depend entirely on
// the hardware, and a reporter can rarely say what is inside their enclosure --
// so the log says it for them. USB speed is included because an old
// USB 1.1 (12 Mb/s) IDE adapter is slower than a DVD's own data rate.
static void log_drive_identity(int fd, const char *dev)
{
	const char *name = strrchr(dev, '/');
	name = name ? name + 1 : dev;

	char p[PATH_MAX + 32], vendor[32], model[48], rev[16];
	snprintf(p, sizeof(p), "/sys/block/%s/device/vendor", name); sysfs_str(p, vendor, sizeof(vendor));
	snprintf(p, sizeof(p), "/sys/block/%s/device/model", name);  sysfs_str(p, model, sizeof(model));
	snprintf(p, sizeof(p), "/sys/block/%s/device/rev", name);    sysfs_str(p, rev, sizeof(rev));

	// The USB device is the first ancestor of the SCSI device with an idVendor.
	char usb[160] = "not USB";
	char link[PATH_MAX], real[PATH_MAX];
	snprintf(link, sizeof(link), "/sys/block/%s/device", name);
	if (realpath(link, real))
	{
		char *slash;
		while ((slash = strrchr(real, '/')) && slash != real)
		{
			*slash = 0;
			char vid[16], pid[16], prod[64], speed[16];
			snprintf(p, sizeof(p), "%s/idVendor", real);
			sysfs_str(p, vid, sizeof(vid));
			if (!strcmp(vid, "?")) continue;
			snprintf(p, sizeof(p), "%s/idProduct", real); sysfs_str(p, pid, sizeof(pid));
			snprintf(p, sizeof(p), "%s/product", real);   sysfs_str(p, prod, sizeof(prod));
			snprintf(p, sizeof(p), "%s/speed", real);     sysfs_str(p, speed, sizeof(speed));
			snprintf(usb, sizeof(usb), "USB %s:%s \"%s\" at %s Mb/s", vid, pid, prod, speed);
			break;
		}
	}

	int cap = ioctl(fd, CDROM_GET_CAPABILITY, 0);
	if (cap < 0)
		phys_log("DVD_PHYS: drive %s: %s %s rev %s, %s, capabilities unknown (errno %d)",
		         dev, vendor, model, rev, usb, errno);
	else
		phys_log("DVD_PHYS: drive %s: %s %s rev %s, %s, can open tray %d, can lock %d",
		         dev, vendor, model, rev, usb,
		         !!(cap & CDC_OPEN_TRAY), !!(cap & CDC_LOCK));
}

// CDROMEJECT refuses with EBUSY while any other handle is open. Name them: a
// leaked handle of our own and another program on the machine need different
// fixes, and only the pid list tells them apart. `own_fd` is the eject's own
// handle, which is open while this runs and must not be reported as a holder --
// otherwise every EBUSY would read "that is US" and send someone after a leak
// that does not exist.
static void log_drive_holders(const char *dev, int own_fd)
{
	char want[PATH_MAX];
	if (!realpath(dev, want)) return;
	DIR *d = opendir("/proc");
	if (!d) return;
	int found = 0;
	struct dirent *e;
	while ((e = readdir(d)))
	{
		if (e->d_name[0] < '0' || e->d_name[0] > '9') continue;
		int is_us = atoi(e->d_name) == (int)getpid();
		char fdir[300];
		snprintf(fdir, sizeof(fdir), "/proc/%s/fd", e->d_name);
		DIR *fds = opendir(fdir);
		if (!fds) continue;
		int n = 0;
		struct dirent *f;
		while ((f = readdir(fds)))
		{
			char lnk[600], tgt[PATH_MAX];
			snprintf(lnk, sizeof(lnk), "%s/%s", fdir, f->d_name);
			ssize_t k = readlink(lnk, tgt, sizeof(tgt) - 1);
			if (k <= 0) continue;
			tgt[k] = 0;
			if (strcmp(tgt, want)) continue;
			if (is_us && atoi(f->d_name) == own_fd) continue;
			n++;
		}
		closedir(fds);
		if (!n) continue;
		char comm[64], cp[300];
		snprintf(cp, sizeof(cp), "/proc/%s/comm", e->d_name);
		sysfs_str(cp, comm, sizeof(comm));
		phys_log("DVD_PHYS: eject: %s is held open by pid %s (%s), %d handle(s)%s",
		         dev, e->d_name, comm, n, is_us ? " -- that is US" : "");
		found = 1;
	}
	closedir(d);
	if (!found) phys_log("DVD_PHYS: eject: no process holds %s open", dev);
}

// One 6-byte, no-data SCSI command through SG_IO. Returns 0 on GOOD status, else
// fills `why` with the errno or the sense key/ASC/ASCQ.
static int sg_cmd6(int fd, unsigned char op, unsigned char b4, char *why, int why_sz)
{
	unsigned char cdb[6] = { op, 0, 0, 0, b4, 0 };
	unsigned char sense[32];
	sg_io_hdr_t io;
	memset(&io, 0, sizeof(io));
	memset(sense, 0, sizeof(sense));
	io.interface_id    = 'S';
	io.cmd_len         = sizeof(cdb);
	io.cmdp            = cdb;
	io.dxfer_direction = SG_DXFER_NONE;
	io.sbp             = sense;
	io.mx_sb_len       = sizeof(sense);
	io.timeout         = 10000;     // ms; a tray or slot motor can take seconds
	if (ioctl(fd, SG_IO, &io) < 0)
	{
		snprintf(why, why_sz, "errno %d", errno);
		return -1;
	}
	if ((io.info & SG_INFO_OK_MASK) == SG_INFO_OK) return 0;
	if (io.sb_len_wr >= 14)
		snprintf(why, why_sz, "sense %X/%02X/%02X", sense[2] & 0x0F, sense[12], sense[13]);
	else
		snprintf(why, why_sz, "status 0x%x host 0x%x driver 0x%x",
		         io.status, io.host_status, io.driver_status);
	return -1;
}

// ★ THE EJECT FALLBACK. CDROMEJECT is refused by the kernel BEFORE the drive is
// asked, in three cases that say nothing about whether the drive can eject:
//   ENOSYS  the drive's capabilities page claims it cannot (slot-loaders and
//           some bridges report the loading mechanism inconsistently)
//   EBUSY   any other handle is open (a leak, or another program)
//   EIO &c. the bridge rejected the ALLOW MEDIUM REMOVAL the kernel sends first
// So when it fails, ask the drive directly, the way util-linux eject(1) does when
// its own CDROMEJECT fails: ALLOW MEDIUM REMOVAL, START, then START STOP UNIT
// with LoEj. The first two are allowed to fail -- only the last one decides.
static int eject_scsi(int fd, const char *dev)
{
	char why[64];
	if (sg_cmd6(fd, 0x1E, 0x00, why, sizeof(why)))     // PREVENT ALLOW: allow
		phys_log("DVD_PHYS: eject: ALLOW MEDIUM REMOVAL failed on %s (%s), continuing", dev, why);
	if (sg_cmd6(fd, 0x1B, 0x01, why, sizeof(why)))     // START STOP UNIT: start
		phys_log("DVD_PHYS: eject: START UNIT failed on %s (%s), continuing", dev, why);
	if (sg_cmd6(fd, 0x1B, 0x02, why, sizeof(why)))     // START STOP UNIT: LoEj
	{
		phys_log("DVD_PHYS: eject: the drive refused the eject command too on %s (%s)", dev, why);
		return -1;
	}
	phys_log("DVD_PHYS: eject: tray opened on %s (direct SCSI eject)", dev);
	return 0;
}

void dvd_phys_note_mount(const char *path, unsigned char index)
{
	if (!path || index != 0) return;   // the drive only ever binds slot 0

	if (!path[0])
	{
		// An unmount. If it is ours, dvd_phys_tick() is the one doing it and has
		// already cleared `mounted`; if it is somebody else's, the slot is simply
		// free again and the next insertion may claim it.
		foreign = 0;
		return;
	}

	if (!strcmp(path, DVD_PHYS_SENTINEL))     { foreign = 0; return; }   // that is us
	if (!strcmp(path, DVD_PHYS_VCD_SENTINEL)) { foreign = 0; return; }   // that is us too
	if (!strcmp(path, DVD_PHYS_VR_SENTINEL))  { foreign = 0; return; }   // and a DVD-VR recorder disc

	// A real file went into the slot. Whatever we thought we owned, we do not own
	// it any more -- user_io_file_mount() has already called dvd_css_close() on
	// our source. Forgetting `mounted` here is what stops a later eject from
	// unmounting the user's file and resetting the core out from under it.
	if (mounted) phys_log("DVD_PHYS: slot taken by %s -- releasing the drive", path);
	mounted = 0;
	mounted_dev[0] = 0;
	foreign = 1;
}

void dvd_phys_tick(void)
{
	if (!is_dvd()) return;

	time_t now = time(NULL);
	// Once a disc is MOUNTED, the message follows the core's own waits on the drive,
	// not the scans. The core waiting >= 1 s on the read-ahead ring, inside the
	// insert window, raises or holds it, and it clears DVD_PHYS_RING_HOLD_S after
	// the last such wait. A slow scan while mounted does not raise it (below).
	// ⚠ HW 2026-12-19 (PAL RGB, a CD-i CD-R cold-started a minute after it went in):
	// the scans stayed slow (3.7 s) after the mount, two of them raised the message,
	// and it sat over the playing warning card and the film for ~20 s at 25 fps with
	// 0 lates, while the ring's waits were all 100-260 ms. Meanwhile the black start
	// BEFORE the card, where the core waited 1.0-3.1 s at a time, showed nothing.
	// ⚠ And the earlier HW round (2026-12-13): the scan is skipped while the ring
	// reads, so through the blkid storm only the ring can say the core is still
	// waiting (21 waits of 0.5-7.4 s; the message lapsed at 27-53 s).
	// Accepted: a cold start whose spin-up stalls the core >= 1 s shows DRIVE BUSY
	// for that wait + DVD_PHYS_RING_HOLD_S, on a screen that is black anyway.
	if (mounted)
	{
		if (dvd_ra_wait_ms() >= DVD_PHYS_BUSY_MSG_MS && now - inserted_at < DVD_PHYS_INSERT_WINDOW_S)
		{
			if (!busy_msg_until)
				phys_log("DVD_PHYS: the core has waited %ld ms on the drive %lds after the disc "
				         "went in -- showing DRIVE BUSY", dvd_ra_wait_ms(), (long)(now - inserted_at));
			busy_msg_until = now + DVD_PHYS_RING_HOLD_S;
		}
		else if (busy_msg_until > now + DVD_PHYS_RING_HOLD_S)
			busy_msg_until = now + DVD_PHYS_RING_HOLD_S;   // raised before the mount: let it go
	}
	busy_msg_pump(now);

	// Release the eject reset pulse once it has been held briefly, so the idle screen
	// (bouncing logo + OSD file picker) runs instead of the core sitting in reset.
	if (reset_release_at && now >= reset_release_at)
	{
		user_io_status_set("[0]", 0);
		reset_release_at = 0;
	}

	// Only watching for an INSERTION while somebody else owns the slot, so there
	// is nothing to be quick about; a disc going in is noticed a few seconds later
	// and nothing else changes.
	int period = foreign ? 5 : scan_period;
	if (period < scan_period) period = scan_period;
	if (now - last_scan < period) return;

	// ⚠ While the read-ahead's worker is inside a read of the disc WE mounted, do
	// not probe the drive. It serialises commands, so the probe would queue behind
	// that read -- a dual-layer refocus, a scratch retry -- and block this thread,
	// which is the one that serves the core out of the read-ahead ring: the stall
	// the ring exists to absorb would come straight back through here. Skipping
	// loses nothing: a read in flight means the disc is there, and an opened tray
	// makes reads fail at once (the worker pauses between failures), so a later
	// scan finds the drive idle and notices the eject.
	// ⚠ And a skipped probe must NOT spend its scan slot (last_scan is set only
	// below): it retries on the very next poll pass, so it lands in the first gap
	// the worker leaves between failed reads. Spending the slot made the drive's
	// own eject button take ~8 s to notice while the ring played on.
	if (mounted && dvd_ra_source_busy()) return;
	last_scan = now;

	unsigned t0 = now_ms();
	char dev[16] = {0};
	int busy = 0;
	int fd = open_ready_drive(dev, sizeof(dev), &busy);
	unsigned took = now_ms() - t0;

	int present = fd >= 0 || busy;
	if (present && !prev_present) { inserted_at = now; slow_since_insert = 0; }
	prev_present = present;
	if (present && !mounted && !foreign && took >= DVD_PHYS_BUSY_MSG_MS &&
	    now - inserted_at < DVD_PHYS_INSERT_WINDOW_S && ++slow_since_insert >= 2)
	{
		if (!busy_msg_until)
			phys_log("DVD_PHYS: drive still busy %lds after the disc went in (scan %u ms) -- "
			         "showing DRIVE BUSY", (long)(now - inserted_at), took);
		busy_msg_until = now + DVD_PHYS_BUSY_SHOW_S;
	}

	if (took >= DVD_PHYS_SLOW_MS)
	{
		int was = scan_period;
		scan_period *= 2;
		if (scan_period > DVD_PHYS_SCAN_MAX_S) scan_period = DVD_PHYS_SCAN_MAX_S;
		if (!slow_logged || scan_period != was)
		{
			slow_logged = 1;
			phys_log("DVD_PHYS: drive probe took %u ms (blocking the poll loop) -- "
			         "backing the scan off to %ds", took, scan_period);
		}
	}
	else if (scan_period != DVD_PHYS_SCAN_PERIOD_S)
	{
		scan_period = DVD_PHYS_SCAN_PERIOD_S;
		slow_logged = 0;
		phys_log("DVD_PHYS: drive probe is fast again (%u ms) -- back to %ds",
		         took, scan_period);
	}

	// NOT READY: a disc is in, the drive is busy. Nothing changes -- prev_ready
	// included, or the end of the busy spell would look like a fresh insertion
	// (and re-arm the probe latches it just set). With nothing of ours mounted,
	// that is all; with a disc WE are playing, hold rather than tear down (see
	// busy_since).
	if (fd < 0 && busy && !mounted) return;
	if (fd < 0 && busy)
	{
		if (!busy_since)
		{
			busy_since = now;
			phys_log("DVD_PHYS: drive busy (not ready) while playing -- holding, "
			         "not a removal (up to %ds)", DVD_PHYS_BUSY_HOLD_S);
		}
		if (now - busy_since < DVD_PHYS_BUSY_HOLD_S) return;
		phys_log("DVD_PHYS: drive not ready for %ds -- treating the disc as removed",
		         DVD_PHYS_BUSY_HOLD_S);
	}
	if (fd >= 0 && busy_since)
	{
		phys_log("DVD_PHYS: drive ready again after %lds", (long)(now - busy_since));
		busy_since = 0;
	}

	if (fd < 0)
	{
		busy_since = 0;
		int was_ready = prev_ready;
		prev_ready = 0;

		// No ready disc. If WE still own the slot, the disc was ejected/removed:
		// tear it down and soft-reset the core back to the idle logo so a gone
		// disc doesn't leave a frozen last frame.
		//
		// ⚠ Only if we still own it. `mounted` used to mean "we mounted a disc at
		// some point", so ejecting a disc nobody was watching unmounted whatever
		// the user had loaded since -- freezing playback (the file handle is gone)
		// and resetting the core. dvd_phys_note_mount() now clears `mounted` the
		// moment another image takes the slot.
		if (!mounted)
		{
			// Nothing of ours to tear down. Say so once per removal: if playback
			// froze at this moment anyway, this line proves it was not us.
			if (was_ready)
				phys_log("DVD_PHYS: disc removed, but the drive does not own slot 0 "
				         "(foreign=%d) -- leaving playback alone", foreign);
			return;
		}

		phys_log("DVD_PHYS: disc removed while playing it -- unmount + reset to idle");
		teardown_to_idle(now);
		return;
	}

	// ★ Never leave the tray locked -- see drive_never_lock(). On EVERY ready
	// scan: it must land before the mount below opens the drive, and udev
	// re-locks after each media change on its own schedule.
	drive_never_lock(fd);

	// ★ A disc SWAPPED under a disc we play is a removal too, even when no scan saw
	// the tray open. HW-found 2026-12-12 (CD-i film -> audio CD): the scan skips
	// the drive while the read-ahead worker is mid-read (above), and a NOT READY
	// spin-up is now held rather than torn down (busy_since), so a quick swap can
	// leave every scan seeing "disc OK" -- and the ring (~3.5 min of a 1x CD) keeps
	// feeding the old film with sectors read off the NEW disc.
	// ⚠ The kernel's CDROM_MEDIA_CHANGED flag is only the HINT. Trusted alone it
	// tore an audio CD down every scan (rig, 2026-12-12: set again after each mount
	// although nothing moved) -- a teardown/remount loop. So a set flag makes us
	// compare the disc's TOC fingerprint with the one taken at its insertion, and
	// only a DIFFERENT disc is a removal. A fingerprint that cannot be read (a busy
	// drive) keeps the suspicion for the next scan instead of deciding.
	if (mounted && prev_ready &&
	    (swap_suspect || ioctl(fd, CDROM_MEDIA_CHANGED, CDSL_CURRENT) > 0))
	{
		uint64_t fp = toc_fingerprint(fd);
		swap_suspect = !fp;
		if (fp && disc_fp && fp != disc_fp)
		{
			phys_log("DVD_PHYS: the disc was changed while playing it (TOC differs; the "
			         "open tray was not seen) -- unmount + reset to idle");
			close(fd);
			busy_since = 0;
			prev_ready = 0;            // the next scan is this new disc's insertion edge
			teardown_to_idle(now);
			return;
		}
		if (fp && !disc_fp) disc_fp = fp;   // the insertion's read failed: adopt this one
	}

	// An insertion edge clears the "somebody else has the slot" latch: putting a
	// disc in is a deliberate act, and the auto-mount is the only way to play one.
	// A disc that was ALREADY sitting in the drive does not get to take the slot
	// back from an image the user asked for. Drive READINESS is the edge, not the
	// verdict, so this costs one ioctl and reads nothing off the disc.
	if (!prev_ready)
	{
		foreign = 0; probed_unrecognized = 0; unread_retries = 0;
		log_drive_identity(fd, dev);
		// This insertion IS the change the kernel flagged: consume it, and record
		// which disc this is (0 = unreadable now; adopted on a later scan).
		ioctl(fd, CDROM_MEDIA_CHANGED, CDSL_CURRENT);
		disc_fp = toc_fingerprint(fd);
		swap_suspect = 0;
	}
	prev_ready = 1;

	// ⚠ Every reason not to mount is checked BEFORE dvd_video_probe(), which is
	// the first thing here that actually reads the disc. "Do no disc operations
	// when we were launched to play a file" has to mean no reads, not just no
	// mount -- otherwise a spinning drive is probed once a second for the whole
	// session, and on an encrypted disc the mount that follows costs minutes of
	// key extraction the user never asked for.
	//   mounted  - already playing this disc
	//   ui_busy  - an MGL launch is pending; its own <file> lands `delay` seconds
	//              from now and would replace whatever we mounted anyway.
	//              Deferring costs nothing: if no file arrives, the launch settles
	//              and the next scan mounts the disc a second later.
	//   foreign  - an image the user chose is in the slot
	//   probed_unrecognized - an audio CD or data disc; the verdict cannot change
	//              without an eject, so probe it once per insertion, not once a
	//              second for as long as it sits there
	if (mounted || dvd_launch_ui_busy() || foreign || probed_unrecognized)
	{
		close(fd);
		return;
	}

	// DVD-Video first, then DVD-VR, VCD/SVCD, CD-i Digital Video, and an audio CD
	// last. The first three are cheap READ(10)s of the filesystem and a disc is at
	// most one of them; the CD-i probe reads its label with READ CD and, only on a
	// CD-i disc, samples the disc for MPEG (3 seeks). DVD-VR comes after DVD-Video
	// on purpose: a disc carrying both trees plays its VIDEO_TS, with its menus
	// (dvd_vr_probe() also refuses a disc that has VIDEO_TS, so the order is belt
	// and braces).
	// ⚠ The audio-CD probe goes LAST on purpose, for two reasons. It answers "the
	// first track is not a DATA track", which an ENHANCED CD (a data track plus
	// audio tracks) also satisfies -- so probing it before the VCD walk would claim
	// a Video CD that happens to carry bonus audio tracks. And it is the expensive
	// one: CDROMREADTOCENTRY can block for seconds while the drive spins up, which
	// is why it stays behind the once-per-insertion latch with the others.
	int is_dvd_video = dvd_video_probe(fd);
	int is_dvd_vr = !is_dvd_video && dvd_vr_probe(fd);
	int is_vcd = !is_dvd_video && !is_dvd_vr && dvd_vcd_probe(fd);
	// CD-i Digital Video (issue #205): a CD-i disc label plus MPEG on the disc. It
	// plays through the VCD source (the .cue route has done so since issue #188),
	// so it IS a VCD from here on; is_cdi only names it in the log and the OSD.
	char cdi_label[sizeof(drive_label)];
	// -1 = could not read the disc (a busy drive), which is not a "no".
	int cdi_start = -1;
	const char *cdi_why = "";
	int cdi = (!is_dvd_video && !is_dvd_vr && !is_vcd) ?
	          dvd_cdi_probe(fd, cdi_label, sizeof(cdi_label), &cdi_start, &cdi_why) : 0;
	int is_cdi = cdi > 0;
	if (is_cdi) is_vcd = 1;
	int is_audio_cd = !is_dvd_video && !is_dvd_vr && !is_vcd && cd_audio_probe(fd);
	// The OSD load row's name for this disc (dvd_mountname.h), read while the probe
	// fd is still open: one more READ(10) of the sector dvd_video_probe() just read,
	// once per insertion. An audio CD has no ISO9660 volume, so it is never asked,
	// and neither is a DVD-VR disc: it is UDF-only, so sector 16 is not a PVD.
	// A CD-i disc was named by its own probe, from a READ CD of the disc label: a
	// READ(10) there is what a drive may refuse on a CD-i disc.
	if (is_cdi)
		snprintf(drive_label, sizeof(drive_label), "%s", cdi_label[0] ? cdi_label : "Video CD in drive");
	else if (!(is_dvd_video || is_vcd) || !dvd_volume_label(fd, drive_label, sizeof(drive_label)))
		snprintf(drive_label, sizeof(drive_label), "%s",
		         is_dvd_video ? "DVD in drive" : is_dvd_vr ? "DVD-VR disc in drive" :
		         is_vcd ? "Video CD in drive" : "Audio CD in drive");
	close(fd);
	if (!is_dvd_video && !is_dvd_vr && !is_vcd && !is_audio_cd && cdi < 0 &&
	    unread_retries < DVD_PHYS_UNREAD_RETRIES)
	{
		// Could not read it yet: no verdict, no latch -- the next scan asks again.
		if (!unread_retries++)
			phys_log("DVD_PHYS: disc on %s could not be read yet (drive busy?) -- "
			         "will retry", dev);
		return;
	}
	if (!is_dvd_video && !is_dvd_vr && !is_vcd && !is_audio_cd)
	{
		// Say so once per insertion. Without this, "I put a disc in and nothing
		// happened" has no record at all, and the two explanations -- we rejected
		// it, or we never saw it -- look identical from the outside.
		probed_unrecognized = 1;
		if (cdi < 0)
			phys_log("DVD_PHYS: disc on %s could not be read after %d tries -- not mounting",
			         dev, unread_retries + 1);
		else
			phys_log("DVD_PHYS: disc on %s is not DVD-Video, DVD-VR, VCD/SVCD, CD-i Digital Video "
			         "or an audio CD -- not mounting", dev);
		return;
	}

	// ⚠ An audio CD mounts through the DVD-VIDEO sentinel, not one of its own:
	// dvd_css_open() tries the CD source first and routes the six source calls to
	// it (see the two-source note in dvd_css.cpp). So DVD_PHYS_SENTINEL means "the
	// CSS / CD-DA door", and which of the two is behind it depends on what is in
	// the drive.
	const char *sentinel = is_dvd_vr ? DVD_PHYS_VR_SENTINEL : is_vcd ? DVD_PHYS_VCD_SENTINEL : DVD_PHYS_SENTINEL;
	phys_log("DVD_PHYS: %s on %s -- mounting",
	         is_dvd_video ? "DVD-Video" : is_dvd_vr ? "DVD-VR recorder disc" :
	         is_cdi ? "CD-i Digital Video" : is_vcd ? "VCD/SVCD" : "audio CD", dev);
	// The sentinel routes user_io_file_mount() to the matching drive-backed
	// source (SD_TYPE_DVDCSS / SD_TYPE_VCD / SD_TYPE_DVDVR in user_io.cpp).
	// dvd_css_open()/dvd_vcd_open()/dvd_vr_open_drive() inside it re-scan for the drive; a CSS failure (no
	// libdvdcss on an encrypted disc) surfaces the on-screen install prompt --
	// VCD/SVCD, CD-DA and DVD-VR have no such handshake to fail (a CPRM-scrambled
	// VR recording is left out of the map, dvd_vr.h).
	// ⚠ The device is recorded BEFORE the mount, not after. user_io_file_mount()
	// runs the mount hooks (dvd_report, dvd_sstate) INSIDE itself, and they ask
	// dvd_phys_device() which drive to read. Set afterwards, every hook saw no
	// device (HW-found 2026-09-26 on the shelved save-state branch: a physical disc
	// could never be saved). Cleared again if the mount fails.
	// A CD-i film is served from its own first sector, past the player program
	// (dvd_cdi_probe(); ~18 s of black on HFRO otherwise). Every VCD mount sets
	// the hint, so it is never left over from an earlier disc.
	if (is_vcd)
	{
		dvd_vcd_set_start(is_cdi ? cdi_start : -1);
		if (is_cdi && cdi_why[0])
			phys_log("DVD_PHYS: CD-i film start not found (%s) -- playing from the disc's "
			         "first sector", cdi_why);
		else if (is_cdi)
			phys_log("DVD_PHYS: CD-i film starts at sector %d -- skipping the player program",
			         cdi_start);
	}
	snprintf(mounted_dev, sizeof(mounted_dev), "%s", dev);
	if (user_io_file_mount(sentinel, 0))
	{
		mounted = 1;
		// The track table goes AFTER the mount: the core clears any previous
		// table on img_mounted, so an upload sent before this would be thrown
		// away. Harmless on a DVD -- it no-ops unless the CD source is open.
		dvd_cdda_toc_upload();
	}
	else mounted_dev[0] = 0;
}

const char *dvd_phys_label(void)
{
	return drive_label;
}

const char *dvd_phys_device(void)
{
	return mounted_dev[0] ? mounted_dev : 0;
}

// ---------------------------------------------------------------------------
// dvd_phys_eject() -- the Eject button's action (see dvd_phys.h)
// ---------------------------------------------------------------------------
int dvd_phys_eject(void)
{
	time_t now = time(NULL);
	int  had_disc = mounted;
	char dev[sizeof(mounted_dev)];

	// Remember which /dev/srN it was: the teardown clears mounted_dev.
	dev[0] = 0;
	if (mounted && mounted_dev[0]) strncpy(dev, mounted_dev, sizeof(dev) - 1);
	dev[sizeof(dev) - 1] = 0;

	// ⚠⚠ TEARDOWN FIRST, THEN THE TRAY. The first build did the opposite and
	// the tray never opened: at that point the mounted file and the libdvdcss
	// session still hold /dev/srN OPEN, so the kernel refuses to eject a busy
	// device. user_io_file_mount("") + dvd_css_close() are what release it.
	phys_log("DVD_PHYS: eject button -- unmount + reset to idle%s",
	         had_disc ? " (optical disc)" : " (image)");
	teardown_to_idle(now);

	// ⚠⚠ AND STOP THE AUTO-MOUNT TAKING THE SAME DISC STRAIGHT BACK. The scan
	// runs at ~1 Hz and the disc is still sitting in the drive for at least as
	// long as the tray takes to open -- and forever if there is no tray motor,
	// or if the eject is refused. The field report was exactly this: "eject
	// does not eject the disc, instead it reloads it... we see the key cracking
	// message again and the disc starts over".
	//
	// `foreign` is the existing mechanism for "do not auto-mount", and its
	// clear condition is already the right one: a disc INSERTION EDGE. So if
	// the tray opens and a disc is put back, readiness goes 0 -> 1, the edge
	// clears this, and auto-mount resumes. If the tray never opens, readiness
	// never drops and the disc stays un-mounted until the user does something
	// deliberate. No new state, and no timer to tune.
	foreign = 1;
	probed_unrecognized = 0;
	// (prev_ready is deliberately NOT forced: the last scan already saw the
	// disc ready, so the next one cannot read an insertion edge anyway, and
	// forcing it would only delay a genuine re-insertion.)

	// Now the tray, with the device released. Advisory: a failure just means it
	// stays shut, which is the same outcome as a machine with no drive -- but
	// log the errno, because "the tray did not open" has several causes and
	// only this line tells them apart.
	if (dev[0])
	{
		int fd = open(dev, O_RDONLY | O_NONBLOCK);
		if (fd < 0)
		{
			phys_log("DVD_PHYS: eject: cannot open %s (errno %d)", dev, errno);
		}
		else
		{
			ioctl(fd, CDROM_LOCKDOOR, 0);            // a playing disc may be locked
			if (ioctl(fd, CDROMEJECT, 0) < 0)
			{
				// Not the end: the kernel refuses for reasons the drive never
				// hears about. See eject_scsi().
				int e = errno;
				phys_log("DVD_PHYS: eject: CDROMEJECT refused on %s (errno %d) -- "
				         "asking the drive directly", dev, e);
				if (e == EBUSY) log_drive_holders(dev, fd);
				eject_scsi(fd, dev);
			}
			else
				phys_log("DVD_PHYS: eject: tray opened on %s", dev);
			close(fd);
		}
	}

	return had_disc;
}
