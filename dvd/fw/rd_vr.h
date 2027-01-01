/* rd_vr.h -- DVD-VR recorder discs (docs/firmware_model.md 4q, docs/dvd_vr.md).
 *
 * The specification is main/support/dvd/dvd_vr.cpp (parse_ifo, parse_marks, open_common), which
 * is dvd-vr's reading of VR_MANGR.IFO plus the chapter marks. JOB_MOUNT comes here where it
 * used to give up: sector 16 holds a UDF volume's "BEA01" instead of "CD001".
 *
 *   recognise   UDF, no VIDEO_TS (with one it is a DVD: rd_uvts.h), DVD_RTAV/VR_MANGR.IFO and VR_MOVIE.VRO
 *   the index   VR_MANGR.IFO copied to DDR3, its programs and chapter marks parsed
 *   CPRM        a scrambled recording is left out (its packets are looked at, not the flag)
 *   the map     the playable recordings end to end are one virtual linear stream; xd_run says
 *               where each stretch of it is on the disc (a recording crosses the VRO's
 *               fragments and the spared packets)
 *   the table   toc_store's: one entry per recording with its rate, one per chapter mark
 *
 * After the mount the pump streams that virtual file by its map: it holds one run, and asks
 * for the next when it reaches the end or a seek moved it (JOB_MAP, vr_map).
 *
 * Every bound refuses or stops loudly (W_FAULT). VR's own maxima are 99 programs and 999
 * marks a disc; the IFO's is not known to us, so VR_MAXIFO covers a 16-hour disc's VOBU map
 * (3 bytes per half second) and then some.
 */
#pragma once
#define VR_MAXIFO  (512u << 10)
#define VR_MAXPROG 1024u
#define VR_MAXMARK 4096u
#define VR_MAXRUN  8192u
#define VR_MAXENT  1024u                       /* toc_store.sv's MAXT */
#define R_MAPBLK   0x0Eu                       /* the pump's block in the virtual stream */
#define VR_PROBE   8u                          /* sectors looked at per recording for CPRM */

typedef struct {
    uint32_t vro, count;                       /* its sectors in VR_MOVIE.VRO */
    uint32_t s_ptm, dur;                       /* 90 kHz; dur modular */
    uint32_t vobu, fields;                     /* the VOBU infos' offset in the IFO; field total */
    uint16_t nvobu, blk10;                     /* blk10: sectors per 10 s, 0 implausible */
    uint32_t aspect;                           /* aspect_ratio_information to force; 0: leave */
} xt_vp_t;
typedef struct { uint32_t prog, at; } xt_vm_t; /* a chapter mark: its program, its sector */
typedef struct { uint32_t virt, delta, asp; } xt_vr_t;   /* disc sector = virtual + delta */

static FW_XDATA uint8_t xd_ifo[VR_MAXIFO] __attribute__((aligned(4)));
static FW_XDATA xt_vp_t xd_vp[VR_MAXPROG];
static FW_XDATA xt_vm_t xd_vm[VR_MAXMARK];
static FW_XDATA xt_vr_t xd_run[VR_MAXRUN];

typedef struct {
    uint32_t len;                              /* the IFO's bytes */
    uint32_t nprog, nmark, nrun, total;        /* total: the virtual stream, sectors */
    uint32_t nprot, bad;                       /* recordings left out (CPRM); cells unread */
    uint32_t res;                              /* the parse's verdict (VR_*) */
} vr_t;
static vr_t vr;
enum { VR_BUSY, VR_NOT, VR_PLAY, VR_NONE, VR_DVD };    /* NONE: a VR disc with nothing to play; DVD: rd_uvts.h took it */

/* the IFO in DDR3: big-endian, any alignment. Offsets are checked by the caller (vr_in). */
FW_XMEM static uint32_t i16(uint32_t o) { return (uint32_t)xd_ifo[o] << 8 | xd_ifo[o + 1u]; }
FW_XMEM static uint32_t i32(uint32_t o) { return i16(o) << 16 | i16(o + 2u); }
static inline int vr_in(uint32_t o, uint32_t n) { return o <= vr.len && n <= vr.len - o; }
/* a + b, stuck at the top instead of wrapping: an offset out of a damaged table */
static inline uint32_t vr_add(uint32_t a, uint32_t b) { return a + b < a ? 0xFFFFFFFFu : a + b; }

/* n / d for a quotient under 2^32, one bit a step (libgcc's 64-bit divide would sit in the TCM) */
FW_XMEM static uint32_t vr_div(uint64_t n, uint32_t d)
{
    uint64_t r = 0;
    uint32_t q = 0, i;
    for (i = 0; i < 64u; i++) {
        r = r << 1 | (uint32_t)(n >> 63);
        n <<= 1; q <<= 1;
        if (r >= d) { r -= d; q |= 1u; }
    }
    return q;
}
static uint64_t vr_mul(uint32_t a, uint32_t b) { return (uint64_t)a * b; }

/* dvd_lin_toc_blk10(): (blocks x 900000 + ticks / 2) / ticks, 0 outside 100..12000 */
FW_XMEM static uint32_t vr_blk10(uint32_t blocks, uint32_t ticks)
{
    uint64_t n = vr_mul(blocks, 900000u) + (ticks >> 1);
    uint32_t r;
    if (!ticks || !blocks || (uint32_t)(n >> 32) >= ticks) return 0;
    r = vr_div(n, ticks);
    return r < 100u || r > 12000u ? 0u : r;
}

/* The programs (parse_ifo). 0: not an IFO we can use. vro: VR_MOVIE.VRO's sectors. */
FW_XMEM static int vr_progs(uint32_t vro)
{
    uint32_t pgit, nfmt, fmts, gi, i;
    if (vr.len < 512u || i32(0) != 0x4456445Fu || i32(4) != 0x5254525Fu || i32(8) != 0x564D4730u) return 0;
    pgit = i32(256);
    if (!vr_in(pgit, 8)) return 0;
    if (xd_ifo[pgit + 2u] == 0) return 0;      /* no program table */
    nfmt = xd_ifo[pgit + 3u];
    fmts = pgit + 8u;
    if (!vr_in(fmts, 60u * nfmt)) return 0;
    gi = fmts + 60u * nfmt;
    if (!vr_in(gi, 2)) return 0;
    vr.nprog = i16(gi);
    if (!vr_in(gi + 2u, 4u * vr.nprog)) return 0;
    if (vr.nprog > VR_MAXPROG) { uv_w(W_FAULT, 1u); return 0; }
    for (i = 0; i < vr.nprog; i++) {
        uint32_t v = vr_add(pgit, i32(gi + 2u + 4u * i)), map, k, sec = 0, fld = 0, fmt, nv, info;
        xt_vp_t *p = &xd_vp[i];
        if (!vr_in(v, 21)) return 0;
        fmt = xd_ifo[v + 8u];
        map = v + 23u + ((i16(v) & 0x80u) ? 12u : 0u);   /* an adjacent-VOB block, two bytes */
        if (!vr_in(map, 10)) return 0;
        nv = i16(map + 2u);
        info = map + 10u + 7u * i16(map);                /* past the time infos */
        if (!vr_in(info, 3u * nv)) return 0;
        for (k = 0; k < nv; k++) {
            uint32_t w = i16(info + 3u * k + 1u);
            sec += w & 0x3FFu; fld += w >> 10;
            if (!(k & 63u)) uv_poll();
        }
        p->vro = i32(map + 6u); p->count = sec;
        p->s_ptm = i32(v + 9u); p->dur = i32(v + 15u) - p->s_ptm;
        p->vobu = info; p->fields = fld; p->nvobu = (uint16_t)nv;
        p->blk10 = (uint16_t)vr_blk10(sec, p->dur);
        p->aspect = 0;
        if (fmt >= 1u && fmt <= nfmt) {        /* MPEG-2 only: MPEG-1's four bits mean pixels */
            uint32_t va = i16(fmts + 60u * (fmt - 1u)), asp = va >> 10 & 3u;
            if (va >> 14 == 1u && asp <= 1u) p->aspect = asp + 2u;
        }
        if (p->vro > vro || sec > vro - p->vro) p->count = 0;   /* past the VRO's end */
    }
    return 1;
}

/* A chapter mark at ptm in program g: the VOBU holding that time, by fields scaled to the
 * recording's length (docs/dvd_vr.md 8). c: the walk so far, kept while marks come in order */
typedef struct { uint32_t prog, q, k, cum, sec, at; } vr_cur_t;
FW_XMEM static void vr_mark(vr_cur_t *c, uint32_t g, uint32_t ptm)
{
    const xt_vp_t *p = &xd_vp[g];
    uint32_t t = ptm - p->s_ptm, q, i;
    if (!p->dur || t >= p->dur || !p->nvobu || !p->fields) return;
    q = vr_div(vr_mul(t, p->fields), p->dur);            /* VOBU k starts by t: cum <= q */
    if (c->prog != g || q < c->q) { c->prog = g; c->k = c->cum = c->sec = c->at = 0; }
    c->q = q;
    while (c->k < p->nvobu && c->cum <= q) {
        uint32_t w = i16(p->vobu + 3u * c->k + 1u);
        c->at = c->sec; c->cum += w >> 10; c->sec += w & 0x3FFu;
        if (!(++c->k & 63u)) uv_poll();
    }
    if (c->at == 0) return;                    /* the recording's start is a stop already */
    for (i = vr.nmark; i; i--) {               /* in (program, sector) order, once each */
        xt_vm_t e = xd_vm[i - 1u];
        if (e.prog < g || (e.prog == g && e.at < c->at)) break;
        if (e.prog == g && e.at == c->at) return;
    }
    if (vr.nmark >= VR_MAXMARK) { uv_w(W_FAULT, 1u); return; }
    for (q = vr.nmark++; q > i; q--) xd_vm[q] = xd_vm[q - 1u];
    xd_vm[i].prog = g; xd_vm[i].at = c->at;
}
FW_XMEM static void vr_marks(void)
{
    uint32_t psi = i32(304), nc, srp, c, stride = 7;
    vr_cur_t cur;
    cur.prog = 0xFFFFFFFFu; cur.q = cur.k = cur.cum = cur.sec = cur.at = 0;
    if (!psi || !vr_in(psi, 4)) return;
    nc = i16(psi + 2u);
    srp = psi + 4u + 142u * i16(psi);
    if (!nc || !vr_in(srp, 4u * nc)) return;
    for (c = 0; c < nc; c++) {
        uint32_t cell = vr_add(psi, i32(srp + 4u * c)), e, vob, nep, st = stride;
        uint32_t next = c + 1u < nc ? vr_add(psi, i32(srp + 4u * (c + 1u))) : 0u;
        uv_poll();
        if (!vr_in(cell, 18)) { vr.bad++; continue; }
        vob = i16(cell + 2u); nep = i16(cell + 4u);
        if (!nep) continue;
        if (next > cell) {                     /* its length gives an entry's; the last inherits */
            uint32_t body = next - cell - 18u;
            if (next - cell < 18u || body % nep || body / nep < 7u) { vr.bad++; continue; }
            stride = st = body / nep;
        }
        /* st * nep may pass 2^32 on a damaged table, so its bound is a division */
        if (st > vr.len / nep || !vr_in(cell + 18u, st * nep) || vob < 1u || vob > vr.nprog) { vr.bad++; continue; }
        for (e = 0; e < nep; e++) vr_mark(&cur, vob - 1u, i32(cell + 19u + st * e));
    }
}

/* Is it scrambled? The PES scrambling bits of its first video or private packet (dvd-vr's
 * check_mpeg_encryption). An unreadable one is left out too. */
FW_XMEM static int vr_scrambled(const xt_vp_t *p)
{
    uint32_t s, i, n = p->count < VR_PROBE ? p->count : VR_PROBE;
    for (s = 0; s < n; s++) {
        int r = uv_fsec(p->vro + s);
        if (!r) return 1;
        for (i = 0; r == 1 && i + 7u <= 2048u; i++) {
            uint32_t w = PB32(i), f;
            if (w != 0xE0010000u && w != 0xBD010000u) continue;
            f = PB8(i + 6u);
            if ((f & 0xC0u) == 0x80u) return (f & 0x30u) != 0;
        }
        uv_poll();
    }
    return 0;
}

FW_XMEM static int vr_push(uint32_t lba, uint32_t n, uint32_t asp)
{
    uint32_t d = lba - vr.total;
    if (!vr.nrun || xd_run[vr.nrun - 1u].delta != d || xd_run[vr.nrun - 1u].asp != asp) {
        if (vr.nrun >= VR_MAXRUN) { uv_w(W_FAULT, 1u); return 0; }
        xd_run[vr.nrun].virt = vr.total; xd_run[vr.nrun].delta = d; xd_run[vr.nrun].asp = asp;
        vr.nrun++;
    }
    vr.total += n;
    return 1;
}
/* A recording's sectors on the end of the virtual stream */
FW_XMEM static int vr_lay(const xt_vp_t *p)
{
    uint32_t at = p->vro, left = p->count;
    while (left) {
        uint32_t i = uv_find(at), off, n;
        if (i == 0xFFFFFFFFu) return 0;        /* the VRO's entry lists less than its size */
        off = at - xd_fx[i].fs;
        n = xd_fx[i].n - off;
        if (n > left) n = left;
        if (xd_fx[i].lba != UDF_HOLE) { if (!vr_push(xd_fx[i].lba + off, n, p->aspect)) return 0; }
        else {                                 /* zeros: the disc's 16 blank system sectors */
            if (n > 16u) n = 16u;
            if (!vr_push(0, n, p->aspect)) return 0;
        }
        at += n; left -= n;
        uv_poll();
    }
    return 1;
}

FW_XMEM static int vr_file(const char *name, uint32_t len, uint32_t dir)
{
    uint32_t icb;
    return uv_open(dir) && uv_dir(name, len, &icb) && uv_open(icb);
}
/* gcc puts a string literal in .rodata, which is the TCM; these are in the image */
static const char VRN_VTS[8]   __attribute__((section(".xtext.str"))) = { 'V','I','D','E','O','_','T','S' };
static const char VRN_RTAV[8]  __attribute__((section(".xtext.str"))) = { 'D','V','D','_','R','T','A','V' };
static const char VRN_IFO[12]  __attribute__((section(".xtext.str"))) = { 'V','R','_','M','A','N','G','R','.','I','F','O' };
static const char VRN_VRO[12]  __attribute__((section(".xtext.str"))) = { 'V','R','_','M','O','V','I','E','.','V','R','O' };

FW_XMEM static uint32_t vr_open(void)
{
    uint32_t rtav, icb, i, n, vro, ent = 0, m = 0;
    vr.nprog = vr.nmark = vr.nrun = vr.total = vr.nprot = vr.bad = 0;
    if (!uv_mount()) return VR_NOT;
    if (!uv_open(uv.root)) return VR_NOT;
    if (uv_dir(VRN_VTS, 8, &icb))              /* DVD-Video first: the menus are there */
        return uv_open(icb) && vt_walk() ? VR_DVD : VR_NOT;
    if (!uv_dir(VRN_RTAV, 8, &rtav)) return VR_NOT;
    if (!vr_file(VRN_IFO, 12, rtav)) return VR_NOT;
    if (uv.size_hi || uv.size < 512u) return VR_NOT;
    if (uv.size > VR_MAXIFO) { uv_w(W_FAULT, 1u); return VR_NOT; }
    vr.len = uv.size;
    for (i = 0; i < vr.len; i += 4u) {         /* the index, into DDR3 */
        if (uv.inl) { if (!uv_rd(uv.inl_sec)) return VR_NOT; ((uint32_t *)xd_ifo)[i >> 2] = PB32(uv.inl + i); continue; }
        if (!(i & 2047u)) {
            int r = uv_fsec(i >> 11);
            uint32_t k;
            uv_poll();
            if (!r) return VR_NOT;
            if (r == 2) { for (k = 0; k < 512u; k++) ((uint32_t *)xd_ifo)[(i >> 2) + k] = 0; i += 2044u; continue; }
        }
        ((uint32_t *)xd_ifo)[i >> 2] = PB32(i & 2047u);
    }
    if (!vr_file(VRN_VRO, 12, rtav)) return VR_NOT;
    if (uv.size_hi >= 0x400u) return VR_NOT;
    vro = (uv.size_hi << 21) + (uv.size >> 11) + ((uv.size & 2047u) != 0);
    if (!vr_progs(vro)) return VR_NOT;
    vr_marks();
    for (i = 0; i < vr.nprog; i++) {
        const xt_vp_t *p = &xd_vp[i];
        uint32_t start = vr.total;
        while (m < vr.nmark && xd_vm[m].prog < i) m++;
        if (!p->count) continue;
        if (xd_ifo[267] && vr_scrambled(p)) { vr.nprot++; continue; }
        if (!vr_lay(p)) return VR_NOT;
        for (n = 0; ; n++) {                   /* its start, then its marks */
            uint32_t at = 0;
            if (n) {
                if (m >= vr.nmark || xd_vm[m].prog != i) break;
                at = xd_vm[m++].at;
                if (at >= p->count) continue;
            }
            if (ent >= VR_MAXENT) { uv_w(W_FAULT, 1u); break; }  /* no stop for the rest */
            uv_w(W_TOC_START, start + at);
            uv_w(W_TOC_ENT, (n == 0) << 26 | (uint32_t)p->blk10 << 10 | ent);
            ent++;
        }
    }
    uv_w(W_CPRM, vr.nprot);
    if (!vr.total) return vr.nprot ? VR_NONE : VR_NOT;
    uv_w(W_TOC_TOT, vr.total);
    uv_w(W_TOC_GO, 1u << 12 | ent);            /* kind 1: DVD-VR */
    return VR_PLAY;
}

/* Where virtual sector blk is: the run holding it. blk < vr.total. */
FW_XMEM static uint32_t vr_run_of(uint32_t blk)
{
    uint32_t lo = 0, hi = vr.nrun;
    while (lo < hi) {
        uint32_t mid = (lo + hi) >> 1;
        if (xd_run[mid].virt <= blk) lo = mid + 1u; else hi = mid;
    }
    return lo - 1u;
}

#ifndef FW_HOST
static uint32_t vr_t0;
static uint32_t uv_t0(void) { return vr_t0; }
/* extent 0 of the linear path is the map: the stream's length, and the run's offset */
FW_XMEM static void vr_ext(uint32_t delta)
{
    RD_W(W_EXT_HI) = delta; RD_W(W_EXT_LO) = vr.total; RD_W(W_EXT_ADDR) = 0;
}
/* The pump asked (JOB_MAP): the run holding its block. W_MAP_OK names the block it was looked
 * up for, and the pump takes it only while that is still the block it wants. */
FW_XMEM static void vr_map(void)
{
    uint32_t blk = RD_R(R_MAPBLK), i = vr_run_of(blk);
    vr_ext(xd_run[i].delta);
    RD_W(W_MAP_END) = i + 1u < vr.nrun ? xd_run[i + 1u].virt : vr.total;
    RD_W(W_MAP_ASP) = xd_run[i].asp;
    RD_W(W_MAP_OK) = blk;
}
FW_XMEM static void vr_co(void)
{
    vr.res = vr_open();
    for (;;) co_yield();
}
/* rd_uvts.h's files, into the tables rd_mount.h's walk fills */
static rd_t *vr_rd;
FW_XMEM static void vt_put(uint32_t set, uint32_t what, uint32_t lba, uint32_t blocks, uint32_t bytes)
{
    mount_t *m = &vr_rd->m;
    sel_t *s = &vr_rd->s;
    if (!set) {
        if (what == VT_IFO) { s->vmgi = lba; RD_W(W_VMGI) = 1u; }
        else if (what == VT_BUP) s->vmgi_bup = lba;
        else if (what == VT_MENU) { s->vmgm = lba; s->vmgm_blk = blocks; }
    } else if (what == VT_IFO) { m->pend_ifo = lba; m->pend_ifo_vts = set; }
    else if (what == VT_BUP) { m->pend_bup = lba; m->pend_bup_vts = set; }
    else if (what == VT_MENU) { m->pend_mnu = lba; m->pend_mblk = blocks; m->pend_mnu_vts = set; }
    else mount_title(vr_rd, set, lba, blocks, bytes);
}
/* JOB_MOUNT, sector 16 says UDF: one turn of the parse. 1: the job has ended. */
FW_XMEM static int vr_step(rd_t *r, int first)
{
    vr_t0 = r->t0; vr_rd = r;
    if (first) {
        uint32_t lo = RD_R(R_SIZE_LO), hi = RD_R(R_SIZE_HI);
        uv.total = (hi << 21) + (lo >> 11);
        vr.res = VR_BUSY;
        co_start(vr_co);
    }
    if (!co_resume()) { RD_W(W_FAULT) = 1u; vr.res = VR_NONE; }
    if (vr.res == VR_BUSY) return 0;
    if (vr.res == VR_DVD) { RD_W(W_ISO) = 1u; mount_close(r); sl_mounted(r); return 1; }
    if (vr.res == VR_PLAY) { RD_W(W_ISO) = 0u; vr_ext(xd_run[0].delta); RD_W(W_MAP_ON) = 1u; RD_GO = GO_FLAT; }
    else if (vr.res == VR_NOT && r->m.walk == WALK_NONE) RD_GO = GO_FLAT;   /* as it always was */
    else { RD_W(W_ISO) = 3u; RD_GO = GO_ERROR; }
    r->live = 0;
    return 1;
}
#endif
