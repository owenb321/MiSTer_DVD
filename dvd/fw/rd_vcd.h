/* rd_vcd.h -- a VCD or SVCD's own tables (docs/firmware_model.md 4r, docs/vcd_svcd.md).
 *
 * A raw (2352-byte) image that starts at the disc's first track holds, at fixed sectors, what a
 * player needs: INFO (LSN 150), ENTRIES (151: where the films and their chapters start) and the
 * play sequence descriptors, the menus (PSD, from 184; its extended form is a file). They are
 * read once, in the mount, on the coroutine (coro.h), into DDR3. pbc.h runs the menus.
 *
 * ⚠ A SECTOR'S PLACE IN THE FILE IS NOT ITS ADDRESS ON THE DISC. A rip in several files leaves
 * a track's pregap out or keeps it, so every address is looked up by the sector's own header
 * (vc_at), and one that cannot be found refuses the tables.
 *
 * Anything missing, damaged or out of order: no tables, and the disc plays from end to end as it
 * always did. Sizes are the White Book's most: 98 tracks, 500 entries, 1,980 segments, a PSD of
 * 512 KB (it shares xd_ifo with the DVD-VR index: a disc is never both).
 */
#pragma once
#define W_IT_GO    0x04u                       /* start the item: its first block. Last (4r) */
#define W_IT_END   0x0Cu                       /* the block after the one with its last byte; 0: none */
#define W_IT_POS   0x0Fu                       /* raw_pos at the first block's first byte */
#define TOC_FORCE  (1u << 31)                  /* on W_TOC_START: our table replaces the Main's */
#define VC_MAXENT  500u
#define VC_MAXSEG  1980u
#define VC_NONE    0xFFFFFFFFu

typedef struct { uint32_t start, end; } xt_vt_t;       /* file sectors, first and last; start VC_NONE: none */
static FW_XDATA xt_vt_t  xd_vtrk[100];                 /* by track number, 2..99 */
static FW_XDATA uint32_t xd_vent[VC_MAXENT];           /* the entries' file sectors, ascending */
static FW_XDATA uint8_t  xd_ventt[VC_MAXENT];          /* their tracks */
static FW_XDATA uint8_t  xd_vseg[VC_MAXSEG];           /* segment contents: audio [1:0] video [4:2] cont [5] */

typedef struct {
    uint32_t nsec, delta;                      /* the file's sectors; disc address = sector + delta */
    uint32_t nent, ntrk, first, last;          /* first, last: track numbers */
    uint32_t nseg, seg0;                       /* the segments: how many, the first's address */
    uint32_t psd, mult;                        /* the PSD's bytes in xd_ifo, 0: no menus; its offsets' unit */
    uint32_t svcd, pal;                        /* pal: the first film is */
} vcd_t;
static FW_XDATA vcd_t vc;

/* n bytes of a sector (o: from its first, sync included; user data starts at 24) */
FW_XMEM static int vc_rd(uint32_t s, uint32_t o, uint8_t *d, uint32_t n)
{
    uint32_t at = s * 2352u + o;
    if (s >= vc.nsec) return 0;
    for (; n; n--, at++) {
        if (!uv_rd(at >> 11)) return 0;
        *d++ = (uint8_t)PB8(at & 2047u);
    }
    return 1;
}
FW_XMEM static uint32_t vc_bcd(uint32_t b) { return (b >> 4) * 10u + (b & 15u); }
FW_XMEM static uint32_t vc_msf(const uint8_t *p)       /* an address, from its BCD minute:second:frame */
{
    return (vc_bcd(p[0]) * 60u + vc_bcd(p[1])) * 75u + vc_bcd(p[2]) - 150u;
}
/* a data sector's own address; VC_NONE: not a mode 2 sector (audio, or damage) */
FW_XMEM static uint32_t vc_hdr(uint32_t s)
{
    uint8_t h[16];
    uint32_t i;
    if (!vc_rd(s, 0, h, 16) || h[0] || h[11] || h[15] != 2u) return VC_NONE;
    for (i = 1; i < 11u; i++) if (h[i] != 0xFFu) return VC_NONE;
    return vc_msf(h + 12);
}
/* the file's sector for a disc address, by its header; VC_NONE: not in the file */
FW_XMEM static uint32_t vc_at(uint32_t lsn)
{
    uint32_t s = lsn - vc.delta, i, l;
    for (i = 0; i < 4u; i++) {
        if (s >= vc.nsec || (l = vc_hdr(s)) == VC_NONE) return VC_NONE;
        if (l == lsn) { vc.delta = lsn - s; return s; }
        s += lsn - l;
    }
    return VC_NONE;
}
/* the last sector of the last film: the file's, or the one before a mixed disc's audio tracks */
FW_XMEM static uint32_t vc_last(uint32_t lo)
{
    uint32_t hi = vc.nsec - 1u;
    if (vc_hdr(hi) != VC_NONE) return hi;
    while (hi - lo > 1u) {
        uint32_t m = lo + ((hi - lo) >> 1);
        if (vc_hdr(m) != VC_NONE) lo = m; else hi = m;
    }
    return lo;
}
/* the tracks' ends. The next film's first entry follows its pregap, two seconds that belong to
 * neither; where the rip left the pregap out, the last sector is the one before that entry */
FW_XMEM static void vc_ends(void)
{
    uint32_t i, t = 0;
    for (i = 0; i < vc.nent; i++) {
        uint32_t n = xd_ventt[i], s = xd_vent[i], p;
        if (n == t) continue;
        if (t) {
            uint32_t l = vc_hdr(s), a = xd_vent[i - 1u];
            vc.delta = vc_hdr(a) - a;          /* the ending film's own */
            p = vc_at(l - 151u);
            xd_vtrk[t].end = p != VC_NONE && p >= a && p < s ? p : s - 1u;
        }
        xd_vtrk[n].start = s;
        t = n;
    }
    xd_vtrk[t].end = vc_last(xd_vent[vc.nent - 1u]);
}
FW_XMEM static int vc_entries(uint32_t at)
{
    uint8_t b[12];
    uint32_t i, prev = 0, t = 0;
    if (!vc_rd(at, 24, b, 12) || b[0] != 'E' || b[1] != 'N' || b[2] != 'T' || b[3] != 'R' || b[4] != 'Y') return 0;
    vc.nent = (uint32_t)b[10] << 8 | b[11];
    if (!vc.nent || vc.nent > VC_MAXENT) return 0;
    for (i = 0; i < 100u; i++) xd_vtrk[i].start = VC_NONE;
    vc.ntrk = 0;
    for (i = 0; i < vc.nent; i++) {
        uint32_t n, s;
        if (!vc_rd(at, 36u + 4u * i, b, 4)) return 0;
        n = vc_bcd(b[0]);
        s = vc_at(vc_msf(b + 1));
        if (n < 2u || n > 99u || s == VC_NONE || n < t || s < prev) return 0;
        if (n != t) { vc.ntrk++; if (!t) vc.first = n; }
        xd_vent[i] = s; xd_ventt[i] = (uint8_t)n;
        prev = s; vc.last = t = n;
    }
    vc_ends();
    return 1;
}
/* the file EXT/PSD_X.VCD: its first sector's address and its size. 0: not there */
FW_XMEM static int vc_name(uint32_t s, uint32_t o, const char *w)
{
    uint8_t c;
    uint32_t i, n;
    if (!vc_rd(s, o + 32u, &c, 1)) return 0;
    for (i = 0, n = c; w[i]; i++)
        if (i >= n || !vc_rd(s, o + 33u + i, &c, 1) || c != (uint8_t)w[i]) return 0;
    if (i == n) return 1;
    return vc_rd(s, o + 33u + i, &c, 1) && c == ';';
}
FW_XMEM static int vc_find(uint32_t dir, uint32_t len, const char *w, uint32_t *lsn, uint32_t *size)
{
    uint32_t k, o;
    uint8_t b[18];
    if (len > 65536u) len = 65536u;            /* a White Book directory is one sector */
    for (k = 0; k < len; k += 2048u) {
        uint32_t s = vc_at(dir + (k >> 11));
        if (s == VC_NONE) return 0;
        for (o = 0; o < 2048u - 33u; o += b[0]) {
            if (!vc_rd(s, 24u + o, b, 18)) return 0;
            if (b[0] < 34u || o + b[0] > 2048u) break;
            if (!vc_name(s, 24u + o, w)) continue;
            *lsn  = b[2] | (uint32_t)b[3] << 8 | (uint32_t)b[4] << 16 | (uint32_t)b[5] << 24;
            *size = b[10] | (uint32_t)b[11] << 8 | (uint32_t)b[12] << 16 | (uint32_t)b[13] << 24;
            return 1;
        }
    }
    return 0;
}
FW_XMEM static int vc_psdx(uint32_t *lsn, uint32_t *size)
{
    static const char ext[] __attribute__((section(".xtext.str"))) = "EXT";
    static const char psd[] __attribute__((section(".xtext.str"))) = "PSD_X.VCD";
    uint8_t b[14];
    uint32_t s = vc_at(16);
    if (s == VC_NONE || !vc_rd(s, 24u + 156u, b, 14)) return 0;
    *lsn  = b[2] | (uint32_t)b[3] << 8 | (uint32_t)b[4] << 16;
    *size = b[10] | (uint32_t)b[11] << 8 | (uint32_t)b[12] << 16;
    return vc_find(*lsn, *size, ext, lsn, size) && vc_find(*lsn, *size, psd, lsn, size);
}
/* the PSD into xd_ifo. 0: none, or not all of it */
FW_XMEM static uint32_t vc_psd(uint32_t lsn, uint32_t size)
{
    uint32_t k, n;
    if (size < 8u || size > VR_MAXIFO) { if (size > VR_MAXIFO) uv_w(W_FAULT, 1u); return 0; }
    for (k = 0; k < size; k += 2048u) {
        uint32_t s = vc_at(lsn + (k >> 11));
        n = size - k < 2048u ? size - k : 2048u;
        if (s == VC_NONE || !vc_rd(s, 24, xd_ifo + k, n)) return 0;
        uv_poll();
    }
    k = xd_ifo[0];
    return k == 0x10u || k == 0x18u || k == 0x1Au ? size : 0u;    /* list 1 is where a disc starts */
}
/* the film and chapter starts, into toc_store: a film is a recording, a chapter a mark (4q) */
FW_XMEM static void vc_toc(void)
{
    uint32_t i, t = 0;
    for (i = 0; i < vc.nent; i++) {
        uint32_t n = xd_ventt[i];
        uv_w(W_TOC_START, xd_vent[i] * 2352u >> 11 | TOC_FORCE);
        uv_w(W_TOC_ENT, (uint32_t)(n != t) << 26 | i);
        t = n;
    }
    uv_w(W_TOC_TOT, (vc.nsec * 2352u + 2047u) >> 11);
    uv_w(W_TOC_GO, 2u << 12 | vc.nent);
}
/* 1: the disc has films we can name (vc.psd: and menus) */
FW_XMEM static int vc_open(uint32_t bytes)
{
    uint8_t b[56];
    uint32_t s, i, size;
    vc.nsec = bytes / 2352u; vc.psd = vc.nseg = vc.nent = 0;
    if ((s = vc_hdr(0)) == VC_NONE) return 0;
    vc.delta = s;
    if ((s = vc_at(150)) == VC_NONE || !vc_rd(s, 24, b, 56)) return 0;
    if (b[0] == 'S' && b[1] == 'U' && b[2] == 'P') vc.svcd = 1;          /* SUPERVCD */
    else if (b[0] == 'H' && b[1] == 'Q') vc.svcd = 1;                    /* HQ-VCD */
    else if (b[0] == 'V' && b[1] == 'I' && b[2] == 'D') vc.svcd = 0;     /* VIDEO_CD */
    else return 0;
    vc.nseg = (uint32_t)b[54] << 8 | b[55];
    if (vc.nseg > VC_MAXSEG) vc.nseg = 0;
    vc.seg0 = vc_msf(b + 48);
    vc.pal = b[30] & 1u;
    for (i = 0; i < vc.nseg; i++) if (!vc_rd(s, 80u + i, &xd_vseg[i], 1)) return 0;
    if ((s = vc_at(151)) == VC_NONE || !vc_entries(s)) return 0;
    size = (uint32_t)b[44] << 24 | (uint32_t)b[45] << 16 | (uint32_t)b[46] << 8 | b[47];
    vc.mult = b[51] ? b[51] : 8u;
    vc.delta = vc_hdr(0);
    if (size) {
        uint32_t xl, xs;
        if (!vc.svcd && (b[43] & 0x80u) && vc_psdx(&xl, &xs)) vc.psd = vc_psd(xl, xs);
        if (!vc.psd) vc.psd = vc_psd(184, size);
    }
    vc_toc();
    return 1;
}

#ifndef FW_HOST
FW_XMEM static void vc_co(void)
{
    vc_ok = vc_open(RD_R(R_SIZE_LO));
    vr.res = VR_NOT;
    for (;;) co_yield();
}
/* JOB_MOUNT, a raw image: one turn of the tables, then the flat path as ever */
FW_XMEM static void vc_step(rd_t *r, int first)
{
    vr_t0 = r->t0;
    if (first) {
        uint32_t lo = RD_R(R_SIZE_LO);
        uv.total = (lo >> 11) + ((lo & 2047u) != 0);
        uv.res = 0; vc_ok = 0;
        vr.res = VR_BUSY;
        co_start(vc_co);
    }
    if (!co_resume()) { RD_W(W_FAULT) = 1u; vc_ok = 0; vr.res = VR_NOT; }
    if (vr.res == VR_BUSY) return;
    vcd_on = 1;
    RD_GO = GO_FLAT;
    r->live = 0;
}
#endif
