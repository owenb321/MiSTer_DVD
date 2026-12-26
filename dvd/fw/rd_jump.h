/* rd_jump.h -- phase 3 job 5: a jump's IFO hops (docs/firmware_model.md §4h).
 *
 * JOB_JUMP: the pump has read the IFO sector 0 a jump goes through (the VMGI, or a VTSM
 * jump's VTSI), past the IFO header gate, so vmgi_lba / jmp_ifo_lba already name the IFO or
 * its .BUP. {probe, dom} says which hop it is. This is dvd_iso_reader.sv's S_VMG_CAT,
 * S_JMP_VMGI, S_JMP_VTSM, S_MENU_VATR and S_TT_RES*, decision for decision; a hop that ends
 * in a PGCI_UT runs on into the lookup (rd_look.h, LK_UT) in the same job.
 */

/* inputs */
#define R_VMGI    0x06u   /* vmgi_lba */
#define R_JIFO    0x07u   /* jmp_ifo_lba (a VTSM jump's VTSI) */
#define JTTN()    ((RD_R(R_JPTT) >> 16) & 0x7Fu)   /* jttn_l */
/* writes (labels 0x470 + k) */
#define W_RMASK   0x70u   /* vmg_rmask */
#define W_FPNONE  0x71u   /* no First Play PGC: the whole re-aim at the VMGM, in one write */
#define W_UTLBA   0x72u   /* jmp_ut_lba */
#define W_MENUAR  0x73u   /* {menu_ar_wide[2], menu_ar_df[1:0]} */
#define W_JTT     0x74u   /* {want_ttn[14:8], title_set[7:0]}: want_ttn, target_vtsn,
                           * play_vtsn, and want_pgcn <= 0 */
#define GO_SELECT 7u      /* the group scan for target_vtsn (S_SELECT, as a title) */

#define DOM_VMGM  1u
#define DOM_VTSM  2u

/* a PGCI_UT at base + ptr: note it, take the menu's aspect from the resident MAT sector
 * (a probe must not: those are outputs), read it, and go on as the lookup */
FW_XMEM static void jp_ut(rd_t *r, uint32_t base, uint32_t ptr)
{
    uint32_t ut = base + ptr, a;
    RD_W(W_UTLBA) = ut;
    if (!(RD_R(R_LKF) >> 31)) {
        /* VMGM/VTSM_V_ATR@0x100, high byte: display_aspect_ratio [3:2] (3 = 16:9) and
         * permitted_df [1:0] (bit 0 no letterbox, bit 1 no pan & scan) */
        a = RD_PBU(256);
        RD_W(W_MENUAR) = ((a & 0x0Cu) == 0x0Cu ? 4u : 0u) | (a & 3u);
    }
    RD_READ = ut;
    r->jp = 0;
    lk_init(r);                                /* after W_FPNONE: dom and want_pgcn */
    r->l.ph = LK_UT;
}

FW_XMEM static void jp_hop(rd_t *r)
{
    uint32_t probe = RD_R(R_LKF) >> 31, dom = RD_R(R_MISC) >> 30, vmgi = RD_R(R_VMGI), p, t;
    if (!probe && dom == DOM_VTSM) {
        p = pb_be32(208);                      /* VTSI_MAT.vtsm_pgci_ut */
        if (p == 0 || p > PTR_MAX) lk_go(r, GO_DONE_ERR);   /* no VTSM menu: emu -> VMGM */
        else jp_ut(r, RD_R(R_JIFO), p);
        return;
    }
    if (!probe && dom == DOM_TT) {             /* JumpTT: VMGI_MAT.tt_srpt */
        p = pb_be32(196); t = JTTN();
        if (p == 0 || p > 65535u || t == 0) { lk_go(r, GO_DONE_ERR); return; }
        RD_READ = vmgi + p;
        r->j_off = 12u * t - 4u;               /* TT_SRP[t-1] @ 8 + 12(t-1), <= 1,520 */
        r->jp = 1 + JP_TTSRP;
        return;
    }
    RD_W(W_RMASK) = RD_PBU(35) & 0xFFu;        /* vmg_category: the region mask */
    if (!probe && dom == DOM_FP) {
        p = pb_be32(132);                      /* the First Play PGC's BYTE offset */
        if (p != 0) {
            if (p > PTR_MAX) { lk_go(r, GO_DONE_ERR); return; }
            RD_W(W_CURPGCN) = 0;
            RD_W(W_LINK) = 0; RD_W(W_LINK) = 0x10000u;
            RD_W(W_PGCSEC) = vmgi + (p >> 11);
            RD_W(W_PGCOFF2) = p & 0x7FFu;
            RD_READ = vmgi + (p >> 11);
            r->jp = 1 + JP_HDR;
            return;
        }
        /* No First Play PGC: libdvdnav's set_FP_PGC plays VMGM PGC 1 in the First Play
         * domain, and a link from it resolves through the same VMGM PGCIT. So the jump
         * becomes a VMGM one at its own PGCN (0 -> 1); the VM keeps its domain. If the
         * VMGM has no menus either, the @200 check below errors as before (2 library
         * discs; docs/nav_engine.md 5a). */
        RD_W(W_FPNONE) = 0;
    }
    p = pb_be32(200);                          /* VMGI_MAT.vmgm_pgci_ut */
    if (p == 0 || p > PTR_MAX) lk_go(r, probe ? GO_DONE : GO_DONE_ERR);
    else jp_ut(r, vmgi, p);
}

FW_XMEM static void jp_step(rd_t *r)
{
    uint32_t vts, ttn;
    switch (r->jp - 1) {
    case JP_HOP: jp_hop(r); return;
    case JP_TTSRP:                             /* title_set_nr@6, vts_ttn@7 */
        vts = RD_PBU(r->j_off + 6u);
        ttn = (vts >> 8) & 0xFFu; vts &= 0xFFu;
        if (vts == 0 || vts > 99u || ttn == 0) { lk_go(r, GO_DONE_ERR); return; }
        RD_W(W_JTT) = (ttn & 0x7Fu) << 8 | vts;
        lk_go(r, GO_SELECT);
        return;
    default:                                   /* the FP PGC's sector is in */
        lk_go(r, GO_HDR);
        return;
    }
}
