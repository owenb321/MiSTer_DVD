/* rd_look.h -- phase 3 job 3: the PGC lookup (docs/firmware_model.md §4f).
 *
 * Every PGC the reader plays is found here: a PGCIT (a title's VTS_PGCIT, or a menu
 * language unit's), then an SRP taken by number or scanned for an entry, then the PGC
 * header sector, where the PGC chain takes over in the same job (rd_pgc.h, pc_take). Menu jumps reach the PGCIT through the
 * PGCI_UT and its language units. Auto's longest-PGC scan and the chapter-table reload
 * run inside the same loop. This is dvd_iso_reader.sv's S_UT_HDR, S_LU_EVAL,
 * S_PGCIT_HDR, S_SRP_FETCH/S_SRP_EVAL and S_PGC_HDR's dur_scan arm, decision for
 * decision; the reads are the RTL's reads, in its order.
 *
 * Entered three ways:
 *   JOB_JUMP   a jump's hop read the PGCI_UT (rd_jump.h): LK_UT
 *   (either)   the title chain found VTS_PGCIT and calls lk_pgcit() (rd_vtsi.h)
 *   JOB_SRP    take want_pgcn from the PGCIT of the last lookup (the next_pgcn advance,
 *              S_VM_WAIT's POST fall-through)
 * and a fourth time by the PGC chain, for a PGC it cannot play (rd_pgc.h, pc_chk).
 *
 * ★ l->pit_sec, l->pit_off and l->nr are the ACTIVE PGCIT and PERSIST from job to job (they
 * were reader registers until job 6): a PGC-to-PGC move needs no IFO walk. Nothing but a
 * new PGCIT may write them.
 *
 * ★ The rationale for each decision (Auto plays the longest PGC; the reload of the
 * winner's chapter table, issue #132; the libdvdnav LU rule; the probe's no-fallback
 * verdict, audit 10b) is in the RTL's history and docs/dvd_nav.md / docs/dvd_vm.md; the
 * comments here say what each branch is, in the RTL's words.
 */

/* job 3's inputs (window reads, 0x2000_2000 + 4k) */
#define R_LKF     0x0Du   /* {vm_mode[30], menu_dom[29], ptt_res_tt[28],
                           *  ttn_pick[26], want_entry[19:16], want_ttn[14:8],
                           *  cur_ttn[6:0]} */
#define R_LANG    0x13u   /* lu_lang_pref */

/* job 3's writes (labels 0x450 + k) */
#define W_CURPGCN 0x50u
#define W_NRSRP   0x54u
#define W_WANT    0x55u
#define W_PICKS0  0x59u   /* ttn_pick <= 0 */

#define GO_DONE      1u
#define GO_DONE_ERR  2u
#define GO_FINAL2    4u

#define DOM_TT       3u
#define DUR_SCAN_MAX 128u   /* PGCs Auto's scan reads (its heuristic, not a spec bound; the
                             * scan stops there, as the RTL's did) */

enum { LK_UT, LK_PIT, LK_SRP_RD, LK_SRP_EV, LK_DUR };

static inline __attribute__((always_inline)) uint32_t sh_be16(const rd_t *r, uint32_t k) {
    return sh8(r, k) << 8 | sh8(r, k + 1u);
}
static inline __attribute__((always_inline)) uint32_t sh_be32(const rd_t *r, uint32_t k) {
    return sh8(r, k) << 24 | sh8(r, k + 1u) << 16 | sh8(r, k + 2u) << 8 | sh8(r, k + 3u);
}
/* a big-endian field straight out of the resident sector (the UT walk: never crosses) */
static inline __attribute__((always_inline)) uint32_t pb_be16(uint32_t i) {
    uint32_t w = RD_PBU(i);
    return (w & 0xFFu) << 8 | ((w >> 8) & 0xFFu);
}
static inline __attribute__((always_inline)) uint32_t pb_be32(uint32_t i) {
    uint32_t w = RD_PBU(i);
    return (w & 0xFFu) << 24 | ((w >> 8) & 0xFFu) << 16 | ((w >> 16) & 0xFFu) << 8 | w >> 24;
}

#define PROBE_ENTRY 2u    /* the VMGM's entry id for the Title menu */
#define NAV_TITLE   4u    /* W_NAV's verdict bit */
FW_XMEM static void sl_probed(rd_t *r, uint32_t title);   /* rd_sel.h */
FW_XMEM static void vt_reload(rd_t *r, uint32_t ttn);   /* rd_vtsi.h */
FW_XMEM static void pc_take(rd_t *r, uint32_t sec, uint32_t off);   /* rd_pgc.h */

FW_XMEM static void lk_init(rd_t *r)
{
    look_t *l = &r->l;
    uint32_t f = RD_R(R_LKF);
    if (r->s.probe) f = (f & 0x7FF0FFFFu) | 1u << 31 | PROBE_ENTRY << 16;
    l->flags   = f;
    l->dom     = RD_R(R_MISC) >> 30;
    l->want    = r->s.probe ? 0u : RD_R(R_WANT) & 0xFFFFu;
    l->srp_i   = (l->want - 1u) & 0xFFFFu;     /* JOB_SRP's: every caller names a PGCN */
    l->scan = 0; l->scan_title = 0; l->dur = 0;
    l->dur_pick = 0;
    l->ttn_pick = (f >> 26) & 1u;
    l->ph = LK_SRP_RD;                         /* JOB_JUMP, JOB_MOUNT: their chain sets it */
}

#define LK_PROBE(l)   ((l)->flags >> 31)
#define LK_VM(l)      (((l)->flags >> 30) & 1u)
#define LK_MENU(l)    (((l)->flags >> 29) & 1u)
#define LK_PTTRES(l)  (((l)->flags >> 28) & 1u)
#define LK_ENTRY(l)   (((l)->flags >> 16) & 15u)
#define LK_TTN(l)     (((l)->flags >> 8) & 0x7Fu)
#define LK_CURTTN(l)  ((l)->flags & 0x7Fu)

static inline __attribute__((always_inline)) void lk_go(rd_t *r, uint32_t code) { RD_GO = code; r->live = 0; }

/* no such menu: an error for a jump, the answer for the probe */
FW_XMEM static void lk_miss(rd_t *r)
{
    if (r->s.probe) sl_probed(r, 0); else lk_go(r, GO_DONE_ERR);
}

/* S_PGCIT_HDR: nr_of_pgci_srp is in; take SRP[want_pgcn-1] or scan for the entry */
FW_XMEM static void lk_pgcit(rd_t *r, uint32_t nr)
{
    look_t *l = &r->l;
    l->nr = nr;
    RD_W(W_NRSRP) = nr;
    if (nr == 0) {
        if (l->dom != DOM_TT || LK_PROBE(l))   /* probe: dom is TT, the PGCIT a menu's */
            lk_miss(r);
        else
            lk_go(r, GO_FINAL2);               /* no PGCs -> linear title */
        return;
    }
    if (l->want != 0) {
        if (l->want <= nr) {
            l->srp_i = l->want - 1u;
            l->scan = 0;
            /* Auto (Disc Menus off) plays the longest PGC, not PGCN 1 */
            if (!LK_VM(l) && l->dom == DOM_TT && !LK_MENU(l) && !LK_PTTRES(l) &&
                l->want == 1u && nr > 1u) {
                l->dur = 1; l->best_secs = 0; l->best_pgcn = 1; l->srp_i = 0;
            }
            l->ph = LK_SRP_RD;
        } else
            lk_go(r, l->dom != DOM_TT ? GO_DONE_ERR : GO_FINAL2);   /* PGCN out of range */
        return;
    }
    l->srp_i = 0;                              /* scan for want_entry / want_ttn */
    l->scan = 1;
    l->scan_title = l->dom == DOM_TT;          /* title PGCITs by title number */
    l->ph = LK_SRP_RD;
}

/* the PGCIT at {sector, offset}: note it (ld_pit), read it, shadow nr_pgci_srp@0 */
FW_XMEM static void lk_pit_at(rd_t *r, uint32_t start)
{
    look_t *l = &r->l;
    l->pit_off = start & 0x7FFu;
    l->pit_sec = l->ut + ((start & 0x1FFFFFu) >> 11);
    RD_READ = l->pit_sec;
    r->fb = l->pit_off;
    l->ph = LK_PIT;
}

/* S_UT_HDR + S_LU_EVAL: the UT sector is resident (fetched at 0, never crosses) */
FW_XMEM static void lk_ut(rd_t *r)
{
    uint32_t nlu = pb_be16(0), lu0 = pb_be32(12), pref, i, st;
    if (nlu == 0 || nlu > 99u || lu0 < 8u || lu0 > 2097151u) {
        lk_miss(r);
        return;
    }
    if (nlu == 1u) { lk_pit_at(r, lu0); return; }
    /* LU_LANG_PREF against each LU's lang_code; LU[0] on no match (libdvdnav) */
    pref = RD_R(R_LANG) & 0xFFFFu;
    for (i = 0; i < nlu; i++) {
        st = pb_be32(12u + 8u * i);
        if (pb_be16(8u + 8u * i) == pref && st >= 8u && st <= 2097151u) {
            lk_pit_at(r, st);
            return;
        }
    }
    lk_pit_at(r, lu0);
}

/* S_SRP_EVAL: the SRP's shadow is ready (entry_id@0, pgc_start_byte BE u32 @4) */
FW_XLK static void lk_srp_eval(rd_t *r)
{
    look_t *l = &r->l;
    uint32_t e = sh8(r, 0), st = sh_be32(r, 4), t = e & 0x7Fu, more, sum;
    more = ((l->srp_i + 1u) & 0xFFFFu) < l->nr && l->srp_i != 0xFFFFu;
    if (LK_PROBE(l)) {
        /* the Title-entry probe: the verdict is the whole answer, no SRP[0] fallback */
        if ((e & 0x80u) && (e & 15u) == LK_ENTRY(l)) { sl_probed(r, NAV_TITLE); return; }
        if (more) { l->srp_i++; l->ph = LK_SRP_RD; return; }
        sl_probed(r, 0);                       /* no Title entry */
        return;
    }
    if (l->scan && !((e & 0x80u) &&
                     (l->scan_title ? t == LK_TTN(l) : (e & 15u) == LK_ENTRY(l)))) {
        if (more) l->srp_i++;
        else { l->scan = 0; l->scan_title = 0; l->srp_i = 0; }   /* no match -> SRP[0] */
        l->ph = LK_SRP_RD;
        return;
    }
    if (st >> 21) {                            /* pgc_start_byte beyond 2 MB: malformed */
        l->dur_pick = 0; l->ttn_pick = 0; RD_W(W_PICKS0) = 0;
        lk_go(r, l->dom != DOM_TT ? GO_DONE_ERR : GO_FINAL2);
        return;
    }
    if ((l->dur_pick && (l->want != 1u || (t != 0 && t != LK_CURTTN(l)))) ||
        (l->ttn_pick && !r->v.hit && t != 0 && t != LK_CURTTN(l))) {
        /* reload the chapter table of the title this PGC belongs to (issue #132), then
         * come back to take it (rd_vtsi.h) */
        l->dur_pick = 0; l->ttn_pick = 0; RD_W(W_PICKS0) = 0;
        vt_reload(r, t != 0 ? t : 1u);
        return;
    }
    /* the take: position the PGC (pgc_start_byte rel. to the PGCIT) and read its header */
    l->dur_pick = 0; l->ttn_pick = 0; RD_W(W_PICKS0) = 0;
    l->scan = 0; l->scan_title = 0;
    RD_W(W_CURPGCN) = (l->srp_i + 1u) & 0xFFFFu;
    sum = (l->pit_off + (st & 0x1FFFFFu)) & 0x1FFFFFu;
    if (l->dur) {                              /* Auto's scan: only the header's shadow */
        RD_READ = l->pit_sec + (sum >> 11);
        r->fb = sum & 0x7FFu;
        l->ph = LK_DUR;
    } else
        pc_take(r, l->pit_sec + (sum >> 11), sum & 0x7FFu);
}

/* S_PGC_HDR's dur_scan arm: this PGC's header is shadowed (nr_of_cells@3, BCD @4..6) */
FW_XLK static void lk_dur(rd_t *r)
{
    look_t *l = &r->l;
    uint32_t cand = bcd_secs(sh8(r, 4), sh8(r, 5), sh8(r, 6));
    uint32_t win = sh8(r, 3) != 0 && cand > l->best_secs;   /* no cells: cannot win */
    uint32_t n1 = (l->srp_i + 1u) & 0xFFFFu;
    if (win) { l->best_secs = cand; l->best_pgcn = n1; }
    if (n1 < l->nr && n1 < DUR_SCAN_MAX) { l->srp_i = n1; l->ph = LK_SRP_RD; return; }
    /* done: re-take the winner (best_pgcn starts at 1: a PGCIT of cell-less PGCs lands
     * where it used to), with its chapter table reloaded by the eval */
    l->dur = 0;
    l->dur_pick = 1;
    l->want = l->best_pgcn;
    l->srp_i = (l->want - 1u) & 0xFFFFu;
    RD_W(W_WANT) = l->want;
    l->ph = LK_SRP_RD;
}

FW_XLK static void lk_step(rd_t *r)
{
    look_t *l = &r->l;
    uint32_t sum;
    for (;;) {
        switch (l->ph) {
        case LK_UT: lk_ut(r); break;
        case LK_PIT:                           /* the PGCIT's sector is in: shadow it */
            if (!rd_fetch(r)) return;
            lk_pgcit(r, sh_be16(r, 0));
            break;
        case LK_SRP_RD:                        /* SRP[srp_i]: 8 B @ PGCIT + 8 + 8i */
            sum = (l->pit_off + 8u + (l->srp_i << 3)) & 0x1FFFFFu;
            RD_READ = l->pit_sec + (sum >> 11);
            r->fb = sum & 0x7FFu;
            l->ph = LK_SRP_EV;
            return;
        case LK_SRP_EV:
            if (!rd_fetch(r)) return;
            lk_srp_eval(r);
            break;
        case LK_DUR:
            if (!rd_fetch(r)) return;
            lk_dur(r);
            break;
        }
        if (!r->live || r->vt || r->pc) return;   /* the end, a table reload, or the take */
        if (RD_JOB & JOB_BUSY) return;         /* a READ went out: resume next pass */
        if (FW_CYCLES - r->t0 > RD_SLICE) return;
    }
}
