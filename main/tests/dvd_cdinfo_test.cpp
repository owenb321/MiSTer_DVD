// dvd_cdinfo_test.cpp -- host-side tests for the audio CD text module (dvd_cdinfo.cpp):
// CD-Text packs, the user's file, character conversion, the disc ID, the wire blob
// (against tools/cdtext_ref.py's, $CDTEXT_REF) and the order of the sources.
//
// Built and run by main/tests/run_tests.sh, which auto-discovers *_test.cpp.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <string>
#include <vector>
#include <sys/stat.h>

static int fail = 0;
static void check(const char *what, long long got, long long want)
{
	if (got != want) { printf("  FAIL %-58s got %lld want %lld\n", what, got, want); fail = 1; }
	else               printf("  ok   %-58s %lld\n", what, got);
}
static void check_eq(const char *what, const char *got, const char *want)
{
	if (strcmp(got, want)) { printf("  FAIL %-58s \"%s\" (want \"%s\")\n", what, got, want); fail = 1; }
	else                     printf("  ok   %-58s \"%s\"\n", what, got);
}

static int      up_count = 0, up_index = -1, up_dl = 0;
static std::vector<uint8_t> up;
void user_io_set_index(unsigned char i)            { up_index = i; }
void user_io_set_download(unsigned char e, int = 0) { up_dl += e ? 1 : -1; }
void user_io_file_tx_data(const uint8_t *a, uint32_t n)
{ up_count++; up.assign(a, a + n); if (up_dl != 1) up_index = -2; }
static std::string g_root;
const char *getRootDir(void) { return g_root.c_str(); }

static int g_lookup_on = 0;
int user_io_status_get(const char *o, int = 0) { return g_lookup_on && !strcmp(o, "[86]"); }
// The drive: READ TOC format 5 answered from g_disc_text, and the read-ahead's worker:
// the job is kept, to be run when a test says so.
#include <stdarg.h>
#include <sys/ioctl.h>
#include <scsi/sg.h>
static std::vector<uint8_t> g_disc_text;
static int g_cmds = 0, g_cmd_ms = 0, g_ra_on = 1;
static int fake_ioctl(int, unsigned long, void *p)
{
	struct sg_io_hdr *io = (struct sg_io_hdr *)p;
	g_cmds++; g_cmd_ms = (int)io->timeout;
	io->info = SG_INFO_OK; io->resid = 0;
	size_t n = io->dxfer_len < g_disc_text.size() ? io->dxfer_len : g_disc_text.size();
	memcpy(io->dxferp, g_disc_text.data(), n);
	io->resid = (int)(io->dxfer_len - n);
	return 0;
}
static void (*g_job)(void) = 0;
static uint32_t g_ahead = 0;
int  dvd_ra_active(void) { return g_ra_on; }
void dvd_ra_job(void (*j)(void), uint32_t a) { g_job = j; g_ahead = a; }
#define ioctl fake_ioctl
#include "dvd_cdinfo.cpp"
#undef ioctl

// ---- a CD-Text writer, from the format: strings in track order per type -----------
struct Packs {
	std::vector<uint8_t> b;
	int seq;
	Packs() : b(4, 0), seq(0) {}
	void raw(int type, int track, int block, int pos, const uint8_t *d, int dbcc = 0)
	{
		uint8_t p[18] = { (uint8_t)type, (uint8_t)track, (uint8_t)seq++,
		                  (uint8_t)(dbcc << 7 | block << 4 | pos) };
		memcpy(p + 4, d, 12);
		uint16_t c = cdtext_crc(p, 16);
		p[16] = c >> 8; p[17] = (uint8_t)c;
		b.insert(b.end(), p, p + 18);
	}
	void text(int type, int block, const std::vector<std::string> &s, int dbcc = 0)
	{
		std::string all;
		std::vector<int> tr, pos;
		for (size_t i = 0; i < s.size(); i++)
			for (size_t k = 0; k <= s[i].size(); k++)
			{ all += k < s[i].size() ? s[i][k] : '\0'; tr.push_back((int)i); pos.push_back(k > 15 ? 15 : (int)k); }
		while (all.size() % 12) { all += '\0'; tr.push_back(0); pos.push_back(0); }
		for (size_t i = 0; i < all.size(); i += 12)
			raw(type, tr[i], block, pos[i], (const uint8_t *)all.data() + i, dbcc);
	}
	void size(int block, int charset, int lang0, int lang1)
	{
		uint8_t d[12] = { (uint8_t)charset };
		raw(0x8F, 0, block, 0, d);
		memset(d, 0, 12); raw(0x8F, 1, block, 0, d);
		d[4] = (uint8_t)lang0; d[5] = (uint8_t)lang1; raw(0x8F, 2, block, 0, d);
	}
	const uint8_t *done() { int n = (int)b.size() - 2; b[0] = n >> 8; b[1] = (uint8_t)n; b[2] = 1; b[3] = 1; return b.data(); }
};

static dvd_cdinfo_text T;
static char why[120];
static int parse(Packs &p) { p.done(); return dvd_cdinfo_parse_cdtext(p.b.data(), p.b.size(), &T, why, sizeof(why)); }

static std::string slurp(const std::string &p)
{
	std::string s; FILE *f = fopen(p.c_str(), "rb");
	if (!f) return s;
	int c; while ((c = fgetc(f)) != EOF) s += (char)c;
	fclose(f); return s;
}

int main()
{
	printf("=== [1] characters ===\n");
	char a[DVD_CDINFO_STR];
	dvd_cdinfo_ascii("Beyonc\xC3\xA9 \xE2\x80\x93 D\xC3\xA9j\xC3\xA0 Vu", 0, a, sizeof(a));
	check_eq("UTF-8 accents and dash", a, "Beyonce - Deja Vu");
	dvd_cdinfo_ascii("Bj\xF6rk", 0, a, sizeof(a));
	check_eq("not UTF-8: read as Latin-1", a, "Bjork");
	dvd_cdinfo_ascii("\xC3\xA9", 1, a, sizeof(a));
	check_eq("Latin-1 asked for is never guessed as UTF-8", a, "A(c)");
	dvd_cdinfo_ascii("\xE2\x80\x9CIt\xE2\x80\x99s\xE2\x80\x9D", 0, a, sizeof(a));
	check_eq("curly quotes", a, "\"It's\"");
	dvd_cdinfo_ascii("\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E", 0, a, sizeof(a));
	check_eq("nothing drawable: empty, not ???", a, "");
	dvd_cdinfo_ascii("  two   spaces \n", 0, a, sizeof(a));
	check_eq("spaces folded, controls dropped", a, "two spaces");
	dvd_cdinfo_ascii(std::string(400, 'z').c_str(), 0, a, sizeof(a));
	check("bounded", (long long)strlen(a), DVD_CDINFO_STR - 1);

	printf("=== [2] CD-Text ===\n");
	std::vector<std::string> ti, pe;
	ti.push_back("The Album"); ti.push_back("First Song With A Rather Long Name"); ti.push_back("Two"); ti.push_back("Three\xE9");
	pe.push_back("Band"); pe.push_back("\t"); pe.push_back("Guest"); pe.push_back("\t");
	{
		Packs p; p.text(0x80, 0, ti); p.text(0x81, 0, pe); p.size(0, 0, 9, 0);
		check("strings found", parse(p), 8);
		check_eq("album", T.title[0], "The Album");
		check_eq("a title over several packs", T.title[1], "First Song With A Rather Long Name");
		check_eq("Latin-1 accent", T.title[3], "Threee");
		check_eq("tab repeats the album artist", T.artist[1], "Band");
		check_eq("tab repeats the track before", T.artist[3], "Guest");
		// a lost pack: the strings it touched are gone, the later ones keep their tracks
		Packs q; q.text(0x80, 0, ti); q.b[4 + 18 + 7] ^= 0x55;      // the second title pack
		check("one bad pack: still readable", parse(q) > 0, 1);
		check_eq("...the album before it is whole", T.title[0], "The Album");
		check_eq("...the broken title is left out", T.title[1], "");
		check_eq("...the titles after it are on their own track", T.title[2], "Two");
		check("...and it is reported", strstr(why, "1 of") != 0, 1);
	}
	{
		std::vector<std::string> jp(1, "\x93\xFA\x96\x7B"), fr(1, "Le Disque"), en(1, "The Disc");
		Packs p; p.text(0x80, 0, jp, 1); p.size(0, 0x80, 0x69, 0x0F); p.text(0x80, 1, fr); p.size(1, 0, 0x69, 0x0F);
		parse(p); check_eq("a Japanese block is passed over", T.title[0], "Le Disque");
		Packs q; q.text(0x80, 0, fr); q.size(0, 0, 0x0F, 0x09); q.text(0x80, 1, en); q.size(1, 0, 0x0F, 0x09);
		parse(q); check_eq("English is preferred", T.title[0], "The Disc");
		Packs r; r.text(0x80, 0, jp, 1); r.size(0, 0x80, 0x69, 0);
		check("only Japanese: nothing", parse(r), 0);
		check("...and says why", strstr(why, "0x80") != 0, 1);
	}
	{
		Packs p; p.done();
		check("an empty answer", dvd_cdinfo_parse_cdtext(p.b.data(), 4, &T, why, sizeof(why)), 0);
		check("a zero-length answer", dvd_cdinfo_parse_cdtext(p.b.data(), 0, &T, why, sizeof(why)), 0);
		Packs z; z.text(0x80, 0, ti);
		for (size_t i = 4; i < z.b.size(); i += 18) z.b[i + 16] = z.b[i + 17] = 0;
		check("CRCs zeroed by the drive are accepted", parse(z) > 0, 1);
		srand(7);                                          // noise: no crash, bounded
		for (int k = 0; k < 2000; k++)
		{
			Packs n; n.b.resize(4 + 18 * (rand() % 40));
			for (size_t i = 4; i < n.b.size(); i++) n.b[i] = (uint8_t)rand();
			for (size_t i = 4; i < n.b.size(); i += 18) { n.b[i] = 0x80 + rand() % 2; n.b[i + 3] &= 0x0F; n.b[i + 16] = n.b[i + 17] = 0; }
			parse(n);
		}
		printf("  ok   2000 random answers\n");
	}

	printf("=== [3] the user's file ===\n");
	const char *f = "\xEF\xBB\xBF# my disc\r\nalbum = Mine\r\nartist=Me\r\n1.title=One = 1\n12.artist=Other\n0.title=x\n100.title=x\njunk\n";
	dvd_cdinfo_text U;
	check("strings", dvd_cdinfo_parse_file(f, strlen(f), &U), 4);
	check_eq("album", U.title[0], "Mine");
	check_eq("a value may hold '='", U.title[1], "One = 1");
	check_eq("track artist", U.artist[12], "Other");

	printf("=== [4] the disc ID ===\n");
	char id[29];
	dvd_cdinfo_toc d; memset(&d, 0, sizeof(d));
	d.first = 1; d.last = 6; d.leadout = 95462 - 150;
	int o[6] = { 150, 15363, 32314, 46592, 63414, 80489 };
	for (int i = 0; i < 6; i++) d.lba[i + 1] = o[i] - 150;
	check("computed", dvd_cdinfo_disc_id(&d, id), 0);
	check_eq("MusicBrainz's own worked example", id, "49HHV7Eb8UKF3aQiNmu1GR8vKTY-");
	dvd_cdinfo_toc e = d;                                  // the same audio with a data session behind it
	e.last = 7; e.lba[7] = e.leadout + 11400; e.data[7] = 1; e.leadout += 50000;
	dvd_cdinfo_disc_id(&e, id);
	check_eq("an enhanced CD: the audio session's ID", id, "49HHV7Eb8UKF3aQiNmu1GR8vKTY-");
	for (int i = 1; i <= 6; i++) e.data[i] = 1;
	check("no audio: no ID", dvd_cdinfo_disc_id(&e, id), -1);

	printf("=== [5] the blob ===\n");
	static uint8_t out[DVD_CDINFO_MAX_BLOB];
	int cut, num[99];
	for (int i = 0; i < 99; i++) num[i] = i + 1;
	memset(&T, 0, sizeof(T));
	strcpy(T.title[0], "Songs & Dances"); strcpy(T.artist[0], "The Example Band");
	strcpy(T.title[1], "Opening (Live)"); strcpy(T.artist[1], "The Example Band");
	strcpy(T.title[2], "It's a Very Long Title That Cannot Fit On One Line"); strcpy(T.artist[2], "Guest @ Home");
	int n = dvd_cdinfo_encode(&T, num, 3, out, sizeof(out), &cut);
	std::string ref = slurp(std::string(getenv("CDTEXT_REF") ? getenv("CDTEXT_REF") : ".") + "/small.bin");
	check("the reference blob exists", ref.size() > 0, 1);
	check("equals tools/cdtext_ref.py's", std::string((char *)out, n) == ref, 1);
	check("nothing cut", cut, 0);
	for (int i = 0; i <= 99; i++) { memset(T.title[i], 'a' + i % 26, 100); T.title[i][100] = 0; snprintf(T.artist[i], DVD_CDINFO_STR, "x%d", i); }
	n = dvd_cdinfo_encode(&T, num, 99, out, sizeof(out), &cut);
	check("99 long titles fit", n > 5200 && n <= DVD_CDINFO_MAX_BLOB, 1);
	check("whole entries", n % 6, 0);
	check("the cut is reported", cut > 20 && cut < 100, 1);
	check("a cut string ends in ...", !memcmp(out + 8 + cut - 3, "...", 4), 1);
	int nul = 0; for (int i = 8; i < n; i++) nul += !out[i];
	check("every string is there", nul >= 200 && nul < 206, 1);
	memset(&T, 0, sizeof(T));
	check("no text: nothing to send", dvd_cdinfo_encode(&T, num, 3, out, sizeof(out), &cut), 0);

	printf("=== [6] the order of the sources ===\n");
	char tmpl[] = "/tmp/cdinfoXXXXXX";
	g_root = mkdtemp(tmpl);
	dvd_cdinfo_text S; memset(&S, 0, sizeof(S)); strcpy(S.title[0], "From the sheet");
	dvd_cdinfo_open(-1, &d, &S, num, 6);
	check("nothing is sent from the open", up_count, 0);
	dvd_cdinfo_service(); dvd_cdinfo_service();
	check("sent once", up_count, 1);
	check("on index 249, inside a download", up_index, 249);
	check("the sheet's text", memmem(up.data(), up.size(), "From the sheet", 14) != 0, 1);
	mkdir((g_root + "/games").c_str(), 0755); mkdir((g_root + "/games/DVD").c_str(), 0755);
	mkdir((g_root + "/games/DVD/cdinfo").c_str(), 0755);
	FILE *w = fopen((g_root + "/games/DVD/cdinfo/49HHV7Eb8UKF3aQiNmu1GR8vKTY-.txt").c_str(), "w");
	fputs("album=From the file\n", w); fclose(w);
	dvd_cdinfo_open(-1, &d, &S, num, 6); dvd_cdinfo_service();
	check("the file wins over the sheet", memmem(up.data(), up.size(), "From the file", 13) != 0, 1);
	dvd_cdinfo_open(-1, &d, &S, num, 6); dvd_cdinfo_close(); dvd_cdinfo_service();
	check("closed before the tick: nothing sent", up_count, 2);
	dvd_cdinfo_open(-1, &d, 0, num, 0); dvd_cdinfo_service();
	check("no tracks: nothing sent", up_count, 2);

	printf("=== [7] the lookup ===\n");
	std::string file = g_root + "/games/DVD/cdinfo/49HHV7Eb8UKF3aQiNmu1GR8vKTY-.txt", args = g_root + "/args";
	unlink(file.c_str());
	mkdir((g_root + "/Scripts").c_str(), 0755);
	#define TICKS(c) for (int i = 0; i < 300 && !(c); i++) { dvd_cdinfo_service(); usleep(10000); }
	#define SCRIPT(body) { FILE *q = fopen((g_root + "/Scripts/cd_lookup.py").c_str(), "w"); \
		fprintf(q, "import sys, os, time\nopen('%s','a').write('|'.join(sys.argv[1:]) + '\\n')\n%s", args.c_str(), body); fclose(q); }
	SCRIPT("os.makedirs(os.path.dirname(sys.argv[6]), exist_ok=True)\nopen(sys.argv[6],'w').write('1.title=Looked up\\n')\n");
	up_count = 0;
	dvd_cdinfo_open(-1, &d, 0, num, 6); dvd_cdinfo_service();
	check("Off: nobody is asked", g_child, -1);
	g_lookup_on = 1;
	dvd_cdinfo_service(); check("turned On mid-disc: asked", g_child > 0, 1);
	check("...without waiting for it", up_count, 0);
	TICKS(up_count);
	check("the answer is sent", memmem(up.data(), up.size(), "Looked up", 9) != 0, 1);
	check_eq("the question", slurp(args).c_str(), ("--id|49HHV7Eb8UKF3aQiNmu1GR8vKTY-|--toc|1 6 95462 150 15363 32314 46592 63414 80489|--out|" + file + "\n").c_str());
	dvd_cdinfo_open(-1, &d, 0, num, 6); dvd_cdinfo_service();
	check("the next time it is a file: not asked again", g_child, -1);
	unlink(file.c_str()); unlink(args.c_str());
	dvd_cdinfo_open(-1, &d, &S, num, 6); dvd_cdinfo_service();
	check("a sheet with only an album name is asked about", g_child > 0, 1);
	TICKS(g_child < 0); dvd_cdinfo_close(); unlink(file.c_str());
	strcpy(S.title[1], "Named");
	dvd_cdinfo_open(-1, &d, &S, num, 6); dvd_cdinfo_service();
	check("one that names its tracks is not", g_child, -1);
	unlink(args.c_str()); SCRIPT("sys.exit(1)\n");
	dvd_cdinfo_open(-1, &d, 0, num, 6); dvd_cdinfo_service(); TICKS(g_child < 0);
	for (int i = 0; i < 20; i++) { dvd_cdinfo_service(); usleep(2000); }
	std::string asked = slurp(args);
	check("not known: asked once, not again", (long long)(asked.size() && asked.find('\n') == asked.size() - 1), 1);
	SCRIPT("time.sleep(30)\n");
	dvd_cdinfo_open(-1, &d, 0, num, 6); dvd_cdinfo_service();
	pid_t was = g_child;
	dvd_cdinfo_close();
	check("an eject ends it", was > 0 && kill(was, 0) == -1, 1);
	unlink((g_root + "/Scripts/cd_lookup.py").c_str());
	dvd_cdinfo_open(-1, &d, 0, num, 6); dvd_cdinfo_service();
	check("no script: no lookup", g_child, -1);

	// A real drive took 6.4 s to say a disc has no CD-Text: the poll thread may not ask.
	printf("=== [8] CD-Text from the drive ===\n");
	SCRIPT("sys.exit(1)\n"); unlink(args.c_str()); up_count = 0; g_cmds = 0;
	Packs k;
	k.text(0x80, 0, { "Disc Album", "One", "Two" });
	g_disc_text = k.b;
	g_disc_text[0] = (uint8_t)((k.b.size() - 2) >> 8); g_disc_text[1] = (uint8_t)(k.b.size() - 2);
	g_disc_text[2] = g_disc_text[3] = 0;
	dvd_cdinfo_open(5, &d, 0, num, 6);
	dvd_cdinfo_service(); dvd_cdinfo_service();
	check("the poll thread sends the drive nothing", g_cmds, 0);
	check("the worker is handed the question", g_job != 0, 1);
	check("...for when twice the limit is buffered (bytes)", (long long)g_ahead * 2048 >= 2LL * 15 * 176400 - 2048, 1);
	check("no lookup before the disc has answered", g_child, -1);
	if (g_job) g_job();
	check("asked with a limit over the 6.4 s seen", g_cmds == 2 && g_cmd_ms > 7000, 1);
	check("nothing is sent from the worker", up_count, 0);
	dvd_cdinfo_service(); dvd_cdinfo_service();
	check("the disc's text is sent, once", up_count == 1 && memmem(up.data(), up.size(), "Disc Album", 10), 1);
	check("named: no lookup", g_child, -1);
	g_disc_text.assign({ 0, 2, 0, 0 }); g_job = 0; g_cmds = 0;
	dvd_cdinfo_open(5, &d, 0, num, 6); dvd_cdinfo_service();
	if (g_job) g_job();
	check("a disc with none: one command", g_cmds, 1);
	dvd_cdinfo_service(); dvd_cdinfo_service();
	check("...and then the lookup", g_child > 0, 1);
	dvd_cdinfo_close(); g_job = 0;
	dvd_cdinfo_open(5, &d, 0, num, 6); dvd_cdinfo_service();
	if (g_job) g_job();
	dvd_cdinfo_close(); up_count = 0;
	g_job = 0; dvd_cdinfo_open(5, &d, 0, num, 6); dvd_cdinfo_service();
	check("the next disc is asked afresh", g_job != 0 && g_child < 0, 1);
	dvd_cdinfo_close(); g_ra_on = 0; g_cmds = 0;
	dvd_cdinfo_open(5, &d, 0, num, 6); dvd_cdinfo_service(); dvd_cdinfo_service();
	check("no read-ahead: no CD-Text, the lookup still", g_cmds == 0 && g_child > 0, 1);
	dvd_cdinfo_close();
	if (system(("rm -rf " + g_root).c_str())) {}

	printf(fail ? "dvd_cdinfo_test: FAIL\n" : "dvd_cdinfo_test: PASS\n");
	return fail;
}
