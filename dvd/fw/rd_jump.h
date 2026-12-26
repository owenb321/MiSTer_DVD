/* rd_jump.h -- phase 3 job 5: a jump's IFO hops (docs/firmware_model.md §4h).
 *
 * rd_sel.h has opened the IFO a jump (or the Title probe) goes through: the VMGI, or a VTSM
 * jump's VTSI. Its sector 0 is resident, and r->s.vmgi / r->s.jifo name the IFO or its .BUP.
 * {probe, dom} says which hop it is. This is dvd_iso_reader.sv's S_VMG_CAT,
 * S_JMP_VMGI, S_JMP_VTSM, S_MENU_VATR and S_TT_RES*, decision for decision; a hop that ends
 * in a PGCI_UT runs on into the lookup (rd_look.h, LK_UT) in the same job.
 */

/* inputs */
#define JTTN()    ((RD_R(R_JPTT) >> 16) & 0x7Fu)   /* jttn_l */
/* writes (labels 0x470 + k) */
#define W_RMASK   0x70u   /* vmg_rmask */
#define W_FPNONE  0x71u   /* no First Play PGC: the whole re-aim at the VMGM, in one write */
#define W_MENUAR  0x73u   /* {menu_ar_wide[2], menu_ar_df[1:0]} */
#define W_JTT     0x74u   /* {want_ttn[14:8], title_set[7:0]}: want_ttn, play_vtsn,
                           * and want_pgcn <= 0 */

#define DOM_VMGM  1u
#define DOM_VTSM  2u

/* a PGCI_UT at base + ptr: note it, take the menu's aspect from the resident MAT sector
 * (a probe must not: those are outputs), read it, and go on as the lookup */
FW_XMEM static void jp_ut(rd_t *r, uint32_t base, uint32_t ptr)
{
    uint32_t ut = base + ptr, a;
    if (!r->s.probe) {
        /* VMGM/VTSM_V_ATR@0x100, high byte: display_aspect_ratio [3:2] (3 = 16:9) and
         * permitted_df [1:0] (bit 0 no letterbox, bit 1 no pan & scan) */
        a = RD_PBU(256);
        RD_W(W_MENUAR) = ((a & 0x0Cu) == 0x0Cu ? 4u : 0u) | (a & 3u);
    }
    RD_READ = ut;
    r->jp = 0;
    lk_init(r);                                /* after W_FPNONE: dom and want_pgcn */
    r->l.ut = ut;
    r->l.ph = LK_UT;
}

FW_XMEM static void sl_jump(rd_t *r);          /* rd_sel.h */
FW_XMEM static void sl_gate(rd_t *r);
FW_XMEM static void sl_opened(rd_t *r);
FW_XMEM static void sl_title(rd_t *r, uint32_t vts);
FW_XMEM static void sl_vmgm(rd_t *r);

FW_XMEM static void jp_hop(rd_t *r)
{
    uint32_t probe = r->s.probe, dom = RD_R(R_MISC) >> 30, vmgi = r->s.vmgi, p, t;
    if (!probe && dom == DOM_VTSM) {
        p = pb_be32(208);                      /* VTSI_MAT.vtsm_pgci_ut */
        if (p == 0 || p > PTR_MAX) lk_go(r, GO_DONE_ERR);   /* no VTSM menu: emu -> VMGM */
        else jp_ut(r, r->s.jifo, p);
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
            r->jp = 0;
            pc_take(r, vmgi + (p >> 11), p & 0x7FFu);
            return;
        }
        /* No First Play PGC: libdvdnav's set_FP_PGC plays VMGM PGC 1 in the First Play
         * domain, and a link from it resolves through the same VMGM PGCIT. So the jump
         * becomes a VMGM one at its own PGCN (0 -> 1); the VM keeps its domain. If the
         * VMGM has no menus either, the @200 check below errors as before (2 library
         * discs; docs/nav_engine.md 5a). */
        sl_vmgm(r);
        RD_W(W_FPNONE) = 0;
    }
    p = pb_be32(200);                          /* VMGI_MAT.vmgm_pgci_ut */
    if (p == 0 || p > PTR_MAX) lk_miss(r);
    else jp_ut(r, vmgi, p);
}

FW_XMEM static void jp_step(rd_t *r)
{
    uint32_t vts, ttn;
    switch (r->jp - 1) {
    case JP_START: sl_jump(r); return;
    case JP_GATE: case JP_BUP: sl_gate(r); return;
    case JP_RAW: sl_opened(r); return;         /* the IFO again, its .BUP no better */
    case JP_HOP: jp_hop(r); return;
    default:                                   /* JP_TTSRP: title_set_nr@6, vts_ttn@7 */
        vts = RD_PBU(r->j_off + 6u);
        ttn = (vts >> 8) & 0xFFu; vts &= 0xFFu;
        if (vts == 0 || vts > 99u || ttn == 0) { lk_go(r, GO_DONE_ERR); return; }
        RD_W(W_JTT) = (ttn & 0x7Fu) << 8 | vts;
        sl_title(r, vts);
        return;
    }
}
