/* rd_vtsi.h -- phase 3 job 4: the title chain (docs/firmware_model.md §4g).
 *
 * JOB_VTSI: the pump has read the title VTS's VTSI_MAT (through the IFO header gate, so
 * eff_ifo_lba already names the IFO or its .BUP). From there to the PGC header:
 *   the stream-attribute sweep, one title's chapter table (VTS_PTT_SRPT -> ptt_mem), the
 *   jump's part resolve ({pgcn, pgn} of VTS_PTT_SRPT[ttn][part]), VTS_PGCIT, then the
 *   lookup (rd_look.h) in the same job.
 * This is dvd_iso_reader.sv's S_ATTR_*, S_PTTLD_*, S_PTT_* and S_PGC_MAT, decision for
 * decision, with its reads in its order, the repeated ones included.
 *
 * ★ Auto's chapter-table reload (issue #132) is vt_reload(): the lookup calls it once its
 * scan has picked a PGC another title owns, and the table's end comes back to the take.
 */

/* inputs */
#define R_JPTT    0x05u   /* {jhint_l[31], jttn_l[22:16], jptt_l[10:0]} */
/* writes (labels 0x460 + k) */
#define W_VATR    0x60u   /* title_ar_wide */
#define W_NTRK    0x61u   /* {subpicture[8], count[5:0]} */
#define W_AATTR   0x62u   /* {field[13:12]: 0 format, 1 language hi, 2 lo; idx[10:8]; byte} */
#define W_SLANG   0x63u   /* {idx[20:16], language[15:0]}: s_lang_we */
#define W_TTN     0x64u   /* {ptt_res_tt[8], cur_ttn[6:0]}, and nr_ptt <= 0 */
#define W_NRPTT   0x65u
#define W_PTTRES  0x66u   /* the part resolve is consumed: want_ttn <= 0, jptt_l <= 0 */
#define W_JPGN    0x67u

#define PTT_CAP   1024u   /* the reader's ptt_mem; a VTS's PTTs of one title (spec: 999) */
#define PTR_MAX   1048575u   /* a sector pointer beyond 2 GB is malformed */

/* nr_of_vts_audio_streams@515 + vts_audio_attr[8]@516 (8 B), nr_of_vts_subp_streams@597 +
 * vts_subp_attr[32]@598 (6 B); VTS_V_ATTR@512's display_aspect_ratio (both bits = 16:9).
 * The counts are what the authoring tool claims (140 of 1,431 library discs say 32
 * subpicture streams while their PGCs declare far fewer), clamped to 1..the spec's 8/32:
 * a track switch needs one target. */
FW_XMEM static void vt_attr(void)
{
    uint32_t n, i, w, o;
    RD_W(W_VATR) = (RD_PBU(512) & 0x0Cu) == 0x0Cu;
    n = RD_PBU(515) & 0xFFu;
    RD_W(W_NTRK) = n == 0 ? 1u : n > 8u ? 8u : n;
    for (i = 0, o = 516u; i < 8u; i++, o += 8u) {
        w = RD_PBU(o);
        RD_W(W_AATTR) = i << 8 | ((w & 0xFFu) >> 5);
        RD_W(W_AATTR) = 0x1000u | i << 8 | ((w >> 16) & 0xFFu);
        RD_W(W_AATTR) = 0x2000u | i << 8 | w >> 24;
    }
    n = RD_PBU(597) & 0xFFu;
    RD_W(W_NTRK) = 0x100u | (n == 0 ? 1u : n > 32u ? 32u : n);
    for (i = 0, o = 600u; i < 32u; i++, o += 6u)          /* the language, bytes 2..3 */
        RD_W(W_SLANG) = i << 16 | pb_be16(o);
}

/* S_PTTLD_MAT: load title ttn's chapter table; ptr = VTSI_MAT.vts_ptt_srpt */
FW_XMEM static void vt_table(rd_t *r, uint32_t ttn, uint32_t ptr)
{
    vtsi_t *v = &r->v;
    v->ttn = ttn;
    v->res = ((RD_R(R_LKF) >> 8) & 0x7Fu) != 0;
    v->hit = 0;
    RD_W(W_TTN) = v->res << 8 | ttn;
    if (ptr == 0 || ptr > PTR_MAX) { v->ph = VT_DONE; return; }      /* no table */
    v->lba = RD_R(R_IFO) + ptr;
    RD_READ = v->lba;
    v->ph = VT_HDR;
}

FW_XMEM static void vt_reload(rd_t *r, uint32_t ttn)
{
    r->v.ttn = ttn; r->v.reld = 1;
    RD_READ = RD_R(R_IFO);
    r->v.ph = VT_ATTR; r->vt = 1;
}

/* S_PTTLD_OFF: ttu_offset[ttn-1] and its successor (or last_byte + 1): the title's span */
FW_XMEM static void vt_off(rd_t *r)
{
    vtsi_t *v = &r->v;
    walk_t *k = &r->k;
    uint32_t o = 4u * v->ttn + 4u, ttu0 = pb_be32(o), n;
    uint32_t ttu1 = v->ttn < v->nr ? pb_be32(o + 4u) : v->last + 1u;
    n = ttu1 > ttu0 ? (ttu1 - ttu0) >> 2 : 0u;
    v->ph = VT_DONE;
    if (n == 0 || ttu0 > 2097151u) { RD_W(W_NRPTT) = 0; return; }
    if (n > PTT_CAP) n = PTT_CAP;
    RD_W(W_NRPTT) = n;
    k->pbs = RD_PBSEC;                                    /* job 2's PTT walk */
    k->ph = WK_PTT; k->i = 0; k->i8 = 0; k->left = n * 4u;
    k->want = RD_R(R_WANT) & 0xFFFFu;
    k->sec = v->lba + (ttu0 >> 11);
    k->off = ttu0 & 0x7FFu;
    v->ph = VT_WALK;
}

/* the table is in (or there is none): back to the lookup's take, or on with the mount */
FW_XMEM static void vt_done(rd_t *r)
{
    vtsi_t *v = &r->v;
    if (v->reld) {
        /* A table that does not name the winner is not its chapter table: 0 publishes
         * "no table", so the HUD total and the notches use the PGC's own programs */
        if (!v->hit) RD_W(W_NRPTT) = 0;
        v->reld = 0; r->vt = 0;
        r->l.scan = 0; r->l.scan_title = 0;               /* re-take srp_i as it stands */
        r->l.ph = LK_SRP_RD;
        return;
    }
    RD_READ = RD_R(R_IFO);
    v->ph = v->res ? VT_RES : VT_MAT;
}

/* a bad pointer on the way to the part: the title-entry scan (want_ttn is kept for it) */
static inline __attribute__((always_inline)) void vt_noptt(rd_t *r)
{
    RD_READ = RD_R(R_IFO);
    r->v.ph = VT_MAT;
}

/* S_PTT_PGC: ptt[part-1] = {pgcn u16 @0, pgn u16 @2} is shadowed */
FW_XMEM static void vt_part(rd_t *r)
{
    uint32_t pgcn = sh_be16(r, 0), pgn = sh_be16(r, 2);
    RD_W(W_PTTRES) = 0;
    /* ★ A restore's TTN HINT (jhint_l) only names the title, for cur_ttn and the chapter
     * table. The jump already carries the exact PGCN and start cell; taking the part's
     * {pgcn, pgn} restarted Mad Dog's hideout shootout from its first frame on every load
     * (2026-10-31, iso_reader_restore_tb). */
    if (!(RD_R(R_JPTT) >> 31)) {
        RD_W(W_WANT) = pgcn != 0 ? pgcn : 1u;             /* garbage -> PGCN 1 */
        /* the pgn is authoritative even when 1: a chapter can start a later PGC */
        if (pgcn != 0 && pgn >= 1u && pgn <= 255u) RD_W(W_JPGN) = pgn;
    }
    RD_READ = RD_R(R_IFO);
    r->v.ph = VT_MAT;
}

FW_XMEM static void vt_step(rd_t *r)
{
    vtsi_t *v = &r->v;
    uint32_t p, e;
    for (;;) {
        switch (v->ph) {
        case VT_ATTR:                                     /* VTSI_MAT is resident */
            if (!v->reld) {
                vt_attr();
                e = (RD_R(R_LKF) >> 8) & 0x7Fu;           /* want_ttn; Auto: title 1 */
                v->ttn = e != 0 ? e : 1u;
            }
            vt_table(r, v->ttn, pb_be32(200));
            break;
        case VT_HDR:                                      /* nr_of_srpts@0, last_byte@4 */
            v->nr = pb_be16(0); v->last = pb_be32(4);
            if (v->nr == 0 || v->ttn > v->nr) { v->ph = VT_DONE; break; }
            RD_READ = v->lba;                             /* the RTL's second read of it */
            v->ph = VT_OFF;
            break;
        case VT_OFF: vt_off(r); break;
        case VT_WALK: wk_step(r); return;                 /* its last byte sets VT_DONE */
        case VT_DONE: vt_done(r); if (!r->vt) return; break;
        case VT_RES:                                      /* S_PTT_MAT */
            p = pb_be32(200);
            if (p == 0 || p > PTR_MAX) { vt_noptt(r); break; }
            v->lba = RD_R(R_IFO) + p;
            RD_READ = v->lba;
            v->ph = VT_ROFF;
            break;
        case VT_ROFF:                                     /* S_PTT_OFF: ttu + 4*(part-1) */
            p = pb_be32(4u * ((RD_R(R_LKF) >> 8) & 0x7Fu) + 4u);
            if (p == 0 || p > 2097151u) { vt_noptt(r); break; }
            e = RD_R(R_JPTT) & 0x7FFu;
            if (e > 1u) p = (p + 4u * (e - 1u)) & 0x1FFFFFu;
            RD_READ = v->lba + (p >> 11);
            r->fb = p & 0x7FFu;
            v->ph = VT_RPGC;
            break;
        case VT_RPGC:
            if (!rd_fetch(r)) return;
            vt_part(r);
            break;
        case VT_MAT:                                      /* S_PGC_MAT: vts_pgcit@204 */
            p = pb_be32(204);
            if (p == 0 || p > PTR_MAX) { lk_go(r, GO_FINAL2); return; }
            lk_init(r);                                   /* after the resolve's writes */
            r->l.pit_off = 0; r->l.pit_sec = RD_R(R_IFO) + p;
            RD_W(W_PITSEC) = r->l.pit_sec;
            RD_W(W_PITOFF) = 0;
            RD_READ = r->l.pit_sec;
            v->ph = VT_PIT;
            break;
        case VT_PIT:                                      /* nr_of_pgci_srp@0 */
            r->vt = 0;
            lk_pgcit(r, pb_be16(0));
            return;
        }
        if (RD_JOB & JOB_BUSY) return;                    /* a READ went out */
        if (FW_CYCLES - r->t0 > RD_SLICE) return;
    }
}
