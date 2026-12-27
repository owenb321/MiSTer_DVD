/* rd_sel.h -- phase 3 job 8: the title sets, the pick and the IFO header gate
 * (docs/firmware_model.md §4k).
 *
 * The mount walk fills xd_row[] and s->bc[] (rd_mount.h); everything else asks this file which IFO to
 * open. This is dvd_iso_reader.sv's S_FINALIZE, S_SELECT, S_PGC_BEGIN and the hdr_* gate in
 * S_SECREAD, decision for decision, plus the entry of each jump_go domain.
 *
 * ★ The gate (docs/dvd_nav.md "IFO header gate and .BUP fallback"): the Main zero-fills a
 * sector it cannot read, and no error reaches the fabric, so an IFO whose sector 0 lacks its
 * magic is read from its .BUP instead. The .BUP becomes the IFO's LBA only once it has passed
 * the same check, and then for every later read (tables, TMAP, chapter reloads, the UT walk).
 * Both bad, or no .BUP: parse the IFO exactly as a player without the gate would. It is
 * libdvdnav's ifoOpenVMGI/ifoOpenVTSI rule. Damage BEHIND a good header is not retried here.
 */

/* input */
#define R_JVTS    0x06u   /* {title_sel[22:16], jvts_l[7:0]} */
/* writes */
#define W_MENU_LBA 0x02u  /* menu_base_blk */
#define W_MENU_BLK 0x03u  /* menu_blocks (0: no menu VOB, a PGC there is commands only) */
#define W_TITLE   0x10u   /* {play_vtsn[23:16], eff_cnt[3:0]} */
#define W_NAV     0x15u   /* {vmgm_title_ok[2], vmgm_probed[1], nav_ready[0]} */
#define W_BUPF    0x16u   /* sets: [0] ifo_bup_vmg, [1] ifo_bup_vts, [2] ifo_nogood */
#define NAV_READY  1u
#define NAV_PROBED 2u
#define BUPF_VMG   1u
#define BUPF_VTS   2u
#define BUPF_BAD   4u

FW_XMEM static void sl_init(sel_t *s)
{
    for (uint32_t i = 0; i < NVTS; i++) s->bc[i] = 0;
    s->vmgi = 0; s->vmgi_bup = 0; s->vmgm = 0; s->vmgm_blk = 0;
    s->ifo = 0; s->bup = 0; s->cur_bc = 0; s->best_vts = 0; s->picked = 0; s->probe = 0;
}

/* The Title probe ends here on every path, found or not: nav_ready's rise boots the VM.
 * The verdict goes out one write ahead, as the RTL's did. */
FW_XMEM static void sl_probed(rd_t *r, uint32_t title)
{
    r->s.probe = 0;
    if (title) RD_W(W_NAV) = NAV_TITLE;
    RD_W(W_NAV) = title | NAV_PROBED | NAV_READY;
    lk_go(r, GO_DONE);
}

/* read the IFO's sector 0 through the gate; jp_step's JP_GATE.. go on from there */
FW_XMEM static void sl_open(rd_t *r, uint32_t kind)
{
    sel_t *s = &r->s;
    s->kind = (uint8_t)kind;
    RD_READ = kind == IFO_VMG ? s->vmgi : kind == IFO_TT ? s->ifo : s->jifo;
    r->jp = 1 + JP_GATE;
}

/* "DVDVIDEO-VMG" / "DVDVIDEO-VTS" at the head of the resident sector */
FW_XMEM static int sl_magic(uint32_t kind)
{
    return RD_PBU(0) == C4('D','V','D','V') && RD_PBU(4) == C4('I','D','E','O') &&
           RD_PBU(8) == (kind == IFO_VMG ? C4('-','V','M','G') : C4('-','V','T','S'));
}

/* sector 0 is resident and settled: on to what the job wanted it for */
FW_XMEM static void sl_opened(rd_t *r)
{
    if (r->s.kind != IFO_TT) { r->jp = 1 + JP_HOP; return; }
    r->jp = 0; r->vt = 1; r->v.ph = VT_ATTR; r->v.reld = 0;
}

FW_XMEM static void sl_gate(rd_t *r)
{
    sel_t *s = &r->s;
    uint32_t *own = s->kind == IFO_VMG ? &s->vmgi : s->kind == IFO_TT ? &s->ifo : &s->jifo;
    uint32_t bup = s->kind == IFO_VMG ? s->vmgi_bup : s->kind == IFO_TT ? s->bup : s->jbup;
    int ok = sl_magic(s->kind);
    if (r->jp == 1 + JP_GATE) {
        if (!ok && bup != 0 && bup != *own) { RD_READ = bup; r->jp = 1 + JP_BUP; return; }
        if (!ok) RD_W(W_BUPF) = BUPF_BAD;              /* no .BUP to try */
    } else {                                           /* JP_BUP */
        if (!ok) {                                     /* no better: the IFO as it is */
            RD_W(W_BUPF) = BUPF_BAD;
            RD_READ = *own;
            r->jp = 1 + JP_RAW;
            return;
        }
        *own = bup;
        RD_W(W_BUPF) = s->kind == IFO_VMG ? BUPF_VMG : BUPF_VTS;
    }
    sl_opened(r);
}

/* S_PGC_BEGIN: play the current selection; vts names it. Its VOBs go to the pump, which holds
 * one set's (ext_mem[0..14]); nothing streams while a job is open, so none is replaced in use. */
FW_XMEM static void sl_begin(rd_t *r, uint32_t vts)
{
    const xt_ext_t *e = &xd_ext[r->s.cur_bc >> 4];
    uint32_t n = r->s.cur_bc & 15u;
    for (uint32_t i = 0; i < n; i++) {
        RD_W(W_EXT_HI) = e[i].lba;
        RD_W(W_EXT_LO) = e[i].blocks;
        RD_W(W_EXT_ADDR) = i;
    }
    RD_W(W_TITLE) = vts << 16 | n;
    if (r->s.ifo == 0) lk_go(r, GO_FINAL2);            /* no VTSI -> linear */
    else sl_open(r, IFO_TT);
}

/* S_SELECT for a title: a set that is not on the disc leaves the selection as it was (the
 * largest, until a pick has succeeded) */
FW_XMEM static void sl_title(rd_t *r, uint32_t vts)
{
    sel_t *s = &r->s;
    if (vts < NVTS && s->bc[vts] != 0) {
        s->cur_bc = s->bc[vts]; s->ifo = xd_row[vts].ifo; s->bup = xd_row[vts].bup;
        s->picked = 1;
    }
    sl_begin(r, s->picked ? vts : s->best_vts);
}

/* S_FINALIZE: the mount walk is over. With Disc Menus on, the VM boots the disc; before
 * nav_ready lets it, one probe asks the VMGM whether it has a Title entry (audit 10b: 5.8 %
 * of the library has none, and there the Title key must do nothing). Otherwise play the
 * title set the OSD names, or the largest. */
FW_XMEM static void sl_mounted(rd_t *r)
{
    sel_t *s = &r->s;
    uint32_t vm = (RD_R(R_LKF) >> 30) & 1u, sel = (RD_R(R_JVTS) >> 16) & 0x7Fu;
    r->job = JOB_JUMP;                                 /* the chain from here (rd_pass) */
    if (vm && s->vmgi != 0) { s->probe = 1; sl_open(r, IFO_VMG); return; }
    RD_W(W_NAV) = NAV_READY;
    if (vm) lk_go(r, GO_DONE);
    else if (sel != 0) sl_title(r, sel);
    else sl_begin(r, s->best_vts);
}

/* the menu VOB of the VMGM (a disc may have none and still use VMGM PGCs as command-only
 * dispatchers: Matrix's special-feature routing) */
FW_XMEM static void sl_vmgm(rd_t *r)
{
    RD_W(W_MENU_LBA) = r->s.vmgm;
    RD_W(W_MENU_BLK) = r->s.vmgm_blk;
}

/* a jump: which IFO does its domain go through? */
FW_XMEM static void sl_jump(rd_t *r)
{
    sel_t *s = &r->s;
    uint32_t dom = RD_R(R_MISC) >> 30, vts = RD_R(R_JVTS) & 0xFFu;
    if (dom == DOM_VTSM) {
        /* the menu VOB is optional here too; the VTSI is not */
        if (vts >= NVTS || s->bc[vts] == 0 || xd_row[vts].ifo == 0) { lk_go(r, GO_DONE_ERR); return; }
        s->jifo = xd_row[vts].ifo; s->jbup = xd_row[vts].bup;
        RD_W(W_MENU_LBA) = xd_row[vts].mnu;
        RD_W(W_MENU_BLK) = xd_row[vts].mblk;
        sl_open(r, IFO_MNU);
        return;
    }
    if (dom == DOM_TT && !(JTTN() != 0 && vts == 0)) { sl_title(r, vts); return; }
    if (s->vmgi == 0) { lk_go(r, GO_DONE_ERR); return; }   /* First Play, VMGM, JumpTT */
    if (dom == DOM_VMGM) sl_vmgm(r);
    sl_open(r, IFO_VMG);
}
