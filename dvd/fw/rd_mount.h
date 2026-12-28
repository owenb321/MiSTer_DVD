/* rd_mount.h -- JOB_MOUNT: the mount walk (docs/firmware_model.md 4d).
 *
 * The specification is the RTL it replaced, dvd/dvd_iso_reader.sv's S_CHK_VD0,
 * S_CHK_VD1, S_WALK_ROOT, S_WALK_VTS and the group close at the top of S_FINALIZE
 * (as of the v0.12.0 reader). It reads the same sectors in the same order and writes
 * each reader register at the record where the RTL wrote it, so the reader's output
 * trace holds the same values in the same order (tools/reader_trace_cmp.py).
 *
 *   file byte 0 (§4l, the RTL's S_CHK_RAW / S_WAV_HDR): a raw MODE2/2352 image or a
 *     RIFF/CDXA -> raw mode, FLAT; a RIFF/WAVE -> its chunk walk, FLAT or wav_bad + ERROR;
 *     too small for an ISO -> FLAT
 *   an ISO9660 root with no VIDEO_TS: a DVD-VR disc that has both file systems, or ERROR
 *   sector 16 "BEA01": a UDF volume with no ISO9660 -> a DVD-VR disc's mapped stream, or FLAT
 *     as it always was (rd_vr.h)
 *   volume descriptors 16..32: not "CD001" -> FLAT, a program stream timed first (rd_flat.h); type 1 (PVD) -> iso_mode, its root
 *     record at 156; type 255, or LBA 32 reached -> iso_error, ERROR
 *   the root directory: VIDEO_TS -> walk it; not found -> iso_error, ERROR
 *   VIDEO_TS: VIDEO_TS.IFO/.VOB/.BUP; VTS_xx_0.IFO/.BUP/.VOB held pending for the next
 *     group; VTS_xx_1..9.VOB -> one extent each (xd_ext) and the per-VTS groups
 *     (rd_sel.h's rows), the largest by bytes (best_*), the largest menu VOB (best_mnu_*)
 *   end of VIDEO_TS: close the open group, then on to the title in the same job (rd_sel.h)
 *
 * Arithmetic is at the RTL's widths: p and its sums 12 bits, the parse_buf offset 11
 * bits, vts_num/part_num 8 bits.
 *
 * xd_ext holds the spec's 891 title VOBs (docs/firmware_model.md 4q; the RTL's table held
 * 100). Only a directory that names a set's VOBs twice could pass that, or 15 in one set:
 * what is over is left out and raises the firmware fault (W_FAULT).
 */
#pragma once

#define M_START  0u
#define M_VD     1u
#define M_WALK   2u
#define M_BYTE0  3u
#define M_VR     4u                             /* a UDF volume: rd_vr.h's coroutine has it */
#define M_FLAT   5u                             /* a program stream: rd_flat.h's has it */
#define M_VCD    6u                             /* a raw CD image: rd_vcd.h's has it */
#define WALK_ROOT 0u
#define WALK_VTS  1u
#define WALK_NONE 2u                            /* there was no ISO9660 to walk */
#define SETMAX   15u                            /* VOBs of one set the pump can hold (spec: 9) */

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
FW_XMEM static int vr_step(rd_t *r, int first);        /* rd_vr.h */
FW_XMEM static void fl_step(rd_t *r, int first);       /* rd_flat.h */

/* The byte-0 probe (docs/firmware_model.md §4l; golden: tools/wav_ref.py). Input */
#define R_SIZE_LO 0x07u                        /* file_size, bytes */
#define R_SIZE_HI 0x0Cu
/* writes */
#define W_RAW     0x08u                        /* raw_mode <= 1, raw_pos */
#define W_WAV_END 0x09u                        /* wav_dend (staged) */
#define W_WAV     0x0Au                        /* cdda_mode <= 1, {fs[17:16], payload start[11:0]} */
#define W_WAVBAD  0x0Bu                        /* wav_bad <= 1 */
/* A chunk record starts at or below this offset of sector 0. The golden model rejects past
 * it, and a fetch from here never crosses (2002 + 45 = 2047). */
#define WAV_LAST  2002u

/* RIFF/WAVE, sector 0 resident: walk its chunks to "data". 1: a payload the pump can play,
 * PCM 2ch 16-bit at 44.1 or 48 kHz. The payload ends at the chunk's claim or the end of the
 * file, whichever is first (a streaming writer claims 0xFFFFFFFF; a truncated file over-claims),
 * cut to a whole L/R pair counted from its start. */
FW_XMEM static int mount_wav(rd_t *r)
{
    uint32_t off = 12, good = 0, fs = 0;
    while (off <= WAV_LAST) {
        r->fb = off;
        (void)rd_fetch(r);
        uint32_t id = sh32(r, 0), size = sh32(r, 4);
        if (id == C4('d','a','t','a')) {
            uint32_t start = off + 8u, left = 0xFFFFFFFFu;
            if (!good) return 0;               /* no fmt before it, or not a shape we play */
            if (RD_R(R_SIZE_HI) == 0) left = RD_R(R_SIZE_LO);
            left = left > start ? left - start : 0;
            if (size < left) left = size;
            RD_W(W_WAV_END) = start + (left & ~3u);
            RD_W(W_WAV) = fs << 16 | start;
            return 1;
        }
        if (id == C4('f','m','t',' ')) {
            uint32_t rate = sh32(r, 12);
            fs = rate != 44100u;
            good = sh32(r, 8) == (2u << 16 | 1u) && (sh32(r, 22) & 0xFFFFu) == 16u
                   && (rate == 44100u || rate == 48000u);
        }
        if (size > WAV_LAST) return 0;         /* before the sum, which could wrap */
        off += 8u + size + (size & 1u);        /* the RIFF pad byte */
    }
    return 0;
}

/* File byte 0 is resident. 1: the image is a flat stream (or refused) and the job has ended. */
FW_XMEM static int mount_flat(rd_t *r)
{
    uint32_t w0, w8;
    r->fb = 0;
    vcd_on = 0;
    (void)rd_fetch(r);
    w0 = sh32(r, 0); w8 = sh32(r, 8);
    if (w0 == 0xFFFFFF00u && sh32(r, 4) == 0xFFFFFFFFu && w8 == 0x00FFFFFFu && sh8(r, 15) == 2u)
    {                                          /* the CD sync and a mode-2 header */
        RD_W(W_RAW) = 0;
        if (!RD_R(R_SIZE_HI)) { r->m.ph = M_VCD; vc_step(r, 1); return 1; }    /* a whole VCD? (rd_vcd.h) */
    } else if (w0 == C4('R','I','F','F') && w8 == C4('C','D','X','A'))
        { RD_W(W_RAW) = 2352u - 44u; vc_ok = 0; vcd_on = 1; }    /* its header counts as a sector's tail */
    else if (w0 == C4('R','I','F','F') && w8 == C4('W','A','V','E')) {
        if (!mount_wav(r)) { RD_W(W_WAVBAD) = 1u; RD_GO = GO_ERROR; r->live = 0; return 1; }
    } else if (RD_R(R_SIZE_HI) != 0 || RD_R(R_SIZE_LO) > 16u * 2048u)
        { r->m.ps = w0 == C4(0, 0, 1, 0xBA); return 0; }   /* it can hold an LBA 16: try ISO9660 */
    RD_GO = GO_FLAT;
    r->live = 0;
    return 1;
}

/* The group close: what S_WALK_VTS did when a new VTS's first title VOB arrived, and
 * S_FINALIZE did for the last group. The three updates read the OLD group (they were
 * nonblocking in the RTL), in the RTL's statement order. */
FW_XMNT static void mount_close(rd_t *r)
{
    mount_t *m = &r->m;
    sel_t *s = &r->s;
    if (!m->grp_valid) return;
    uint32_t cnt = m->all_n - m->grp_base;
    if (m->grp_total > m->best_total) {
        m->best_total = m->grp_total;
        s->best_vts = (uint8_t)m->grp_vts;
        s->cur_bc = (uint16_t)(m->grp_base << 4 | cnt);   /* the selection, until a pick */
        s->ifo = m->grp_ifo; s->bup = m->grp_bup;
        RD_W(W_BEST) = m->grp_vts;
    }
    if (s->bc[m->grp_vts] == 0) {              /* the first group of a number wins */
        s->bc[m->grp_vts] = (uint16_t)(m->grp_base << 4 | cnt);
        xt_row_t *w = &xd_row[m->grp_vts];
        w->ifo = m->grp_ifo; w->bup = m->grp_bup; w->mnu = m->grp_mnu; w->mblk = m->grp_mblk;
    }
    if (m->grp_mblk > m->best_mblk) {
        m->best_mblk = m->grp_mblk;
        RD_W(W_BEST_MVTS) = m->grp_vts;
    }
}

/* A title VOB (or a piece of one: UDF only): the set's group, opened by its first, and an
 * entry in the table. The pending records are the ones named before it. */
FW_XMNT static void mount_title(rd_t *r, uint32_t vts, uint32_t extlba, uint32_t blocks, uint32_t datalen)
{
    mount_t *m = &r->m;
    if (m->all_n >= MAXEXT || (vts == m->grp_vts && m->all_n - m->grp_base >= SETMAX)) { RD_W(W_FAULT) = 1u; return; }
    if (vts != m->grp_vts) {
        mount_close(r);
        m->grp_base = m->all_n; m->grp_total = datalen; m->grp_vts = vts; m->grp_valid = 1;
        m->grp_ifo  = m->pend_ifo_vts == vts ? m->pend_ifo : 0;
        m->grp_bup  = m->pend_bup_vts == vts ? m->pend_bup : 0;
        m->grp_mnu  = m->pend_mnu_vts == vts ? m->pend_mnu : 0;
        m->grp_mblk = m->pend_mnu_vts == vts ? m->pend_mblk : 0;
    } else
        m->grp_total += datalen;
    xd_ext[m->all_n].lba = extlba;
    xd_ext[m->all_n].blocks = blocks;
    m->all_n++;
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
    /* a record is one of these or a title VOB, never both, so the group a title opens
     * reads the pending records as they were before it (they were nonblocking in the RTL) */
    if (zero && ext == C4(0,'I','F','O')) { m->pend_ifo = extlba; m->pend_ifo_vts = vts; }
    if (zero && ext == C4(0,'B','U','P')) { m->pend_bup = extlba; m->pend_bup_vts = vts; }
    if (vob && part == 0) { m->pend_mnu = extlba; m->pend_mblk = blocks; m->pend_mnu_vts = vts; }
    if (vob && part >= 1 && part <= 9) mount_title(r, vts, extlba, blocks, datalen);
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
    if (m->walk == WALK_ROOT) { m->ph = M_VR; (void)vr_step(r, 1); }  /* no VIDEO_TS */
    else { mount_close(r); sl_mounted(r); }
    return 1;
}

FW_XMNT static void mount_step(rd_t *r)
{
    mount_t *m = &r->m;
    switch (m->ph) {
    case M_START:
        for (uint32_t i = 0; i < 16u; i++)     /* until a PGC's palette comes: a grey ramp */
            FW_OV(OV_PAL + i) = pal_rgb((i ? 16u + 15u * i : 0u) << 16 | 0x8080u);
        m->ph = M_BYTE0;
        RD_READ = 0u;
        return;
    case M_BYTE0:
        if (mount_flat(r)) return;             /* not an ISO9660 candidate: the job ended */
        m->vd = 16; m->ph = M_VD; r->fb = 0;
        RD_READ = 16u;
        return;
    case M_VD:                                 /* S_CHK_VD0, on the sector just read */
        r->fb = 0;
        (void)rd_fetch(r);                     /* offset 0: never crosses */
        uint32_t vd_type = sh8(r, 0);
        if (sh32(r, 1) != C4('C','D','0','0') || sh8(r, 5) != '1') {
            if (m->vd == 16u && sh32(r, 1) == C4('B','E','A','0') && sh8(r, 5) == '1') {
                m->walk = WALK_NONE; m->ph = M_VR; (void)vr_step(r, 1); return;   /* UDF alone: a recorder's disc? */
            }
            if (m->vd == 16u && m->ps) { m->ph = M_FLAT; fl_step(r, 1); return; }   /* time it first */
            RD_GO = GO_FLAT; r->live = 0; return;
        }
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
    case M_VR:
        (void)vr_step(r, 0);
        return;
    case M_VCD:
        vc_step(r, 0);
        return;
    case M_FLAT:
        fl_step(r, 0);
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
