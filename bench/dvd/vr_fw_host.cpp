// vr_fw_host.cpp -- the firmware's UDF and DVD-VR readers (dvd/fw/rd_udf.h, rd_vr.h) against
// the Main's (main/support/dvd/dvd_udf.cpp, dvd_vr.cpp), on the host, over the same image.
//
//   vr_fw_host <image> [<fixture dir>]
//   vr_fw_host <image> -dvd <list of VIDEO_TS's files>     (dvd/fw/rd_uvts.h; tools/udf_dvd_fixture.py)
//
// Scored: the claim, the number of protected recordings, every virtual sector's place on the
// disc (or "reads as zeros") and the aspect it forces, and the track table, entry by entry.
// With a fixture directory, also its manifest and expected.bin, which owe nothing to either
// reader (tools/check_vr_oracles.py). Prints "PASS ..." or the first differences and exits 1.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <string>

// ---- the rest of Main (as main/tests/dvd_vr_test.cpp has it) ----
static int info_calls = 0;
void InfoMessage(const char *, int = 2000, const char * = 0) { info_calls++; }
char *getFullPath(const char *p) { static char full[1024]; snprintf(full, sizeof(full), "%s", p); return full; }
int dvd_launch_ui_busy(void) { return 0; }
#define DVD_VR_TEST
#define DVD_VR_LOG_PATH "/dev/null"
static int drive_read10(int, uint32_t, uint8_t *, uint32_t) { return -1; }
static int find_drive(char *, int) { return -1; }
static uint32_t drive_sectors(int) { return 0; }
static uint8_t up_blob[16 + 8 * 1100];
static uint32_t up_len = 0;
void user_io_set_index(unsigned char) {}
void user_io_set_download(unsigned char, int = 0) {}
void user_io_file_tx_data(const uint8_t *a, uint32_t n) { if (n <= sizeof(up_blob)) { memcpy(up_blob, a, n); up_len = n; } }
#define DVD_LIN_TOC_LOG_PATH "/dev/null"
#include "dvd_lin_toc.cpp"
#include "dvd_udf.cpp"
#include "dvd_vr.cpp"
#include "dvd_readahead.cpp"

// ---- the firmware, its sector window backed by the image ----
namespace fw {
#define FW_HOST
#define FW_XMEM
#define FW_XDATA
#define FW_XGP
#define W_FAULT 0x17u
#define C4(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)
static int img = -1;
static uint8_t pbuf[2048];
static int faults = 0, cprm = -1, toc_n = 0, toc_ok = 0;
static uint32_t reads = 0, toc_start, toc_tot;
static struct { uint32_t start, blk10, rec; } toc[1024];
static uint32_t PB32(uint32_t o)
{
	return pbuf[o & 2047] | pbuf[(o + 1) & 2047] << 8 | pbuf[(o + 2) & 2047] << 16 | (uint32_t)pbuf[(o + 3) & 2047] << 24;
}
static void uv_poll(void) {}
static void uv_w(uint32_t k, uint32_t v);
static int uv_rd(uint32_t lba);
#include "rd_udf.h"
#include "rd_uvts.h"
#include "rd_vr.h"
static std::string vt_log;                              // rd_uvts.h's files, in the order given
static void vt_put(uint32_t set, uint32_t what, uint32_t lba, uint32_t blocks, uint32_t bytes)
{
	char b[80]; snprintf(b, sizeof b, "%u %u %u %u %u\n", set, what, lba, blocks, bytes); vt_log += b;
}
static int uv_rd(uint32_t lba)
{
	if (uv.res == lba + 1u) return 1;
	if (lba >= uv.total) { uv.why = UE_RANGE; return 0; }
	uv.fcur = 0; reads++;
	if (pread(img, pbuf, 2048, (off_t)lba * 2048) != 2048) return 0;
	uv.res = lba + 1u;
	return 1;
}
static void uv_w(uint32_t k, uint32_t v)
{
	switch (k) {
	case W_FAULT: faults++; break;
	case W_CPRM: cprm = (int)v; break;
	case W_TOC_START: toc_start = v; break;
	case W_TOC_ENT:
		if ((v & 1023u) != (uint32_t)toc_n) { printf("toc entry %u out of order\n", v & 1023u); exit(1); }
		toc[toc_n].start = toc_start; toc[toc_n].blk10 = v >> 10 & 0xFFFFu; toc[toc_n].rec = v >> 26; toc_n++; break;
	case W_TOC_TOT: toc_tot = v; break;
	case W_TOC_GO: toc_ok = (v >> 12 == 1u && (v & 0x7FFu) == (uint32_t)toc_n); break;
	default: printf("unexpected write %02x\n", k); exit(1);
	}
}
}

static int errs = 0;
#define BAD(...) do { if (errs++ < 8) { printf("  FAIL "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static std::string man(const std::string &m, const char *key)
{
	size_t i = m.find(std::string("\n") + key + "=");
	if (i == std::string::npos) return "";
	i += strlen(key) + 2;
	return m.substr(i, m.find('\n', i) - i);
}
static std::string slurp(const std::string &p)
{
	std::string s; FILE *f = fopen(p.c_str(), "rb"); char b[65536]; size_t n;
	if (!f) return s;
	while ((n = fread(b, 1, sizeof b, f)) > 0) s.append(b, n);
	fclose(f);
	return s;
}

int main(int argc, char **argv)
{
	if (argc < 2) return 2;
	struct stat st;
	fw::img = open(argv[1], O_RDONLY);
	if (fw::img < 0 || fstat(fw::img, &st)) { printf("  FAIL cannot open %s\n", argv[1]); return 1; }
	fw::uv.total = (uint32_t)(st.st_size / 2048);
	uint32_t res = fw::vr_open();
	if (argc > 3 && !strcmp(argv[2], "-dvd")) {             // VIDEO_TS: against a list of its files
		std::string want = slurp(argv[3]);
		if (res != fw::VR_DVD || fw::faults || want.empty() || fw::vt_log != want) {
			printf("  FAIL %s: verdict %u (why %u), %d fault(s), files:\n%s", argv[1], res, fw::uv.why, fw::faults, fw::vt_log.c_str());
			return 1;
		}
		printf("  PASS %s: DVD-Video, the files of %s, %u reads\n", argv[1], argv[3], fw::reads);
		return 0;
	}

	int claim = dvd_vr_open_image(argv[1]);
	if ((res == fw::VR_PLAY) != claim) BAD("claim: firmware %u (why %u), Main %d", res, fw::uv.why, claim);
	if (fw::faults) BAD("%d firmware fault(s)", fw::faults);
	if (claim && res == fw::VR_PLAY) {
		if (fw::vr.total != g_total) BAD("stream: %u sectors, Main %u", fw::vr.total, g_total);
		if (fw::toc_tot != g_total || !fw::toc_ok) BAD("track table: total %u, committed %d", fw::toc_tot, fw::toc_ok);
		dvd_lin_toc_service();
		int n = up_blob[6] | up_blob[7] << 8;
		if (n != fw::toc_n) BAD("track table: %d entries, Main %d", fw::toc_n, n);
		for (int i = 0; i < n && i < fw::toc_n; i++) {
			const uint8_t *e = up_blob + 16 + 8 * i;
			if (le32(e) != fw::toc[i].start || le16(e + 4) != fw::toc[i].blk10 || (e[6] & 1) != (int)fw::toc[i].rec)
				BAD("entry %d: %u:%u:%u, Main %u:%u:%u", i, fw::toc[i].start, fw::toc[i].blk10, fw::toc[i].rec, le32(e), le16(e + 4), e[6]);
		}
		for (uint32_t b = 0; b < g_total && b < fw::vr.total; b++) {
			const vr_seg *g = seg_of(b);
			uint32_t lba, run, i = fw::vr_run_of(b), at = b + fw::xd_run[i].delta;
			int rec = udf_file_map(&g_vro, g->vro + (b - g->virt), &lba, &run);
			if (rec ? at != lba : at >= 16) BAD("sector %u: at %u, Main %u (recorded %d)", b, at, lba, rec);
			if (fw::xd_run[i].asp != g->aspect) BAD("sector %u: aspect %u, Main %u", b, fw::xd_run[i].asp, g->aspect);
		}
	}
	if (argc > 2) {
		std::string m = "\n" + slurp(std::string(argv[2]) + "/manifest.txt"), t;
		std::string x = slurp(std::string(argv[2]) + "/expected.bin");
		if (atoi(man(m, "claim").c_str()) != (res == fw::VR_PLAY)) BAD("claim: %u, manifest %s", res, man(m, "claim").c_str());
		if (res == fw::VR_PLAY) {
			for (int i = 0; i < fw::toc_n; i++)
				t += (i ? "," : "") + std::to_string(fw::toc[i].start) + ":" + std::to_string(fw::toc[i].blk10) + ":" + std::to_string(fw::toc[i].rec);
			if (t != man(m, "toc")) BAD("track table %s, manifest %s", t.c_str(), man(m, "toc").c_str());
			if (fw::cprm != atoi(man(m, "protected").c_str())) BAD("protected %d, manifest %s", fw::cprm, man(m, "protected").c_str());
			for (uint32_t b = 0; b < fw::vr.total; b++) {
				uint8_t s[2048]; uint32_t i = fw::vr_run_of(b);
				if (pread(fw::img, s, 2048, (off_t)(b + fw::xd_run[i].delta) * 2048) != 2048) memset(s, 0xEE, 2048);
				if (fw::xd_run[i].asp) fix_aspect(s, fw::xd_run[i].asp);
				if ((b + 1) * 2048 > x.size() || memcmp(s, x.data() + b * 2048, 2048)) BAD("sector %u is not expected.bin's", b);
			}
			if (x.size() != fw::vr.total * 2048ull) BAD("%u sectors, expected.bin %zu bytes", fw::vr.total, x.size());
		} else if (man(m, "variant") == "allcprm" && res != fw::VR_NONE) BAD("all protected, but the verdict is %u", res);
	}
	if (errs) { printf("  FAIL %s: %d difference(s)\n", argv[1], errs); return 1; }
	printf("  PASS %s: %s, %u sectors in %u run(s), %d entries, %d protected, %u spared, %u reads\n",
	       argv[1], res == fw::VR_PLAY ? "plays" : res == fw::VR_NONE ? "nothing playable" : "not claimed", fw::vr.total,
	       fw::vr.nrun, fw::toc_n, fw::cprm, fw::uv.nsp, fw::reads);
	return 0;
}
