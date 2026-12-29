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

typedef struct { uint32_t start, end, delta; } xt_vt_t;       /* file sectors, first and last; start VC_NONE: none. The first's address = it + delta */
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
    uint32_t srn, srq, srk;                    /* SEARCH.DAT: points (0: none), 1/16 s apart; the last answer's */
    uint32_t srs;                              /* the held scrub's time already turned into a place */
    uint32_t sr0, srt0, sre, srte;             /* two sectors' times, kept: the film's start and its end */
} vcd_t;
static FW_XGP vcd_t vc;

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
        if (n != t) { vc.ntrk++; if (!t) vc.first = n; xd_vtrk[n].delta = vc.delta; }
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
static const char vc_s[] __attribute__((section(".xtext.str"))) = "EXT\0PSD_X.VCD\0SVCD\0SEARCH.DAT";
FW_XMEM static int vc_file(const char *dir, const char *w, uint32_t *lsn, uint32_t *size)
{
    uint8_t b[14];
    uint32_t s = vc_at(16);
    if (s == VC_NONE || !vc_rd(s, 24u + 156u, b, 14)) return 0;
    *lsn  = b[2] | (uint32_t)b[3] << 8 | (uint32_t)b[4] << 16;
    *size = b[10] | (uint32_t)b[11] << 8 | (uint32_t)b[12] << 16;
    return vc_find(*lsn, *size, dir, lsn, size) && vc_find(*lsn, *size, w, lsn, size);
}
/* bytes o..o+n of the file at lsn */
FW_XMEM static int vc_copy(uint32_t lsn, uint32_t o, uint8_t *d, uint32_t n)
{
    while (n) {
        uint32_t s = vc_at(lsn + (o >> 11)), k = 2048u - (o & 2047u);
        if (k > n) k = n;
        if (s == VC_NONE || !vc_rd(s, 24u + (o & 2047u), d, k)) return 0;
        o += k; d += k; n -= k;
        uv_poll();
    }
    return 1;
}
/* the PSD into xd_ifo. 0: none, or not all of it */
FW_XMEM static uint32_t vc_psd(uint32_t lsn, uint32_t size)
{
    uint32_t k;
    if (size < 8u || size > VR_MAXIFO) { if (size > VR_MAXIFO) uv_w(W_FAULT, 1u); return 0; }
    if (!vc_copy(lsn, 0, xd_ifo, size)) return 0;
    k = xd_ifo[0];
    return k == 0x10u || k == 0x18u || k == 0x1Au ? size : 0u;    /* list 1 is where a disc starts */
}
/* An SVCD's times (4r): SEARCH.DAT has the address of the picture nearest every srq/16 seconds, over
 * all its films. Kept as file sectors, three bytes each, where a UDF file's runs go on other discs */
#define VC_MAXPT 32767u
_Static_assert(sizeof xd_fx >= 3u * VC_MAXPT, "SEARCH.DAT's most points");
#define SR_P ((uint8_t *)xd_fx)
FW_XMEM static __attribute__((noinline)) uint32_t sr_at(uint32_t k)
{
    const uint8_t *p = SR_P + 3u * k;
    return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16;
}
FW_XMEM static void sr_open(void)
{
    uint32_t lsn, size, n, k, t = vc.first, u, prev = 0;
    uint8_t h[13];
    if (!vc_file(vc_s + 14, vc_s + 19, &lsn, &size) || !vc_copy(lsn, 0, h, 13) || h[6] != 'S' || h[7] != 'V') return;
    for (k = 0; k < 6u; k++) if (h[k] != (uint8_t)vc_s[19 + k]) return;
    n = (uint32_t)h[10] << 8 | h[11];
    if (n < 2u || n > VC_MAXPT || !h[12] || size < 13u + 3u * n || !vc_copy(lsn, 13, SR_P, 3u * n)) return;
    for (k = 0; k < n; k++) {
        uint8_t *p = SR_P + 3u * k;
        uint32_t a = vc_msf(p);
        if ((p[0] & 15u) > 9u || (p[1] & 15u) > 9u || (p[2] & 15u) > 9u || a < prev) return;
        prev = a;
        for (u = t; ++u <= vc.last; )          /* the film it is in: rips drop the gaps between them */
            if (xd_vtrk[u].start != VC_NONE) { if (a >= xd_vtrk[u].start + xd_vtrk[u].delta) t = u; else break; }
        a -= xd_vtrk[t].delta;
        if (a > xd_vtrk[t].end) {              /* before the first film, or in a gap */
            if ((int32_t)a > 0 && a < vc.nsec) a = xd_vtrk[t].end;
            else return;
        }
        p[0] = (uint8_t)a; p[1] = (uint8_t)(a >> 8); p[2] = (uint8_t)(a >> 16);
    }
    vc.srq = h[12] * 8u; vc.srk = 0; vc.sr0 = vc.sre = VC_NONE;
    if ((sr_at(n - 1u) - sr_at(0)) * 2u <= 170u * h[12] * (n - 1u) && sr_at(n - 1u) > sr_at(0)) vc.srn = n;
}
/* the average interval, in sectors: what goes on past the last point */
FW_XMEM static uint32_t sr_avg(void) { uint32_t a = (sr_at(vc.srn - 1u) - sr_at(0)) / (vc.srn - 1u); return a ? a : 1u; }
FW_XMEM static uint32_t sr_time(uint32_t s)    /* a file sector's time, 1/16 s */
{
    uint32_t lo = vc.srk, hi = vc.srn, a, d;
    if (s <= sr_at(0)) return 0;
    if (sr_at(lo) > s) lo = 0;
    else if (lo + 1u >= hi || sr_at(lo + 1u) > s) hi = lo + 1u;
    while (hi - lo > 1u) {
        uint32_t m = (lo + hi) >> 1;
        if (sr_at(m) <= s) lo = m; else hi = m;
    }
    vc.srk = lo;
    a = sr_at(lo);
    d = lo + 1u < vc.srn ? sr_at(lo + 1u) - a : sr_avg();
    return lo * vc.srq + (s - a) * vc.srq / d;
}
FW_XMEM static uint32_t sr_sect(uint32_t t)    /* and back */
{
    uint32_t k = t / vc.srq, r, a, d;
    if (k >= vc.srn) k = vc.srn - 1u;
    r = t - k * vc.srq;
    a = sr_at(k);
    d = k + 1u < vc.srn ? sr_at(k + 1u) - a : sr_avg();
    return a + r / vc.srq * d + r % vc.srq * d / vc.srq;
}
#define SR_SEC(b) (((b) * 128u + 127u) / 147u) /* a block's sector, and a sector's block */
#define SR_BLK(s) ((s) * 2352u >> 11)
/* seconds from the film's start (block s; it ends at e) to block b. VC_NONE: not in the films */
FW_XMEM static uint32_t sr_secs(uint32_t b, uint32_t s, uint32_t e)
{
    uint32_t t;
    if (SR_SEC(s) < xd_vtrk[vc.first].start) return VC_NONE;
    if (s != vc.sr0) { vc.sr0 = s; vc.srt0 = sr_time(SR_SEC(s)); }
    if (b == e) { if (e != vc.sre) { vc.sre = e; vc.srte = sr_time(SR_SEC(e)); } t = vc.srte; }
    else t = sr_time(SR_SEC(b));
    return t > vc.srt0 ? (t - vc.srt0) >> 4 : 0u;
}
/* how many blocks from b the picture is that comes d/16 s later (earlier) */
FW_XMEM static uint32_t sr_off(uint32_t b, uint32_t fwd, uint32_t d)
{
    uint32_t t = sr_time(SR_SEC(b)), x;
    x = SR_BLK(sr_sect(fwd ? t + d : t > d ? t - d : 0u));
    return fwd ? (x > b ? x - b : 1u) : x < b ? b - x : 1u;
}
/* the film and chapter starts, into toc_store: a film is a recording, a chapter a mark (4q) */
FW_XMEM static void vc_toc(void)
{
    uint32_t i, t = 0, r = 0;                  /* r: an SVCD film's average rate, blocks in ten seconds */
    for (i = 0; i < vc.nent; i++) {
        uint32_t n = xd_ventt[i];
        if (n != t && vc.srn) {
            uint32_t s = xd_vtrk[n].start, e = xd_vtrk[n].end, d = sr_time(e) - sr_time(s);
            r = d ? SR_BLK(e - s) * 160u / d : 0u;
            if (r > 0xFFFFu) r = 0;
        }
        uv_w(W_TOC_START, SR_BLK(xd_vent[i]) | TOC_FORCE);
        uv_w(W_TOC_ENT, (uint32_t)(n != t) << 26 | r << 10 | i);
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
    vc.nsec = bytes / 2352u; vc.psd = vc.nseg = vc.nent = vc.srn = 0;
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
        if (!vc.svcd && (b[43] & 0x80u) && vc_file(vc_s, vc_s + 4, &xl, &xs)) vc.psd = vc_psd(xl, xs);
        if (!vc.psd) vc.psd = vc_psd(184, size);
    }
    if (vc.svcd) sr_open();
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
