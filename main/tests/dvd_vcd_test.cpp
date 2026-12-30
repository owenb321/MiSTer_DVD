// dvd_vcd_test.cpp — host-side tests for the physical VCD/SVCD source.
//
// dvd_vcd_probe() (the ISO9660 directory walk, same shape as dvd_video_probe())
// and dvd_vcd_open()'s track selection are exercised against a faked drive fd,
// the same technique dvd_phys_test.cpp uses for the optical drive; dvd_vcd_read()'s
// byte assembly is checked against a synthetic disc where every byte is a pure
// function of (disc LBA, offset), so a wrong burst, offset or track-edge overrun
// shows up as a specific wrong byte rather than "the picture is wrong" -- the
// same instrument the parked feature/cdda-physical branch's dvd_cdda_test.cpp
// used for the analogous CD-DA mapping.
//
// Built and run by main/tests/run_tests.sh, which auto-discovers *_test.cpp.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
// These must come in BEFORE the open()/ioctl() macros below -- fcntl.h's
// open() takes a variadic third argument, so a two-argument macro is a hard
// error there, same rule as dvd_phys_test.cpp.
#include <fcntl.h>
#include <sys/ioctl.h>
#include <linux/cdrom.h>
#include <scsi/sg.h>

static int fail = 0;
static void check(const char *what, long long got, long long want)
{
	if (got != want) { printf("  FAIL %-46s got %lld want %lld\n", what, got, want); fail = 1; }
	else               printf("  ok   %-46s %lld\n", what, got);
}

// ---------------------------------------------------------------- fake drive
// One PVD/root sector for dvd_vcd_probe()'s READ(10)s, one TOC for
// dvd_vcd_open()'s CDROMREADTOC* calls. A single fd sees both kinds of
// request, exactly as a real /dev/srN would.

static uint8_t  fake_root[2048];
static int      fake_root_lba = 0;
static uint32_t fake_root_len = 2048;      // bytes; drives dvd_vcd_probe()'s sector-count walk
static uint8_t  fake_root2[2048];          // served at fake_root_lba+1, for the 2-sector arm
static int      fake_root2_valid = 0;
static struct cdrom_tochdr fake_hdr;
static struct { int trk, lba, ctrl; } fake_toc[8];
static int      fake_ntoc = 0;
static int      fake_leadout = 0;

// dvd_vcd.cpp/dvd_vcd_detect.cpp pass real POINTERS as the third ioctl
// argument (sg_io_hdr*, cdrom_tochdr*, cdrom_tocentry*) -- unlike
// dvd_phys_test.cpp's fake, which only ever sees 0. void* accepts all of
// them without a cast at the call site.
#define ioctl(fd, req, arg) test_ioctl(fd, req, arg)

static int test_ioctl(int, unsigned long req, void *arg)
{
	if (req == SG_IO)
	{
		struct sg_io_hdr *io = (struct sg_io_hdr *)arg;
		uint8_t *cdb = (uint8_t *)io->cmdp;
		if (cdb[0] != 0x28) return -1;   // only READ(10) is faked here
		uint32_t lba = ((uint32_t)cdb[2] << 24) | (cdb[3] << 16) | (cdb[4] << 8) | cdb[5];
		uint8_t *dst = (uint8_t *)io->dxferp;
		if (lba == 16)
		{
			memset(dst, 0, 2048);
			memcpy(dst + 1, "CD001", 5);
			dst[158] = fake_root_lba & 0xFF; dst[159] = (fake_root_lba >> 8) & 0xFF;
			dst[160] = (fake_root_lba >> 16) & 0xFF; dst[161] = (fake_root_lba >> 24) & 0xFF;
			dst[166] = fake_root_len & 0xFF; dst[167] = (fake_root_len >> 8) & 0xFF;
			dst[168] = (fake_root_len >> 16) & 0xFF; dst[169] = (fake_root_len >> 24) & 0xFF;
			return 0;
		}
		if ((int)lba == fake_root_lba) { memcpy(dst, fake_root, 2048); return 0; }
		if (fake_root2_valid && (int)lba == fake_root_lba + 1)
		{ memcpy(dst, fake_root2, 2048); return 0; }
		return -1;
	}
	if (req == CDROMREADTOCHDR)
	{
		*(struct cdrom_tochdr *)arg = fake_hdr;
		return 0;
	}
	if (req == CDROMREADTOCENTRY)
	{
		struct cdrom_tocentry *e = (struct cdrom_tocentry *)arg;
		if (e->cdte_track == CDROM_LEADOUT)
		{ e->cdte_addr.lba = fake_leadout; return 0; }
		for (int i = 0; i < fake_ntoc; i++)
			if (fake_toc[i].trk == e->cdte_track)
			{ e->cdte_addr.lba = fake_toc[i].lba; e->cdte_ctrl = fake_toc[i].ctrl; return 0; }
		return -1;
	}
	return -1;
}

// dvd_cdi_probe() names a CD-i disc through dvd_mountname_from_pvd(); this test
// never reaches it (dvd_cdi_test.cpp does, with the real module), so a stub.
int dvd_mountname_from_pvd(const uint8_t *, char *out, size_t n) { if (n) out[0] = 0; return 0; }
#include "dvd_vcd_detect.cpp"

// ------------------------------------------------------------ dvd_vcd_open()/read()
// dvd_vcd_open() finds its own drive and opens its own fd (mirroring
// dvd_css_open()'s shape), so both are faked here: find_vcd_device() is the
// module's declared test seam (like read_frames below), and open() is
// macro-substituted so the fd it gets back is the same token test_ioctl()
// already answers for.
static int fake_drive_present = 1;
static int find_vcd_device(char *out, int outsz)
{
	if (!fake_drive_present) return 0;
	snprintf(out, outsz, "/dev/sr0");
	return 1;
}
#define open(path, flags) test_open(path, flags)
static int test_open(const char *, int) { return 7; }

// A synthetic disc: every byte is a pure function of (disc LBA, offset), so
// any byte of the virtual image can be checked against the sector it MUST
// have come from.
#include "dvd_vcd.h"
static uint8_t disc_byte(int lba, int off)
{
	// a real 12-byte CD sync: the source tells a READ frame from a refused
	// (zero-filled) one by it
	if (off < 12) return (off == 0 || off == 11) ? 0x00 : 0xFF;
	return (uint8_t)((lba * 7u + off * 31u + (off >> 8) * 13u) & 0xFF);
}
static int g_frames_read = 0, g_max_burst = 0, g_reads = 0;
// The drive's blank frames (sync + header right, the rest zero, GOOD status):
//   g_blank_lba / g_blank_left  that LBA reads blank for the next N reads that cover it
//   g_blank_start               that LBA reads blank whenever a read STARTS at it
//   g_blank_lo..hi              every LBA in the range reads blank, always (a real
//                               blank stretch the re-read must give up on)
static int g_blank_lba = -1, g_blank_left = 0, g_blank_start = -1;
static int g_blank_lo = -1, g_blank_hi = -1;
// REFUSED frames, which the real read_frames() zero-fills sync and all:
//   g_fail_lba / g_fail_left    that LBA is refused by the next N reads that cover it
//                               (-1 left = always)
//   g_refuse_from               from this read on (1-based), every frame is refused
static int g_fail_lba = -1, g_fail_left = 0, g_refuse_from = 0;
// The rig's stuck drive: frames in [g_stuck_lo, g_stuck_hi] read blank until a respin.
static int g_stuck_lo = -1, g_stuck_hi = -1, g_respins = 0;
static int g_stuck_wit = 0;     // the witness is stuck too, until the respin
static int g_wit_blank = 1;     // the witness (below) reads blank
static int drive_respin(void)
{
	g_respins++;
	g_stuck_lo = g_stuck_hi = -1;
	if (g_stuck_wit) g_wit_blank = 0;
	return 0;
}
// The witness (VCD_WITNESS: span LBA 200, so 216, read from 215). g_wit_blank: it is
// stuck like the frames in question, as on the rig; a respin cures it with them.
static int g_wits = 0;
static int read_frames(int lba, int count, uint8_t *dst)
{
	int wit = lba == 215 && count == 2;
	if (wit) g_wits++; else g_reads++;
	g_frames_read += count;
	if (count > g_max_burst) g_max_burst = count;
	for (int i = 0; i < count; i++)
	{
		int l = lba + i;
		int blank = (l >= g_blank_lo && l <= g_blank_hi) ||
		            (l >= g_stuck_lo && l <= g_stuck_hi) ||
		            (l == g_blank_start && i == 0) || (wit && i && g_wit_blank);
		if (l == g_blank_lba && g_blank_left > 0) { g_blank_left--; blank = 1; }
		int refused = g_refuse_from && g_reads >= g_refuse_from;
		if (l == g_fail_lba && g_fail_left) { refused = 1; if (g_fail_left > 0) g_fail_left--; }
		for (int o = 0; o < DVD_VCD_RAW; o++)
			dst[(size_t)i * DVD_VCD_RAW + o] = refused ? 0 : (blank && o >= 16) ? 0 : disc_byte(l, o);
	}
	return 0;
}
// ---- the track-table upload seam: what the core would receive (index 250) ----
static uint8_t  up_blob[16 + 8 * 128];
static uint32_t up_len = 0;
static int      up_index = -1, up_sends = 0;
void user_io_set_index(unsigned char i)             { up_index = i; }
void user_io_set_download(unsigned char, int = 0)   {}
void user_io_file_tx_data(const uint8_t *a, uint32_t n)
{
	if (n <= sizeof(up_blob)) { memcpy(up_blob, a, n); up_len = n; }
	up_sends++;
}
#define DVD_LIN_TOC_LOG_PATH "/dev/null"
#include "dvd_lin_toc.cpp"

// Send whatever is pending and decode it as the core would: "start,start,..."
// with every entry a track start (flags 1) and no rate, else "BAD". Returns the
// entry count, 0 when nothing went out, -1 for a blob that is not a VCD table.
static int toc_sent(char *out, int cap, uint32_t *total)
{
	int before = up_sends;
	out[0] = 0;
	dvd_lin_toc_service();
	if (up_sends == before) return 0;
	if (up_index != 250 || up_len < 16 || memcmp(up_blob, "CDTC", 4) ||
	    up_blob[4] != 2 || up_blob[5] != 2) return -1;
	int n = up_blob[6] | (up_blob[7] << 8);
	if (up_len != 16u + 8u * n) return -1;
	*total = up_blob[8] | (up_blob[9] << 8) | (up_blob[10] << 16) | ((uint32_t)up_blob[11] << 24);
	int o = 0;
	for (int i = 0; i < n; i++)
	{
		const uint8_t *e = up_blob + 16 + 8 * i;
		uint32_t st = e[0] | (e[1] << 8) | (e[2] << 16) | ((uint32_t)e[3] << 24);
		int ok = e[4] == 0 && e[5] == 0 && e[6] == 1;
		o += snprintf(out + o, cap - o, "%s%s", i ? "," : "", ok ? "" : "BAD");
		if (ok) o += snprintf(out + o, cap - o, "%u", st);
	}
	return n;
}

#define DVD_VCD_TEST 1
#define VCD_FIRST_PAUSE_MS 0
#include "dvd_vcd.cpp"
#include "dvd_readahead.cpp"

// ---------------------------------------------------------------- ISO9660 helpers

// Write one root-directory record for `name` (a movie-data marker directory)
// into fake_root at `off`, returning the next free offset. Mirrors the real
// on-disc record shape dvd_vcd_probe() walks: length byte, flags at +25
// (bit 1 = directory), name length at +32, name at +33.
static uint32_t put_dir(uint32_t off, const char *name)
{
	uint8_t nlen = (uint8_t)strlen(name);
	uint8_t rlen = 33 + nlen + (nlen % 2 == 0 ? 1 : 0);   // padded to even, like real ISO9660
	fake_root[off] = rlen;
	fake_root[off + 25] = 0x02;   // directory flag
	fake_root[off + 32] = nlen;
	memcpy(fake_root + off + 33, name, nlen);
	return off + rlen;
}

int main(void)
{
	// ============================================================ dvd_vcd_probe
	printf("=== dvd_vcd_probe ===\n");

	memset(fake_root, 0, sizeof(fake_root));
	fake_root_lba = 100;
	uint32_t p = 0;
	p = put_dir(p, "VCD");
	p = put_dir(p, "MPEGAV");
	p = put_dir(p, "SEGMENT");
	check("[1] VCD 2.0 root (MPEGAV present)", dvd_vcd_probe(7), 1);

	memset(fake_root, 0, sizeof(fake_root));
	p = 0;
	p = put_dir(p, "SVCD");
	p = put_dir(p, "MPEG2");
	p = put_dir(p, "EXT");
	check("[2] SVCD root (MPEG2 present)", dvd_vcd_probe(7), 1);

	memset(fake_root, 0, sizeof(fake_root));
	p = 0;
	p = put_dir(p, "VIDEO_TS");   // a DVD-Video disc, not VCD/SVCD
	check("[3] DVD-Video root has neither marker", dvd_vcd_probe(7), 0);

	memset(fake_root, 0, sizeof(fake_root));
	p = 0;
	p = put_dir(p, "VCD");   // metadata only, no MPEGAV -- e.g. a truncated rip
	check("[4] VCD/ alone (no MPEGAV) is not enough", dvd_vcd_probe(7), 0);

	// Not ISO9660 at all: no CD001 signature.
	memset(fake_root, 0, sizeof(fake_root));
	check("[5] no CD001 signature", dvd_vcd_probe(99), 0);

	// The marker sits in the SECOND root sector -- proves the multi-sector
	// walk (root_len > one sector -> nsec > 1), not just a single lucky read.
	memset(fake_root, 0, sizeof(fake_root));   // sector 0: unrelated entries only
	p = 0;
	p = put_dir(p, "VCD");
	p = put_dir(p, "SEGMENT");
	memset(fake_root2, 0, sizeof(fake_root2));
	put_dir(0, "MPEGAV");                       // sector 1: the marker
	fake_root_lba = 100;
	fake_root_len = 2048 + 1;                   // one byte into a second sector
	fake_root2_valid = 1;
	check("[6] marker found in the SECOND root sector", dvd_vcd_probe(7), 1);
	fake_root2_valid = 0;
	fake_root_len = 2048;                       // restore for the arms below

	// ============================================================ dvd_vcd_open
	printf("=== dvd_vcd_open: track selection ===\n");

	// [7] a single data track, the ordinary case.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 1;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0, CDROM_DATA_TRACK };
	fake_leadout = 34500;   // ~7 minutes, a plausible VCD length
	check("[7] single-track open succeeds",  dvd_vcd_open(), 0);
	check("[7a] picks track 1",              g_trk.num, 1);
	check("[7b] starts at LBA 0",            g_trk.lba, 0);
	check("[7c] length runs to the leadout", g_trk.len, fake_leadout);
	check("[7d] dvd_vcd_active()",           dvd_vcd_active(), 1);
	check("[7e] size = len*2352",            (long long)dvd_vcd_size(),
	      (long long)fake_leadout * DVD_VCD_RAW);
	dvd_vcd_close();
	check("[7f] closed",                     dvd_vcd_active(), 0);

	// [7g] a CD-i film's start (dvd_vcd_set_start): served from there, the end kept,
	// and used once -- the next open (another disc) starts at its track again.
	dvd_vcd_set_start(4249);
	check("[7g] open with a start hint",     dvd_vcd_open(), 0);
	check("[7g] starts at the hint",         g_trk.lba, 4249);
	check("[7g] ...ends at the leadout",     g_trk.lba + g_trk.len, fake_leadout);
	check("[7g] size shrinks to match",      (long long)dvd_vcd_size(),
	      (long long)(fake_leadout - 4249) * DVD_VCD_RAW);
	dvd_vcd_close();
	check("[7h] the hint is used once",      dvd_vcd_open() == 0 && g_trk.lba == 0, 1);
	dvd_vcd_close();
	dvd_vcd_set_start(fake_leadout);
	check("[7i] a hint past the span: ignored", dvd_vcd_open() == 0 && g_trk.lba == 0 && g_trk.len == fake_leadout, 1);
	dvd_vcd_close();

	// [8] data track first, CD-DA audio tracks after: length must stop at the
	// NEXT track, never run into the audio.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 3;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,     CDROM_DATA_TRACK };
	fake_toc[fake_ntoc++] = { 2, 20000, 0 };            // CD-DA
	fake_toc[fake_ntoc++] = { 3, 40000, 0 };            // CD-DA
	fake_leadout = 60000;
	check("[8] hybrid disc open succeeds",  dvd_vcd_open(), 0);
	check("[8a] picks the data track",      g_trk.num, 1);
	check("[8b] stops at the NEXT track",   g_trk.len, 20000);
	dvd_vcd_close();

	// [8c] TWO CONSECUTIVE data tracks -- the shape a real burned VCD/SVCD
	// test disc actually measured: a short filesystem track followed by the
	// track holding the MPEG payload, one continuous LBA space. The span
	// must run PAST track 1 into track 2 and on to the leadout, not stop at
	// track 2's start the way arm [8]'s hybrid (CD-DA) case correctly does.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 2;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,    CDROM_DATA_TRACK };   // filesystem, 1275 sectors
	fake_toc[fake_ntoc++] = { 2, 1275, CDROM_DATA_TRACK };   // the video payload
	fake_leadout = 256719;
	check("[8c] two-data-track open succeeds",      dvd_vcd_open(), 0);
	check("[8d] still picks track 1's start",       g_trk.lba, 0);
	check("[8e] span runs PAST track 2 to the leadout, not track 2's start",
	      g_trk.len, 256719);
	dvd_vcd_close();

	// [8f] three consecutive data tracks, then a trailing CD-DA track: the
	// walk must keep going through EVERY data track and stop at the first
	// non-data one, not just the immediate next track.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 4;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,     CDROM_DATA_TRACK };
	fake_toc[fake_ntoc++] = { 2, 1000,  CDROM_DATA_TRACK };
	fake_toc[fake_ntoc++] = { 3, 30000, CDROM_DATA_TRACK };
	fake_toc[fake_ntoc++] = { 4, 55000, 0 };                 // CD-DA
	fake_leadout = 70000;
	check("[8g] three-data-track open succeeds", dvd_vcd_open(), 0);
	check("[8h] span stops at the CD-DA track, past two data-track joins",
	      g_trk.len, 55000);
	dvd_vcd_close();

	// [9] the data track is NOT track 1 -- the first DATA track, wherever it
	// sits, is what gets played; its length still stops at the FOLLOWING
	// track regardless of that track's own type.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 3;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,     0 };                 // CD-DA (ignored)
	fake_toc[fake_ntoc++] = { 2, 5000,  CDROM_DATA_TRACK };  // the one played
	fake_toc[fake_ntoc++] = { 3, 45000, 0 };
	fake_leadout = 60000;
	check("[9] finds a non-first data track", dvd_vcd_open(), 0);
	check("[9a] picks track 2",               g_trk.num, 2);
	check("[9b] length to track 3, not track 1's span", g_trk.len, 40000);
	dvd_vcd_close();

	// [10] the data track is the LAST track -- length runs to the leadout.
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 2;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,     0 };
	fake_toc[fake_ntoc++] = { 2, 5000,  CDROM_DATA_TRACK };
	fake_leadout = 50000;
	check("[10] last-track open succeeds", dvd_vcd_open(), 0);
	check("[10a] picks track 2",           g_trk.num, 2);
	check("[10b] length to the leadout",   g_trk.len, 45000);
	dvd_vcd_close();

	// [11] no data track at all (a plain audio CD reaching this far would be
	// a dvd_phys.cpp dispatch bug, but this module must refuse it too).
	memset(&fake_hdr, 0, sizeof(fake_hdr));
	fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 2;
	fake_ntoc = 0;
	fake_toc[fake_ntoc++] = { 1, 0,     0 };
	fake_toc[fake_ntoc++] = { 2, 20000, 0 };
	fake_leadout = 50000;
	check("[11] no data track is refused", dvd_vcd_open(), -1);
	check("[11a] not left open",           dvd_vcd_active(), 0);

	// ============================================================ track stops
	printf("=== track stops: a multi-track span's table (docs/vcd_svcd.md) ===\n");
	{
		char got[256];
		uint32_t total = 0;
		dvd_lin_toc_ent ent[8];

		// [16] the pure rule: track 1 (the filesystem) merges into the first movie;
		// tracks 3.. each add a stop at sector x 2352 / 2048, floored.
		int four[] = { 0, 1275, 30000, 60000 };
		check("[16] four tracks: three stops", dvd_vcd_toc_entries(four, 4, 70000, ent), 3);
		check("[16a] the first at the span's start", ent[0].start, 0);
		check("[16b] track 3 at 30000 x 2352 / 2048", ent[1].start, 34453);
		check("[16c] track 4 at 60000 x 2352 / 2048", ent[2].start, 68906);
		check("[16d] every stop a start, no rate",
		      ent[0].rec && ent[1].rec && ent[2].rec && !ent[0].blk10 && !ent[1].blk10 && !ent[2].blk10, 1);
		int two[] = { 0, 1275 };
		check("[16e] filesystem + one movie: no table", dvd_vcd_toc_entries(two, 2, 70000, ent), 0);
		int unsorted[] = { 0, 1275, 60000, 30000 };
		check("[16f] out of order: refused", dvd_vcd_toc_entries(unsorted, 4, 70000, ent), 0);
		int past[] = { 0, 1275, 70000 };
		check("[16g] a start at the span's end: refused", dvd_vcd_toc_entries(past, 3, 70000, ent), 0);
		int offset[] = { 5, 1275, 30000 };
		check("[16h] a first start not at 0: refused", dvd_vcd_toc_entries(offset, 3, 70000, ent), 0);

		// [17] the drive: arm [8f]'s disc (three data tracks, then CD-DA) sends
		// its two movies' stops, kind 2, the span's total; the CD-DA track is not one.
		memset(&fake_hdr, 0, sizeof(fake_hdr));
		fake_hdr.cdth_trk0 = 1; fake_hdr.cdth_trk1 = 4;
		fake_ntoc = 0;
		fake_toc[fake_ntoc++] = { 1, 150,   CDROM_DATA_TRACK };
		fake_toc[fake_ntoc++] = { 2, 1150,  CDROM_DATA_TRACK };
		fake_toc[fake_ntoc++] = { 3, 30150, CDROM_DATA_TRACK };
		fake_toc[fake_ntoc++] = { 4, 55150, 0 };
		fake_leadout = 70000;
		dvd_lin_toc_service();                         // nothing stale in front
		check("[17] drive: three data tracks open", dvd_vcd_open(), 0);
		check("[17a] ...two stops go out", toc_sent(got, sizeof(got), &total), 2);
		check("[17b] ...at the span-relative track 3", strcmp(got, "0,34453"), 0);
		check("[17c] ...total = the span's blocks", total, (uint32_t)((55000ull * 2352 + 2047) / 2048));
		check("[17d] ...once", toc_sent(got, sizeof(got), &total), 0);
		dvd_vcd_close();

		// [17e] the same disc closed before the poll: its table never goes out.
		check("[17e] reopened", dvd_vcd_open(), 0);
		dvd_vcd_close();
		check("[17e] closed first: nothing sent", toc_sent(got, sizeof(got), &total), 0);

		// [17f] a CD-i film start: the tracks are not movies, so no stops.
		dvd_vcd_set_start(20000);
		check("[17f] with a CD-i start", dvd_vcd_open(), 0);
		check("[17f] ...no table", toc_sent(got, sizeof(got), &total), 0);
		dvd_vcd_close();

		// [17g] filesystem + one movie (arm [8c]'s shape): nothing to skip between.
		fake_hdr.cdth_trk1 = 2; fake_ntoc = 2; fake_leadout = 256719;
		check("[17g] two data tracks", dvd_vcd_open(), 0);
		check("[17g] ...no table", toc_sent(got, sizeof(got), &total), 0);
		dvd_vcd_close();

		// [18] a .cue span (dvd_vcd_set_tracks + dvd_vcd_open_source).
		int cue[] = { 0, 600, 9000, 20000 };
		dvd_vcd_set_tracks(cue, 4);
		check("[18] cue source opens", dvd_vcd_open_source(25000, read_frames, 0), 0);
		check("[18a] ...three stops", toc_sent(got, sizeof(got), &total), 3);
		check("[18b] ...at tracks 3 and 4", strcmp(got, "0,10335,22968"), 0);
		check("[18c] ...total", total, (uint32_t)((25000ull * 2352 + 2047) / 2048));
		dvd_vcd_close();
		check("[18d] the tracks are used once", dvd_vcd_open_source(25000, read_frames, 0), 0);
		check("[18d] ...the next source sends none", toc_sent(got, sizeof(got), &total), 0);
		dvd_vcd_close();
	}

	// ============================================================ dvd_vcd_read
	printf("=== dvd_vcd_read: byte assembly against a synthetic disc ===\n");
	{
		// This section scores the SOURCE's byte assembly, synchronously. A successful
		// dvd_vcd_open() above started the read-ahead worker, which would make
		// dvd_vcd_read a non-blocking ring copy; the ring has its own test.
		dvd_ra_stop();
		g_trk.num = 1; g_trk.lba = 200; g_trk.len = 20000;   // not at LBA 0 --
		                                                       // proves the offset
		                                                       // is genuinely used
		g_open = 1;
		g_scratch = (uint8_t *)malloc((size_t)16 /* VCD_BURST_MAX mirror */ * DVD_VCD_RAW);

		uint64_t size = dvd_vcd_image_size(&g_trk);

		int bad = 0, checked = 0;
		uint32_t starts[] = { 0, 1, 8, 16,
		                      (uint32_t)(size / 2048) - 8 };
		uint8_t win[8 * 2048];

		for (unsigned k = 0; k < sizeof(starts) / sizeof(starts[0]); k++)
		{
			uint32_t lba = starts[k];
			memset(win, 0xAA, sizeof(win));
			if (dvd_vcd_read(win, lba, 8) <= 0) { bad++; continue; }

			for (int i = 0; i < 8 * 2048; i++)
			{
				uint64_t b = (uint64_t)lba * 2048 + i;
				if (b >= size) break;
				int frame = (int)(b / DVD_VCD_RAW), off = (int)(b % DVD_VCD_RAW);
				uint8_t want = disc_byte(g_trk.lba + frame, off);
				checked++;
				if (win[i] != want)
				{
					if (bad < 5)
						printf("  ..byte %llu: got %02x want %02x\n",
						       (unsigned long long)b, win[i], want);
					bad++;
				}
			}
		}
		check("[12a] bytes checked (test is not vacuous)", checked > 50000, 1);
		check("[12b] every byte matches its source sector", bad, 0);

		// [12c] the cap itself, under a window big enough to need MORE than 16
		// frames if it were uncapped (40 blocks = 81920 B > 16*2352 = 37632 B).
		// g_scratch here is deliberately oversized (not the real VCD_BURST_MAX
		// allocation) so an uncapped mutant overruns nothing in THIS process --
		// the assertion below is what catches the missing clamp, not a crash.
		{
			free(g_scratch);
			g_scratch = (uint8_t *)malloc(64 * DVD_VCD_RAW);
			g_max_burst = 0;
			uint8_t bigwin[40 * 2048];
			int r = dvd_vcd_read(bigwin, 0, 40);
			check("[12g] a large request still succeeds", r > 0, 1);
			check("[12c] bursts never exceed the cap", g_max_burst <= 16, 1);
			free(g_scratch);
			g_scratch = (uint8_t *)malloc((size_t)16 * DVD_VCD_RAW);   // restore for below
		}

		// Past EOF must be refused, not served as garbage.
		check("[12d] past EOF is refused", dvd_vcd_read(win, (uint32_t)(size / 2048) + 8, 8), -1);

		// A window straddling the end must zero-fill the tail rather than
		// leave stale/garbage bytes past the last real byte.
		memset(win, 0xAA, sizeof(win));
		uint32_t last_lba = (uint32_t)((size - 1) / 2048);
		int r = dvd_vcd_read(win, last_lba, 8);
		check("[12e] a straddling-EOF read is still served", r > 0, 1);
		uint64_t last_b0 = (uint64_t)last_lba * 2048;
		uint64_t tail_off = size - last_b0;
		check("[12f] the byte just past EOF is zero-filled",
		      win[tail_off] == 0 ? 1 : 0, 1);

		// ======================================================== blank frames
		// [14] the drive's blank frames (VCD_BLANK_*). Window: 8 blocks at block 0,
		// i.e. disc frames 200..206 (g_trk.lba 200).
		{
			auto window_ok = [&](uint32_t lba0) {
				uint8_t w[8 * 2048];
				if (dvd_vcd_read(w, lba0, 8) != 8) return 0;
				for (int i = 0; i < 8 * 2048; i++)
				{
					uint64_t b = (uint64_t)lba0 * 2048 + i;
					if (w[i] != disc_byte(g_trk.lba + (int)(b / DVD_VCD_RAW), (int)(b % DVD_VCD_RAW)))
						return 0;
				}
				return 1;
			};

			g_reads = 0;
			check("[14a] a clean window is served", window_ok(0), 1);
			check("[14a] ...with no re-read", g_reads, 1);

			g_blank_lba = 203; g_blank_left = 1; g_reads = 0; g_respins = 0;
			check("[14b] a frame blank once is clean after a re-read", window_ok(0), 1);
			check("[14b] ...one re-read", g_reads, 2);
			check("[14b] ...and no respin", g_respins, 0);

			g_blank_lba = 203; g_blank_left = 3; g_reads = 0;
			check("[14c] blank three times: still healed", window_ok(0), 1);
			g_blank_lba = -1; g_blank_left = 0;

			// block 8 = byte 16384 = frame 6: this window's read starts at disc frame 206
			g_blank_start = 206; g_reads = 0;
			check("[14d] blank when a read STARTS at it: healed by a re-read one sector early",
			      window_ok(8), 1);
			g_blank_start = -1;

			// the rig's stuck drive: blank until a respin, which the source does once
			g_stuck_lo = 206; g_stuck_hi = 213; g_reads = 0; g_respins = 0; g_respin_off = 0;
			check("[14i] a stuck drive: respun, every frame served right", window_ok(8), 1);
			check("[14i] ...one respin", g_respins, 1);

			// a frame that is blank for good: served as read, after VCD_BLANK_TRIES
			g_blank_lo = g_blank_hi = 204; g_reads = 0; g_respins = 0; g_respin_off = 0;
			{
				uint8_t w[8 * 2048];
				check("[14e] a frame blank for good is still served", dvd_vcd_read(w, 0, 8), 8);
			}
			check("[14e] ...after exactly 3 re-reads", g_reads, 1 + 3);
			check("[14e] ...one respin", g_respins, 1);
			// that respin did not help: the next calls do not respin again
			{
				uint8_t w[8 * 2048];
				dvd_vcd_read(w, 0, 8);
			}
			check("[14j] a respin that did not help is not repeated next call", g_respins, 1);
			g_respin_off = 0;

			// the whole window blank: the re-reads of one call are capped. Block 8 =
			// frames 206..213, clear of the span's first frame (its own guard, [15]).
			g_blank_lo = 206; g_blank_hi = 213; g_reads = 0; g_respins = 0; g_respin_off = 0;
			{
				uint8_t w[8 * 2048];
				check("[14f] a blank window is still served", dvd_vcd_read(w, 8, 8), 8);
			}
			check("[14f] ...within the per-call budget (12 re-reads)", g_reads, 1 + 12);
			check("[14f] ...and one respin per call", g_respins, 1);
			g_respin_off = 0;

			// a re-read the drive REFUSES ends the re-reads: it is busy, not blank
			g_refuse_from = 2; g_reads = 0;
			{
				uint8_t w[8 * 2048];
				check("[14h] blank, then refused: still served", dvd_vcd_read(w, 8, 8), 8);
			}
			check("[14h] ...one re-read, then no more this call", g_reads, 2);
			g_blank_lo = g_blank_hi = -1; g_refuse_from = 0;

			// a frame the drive REFUSED (zero-filled, no sync) is not re-read here:
			// read_frames() already retried it, and more only multiplies the refusals
			// (HW 2026-12-13: a 28 s wait for one window in udev's storm)
			g_fail_lba = 203; g_fail_left = -1; g_reads = 0;
			{
				uint8_t w[8 * 2048];
				check("[14g] a refused frame is served zero-filled", dvd_vcd_read(w, 0, 8), 8);
			}
			check("[14g] ...and not re-read", g_reads, 1);
			g_fail_lba = -1; g_fail_left = 0;

			// ================================================ the span's first frame
			// [15] the core decides the mount from it (raw2352): re-read it, refused
			// or blank, for up to VCD_FIRST_TRIES.
			g_fail_lba = 200; g_fail_left = 3; g_reads = 0;
			check("[15a] first frame refused 3 times: served right", window_ok(0), 1);
			check("[15a] ...after 3 re-reads", g_reads, 1 + 3);

			g_fail_lba = 200; g_fail_left = -1; g_reads = 0;
			{
				uint8_t w[8 * 2048];
				check("[15b] first frame refused for good: still served", dvd_vcd_read(w, 0, 8), 8);
			}
			check("[15b] ...after exactly 10 re-reads", g_reads, 1 + 10);
			g_fail_lba = -1; g_fail_left = 0;

			g_blank_lba = 200; g_blank_left = 6; g_reads = 0; g_respin_off = 0;
			check("[15c] first frame blank past the blank re-reads: served right", window_ok(0), 1);
			g_blank_lba = -1; g_blank_left = 0; g_respin_off = 0;

			// ================================================ blank on the disc itself
			// [19] a White Book VCD's empty first 16 sectors: the witness reads, so
			// they are served at once, the first frame too, and the run goes on
			// into the next call
			g_wit_blank = 0;
			g_blank_lo = 200; g_blank_hi = 214; g_run_next = -1;
			g_reads = 0; g_respins = 0; g_wits = 0;
			{
				uint8_t w[8 * 2048];
				check("[19a] an authored blank start is served", dvd_vcd_read(w, 0, 8), 8);
				check("[19a] ...after one re-read, not a wait", g_reads, 2);
				check("[19a] ...and one look at the witness", g_wits, 1);
				g_run_ms = vcd_ms(); g_reads = g_wits = 0;
				check("[19b] the run's next window, one frame shared", dvd_vcd_read(w, 8, 7), 7);
				check("[19b] ...with no re-read", g_reads + g_wits, 1);
				g_run_ms = vcd_ms() - VCD_RUN_MS; g_run_next = 207; g_reads = g_wits = 0;
				check("[19c] the same after a pause", dvd_vcd_read(w, 9, 7), 7);
				check("[19c] ...is asked again", g_wits, 1);
			}
			check("[19d] never a respin", g_respins, 0);
			check("[19d] ...nor respins switched off", g_respin_off, 0);

			// stuck AND authored blank: the respin cures the drive, and what stays
			// blank is then the disc's own
			g_wit_blank = 1; g_stuck_wit = 1; g_run_next = -1;
			g_reads = 0; g_respins = 0; g_wits = 0; g_respin_off = 0;
			{
				uint8_t w[8 * 2048];
				check("[19e] stuck, over an authored blank start", dvd_vcd_read(w, 0, 8), 8);
			}
			check("[19e] ...one respin", g_respins, 1);
			check("[19e] ...which counts as help", g_respin_off, 0);
			check("[19e] ...and no wait after it", g_reads <= 3, 1);
			g_blank_lo = g_blank_hi = -1; g_stuck_wit = 0; g_run_next = -1;
		}

		free(g_scratch); g_scratch = 0; g_open = 0;
	}

	// [13] a track shorter than one block, and an empty (zero-length) track.
	{
		dvd_vcd_track s; s.num = 1; s.lba = 500; s.len = 1;
		check("[13a] 1-sector image size", (long long)dvd_vcd_image_size(&s),
		      (long long)DVD_VCD_RAW);
		dvd_vcd_track z; z.num = 0; z.lba = 0; z.len = 0;
		check("[13b] zero-length track has no size", (long long)dvd_vcd_image_size(&z), 0);
	}

	printf("\n=== dvd_vcd tests: %d error(s) ===\n", fail);
	if (fail) { printf("FAILED\n"); return 1; }
	printf("PASS\n");
	return 0;
}
