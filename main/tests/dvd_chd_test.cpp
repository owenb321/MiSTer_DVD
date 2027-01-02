// dvd_chd_test.cpp -- .chd images (dvd_chd.cpp) through the real libchdr.
//
// Two sources of images. A writer below makes uncompressed v5 CHDs, so the gate needs no
// tool and every track layout can be stated exactly. With chdman (CHDMAN=<path>, or on PATH)
// the same discs are also compressed for real, with every codec it offers, and a .cue rip and
// its CHD must give the core the identical byte stream.
//
// Every sector's bytes are a function of the LOGICAL disc sector it is, so a read from the
// wrong frame, track or hunk shows as a wrong byte, not as a plausible one.
//
// Needs stock Main's tree for libchdr; run_tests.sh builds and links it, and says so when it
// has to skip this file.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>
#include <stdint.h>
#include <unistd.h>

static int fail = 0;
static void check(const char *what, long long got, long long want)
{
	if (got != want) { printf("  FAIL %-62s got %lld want %lld\n", what, got, want); fail = 1; }
	else               printf("  ok   %-62s %lld\n", what, got);
}
static void check_str(const char *what, const char *got, const char *want)
{
	if (strstr(got, want)) printf("  ok   %-62s \"%s\"\n", what, want);
	else { printf("  FAIL %-62s \"%s\" (want \"%s\")\n", what, got, want); fail = 1; }
}

// ---- the Main the modules reach for ----------------------------------------
void user_io_set_index(unsigned char)               {}
void user_io_set_download(unsigned char, int = 0)   {}
void user_io_file_tx_data(const uint8_t *, uint32_t) {}
static char g_info[256];
static int  g_info_n = 0;
void InfoMessage(const char *m, int = 2000, const char * = 0)
{ g_info_n++; snprintf(g_info, sizeof(g_info), "%s", m); }
int dvd_launch_ui_busy(void) { return 0; }
char *getFullPath(const char *p) { static char b[1024]; snprintf(b, sizeof(b), "%s", p); return b; }

#include "dvd_cdda.h"
#include "dvd_vcd.h"
#include "dvd_css.h"

// The disc sources, standing in for dvd_css / dvd_vcd: what they were handed, and a close.
enum { SRC_NONE, SRC_SECTORS, SRC_CDDA, SRC_VCD };
static int t_src = SRC_NONE;
static uint64_t t_size;
static dvd_css_sectors_fn t_sec;
static dvd_vcd_frames_fn  t_vcd;
static void (*t_close)(void);
static int t_start[99], t_nstart;

int dvd_css_open_sectors(const char *, uint64_t size, dvd_css_sectors_fn rd, void (*on_close)(void))
{ t_src = SRC_SECTORS; t_size = size; t_sec = rd; t_close = on_close; return 1; }
int dvd_css_open_cdda_source(const dvd_cdda_toc *toc, dvd_cdda_frames_fn rd, void (*on_close)(void))
{ t_src = SRC_CDDA; return dvd_cdda_open_source(toc, rd, on_close) == 0; }
int dvd_vcd_open_source(int len, dvd_vcd_frames_fn rd, void (*on_close)(void))
{ t_src = SRC_VCD; t_size = len; t_vcd = rd; t_close = on_close; return 0; }
void dvd_vcd_set_tracks(const int *start, int n) { t_nstart = n; memcpy(t_start, start, n * sizeof(int)); }

#include "dvd_cdinfo.h"
static dvd_cdinfo_toc t_toc; static int t_toc_ok; static std::string t_title;
int dvd_cdinfo_any(const dvd_cdinfo_text *t) { return t->title[0][0]; }
void dvd_cdinfo_ascii(const char *s, int, char *out, size_t n) { snprintf(out, n, "%s", s); }
void dvd_cdinfo_open(int, const dvd_cdinfo_toc *d, const dvd_cdinfo_text *s, const int *, int)
{ t_toc_ok = d != 0; if (d) t_toc = *d; t_title = s->title[0]; }
void dvd_cdinfo_close(void)   {}
void dvd_cdinfo_service(void) {}

#include "dvd_cdda.cpp"
#include "dvd_cue.cpp"
#include "dvd_chd.cpp"

static void src_close_all(void)
{
	if (t_src == SRC_CDDA) dvd_cdda_close();
	else if (t_src != SRC_NONE && t_close) t_close();
	t_src = SRC_NONE; t_close = 0;
}

// ---- a CHD writer: version 5, no compression -------------------------------
typedef std::vector<uint8_t> bytes;
static void be(bytes &b, uint64_t v, int n) { for (int i = n - 1; i >= 0; i--) b.push_back((uint8_t)(v >> (8 * i))); }

struct meta { const char *tag; std::string text; };
static std::string dir;

static std::string write_chd(const char *name, const bytes &data, uint32_t hunk, uint32_t unit,
                             const std::vector<meta> &m, bool parent = false)
{
	uint32_t hunks = (uint32_t)((data.size() + hunk - 1) / hunk);
	uint64_t map = 124, mo = map + 4ull * hunks, end = mo;
	for (size_t i = 0; i < m.size(); i++) end += 16 + m[i].text.size() + 1;
	uint64_t first = (end + hunk - 1) / hunk;
	bytes b;
	for (const char *p = "MComprHD"; *p; p++) b.push_back(*p);
	be(b, 124, 4); be(b, 5, 4);
	be(b, 0, 4); be(b, 0, 4); be(b, 0, 4); be(b, 0, 4);
	be(b, data.size(), 8); be(b, map, 8); be(b, m.empty() ? 0 : mo, 8);
	be(b, hunk, 4); be(b, unit, 4);
	b.insert(b.end(), 40, 0);
	b.insert(b.end(), 20, parent ? 0x55 : 0);
	for (uint32_t i = 0; i < hunks; i++) be(b, first + i, 4);
	uint64_t at = mo;
	for (size_t i = 0; i < m.size(); i++)
	{
		size_t len = m[i].text.size() + 1;
		for (int k = 0; k < 4; k++) b.push_back(m[i].tag[k]);
		be(b, (1u << 24) | len, 4);
		at += 16 + len;
		be(b, i + 1 < m.size() ? at : 0, 8);
		b.insert(b.end(), m[i].text.begin(), m[i].text.end()); b.push_back(0);
	}
	b.resize(first * hunk, 0);
	b.insert(b.end(), data.begin(), data.end());
	b.resize((first + hunks) * hunk, 0);
	std::string p = dir + "/" + name;
	FILE *f = fopen(p.c_str(), "wb"); fwrite(b.data(), 1, b.size(), f); fclose(f);
	return p;
}

// ---- the discs -------------------------------------------------------------
static uint8_t disc_byte(int track, int sec, int i) { return (uint8_t)(track * 41 + sec * 7 + (sec >> 8) * 3 + i * 13 + (i >> 8)); }

struct trk { int num; const char *type; int ss; int frames; int pregap; bool stored; };

// The image chdman would hold, and its metadata. Audio is stored big-endian.
static void cd_image(const std::vector<trk> &t, bytes &d, std::vector<meta> &m, bool v1 = false)
{
	for (size_t i = 0; i < t.size(); i++)
	{
		bool au = !strcmp(t[i].type, "AUDIO");
		for (int s = 0; s < t[i].frames; s++)
		{
			size_t at = d.size();
			d.resize(at + 2448, 0xEE);          // subcode: must never be served
			for (int k = 0; k < t[i].ss; k++) d[at + (au ? k ^ 1 : k)] = disc_byte(t[i].num, s, k);
		}
		while ((d.size() / 2448) % 4) d.resize(d.size() + 2448, 0xDD);   // padding: nor this
		char x[256];
		if (v1) snprintf(x, sizeof(x), "TRACK:%d TYPE:%s SUBTYPE:NONE FRAMES:%d", t[i].num, t[i].type, t[i].frames);
		else snprintf(x, sizeof(x), "TRACK:%d TYPE:%s SUBTYPE:NONE FRAMES:%d PREGAP:%d PGTYPE:%s%s PGSUB:RW POSTGAP:0",
		              t[i].num, t[i].type, t[i].frames, t[i].pregap, t[i].stored ? "V" : "", t[i].type);
		meta e = { v1 ? "CHTR" : "CHT2", x };
		m.push_back(e);
	}
}

// Served sector `v` must be track `num`'s sector `s`.
static int wrong_audio(int v, int num, int s, int n)
{
	int bad = 0;
	std::vector<uint8_t> b(n * 2352);
	dvd_cue_read_frames(v, n, b.data());
	for (int i = 0; i < n * 2352; i++) bad += b[i] != disc_byte(num, s + i / 2352, i % 2352);
	return bad;
}

static void test_dvd(void)
{
	printf("[1] a DVD image\n");
	const int N = 1500;
	bytes d;
	for (int s = 0; s < N; s++) for (int i = 0; i < 2048; i++) d.push_back(disc_byte(1, s, i));
	std::string p = write_chd("dvd.chd", d, 4096, 2048, std::vector<meta>());
	check("[1] mounts on the disc slot", dvd_chd_mount(p.c_str()), DVD_CHD_DISC);
	check("[1] as a sector source", t_src, SRC_SECTORS);
	check("[1] its size", t_size, d.size());
	bytes b(d.size());
	int bad = 0;
	check("[1] one read of the whole disc", t_sec(0, b.data(), N), N);
	check("[1] bytes that differ", memcmp(b.data(), d.data(), d.size()) != 0, 0);
	unsigned seed = 7;
	for (int k = 0; k < 400; k++)
	{
		int lba = rand_r(&seed) % N, n = 1 + rand_r(&seed) % 40;
		if (lba + n > N) n = N - lba;
		if (t_sec(lba, b.data(), n) != n || memcmp(b.data(), &d[lba * 2048], n * 2048)) bad++;
	}
	check("[1] 400 random reads, wrong", bad, 0);
	check("[1] a read across the end gives what there is", t_sec(N - 2, b.data(), 8), 2);
	check("[1] a read past the end fails", t_sec(N, b.data(), 1), -1);
	src_close_all();

	printf("[2] a DVD image made with createcd (one 2048-byte MODE1 track)\n");
	std::vector<trk> t; trk x = { 1, "MODE1", 2048, 1001, 0, false }; t.push_back(x);
	bytes c; std::vector<meta> m;
	cd_image(t, c, m);
	p = write_chd("dvdcd.chd", c, 2448 * 8, 2448, m);
	check("[2] mounts on the disc slot", dvd_chd_mount(p.c_str()), DVD_CHD_DISC);
	check("[2] as a sector source", t_src, SRC_SECTORS);
	check("[2] its size has no padding", t_size, 1001 * 2048);
	bad = 0;
	t_sec(0, b.data(), 1001);
	for (int i = 0; i < 1001 * 2048; i++) bad += b[i] != disc_byte(1, i / 2048, i % 2048);
	check("[2] wrong bytes", bad, 0);
	src_close_all();
}

static void test_audio(bool v1)
{
	printf("[3] an audio CD%s\n", v1 ? ", version 1 track lines" : "");
	// 1: no pregap. 2: a 150-frame pregap in the file. 3: a pregap that is not.
	trk a[] = { { 1, "AUDIO", 2352, 401, 0, false }, { 2, "AUDIO", 2352, 502, 150, true },
	            { 3, "AUDIO", 2352, 303, 75, false } };
	if (v1) { a[1].pregap = a[2].pregap = 0; a[1].stored = false; }
	std::vector<trk> t(a, a + 3);
	bytes d; std::vector<meta> m;
	cd_image(t, d, m, v1);
	std::string p = write_chd("My Album.chd", d, 2448 * 8, 2448, m);
	check("[3] mounts on the disc slot", dvd_chd_mount(p.c_str()), DVD_CHD_DISC);
	check("[3] as an audio CD", t_src, SRC_CDDA);
	check("[3] sectors served", cue_lay.nsectors, 401 + 502 + 303);
	check("[3] tracks", cue_lay.ntracks, 3);
	check("[3] track 2 starts after its pregap", cue_lay.track_vsec[1], 401 + (v1 ? 0 : 150));
	check("[3] track 3 starts where it starts", cue_lay.track_vsec[2], 401 + 502);
	check("[3] wrong bytes, track 1 (byte order, subcode)", wrong_audio(0, 1, 0, 401), 0);
	check("[3] wrong bytes, track 2 (past the padding)", wrong_audio(401, 2, 0, 502), 0);
	check("[3] wrong bytes, track 3", wrong_audio(903, 3, 0, 303), 0);
	check("[3] wrong bytes across a track boundary", wrong_audio(902, 2, 501, 1) + wrong_audio(903, 3, 0, 1), 0);
	check_str("[3] named after the file", t_title.c_str(), "My Album");
	if (!v1)
	{
		check("[3] the disc's contents are known (CD Lookup)", t_toc_ok, 1);
		check("[3] track 2 on the disc", t_toc.lba[2], 401 + 150);
		check("[3] track 3, its silent pregap counted", t_toc.lba[3], 401 + 502 + 75);
		check("[3] lead-out", t_toc.leadout, 401 + 502 + 75 + 303);
	}
	src_close_all();
	check("[3] closing lets go of the image", g_chd == 0, 1);
}

static void test_vcd(void)
{
	printf("[4] a Video CD: two MODE2_RAW tracks, then CD audio\n");
	trk a[] = { { 1, "MODE2_RAW", 2352, 333, 0, false }, { 2, "MODE2_RAW", 2352, 702, 150, true },
	            { 3, "AUDIO", 2352, 200, 0, false } };
	std::vector<trk> t(a, a + 3);
	bytes d; std::vector<meta> m;
	cd_image(t, d, m);
	std::string p = write_chd("vcd.chd", d, 2448 * 8, 2448, m);
	check("[4] mounts on the VCD slot", dvd_chd_mount(p.c_str()), DVD_CHD_VCD);
	check("[4] the audio track is left out", t_size, 333 + 702);
	check("[4] track 2's start", t_start[1], 333 + 150);
	check("[4] wrong bytes, track 1 (not byte-swapped)", wrong_audio(0, 1, 0, 333), 0);
	check("[4] wrong bytes, track 2", wrong_audio(333, 2, 0, 702), 0);
	src_close_all();

	printf("[5] 2336-byte Mode 2 sectors get their sync and header back\n");
	trk b = { 1, "MODE2", 2336, 90, 0, false };
	d.clear(); m.clear();
	cd_image(std::vector<trk>(1, b), d, m);
	p = write_chd("mode2.chd", d, 2448 * 8, 2448, m);
	check("[5] mounts on the VCD slot", dvd_chd_mount(p.c_str()), DVD_CHD_VCD);
	uint8_t f[2352 * 90];
	t_vcd(0, 90, f);
	int bad = 0;
	for (int s = 0; s < 90; s++)
	{
		uint8_t pre[16]; dvd_cue_raw_prefix(pre, s);
		bad += memcmp(pre, f + s * 2352, 16) != 0;
		for (int i = 0; i < 2336; i++) bad += f[s * 2352 + 16 + i] != disc_byte(1, s, i);
	}
	check("[5] wrong bytes", bad, 0);
	src_close_all();
}

static void refuse(const char *what, const std::string &p, const char *why)
{
	g_info[0] = 0; t_src = SRC_NONE;
	check(what, dvd_chd_mount(p.c_str()), DVD_CHD_NONE);
	check("    nothing is opened", t_src, SRC_NONE);
	check("    nothing is left open", g_chd == 0, 1);
	check_str("    and it says why", g_info, why);
}

static void test_refusals(void)
{
	printf("[6] what it will not play\n");
	bytes d(64 * 1024, 1);
	std::vector<meta> none, m(1);
	refuse("[6] a CHD that needs its parent", write_chd("child.chd", d, 4096, 2048, none, true), "changes to another CHD");
	m[0].tag = "GDDD"; m[0].text = "CYLS:2,HEADS:16,SECS:4,BPS:512";
	refuse("[6] a hard disk", write_chd("hd.chd", d, 4096, 512, m), "not a DVD or CD");
	m[0].tag = "CHGD"; m[0].text = "TRACK:1 TYPE:MODE1_RAW SUBTYPE:NONE FRAMES:8 PAD:0 PREGAP:0 PGTYPE:MODE1 PGSUB:NONE POSTGAP:0";
	refuse("[6] a GD-ROM", write_chd("gd.chd", bytes(2448 * 8), 2448 * 8, 2448, m), "GD-ROM");
	refuse("[6] raw data in other units", write_chd("raw.chd", d, 4096, 512, none), "not a DVD or CD");
	m[0].tag = "CHT2"; m[0].text = "TRACK:1 TYPE:AUDIO SUBTYPE:NONE FRAMES:900 PREGAP:0 PGTYPE:AUDIO PGSUB:RW POSTGAP:0";
	refuse("[6] tracks longer than the image", write_chd("long.chd", bytes(2448 * 80), 2448 * 8, 2448, m), "do not fit");
	m[0].text = "TRACK:1 TYPE:SOMETHING SUBTYPE:NONE FRAMES:8 PREGAP:0 PGTYPE:X PGSUB:RW POSTGAP:0";
	refuse("[6] an unknown track type", write_chd("type.chd", bytes(2448 * 8), 2448 * 8, 2448, m), "unknown type SOMETHING");
	trk x = { 1, "MODE1_RAW", 2352, 40, 0, false };
	bytes c; std::vector<meta> cm; cd_image(std::vector<trk>(1, x), c, cm);
	refuse("[6] a data CD", write_chd("data.chd", c, 2448 * 8, 2448, cm), "Cannot play this CHD");
	std::string junk = dir + "/junk.chd";
	FILE *f = fopen(junk.c_str(), "wb"); fwrite(d.data(), 1, d.size(), f); fclose(f);
	refuse("[6] a file that is not a CHD", junk, "Cannot play this CHD");
	refuse("[6] a missing file", dir + "/nope.chd", "cannot open");

	printf("[7] the format's limits\n");
	std::vector<trk> t;
	for (int i = 1; i <= 99; i++) { trk y = { i, "AUDIO", 2352, 5, 0, false }; t.push_back(y); }
	c.clear(); cm.clear(); cd_image(t, c, cm);
	check("[7] 99 tracks mount", dvd_chd_mount(write_chd("t99.chd", c, 2448 * 8, 2448, cm).c_str()), DVD_CHD_DISC);
	check("[7] all 99 are there", cue_lay.ntracks, 99);
	check("[7] wrong bytes, track 99", wrong_audio(98 * 5, 99, 0, 5), 0);
	src_close_all();
}

// A 5 GB image in a sparse file: every offset past 32 bits.
static void test_big(void)
{
	printf("[8] past 4 GB\n");
	const uint32_t hunk = 65536;
	bytes one(hunk);
	for (size_t i = 0; i < hunk; i++) one[i] = disc_byte(3, i / 2048, i % 2048);
	std::string p = write_chd("big.chd", one, hunk, 2048, std::vector<meta>());
	const uint64_t logical = 5ull << 30;
	const uint32_t hunks = (uint32_t)(logical / hunk);
	FILE *f = fopen(p.c_str(), "r+b");
	bytes v; be(v, logical, 8); fseek(f, 32, SEEK_SET); fwrite(v.data(), 1, 8, f);
	bytes map; uint32_t base = 124 + 4 * hunks, first = (base + hunk - 1) / hunk;
	for (uint32_t i = 0; i < hunks; i++) be(map, first + i, 4);
	fseek(f, 124, SEEK_SET); fwrite(map.data(), 1, map.size(), f);
	fseeko(f, (off_t)(first + hunks - 1) * hunk, SEEK_SET); fwrite(one.data(), 1, hunk, f); fclose(f);
	check("[8] mounts", dvd_chd_mount(p.c_str()), DVD_CHD_DISC);
	check("[8] its size", t_size, (long long)logical);
	bytes b(hunk);
	check("[8] reads its last 32 sectors", t_sec((uint32_t)(logical / 2048) - 32, b.data(), 32), 32);
	check("[8] bytes that differ", memcmp(b.data(), one.data(), hunk) != 0, 0);
	src_close_all();
}

// ---- images chdman compressed ----------------------------------------------
static bytes served(int kind)
{
	int n = kind == DVD_CHD_VCD ? (int)t_size : cue_lay.nsectors;
	bytes b((size_t)n * 2352);
	for (int v = 0; v < n; v += 27) dvd_cue_read_frames(v, v + 27 > n ? n - v : 27, &b[(size_t)v * 2352]);
	return b;
}

static void test_chdman(const char *tool)
{
	printf("[9] images compressed by chdman\n");
	std::string null = " >/dev/null 2>&1", q = std::string(tool) + " ";
	bytes d; const int N = 6000;
	for (int s = 0; s < N; s++) for (int i = 0; i < 2048; i++) d.push_back(s % 3 ? disc_byte(1, s, i) : (uint8_t)s);
	std::string iso = dir + "/c.iso";
	FILE *f = fopen(iso.c_str(), "wb"); fwrite(d.data(), 1, d.size(), f); fclose(f);
	const char *dvdc[] = { "none", "zlib", "lzma", "zstd", "huff", "flac" };
	for (int k = 0; k < 6; k++)
	{
		std::string out = dir + "/c_" + dvdc[k] + ".chd";
		char w[100]; snprintf(w, sizeof(w), "[9] DVD, %s: identical to the .iso", dvdc[k]);
		if (system((q + "createdvd -f -i " + iso + " -o " + out + " -c " + dvdc[k] + null).c_str())) { check(w, -1, 0); continue; }
		bytes b(d.size());
		int ok = dvd_chd_mount(out.c_str()) == DVD_CHD_DISC && t_size == d.size() && t_sec(0, b.data(), N) == N;
		check(w, ok ? memcmp(b.data(), d.data(), d.size()) != 0 : -1, 0);
		src_close_all();
	}

	// One bin with INDEX 00 pregaps, as a CD ripper writes it: audio, and a Video CD.
	for (int vcd = 0; vcd < 2; vcd++)
	{
		std::string stem = dir + (vcd ? "/rv" : "/ra"), cue = stem + ".cue";
		const int len[3] = { 777, 1010, 604 };
		bytes bin;
		for (int t = 0; t < 3; t++) for (int s = 0; s < len[t]; s++)
		{
			size_t at = bin.size(); bin.resize(at + 2352);
			for (int i = 0; i < 2352; i++) bin[at + i] = disc_byte(t + 1, s / 3, i / 5);
			if (vcd && t < 2) dvd_cue_raw_prefix(&bin[at], (int)(at / 2352));
		}
		f = fopen((stem + ".bin").c_str(), "wb"); fwrite(bin.data(), 1, bin.size(), f); fclose(f);
		f = fopen(cue.c_str(), "w");
		fprintf(f, "FILE \"%s\" BINARY\n", vcd ? "rv.bin" : "ra.bin");
		const char *dt = vcd ? "MODE2/2352" : "AUDIO";
		fprintf(f, "  TRACK 01 %s\n    INDEX 01 00:00:00\n  TRACK 02 %s\n    INDEX 00 00:10:27\n    INDEX 01 00:12:27\n"
		           "  TRACK 03 AUDIO\n    INDEX 00 00:23:62\n    INDEX 01 00:25:62\n", dt, dt);
		fclose(f);
		int ck = dvd_cue_mount(cue.c_str());
		if (ck == DVD_CUE_VCD) t_size = cue_lay.nsectors;
		bytes want = ck ? served(ck == DVD_CUE_VCD ? DVD_CHD_VCD : DVD_CHD_DISC) : bytes();
		int starts = cue_lay.track_vsec[1];
		dvd_cdinfo_toc wt = t_toc;
		src_close_all();
		const char *cdc[] = { "none", "cdzl", "cdlz", "cdzs", "cdfl" };
		for (int k = 0; k < 5; k++)
		{
			std::string out = stem + "_" + cdc[k] + ".chd";
			char w[100]; snprintf(w, sizeof(w), "[9] %s, %s: identical to the .cue", vcd ? "Video CD" : "audio CD", cdc[k]);
			if (system((q + "createcd -f -i " + cue + " -o " + out + " -c " + cdc[k] + null).c_str())) { check(w, -1, 0); continue; }
			int kind = dvd_chd_mount(out.c_str());
			bytes got = kind ? served(kind) : bytes();
			check(w, !want.empty() && got == want ? 0 : 1, 0);
			if (!k) check("    track 2's start", cue_lay.track_vsec[1], starts);
			if (!k && !vcd) check("    the same disc ID", memcmp(&t_toc, &wt, sizeof(wt)) != 0, 0);
			src_close_all();
		}
	}
}

int main(void)
{
	char tmp[] = "/tmp/dvdchdXXXXXX";
	dir = mkdtemp(tmp);
	test_dvd();
	test_audio(false);
	test_audio(true);
	test_vcd();
	test_refusals();
	test_big();
	const char *tool = getenv("CHDMAN");
	if (tool && *tool) test_chdman(tool);
	else printf("[9] SKIPPED: no chdman (set CHDMAN=<path> to check images it compressed)\n");
	if (system(("rm -rf " + dir).c_str())) {}
	printf(fail ? "dvd_chd_test: FAILURES\n" : "dvd_chd_test: ALL GREEN\n");
	return fail;
}
