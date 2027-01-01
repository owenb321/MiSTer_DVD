// flat_fw_host.cpp -- the firmware's running-time probe (dvd/fw/rd_flat.h) against the Main's
// (main/support/dvd/dvd_flat.cpp) on the host, over the same file.
//   flat_fw_host <file> [<rate>]
// With a rate (tools/flat_fixture.py's), both must give exactly that. Without one (a real
// file) the firmware must agree with the Main to six frames: it stops looking sooner.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
void user_io_set_index(unsigned char) {}
void user_io_set_download(unsigned char, int = 0) {}
void user_io_file_tx_data(const uint8_t *, uint32_t) {}
char *getFullPath(const char *p) { return (char *)p; }
#define DVD_LIN_TOC_LOG_PATH "/dev/null"
#define DVD_FLAT_LOG_PATH "/dev/null"
#include "dvd_lin_toc.cpp"
#include "dvd_flat.cpp"

namespace fw {
#define FW_HOST
#define FW_XMEM
#define FW_XDATA
#define FW_XGP
#define W_FAULT 0x17u
#define C4(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)
static int img = -1;
static uint8_t pbuf[2048];
static uint32_t reads = 0, w[32], entry = 0, commits = 0;
static uint32_t PB32(uint32_t o)
{
	return pbuf[o & 2047] | pbuf[(o + 1) & 2047] << 8 | pbuf[(o + 2) & 2047] << 16 | (uint32_t)pbuf[(o + 3) & 2047] << 24;
}
static void uv_poll(void) {}
static int fl_taken(void) { return 0; }
static void uv_w(uint32_t k, uint32_t v) { w[k] = v; if (k == 0x19u) entry = v; if (k == 0x1Bu) commits++; }
static int uv_rd(uint32_t lba);
static void vt_put(uint32_t, uint32_t, uint32_t, uint32_t, uint32_t) {}
#include "rd_udf.h"
#include "rd_uvts.h"
#include "rd_vr.h"
#include "rd_flat.h"
static int uv_rd(uint32_t lba)
{
	if (lba >= uv.total) { printf("  FAIL a read past the end (%u of %u)\n", lba, uv.total); exit(1); }
	reads++;
	memset(pbuf, 0, sizeof pbuf);
	return pread(img, pbuf, 2048, (off_t)lba * 2048) > 0;
}
}

int main(int argc, char **argv)
{
	struct stat st;
	if (argc < 2 || (fw::img = open(argv[1], O_RDONLY)) < 0 || fstat(fw::img, &st)) { printf("  FAIL cannot open\n"); return 1; }
	fw::uv.total = (uint32_t)(((uint64_t)st.st_size + 2047) / 2048);
	fw::fl_open(fw::uv.total);
	uint32_t got = fw::commits ? fw::entry >> 10 & 0xFFFFu : 0;
	uint16_t main_r = 0; char why[160] = "";
	if (!dvd_flat_probe(fd_read, &fw::img, (uint64_t)st.st_size, &main_r, why, sizeof why)) main_r = 0;
	int ok = fw::commits <= 1 && (!fw::commits || (fw::w[0x18] == 0 && fw::entry >> 26 == 1u && (fw::entry & 1023u) == 0 &&
	         fw::w[0x1A] == fw::uv.total && fw::w[0x1B] == (3u << 12 | 1u)));
	if (argc > 2) ok = ok && got == (uint32_t)atoi(argv[2]) && main_r == atoi(argv[2]);
	else {
		double secs = main_r ? fw::uv.total * 10.0 / main_r : 0, tol = main_r * 0.24 / (secs > 0 ? secs : 1) + 1;
		ok = ok && !got == !main_r && got + tol >= main_r && main_r + tol >= got;
	}
	printf("  %s %s: firmware %u, Main %u (%s), %u reads\n", ok ? "PASS" : "FAIL", strrchr(argv[1], '/') ? strrchr(argv[1], '/') + 1 : argv[1], got, main_r, why, fw::reads);
	return !ok;
}
