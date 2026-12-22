// dvd_vr_test.cpp — host-side tests for support/dvd/dvd_vr.cpp.
//
// Scores what the CORE WOULD RECEIVE: the bytes dvd_vr_read() serves, compared
// with the fixture's expected.bin. That file is not our own belief about the IFO:
// tools/check_vr_oracles.py proves that pixelbeat dvd-vr, run over the same loose
// VR_MANGR.IFO + VR_MOVIE.VRO, extracts recordings whose concatenation is
// expected.bin -- so a reader and a fixture sharing one misreading of the IFO
// cannot agree their way past this test.
//
// The drive path is the one seam (DVD_VR_TEST): a real /dev/srN cannot be faked,
// so drive reads become pread() on a fixture image. Everything else is the module.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

// ---- the rest of Main, as far as the module needs it ----------------------
static char last_info[256] = "";
static int  info_calls = 0;
void InfoMessage(const char *msg, int = 2000, const char * = 0)
{
	snprintf(last_info, sizeof(last_info), "%s", msg);
	info_calls++;
}
char *getFullPath(const char *p) { static char full[1024]; snprintf(full, sizeof(full), "%s", p); return full; }
int dvd_launch_ui_busy(void) { return 0; }

// ---- the drive seam ---------------------------------------------------------
#define DVD_VR_TEST
#define DVD_VR_LOG_PATH "/dev/null"
static char fake_drive_image[1024] = "";

static int drive_read10(int fd, uint32_t lba, uint8_t *buf, uint32_t count)
{
	ssize_t want = (ssize_t)count * 2048;
	return pread(fd, buf, want, (off_t)lba * 2048) == want ? 0 : -1;
}
static int find_drive(char *out, int out_sz)
{
	snprintf(out, out_sz, "/dev/sr0");
	return fake_drive_image[0] ? open(fake_drive_image, O_RDONLY) : -1;
}
static uint32_t drive_sectors(int fd)
{
	struct stat st;
	return fstat(fd, &st) ? 0 : (uint32_t)(st.st_size / 2048);
}

// ---- the upload seam: what the core would receive over the ioctl channel ----
static uint8_t  up_blob[16 + 8 * 1100];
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

#include "dvd_udf.cpp"
#include "dvd_vr.cpp"
#include "dvd_readahead.cpp"

// ---- harness ------------------------------------------------------------------
static int errs = 0;
static void check(const char *what, long got, long want)
{
	if (got == want) printf("  ok   %s\n", what);
	else { printf("  FAIL %s: got %ld want %ld\n", what, got, want); errs++; }
}

static const char *fix(const char *variant, const char *file)
{
	static char p[4][1024];
	static int k = 0;
	k = (k + 1) & 3;
	snprintf(p[k], sizeof(p[k]), "%s/%s/%s", getenv("VR_FIXTURES"), variant, file);
	return p[k];
}

static uint8_t *slurp(const char *path, size_t *n)
{
	FILE *f = fopen(path, "rb");
	if (!f) { *n = 0; return NULL; }
	fseek(f, 0, SEEK_END);
	*n = (size_t)ftell(f);
	fseek(f, 0, SEEK_SET);
	uint8_t *d = (uint8_t *)malloc(*n ? *n : 1);
	if (fread(d, 1, *n, f) != *n) *n = 0;
	fclose(f);
	return d;
}

static long manifest(const char *variant, const char *key, int index = 0)
{
	char line[256];
	FILE *f = fopen(fix(variant, "manifest.txt"), "r");
	if (!f) return -1;
	size_t kl = strlen(key);
	long v = -1;
	while (fgets(line, sizeof(line), f))
		if (!strncmp(line, key, kl) && line[kl] == '=')
		{
			const char *s = line + kl + 1;
			for (int i = 0; i < index && s; i++) { s = strchr(s, ','); if (s) s++; }
			if (s) v = atol(s);
			break;
		}
	fclose(f);
	return v;
}

static int manifest_str(const char *variant, const char *key, char *out, int cap)
{
	char line[4096];
	FILE *f = fopen(fix(variant, "manifest.txt"), "r");
	if (!f) return 0;
	size_t kl = strlen(key);
	int got = 0;
	while (fgets(line, sizeof(line), f))
		if (!strncmp(line, key, kl) && line[kl] == '=')
		{
			snprintf(out, cap, "%s", line + kl + 1);
			out[strcspn(out, "\r\n")] = 0;
			got = 1;
			break;
		}
	fclose(f);
	return got;
}

// Send what is pending (the poll after the mount) and render the blob the core
// would receive as the manifest's "start:blk10:rec,..." -- decoded from the WIRE
// bytes, so a wrong encoding fails here as well as a wrong table.
static int toc_sent(char *out, int cap, int *kind, uint32_t *total)
{
	up_len = 0; up_sends = 0;
	dvd_lin_toc_service();
	out[0] = 0;
	if (!up_sends) return 0;
	if (up_index != 250 || up_len < 16 || memcmp(up_blob, "CDTC", 4) || up_blob[4] != 2) return -1;
	*kind  = up_blob[5];
	int n  = up_blob[6] | (up_blob[7] << 8);
	*total = up_blob[8] | (up_blob[9] << 8) | (up_blob[10] << 16) | ((uint32_t)up_blob[11] << 24);
	if (up_len != (uint32_t)(16 + 8 * n)) return -1;
	int o = 0;
	for (int i = 0; i < n && o < cap - 32; i++)
	{
		const uint8_t *e = up_blob + 16 + 8 * i;
		uint32_t st = e[0] | (e[1] << 8) | (e[2] << 16) | ((uint32_t)e[3] << 24);
		o += snprintf(out + o, cap - o, "%s%u:%u:%u", i ? "," : "", st, e[4] | (e[5] << 8), e[6]);
	}
	return 1;
}

// What Main does with the ring running: integration step 49 leaves a request
// pending until the ring holds it, then step 70 copies it out. Here that is a wait.
static int rd(void *buf, uint32_t lba, uint32_t n)
{
	if (g_ra && dvd_ra_active())
		for (int i = 0; i < 5000 && !dvd_ra_ready(lba, n); i++) usleep(1000);
	return dvd_vr_read(buf, lba, n);
}
typedef int (*rd_fn)(void *, uint32_t, uint32_t);

// Read the whole virtual stream in the caller's shape -- 8-sector requests --
// starting at every alignment, so every recording join and every UDF extent
// join lands inside some request. Returns the first bad virtual sector, or -1.
static long stream_diff(const uint8_t *exp, uint32_t nsec, rd_fn read = rd)
{
	uint8_t buf[8 * 2048];
	for (uint32_t align = 0; align < 8; align++)
		for (uint32_t lba = align; lba < nsec; lba += 8)
		{
			memset(buf, 0xAA, sizeof(buf));
			if (read(buf, lba, 8) != 8) return lba;
			for (uint32_t s = 0; s < 8 && lba + s < nsec; s++)
				if (memcmp(buf + s * 2048, exp + (size_t)(lba + s) * 2048, 2048)) return lba + s;
		}
	return -1;
}

static void plays(const char *variant, int via_drive)
{
	char w[160];
	size_t en;
	uint8_t *exp = slurp(fix(variant, "expected.bin"), &en);
	uint32_t nsec = (uint32_t)(en / 2048);

	int ok;
	if (via_drive)
	{
		snprintf(fake_drive_image, sizeof(fake_drive_image), "%s", fix(variant, "disc.img"));
		ok = dvd_vr_open_drive();
	}
	else ok = dvd_vr_open_image(fix(variant, "disc.img"));
	snprintf(w, sizeof(w), "%s%s: claimed as DVD-VR", variant, via_drive ? " (drive)" : "");
	check(w, ok, 1);
	snprintf(w, sizeof(w), "%s: virtual size = the playable recordings", variant);
	check(w, (long)dvd_vr_size(), (long)en);
	snprintf(w, sizeof(w), "%s: stream mismatch (first bad virtual sector)", variant);
	check(w, stream_diff(exp, nsec), -1);
	// The ring's SOURCE, scored on its own: what the worker fills the ring with.
	snprintf(w, sizeof(w), "%s: source stream mismatch (first bad virtual sector)", variant);
	check(w, stream_diff(exp, nsec, vr_src_read), -1);
	// The track table (docs/dvd_vr.md §8): the same IFO, so the same table, through
	// every allocation form and the drive path.
	{
		char want[1024], got[1024];
		int kind = -1; uint32_t total = 0;
		manifest_str(variant, "toc", want, sizeof(want));
		snprintf(w, sizeof(w), "%s: a v2 track table goes out on the next poll", variant);
		check(w, toc_sent(got, sizeof(got), &kind, &total), 1);
		snprintf(w, sizeof(w), "%s: table = recordings + chapter marks, with rates", variant);
		if (strcmp(got, want)) { printf("  FAIL %s\n       got  %s\n       want %s\n", w, got, want); errs++; }
		else printf("  ok   %s\n", w);
		snprintf(w, sizeof(w), "%s: table kind DVD-VR, total = the stream", variant);
		check(w, kind == 1 && total == (uint32_t)manifest(variant, "toc_total"), 1);
	}
	dvd_vr_close();
	fake_drive_image[0] = 0;
	free(exp);
}

static void refused(const char *variant)
{
	char w[160];
	snprintf(w, sizeof(w), "%s not claimed", variant);
	check(w, dvd_vr_open_image(fix(variant, "disc.img")), 0);
	snprintf(w, sizeof(w), "%s: nothing left active", variant);
	check(w, dvd_vr_active(), 0);
	dvd_vr_close();
}

// The aspect nibble of the sequence header in the first sector of virtual sector v.
static int seq_aspect_at(uint32_t v)
{
	uint8_t buf[8 * 2048];
	rd(buf, v, 8);
	for (int i = 0; i + 8 <= 2048; i++)
		if (!buf[i] && !buf[i + 1] && buf[i + 2] == 1 && buf[i + 3] == 0xB3) return buf[i + 7] >> 4;
	return -1;
}

int main(void)
{
	if (!getenv("VR_FIXTURES")) { printf("VR_FIXTURES not set (run via run_tests.sh)\n"); return 1; }

	printf("[V1] the basic disc: recordings in PROGRAM order, deleted + CPRM left out\n");
	plays("basic", 0);

	printf("[V2] the same disc through every allocation form, and the drive path\n");
	plays("longad", 0);
	plays("efe", 0);
	plays("aed", 0);
	plays("anchor_end", 0);
	plays("deleted", 0);
	plays("sparable", 0);   // the -RW layout a set-top recorder writes
	plays("spared", 0);     // ...with packets remapped to the spare area
	plays("basic", 1);
	plays("spared", 1);

	// The same two files laid out by genisoimage — a UDF writer that is not ours.
	// Every other image here was written by tools/vr_fixture.py, so this is the arm
	// that says an ISO from a real tool is read, not just our idea of one.
	if (!access(fix("genisoimage", "disc.img"), R_OK)) plays("genisoimage", 0);
	else printf("  --   genisoimage absent: third-party UDF image not checked\n");

	printf("[V3] aspect: the 16:9 recording is corrected, MPEG-1 is not touched\n");
	{
		dvd_vr_open_image(fix("basic", "disc.img"));
		// recordings are A (0), E (joins[0]), B (joins[1])
		check("16:9 recording's sequence header says 16:9",
		      seq_aspect_at((uint32_t)manifest("basic", "joins", 1)), 3);
		check("MPEG-1 aspect left alone", seq_aspect_at((uint32_t)manifest("basic", "joins", 0)), 1);
		check("4:3 recording's sequence header unchanged", seq_aspect_at(0), 2);
		dvd_vr_close();
	}

	printf("[V4] a read that runs past the end is zero-filled, never stale\n");
	{
		dvd_vr_open_image(fix("basic", "disc.img"));
		uint32_t nsec = (uint32_t)(dvd_vr_size() / 2048);
		uint8_t buf[8 * 2048];
		memset(buf, 0xAA, sizeof(buf));
		check("read straddling the end returns the full count", rd(buf, nsec - 3, 8), 8);
		int zeros = 1;
		for (int i = 3 * 2048; i < 8 * 2048; i++) if (buf[i]) zeros = 0;
		check("past the end reads as zeros", zeros, 1);
		// ...and the same from the SOURCE: the ring clips to the stream and zero-fills
		// itself, but the synchronous fallback (no ring) serves the source as is.
		memset(buf, 0xAA, sizeof(buf));
		check("source: read straddling the end returns the full count", vr_src_read(buf, nsec - 3, 8), 8);
		zeros = 1;
		for (int i = 3 * 2048; i < 8 * 2048; i++) if (buf[i]) zeros = 0;
		check("source: past the end reads as zeros", zeros, 1);
		dvd_vr_close();
	}

	printf("[V5] discs that are not ours to claim\n");
	refused("videots");    // DVD-Video with a DVD_RTAV beside it: VIDEO_TS wins
	refused("vat");
	{
		size_t n;
		uint8_t *d = slurp(fix("basic", "expected.bin"), &n);   // an ordinary MPEG-PS file
		free(d);
		check("a plain .mpg-shaped file is not claimed", dvd_vr_open_image(fix("basic", "expected.bin")), 0);
		dvd_vr_close();
	}

	printf("[V6] CPRM: one protected recording is skipped with a notice; all protected refuses\n");
	{
		info_calls = 0;
		dvd_vr_open_image(fix("basic", "disc.img"));
		dvd_vr_tick();
		check("protected recording notice raised", info_calls > 0 && strstr(last_info, "1 protected recording") != 0, 1);
		dvd_vr_close();
		notice_until = 0;

		info_calls = 0;
		refused("allcprm");
		dvd_vr_tick();
		check("all-protected notice raised", info_calls > 0 && strstr(last_info, "All recordings") != 0, 1);
		notice_until = 0;
	}

	printf("[V7] the probe dvd_phys runs on a drive\n");
	{
		int fd = open(fix("basic", "disc.img"), O_RDONLY);
		check("probe: DVD-VR disc -> yes", dvd_vr_probe(fd), 1);
		close(fd);
		fd = open(fix("videots", "disc.img"), O_RDONLY);
		check("probe: DVD-Video disc -> no", dvd_vr_probe(fd), 0);
		close(fd);
		fd = open(fix("basic", "expected.bin"), O_RDONLY);
		check("probe: not UDF -> no", dvd_vr_probe(fd), 0);
		close(fd);
	}

	printf("[V8] one session at a time\n");
	{
		check("first open", dvd_vr_open_image(fix("basic", "disc.img")), 1);
		check("second open while active is refused", dvd_vr_open_image(fix("longad", "disc.img")), 0);
		check("...and the first session is untouched", dvd_vr_active(), 1);
		dvd_vr_close();
		check("closed", dvd_vr_active(), 0);
		check("reopen after close", dvd_vr_open_image(fix("basic", "disc.img")), 1);
		dvd_vr_close();
	}

	printf("[V9] the stream is served out of the read-ahead ring (docs/dvd_vr.md §5)\n");
	{
		check("ring started at the open", dvd_vr_open_image(fix("basic", "disc.img")) && dvd_ra_active(), 1);
		check("...over the whole virtual stream", (long)total, (long)(dvd_vr_size() / 2048));
		uint8_t buf[8 * 2048];
		check("a read through the ring fills the window", rd(buf, 0, 8), 8);
		dvd_vr_close();
		check("closing the disc stops the ring", dvd_ra_active(), 0);

		// A failed VR claim must leave ANOTHER source's ring alone: every DVD-Video
		// .iso passes through dvd_vr_open_image() first (integration step 69).
		dvd_ra_start(vr_src_read, 16);
		refused("videots");
		check("a refused claim leaves another source's ring running", dvd_ra_active(), 1);
		dvd_ra_stop();
	}

	printf("[V10] the track table belongs to the session that queued it\n");
	{
		char got[1024]; int kind; uint32_t total;
		dvd_vr_open_image(fix("basic", "disc.img"));
		dvd_vr_close();                       // closed before the poll that would send it
		check("a closed disc's table is never sent", toc_sent(got, sizeof(got), &kind, &total), 0);
		refused("videots");
		check("a refused disc queues no table", toc_sent(got, sizeof(got), &kind, &total), 0);
		// ...nor drops ANOTHER source's: a failed VR claim runs dvd_vr_close()
		dvd_lin_toc_ent one = { 0, 4321, 1 };
		dvd_lin_toc_set("test", DVD_LIN_TOC_FLAT, &one, 1, 100);
		refused("videots");
		check("a refused claim leaves another source's table pending",
		      toc_sent(got, sizeof(got), &kind, &total), 1);
		check("...and it goes out once", toc_sent(got, sizeof(got), &kind, &total), 0);
	}

	printf("[V11] the rate rule\n");
	{
		check("SP: 50693 sectors over 129.129 s = 3926", dvd_lin_toc_blk10(50693, 11621610), 3926);
		check("rounds to nearest (599.4 -> 599)", dvd_lin_toc_blk10(6, 9009), 599);
		check("below the plausible band -> 0", dvd_lin_toc_blk10(1, 90000), 0);
		check("above it -> 0", dvd_lin_toc_blk10(200000, 90000), 0);
		check("no duration -> 0", dvd_lin_toc_blk10(100, 0), 0);
	}

	printf("[V12] more than the core's 1024 entries: truncated, never refused\n");
	{
		static dvd_lin_toc_ent many[1100];
		for (int i = 0; i < 1100; i++) { many[i].start = (uint32_t)i * 10; many[i].blk10 = 700; many[i].rec = 1; }
		check("1100 entries queue as 1024", dvd_lin_toc_set("test", DVD_LIN_TOC_VR, many, 1100, 11000), 1024);
		char got[16384]; int kind; uint32_t total;
		static char big[20000];
		toc_sent(big, sizeof(big), &kind, &total);
		check("...and the blob carries 1024", up_blob[6] | (up_blob[7] << 8), 1024);
		(void)got;
		dvd_lin_toc_ent bad[2] = { { 10, 0, 1 }, { 5, 0, 0 } };
		check("an unsorted table is refused", dvd_lin_toc_set("test", DVD_LIN_TOC_VR, bad, 2, 100), 0);
		dvd_lin_toc_ent mark0 = { 0, 0, 0 };
		check("a table not opening on a recording is refused", dvd_lin_toc_set("test", DVD_LIN_TOC_VR, &mark0, 1, 100), 0);
	}

	printf("%s\n", errs ? "dvd_vr_test: FAIL" : "dvd_vr_test: PASS");
	return errs ? 1 : 0;
}
