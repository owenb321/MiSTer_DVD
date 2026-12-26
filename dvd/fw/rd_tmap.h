/* rd_tmap.h -- phase 3 job 7: the time-map seek (docs/firmware_model.md §4j).
 *
 * JOB_TMAP: a TIME seek inside a DVD title, opened after the seek's flush. Resolves
 * PGC-relative seconds to a sector through VTS_TMAPT (issue #127, docs/dvd_nav.md §2h) and
 * hands it to the ordinary VOBU snap. This is dvd_iso_reader.sv's S_TMAP, decision for
 * decision; every implausible value keeps the caller's own sector estimate (GO_TMFAIL).
 *
 * VTS_TMAPT (VTSI_MAT@212): nr_of_tmaps u16, zero u16, last_byte u32, tmap_offset u32[nr]
 * from its start. VTS_TMAP[pgcn-1]: tmu u8 (s), zero u8, nr_of_entries u16, map_ent u32[]:
 * entry j is the VOBS sector of the VOBU at (j+1)*tmu, bit 31 a discontinuity flag (masked,
 * as libdvdnav does). Library sweep (tools/tmap_check.py): 91.8 % of 1,432 maps land within
 * 1.04 s of the time each entry claims.
 *
 * ★ The map's header is cached for the loaded PGC (m->v), so a repeat costs one IFO read.
 * wk_play() drops it: a cell-mode seek can only follow a PGC loaded there, on any disc.
 */

#define R_TMS     0x09u   /* seek_tm_s, PGC-relative seconds */
#define R_CPGCN   0x0Au   /* cur_pgcn */
#define W_TMRBN   0x90u   /* seek_rbn_l (label 0x490), unless a newer seek has latched */
#define GO_TM     1u      /* resolved: seek_rbn_l is the map's sector */
#define GO_TMFAIL 2u      /* no usable map: seek_rbn_l is the caller's estimate */

/* the reader's S_SECREAD + S_FETCH: sector sec, shadow at byte off */
static inline __attribute__((always_inline)) void tm_read(rd_t *r, uint32_t sec, uint32_t off, uint32_t ph)
{
    RD_READ = sec;
    r->fb = off;
    r->t.ph = (uint8_t)ph;
}

FW_XMEM static void tm_step(rd_t *r)
{
    tmap_t *m = &r->t;
    uint32_t p, j, lo, hi, d, e;
    if (m->ph != TM_START && m->ph != TM_ENT && !rd_fetch(r)) return;
    switch (m->ph) {
    case TM_START:
        m->s = RD_R(R_TMS) & 0x1FFFFu;
        if (m->v) { m->ph = TM_ENT; return; }
        tm_read(r, RD_R(R_IFO), 212u, TM_MAT);          /* VTSI_MAT.vts_tmapt */
        return;
    case TM_MAT:
        p = sh_be32(r, 0);
        m->pgcn = RD_R(R_CPGCN) & 0xFFFFu;
        if (p == 0 || m->pgcn == 0) break;              /* the disc authors no map */
        m->sec = RD_R(R_IFO) + p;
        tm_read(r, m->sec, 0, TM_TAB);
        return;
    case TM_TAB:
        if (m->pgcn > sh_be16(r, 0)) break;             /* no map for this PGC */
        p = 4u + 4u * m->pgcn;                          /* tmap_offset[pgcn-1] */
        tm_read(r, m->sec + (p >> 11), p & 0x7FFu, TM_TAB2);
        return;
    case TM_TAB2:
        p = sh_be32(r, 0);
        m->off = p & 0x7FFu;
        m->sec += p >> 11;
        tm_read(r, m->sec, m->off, TM_HDR);
        return;
    case TM_HDR:
        m->tmu = sh8(r, 0); m->nent = sh_be16(r, 2);
        if (m->tmu == 0 || m->nent == 0) break;         /* an empty map (3 % of discs) */
        m->v = 1; m->ph = TM_ENT;
        return;
    case TM_ENT:
        /* the bracket: lo = time k*tmu = entry k-1 (k = 0: the title's first program,
         * libdvdnav's "fake entry -1"), hi = entry k. Past the map, both are the last. */
        m->k = m->s / m->tmu; m->r = m->s % m->tmu;
        if (m->k > 65535u) m->k = 65535u;
        j = m->k == 0 ? 0 : m->k > m->nent ? m->nent - 1u : m->k - 1u;
        p = m->off + 4u + 4u * j;
        tm_read(r, m->sec + (p >> 11), p & 0x7FFu, TM_LAND);
        return;
    default:                                            /* TM_LAND: the two entries */
        e = sh_be32(r, 0) & 0x7FFFFFFFu;
        lo = m->k == 0 ? r->k.tstart : e;
        hi = m->k == 0 || m->k >= m->nent ? e : sh_be32(r, 4) & 0x7FFFFFFFu;
        /* a map that runs backward or outside this title's own sectors is not its map */
        if (hi < lo || hi > r->k.tlast || lo < r->k.tfirst) break;
        d = hi - lo;                                    /* d * r / tmu, without 40 bits */
        RD_W(W_TMRBN) = lo + (m->k >= m->nent ? 0u
                              : d / m->tmu * m->r + d % m->tmu * m->r / m->tmu);
        lk_go(r, GO_TM);
        return;
    }
    lk_go(r, GO_TMFAIL);
}
