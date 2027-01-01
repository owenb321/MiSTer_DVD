// vcd_fw_host.cpp -- the firmware's VCD tables and menus (dvd/fw/rd_vcd.h, pbc.h) on the host,
// driven by a script beside a pretend player. tools/vcd_model.py runs the same script through
// its own reading of the White Book; the two traces must be the same text.
//   vcd_fw_host <image> [<script>]        no script: the tables only
// Script: "<tick> K <key>", "<tick> N|P <steps>", "<tick> S <sector>" (a seek), "<tick> M 0|1"
// (Disc Menus), "<tick> A 0" (Audio, twice), "<tick> V <mask>" (streams the demux meets, until
// the next jump), "<tick> D 0|1" (does the audio ever run dry), "<tick> G <n>" (a triggered sector: its
// picture is n clock steps on), "<tick> Z 0" (the viewer's Play/Pause), "<tick> Q".
// The pretend player: one block a tick, parked at the item's end, dry 20 ticks later. Its clock steps
// every other tick, and shows the last stream's time for five ticks after a jump.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#define FW_HOST
#define _Static_assert static_assert
#define FW_XMEM
#define FW_XDATA
#define FW_XGP
#define FW_XOV
#define W_FAULT 0x17u
#define W_TOC_START 0x18u
#define W_TOC_ENT 0x19u
#define W_TOC_TOT 0x1Au
#define W_TOC_GO 0x1Bu
#define JOB_ON 0x80000000u
#define JOB_ITEM 0x10000000u
#define C4(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)
#define SEC(x) (x)
static int img = -1;
static uint8_t pbuf[2048];
static uint32_t fault = 0, commits = 0, tocn = 0, toc_s[2048], toc_e[2048], toc_tot, toc_hdr;
static uint32_t rdw[64], RD_JOB = 0, vcd_on = 0, vc_ok = 0, vcd_t0 = 0, FW_EVENTS_, now_, reads;
static uint32_t in_lin, in_ctl = 1u << 17, in_vcd = 0, in_flags = 0, in_geo = 0, in_trk = 0;
#define IN_LIN_CTL 12
#define LIN_C_RAW (1u << 17)
#define IN_TOC_HDR 20
#define IN_TOC_TOT 21
#define IN_TOC_LIN 24
#define TOC_H_N 0x7ffu
#define TOC_H_VALID (1u << 11)
#define TOC_H_GEN_SH 12
#define TOC_H_DIR (1u << 16)
#define TOC_H_MAG_SH 17
#define IN_VCD 36
#define VCD_I_SEQ 5
#define VCD_I_MENUS 9
#define VCD_I_SEEN 10
#define VCD_I_STC 19
#define IN_TRICK 26
#define TRK_F_TRG_SH 4
#define VCD_O_PAUSE 10
#define VCD_O_TRICK 11
#define VCD_O_AUD 3
#define VCD_O_CH 4
#define VCD_O_SUB 6
#define VCD_O_SKIND 7
#define IN_SCR_FLAGS 4
#define IN_OV_GEO 1
#define OVG_PAUSE (1u << 25)
#define SCR_F_AUD_DRY 0x40u
#define SCR_F_VBUF_EMPTY 0x80u
#define VCD_O_MENU 2
#define EV_TOC_SKIP 0x800u
#define EV_LINK 0x20000u
#define FW_CYCLES 0u
#define FW_EVENTS FW_EVENTS_
static uint32_t fw_in(uint32_t k)
{
	switch (k) {
	case IN_LIN_CTL: return in_ctl;
	case IN_TOC_HDR: return toc_hdr;
	case IN_TOC_TOT: return toc_tot;
	case IN_TOC_LIN: return in_lin;
	case IN_VCD: return in_vcd;
	case IN_SCR_FLAGS: return in_flags;
	case IN_OV_GEO: return in_geo;
	case IN_TRICK: return in_trk << TRK_F_TRG_SH;
	}
	printf("  FAIL an input nobody has: %u\n", k); exit(1);
}
#define FW_IN(k) fw_in(k)
static uint32_t fw_o[32];
#define FW_OUT(k) fw_o[k]
#define OUT_VCD 22
#define RD_W(k) rdw[k]
#define RD_R(k) in_lin                         /* only R_MAPBLK is asked for */
static uint32_t fw_ovw[128], hlw[4];
#define FW_OV(k) fw_ovw[k]
#define OV_PAL 0x70u
#define HW_X 0
#define HW_Y 1
#define HW_COLI 2
#define HW_STATE 3
#define HL_W(k, v) (hlw[k] = (v))
static uint32_t PB32(uint32_t o) { return pbuf[o & 2047] | pbuf[(o + 1) & 2047] << 8 | pbuf[(o + 2) & 2047] << 16 | (uint32_t)pbuf[(o + 3) & 2047] << 24; }
static uint32_t PB8(uint32_t o) { return pbuf[o & 2047]; }
static void uv_poll(void) {}
static uint32_t cs;
static void uv_w(uint32_t k, uint32_t v)
{
	if (k == W_FAULT) fault = 1;
	else if (k == W_TOC_START) cs = v;
	else if (k == W_TOC_ENT) { if (tocn < 2048) { toc_s[tocn] = cs; toc_e[tocn++] = v; } }
	else if (k == W_TOC_TOT) toc_tot = v;
	else if (k == W_TOC_GO) { commits++; toc_hdr = (v & 0x7FFu) | TOC_H_VALID; if ((v & 0xFFFu) != tocn) { printf("  FAIL committed %u of %u\n", v & 0xFFF, tocn); exit(1); } tocn = 0; }
}
static int uv_rd(uint32_t lba);
static void vt_put(uint32_t, uint32_t, uint32_t, uint32_t, uint32_t) {}
#include "rd_udf.h"
#include "rd_uvts.h"
#include "rd_vr.h"
#include "rd_vcd.h"
#define PB_NO_SUB
static uint32_t sb_pass(uint32_t) { return 0; }
static void own_scrub(void) {}
static uint32_t own_trick(uint32_t, uint32_t) { return 0; }      // its own bench: vcd_trick_tb.sv
#include "pbc.h"
static uint32_t lastlba = VC_NONE;
static int uv_rd(uint32_t lba)
{
	if (lba >= uv.total) { printf("  FAIL a read past the end (%u of %u)\n", lba, uv.total); exit(1); }
	if (lba == lastlba) return 1;
	lastlba = lba; reads++;
	memset(pbuf, 0, sizeof pbuf);
	return pread(img, pbuf, 2048, (off_t)lba * 2048) > 0;
}
static void trace(uint32_t t)
{
	static char old[256];
	char b[256], box[40] = "none";
	if (hlw[HW_STATE] >> 12 & 1u) snprintf(box, sizeof box, "%u-%u,%u-%u", hlw[HW_X] >> 20 & 1023u, hlw[HW_X] >> 8 & 1023u, hlw[HW_Y] >> 12 & 1023u, hlw[HW_Y] & 1023u);
	if (fw_ovw[OV_PAL + 1] != 0xFFFFFFu && box[0] != 'n') { printf("  FAIL a box with no colour\n"); exit(1); }
	snprintf(b, sizeof b, "%s list %X item %u %s num %u%s pops %u:%u box %s out %u play %u-%u%s",
	         pb.mode == PB_LINEAR ? "linear" : pb.mode == PB_LIST ? "in" : "stopped", pb.mode == PB_LINEAR ? 0 : pb.o,
	         pb.mode == PB_LIST && !PB_SEL ? pb.i : 0,
	         pb.st == PS_PLAY ? "plays" : pb.st == PS_WAIT ? "waits" : "holds", pb.num, pb.dig ? "-" : "", pb.pop, pb.shown, box, fw_o[OUT_VCD],
	         pb.start, pb.end, in_geo ? " paused" : "");
	if (strcmp(b, old) || rdw[W_IT_GO] != VC_NONE) printf("%u %s%s\n", t, rdw[W_IT_GO] != VC_NONE ? "GO " : "", b);
	strcpy(old, b);
}
int main(int argc, char **argv)
{
	struct stat st;
	if (argc < 2 || (img = open(argv[1], O_RDONLY)) < 0 || fstat(img, &st)) { printf("  FAIL cannot open\n"); return 1; }
	uv.total = (uint32_t)(((uint64_t)st.st_size + 2047) / 2048);
	memset(&vc, 0xA5, sizeof vc); memset(&pb, 0xA5, sizeof pb);      // DDR3 holds rubbish at power-up
	int ok = vc_open((uint32_t)st.st_size);
	if (!ok) { printf("no tables fault %u\n", fault); return 0; }
	printf("tables %s entries %u films %u segments %u at %u psd %u unit %u fault %u\n", vc.svcd ? "SVCD" : "VCD", vc.nent, vc.ntrk, vc.nseg, vc.seg0, vc.psd, vc.mult, fault);
	for (uint32_t i = 2; i < 100; i++) if (xd_vtrk[i].start != VC_NONE) printf("film %u %u-%u\n", i, xd_vtrk[i].start, xd_vtrk[i].end);
	for (uint32_t i = 0; i < vc.nent; i++) printf("entry %u film %u at %u toc %X %X\n", i, xd_ventt[i], xd_vent[i], toc_s[i], toc_e[i]);
	{ uint32_t h = 2166136261u; for (uint32_t i = 0; i < vc.psd; i++) h = (h ^ xd_ifo[i]) * 16777619u; printf("psd hash %08X\n", h); }
	if (!vc.srn) printf("no times\n");
	else {
		printf("times %u step %u\n", vc.srn, vc.srq);
		uint32_t x = 12345, st[100], n = 0;
		for (uint32_t i = 2; i < 100; i++) if (xd_vtrk[i].start != VC_NONE) st[n++] = SR_BLK(xd_vtrk[i].start);
		if (sr_secs(st[0] - 5, 0, st[0]) != VC_NONE) { printf("  FAIL a time before the films\n"); return 1; }
		st[n] = toc_tot;
		for (uint32_t i = 0; i < 300; i++) {
			x = (x * 1103515245u + 12345u) & 0x7fffffffu;
			uint32_t s = st[i % n], e = st[i % n + 1], b = i % 7 ? s + (x >> 8) % (e - s + 1) : e, d = (x >> 4) % 4000u;
			uint32_t secs = sr_secs(b, s, e), on = sr_off(b, 1, d), back = sr_off(b, 0, d);
			printf("at %u of %u-%u: %u s, %u/16 on %u back %u\n", b, s, e, secs, d, on, back);
		}
	}
	if (reads > 200 + vc.psd / 1024) { printf("  FAIL %u reads\n", reads); return 1; }
	if (argc < 3) return 0;
	FILE *f = fopen(argv[2], "r");
	if (!f) { printf("  FAIL no script\n"); return 1; }
	uint32_t at, v, pos = 0, end = 0, parked = 0, dries = 1, on = 1, zero = 0, ran = 0, shown = 0, count = 0, asked = 0; char c;
	vcd_on = vc_ok = 1;
	rdw[W_IT_GO] = VC_NONE;
	int more = fscanf(f, "%u %c %u", &at, &c, &v) == 3;
	for (uint32_t t = 0; more; t++) {
		if (t && !in_geo) { if (parked) parked++; else if (++pos == end) parked = 1; ran++; }
		uint32_t ev = 0;
		while (more && at == t) {
			if (c == 'K') in_vcd = (in_vcd & ~31u & ~(15u << 5)) | v | (((in_vcd >> 5) + 1) & 15u) << 5;
			if (c == 'N' || c == 'P') { toc_hdr = (toc_hdr & 0xFFFu) | v << TOC_H_MAG_SH | (c == 'N' ? TOC_H_DIR : 0); ev = EV_TOC_SKIP; }
			if (c == 'S') { pos = v * 2352u / 2048u; parked = 0; zero = v; ran = count = 0; in_geo = 0; }
			if (c == 'G') { count = count % 15u + 1u; in_trk = (zero + ran / 2u + v) & 8191u; }
			if (c == 'Z') in_geo ^= OVG_PAUSE;
			if (c == 'M') on = v;
			if (c == 'A') pb_audio();
			if (c == 'V') in_vcd |= v << 10;
			if (c == 'N' || c == 'P' || c == 'S') in_vcd &= ~(511u << 10);
			if (c == 'D') dries = v;
			if (c == 'Q') return 0;
			more = fscanf(f, "%u %c %u", &at, &c, &v) == 3;
		}
		if (ran >= 5u) shown = zero + ran / 2u;
		in_vcd = (in_vcd & ~(1u << 9) & 0x7FFFFu) | on << 9 | shown << VCD_I_STC;
		in_trk = (in_trk & 8191u) | count << 13;
		in_lin = pos;
		in_flags = parked > 20 && dries ? 0xC0u : 0;
		RD_JOB = parked ? JOB_ITEM : 0;
		now_ += PB_TICK;
		if (vcd_pass(now_, ev) & EV_TOC_SKIP) { printf("  FAIL the skip was left\n"); return 1; }
		if (rdw[W_IT_GO] != VC_NONE) hlw[HW_STATE] = 0;      // the flush clears it
		if (rdw[W_IT_GO] != VC_NONE) { pos = rdw[W_IT_GO]; parked = 0; in_vcd &= ~(511u << 10); zero = pb.start; ran = count = in_geo = 0; }
		if (rdw[W_IT_END]) end = rdw[W_IT_END];
		if (rdw[W_IT_GO] != VC_NONE && (pos >= end || rdw[W_IT_POS] != (pb.start * 2352u - pos * 2048u ? 2352u - (pb.start * 2352u - pos * 2048u) : 0))) { printf("  FAIL a bad item: %u-%u pos %u\n", pos, end, rdw[W_IT_POS]); return 1; }
		pb.popped = pb.pop;
		uint32_t ask = fw_o[OUT_VCD] >> VCD_O_PAUSE & 1u;
		if (ask != asked) in_geo = ask ? OVG_PAUSE : 0;
		asked = ask;
		uint32_t word = fw_o[OUT_VCD];
		fw_o[OUT_VCD] &= (1u << VCD_O_PAUSE) - 1u;
		trace(t);
		fw_o[OUT_VCD] = word;
		rdw[W_IT_GO] = VC_NONE;
	}
	return 0;
}
