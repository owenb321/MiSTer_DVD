// vcd_sub_host.cpp -- the firmware's subtitle converter (dvd/fw/pbsub.h) on the host: packets in
// through a pretend dvd/cd_sub.sv, DVD units out, as text for tools/vcd_sub.py to judge.
//   vcd_sub_host <script>      S <stream>          the Subtitle choice (pb.sub)
//                              C <clock>           the display clock, 90 kHz, at once
//                              P <pts or -1> <hex> a packet, from the byte after its substream
//                              T <n>               n visits
// out: "light clock <c> <on> {<x1> <x2> <y1> <y2> <contrasts> <4 x RRGGBB>, or -} x 2", the areas; and
//      "unit pts <p> clock <c> pal <4 x RRGGBB> <hex>", then "fault <n> visits <most a unit took>"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <deque>
#include <vector>
#define FW_HOST
#define FW_XDATA
#define FW_XGP
#include "xmem.h"
#undef FW_XMEM
#define FW_XMEM
#include "io.h"
#undef FW_IN
#undef FW_OUT
#undef FW_OV
#undef FW_CYCLES
static uint32_t cyc;                              // a loop turn is about 45 cycles
#define FW_CYCLES (cyc += 45u)
static uint32_t fault, ovw[128], outs[32], held, hlw[8];
static uint64_t clk90;
struct B { uint32_t v; uint64_t pts; };
static std::deque<B> fifo;
static uint32_t fw_in(uint32_t k)
{
	if (k == IN_SUB) return (fifo.empty() ? 0 : fifo.front().v | 0x80000000u | (uint32_t)(fifo.front().pts >> 32 & 1) << SUB_I_PTS32);
	if (k == IN_SUB_PTS) return fifo.empty() ? 0xDEADBEEFu : (uint32_t)fifo.front().pts;
	printf("FAIL input %u\n", k); exit(1);
}
static std::vector<uint8_t> unit; static uint64_t upts;
static uint32_t upal[4];
static void done()
{
	if (unit.empty()) return;
	printf("unit pts %llu clock %llu pal %06X %06X %06X %06X ", (unsigned long long)upts, (unsigned long long)clk90, upal[0], upal[1], upal[2], upal[3]);
	for (uint8_t b : unit) printf("%02x", b);
	printf("\n"); unit.clear();
}
static struct Out { uint32_t k; void operator=(uint32_t v) {
	uint32_t o = outs[k]; outs[k] = v;
	if (k != OUT_SUB) return;
	if ((o ^ v) & SUB_O_POP) { if (fifo.empty()) { printf("FAIL a pop of nothing\n"); exit(1); } fifo.pop_front(); }
	if ((o ^ v) & SUB_O_PUSH) {
		if (v >> SUB_O_FIRST & 1) { done(); upts = (uint64_t)(v >> SUB_O_PTS32 & 1) << 32 | outs[OUT_SUB_PTS]; }
		else if (unit.empty()) { printf("FAIL a unit without its first byte\n"); exit(1); }
		unit.push_back((uint8_t)v);
	} } } out_;
static Out &fw_out(uint32_t k) { out_.k = k; return out_; }
#define FW_IN(k) fw_in(k)
#define FW_OUT(k) fw_out(k)
#define FW_OV(k) ovw[k]
#define OV_PAL 0x70u
#define W_FAULT 0
#define VC_NONE 0xFFFFFFFFu
#define PB_SEL 0
enum { HW_X, HW_Y, HW_COLI, HW_STATE };
static void area(uint32_t x, uint32_t y, uint32_t c)
{
	printf(" %u %u %u %u %04X", x >> 20 & 1023, x >> 8 & 1023, y >> 12 & 1023, y & 1023, c & 0xFFFF);
	for (int i = 0; i < 4; i++) printf(" %06X", ovw[0x70 + (c >> (16 + 4 * i) & 15)]);
}
static void hl_w(uint32_t a, uint32_t v)
{
	hlw[a] = v;
	static int n; if (a != HW_STATE) return;
	if (++n > 1000) { printf("FAIL the areas change without end\n"); exit(1); }
	printf("light clock %llu %u", (unsigned long long)clk90, v >> 12 & 1);
	if (v >> 12 & 1) area(hlw[HW_X], hlw[HW_Y], hlw[HW_COLI]);
	if ((v >> 12 & 1) && outs[OUT_SUB_HX] >> 31) area(outs[OUT_SUB_HX], outs[OUT_SUB_HY], outs[OUT_SUB_HC]); else printf(" -");
	printf("\n");
}
#define HL_W(a, v) hl_w(a, v)
static uint32_t &rdw(uint32_t) { return fault; }
#define RD_W(k) rdw(k)
static struct { uint32_t sub; } pb;
static uint8_t xd_run[98304];
#include "pal.h"
#include "pbsub.h"
static uint32_t took, most;
static void visit(uint32_t n)
{
	while (n--) {
		uint32_t sent = sb.sent, k = (uint32_t)(clk90 >> 11) << VCD_I_STC;
		sb_pass(k);
		if (sb.st == 1u) took++; else { if (took > most) most = took; took = 0; }
		if (sb.sent != sent && !unit.empty()) {          // a whole unit went out: its colours as they are now
			uint32_t p = 0;                 // the SET_COLOR nibbles say which four
			uint32_t c = unit[2] << 8 | unit[3];
			for (int i = 0; i < 4; i++) { p = (unit[c + 6 + (i > 1)] >> (i & 1 ? 0 : 4)) & 15; upal[3 - i] = ovw[OV_PAL + p]; }
			done();
		}
	}
}
int main(int argc, char **argv)
{
	FILE *f = fopen(argc > 1 ? argv[1] : "", "r");
	if (!f) { printf("FAIL no script\n"); return 1; }
	memset(&sb, 0xA5, sizeof sb); memset(xd_run, 0xA5, sizeof xd_run);
	static char line[600000]; char c; 
	while (fgets(line, sizeof line, f)) {
		char *p = line + 1; c = line[0];
		if (c == 'S') pb.sub = strtoul(p, 0, 0);
		else if (c == 'C') clk90 = strtoull(p, 0, 0);
		else if (c == 'T') visit(strtoul(p, 0, 0));
		else if (c == 'P') {
			long long t = strtoll(p, &p, 0); while (*p == ' ') p++;
			size_t n = strspn(p, "0123456789abcdef") / 2;
			for (size_t i = 0; i < n; i++) {
				unsigned b; sscanf(p + 2 * i, "%2x", &b);
				fifo.push_back({ b | (i == 0 ? 0x40000000u : 0) | (i == n - 1 ? 0x10000000u : 0) | (t >= 0 ? 0x20000000u : 0), t < 0 ? 0x1FFFFFFFFull : (uint64_t)t });
			}
			for (int g = 0; !fifo.empty() && g < 400000; g++) visit(1);
			if (!fifo.empty()) held++;
		}
	}
	printf("fault %u visits %u held %u\n", fault, most, held);
	return 0;
}
