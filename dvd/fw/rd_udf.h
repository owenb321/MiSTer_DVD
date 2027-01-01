/* rd_udf.h -- a read-only UDF reader (docs/firmware_model.md 4q, phase 6 job 2).
 *
 * The specification is main/support/dvd/dvd_udf.cpp: the same scope, the same refusals. One
 * partition map, Type-1 or Sparable (every remap applied); virtual (-R) and metadata (2.50)
 * partitions refused; 2048-byte blocks; short and long allocation descriptors with
 * continuations; unrecorded extents; deleted directory entries skipped. Offsets are ECMA-167
 * 3rd edition; everything on the volume is little-endian. dvd/fw/test_vr.c runs both over the
 * same images.
 *
 * It runs on the coroutine (coro.h), so a sector read looks synchronous: uv_rd() returns with
 * the sector in parse_buf. On the host (FW_HOST) test_vr.c supplies uv_rd, PB32 and uv_w.
 *
 * What differs from the reference: nothing is copied out of parse_buf that can be used in
 * place, a directory is walked byte by byte (no size limit), and the tables are fixed: a file
 * of more than UDF_MAXFX runs, or a volume with more than UDF_MAXSP spared packets, is refused
 * and raises the firmware fault.
 */
#pragma once
/* the window's writes phase 6 adds (dvd_iso_reader.sv) */
#define W_MAP_END   0x0Cu                      /* the run in the pump ends before this block */
#define W_MAP_ASP   0x0Du                      /* aspect_ratio_information to force from here; 0: none */
#define W_MAP_OK    0x0Eu                      /* the run is good for this block: the pump may read */
#define W_TOC_START 0x18u                      /* toc_store: an entry's first block (staged) */
#define W_TOC_ENT   0x19u                      /* {rec[26], blk10[25:10], index[9:0]}: write it */
#define W_TOC_TOT   0x1Au                      /* the stream's blocks (staged) */
#define W_TOC_GO    0x1Bu                      /* {kind[13:12], n[10:0]}: the table is good */
#define W_CPRM      0x1Cu                      /* recordings left out */
#define W_MAP_ON    0x1Du                      /* the linear stream is mapped (until the next mount) */
#define UDF_MAXFX  8192u                       /* runs of one file (neighbours are merged) */
#define UDF_MAXSP  4096u                       /* spared packets */
#define UDF_MAXVDS 64u
#define UDF_MAXAED 256u
#define UDF_HOLE   0xFFFFFFFFu                 /* xt_fx_t.lba: an unrecorded run, reads as zeros */

typedef struct { uint32_t fs, lba, n; } xt_fx_t;       /* file sector, disc sector, sectors */
typedef struct { uint32_t orig, to; } xt_sp_t;         /* a spared packet: block -> disc sector */
static FW_XDATA xt_fx_t xd_fx[UDF_MAXFX];              /* the open file's runs */
static FW_XDATA xt_sp_t xd_sp[UDF_MAXSP];              /* sorted by orig */

typedef struct {
    uint32_t total;                            /* disc sectors */
    uint32_t res;                              /* 1 + the sector in parse_buf; 0: none */
    uint32_t p_start, p_len, p_ref, plen, nsp; /* the partition; plen 0: Type-1 */
    uint32_t root;                             /* the root directory's ICB (partition block) */
    /* the open file */
    uint32_t size, size_hi, nfx, fcur;         /* fcur: 1 + its sector in parse_buf */
    uint32_t inl, inl_sec, is_dir;             /* inl: its data is at this offset of inl_sec */
    uint32_t why;                              /* the refusal, for a debugger (UE_*) */
} udf_t;
static udf_t uv;

enum { UE_NONE, UE_RANGE, UE_ANCHOR, UE_VDS, UE_BS, UE_MAP, UE_PNUM, UE_SPARE, UE_FSD, UE_ICB,
       UE_AD, UE_AED, UE_RUNS, UE_FID };
enum { TAG_AVDP = 2, TAG_PD = 5, TAG_LVD = 6, TAG_TD = 8, TAG_FSD = 256, TAG_FID = 257,
       TAG_AED = 258, TAG_FE = 261, TAG_EFE = 266 };

#ifndef FW_HOST
#define PB32(o) RD_PBU(o)
static uint32_t uv_t0(void);                   /* when this pass's slice began (rd_vr.h) */
FW_XMEM static void uv_w(uint32_t k, uint32_t v) { RD_W(k) = v; }
FW_XMEM static void uv_poll(void) { if (FW_CYCLES - uv_t0() > RD_SLICE) co_yield(); }
FW_XMEM static int uv_rd(uint32_t lba)
{
    if (uv.res == lba + 1u) return 1;
    if (lba >= uv.total) { uv.why = UE_RANGE; return 0; }
    uv.fcur = 0;
    RD_READ = lba;
    co_yield();                                /* resumed once JOB_BUSY has fallen */
    uv.res = lba + 1u;
    return 1;
}
#endif
#define PB8(o)  (PB32(o) & 0xFFu)
#define PB16(o) (PB32(o) & 0xFFFFu)
#define UV_FAIL(w) do { uv.why = (w); return 0; } while (0)

/* The descriptor tag in parse_buf's first bytes: its identifier, or 0xFFFFFFFF when its
 * checksum (the byte sum of the 16, its own byte left out) is wrong */
FW_XMEM static uint32_t uv_tag(void)
{
    uint32_t i, s = 0;
    for (i = 0; i < 16; i++) if (i != 4) s += PB8(i);
    return (s & 0xFFu) == PB8(4) ? PB16(0) : 0xFFFFFFFFu;
}
/* "*UDF Xxxxxxxx Partition" and its like, at o */
FW_XMEM static int uv_is(uint32_t o, uint32_t w5, uint32_t w9)
{
    return PB32(o) == C4('*','U','D','F') && PB32(o + 4u) == w5 && PB32(o + 8u) == w9;
}

/* Partition block -> disc sector; *run = the blocks from lb on that stay contiguous there */
FW_XMEM static uint32_t uv_abs(uint32_t lb, uint32_t *run)
{
    *run = 0xFFFFFFFFu;
    if (uv.nsp) {
        uint32_t lo = 0, hi = uv.nsp, pkt = lb - lb % uv.plen;
        while (lo < hi) {                      /* the first remap at or after pkt */
            uint32_t mid = (lo + hi) >> 1;
            if (xd_sp[mid].orig < pkt) lo = mid + 1u; else hi = mid;
        }
        if (lo < uv.nsp) {
            uint32_t o = xd_sp[lo].orig;
            if (o == pkt) { *run = uv.plen - (lb - pkt); return xd_sp[lo].to + (lb - pkt); }
            *run = o - lb;
        }
    }
    return uv.p_start + lb;
}
FW_XMEM static int uv_part(uint32_t lb)
{
    uint32_t run;
    if (lb >= uv.p_len) UV_FAIL(UE_RANGE);
    return uv_rd(uv_abs(lb, &run));
}

/* One sparing table at loc. store 0: is it sound (and *seq its sequence number)? 1: load it. */
FW_XMEM static int uv_sptab(uint32_t loc, uint32_t tsize, int store, uint32_t *seq)
{
    uint32_t i, n, k = 0;
    if (!uv_rd(loc) || uv_tag() != 0 || !uv_is(17, C4(' ','S','p','a'), C4('r','i','n','g'))) return 0;
    n = PB16(48); *seq = PB32(52);
    if (56u + n * 8u > tsize) return 0;
    for (i = 0; i < n; i++) {
        uint32_t a = 56u + 8u * i, o, to;
        if (!uv_rd(loc + (a >> 11))) return 0;
        o = PB32(a & 2047u); to = PB32((a & 2047u) + 4u);
        if (o >= 0xFFFFFFF0u) continue;        /* a spare still free, or defective */
        if (o % uv.plen || to > uv.total || uv.total - to < uv.plen) return 0;   /* damaged */
        if (store) {
            if (k >= UDF_MAXSP) { uv_w(W_FAULT, 1u); return 0; }
            xd_sp[k].orig = o; xd_sp[k].to = to;
        }
        k++;
        uv_poll();
    }
    if (store) {                               /* shell sort: nearly sorted already */
        uint32_t gap;
        for (gap = k >> 1; gap; gap >>= 1)
            for (i = gap; i < k; i++) {
                xt_sp_t e = xd_sp[i];
                uint32_t j = i;
                while (j >= gap && xd_sp[j - gap].orig > e.orig) { xd_sp[j] = xd_sp[j - gap]; j -= gap; }
                xd_sp[j] = e;
                uv_poll();
            }
        uv.nsp = k;
    }
    return 1;
}

/* One volume descriptor sequence: 1 when it held a partition and a logical volume. The LVD
 * is parsed in place; its map is checked against the PD once both are known. */
typedef struct { uint32_t pd, lvd, pnum, bs, fsd, fsd_ref, mapn, bad, sp, sp_plen, sp_n, sp_size, sp_loc[4]; } uv_vds_t;
FW_XMEM static int uv_vds(uint32_t loc, uint32_t bytes, uv_vds_t *d)
{
    uint32_t i, n = bytes >> 11;
    if (n > UDF_MAXVDS) n = UDF_MAXVDS;
    d->pd = d->lvd = 0;
    for (i = 0; i < n; i++) {
        uint32_t id;
        if (!uv_rd(loc + i)) break;
        id = uv_tag();
        if (id == TAG_PD && !d->pd) {
            d->pd = 1; d->pnum = PB16(22);
            uv.p_start = PB32(188); uv.p_len = PB32(192);
        }
        if (id == TAG_LVD && !d->lvd) {
            uint32_t mtl = PB32(264), nm = PB32(268), o = 440, end = 440u + mtl, m;
            d->lvd = 1; d->bs = PB32(212); d->bad = 0; d->mapn = 0; d->sp = 0;
            d->fsd = PB32(252); d->fsd_ref = PB16(256);
            if (mtl > 2048u - 440u) d->bad = UE_MAP;
            for (m = 0; !d->bad && m < nm && o + 2u <= end; m++) {
                uint32_t type = PB8(o), len = PB8(o + 1u), spar;
                if (len < 2u || o + len > end) { d->bad = UE_MAP; break; }
                spar = type == 2u && len >= 64u && uv_is(o + 5u, C4(' ','S','p','a'), C4('r','a','b','l'));
                if (type == 2u && !spar) { d->bad = UE_MAP; break; }   /* VAT, metadata, unknown */
                if (type == 1u || spar) {
                    if (d->mapn) { d->bad = UE_MAP; break; }           /* more than one */
                    d->mapn = 1u + m;
                    d->bs |= PB16(o + (spar ? 38u : 4u)) << 16;        /* its partition number */
                    if (spar) {
                        uint32_t k;
                        d->sp = 1; d->sp_plen = PB16(o + 40u); d->sp_n = PB8(o + 42u); d->sp_size = PB32(o + 44u);
                        for (k = 0; k < 4; k++) d->sp_loc[k] = PB32(o + 48u + 4u * k);
                    }
                }
                o += len;
            }
        }
        if (id == TAG_TD || (d->pd && d->lvd)) break;
    }
    return d->pd && d->lvd;
}

/* 1: a volume we can read. 0: not UDF, or one we refuse (uv.why). uv.total is set. */
FW_XMEM static int uv_mount(void)
{
    uv_vds_t d;
    uint32_t i, ml, mo, rl, ro, run, best = 0, bseq = 0, seq;
    uv.res = 0; uv.fcur = 0; uv.plen = 0; uv.nsp = 0;
    for (i = 0; i < 3; i++) {                  /* the anchor: 256, the last sector, last - 256 */
        uint32_t at = i == 0 ? 256u : i == 1 ? uv.total - 1u : uv.total - 257u;
        if (i && uv.total <= 257u) continue;
        if (uv_rd(at) && uv_tag() == TAG_AVDP) break;
    }
    if (i == 3) UV_FAIL(UE_ANCHOR);
    ml = PB32(16); mo = PB32(20); rl = PB32(24); ro = PB32(28);
    if (!uv_vds(mo, ml, &d) && !uv_vds(ro, rl, &d)) UV_FAIL(UE_VDS);
    if (d.bad) UV_FAIL(d.bad);
    if (!d.mapn) UV_FAIL(UE_MAP);
    if ((d.bs & 0xFFFFu) != 2048u) UV_FAIL(UE_BS);
    if (d.bs >> 16 != d.pnum) UV_FAIL(UE_PNUM);
    uv.p_ref = d.mapn - 1u;
    if (d.sp) {                                /* the sound copy with the highest number wins */
        if (!d.sp_plen || !d.sp_n || d.sp_n > 4u || d.sp_size < 56u) UV_FAIL(UE_SPARE);
        uv.plen = d.sp_plen;
        for (i = 0; i < d.sp_n; i++)
            if (uv_sptab(d.sp_loc[i], d.sp_size, 0, &seq) && (!best || seq > bseq)) { best = i + 1u; bseq = seq; }
        if (!best || !uv_sptab(d.sp_loc[best - 1u], d.sp_size, 1, &seq)) UV_FAIL(UE_SPARE);
    }
    if (d.fsd_ref != uv.p_ref) UV_FAIL(UE_FSD);
    if (d.fsd >= uv.p_len || !uv_rd(uv_abs(d.fsd, &run)) || uv_tag() != TAG_FSD) UV_FAIL(UE_FSD);
    if (PB16(408) != uv.p_ref) UV_FAIL(UE_ICB);
    uv.root = PB32(404);
    return 1;
}

FW_XMEM static int uv_run(uint32_t *cur, uint32_t lba, uint32_t n)
{
    if (uv.nfx) {                              /* a neighbour of the last run: one run */
        xt_fx_t l = xd_fx[uv.nfx - 1u];
        if (lba == UDF_HOLE ? l.lba == UDF_HOLE : l.lba != UDF_HOLE && l.lba + l.n == lba) {
            xd_fx[uv.nfx - 1u].n = l.n + n; *cur += n; return 1;
        }
    }
    if (uv.nfx >= UDF_MAXFX) { uv_w(W_FAULT, 1u); UV_FAIL(UE_RUNS); }
    xd_fx[uv.nfx].fs = *cur; xd_fx[uv.nfx].lba = lba; xd_fx[uv.nfx].n = n;
    uv.nfx++; *cur += n;
    return 1;
}

/* Open the file whose (extended) file entry is at partition block icb: its runs in xd_fx */
FW_XMEM static int uv_open(uint32_t icb)
{
    uint32_t id, l_ea, l_ad, base, ft, o, end, step, cur = 0, depth = 0;
    uv.nfx = 0; uv.inl = 0; uv.fcur = 0;
    if (!uv_part(icb)) return 0;
    id = uv_tag();
    if (id == TAG_FE) { l_ea = PB32(168); l_ad = PB32(172); base = 176; }
    else if (id == TAG_EFE) { l_ea = PB32(208); l_ad = PB32(212); base = 216; }
    else UV_FAIL(UE_ICB);
    if (l_ea > 2048u || l_ad > 2048u || base + l_ea + l_ad > 2048u) UV_FAIL(UE_ICB);
    if (PB16(20) != 4u) UV_FAIL(UE_ICB);       /* ICB strategy */
    uv.is_dir = PB8(27) == 4u;
    uv.size = PB32(56); uv.size_hi = PB32(60);
    ft = PB16(34) & 7u;
    o = base + l_ea;
    if (ft == 3u) {                            /* the data is in the entry itself */
        if (uv.size_hi || uv.size > l_ad) UV_FAIL(UE_ICB);
        uv.inl = o; uv.inl_sec = uv.res - 1u;
        return 1;
    }
    if (ft > 1u) UV_FAIL(UE_AD);
    step = ft ? 16u : 8u; end = o + l_ad;
    while (o + step <= end) {
        uint32_t raw = PB32(o), pos = PB32(o + 4u), n;
        /* exactly 1 GiB, whose length spills into the type's bits: a 1 GiB VOB on pressed discs.
         * Read as written it is an unrecorded extent of no bytes, which means nothing. */
        if (raw == 0x40000000u) { raw = 0; n = 1u << 19; }
        else n = ((raw & 0x3FFFFFFFu) + 2047u) >> 11;
        if (!n) break;                         /* the end of the list */
        if (ft && PB16(o + 8u) != uv.p_ref) UV_FAIL(UE_AD);
        o += step;
        if (raw >> 30 == 3u) {                 /* the rest of the list is elsewhere */
            if (++depth > UDF_MAXAED || !uv_part(pos) || uv_tag() != TAG_AED) UV_FAIL(UE_AED);
            l_ad = PB32(20);
            if (l_ad > 2048u - 24u) UV_FAIL(UE_AED);
            o = 24; end = o + l_ad;
        } else if (raw >> 30) {
            if (!uv_run(&cur, UDF_HOLE, n)) return 0;
        } else {
            if (pos > uv.p_len || n > uv.p_len - pos) UV_FAIL(UE_AD);
            while (n) {                        /* split where a spared packet starts or ends */
                uint32_t run, lba = uv_abs(pos, &run), k = n < run ? n : run;
                if (!uv_run(&cur, lba, k)) return 0;
                pos += k; n -= k;
            }
        }
        uv_poll();
    }
    return 1;
}

/* The run holding file sector fs: its index, or 0xFFFFFFFF past the last */
FW_XMEM static uint32_t uv_find(uint32_t fs)
{
    uint32_t lo = 0, hi = uv.nfx;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (xd_fx[mid].fs <= fs) lo = mid + 1u; else hi = mid;
    }
    if (!lo || fs - xd_fx[lo - 1u].fs >= xd_fx[lo - 1u].n) return 0xFFFFFFFFu;
    return lo - 1u;
}
/* Bring file sector fs into parse_buf. 1: it is there; 0: failed; 2: it reads as zeros */
FW_XMEM static int uv_fsec(uint32_t fs)
{
    uint32_t i = uv_find(fs);
    if (i == 0xFFFFFFFFu || xd_fx[i].lba == UDF_HOLE) return 2;
    return uv_rd(xd_fx[i].lba + (fs - xd_fx[i].fs));
}
/* Byte off of the open file. A failed read reads as zero, which no tag check accepts. */
FW_XMEM static uint32_t uv_fb(uint32_t off)
{
    if (uv.inl) return uv_rd(uv.inl_sec) ? PB8(uv.inl + off) : 0u;
    if (uv.fcur != (off >> 11) + 1u) {
        if (uv_fsec(off >> 11) != 1) return 0;
        uv.fcur = (off >> 11) + 1u;
    }
    return PB8(off & 2047u);
}

/* The open directory's next live entry from byte *p on (*p moves past it): 1; 0 at the end or
 * when the directory is damaged (uv.why). name: upper case, zero filled; *len its characters, 0
 * when it is none of ours (longer than 12, or not single-byte characters); *icb its entry's
 * partition block, UDF_HOLE when that is in another partition. */
FW_XMEM static int uv_fid(uint32_t *p, char name[12], uint32_t *len, uint32_t *icb)
{
    uint32_t i;
    if (!uv.is_dir || uv.size_hi) UV_FAIL(UE_FID);
    while (uv.size >= 38u && *p <= uv.size - 38u) {
        uint8_t h[38];
        uint32_t s = 0, lfi, at, w, n;
        for (i = 0; i < 38u; i++) { h[i] = (uint8_t)uv_fb(*p + i); if (i < 16u && i != 4u) s += h[i]; }
        if ((uint8_t)s != h[4] || (h[0] | h[1] << 8) != TAG_FID) UV_FAIL(UE_FID);
        lfi = h[19]; at = *p + 38u + (h[36] | (uint32_t)h[37] << 8);
        if (at + lfi > uv.size) UV_FAIL(UE_FID);
        *p = (at + lfi + 3u) - ((at + lfi - *p + 3u) & 3u);
        uv_poll();
        /* 0x08 the parent, 0x04 deleted: a deleted entry keeps its name, and a re-recorded
         * file can leave one behind ahead of the live one */
        if (!lfi || (h[18] & 0x0Cu)) continue;
        w = uv_fb(at) >> 3;                    /* 8: bytes, 16: UCS-2 */
        n = w == 1u ? lfi - 1u : w == 2u && (lfi & 1u) ? (lfi - 1u) >> 1 : 0u;
        if (n > 12u) n = 0;
        for (i = 0; i < 12u; i++) name[i] = 0;
        for (i = 0; i < n; i++) {
            uint32_t c = uv_fb(at + 1u + (w == 2u ? 2u * i + 1u : i));     /* the low byte */
            if (w == 2u && uv_fb(at + 1u + 2u * i)) { n = 0; break; }
            if (c >= 'a' && c <= 'z') c -= 32u;
            name[i] = (char)c;
        }
        *len = n;
        *icb = (h[28] | (uint32_t)h[29] << 8) != uv.p_ref ? UDF_HOLE :
               h[24] | (uint32_t)h[25] << 8 | (uint32_t)h[26] << 16 | (uint32_t)h[27] << 24;
        return 1;
    }
    uv.why = UE_NONE;
    return 0;
}
/* Find name (upper case, len bytes) in the open directory: 1 and its ICB block, 0 when it is
 * not there (uv.why UE_NONE) or the directory is damaged */
FW_XMEM static int uv_dir(const char *name, uint32_t len, uint32_t *icb)
{
    char nm[12];
    uint32_t p = 0, i, n;
    while (uv_fid(&p, nm, &n, icb)) {
        if (n != len) continue;
        for (i = 0; i < len && nm[i] == name[i]; i++) ;
        if (i < len) continue;
        if (*icb == UDF_HOLE) UV_FAIL(UE_ICB);
        return 1;
    }
    return 0;
}
