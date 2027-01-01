// dvd_css.cpp — see dvd_css.h.
//
// libdvdcss is dlopen'd at runtime (never linked). The only libdvdcss surface we
// use is its published API, declared here so the build needs no libdvdcss headers.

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
#include <dlfcn.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <dirent.h>
#include <scsi/sg.h>
#include <linux/cdrom.h>
#include <linux/fs.h>

#include "dvd_css.h"
#include "dvd_cdda.h"
#include "dvd_lin_toc.h"
#include "dvd_detect.h"
#include "dvd_launch.h"
#include "dvd_readahead.h"
#include "../../menu.h"      // ProgressMessage() — on-screen feedback during key crack
#include "../../file_io.h"   // getFullPath() — resolve MiSTer's storage-relative mount path

// Status logging: to stdout and to /tmp/dvdcss.log (the latter so the reason for
// a failed mount is visible over SSH, where the core's stdout is not).
#define CSS_LOG_PATH "/tmp/dvdcss.log"
static void css_log(const char *fmt, ...)
{
	char buf[256];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	printf("CSS: %s\n", buf);
	FILE *f = fopen(CSS_LOG_PATH, "a");
	if (f) { fprintf(f, "%s\n", buf); fclose(f); }
}

// --- libdvdcss API (from dvdcss.h; reproduced so we need no external headers) ---
typedef struct dvdcss_s *dvdcss_t;
#define DVDCSS_NOFLAGS       0
#define DVDCSS_READ_DECRYPT (1 << 0)
#define DVDCSS_SEEK_MPEG    (1 << 0)
#define DVDCSS_SEEK_KEY     (1 << 1)

typedef dvdcss_t(*fn_open_t)(const char *);
typedef int (*fn_close_t)(dvdcss_t);
typedef int (*fn_seek_t)(dvdcss_t, int, int);
typedef int (*fn_read_t)(dvdcss_t, void *, int, int);
typedef char *(*fn_error_t)(dvdcss_t);
typedef int (*fn_scram_t)(dvdcss_t);

static void *css_lib = NULL;
static fn_open_t  p_open  = NULL;
static fn_close_t p_close = NULL;
static fn_seek_t  p_seek  = NULL;
static fn_read_t  p_read  = NULL;
static fn_error_t p_error = NULL;
static fn_scram_t p_scram = NULL;   // dvdcss_is_scrambled (optional; absent on old libs)

static dvdcss_t css = NULL;
static uint64_t css_size = 0;   // bytes
static int css_pos = -1;        // last block position, to avoid redundant seeks
static int cur_key = -1;        // key block (g_vobs[].key) whose title key is selected
static int key_ok = 0;          // ...and that key was actually obtained (see dvd_css_read)
static int raw_fd = -1;         // raw drive fd when libdvdcss is absent, or a plain .iso (no decrypt)
static int region_set = 1;      // 0 if the drive has no CSS region set (keys will crack)
static time_t warn_until = 0;   // deadline for re-asserting the "install libdvdcss" popup

// Candidate locations for the user-supplied library. The install script drops it
// at the first path; the sonames cover a lib already on the default search path.
static const char *css_lib_names[] =
{
	"/media/fat/dvdcss/libdvdcss.so.2",
	"/media/fat/linux/libdvdcss.so.2",
	"libdvdcss.so.2",
	"libdvdcss.so",
	NULL
};

static int load_library(void)
{
	if (css_lib) return 1;

	for (int i = 0; css_lib_names[i]; i++)
	{
		css_lib = dlopen(css_lib_names[i], RTLD_NOW | RTLD_LOCAL);
		if (css_lib) break;
	}
	if (!css_lib)
	{
		css_log("libdvdcss not found — run Scripts/install_dvdcss to play encrypted discs");
		return 0;
	}

	p_open  = (fn_open_t)  dlsym(css_lib, "dvdcss_open");
	p_close = (fn_close_t) dlsym(css_lib, "dvdcss_close");
	p_seek  = (fn_seek_t)  dlsym(css_lib, "dvdcss_seek");
	p_read  = (fn_read_t)  dlsym(css_lib, "dvdcss_read");
	p_error = (fn_error_t) dlsym(css_lib, "dvdcss_error");
	p_scram = (fn_scram_t) dlsym(css_lib, "dvdcss_is_scrambled");

	if (!p_open || !p_close || !p_seek || !p_read)
	{
		css_log("libdvdcss is missing required symbols");
		dlclose(css_lib);
		css_lib = NULL;
		return 0;
	}
	return 1;
}

// Find the first /dev/srN that currently holds a disc. Returns 1 and fills `out`
// on success. Mirrors the drive scan in physical_disc.cpp, but opens nothing that
// would collide with libdvdcss (it needs its own handle for the CSS ioctls).
// The disc may report CDS_DRIVE_NOT_READY while it spins up, so a not-ready drive
// with media is accepted as a fallback and left for dvdcss_open to spin up.
// Scan for a drive holding a disc with audio tracks, and hand back an OPEN fd so
// the caller can read the TOC without re-opening (and racing a tray change).
//
// ⚠ Deliberately does not touch css_size, unlike find_dvd_device() above: the
// CD-DA image size is synthetic (44 + n*2352), not the raw device size.
static int find_audio_cd(char *out, int outsz)
{
	for (int i = 0; i < 8; i++)
	{
		char path[32];
		snprintf(path, sizeof(path), "/dev/sr%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;

		if (ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT) == CDS_DISC_OK &&
		    cd_audio_probe(fd))
		{
			snprintf(out, outsz, "%s", path);
			return fd;      // caller owns it
		}
		close(fd);
	}
	return -1;
}

static int find_dvd_device(char *out, int outsz)
{
	char fallback[32] = "";
	uint64_t fb_size = 0;

	for (int i = 0; i < 8; i++)
	{
		char path[32];
		snprintf(path, sizeof(path), "/dev/sr%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;

		int status = ioctl(fd, CDROM_DRIVE_STATUS, CDSL_CURRENT);
		uint64_t bytes = 0;
		if (ioctl(fd, BLKGETSIZE64, &bytes) < 0) bytes = 0;
		close(fd);

		if (status == CDS_DISC_OK)
		{
			css_size = bytes;
			snprintf(out, outsz, "%s", path);
			return 1;
		}
		if (status == CDS_DRIVE_NOT_READY && fallback[0] == '\0')
		{
			snprintf(fallback, sizeof(fallback), "%s", path);
			fb_size = bytes;
		}
	}

	if (fallback[0])   // disc present but still spinning up -> let dvdcss_open wait
	{
		css_size = fb_size;
		snprintf(out, outsz, "%s", fallback);
		return 1;
	}
	return 0;
}

static inline uint32_t rd_le32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

// Raw READ(10) of `count` 2048-byte sectors at `lba` — used only in the no-
// libdvdcss fallback, which plays unencrypted DVDs (CSS discs come back
// scrambled and the core flags CSS ENCRYPTED). Returns sectors read or -1.
static int raw_read10(int fd, uint32_t lba, void *buf, int count)
{
	uint8_t cdb[10] = { 0x28, 0,
		(uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
		0, (uint8_t)(count >> 8), (uint8_t)count, 0 };
	uint8_t sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = (unsigned)count * 2048;
	io.dxferp = buf;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;
	if (ioctl(fd, SG_IO, &io) < 0) return -1;
	if (io.status || io.host_status) return -1;
	return count;
}
// The no-libdvdcss read, behind a pointer so the host tests can drive the raw path.
static int (*raw_rd)(int fd, uint32_t lba, void *buf, int count) = raw_read10;

// The same seam for a plain .iso FILE (dvd_css_open_image): raw_read10 is SG_IO, which
// a regular file refuses. A final partial sector (an image that is not a whole number
// of sectors) reads as zero-padded, the way the ring treats the source's end. A short
// read that ended in an ERROR drops its partial sector instead, so css_src_read's
// zero-fill and first-sector rules see it. pread64 because this Main is 32-bit ARM and
// a dual-layer image runs past 4 GiB.
static int file_read(int fd, uint32_t lba, void *buf, int count)
{
	uint8_t *p = (uint8_t *)buf;
	const size_t want = (size_t)count * 2048;
	const off64_t at = (off64_t)lba * 2048;
	size_t got = 0;
	int eof = 0;
	while (got < want)
	{
		ssize_t r = pread64(fd, p + got, want - got, at + (off64_t)got);
		if (r < 0 && errno == EINTR) continue;
		if (r < 0) break;
		if (r == 0) { eof = 1; break; }
		got += (size_t)r;
	}
	if (eof && (got % 2048))
	{
		size_t pad = 2048 - (got % 2048);
		memset(p + got, 0, pad);
		got += pad;
	}
	return got >= 2048 ? (int)(got / 2048) : -1;
}

// Can the drive answer the CSS key exchange? RPC-II drives refuse the title-key
// ioctl (ReadTitleKey) unless a region matching the disc is set, which forces
// libdvdcss into the slow, sometimes-failing per-title crack. Read the RPC state
// via SG_IO REPORT KEY (format 0x08): region_mask 0xff means no region is set,
// and rpc_scheme (byte 6) 0 is an RPC-1 drive, which enforces no region AT ALL —
// it hands keys over whatever the disc's region, so its empty mask is not the
// problem an RPC-II drive's empty mask is. Treating the two alike labelled a
// region-free drive "No drive region: cracking", which is the opposite of true.
static int drive_region_set(const char *dev)
{
	int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) return 1;   // can't check -> assume set (don't nag)

	uint8_t cdb[12] = { 0xA4, 0, 0, 0, 0, 0, 0, 0, 0, 8, 0x08, 0 };   // REPORT KEY, RPC state
	uint8_t buf[8] = { 0 }, sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = sizeof(buf);
	io.dxferp = buf;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;

	int set = 1;
	if (ioctl(fd, SG_IO, &io) == 0 && io.status == 0)
		set = (buf[5] != 0xff)    // region_mask == 0xff -> no region set ...
		   || (buf[6] == 0);      // ... but RPC-1 needs none: nothing to set
	close(fd);
	return set;
}

// Is the disc CSS/CPPM-protected? READ DVD STRUCTURE (0xAD), format 0x01
// (copyright info): response byte 4 (CPST) is 0 for none, non-zero for CSS.
// Asked WITHOUT authentication (a status read), so it works with no libdvdcss —
// which is how we can warn instead of parking on a black screen: many drives
// refuse a plain READ(10) of the scrambled VOB area, so the core would starve
// with no scrambled PES ever reaching its CSS ENCRYPTED detector.
static int disc_is_encrypted(const char *dev)
{
	int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) return 0;

	uint8_t cdb[12] = { 0xAD, 0, 0, 0, 0, 0, 0, 0x01, 0, 8, 0, 0 };   // READ DVD STRUCTURE, copyright
	uint8_t buf[8] = { 0 }, sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = sizeof(buf);
	io.dxferp = buf;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;

	int css = (ioctl(fd, SG_IO, &io) == 0 && io.status == 0) ? (buf[4] != 0) : 0;
	close(fd);
	return css;   // caller logs the outcome (the encrypted-without-libdvdcss case)
}

// Where is the layer break? READ DVD STRUCTURE (0xAD) format 0x00 (physical format,
// layer 0), logged once per mount. A dual-layer drive refocuses at the layer change,
// which users report as a playback hitch; this puts the break's LBA beside the
// slow-read trace in the same log so the two can be compared directly.
//   byte 6 bits 6-5: layers - 1;  bit 4: track path (0 parallel, 1 opposite)
//   bytes 13-15: end PSN of the data area;  bytes 17-19: end PSN of layer 0
// Data starts at PSN 0x30000 = LBA 0. Opposite-track (the usual DVD-9) breaks after
// the layer-0 end PSN; parallel-track after the layer-0 data area's end.
static void log_disc_layers(const char *dev)
{
	int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) return;

	uint8_t cdb[12] = { 0xAD, 0, 0, 0, 0, 0, 0, 0x00, 0, 24, 0, 0 };   // physical format, layer 0
	uint8_t buf[24] = { 0 }, sense[32];
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.cmd_len = sizeof(cdb);
	io.cmdp = cdb;
	io.dxfer_len = sizeof(buf);
	io.dxferp = buf;
	io.sbp = sense;
	io.mx_sb_len = sizeof(sense);
	io.timeout = 5000;

	int ok = (ioctl(fd, SG_IO, &io) == 0 && io.status == 0 && io.host_status == 0);
	close(fd);
	if (!ok) { css_log("layers: READ DVD STRUCTURE refused"); return; }

	int layers = ((buf[6] >> 5) & 3) + 1;
	int otp    = (buf[6] >> 4) & 1;
	uint32_t end_psn = ((uint32_t)buf[13] << 16) | ((uint32_t)buf[14] << 8) | buf[15];
	uint32_t l0_psn  = ((uint32_t)buf[17] << 16) | ((uint32_t)buf[18] << 8) | buf[19];
	if (layers == 1)
		css_log("layers: 1 (no layer break)");
	else
	{
		uint32_t l0_end = (otp ? l0_psn : end_psn) - 0x30000u;
		css_log("layers: %d, %s track path, layer 0 ends at LBA %u (layer 1 from %u)",
		        layers, otp ? "opposite" : "parallel", l0_end, l0_end + 1);
	}
}

// libdvdcss opens the drive (or image) itself, with plain O_RDONLY: no O_CLOEXEC.
// Every core switch re-execs the Main without closing this session, so each DVD
// session used to leave one handle to the drive open in the next Main, forever.
// The kernel ejects only when the ejecting fd is the LAST open handle
// (cdrom_ioctl_eject, use_count == 1), so after a core switch or two the Eject
// button's tray half failed with EBUSY. MEASURED on the rig (2026-09-24): after
// four DVD sessions the running Main held four O_RDONLY|O_LARGEFILE handles to
// /dev/sr1 that no code of ours had opened. So: after dvdcss_open(), mark every
// descriptor that points at the same file close-on-exec. Returns how many.
static int mark_cloexec_to(const char *path)
{
	char want[PATH_MAX];
	if (!realpath(path, want)) return 0;
	int n = 0;
	DIR *d = opendir("/proc/self/fd");
	if (!d) return 0;
	struct dirent *e;
	while ((e = readdir(d)))
	{
		int fd = atoi(e->d_name);
		if (e->d_name[0] < '0' || e->d_name[0] > '9' || fd == dirfd(d)) continue;
		char lnk[64], tgt[PATH_MAX];
		snprintf(lnk, sizeof(lnk), "/proc/self/fd/%d", fd);
		ssize_t k = readlink(lnk, tgt, sizeof(tgt) - 1);
		if (k <= 0) continue;
		tgt[k] = 0;
		if (strcmp(tgt, want)) continue;
		int fl = fcntl(fd, F_GETFD);
		if (fl >= 0 && !(fl & FD_CLOEXEC) && fcntl(fd, F_SETFD, fl | FD_CLOEXEC) == 0) n++;
	}
	closedir(d);
	return n;
}

// Read `count` raw (undecrypted) 2048-byte sectors at `lba` — for the unscrambled
// ISO9660 metadata used to enumerate VOB files. Returns sectors read or -1.
static int css_raw_read(uint32_t lba, void *buf, int count)
{
	if (raw_fd >= 0) return raw_rd(raw_fd, lba, buf, count);   // no libdvdcss
	if (p_seek(css, (int)lba, DVDCSS_NOFLAGS) < 0) return -1;
	return p_read(css, buf, count, DVDCSS_NOFLAGS);
}

static int name_eq(const char *nm, int nlen, const char *want)
{
	int wl = (int)strlen(want);
	if (nlen != wl) return 0;
	for (int i = 0; i < wl; i++)
		if ((nm[i] | 32) != (want[i] | 32)) return 0;
	return 1;
}

static int name_has_vob(const char *nm, int nlen)
{
	for (int i = 0; i + 4 <= nlen; i++)
		if (nm[i] == '.' && (nm[i + 1] | 32) == 'v' && (nm[i + 2] | 32) == 'o' && (nm[i + 3] | 32) == 'b')
			return 1;
	return 0;
}

// Find a directory child by name (want_dir=1 for a subdirectory).
static int iso_find(uint32_t dir_lba, uint32_t dir_len, const char *name, int want_dir,
                    uint32_t *out_lba, uint32_t *out_len)
{
	uint8_t sec[2048];
	uint32_t nsec = (dir_len + 2047) / 2048;
	for (uint32_t s = 0; s < nsec; s++)
	{
		if (css_raw_read(dir_lba + s, sec, 1) < 1) return 0;
		uint32_t off = 0;
		while (off + 33 < 2048)
		{
			uint8_t rlen = sec[off];
			if (rlen == 0) break;               // rest of the sector is padding
			uint8_t flags = sec[off + 25];
			uint8_t nlen = sec[off + 32];
			const char *nm = (const char *)(sec + off + 33);
			int is_dir = (flags & 0x02) != 0;
			if ((want_dir ? is_dir : !is_dir) && name_eq(nm, nlen, name))
			{
				*out_lba = rd_le32(sec + off + 2);
				*out_len = rd_le32(sec + off + 10);
				return 1;
			}
			off += rlen;
		}
	}
	return 0;
}

// Every *.VOB file's extent [start, start+nsec), discovered at mount. Used to
// (a) pre-crack each title key at its key block, (b) decide per read whether to
// decrypt — VOB sectors are read with DECRYPT, filesystem/IFO sectors raw (NOFLAGS)
// so dvdcss can't corrupt them with a wrong current title key — and (c) supply the
// block a SEEK_KEY is issued at (`key`), which is never the read position:
// libdvdcss's title cache is an exact-block match, so a SEEK_KEY anywhere else
// re-acquires the key. See css_read_chunk().
//
// ★ A TITLE SET HAS ONE KEY, TAKEN AT PART 1 (issue #122). `key` is the extent's own
// start EXCEPT for a title VOB part VTS_nn_2..9, whose key block is VTS_nn_1's start.
// That is libdvdread's model exactly: initAllCSSKeys() keys only VTS_nn_0 and
// VTS_nn_1, and DVDOpenFile(DVD_READ_TITLE_VOBS) reads parts 1..9 as ONE file keyed
// at part 1's start (dvd_file->lb_start). Keying each part at its own start -- what
// this table used to do -- is harmless while the drive hands keys over, and wrong on
// the crack path: libdvdcss's CrackTitleKey() gives up after 2000 consecutive
// unscrambled blocks and CACHES AN ALL-ZERO KEY ("no scrambled sectors found"), and
// a zero key makes DVDCSS_READ_DECRYPT a no-op. MEASURED on physical "Hitch": the
// first 2000 sectors of VTS_01_2..5 hold not one scrambled sector, so on a drive
// with no region set everything past the first 1 GB of the feature reached the core
// scrambled -- CSS ENCRYPTED at the first chapter skip that got there.
//
// ★ A VOB MISSING FROM THIS TABLE IS SERVED SCRAMBLED, WITH NO OTHER SIGNAL.
// vob_index() returns -1 for it, so dvd_css_read() takes it for a filesystem sector
// and reads it raw -- the core gets CSS-scrambled data and shows green garbage plus
// CSS ENCRYPTED, while this module logs nothing. That is issue #112: the table was 64
// entries and "OZ: The Great and Powerful" lists 91 VOBs, because it files ONE 7-part
// feature extent under 11 title sets (VTS_08..18 all point at the same LBAs). The
// sneak peeks in VTS_20 sorted past entry 64 and played scrambled.
//   So: (1) aliases are collapsed -- an identical {start, nsec} is the same sectors
// under the same key, so it adds nothing (91 -> 21 on that disc); (2) the table holds
// every VOB a conformant disc can have (99 title sets x (menu + 9 parts) + VMG = 991);
// (3) if it ever fills anyway, the drop is logged, never silent.
#define MAX_VOBS 1024
static struct {
	uint32_t start, nsec;
	uint32_t key;        // block a SEEK_KEY is issued at (see the ★ above)
	int8_t   tt, part;   // from "VTS_nn_k.VOB": title set nn, part k; -1 if not that shape
	uint8_t  heal_tried; // a zero/missing key was already worked around once (css_heal_key)
} g_vobs[MAX_VOBS];
static int g_nvobs = 0;
static int g_vob_entries = 0;     // .VOB directory entries seen, aliases included
static int g_vobs_dropped = 0;    // distinct extents that did not fit (must stay 0)
static int g_orphan_parts = 0;    // VTS_nn_k (k >= 2) with no VTS_nn_1 to key from
static int g_heals = 0, g_heal_ok = 0;   // key-domain heals attempted / proven (heal_key)
static int g_residual = 0;               // VOB sectors handed on still scrambled

// "VTS_nn_k.VOB" -> title set nn, part k. Anything else (VIDEO_TS.VOB, a name a
// mastering tool mangled) reads -1/-1 and is keyed at its own start, as before.
static void vob_name_parse(const char *nm, int nlen, int8_t *tt, int8_t *part)
{
	*tt = -1; *part = -1;
	if (nlen >= 12 && (nm[0] | 32) == 'v' && (nm[1] | 32) == 't' && (nm[2] | 32) == 's' &&
	    nm[3] == '_' && nm[4] >= '0' && nm[4] <= '9' && nm[5] >= '0' && nm[5] <= '9' &&
	    nm[6] == '_' && nm[7] >= '0' && nm[7] <= '9' && nm[8] == '.')
	{
		*tt   = (int8_t)((nm[4] - '0') * 10 + (nm[5] - '0'));
		*part = (int8_t)(nm[7] - '0');
	}
}

static void add_vob(uint32_t start, uint32_t nsec, const char *nm, int nlen)
{
	g_vob_entries++;
	for (int i = 0; i < g_nvobs; i++)
		if (g_vobs[i].start == start && g_vobs[i].nsec == nsec) return;   // alias
	if (g_nvobs >= MAX_VOBS)
	{
		if (!g_vobs_dropped)
			css_log("vobs: table full (%d) -- %.*s and any later VOB will play SCRAMBLED",
			        MAX_VOBS, nlen, nm);
		g_vobs_dropped++;
		return;
	}
	g_vobs[g_nvobs].start = start;
	g_vobs[g_nvobs].nsec  = nsec;
	g_vobs[g_nvobs].key   = start;
	g_vobs[g_nvobs].heal_tried = 0;
	vob_name_parse(nm, nlen, &g_vobs[g_nvobs].tt, &g_vobs[g_nvobs].part);
	g_nvobs++;
}

// Point every title VOB part 2..9 at its title set's part-1 start (the ★ above).
// A part with no part 1 to key from keeps its own start -- the old behaviour -- and
// is logged, because on the crack path that is exactly the block that can yield a
// zero key.
static void resolve_vob_keys(void)
{
	g_orphan_parts = 0;
	for (int i = 0; i < g_nvobs; i++)
	{
		if (g_vobs[i].tt < 0 || g_vobs[i].part < 2) continue;
		int p1 = -1;
		for (int j = 0; j < g_nvobs; j++)
			if (g_vobs[j].tt == g_vobs[i].tt && g_vobs[j].part == 1) { p1 = j; break; }
		if (p1 >= 0)
			g_vobs[i].key = g_vobs[p1].start;
		else
		{
			if (!g_orphan_parts)
				css_log("vobs: VTS_%02d_%d has no VTS_%02d_1 -- keyed at its own start",
				        g_vobs[i].tt, g_vobs[i].part, g_vobs[i].tt);
			g_orphan_parts++;
		}
	}
}

// Is `i` the first extent carrying its key block? (crack_title_keys primes each once.)
static int first_with_key(int i)
{
	for (int j = 0; j < i; j++) if (g_vobs[j].key == g_vobs[i].key) return 0;
	return 1;
}

// ---------------------------------------------------------------------------
// IFO <-> BUP pairs (audit item 8; docs/physical_disc.md "An unreadable IFO sector
// is served from its .BUP").
//
// Every IFO has a byte-identical backup, VIDEO_TS.BUP / VTS_nn_0.BUP, written
// after the title set's VOBs -- the far side of the disc from the IFO, so one
// scratch rarely takes both. libdvdread re-opens the BUP when an IFO will not
// parse. We know more than libdvdread does: the read itself failed, and which
// sector. So a sector of an IFO the drive cannot read is served from the same
// offset of its BUP (and the reverse), and the core never sees the hole. The
// fabric's own header gate (dvd_iso_reader.sv) covers the cases this cannot:
// stock Main, and an image that already holds zeros where a ripper failed.
//
// Indexed by title set: slot 0 is VIDEO_TS, slot nn is VTS_nn (the spec allows
// 99). A pair whose two files differ in length, or alias one LBA, is not mirrored
// and is logged -- the offset arithmetic would hand out the wrong sector. (Library
// census, tools/bup_scan.py: 12,403 pairs, none differ in length; 30 differ in
// CONTENT, all copy-protected or interactive discs whose IFO reads fine, and the
// mirror only acts when the IFO does NOT read.)
#define MAX_IFO_SETS 100
static struct {
	uint32_t ifo, ifo_nsec, bup, bup_nsec;
	uint8_t  has_ifo, has_bup;
	uint8_t  ok;          // both present, same length, distinct: mirrored
	uint8_t  logged;      // the "served from" / "both unreadable" line was written
} g_ifo[MAX_IFO_SETS];
static int g_ifo_pairs = 0;

// Sectors of a pair already found unreadable, remembered for the mount so each
// costs the drive one failure, not one per window: `dead` = 0, served from its
// twin (read the twin FIRST from now on); 1, both copies unreadable (zeros at once
// -- the fabric's header gate then reads the BUP and reverts to the IFO, and
// without this each of those reads would retry the drive again). Full: the next
// bad sector is simply re-probed each time -- slower, never wrong -- and logged.
#define MAX_MIRROR 256
static struct { uint32_t lba; uint8_t dead; } g_mir[MAX_MIRROR];
static int g_nmir = 0, g_mir_full = 0;

// "VIDEO_TS.IFO" / "VTS_nn_0.BUP" (any case, an optional ";1") -> its slot, or -1.
static int ifo_name_parse(const char *nm, int nlen, int *is_bup)
{
	if (nlen < 12 || (nlen > 12 && nm[12] != ';') || nm[8] != '.') return -1;
	const char *x = nm + 9;
	if ((x[0] | 32) == 'i' && (x[1] | 32) == 'f' && (x[2] | 32) == 'o') *is_bup = 0;
	else if ((x[0] | 32) == 'b' && (x[1] | 32) == 'u' && (x[2] | 32) == 'p') *is_bup = 1;
	else return -1;
	if (name_eq(nm, 8, "VIDEO_TS")) return 0;
	if ((nm[0] | 32) == 'v' && (nm[1] | 32) == 't' && (nm[2] | 32) == 's' && nm[3] == '_' &&
	    nm[4] >= '0' && nm[4] <= '9' && nm[5] >= '0' && nm[5] <= '9' && nm[6] == '_' && nm[7] == '0')
	{
		int tt = (nm[4] - '0') * 10 + (nm[5] - '0');
		if (tt >= 1 && tt < MAX_IFO_SETS) return tt;
	}
	return -1;
}

static void add_ifo(const char *nm, int nlen, uint32_t lba, uint32_t bytes)
{
	int bup = 0, i = ifo_name_parse(nm, nlen, &bup);
	if (i < 0) return;
	uint32_t nsec = (bytes + 2047) / 2048;
	if (bup) { g_ifo[i].bup = lba; g_ifo[i].bup_nsec = nsec; g_ifo[i].has_bup = 1; }
	else     { g_ifo[i].ifo = lba; g_ifo[i].ifo_nsec = nsec; g_ifo[i].has_ifo = 1; }
}

static void ifo_set_name(int i, char *out, size_t sz)
{
	if (i == 0) snprintf(out, sz, "VIDEO_TS");
	else        snprintf(out, sz, "VTS_%02d_0", i);
}

static void resolve_ifo_pairs(void)
{
	g_ifo_pairs = 0;
	for (int i = 0; i < MAX_IFO_SETS; i++)
	{
		if (!g_ifo[i].has_ifo || !g_ifo[i].has_bup) continue;
		char nm[16];
		ifo_set_name(i, nm, sizeof(nm));
		if (g_ifo[i].ifo_nsec != g_ifo[i].bup_nsec || !g_ifo[i].ifo_nsec)
			css_log("ifo: %s.IFO is %u sectors, its .BUP %u -- not mirrored", nm,
			        g_ifo[i].ifo_nsec, g_ifo[i].bup_nsec);
		else if (g_ifo[i].ifo == g_ifo[i].bup)
			css_log("ifo: %s.IFO and .BUP share LBA %u -- not mirrored", nm, g_ifo[i].ifo);
		else
		{
			g_ifo[i].ok = 1;
			g_ifo_pairs++;
		}
	}
}

// Collect every *.VOB file's extent (start LBA + length in sectors).
static void collect_vobs(uint32_t dir_lba, uint32_t dir_len)
{
	uint8_t sec[2048];
	uint32_t nsec = (dir_len + 2047) / 2048;
	for (uint32_t s = 0; s < nsec; s++)
	{
		if (css_raw_read(dir_lba + s, sec, 1) < 1) break;
		uint32_t off = 0;
		while (off + 33 < 2048)
		{
			uint8_t rlen = sec[off];
			if (rlen == 0) break;
			uint8_t flags = sec[off + 25];
			uint8_t nlen = sec[off + 32];
			const char *nm = (const char *)(sec + off + 33);
			if (!(flags & 0x02) && name_has_vob(nm, nlen))
				add_vob(rd_le32(sec + off + 2), (rd_le32(sec + off + 10) + 2047) / 2048, nm, nlen);
			else if (!(flags & 0x02))
				add_ifo(nm, nlen, rd_le32(sec + off + 2), rd_le32(sec + off + 10));
			off += rlen;
		}
	}
}

// Index of the VOB extent containing `lba` (a sector that may be scrambled), or
// -1 for a filesystem/IFO sector (never scrambled -> must be read raw).
static int vob_index(uint32_t lba)
{
	for (int i = 0; i < g_nvobs; i++)
		if (lba >= g_vobs[i].start && lba < g_vobs[i].start + g_vobs[i].nsec) return i;
	return -1;
}

// Start of the first VOB extent above `lba` (UINT32_MAX if none), the edge a raw
// read of filesystem/IFO sectors must stop at. g_vobs is in DIRECTORY order, not
// LBA order, so this is a minimum over the table, not "the next entry".
static uint32_t next_vob_start(uint32_t lba)
{
	uint32_t s = UINT32_MAX;
	for (int i = 0; i < g_nvobs; i++)
		if (g_vobs[i].start > lba && g_vobs[i].start < s) s = g_vobs[i].start;
	return s;
}

// Enumerate every VOB extent from ISO9660 (root -> VIDEO_TS). Raw reads only, no keys.
// Returns 1 if at least one VOB was found.
static int enumerate_vobs(void)
{
	g_nvobs = 0;
	g_vob_entries = 0;
	g_vobs_dropped = 0;
	g_heals = g_heal_ok = g_residual = 0;
	memset(g_ifo, 0, sizeof(g_ifo));
	g_ifo_pairs = 0;
	g_nmir = g_mir_full = 0;
	uint8_t sec[2048];
	if (css_raw_read(16, sec, 1) < 1) { css_log("vobs: PVD read failed"); return 0; }
	if (memcmp(sec + 1, "CD001", 5) != 0) { css_log("vobs: not ISO9660"); return 0; }

	uint32_t root_lba = rd_le32(sec + 156 + 2);
	uint32_t root_len = rd_le32(sec + 156 + 10);
	uint32_t vts_lba = 0, vts_len = 0;
	if (!iso_find(root_lba, root_len, "VIDEO_TS", 1, &vts_lba, &vts_len))
	{
		css_log("vobs: VIDEO_TS dir not found");
		return 0;
	}
	collect_vobs(vts_lba, vts_len);
	resolve_vob_keys();
	resolve_ifo_pairs();
	if (g_vob_entries != g_nvobs)
		css_log("vobs: %d .VOB entries -> %d distinct extents (%d aliased, %d dropped)",
		        g_vob_entries, g_nvobs, g_vob_entries - g_nvobs - g_vobs_dropped, g_vobs_dropped);
	return g_nvobs > 0;
}

// ---------------------------------------------------------------------------
// libdvdcss title-key cache
// ---------------------------------------------------------------------------
// A key that had to be CRACKED costs minutes; read back from the cache it costs
// nothing, so this is the difference between "a first play is slow" and "every
// play is slow". libdvdcss does the caching itself -- all we owe it is a writable
// directory in DVDCSS_CACHE before dvdcss_open().
//
// ⚠ We owed it more than the old two lines gave. mkdir() creates ONE level, and
// /media/fat/dvdcss only exists if libdvdcss was installed by our own Scripts
// entry -- css_lib_names also finds it in /media/fat/linux or on the system path,
// and then the parent is missing, mkdir fails ENOENT, and the return was not
// checked. libdvdcss then does its own single-level mkdir on the same path, fails
// the same way, and disables the cache SILENTLY. Every play re-cracked.
//
// So: create both levels, prove the directory is writable, and say so in the log
// either way. `DVDCSS_CACHE` is unset rather than left pointing at somewhere
// unusable, so the behaviour is at least defined.
#define CSS_CACHE_ROOT "/media/fat/dvdcss"
#define CSS_CACHE_DIR  CSS_CACHE_ROOT "/cache"

// How many per-disc entries libdvdcss has stored. Logged either side of key
// extraction: growing means the cache took, and a non-zero count at open time on a
// disc that is still slow means it is being written but not read back.
static int cache_entries(void)
{
	DIR *d = opendir(CSS_CACHE_DIR);
	if (!d) return -1;
	int n = 0;
	struct dirent *e;
	while ((e = readdir(d)) != NULL)
		if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) n++;
	closedir(d);
	return n;
}

static void setup_cache(void)
{
	if (mkdir(CSS_CACHE_ROOT, 0755) && errno != EEXIST)
		css_log("cache: cannot create %s (%s)", CSS_CACHE_ROOT, strerror(errno));

	if (mkdir(CSS_CACHE_DIR, 0755) && errno != EEXIST)
	{
		css_log("cache: cannot create %s (%s) -- keys will be re-extracted every play",
		        CSS_CACHE_DIR, strerror(errno));
		unsetenv("DVDCSS_CACHE");
		return;
	}

	// Writable, not merely present: /media/fat is removable and can be mounted
	// read-only after an unclean shutdown, which looks identical from mkdir alone.
	char probe[sizeof(CSS_CACHE_DIR) + 16];
	snprintf(probe, sizeof(probe), "%s/.wtest", CSS_CACHE_DIR);
	int fd = open(probe, O_CREAT | O_WRONLY | O_TRUNC, 0644);
	if (fd < 0)
	{
		css_log("cache: %s is not writable (%s) -- keys will be re-extracted every play",
		        CSS_CACHE_DIR, strerror(errno));
		unsetenv("DVDCSS_CACHE");
		return;
	}
	close(fd);
	unlink(probe);

	setenv("DVDCSS_CACHE", CSS_CACHE_DIR, 1);
	css_log("cache: %s ready, %d entr%s", CSS_CACHE_DIR,
	        cache_entries(), cache_entries() == 1 ? "y" : "ies");
}

// Pre-crack each title key at its key block, ONCE per distinct block (a title set's
// parts share part 1's). With a drive region set this is instant (ioctl); with none —
// or an image file with no drive at all — it is a slow crack, so show a bar (it blocks
// the main loop) with the caller's `text`. The message never changes what libdvdcss does.
static void crack_title_keys(const char *text)
{
	const char *title = "DVD";   // sidebar ~9 chars; main line capped at 27 (ProgressMessage)
	ProgressMessage();   // reset so the first update renders
	int keyed = 0, blocks = 0;
	for (int i = 0; i < g_nvobs; i++)
	{
		ProgressMessage(title, text, i, g_nvobs);
		if (!first_with_key(i)) continue;
		blocks++;
		if (p_seek(css, (int)g_vobs[i].key, DVDCSS_SEEK_KEY) >= 0) keyed++;
	}
	ProgressMessage();   // clear
	css_log("%d VOBs, %d key blocks, %d title keys (region %s), cache now %d entr%s",
	        g_nvobs, blocks, keyed, region_set ? "set" : "NOT set",
	        cache_entries(), cache_entries() == 1 ? "y" : "ies");
	css_pos = -1;
	cur_key = -1;
}

// Are the actual VOB SECTORS CSS-scrambled? This is what decides whether to decrypt —
// distinct from dvdcss_is_scrambled(), which only reports the disc's CSS *structure* and
// so reads 1 for a DECRYPTED rip of a CSS disc too. We read VOB payload sectors raw and
// look at the CSS scrambling_control bits in the (clear) PES header. The NAV pack (VOBU
// sector 0) is never scrambled, so we sample later sectors; and a single sector's first
// PES may be unscrambled on an encrypted disc, so we must scan and only conclude
// "plaintext" after finding NONE scrambled.
//   returns 1 = a scrambled sector was found (encrypted; must decrypt)
//           0 = valid PES seen, none scrambled (plaintext — decrypted rip or never-CSS)
//          -1 = inconclusive (no parseable PES sampled) -> caller falls back to the lib flag
static int image_is_scrambled(void)
{
	int saw_pes = 0;
	for (int i = 0; i < g_nvobs; i++)
	{
		for (uint32_t s = 1; s < g_vobs[i].nsec && s <= 8; s++)
		{
			uint8_t sec[2048];
			if (css_raw_read(g_vobs[i].start + s, sec, 1) < 1) break;
			if (!(sec[0] == 0 && sec[1] == 0 && sec[2] == 1 && sec[3] == 0xBA)) continue;
			int po = 14 + (sec[13] & 0x07);              // pack header + stuffing -> first PES
			if (po + 6 >= 2048) continue;
			if (!(sec[po] == 0 && sec[po + 1] == 0 && sec[po + 2] == 1)) continue;
			uint8_t sid = sec[po + 3];
			if (sid == 0xBD || (sid >= 0xC0 && sid <= 0xEF))   // stream carries a PES ext header
			{
				uint8_t flags = sec[po + 6];
				if ((flags & 0xC0) == 0x80)                    // valid '10' PES marker
				{
					saw_pes = 1;
					if ((flags & 0x30) != 0) return 1;         // PES_scrambling_control set
				}
			}
		}
	}
	return saw_pes ? 0 : -1;
}

// Physical-drive path: enumerate + crack. dvdcss_is_scrambled is reliable here (drive
// ioctls are available); assume scrambled if the lib is too old to tell.
static void build_vob_list(void)
{
	if (!enumerate_vobs()) return;
	// The region matters only for a scrambled disc — an unencrypted DVD needs no key,
	// so don't warn about cracking there. dvdcss_is_scrambled is optional; assume
	// scrambled if the lib is too old to tell (rather than hide a real warning).
	int scrambled = p_scram ? (p_scram(css) != 0) : 1;
	crack_title_keys((!region_set && scrambled) ? "No drive region: cracking" : "Preparing disc");
}

static void seek_log_arm(void);   // HIL seek trace, see dvd_css_read()
static void css_ra_start(void);   // RAM read-ahead, see dvd_readahead.h

// ---------------------------------------------------------------------------
// TWO SOURCES, ONE FRONT DOOR.
//
// user_io.cpp knows exactly one physical-disc API -- open / open_image / read /
// size / close / active / tick -- and reaches it through ONE mount sentinel.
// Routing an audio CD through the same six functions is what keeps
// integration/apply_integration.py untouched by this feature.
//
// ⚠ THE ORIGINAL REASON FOR THIS IS NO LONGER TRUE, and it is written down so
// that nobody acts on it. This note used to say a second sentinel was
// impossible, because dvd_phys_note_mount() special-cased exactly ONE and
// treated any other mount as a foreign image taking slot 0 -- which would have
// cleared `mounted` the instant we mounted. Main's physical VCD/SVCD work has
// since taught note_mount TWO sentinels (DVD_PHYS_SENTINEL and
// DVD_PHYS_VCD_SENTINEL), so a third is now perfectly possible.
//
// What still holds is the INTEGRATION cost: every added step in
// apply_integration.py -- whose anchors include a doubly-occurring FileSeek line
// and a regex step -- is another way for a stock-Main version bump to break the
// build. Re-homing CD-DA onto its own sentinel is therefore a tidy-up that would
// match the VCD/VR shape, not a fix for anything.
// ---------------------------------------------------------------------------
static int src_cdda = 0;      // 1 while the open source is an audio CD

int dvd_css_open(void)
{
	if (css || raw_fd >= 0 || src_cdda) return 1;

	// An audio CD first: it is decided from the TOC alone, and a music disc has
	// no ISO9660 volume for the CSS path to find anyway.
	//
	// ⚠ find_dvd_device() must NOT run for this source. It sets css_size from
	// BLKGETSIZE64 as a side effect of scanning, and that is the RAW DEVICE size
	// -- whereas the core clamps the WAV data chunk to the size we report, so it
	// has to be exactly 44 + n*2352.
	{
		char cd[32];
		int  fd = find_audio_cd(cd, sizeof(cd));
		if (fd >= 0)
		{
			if (!dvd_cdda_open(fd, cd)) { src_cdda = 1; css_ra_start(); return 1; }
			close(fd);
		}
	}

	char dev[32];
	if (!find_dvd_device(dev, sizeof(dev)))
	{
		css_log("no readable disc in an optical drive");
		return 0;
	}

	log_disc_layers(dev);
	region_set = drive_region_set(dev);
	if (!region_set)
		css_log("drive is RPC-II with NO region set — title keys must be cracked (slow); see README");

	if (load_library())
	{
		// Use libdvdcss's default method: fetch each title key from the DRIVE via
		// the CSS key ioctls (fast — a REPORT KEY per title) when the drive
		// supports them, and fall back to CRACKING the key from the data only when
		// it doesn't (the crack can be slow, minutes on some discs). Either way the
		// key is fetched at the VOB START (build_vob_list below), where both paths
		// are reliable. (We used to force DVDCSS_METHOD=title, i.e. always crack;
		// that predates seeking at the VOB start and was needlessly slow.)

		// Persist keys per disc: a slow crack becomes a one-time cost, and
		// re-inserting the same disc reads the keys back instantly.
		setup_cache();

		// Default method: fetch each title key from the drive via the CSS ioctls
		// (instant) when a region is set, falling back to cracking otherwise.
		css = p_open(dev);
		if (!css)
		{
			css_log("dvdcss_open(%s) failed", dev);
			return 0;
		}
		mark_cloexec_to(dev);
		seek_log_arm();
	}
	else
	{
		// No libdvdcss: raw fallback. Unencrypted DVDs play; a CSS disc can't be
		// descrambled here — and many drives won't even hand over the scrambled
		// VOB sectors without auth, so the core would just sit black with no data
		// to trip its CSS ENCRYPTED detector. Detect CSS up front and say so.
		if (disc_is_encrypted(dev))
		{
			css_log("encrypted disc but no libdvdcss — run install_dvdcss");
			// InfoMessage only renders when menustate <= MENU_INFO (core idle), but
			// the mount runs mid-launch when the menu FSM is in a high state, so a
			// call here is dropped. Defer it: dvd_css_tick() (from user_io_poll)
			// re-asserts it until the launch settles to MENU_NONE1 and it shows.
			// ⚠ And that tick must NOT re-assert while an MGL launch is still
			// running -- pinning menustate there stalls the load and every input
			// path on the machine (issue #48). dvd_css_tick() gates on
			// dvd_launch_ui_busy(); this 8 s window is pushed along, not spent.
			warn_until = time(NULL) + 8;
		}
		raw_fd = open(dev, O_RDONLY | O_CLOEXEC);
		if (raw_fd < 0)
		{
			css_log("cannot open %s", dev);
			return 0;
		}
	}

	// If the size was not available at scan time (drive was still spinning up),
	// read it now that the device is open and the disc is ready.
	if (css_size == 0)
	{
		int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd >= 0)
		{
			uint64_t bytes = 0;
			if (ioctl(fd, BLKGETSIZE64, &bytes) == 0) css_size = bytes;
			close(fd);
		}
	}

	css_pos = -1;
	css_log("opened %s (%llu MB)%s", dev, (unsigned long long)(css_size >> 20),
	        css ? "" : " raw — no libdvdcss, unencrypted discs only");

	// Discover the VOB layout and pre-crack every title key at its VOB start.
	// Without libdvdcss there are no keys, but the IFO/BUP pairs still come from it.
	if (css) build_vob_list();
	else     enumerate_vobs();
	css_ra_start();
	return 1;
}

// A plain .iso: no libdvdcss in the path, just the file behind the read-ahead ring, so
// a network share's hiccup is absorbed the way a drive's is. The raw path already does
// everything else: css_src_read's contract, slow-read logging and the IFO/BUP mirror.
// enumerate_vobs() may fail (a UDF-only or non-DVD .iso) and that is fine: the VOB table
// only feeds the mirror and the log, and the core decides what the image is.
// O_RDONLY, unlike the framework's direct path (O_RDWR|O_SYNC): nothing here writes.
static int open_plain_image(const char *path, const char *full, uint64_t size)
{
	raw_fd = open(full, O_RDONLY | O_CLOEXEC);
	if (raw_fd < 0)
	{
		css_log("image %s: open(%s) failed (%s) -> direct path", path, full, strerror(errno));
		return 0;
	}
	// The ring is the read-ahead. The kernel's own (4 MB at a time on a CIFS mount) is
	// a transfer a jump has to wait out for data it no longer wants, and on a disc that
	// jumps every 2 s the ring never fills, so one is nearly always in flight. Only
	// advice: a filesystem that ignores it still plays, just with slower jumps.
	posix_fadvise(raw_fd, 0, 0, POSIX_FADV_RANDOM);
	raw_rd = file_read;
	seek_log_arm();
	css_size = size;
	css_pos = -1;
	enumerate_vobs();
	css_log("plain image %s (%llu MB), %d VOBs", path, (unsigned long long)(size >> 20), g_nvobs);
	css_ra_start();
	return 1;
}

// The same for a container that hands out sectors itself: a DVD .chd (dvd_chd.h). raw_fd is
// only the "a source is open" mark here, so it is a handle of our own on nothing.
static dvd_css_sectors_fn sec_rd = 0;
static void (*sec_close)(void) = 0;
static int sec_read(int, uint32_t lba, void *buf, int count) { return sec_rd(lba, buf, count); }

int dvd_css_open_sectors(const char *path, uint64_t size, dvd_css_sectors_fn rd, void (*on_close)(void))
{
	if (css || raw_fd >= 0 || src_cdda) return 0;
	raw_fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
	if (raw_fd < 0) return 0;
	sec_rd = rd;
	sec_close = on_close;
	raw_rd = sec_read;
	seek_log_arm();
	css_size = size;
	css_pos = -1;
	enumerate_vobs();
	css_log("sector source %s (%llu MB), %d VOBs", path, (unsigned long long)(size >> 20), g_nvobs);
	css_ra_start();
	return 1;
}

// Open a DVD-Video ISO *image file* (no optical drive needed). A scrambled one is read
// through libdvdcss: with no drive to authenticate, title keys are cracked from the
// data (the same slow path as a no-region drive), cached under DVDCSS_CACHE so it is a
// one-time cost per disc. Anything else (decrypted rip, never-CSS, no libdvdcss, not a
// DVD) is served as a plain file (open_plain_image) so it gets the ring too; a scrambled
// image with no libdvdcss lands there as well and trips the core's CSS ENCRYPTED notice.
// Returns 1 (use dvd_css_read for this slot) or 0 (the file cannot be opened -> the
// caller falls back to the normal file path).
int dvd_css_open_image(const char *path)
{
	if (css || raw_fd >= 0) return 0;   // a source is already open
	if (!path) return 0;

	// MiSTer passes a storage-relative path (e.g. "cifs/games/DVD/x.iso"); stat() and
	// dvdcss_open() need the absolute path. getFullPath() returns a shared static buffer,
	// so copy it before any later getFullPath call clobbers it.
	char full[1024];
	snprintf(full, sizeof(full), "%s", getFullPath(path));

	struct stat st;
	if (stat(full, &st) != 0 || st.st_size <= 0) { css_log("image %s: stat(%s) failed", path, full); return 0; }

	// Decrypting an image needs libdvdcss. Without it the image is read as it is.
	if (!load_library()) return open_plain_image(path, full, (uint64_t)st.st_size);

	// Persist cracked keys per disc (shared with the drive path).
	setup_cache();

	dvdcss_t h = p_open(full);
	if (!h)
	{
		css_log("dvdcss_open(image) FAILED: %s", full);
		return open_plain_image(path, full, (uint64_t)st.st_size);
	}
	mark_cloexec_to(full);

	css = h;
	seek_log_arm();
	css_size = (uint64_t)st.st_size;
	region_set = 1;    // no drive; keys are cracked from data regardless of region
	css_pos = -1;
	cur_key = -1;
	key_ok  = 0;

	if (!enumerate_vobs())
	{
		css_log("image %s: no VIDEO_TS/VOBs", path);
		dvd_css_close();
		return open_plain_image(path, full, (uint64_t)st.st_size);
	}

	// Decide from the BITSTREAM (are the sectors actually scrambled?), NOT from
	// dvdcss_is_scrambled() — the lib flag reports the disc's CSS *structure*, so it reads
	// 1 for a DECRYPTED rip of a CSS disc too and would waste time cracking keys for an
	// already-plaintext image. Fall back to the lib flag only when the sample was
	// inconclusive (bs == -1: no parseable PES to judge). Log both so divergence is visible.
	int lib_scr = p_scram ? (p_scram(css) != 0) : -1;
	int bs_scr  = image_is_scrambled();
	int scrambled = (bs_scr >= 0) ? bs_scr : (lib_scr > 0);
	css_log("image %s: %d VOBs, scrambled=%d (bitstream=%d lib=%d)",
	        path, g_nvobs, scrambled, bs_scr, lib_scr);
	if (!scrambled)
	{
		// Plaintext image (decrypted rip or never-CSS): no per-sector libdvdcss.
		dvd_css_close();
		return open_plain_image(path, full, (uint64_t)st.st_size);
	}

	// No drive -> always a crack, but an image's random I/O is far quicker than an
	// optical drive's seeks, so this is fast in practice (and cached after) — no "slow".
	crack_title_keys("Decrypting ISO");
	css_log("encrypted ISO %s (%llu MB) — decrypting via libdvdcss",
	        path, (unsigned long long)(css_size >> 20));
	css_ra_start();
	return 1;
}

int dvd_css_open_cdda_source(const dvd_cdda_toc *toc, dvd_cdda_frames_fn rd, void (*on_close)(void))
{
	if (css || raw_fd >= 0 || src_cdda) return 0;
	if (dvd_cdda_open_source(toc, rd, on_close)) return 0;
	src_cdda = 1;
	css_ra_start();
	return 1;
}

int dvd_css_active(void)
{
	return css != NULL || raw_fd >= 0 || src_cdda;
}

// Is the open source an audio CD rather than a DVD? dvd_report needs this: it
// hands /dev/srN to a tool that walks 2048-byte ISO sectors, which on a music
// disc would produce a broken bundle instead of the honest "nothing to bundle".
int dvd_css_is_cdda(void)
{
	return src_cdda;
}

// Called every user_io_poll. Re-asserts the "encrypted disc, install libdvdcss"
// popup ~once/second until its window closes, and renders once menustate settles
// to idle (core running).
//
// ⚠ The original comment here claimed "InfoMessage no-ops while the launch FSM is
// busy". It does not — it PINS menustate = MENU_INFO whenever menustate is idle,
// which is exactly the state an MGL launch needs to advance out of. That belief
// cost issue #48: a notice raised from this tick froze the MGL and, with it,
// every input path on the machine. Hence the dvd_launch_ui_busy() gate, which
// holds the window open rather than consuming it. See docs/mgl_launch.md.
void dvd_css_tick(void)
{
	// An image-backed audio CD's track table goes out on the first poll after its
	// mount -- see dvd_cdda_toc_service(). Not a notice, so it needs no
	// dvd_launch_ui_busy() gate: it touches no menu state.
	dvd_cdda_toc_service();
	// ...and a v2 table (a DVD-VR disc, a VCD span, a flat file's rate), for the
	// same reason: docs/dvd_vr.md §8, dvd_lin_toc.h.
	dvd_lin_toc_service();

	if (!warn_until) return;
	time_t now = time(NULL);
	if (now >= warn_until) { warn_until = 0; return; }

	// Defer, don't spend: push the window along so the notice still appears
	// once the launch settles.
	if (dvd_launch_ui_busy()) { warn_until = now + 2; return; }

	static time_t last = 0;
	if (now != last)   // at most once per second — the 2 s InfoMessage timeout bridges the gap
	{
		last = now;
		InfoMessage("Encrypted DVD\n\nRun install_dvdcss", 2000, "DVD");
	}
}

uint64_t dvd_css_size(void)
{
	if (src_cdda) return dvd_cdda_size();
	return (css || raw_fd >= 0) ? css_size : 0;
}

// ---------------------------------------------------------------------------
// Seek trace (HIL only). Every NON-sequential read the core makes, logged BEFORE
// the read is issued, so a read that hangs is the last line and the gap to the
// next timestamp is how long it took. The core's navigation is invisible from the
// Main otherwise, and when a physical disc's deliberately unreadable sectors block
// this thread (state D, ~30 s per sector), telemetry and screenshots freeze with
// it -- this file is the only record of how the core got there. Armed by the same
// flag file as dvd_ctl, checked once per mount, so a normal install never writes it.
#define SEEK_LOG_PATH "/tmp/dvd_seek.log"
#define SEEK_LOG_MAX  5000
static int seek_log_on = 0, seek_log_n = 0;
static void fault_arm(int on);   // HIL fault injection, see src_chunk()

static void seek_log_arm(void)
{
	struct stat st;
	seek_log_on = (stat("/media/fat/dvd_hil", &st) == 0);
	seek_log_n = 0;
	fault_arm(seek_log_on);
	if (seek_log_on) { FILE *f = fopen(SEEK_LOG_PATH, "w"); if (f) fclose(f); }
}

static void seek_log(uint32_t lba, uint32_t count, int vi)
{
	if (!seek_log_on || seek_log_n >= SEEK_LOG_MAX) return;
	FILE *f = fopen(SEEK_LOG_PATH, "a");
	if (!f) return;
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	if (vi >= 0)
		fprintf(f, "%.3f read %u+%u vob@%u rbn %u\n", ts.tv_sec + ts.tv_nsec / 1e9,
		        lba, count, g_vobs[vi].start, lba - g_vobs[vi].start);
	else
		fprintf(f, "%.3f read %u+%u (not a VOB)\n", ts.tv_sec + ts.tv_nsec / 1e9, lba, count);
	fclose(f);
	if (++seek_log_n == SEEK_LOG_MAX) css_log("seek trace: %d lines, stopped", SEEK_LOG_MAX);
}

// ---------------------------------------------------------------------------
// A ZERO OR MISSING TITLE KEY, SEEN IN THE DATA (issue #122).
//
// libdvdcss clears the scrambling bits of every sector it decrypts, so a VOB sector
// that comes back from us WITH them set was not decrypted -- the key is zero
// (a crack that saw no scrambled sectors: "unencrypted title", cached for good) or
// missing (a crack that failed outright, key_ok = 0). The test is exact and the
// same one libdvdcss's CrackTitleKey() uses to call a sector scrambled. Left alone,
// each such sector reaches the core scrambled: CSS ENCRYPTED, sticky for the whole
// mount, and both audio paths muted.
//
// So, once per key domain per session, work around it -- and accept a key only when
// the data proves it right, because a WRONG non-zero key clears the bits too and
// would turn a muted CSS ENCRYPTED into unmuted garbage:
//   1. the title set's OTHER key block (VTS_nn_0 <-> VTS_nn_1), already primed at
//      mount, so it costs nothing. MEASURED on physical "Kung Fu Panda": VTS_14_1 is
//      169 sectors and cannot be cracked from ANY block inside it (0/11 attacks at
//      every start tried), while its true key -- read from a region-set drive -- is
//      VTS_14_0's, which cracks at once. Every other title set on that disc and on
//      "Hitch" also has identical menu/title keys.
//   2. a fresh key taken AT the scrambled sector: the crack then starts inside
//      scrambled data, which a crack from the key block may never have reached.
// The proof: decrypt a window and count MPEG start codes (00 00 01) in the part of
// each scrambled sector libdvdcss decrypts (0x80..). MEASURED on Panda: the right
// key gives 18 / 120 / 131 over 57 / 80 / 47 scrambled sectors, a wrong key 0 every
// time. Random bytes give ~1e-4 per sector, so HEAL_MIN_SC = 2 cannot be reached by
// chance over a window.
#define HEAL_WIN     64
#define HEAL_MIN_SC  2
static uint8_t heal_raw[HEAL_WIN * 2048], heal_dec[HEAL_WIN * 2048];

static int is_scrambled_sector(const uint8_t *s)
{
	return s[0] == 0 && s[1] == 0 && s[2] == 1 && s[3] == 0xBA
	    && (s[0x14] & 0x30)
	    && s[0x11] != 0xBB && s[0x11] != 0xBE && s[0x11] != 0xBF;
}

static int first_scrambled(const uint8_t *buf, int n)
{
	for (int i = 0; i < n; i++) if (is_scrambled_sector(buf + (size_t)i * 2048)) return i;
	return -1;
}

static int start_codes(const uint8_t *s)
{
	int n = 0;
	for (int i = 0x80; i + 2 < 2048; i++) if (!s[i] && !s[i + 1] && s[i + 2] == 1) n++;
	return n;
}

// The title set's other key block: VTS_nn_0's for a title VOB, VTS_nn_1's for the
// menu VOB. -1 if there is none (VIDEO_TS.VOB, an unparsable name, a lone VOB).
static int sibling_key(int vi)
{
	if (g_vobs[vi].tt < 0 || g_vobs[vi].part < 0) return -1;
	int menu = (g_vobs[vi].part == 0);
	for (int j = 0; j < g_nvobs; j++)
		if (g_vobs[j].tt == g_vobs[vi].tt && g_vobs[j].part >= 0 &&
		    (g_vobs[j].part == 0) != menu && g_vobs[j].key != g_vobs[vi].key)
			return (int)g_vobs[j].key;
	return -1;
}

// Does the key at block `kb` decrypt heal_raw's `w` sectors (read raw at `at`)?
static int try_key(uint32_t kb, uint32_t at, int w)
{
	if (p_seek(css, (int)kb, DVDCSS_SEEK_KEY) < 0) return 0;
	if (p_seek(css, (int)at, DVDCSS_NOFLAGS) < 0) return 0;
	if (p_read(css, heal_dec, w, DVDCSS_READ_DECRYPT) < w) return 0;
	int scr = 0, sc = 0;
	for (int i = 0; i < w; i++)
	{
		if (!is_scrambled_sector(heal_raw + (size_t)i * 2048)) continue;
		scr++;
		const uint8_t *d = heal_dec + (size_t)i * 2048;
		if (is_scrambled_sector(d)) return 0;   // a zero key again: nothing decrypted
		sc += start_codes(d);
	}
	return scr > 0 && sc >= HEAL_MIN_SC;
}

// VOB `vi`'s key domain handed on a scrambled sector at `at`. Returns 1 with a
// proven key selected (cur_key/key_ok set, and every extent of the domain repointed
// at it, so re-entry is a cached lookup), 0 if nothing could be proven. Either way
// the domain is not tried again this session: no retry storm on a bad disc.
static int heal_key(int vi, uint32_t at)
{
	uint32_t old = g_vobs[vi].key;
	int had_key = key_ok;   // 1: the key block gave a (zero) key; 0: it gave none
	for (int i = 0; i < g_nvobs; i++) if (g_vobs[i].key == old) g_vobs[i].heal_tried = 1;
	g_heals++;

	uint32_t end = g_vobs[vi].start + g_vobs[vi].nsec;
	int w = (int)(end - at);
	if (w > HEAL_WIN) w = HEAL_WIN;

	uint32_t cand[2];
	int nc = 0;
	int sib = sibling_key(vi);
	if (sib >= 0) cand[nc++] = (uint32_t)sib;
	cand[nc++] = at;

	if (p_seek(css, (int)at, DVDCSS_NOFLAGS) >= 0 &&
	    p_read(css, heal_raw, w, DVDCSS_NOFLAGS) == w)
	{
		for (int c = 0; c < nc; c++)
		{
			if (!try_key(cand[c], at, w)) continue;
			for (int i = 0; i < g_nvobs; i++) if (g_vobs[i].key == old) g_vobs[i].key = cand[c];
			cur_key = (int)cand[c];
			key_ok  = 1;
			css_pos = -1;
			g_heal_ok++;
			css_log("key: VOB @%u -- title key from block %u %s; %s key from block %u decrypts it",
			        g_vobs[vi].start, old, had_key ? "is zero" : "missing",
			        (sib >= 0 && cand[c] == (uint32_t)sib) ? "the title set's other" : "a fresh",
			        cand[c]);
			return 1;
		}
	}
	css_log("key: VOB @%u -- sector %u still scrambled and no key could be proven "
	        "(tried block %u%s); it will reach the core scrambled", g_vobs[vi].start, at,
	        old, sib >= 0 ? " and the title set's other key" : "");
	// Put the domain back exactly as it was: try_key() may have left libdvdcss on a
	// candidate that did NOT prove out, and decrypting with that would be garbage.
	// A key block that gave a (zero) key is re-selected -- a cached lookup; one that
	// gave none stays raw WITHOUT asking again, since every SEEK_KEY there would
	// re-run the crack that already failed.
	cur_key = (int)old;
	key_ok  = had_key && p_seek(css, (int)old, DVDCSS_SEEK_KEY) >= 0;
	css_pos = -1;
	return 0;
}

// One libdvdcss read that stays inside ONE key domain (a single VOB, or the
// non-VOB sectors between them). It may return fewer than `count` -- it clamps at
// a VOB's end, and a non-VOB read at the next VOB's start -- and css_src_read()
// below is what turns that into a full window.
static int css_read_chunk(void *buf, uint32_t lba, uint32_t count)
{

	if ((int)lba != css_pos) seek_log(lba, count, vob_index(lba));

	int vi = vob_index(lba);
	int decrypt = (vi >= 0);

	if (decrypt)
	{
		// Don't let one read span two VOB extents: clamp to this one. (Parts of one
		// title set share a key, so the next chunk simply carries on -- no SEEK_KEY.)
		uint32_t vob_end = g_vobs[vi].start + g_vobs[vi].nsec;
		if (lba + count > vob_end) count = vob_end - lba;

		// Select this key domain's title key -- ALWAYS at its key block (see the ★
		// at g_vobs: a title VOB part's is VTS_nn_1's start), which is the block
		// crack_title_keys() primed, and ONLY when the domain changes.
		//
		// ⚠ SEEK_KEY at the read position is NOT a cached lookup. libdvdcss matches
		// its title cache on the EXACT start LBA -- measured in the shipped
		// libdvdcss.so.2 (1.6.0), where _dvdcss_title is inlined into dvdcss_seek:
		// it walks the list, then `cmp (%rdx),%ebx; je <hit>`, and the hit branch
		// just copies the 5-byte key and skips the acquisition. The on-disk cache
		// agrees -- a file named "%.10x" of the block. So a SEEK_KEY at an arbitrary
		// mid-VOB block MISSES and RE-ACQUIRES the key: on a drive with no region
		// set that is a full statistical crack, seconds to minutes, on the thread
		// that feeds the core. That is what froze the machine at every chapter skip
		// (field report 2026-09-17, reproduced: the dvdcss cache gained a key file
		// per seek). Linear playback never tripped it, because lba == css_pos.
		//
		// libdvdread is the model: initAllCSSKeys() takes one key per title set
		// DOMAIN (VTS_nn_0, and VTS_nn_1 for all of parts 1..9), and DVDReadBlocks()
		// re-keys only when the FILE changes, at dvd_file->lb_start -- never at the
		// read offset. (This comment used to say "one key per VOB file". That was a
		// misreading, and it is issue #122.)
		if ((int)g_vobs[vi].key != cur_key)
		{
			key_ok  = (p_seek(css, (int)g_vobs[vi].key, DVDCSS_SEEK_KEY) >= 0);
			cur_key = (int)g_vobs[vi].key;
			// SEEK_KEY positions at the key block; a failed one leaves it unknown.
			css_pos = key_ok ? (int)g_vobs[vi].key : -1;
			if (!key_ok)
			{
				static int kf = 0;
				if (kf < 10) { kf++; css_log("no title key for VOB @%u (block %u): %s", g_vobs[vi].start, g_vobs[vi].key, p_error ? p_error(css) : "?"); }
			}
		}
		// ⚠ The verdict must be LATCHED across calls, not recomputed per read. It
		// used to be a local set on the failing read only, while the selection was
		// still advanced -- so the NEXT sequential read skipped this block entirely
		// and decrypted with a key that had never been obtained, turning a raw-read
		// fallback into garbage for the rest of the VOB.
		if (!key_ok) decrypt = 0;   // no key -> read raw rather than corrupt

		// Position within the VOB. Never SEEK_KEY here.
		if ((int)lba != css_pos)
		{
			if (p_seek(css, (int)lba, DVDCSS_NOFLAGS) < 0)
			{
				static int sf = 0;
				if (sf < 10) { sf++; css_log("seek %u failed: %s", lba, p_error ? p_error(css) : "?"); }
				css_pos = -1; cur_key = -1; key_ok = 0; return -1;
			}
		}
	}
	else
	{
		// Filesystem/IFO sector: raw positioning, NEVER decrypt (would corrupt it).
		//
		// ★ And stop at the next VOB (issue #147). The VOB branch above clamps at a
		// VOB's END; this one must clamp at the next VOB's START, or a read that
		// begins in an IFO carries the VOB's head out raw -- undecrypted, and never
		// scanned by first_scrambled() (vi < 0). The core never asks for such a
		// window, but the read-ahead does: after the core's IFO read it runs on in
		// 32-sector bursts, and on "Queen - On Fire" the burst at 5768 covered
		// 5779..5799 of VTS_01_0.VOB -- 20 scrambled packs in the ring, served to the
		// core as a hit, past css_detect's 16-pack latch: CSS ENCRYPTED and mute,
		// from the first menu, on a disc that decrypts fine.
		uint32_t next_vob = next_vob_start(lba);
		if (lba + count > next_vob) count = next_vob - lba;
		if ((int)lba != css_pos)
		{
			if (p_seek(css, (int)lba, DVDCSS_NOFLAGS) < 0)
			{
				static int sf2 = 0;
				if (sf2 < 10) { sf2++; css_log("seek %u failed: %s", lba, p_error ? p_error(css) : "?"); }
				css_pos = -1; return -1;
			}
		}
		cur_key = -1;
		key_ok  = 0;
	}

	int n = p_read(css, buf, (int)count, decrypt ? DVDCSS_READ_DECRYPT : DVDCSS_NOFLAGS);
	if (n < 0)
	{
		static int rf = 0;
		if (rf < 10) { rf++; css_log("read %u@%u failed: %s", count, lba, p_error ? p_error(css) : "?"); }
		css_pos = -1;
		return -1;
	}
	css_pos = (int)(lba + n);

	// A VOB sector handed back still scrambled -- by the DECRYPT path (zero key) or
	// the raw fallback (no key) alike. See heal_key().
	if (vi >= 0)
	{
		int j = first_scrambled((const uint8_t *)buf, n);
		if (j >= 0)
		{
			if (!g_vobs[vi].heal_tried && heal_key(vi, lba + (uint32_t)j))
			{
				// Re-read what was still scrambled, with the proven key.
				if (p_seek(css, (int)(lba + j), DVDCSS_NOFLAGS) >= 0 &&
				    p_read(css, (uint8_t *)buf + (size_t)j * 2048, n - j, DVDCSS_READ_DECRYPT) == n - j)
				{
					css_pos = (int)(lba + n);
					return n;
				}
				css_pos = -1;
				return j > 0 ? j : -1;
			}
			for (int i = j; i < n; i++)
				if (is_scrambled_sector((const uint8_t *)buf + (size_t)i * 2048)) g_residual++;
		}
	}
	return n;
}

// Slow-read trace, ALWAYS on (unlike the HIL-only seek trace above): a read over
// SLOW_READ_MS is exactly what a user reports as a playback hitch -- a layer
// change, a drive re-spin, a scratch being retried -- and this thread is the one
// that feeds the core, so the stall reaches the picture. Rate-limited so a bad
// disc cannot fill /tmp.
#define SLOW_READ_MS  100
#define SLOW_READ_MAX 200
static int slow_read_n = 0;

static long ms_since(const struct timespec *t0)
{
	struct timespec t1;
	clock_gettime(CLOCK_MONOTONIC, &t1);
	return (t1.tv_sec - t0->tv_sec) * 1000L + (t1.tv_nsec - t0->tv_nsec) / 1000000L;
}

// ---------------------------------------------------------------------------
// HIL fault injection (never on a normal install): with /media/fat/dvd_hil present,
// /media/fat/dvd_fault_lbas lists LBAs (whitespace-separated, decimal) that read as
// a drive error, read at mount. Lets the rig prove the IFO/BUP mirror on a sound
// disc. Modelled as a block device fails: a command whose first sector is listed
// fails; one that reaches a listed sector later comes back short.
#define MAX_FAULT 64
static uint32_t g_fault[MAX_FAULT];
static int g_nfault = 0;

static void fault_arm(int on)
{
	g_nfault = 0;
	if (!on) return;
	FILE *f = fopen("/media/fat/dvd_fault_lbas", "r");
	if (!f) return;
	unsigned v;
	while (g_nfault < MAX_FAULT && fscanf(f, "%u", &v) == 1) g_fault[g_nfault++] = v;
	fclose(f);
	if (g_nfault) css_log("HIL: %d LBAs will read as drive errors (dvd_fault_lbas)", g_nfault);
}

// One read of the source: libdvdcss (one key domain), or the raw drive.
static int src_chunk(void *buf, uint32_t lba, uint32_t count)
{
	for (int i = 0; i < g_nfault; i++)
		if (g_fault[i] >= lba && g_fault[i] < lba + count)
		{
			if (g_fault[i] == lba) return -1;
			count = g_fault[i] - lba;
		}
	if (raw_fd >= 0) return raw_rd(raw_fd, lba, buf, (int)count);
	return css_read_chunk(buf, lba, count);
}

// The twin of `lba` if it lies in a mirrored IFO or BUP; returns the pair's slot,
// or -1. A VOB sector never has one (the pairs hold no VOB extent).
static int pair_twin(uint32_t lba, uint32_t *twin, int *in_bup)
{
	for (int i = 0; i < MAX_IFO_SETS; i++)
	{
		if (!g_ifo[i].ok) continue;
		if (lba >= g_ifo[i].ifo && lba < g_ifo[i].ifo + g_ifo[i].ifo_nsec)
		{ *twin = g_ifo[i].bup + (lba - g_ifo[i].ifo); *in_bup = 0; return i; }
		if (lba >= g_ifo[i].bup && lba < g_ifo[i].bup + g_ifo[i].bup_nsec)
		{ *twin = g_ifo[i].ifo + (lba - g_ifo[i].bup); *in_bup = 1; return i; }
	}
	return -1;
}

static int mir_find(uint32_t lba)
{
	for (int i = 0; i < g_nmir; i++) if (g_mir[i].lba == lba) return i;
	return -1;
}

static void mir_add(uint32_t lba, int dead)
{
	if (g_nmir < MAX_MIRROR) { g_mir[g_nmir].lba = lba; g_mir[g_nmir].dead = (uint8_t)dead; g_nmir++; return; }
	if (!g_mir_full++) css_log("ifo: %d bad IFO/BUP sectors remembered -- later ones are re-probed", MAX_MIRROR);
}

// Does [lba, lba+count) touch a mirrored IFO or BUP?
static int pair_overlap(uint32_t lba, uint32_t count)
{
	for (int i = 0; i < MAX_IFO_SETS; i++)
	{
		if (!g_ifo[i].ok) continue;
		if (lba < g_ifo[i].ifo + g_ifo[i].ifo_nsec && g_ifo[i].ifo < lba + count) return 1;
		if (lba < g_ifo[i].bup + g_ifo[i].bup_nsec && g_ifo[i].bup < lba + count) return 1;
	}
	return 0;
}

// Stop a read short of the next sector already known to be bad, so a window never
// sends the drive back to it.
static uint32_t mir_clamp(uint32_t lba, uint32_t count)
{
	for (int i = 0; i < g_nmir; i++)
		if (g_mir[i].lba > lba && g_mir[i].lba < lba + count) count = g_mir[i].lba - lba;
	return count;
}

// One sector of a mirrored pair: from itself, else from its twin. 1, or -1 when
// neither copy can be read.
static int pair_sector(uint8_t *buf, uint32_t lba, uint32_t twin, int slot, int in_bup)
{
	int r = mir_find(lba);
	if (r >= 0 && g_mir[r].dead) return -1;               // both known unreadable
	if (r < 0 && src_chunk(buf, lba, 1) == 1) return 1;   // itself, first time round
	int rt = mir_find(twin);
	if (rt >= 0 && g_mir[rt].dead) { if (r < 0) mir_add(lba, 1); return -1; }
	if (src_chunk(buf, twin, 1) == 1)
	{
		if (r < 0)
		{
			mir_add(lba, 0);
			if (!(g_ifo[slot].logged & 1))
			{
				char nm[16];
				ifo_set_name(slot, nm, sizeof(nm));
				css_log("ifo: %s.%s sector %u unreadable -- served from %s.%s", nm,
				        in_bup ? "BUP" : "IFO", lba - (in_bup ? g_ifo[slot].bup : g_ifo[slot].ifo),
				        nm, in_bup ? "IFO" : "BUP");
				g_ifo[slot].logged |= 1;
			}
		}
		return 1;
	}
	if (r >= 0 && src_chunk(buf, lba, 1) == 1) return 1;  // the twin went bad instead
	// Neither copy: remember BOTH sides, so a read from either costs no drive time.
	if (r < 0) mir_add(lba, 1);
	else       g_mir[r].dead = 1;
	if (rt < 0) mir_add(twin, 1);
	else        g_mir[rt].dead = 1;
	if (!(g_ifo[slot].logged & 2))
	{
		char nm[16];
		ifo_set_name(slot, nm, sizeof(nm));
		css_log("ifo: %s sector %u unreadable in BOTH .IFO and .BUP", nm,
		        lba - (in_bup ? g_ifo[slot].bup : g_ifo[slot].ifo));
		g_ifo[slot].logged |= 2;
	}
	return -1;
}

// Serve EXACTLY `count` sectors, or fail outright.
//
// ⚠ Main's readA/readB (integration steps 8/9) set buffer_lba = lba on ANY
// positive return, and the hit test then serves all buf_n sectors of the window.
// So a short return does not mean "the rest is unread" to Main -- it means the
// tail of buffer[disk] still holds the PREVIOUS window's sectors, which are then
// handed to the core as if they were these. css_read_chunk() returns short at
// every VOB edge (one read must not span two title keys, nor raw sectors and
// scrambled ones -- issue #147), and a DVD's VOB parts
// are 524287 sectors -- odd -- so an 8-sector window almost never lines up with
// one: every linear crossing of a 1 GB VTS_xx_N.VOB boundary used to feed the
// decoder up to 7 stale sectors. So: keep reading, one key domain at a time, and
// zero-fill only what genuinely cannot be read (the dvd_vcd / dvd_cdda contract).
// Only a failure on the FIRST sector is reported as a failure, so Main retries
// the window instead of caching a hole at its head.
//
// This is the read-ahead worker's SOURCE (dvd_readahead.h's contract is exactly
// the one above). While the worker runs, it is the only caller: every libdvdcss /
// drive handle in this file is then touched by that one thread.
static int css_src_read(void *buf, uint32_t lba, uint32_t count)
{
	if (src_cdda) return dvd_cdda_read(buf, lba, count);
	if (!css && raw_fd < 0) return -1;                  // raw_fd: the no-libdvdcss fallback

	struct timespec t0;
	clock_gettime(CLOCK_MONOTONIC, &t0);

	uint8_t *p = (uint8_t *)buf;
	uint32_t done = 0;
	int chunks = 0;
	int walk = 0;   // a read inside an IFO/BUP pair failed: go sector by sector
	while (done < count)
	{
		uint32_t at = lba + done, twin = 0;
		uint8_t *q = p + (size_t)done * 2048;
		int in_bup = 0, slot = pair_twin(at, &twin, &in_bup);
		int n;
		if (slot >= 0 && (walk || mir_find(at) >= 0))
			n = pair_sector(q, at, twin, slot, in_bup);   // a known-bad sector, or the walk
		else if (walk)
			n = src_chunk(q, at, 1);
		else
		{
			uint32_t want = mir_clamp(at, count - done);
			n = src_chunk(q, at, want);
			if (n <= 0 && pair_overlap(at, want))
			{
				// The command failed somewhere in it, and it touches an IFO or BUP.
				// Find out where, one sector at a time, serving a bad pair sector
				// from its twin. Anything else failing ends the window as before.
				walk = 1;
				n = slot >= 0 ? pair_sector(q, at, twin, slot, in_bup) : src_chunk(q, at, 1);
			}
		}
		chunks++;
		if (n <= 0)
		{
			if (done == 0) return -1;
			memset(p + (size_t)done * 2048, 0, (size_t)(count - done) * 2048);
			static int zf = 0;
			if (zf < 10) { zf++; css_log("read %u+%u: sectors %u.. unreadable, zero-filled", lba, count, lba + done); }
			done = count;
			break;
		}
		done += (uint32_t)n;
	}

	long ms = ms_since(&t0);
	if (ms >= SLOW_READ_MS && slow_read_n < SLOW_READ_MAX)
	{
		slow_read_n++;
		int vi = vob_index(lba);
		if (vi >= 0)
			css_log("slow read %u+%u: %ld ms (vob@%u rbn %u, %d chunk%s)", lba, count, ms,
			        g_vobs[vi].start, lba - g_vobs[vi].start, chunks, chunks == 1 ? "" : "s");
		else
			css_log("slow read %u+%u: %ld ms (not a VOB)", lba, count, ms);
	}
	return (int)done;
}

// Main's read hook (integration steps 8/9). With the read-ahead running this is a
// non-blocking copy out of its ring -- step 48 has already checked the window is
// there, so readA never misses; readB (Main's own one-window prefetch) may, and a
// miss there just leaves Main's window invalid for readA to fill later. Without it
// (the worker failed to start) the source is read synchronously, as before.
int dvd_css_read(void *buf, uint32_t lba, uint32_t count)
{
	if (dvd_ra_active()) return dvd_ra_read(buf, lba, count);
	return css_src_read(buf, lba, count);
}

void (*dvd_css_opened)(int (*rd)(void *buf, uint32_t lba, uint32_t count)) = 0;

static void css_ra_start(void)
{
	uint64_t sz = dvd_css_size();
	if (dvd_css_opened && !src_cdda) dvd_css_opened(css_src_read);
	if (sz) dvd_ra_start(css_src_read, (uint32_t)((sz + 2047) / 2048));
}

void dvd_css_close(void)
{
	dvd_ra_stop();   // FIRST: the worker owns the handles closed below
	if (src_cdda) { dvd_cdda_close(); src_cdda = 0; }
	if (css && p_close) p_close(css);
	if (raw_fd >= 0) close(raw_fd);
	if (sec_close) sec_close();
	sec_rd = 0;
	sec_close = 0;
	css = NULL;
	raw_fd = -1;
	raw_rd = raw_read10;   // a plain image swapped it; the next source may be the drive
	css_pos = -1;
	cur_key = -1;
	key_ok  = 0;
	g_nvobs = 0;
	css_size = 0;
	warn_until = 0;
}
