/* bench_pgc.c -- the phase 1 cycle-budget benchmark: parse every PGC of one VTS.
 *
 * The work the reader's PGC states do on each hop (S_PGC_MAT .. S_PGC_CELLCHK): find
 * VTS_PGCIT through the VTSI, walk its search pointers, and for each PGC read the
 * header, the audio/subpicture controls, the palette, the program map, every cell
 * playback entry and the command table into structures sized to the spec maxima
 * (CLAUDE.md "Design to the DVD spec maximum"). One MARK before and after each PGC
 * gives its cycle count at the bench's clock; one TRACE per PGC (a fold of every field
 * it parsed) lets the RTL, the ISS and the host build be compared.
 *
 * The IFO is a read-only window at 0x2000_0000 (the bench's +IFO region, as the real
 * design's sector buffer would be), 64 KiB, zero past the file. The host build reads
 * the same bytes from argv[1].
 */
#include "mmio.h"
#include "xmem.h"
/* -DPGC_XMEM (bench_pgc_x, run_fw_cpu.sh [xmem]): the parser runs from DDR3 */
#ifdef PGC_XMEM
#define PGC_FN FW_XMEM
#define PGC_RO __attribute__((section(".xtext.ro")))   /* data reads through the window too */
#else
#define PGC_FN
#define PGC_RO __attribute__((section(".rodata.fnv")))   /* gcc files const volatile as .sdata */
#endif

#define IFO_WIN 65536u

#ifdef FW_HOST
static uint8_t ifo_buf[IFO_WIN];
static uint32_t rd8(uint32_t o) { return o < IFO_WIN ? ifo_buf[o] : 0; }
#else
#define IFO_BASE ((const volatile uint8_t *)0x20000000u)
static uint32_t rd8(uint32_t o) { return o < IFO_WIN ? IFO_BASE[o] : 0; }
#endif

static uint32_t rd16(uint32_t o) { return rd8(o) << 8 | rd8(o + 1); }
#ifdef BENCH_BYTEWISE
static uint32_t rd32(uint32_t o) { return rd16(o) << 16 | rd16(o + 2); }
#else
/* aligned big-endian words in one load (most IFO fields are 4-aligned) */
static inline uint32_t bswap32(uint32_t v)
{ return v >> 24 | (v >> 8 & 0xff00u) | (v << 8 & 0xff0000u) | v << 24; }
static uint32_t rd32(uint32_t o)
{
    if ((o & 3) || o + 4 > IFO_WIN)
        return rd16(o) << 16 | rd16(o + 2);
#ifdef FW_HOST
    return (uint32_t)ifo_buf[o] << 24 | ifo_buf[o + 1] << 16 | ifo_buf[o + 2] << 8 | ifo_buf[o + 3];
#else
    return bswap32(*(const volatile uint32_t *)(0x20000000u + o));
#endif
}
#endif

/* spec maxima: 255 cells, 99 programs, 8 audio and 32 subpicture streams, 16 palette
 * entries, 128 commands (pre + post + cell, each count at most 128 in total) */
struct cell {
    uint32_t cat, time, first, ilvu_end, last_vobu, last;
};
struct pgc {
    uint32_t nprog, ncell, time_s, prohib;
    uint32_t next, prev, goup, mode, still;
    uint32_t audio[8], subp[32], palette[16];
    uint32_t prog_map[99];
    struct cell cells[255];
    uint32_t npre, npost, ncmd;
    uint8_t cmds[128][8];
    uint32_t bad;           /* a count over a spec maximum (never truncated silently) */
};
static struct pgc P;

static uint32_t bcd(uint32_t b) { return (b >> 4) * 10 + (b & 15); }

PGC_FN static void parse_pgc(uint32_t o)
{
    P.bad = 0;
    P.nprog = rd8(o + 2);
    P.ncell = rd8(o + 3);
    if (P.nprog > 99) { P.bad++; P.nprog = 99; }
    P.time_s = bcd(rd8(o + 4)) * 3600 + bcd(rd8(o + 5)) * 60 + bcd(rd8(o + 6));
    P.prohib = rd32(o + 8);
    for (int i = 0; i < 8; i++)  P.audio[i] = rd16(o + 0x0c + 2 * i);
    for (int i = 0; i < 32; i++) P.subp[i] = rd32(o + 0x1c + 4 * i);
    P.next = rd16(o + 0x9c);
    P.prev = rd16(o + 0x9e);
    P.goup = rd16(o + 0xa0);
    P.still = rd8(o + 0xa2);
    P.mode = rd8(o + 0xa3);
    for (int i = 0; i < 16; i++) P.palette[i] = rd32(o + 0xa4 + 4 * i);
    uint32_t cmd_o = rd16(o + 0xe4), map_o = rd16(o + 0xe6), cpb_o = rd16(o + 0xe8);
    for (uint32_t i = 0; i < P.nprog; i++)
        P.prog_map[i] = map_o ? rd8(o + map_o + i) : 0;
    for (uint32_t i = 0; i < P.ncell && cpb_o; i++) {
        uint32_t c = o + cpb_o + 24 * i;
        struct cell *e = &P.cells[i];
        e->cat = rd32(c);
        e->time = rd32(c + 4);
        e->first = rd32(c + 8);
        e->ilvu_end = rd32(c + 12);
        e->last_vobu = rd32(c + 16);
        e->last = rd32(c + 20);
    }
    P.npre = P.npost = P.ncmd = 0;
    if (cmd_o) {
        uint32_t t = o + cmd_o;
        P.npre = rd16(t);
        P.npost = rd16(t + 2);
        P.ncmd = rd16(t + 4);
        uint32_t n = P.npre + P.npost + P.ncmd;
        if (n > 128) { P.bad++; n = 128; }
        for (uint32_t k = 0; k < n; k++)
            for (int b = 0; b < 8; b++)
                P.cmds[k][b] = (uint8_t)rd8(t + 8 + 8 * k + b);
    }
}

/* a fold of every field parsed: the three builds must agree on it */
static const volatile uint32_t fnv[2] PGC_RO = { 2166136261u, 16777619u };

PGC_FN static uint32_t fold(void)
{
    uint32_t h = fnv[0];
    const uint32_t p = fnv[1];
#define F(v) (h = (h ^ (uint32_t)(v)) * p)
    F(P.nprog); F(P.ncell); F(P.time_s); F(P.prohib); F(P.next); F(P.prev); F(P.goup);
    F(P.still); F(P.mode); F(P.bad);
    for (int i = 0; i < 8; i++)  F(P.audio[i]);
    for (int i = 0; i < 32; i++) F(P.subp[i]);
    for (int i = 0; i < 16; i++) F(P.palette[i]);
    for (uint32_t i = 0; i < P.nprog; i++) F(P.prog_map[i]);
    for (uint32_t i = 0; i < P.ncell; i++) {
        F(P.cells[i].cat); F(P.cells[i].time); F(P.cells[i].first);
        F(P.cells[i].ilvu_end); F(P.cells[i].last_vobu); F(P.cells[i].last);
    }
    F(P.npre); F(P.npost); F(P.ncmd);
    uint32_t n = P.npre + P.npost + P.ncmd;
    for (uint32_t k = 0; k < n && k < 128; k++)
        for (int b = 0; b < 8; b++) F(P.cmds[k][b]);
#undef F
    return h;
}

/* the CPU's data memory in DDR3 (XDATA, xdata.h): in bench_pgc_x this array is there, in the
 * other builds it is ordinary memory, and the traces must be equal. Bytes, halfwords and words
 * at every lane, read back in another order, with a line re-read after a store into it. */
#ifdef PGC_XMEM
__attribute__((section(".xdata")))
#endif
static volatile union { uint32_t w[64]; uint16_t h[128]; uint8_t b[256]; } xd;
PGC_FN static uint32_t xdata_test(void)
{
    uint32_t f = 0, i;
    for (i = 0; i < 64; i++) xd.w[i] = 0x01020304u + i * 0x11111111u;
    for (i = 0; i < 256; i += 7) xd.b[i] = (uint8_t)(i ^ 0x5Au);
    for (i = 0; i < 128; i += 5) xd.h[i] = (uint16_t)(i << 8 | 0xA5u);
    for (i = 64; i-- > 0;) f = (f << 1 | f >> 31) ^ xd.w[i];
    for (i = 0; i < 32; i++) {              /* read, store into the same line, read again */
        uint32_t a = xd.w[i];
        xd.b[4u * i + (i & 3u)] ^= 0xFFu;
        f = (f << 1 | f >> 31) ^ a ^ (xd.w[i] * 3u);
    }
#ifdef PGC_XMEM                             /* the image is read-only: a store is dropped */
    { volatile uint32_t *img = (volatile uint32_t *)0x40000100u; uint32_t was = *img;
      *img = ~was;
      f += img[16] - img[16] + (*img ^ was); }
#endif
    return f;
}

int main(int argc, char **argv)
{
#ifdef FW_HOST
    if (argc < 2) { fprintf(stderr, "usage: bench_pgc.host <ifo.bin>\n"); return 2; }
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    size_t n = fread(ifo_buf, 1, IFO_WIN, f);
    (void)n;
    fclose(f);
#else
    (void)argc; (void)argv;
#endif
    /* VTSI: "DVDVIDEO-VTS" at 0; VTS_PGCIT sector at 0xcc */
    if (rd32(0) != 0x44564456u) DONE(2);                 /* "DVDV" */
    uint32_t pgcit = rd32(0xcc) * 2048;
    if (pgcit == 0 || pgcit + 8 > IFO_WIN) DONE(3);
    uint32_t nsrp = rd16(pgcit);
    TRACE(nsrp);
    TRACE(xdata_test());
    uint32_t pgcs = 0;
    for (uint32_t s = 0; s < nsrp; s++) {
        uint32_t po = pgcit + rd32(pgcit + 8 + 8 * s + 4);
        if (po + 0xec > IFO_WIN) { TRACE(0xffffffffu); continue; }
        MARK(2 * s + 1);
        parse_pgc(po);
        MARK(2 * s + 2);            /* the parse only; the fold is the bench's */
        uint32_t h = fold();
        TRACE(P.ncell << 24 | P.nprog << 16 | (P.time_s & 0xffff));
        TRACE(h);
        pgcs++;
    }
    TRACE(pgcs);
    DONE(1);
    return 1;
}
