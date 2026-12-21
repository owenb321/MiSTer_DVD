// dvd_udf_test.cpp — host-side tests for support/dvd/dvd_udf.cpp.
//
// The fixtures come from tools/vr_fixture.py (run_tests.sh generates them into
// $VR_FIXTURES), and tools/check_vr_oracles.py proves them against VideoLAN
// libudfread: its udfcat extracts, from these same images, files byte-identical to
// the loose VR_MANGR.IFO / VR_MOVIE.VRO this test compares against. So "equal to
// the loose file" here means "equal to what an independent UDF reader extracts".
//
// Where we deliberately go beyond libudfread (deleted directory entries, type-3
// allocation-extent continuations) the fixture variants carry the case and the
// assertion names it.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "dvd_udf.cpp"

static int errs = 0;
static void check(const char *what, long got, long want)
{
	if (got == want) printf("  ok   %s\n", what);
	else { printf("  FAIL %s: got %ld want %ld\n", what, got, want); errs++; }
}
static void check_str(const char *what, const char *hay, const char *needle)
{
	if (strstr(hay, needle)) printf("  ok   %s\n", what);
	else { printf("  FAIL %s: \"%s\" lacks \"%s\"\n", what, hay, needle); errs++; }
}

// ---- in-memory images ------------------------------------------------------

typedef struct { uint8_t *d; size_t n; } blob;

static blob load(const char *variant, const char *file)
{
	char p[1024];
	snprintf(p, sizeof(p), "%s/%s/%s", getenv("VR_FIXTURES"), variant, file);
	blob b = { NULL, 0 };
	FILE *f = fopen(p, "rb");
	if (!f) { printf("  FAIL cannot open %s\n", p); errs++; return b; }
	fseek(f, 0, SEEK_END);
	b.n = (size_t)ftell(f);
	fseek(f, 0, SEEK_SET);
	b.d = (uint8_t *)malloc(b.n ? b.n : 1);
	if (fread(b.d, 1, b.n, f) != b.n) b.n = 0;
	fclose(f);
	return b;
}

static int mem_read(void *ctx, uint32_t lba, uint32_t count, uint8_t *buf)
{
	blob *b = (blob *)ctx;
	if ((uint64_t)(lba + count) * UDF_BS > b->n) return -1;
	memcpy(buf, b->d + (size_t)lba * UDF_BS, (size_t)count * UDF_BS);
	return 0;
}

static long manifest(const char *variant, const char *key)
{
	char p[1024], line[256];
	snprintf(p, sizeof(p), "%s/%s/manifest.txt", getenv("VR_FIXTURES"), variant);
	FILE *f = fopen(p, "r");
	if (!f) return -1;
	size_t kl = strlen(key);
	long v = -1;
	while (fgets(line, sizeof(line), f))
		if (!strncmp(line, key, kl) && line[kl] == '=') { v = atol(line + kl + 1); break; }
	fclose(f);
	return v;
}

// Mount a variant's image and compare both files with the loose copies.
static void files_match(const char *variant, int expect_ext)
{
	blob img = load(variant, "disc.img");
	blob ifo = load(variant, "VR_MANGR.IFO");
	blob vro = load(variant, "VR_MOVIE.VRO");
	char w[160];

	udf_vol v;
	snprintf(w, sizeof(w), "%s: mounts", variant);
	if (udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS)) != 1)
	{
		// Not a crash on a half-mounted volume: a mutant's FAIL lines must survive.
		check(w, 0, 1);
		free(img.d); free(ifo.d); free(vro.d);
		return;
	}
	check(w, 1, 1);

	udf_file f;
	snprintf(w, sizeof(w), "%s: VR_MOVIE.VRO found", variant);
	check(w, udf_lookup(&v, "DVD_RTAV/VR_MOVIE.VRO", &f), 1);
	snprintf(w, sizeof(w), "%s: VR_MOVIE.VRO size", variant);
	check(w, (long)f.size, (long)vro.n);
	if (expect_ext)
	{
		snprintf(w, sizeof(w), "%s: VRO extents (the fragmented file)", variant);
		check(w, f.n_ext, expect_ext);
	}
	uint32_t ns = (uint32_t)(vro.n / UDF_BS);
	uint8_t *buf = (uint8_t *)malloc(vro.n);
	snprintf(w, sizeof(w), "%s: VRO read ok", variant);
	check(w, udf_file_read(&v, &f, 0, ns, buf), 0);
	snprintf(w, sizeof(w), "%s: VRO bytes == the file libudfread extracts", variant);
	check(w, memcmp(buf, vro.d, vro.n) == 0, 1);
	free(buf);
	udf_file_free(&f);

	snprintf(w, sizeof(w), "%s: IFO found case-insensitively", variant);
	check(w, udf_lookup(&v, "dvd_rtav/vr_mangr.ifo", &f), 1);
	uint32_t is = (uint32_t)((f.size + UDF_BS - 1) / UDF_BS);
	buf = (uint8_t *)calloc(is, UDF_BS);
	udf_file_read(&v, &f, 0, is, buf);
	snprintf(w, sizeof(w), "%s: IFO bytes", variant);
	check(w, f.size == ifo.n && memcmp(buf, ifo.d, ifo.n) == 0, 1);
	free(buf);
	udf_file_free(&f);

	udf_unmount(&v);
	free(img.d); free(ifo.d); free(vro.d);
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);   // a crashing mutant keeps every line it printed
	if (!getenv("VR_FIXTURES")) { printf("VR_FIXTURES not set (run via run_tests.sh)\n"); return 1; }

	printf("[U1] the basic image: a fragmented VRO read through three extents\n");
	files_match("basic", (int)manifest("basic", "vro_extents"));

	printf("[U2] long_ad, extended file entries, an anchor only at N-1\n");
	files_match("longad", 3);
	files_match("efe", 3);
	files_match("anchor_end", 3);
	{
		// Without the volume size the end anchor cannot be found: not UDF, not an
		// error -- which is why every caller passes the size it has.
		blob img = load("anchor_end", "disc.img");
		udf_vol v;
		check("anchor_end: unknown size -> not recognised", udf_mount(&v, mem_read, &img, 0), 0);
		free(img.d);
	}

	printf("[U3] beyond libudfread: continuation extents, deleted entries\n");
	files_match("aed", 3);          // the list continues in an AED: all 3 extents
	files_match("deleted", 3);      // a deleted VR_MOVIE.VRO precedes the live one

	printf("[U4] lookups that must NOT find anything\n");
	{
		blob img = load("basic", "disc.img");
		udf_vol v;
		udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS));
		udf_file f;
		check("absent file -> 0", udf_lookup(&v, "DVD_RTAV/NOPE.IFO", &f), 0);
		check("absent directory -> 0", udf_lookup(&v, "VIDEO_TS", &f), 0);
		check("a file used as a directory -> 0", udf_lookup(&v, "DVD_RTAV/VR_MOVIE.VRO/X", &f), 0);
		free(img.d);

		img = load("videots", "disc.img");
		udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS));
		check("videots: VIDEO_TS found", udf_lookup(&v, "VIDEO_TS", &f), 1);
		udf_file_free(&f);
		free(img.d);
	}

	printf("[U5] a VAT partition map is refused BY NAME\n");
	{
		blob img = load("vat", "disc.img");
		udf_vol v;
		check("vat: refused", udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS)), -1);
		check_str("vat: refused by name", v.err, "VAT");
		free(img.d);
	}

	printf("[U5b] Sparable (DVD-RW): the recorder's layout, and spared packets\n");
	{
		// The Sylvania DVR90DEA's layout: nothing remapped, a type-249 VRO with two
		// unrecorded extents listed past its end (3 recorded + 2 = 5).
		files_match("sparable", 5);
		blob img = load("sparable", "disc.img");
		udf_vol v;
		udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS));
		check("sparable: packet length from the map", v.spare_plen, 16);
		check("sparable: nothing remapped", v.n_spare, 0);
		udf_unmount(&v);
		check("unmount releases the remaps", v.spare == NULL && v.n_spare == 0, 1);

		// Two packets remapped, their in-place copies poisoned. The metadata packet
		// fails the mount if unapplied; the data packet splits two VRO extents
		// (fragment 2 at 32, fragment 3 at 48): 5 recorded runs + 2 unrecorded.
		files_match("spared", 7);
		free(img.d);
		img = load("spared", "disc.img");
		check("spared: mounts through a remapped metadata packet",
		      udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS)), 1);
		check("spared: the newer table copy wins (2 remaps, not the stale 1)", v.n_spare, 2);
		check("spared: remaps sorted by packet", v.n_spare == 2 && v.spare[0].orig == 0 && v.spare[1].orig == 32, 1);
		if (v.n_spare != 2) { printf("  FAIL spared: remaps not loaded, skipping the map checks\n"); errs++; free(img.d); goto u5b_done; }
		uint32_t run;
		uint32_t spare0 = v.spare[0].mapped;
		check("spared: a block in a remapped packet reads from the spare", part_abs(&v, 3, &run), spare0 + 3);
		check("spared: run stops at the packet end", run, 13);
		check("spared: a block before a remap", part_abs(&v, 20, &run), v.part_start + 20);
		check("spared: run stops at the next remapped packet", run, 12);
		check("spared: past the last remap, in place", part_abs(&v, 48, &run), v.part_start + 48);
		check("spared: run unbounded past the last remap", run == UINT32_MAX, 1);
		udf_unmount(&v);

		free(img.d);

		// Both sparing-table copies unreadable: the remaps are unknown, so the
		// volume is refused rather than read in place -- on the image whose
		// in-place blocks WOULD read fine, so only the refusal can fail this.
		img = load("sparable", "disc.img");
		for (int loc = 64; loc <= 80; loc += 16) img.d[loc * UDF_BS + 6] ^= 0x5A;
		check("sparable: no valid sparing table -> refused",
		      udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS)), -1);
		check_str("sparable: says why", v.err, "sparing table");
		check("sparable: a refused mount leaves nothing allocated", v.spare == NULL, 1);
		free(img.d);
	}
u5b_done:

	printf("[U6] damage and non-UDF input\n");
	{
		blob img = load("basic", "disc.img");
		// Corrupt the File Set Descriptor's tag (partition block 0 = LBA 272): its
		// checksum no longer matches, so it is not a descriptor at all.
		img.d[272 * UDF_BS + 6] ^= 0x5A;
		udf_vol v;
		check("bad tag checksum: refused", udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS)), -1);
		check_str("bad tag checksum: says which descriptor", v.err, "file set descriptor");
		free(img.d);

		blob zero = { (uint8_t *)calloc(600, UDF_BS), 600 * UDF_BS };
		check("an all-zero image is not UDF", udf_mount(&v, mem_read, &zero, 600), 0);
		free(zero.d);
	}

	printf("[U7] unrecorded runs and reads past the end are zeros\n");
	{
		blob img = load("basic", "disc.img");
		udf_vol v;
		udf_mount(&v, mem_read, &img, (uint32_t)(img.n / UDF_BS));
		udf_extent e[2] = { { 0, 0, 2, 1 }, { 2, 0, 2, 0 } };
		e[0].lba = 256;   // the anchor: non-zero content
		udf_file f;
		memset(&f, 0, sizeof(f));
		f.ext = e; f.n_ext = 2; f.size = 4 * UDF_BS;
		uint8_t *buf = (uint8_t *)malloc(6 * UDF_BS);
		memset(buf, 0xAA, 6 * UDF_BS);
		udf_file_read(&v, &f, 0, 6, buf);
		int zeros = 1;
		for (int i = 2 * UDF_BS; i < 6 * UDF_BS; i++) if (buf[i]) zeros = 0;
		check("recorded run read", memcmp(buf, img.d + 256 * UDF_BS, 2 * UDF_BS) == 0, 1);
		check("unrecorded run + past the end read as zeros", zeros, 1);

		uint32_t lba, run;
		check("map: recorded", udf_file_map(&f, 1, &lba, &run), 1);
		check("map: run stops at the extent end", run, 1);
		check("map: unrecorded", udf_file_map(&f, 2, &lba, &run), 0);
		check("map: unrecorded run", run, 2);
		free(buf);
		free(img.d);
	}

	printf("%s\n", errs ? "dvd_udf_test: FAIL" : "dvd_udf_test: PASS");
	return errs ? 1 : 0;
}
