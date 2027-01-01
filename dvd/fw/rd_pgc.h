/* rd_pgc.h -- phase 3 job 6: the PGC chain (docs/firmware_model.md §4i).
 *
 * From a PGC's header sector to "play it": the header's first bytes, the header walk
 * (rd_walk.h), the decision on a PGC with no cells, the cell table walk. It runs at the end
 * of whichever job found the PGC (rd_look.h's take, or a First Play jump), and a PGC it
 * cannot play goes back to the lookup for another one, all in that job. This is
 * dvd_iso_reader.sv's S_PGC_HDR and S_PGC_CELLCHK, decision for decision.
 */

/* writes (labels 0x480 + k) */
#define W_PBT     0x80u   /* pgc_playback_time */
#define W_HDR     0x81u   /* {pgc_off[26:16], nr_cells[15:8], nr_pgm[7:0]}: cmd_nr_pgm, and
                           * the old PGC's still time, links and pgc_ctl_valid cleared.
                           * [26:8] are for the benches: the reader keeps neither */
#define GO_STUB   9u      /* loaded, commands only (S_DONE, not cell mode) */
#define GO_FP     10u     /* loaded, a First Play PGC (commands only) */

/* The PGC at {sec, off}: read its header sector and enter the chain */
FW_XMEM static void pc_take(rd_t *r, uint32_t sec, uint32_t off)
{
    r->k.pgc_sec = sec; r->k.pgc_off = off;
    r->k.link[0] = 0; r->k.link[1] = 0;
    RD_READ = sec;
    r->fb = off;
    r->pc = PC_HDR;
}

/* S_PGC_HDR: PGC@2..7 are shadowed (a header in a sector's last bytes included) */
FW_XMEM static void pc_hdr(rd_t *r)
{
    walk_t *k = &r->k;
    uint32_t misc = RD_R(R_MISC), n = sh8(r, 2);
    k->nr_pgm = n > 99u ? 0u : n;              /* the spec's 99 programs */
    k->nr_cells = sh8(r, 3);
    RD_W(W_PBT) = sh_be32(r, 4);
    RD_W(W_HDR) = k->pgc_off << 16 | k->nr_cells << 8 | k->nr_pgm;
    k->dom = misc >> 30;
    k->use_jcell = (misc >> 24) & 1u;
    k->jpgn = (misc >> 16) & 0xFFu;
    k->cpb = 0; k->pre = 0; k->post = 0;
    k->pbs = RD_PBSEC;
    k->i = 0; k->i8 = 0;
    k->ph = WK_ACTL; k->left = 16; wk_at(k, 12);
    r->pc = PC_WALK;
}

/* take PGCN n of the active PGCIT instead (it exists) */
FW_XMEM static void pc_retake(rd_t *r, uint32_t n)
{
    RD_W(W_WANT) = n;
    r->pc = PC_NONE; r->jp = 0; r->vt = 0;
    lk_init(r);
}

/* S_PGC_CELLCHK: the header walk is over */
FW_XMEM static void pc_chk(rd_t *r)
{
    walk_t *k = &r->k;
    look_t *l = &r->l;
    uint32_t f, t;
    if (k->dom == DOM_FP) { lk_go(r, GO_FP); return; }
    if (k->nr_cells != 0 && k->cpb != 0) {
        k->pbs = RD_PBSEC;
        k->i = 0; k->i8 = 0; k->bi = 0; k->wi = 0;
        k->ph = WK_CELL; k->left = k->nr_cells * 24u;
        wk_at(k, k->cpb);
        r->pc = PC_CELLS;
        return;
    }
    /* ★ No cells. With the VM on, a PGC with commands is a stub: report it loaded and the
     * VM runs them (LinkPGCN / JumpSS trampolines). POST alone counts: menu discs route
     * buttons that share one LinkPGCN target through a stub whose POST reads HL_BTNN, and a
     * PRE-only test failed the link on 15 of 122 library discs (Dinosaur, The Residents). */
    f = RD_R(R_LKF);
    if (((f >> 30) & 1u) && (k->pre != 0 || k->post != 0)) { lk_go(r, GO_STUB); return; }
    if ((f >> 29) & 1u) {                      /* a menu: follow its LinkPGCN, twice at most */
        t = k->link[0] != 0 ? k->link[0] : k->link[1];
        if (t == 0 || r->follow >= 2u || t > l->nr) { lk_go(r, GO_DONE_ERR); return; }
        r->follow++;
        pc_retake(r, t);
        return;
    }
    /* ★ Auto (Disc Menus off): try the next PGC, never the whole VTS linearly while
     * another PGC exists. Copy-protected discs put unreadable sectors where no cell points:
     * "OZ: The Great and Powerful" (issue #112) has a 72-cell decoy PGCN 1 with
     * cell_playback_offset 0, and streaming from RBN 0 cost the drive ~30 s a bad sector.
     * OZ is the only one of 1,231 library images that comes here. */
    if (!((f >> 30) & 1u) && ((l->srp_i + 1u) & 0xFFFFu) < l->nr) {
        pc_retake(r, (l->srp_i + 2u) & 0xFFFFu);
        /* on a mount it stands in for the duration scan's winner, so its chapter table is
         * reloaded too (issue #132); a chapter jump already loaded the right title's */
        l->dur_pick = !((f >> 28) & 1u);
        return;
    }
    lk_go(r, GO_FINAL2);                       /* the title, linearly (the palette is kept) */
}

FW_XMEM static void pc_step(rd_t *r)
{
    switch (r->pc) {
    case PC_HDR: if (rd_fetch(r)) pc_hdr(r); return;
    case PC_CHK: pc_chk(r); return;
    default: wk_step(r); return;               /* PC_WALK, PC_CELLS */
    }
}
