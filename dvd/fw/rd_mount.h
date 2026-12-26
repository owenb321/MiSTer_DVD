/* rd_mount.h -- JOB_MOUNT: the mount walk (docs/firmware_model.md 4d).
 *
 * The specification is the RTL it replaced, dvd/dvd_iso_reader.sv's S_CHK_VD0,
 * S_CHK_VD1, S_WALK_ROOT, S_WALK_VTS and the group close at the top of S_FINALIZE
 * (as of the v0.12.0 reader). It reads the same sectors in the same order and writes
 * each reader register at the record where the RTL wrote it, so the reader's output
 * trace holds the same values in the same order (tools/reader_trace_cmp.py).
 *
 *   volume descriptors 16..32: not "CD001" -> FLAT; type 1 (PVD) -> iso_mode, its root
 *     record at 156; type 255, or LBA 32 reached -> iso_error, ERROR
 *   the root directory: VIDEO_TS -> walk it; not found -> iso_error, ERROR
 *   VIDEO_TS: VIDEO_TS.IFO/.VOB/.BUP; VTS_xx_0.IFO/.BUP/.VOB held pending for the next
 *     group; VTS_xx_1..9.VOB -> one extent each (all_n < 100) and the per-VTS groups
 *     (rd_sel.h's rows), the largest by bytes (best_*), the largest menu VOB (best_mnu_*)
 *   end of VIDEO_TS: close the open group, then on to the title in the same job (rd_sel.h)
 *
 * Arithmetic is at the RTL's widths: p and its sums 12 bits, the parse_buf offset 11
 * bits, all_n/base/cnt 7 bits, vts_num/part_num 8 bits.
 *
 * ⚠ ext_mem holds 100 title VOBs (MAXEXT); a VOB past the 100th is skipped, silently,
 * exactly as the RTL did. That bound is below the spec maximum (99 VTS x 9 parts): a
 * known gap, recorded in docs/firmware_model.md 4d, not fixed inside the port.
 */
#pragma once

#define M_START  0u
#define M_VD     1u
#define M_WALK   2u
#define WALK_ROOT 0u
#define WALK_VTS  1u
#define MAXEXT   100u

static void mount_init(mount_t *m)
{
    m->ph = M_START;
    m->all_n = 0;
    m->grp_vts = 0xFFu; m->grp_valid = 0; m->grp_base = 0; m->grp_total = 0;
    m->grp_ifo = 0; m->grp_bup = 0; m->grp_mnu = 0; m->grp_mblk = 0;
    m->pend_ifo = 0; m->pend_bup = 0; m->pend_mnu = 0; m->pend_mblk = 0;
    m->pend_ifo_vts = 0xFFu; m->pend_bup_vts = 0xFFu; m->pend_mnu_vts = 0xFFu;
    m->best_total = 0; m->best_mblk = 0;
}

FW_XMEM static void sl_mounted(rd_t *r);       /* rd_sel.h */

/* The group close: what S_WALK_VTS did when a new VTS's first title VOB arrived, and
 * S_FINALIZE did for the last group. The three updates read the OLD group (they were
 * nonblocking in the RTL), in the RTL's statement order. */
FW_XMNT static void mount_close(rd_t *r)
{
    mount_t *m = &r->m;
    sel_t *s = &r->s;
    if (!m->grp_valid) return;
    uint32_t cnt = (m->all_n - m->grp_base) & 0x7Fu;
    if (m->grp_total > m->best_total) {
        m->best_total = m->grp_total;
        s->best_vts = (uint8_t)m->grp_vts;
        s->cur_bc = (uint16_t)(m->grp_base << 8 | cnt);   /* the selection, until a pick */
        s->ifo = m->grp_ifo; s->bup = m->grp_bup;
        RD_W(W_BEST) = m->grp_vts;
    }
    if (s->bc[m->grp_vts] == 0) {              /* the first group of a number wins */
        s->bc[m->grp_vts] = (uint16_t)(m->grp_base << 8 | cnt);
        s->row[m->grp_vts].ifo = m->grp_ifo; s->row[m->grp_vts].bup  = m->grp_bup;
        s->row[m->grp_vts].mnu = m->grp_mnu; s->row[m->grp_vts].mblk = m->grp_mblk;
    }
    if (m->grp_mblk > m->best_mblk) {
        m->best_mblk = m->grp_mblk;
        RD_W(W_BEST_MVTS) = m->grp_vts;
    }
}

/* One VIDEO_TS record (S_WALK_VTS's rec_ok arm, before its advance). Masks and
 * compares, not shifts (rd.h: the shifter is one bit a cycle). */
FW_XMNT static void mount_vts_rec(rd_t *r)
{
    mount_t *m = &r->m;
    uint32_t extlba = sh32(r, 2), datalen = sh32(r, 10);
    uint32_t blocks = (datalen + 2047u) >> 11;
    uint32_t namelen = sh8(r, 32), dir = sh8(r, 25) & 2u;
    uint32_t n0 = sh32(r, 33), n1 = sh32(r, 37), n2 = sh32(r, 41);   /* name [33..44] */
    uint32_t ext = n2 & 0xFFFFFF00u;                                 /* [42..44] */
    int dot41 = (n2 & 0xFFu) == '.';
    int vmgi_pfx = !dir && n0 == C4('V','I','D','E') && n1 == C4('O','_','T','S') && dot41;
    int pfx_vts = n0 == C4('V','T','S','_');
    int vob = namelen >= 12 && !dir && pfx_vts && n2 == C4('.','V','O','B');
    int zero = namelen >= 12 && !dir && pfx_vts && (n1 & 0xFFFF0000u) == C4(0,0,'_','0') && dot41;
    uint32_t d1 = (uint8_t)((n1 & 0xFFu) - 0x30), d2 = (uint8_t)(sh8(r, 38) - 0x30);
    /* x10 without a mul: -Os folds (d1 << 3) + (d1 << 1) back into a mul (shorter, and
     * ~34 cycles on MulDivIterative against 4 on the shifter), so an empty asm hides
     * the intermediate from it. Found by a PC profile, 2026-12-26. */
    uint32_t d1x2 = d1 << 1, d1x8;
    __asm__("" : "+r"(d1x2));
    d1x8 = d1x2 << 2;
    __asm__("" : "+r"(d1x8));                  /* else (t << 2) + t becomes a mul by 5 */
    uint32_t vts = (d1x8 + d1x2 + d2) & 0xFFu;
    uint32_t part = (uint8_t)(sh8(r, 40) - 0x30);
    if (d1 > 9u || d2 > 9u) { vob = 0; zero = 0; }   /* VTS_xx: not a title set's number */

    if (vmgi_pfx && ext == C4(0,'I','F','O')) { r->s.vmgi = extlba; RD_W(W_VMGI) = 1u; }
    if (vmgi_pfx && ext == C4(0,'V','O','B')) { r->s.vmgm = extlba; r->s.vmgm_blk = blocks; }
    if (vmgi_pfx && ext == C4(0,'B','U','P')) r->s.vmgi_bup = extlba;
    /* the pending records: read below by this record's own group open with their OLD
     * values (nonblocking in the RTL); a record cannot be both one of these and a title
     * VOB, so assigning them first changes nothing */
    uint32_t o_ifo = m->pend_ifo, o_ifo_vts = m->pend_ifo_vts;
    uint32_t o_bup = m->pend_bup, o_bup_vts = m->pend_bup_vts;
    uint32_t o_mnu = m->pend_mnu, o_mblk = m->pend_mblk, o_mnu_vts = m->pend_mnu_vts;
    if (zero && ext == C4(0,'I','F','O')) { m->pend_ifo = extlba; m->pend_ifo_vts = vts; }
    if (zero && ext == C4(0,'B','U','P')) { m->pend_bup = extlba; m->pend_bup_vts = vts; }
    if (vob && part == 0) { m->pend_mnu = extlba; m->pend_mblk = blocks; m->pend_mnu_vts = vts; }
    if (vob && part >= 1 && part <= 9 && m->all_n < MAXEXT) {
        if (vts != m->grp_vts) {
            mount_close(r);
            m->grp_base = m->all_n; m->grp_total = datalen; m->grp_vts = vts; m->grp_valid = 1;
            m->grp_ifo  = o_ifo_vts == vts ? o_ifo : 0;
            m->grp_bup  = o_bup_vts == vts ? o_bup : 0;
            m->grp_mnu  = o_mnu_vts == vts ? o_mnu : 0;
            m->grp_mblk = o_mnu_vts == vts ? o_mblk : 0;
        } else
            m->grp_total += datalen;
        RD_W(W_EXT_HI)   = extlba;
        RD_W(W_EXT_LO)   = blocks;
        RD_W(W_EXT_ADDR) = m->all_n;
        m->all_n = (m->all_n + 1u) & 0x7Fu;
    }
}

/* Read the next directory sector, or end the directory (S_WALK_*'s !rec_ok arm).
 * Returns 1 when the slice must stop (a read or a GO was issued). */
FW_XMNT static int mount_next_sector(rd_t *r)
{
    mount_t *m = &r->m;
    if (m->dir_remain > 2048u) {
        m->dir_remain -= 2048u;
        m->dir_lba++;
        m->p = 0; r->fb = 0;
        RD_READ = m->dir_lba;
        return 1;
    }
    if (m->walk == WALK_ROOT) { RD_W(W_ISO) = 3u; RD_GO = GO_ERROR; }   /* no VIDEO_TS */
    else { mount_close(r); sl_mounted(r); return 1; }
    r->live = 0;
    return 1;
}

FW_XMNT static void mount_step(rd_t *r)
{
    mount_t *m = &r->m;
    switch (m->ph) {
    case M_START:                              /* S_CHK_RAW's read of LBA 16 */
        m->vd = 16; m->ph = M_VD; r->fb = 0;
        RD_READ = 16u;
        return;
    case M_VD:                                 /* S_CHK_VD0, on the sector just read */
        r->fb = 0;
        (void)rd_fetch(r);                     /* offset 0: never crosses */
        uint32_t vd_type = sh8(r, 0);
        if (sh32(r, 1) != C4('C','D','0','0') || sh8(r, 5) != '1') { RD_GO = GO_FLAT; r->live = 0; return; }
        if (vd_type == 1) {                       /* the PVD: its root record (S_CHK_VD1) */
            RD_W(W_ISO) = 1u;
            r->fb = 156;
            (void)rd_fetch(r);                 /* 156 + 45 < 2048 */
            m->dir_lba = sh32(r, 2);
            m->dir_remain = sh32(r, 10);
            m->walk = WALK_ROOT; m->p = 0; r->fb = 0; m->ph = M_WALK;
            RD_READ = m->dir_lba;
            return;
        }
        if (vd_type == 255 || m->vd >= 32u) { RD_W(W_ISO) = 3u; RD_GO = GO_ERROR; r->live = 0; return; }
        m->vd++;
        RD_READ = m->vd;
        return;
    case M_WALK:                               /* S_WALK_ROOT / S_WALK_VTS */
        for (;;) {
            if (!rd_fetch(r)) return;          /* it crossed: the next sector is coming */
            uint32_t len = sh8(r, 0);
            uint32_t secb = m->dir_remain > 2048u ? 2048u : (m->dir_remain & 0xFFFu);
            int ok = len != 0 && ((m->p + len) & 0xFFFu) <= secb
                              && ((m->p + 33u) & 0xFFFu) <= secb;
            if (!ok) { (void)mount_next_sector(r); return; }
            if (m->walk == WALK_ROOT) {
                if (sh8(r, 32) == 8 && (sh8(r, 25) & 2u) && sh32(r, 33) == C4('V','I','D','E')
                                                       && sh32(r, 37) == C4('O','_','T','S')) {
                    m->dir_lba = sh32(r, 2);
                    m->dir_remain = sh32(r, 10);
                    m->walk = WALK_VTS; m->p = 0; r->fb = 0;
                    RD_READ = m->dir_lba;
                    return;
                }
            } else
                mount_vts_rec(r);
            m->p = (m->p + len) & 0xFFFu;
            r->fb = m->p & 0x7FFu;
            if (FW_CYCLES - r->t0 > RD_SLICE) return;   /* resume at this record */
        }
    }
}
