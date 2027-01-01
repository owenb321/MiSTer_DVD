/* hud.h -- the status line and the popup row's decisions (docs/firmware_model.md 7d), ported
 * from dvd/transport_hud.sv, which stays as the bench oracle (bench/dvd/run_fw_hud.sh).
 * Included by ov.h, whose turns it shares; dvd/ov_draw.sv draws the two text rows.
 *
 * The rules are transport_hud's:
 *   status line  up in diagnostic mode; else never over a menu, and
 *                - paused: the pause's own latch alone (up if Play/Pause paused the disc, down
 *                  if Frame Step did; Display toggles it);
 *                - playing: Display's persistent toggle, a scrub or trick play, or 2.5 s after
 *                  a transport event. The press that turns the toggle off hides the line now.
 *   popup        one slot, 2.5 s. The last event wins; the warnings are levels that retake it,
 *                in root-cause order, and may push out only each other. A menu hides all but
 *                the warnings and LINK FAIL.
 *   Audio / Subtitle  a press changes the track only while its OWN popup is on screen
 *                (PULSE_AUD_STEP, PULSE_SUB_STEP); it always shows it.
 *
 * Differences: everything is a few passes late (ov.h), and of two popup events inside one turn
 * (~1.5 ms) the one transport_hud ranked first wins, whatever their order.
 */
#ifndef HUD_H
#define HUD_H

#define OV_F_POP     0x04u          /* ov_draw's flags word, beside OV_F_* */
#define OV_F_STAT    0x08u
#define G_PLAY       42u            /* tools/hud_font.py's order: 0-9 : / . - space x A-Z ... */
#define G_PAUSE      43u
#define G_REV        44u
#define G_SPACE      14u
#define G_NONE       63u            /* draws nothing, not even the backing */
#define G_ACC        0x40u          /* amber */

/* popup types: transport_hud's pop_type */
#define PT_AUD   0u
#define PT_SUB   1u
#define PT_ANG   2u
#define PT_CHAP  3u
#define PT_VTS   7u
#define PT_SEEK  8u
#define PT_LINK  9u
#define PT_ASP   11u
#define PT_AB    12u
#define PT_TTL   14u
#define PT_PROT  15u
#define PT_NUM   16u           /* a VCD menu's number (pbc.h) */

#define FW_XSTR  static const __attribute__((section(".xtext.str")))
/* the labels, by type. AUDIO/SUB/ANGLE/CH/TITLE: n/N follows at column 6 */
FW_XSTR char hud_lbl[17][18] = {
    "AUDIO", "SUB  ", "ANGLE", "CH   ", "CSS ENCRYPTED", "UNSUPPORTED IMAGE",
    "AUDIO UNSUPPORTED", "TITLE VTS ", "SEEK BACK ", "LINK FAIL ", "STOP",
    "ASPECT ", "A-B  ", "DRIVE BUSY", "TITLE", "PROTECTED ", "SELECT " };
FW_XSTR char hud_asp[8][10] = {
    "AUTO", "4:3", "16:9", "16:9", "AUTO", "FIT", "LETTERBOX", "CROP" };
FW_XSTR char hud_ch[3][7] = { "STEREO", "LEFT", "RIGHT" };
FW_XSTR char hud_ab[4][6] = { "OFF", "A SET", "ON", "OFF" };
/* the popup events in EVENTS order (EV_LINK first): transport_hud's ranking */
FW_XSTR uint8_t hud_evt[11] = { PT_LINK, PT_AUD, PT_SUB, PT_ANG, PT_CHAP, PT_PROT, PT_TTL,
                                PT_VTS, PT_SEEK, PT_ASP, PT_AB };
/* the levels in IN_HUD_LV order: the type each raises, and the types it may push out */
FW_XSTR uint8_t  hud_lvt[6] = { 10, 13, 15, 4, 5, 6 };
FW_XSTR uint16_t hud_lvm[6] = { 1u << 10 | 0x70u, 1u << 13 | 0x70u, 1u << 15, 0x60u, 0x40u, 0u };
#define PT_MENU_OK   (1u << 4 | 1u << 5 | 1u << 6 | 1u << PT_LINK | 1u << 13 | 1u << PT_NUM)

/* player.c: the clock (lv: IN_HUD_LV) and the title's length, h:mm:ss in packed BCD; the icon:
 * 0 = the pause / play one, else the arrows, 2..5, | 8 for reverse */
static uint32_t hud_clock(uint32_t lv);
static uint32_t hud_total(void);
static uint32_t hud_arrows(void);
/* player.c: the SEEK popup's {min [6:0], tens of seconds [10:8], forward [12]}; A-B's state */
static uint32_t hud_seek(void);
static uint32_t hud_abst(void);

FW_XOV static void hud_text(uint8_t *b, const char *s, uint32_t acc)
{
    for (uint32_t c; (c = (uint8_t)*s) != 0; s++)
        *b++ = (uint8_t)(c >= 'A' ? (c - 'A' + 16u) | acc : c >= '0' ? c - '0'
                         : c == ' ' ? G_SPACE : c == '-' ? 13u : 11u);
}
/* two digits, the leading zero as `lead`. Past 99 the ones go wrong as bin2bcd99's did: only
 * the diagnostic's PGC number can (its readers know that picture) */
FW_XOV static void hud_two(uint8_t *b, uint32_t v, uint32_t lead)
{
    uint32_t t = 0;
    while (v >= 10u && t < 9u) { v -= 10u; t++; }
    b[0] = (uint8_t)(t ? t : lead);
    b[1] = (uint8_t)(v > 9u ? 9u : v);                         /* 100 and up shows 99 */
}
FW_XOV static void hud_time(uint8_t *b, uint32_t bcd)
{
    for (uint32_t i = 0, sh = 24; i < 7; i++) {
        if (i == 1 || i == 4) { b[i] = 10u; continue; }       /* ':' */
        b[i] = (uint8_t)((bcd >> sh) & 15u);
        sh -= 4u;
    }
}

/* the whole row, a word at a time (row is word aligned: ov_t) */
static inline void hud_fill(uint8_t *b, uint32_t g)
{
    typedef uint32_t __attribute__((may_alias)) w_t;
    for (w_t *w = (w_t *)(void *)b, *e = w + 8; w < e; w++) *w = g * 0x01010101u;
}

/* a VCD of one film counts its chapters, not the one track (rd_vcd.h) */
FW_XOV static uint32_t hud_film(uint32_t *n, uint32_t *nn)
{
    uint32_t past;
    if (vcd_on != 2u || vc.ntrk != 1u || vc.nent < 2u) return 0;
    *n = pb_entry(&past) + 1u; *nn = vc.nent;
    return 1;
}
/* the status row, in four turns: the icon 0-4; the clock 6-12; '/' and CH n/N 22-29; the
 * title's length 14-20 (each time is ~800 cycles, digits included). Only hud_emit puts it on screen. */
FW_XOV static void hud_stat(ov_t *o)
{
    uint8_t *b = o->row;
    uint32_t a = hud_arrows(), n = a & 7u;
    hud_fill(b, G_SPACE);
    if (a) for (uint32_t i = 0; i < n; i++) b[i] = G_ACC | (a & 8u ? G_REV : G_PLAY);
    else b[0] = o->g & OVG_PAUSE ? G_PAUSE : G_PLAY;
}
FW_XOV static void hud_stat1(ov_t *o) { hud_time(o->row + 6, hud_clock(FW_IN(IN_HUD_LV))); }
FW_XOV static void hud_stat2(ov_t *o)
{
    uint8_t *b = o->row + 13;
    uint32_t lv = FW_IN(IN_HUD_LV), num = FW_IN(IN_HUD_NUM);
    uint32_t n = num & 0xffu, nn = (num >> 8) & 0xffu;
    b[17] = b[18] = G_NONE;
    b[0] = 11u;
    if (!(o->g & OVG_DBG)) {
        if (!n || !nn) return;
        if (hud_film(&n, &nn)) lv = 0;
    } else lv = 0;
    hud_text(b + 9, lv & HLV_TT ? "TT" : lv & HLV_TR ? "TR" : "CH", 0);
    hud_two(b + 12, n, G_SPACE);
    b[14] = 11u;
    hud_two(b + 15, nn, G_SPACE);
}
FW_XOV static void hud_stat3(ov_t *o) { hud_time(o->row + 14, hud_total()); }

/* the popup row, from live values: one that settles after its event heals in a round. Two turns
 * again, the label and then its values, both for the type the first one took (o->pr). */
FW_XOV static void hud_popup(ov_t *o)
{
    uint8_t *b = o->row;
    uint32_t t = o->pr = o->pt;
    hud_fill(b, G_NONE);
    hud_text(b, hud_lbl[t], t == PT_SEEK || t == PT_ASP || t == PT_AB ? 0u : G_ACC);
}
FW_XOV FW_LINE static void hud_popup2(ov_t *o)
{
    uint8_t *b = o->row;
    uint32_t t = o->pr, lv = FW_IN(IN_HUD_LV), num = FW_IN(IN_HUD_NUM), w;
    if (t == PT_SEEK) {
        w = hud_seek();
        if (w & 0x1000u) hud_text(b + 5, "FWD ", 0);
        hud_two(b + 10, w & 0x7fu, G_NONE);
        if (b[10] == G_NONE) b[10] = b[11], b += 11; else b += 12;          /* 1:30, 12:30 */
        b[0] = 10u; b[1] = (uint8_t)((w >> 8) & 7u); b[2] = 0;
        return;
    }
    if (t == PT_ASP) {
        if (lv & HLV_ASP_AN) hud_text(b, "ANALOG", 0);
        hud_text(b + 7, hud_asp[(lv >> HLV_ASP_SH) & 7u], 0);
        return;
    }
    if (t == PT_AB) { hud_text(b + 5, hud_ab[hud_abst() & 3u], 0); return; }
    if (t == PT_VTS)  { hud_two(b + 10, (num >> 16) & 0xffu, 0); return; }
    if (t == PT_PROT) { hud_two(b + 10, (lv >> HLV_PROT_SH) & 0x7fu, 0); return; }
    if (t == PT_LINK) {
        w = FW_IN(IN_HUD_TOT) & 0xffu;
        hud_two(b + 10, w > 99u ? 99u : w, G_SPACE);
        return;
    }
    if (t == PT_NUM) {
        hud_two(b + 7, pb.shown, G_SPACE);
        if (pb.dig) b[9] = 13u;                                /* '-': a second digit may come */
        return;
    }
    if (t > PT_CHAP && t != PT_TTL) return;                    /* a warning: the label is all */
    uint32_t n = num & 0xffu, nn = (num >> 8) & 0xffu, lang = 0;
    b[5] = G_SPACE;
    if (t == PT_AUD) {
        w = FW_IN(IN_HUD_AUD);
        n = ((w >> 16) & 7u) + 1u; nn = (w >> 19) & 15u; lang = w;
        if (vcd_on) {
            uint32_t a; n = pb.aud; a = n >= 3u; hud_text(b + 12, hud_ch[a ? n - 3u : n], 0);
            n = a + 1u; nn = pb_naud(); lang = 0;
        }
    } else if (t == PT_SUB) {
        if (vcd_on) {
            pb_nsub(&n, &nn);
            if (!n) { hud_text(b + 6, "OFF", 0); return; }
        } else if (!(lv & HLV_SUB)) { hud_text(b + 6, "OFF", 0); return; }
        else { w = FW_IN(IN_HUD_SUB); n = ((w >> 16) & 31u) + 1u; nn = (w >> 21) & 63u; lang = w; }
    } else if (t == PT_ANG) {
        w = FW_IN(IN_HUD_AUD);
        n = (w >> 23) & 15u; nn = (w >> 27) & 15u;
    } else if (t == PT_CHAP && !(o->g & OVG_DBG) && !hud_film(&n, &nn) && (lv & (HLV_TT | HLV_TR)))
        hud_text(b, lv & HLV_TT ? "TT" : "TR", G_ACC);
    hud_two(b + 6, n, G_SPACE);
    b[8] = 11u;
    hud_two(b + 9, nn, G_SPACE);
    for (uint32_t i = 0; i < 2; i++) {                         /* ISO-639, two letters */
        uint32_t ch = ((lang >> (8u - 8u * i)) & 0xdfu) - 'A';
        if (ch < 26u) { b[12u + i] = (uint8_t)(16u + ch); if (!i) b[11] = G_SPACE; }
    }
}

/* the row just formatted, all of it in one turn: a string is never seen half changed */
FW_XOV static void hud_emit(ov_t *o, uint32_t row)
{
    volatile uint32_t *d = &FW_OV(row ? 32u : 0u);
    for (uint32_t i = 0; i < 32; i++) d[i] = o->row[i];
    o->fresh |= (uint8_t)(row ? OV_FR_POP : OV_FR_STAT);
}

/* the popup slot. EVENTS bits EV_LINK.. are this turn's; EV_MOUNT's twin was taken by ov_ctl */
FW_XOV static void hud_slot(ov_t *o)
{
    uint32_t now = FW_CYCLES;
    uint32_t ev = FW_EVENTS & EV_POPS, menu = o->g & OVG_MENU, lv = FW_IN(IN_HUD_LV), pul = 0;
    if (ev) FW_EVENTS = ev;
    if (o->pt_on && now - o->pt_t0 >= OV_POP) o->pt_on = 0;
    if (o->pt_on && !menu) {                                   /* show first, then change */
        if ((ev & EV_AUD) && o->pt == PT_AUD) { if (vcd_on) pb_audio(); else pul |= PULSE_AUD_STEP; }
        if ((ev & EV_SUB) && o->pt == PT_SUB) { if (vcd_on) pb_subt(); else pul |= PULSE_SUB_STEP; }
        if (pul) FW_PULSE = pul;
    }
    if (o->pt_on && o->pt == PT_PROT) ev &= ~EV_TTL;           /* it stays readable */
    uint32_t arm = 0, i;
    if (ev) {
        for (i = 0; !(ev & (EV_LINK << i)); i++) ;
        o->pt = hud_evt[i]; arm = 1;
    } else if (o->ld) o->pt_on = 0;
    else for (i = 0; i < 6; i++)
        if ((lv >> i & 1u) && (!o->pt_on || (hud_lvm[i] >> o->pt & 1u))) {
            o->pt = hud_lvt[i]; arm = 1; break;
        }
    if (vcd_on > 1u && pb.pop != pb.popped) { pb.popped = pb.pop; o->pt = PT_NUM; arm = 1; }
    if (arm) { o->pt_on = 1; o->pt_t0 = now; }
    o->ld = 0;
    o->pvis = o->pt_on && (!menu || (PT_MENU_OK >> o->pt & 1u));
}

/* the status line's visibility, in ov_ctl's turn (ev: its events; g: IN_OV_GEO) */
FW_XOV static void hud_vis(ov_t *o, uint32_t ev, uint32_t g, uint32_t ba, uint32_t now)
{
    uint32_t disp = ev & EV_DISP, was = o->persist;
    if (vcd_on > 1u && pb.ap) g &= ~OVG_PAUSE;                 /* the disc's own pause is no news */
    if (!(g & OVG_PAUSE)) o->pshow = 0;
    else if (!o->paused) o->pshow = (g & OVG_SEED) != 0;
    else if (disp) o->pshow ^= 1u;
    o->paused = (g & OVG_PAUSE) != 0;
    if (o->paused) disp = 0;                   /* a paused press is the pause's alone */
    if (disp) o->persist ^= 1u;
    if (ev & EV_LOAD) { o->persist = 0; o->ld = 1; }
    if (ev & EV_PERSIST) o->persist = 1;
    if (disp && was) o->show = 0;
    else if (disp || (ev & EV_SHOW)) { o->show = 1; o->show_t0 = now; }
    else if ((ev & EV_LOAD) || now - o->show_t0 >= OV_POP) o->show = 0;
    o->svis = (g & OVG_DBG) ? 1
            : !(g & OVG_MENU) && (o->paused ? o->pshow
                                  : (o->persist || o->show || ba || (g & OVG_TRICK)));
}
#endif
