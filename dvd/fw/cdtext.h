/* cdtext.h -- an audio CD's names over the status line: track title, artist, album
 * (docs/cdda.md "Names on screen"). Included by ov.h, whose turns it shares; dvd/ov_draw.sv
 * draws the three rows.
 *
 * The Main sends the whole disc's text once (main/support/dvd/dvd_cdinfo.cpp, format
 * tools/cdtext_ref.py) and dvd/toc_store.sv keeps it in the track table's RAM, entries 128
 * up. That RAM has one read port, which a track skip aims, so the text is copied to XDATA
 * once per upload, a few entries a turn; after that the track number (toc.h) alone picks the
 * rows. The port's word also carries the generation toc.h has published for, so each read
 * writes that again; the address needs no putting back, as toc.h aims it before every use.
 *
 *   - the rows are up with the status line, on an audio CD, once the copy is whole;
 *   - a row with nothing to say is left out, and the others sit on the bar;
 *   - a line over 32 characters holds, then moves one character at a time to its end, holds,
 *     and starts again. One offset for all three, so they move together.
 * The functions start on cache lines (FW_LINE): without it they moved the overlays' code against
 * the main loop and took a DVD's worst HUD pass over the budget (run_fw_hud.sh [pass]).
 */
#ifndef CDTEXT_H
#define CDTEXT_H

#define OV_CELLS2    0x80u           /* ov_draw: the three rows' cells */
#define OV_INFROW    0x68u
#define OV_F_TXT     0x40u
#define G_BANK2      0x80u           /* lowercase and punctuation (tools/hud_font.py) */
#define TXT_BASE     128u            /* toc_store: the text's first entry */
#define TXT_MAXB     5376u
#define TXT_MAXS     200u            /* album, its artist, and two for each of 99 tracks */
#define TXT_CHUNK    5u              /* entries a copy turn reads (fw_cdtext_tb [pass]) */
#ifndef TXT_HOLD
#define TXT_HOLD     54000000u       /* 2 s of clk_sys */
#define TXT_STEP     5400000u        /* 200 ms */
#endif
/* ov_t.tx: 0 = no text; else the generation [2:0] and */
#define TX_ON        8u              /* being copied */
#define TX_RDY       16u             /* whole */
#define TX_BAD       32u             /* its strings do not add up: never shown */

static toc_t tc;                     /* player.c's (toc.h) */
typedef struct {
    uint32_t i, k, len, n;           /* the copy: next entry, strings found, bytes, tracks */
    uint32_t tr, dirty;              /* the track the rows are for; rows to draw again */
    uint32_t so, max, t0;            /* the scroll: offset, its end, its last step */
    uint16_t s[4], l[4];             /* each row's string and its length */
    uint32_t acc;                    /* the row that is amber (3 = none) */
    uint16_t off[TXT_MAXS + 2u];     /* each string's first byte, and the byte past the last */
} ct_t;
static FW_XDATA ct_t ct;
static FW_XDATA uint8_t xd_txt[TXT_MAXB];

/* a few entries of the copy (six bytes each: toc_store) */
FW_XOV FW_LINE static void ov_txtc(ov_t *o)
{
    uint32_t tag = tc.echo << TOC_O_ECHO | tc.err << TOC_O_ERR, i = ct.i, k = ct.k, p = i * 6u;
    for (uint32_t e = i + TXT_CHUNK; i < e; i++) {
        FW_OUT(OUT_TOC_ADDR) = (TXT_BASE + i) | tag;
        (void)FW_IN(IN_TOC_LO);
        uint32_t lo = FW_IN(IN_TOC_LO), hi = FW_IN(IN_TOC_HI);
        if (!i) ct.n = (hi >> 8) & 0xffu;
        if (i == 1u) { ct.len = lo & 0xffffu; if (ct.len > TXT_MAXB) ct.len = 0; }
        for (uint32_t b = 0; b < 6u; b++, p++) {
            uint32_t c = lo & 0xffu;
            lo = b == 3u ? hi : lo >> 8;
            xd_txt[p] = (uint8_t)c;
            if (!c && p >= 8u && k < TXT_MAXS + 2u) ct.off[k++] = (uint16_t)(p + 1u);
        }
        if (i && p >= ct.len) {
            /* read whole, and it was this text all along */
            uint32_t h = FW_IN(IN_TOC_HDR);
            o->tx |= k >= 3u + 2u * ct.n && (h & TOC_H_TXT) && !(((h >> TOC_H_TXG_SH) ^ o->tx) & 7u)
                   ? TX_RDY : TX_BAD;
            break;
        }
    }
    ct.i = i; ct.k = k;
}

/* the track's three strings, the empty ones left out */
FW_XOV FW_LINE static void ov_txts(uint32_t tr, uint32_t now)
{
    uint32_t r = 3u, m = 32u;
    ct.tr = tr; ct.so = 0; ct.t0 = now; ct.dirty = 7u; ct.acc = 3u;
    for (uint32_t q = 3u; q-- != 0u; ) {               /* album, artist, title: from the bottom */
        uint32_t k = 0, l;
        if (q < 2u) {
            k = tr && tr <= ct.n ? 2u * tr + q : TXT_MAXS;
            if (q && (k == TXT_MAXS || ct.off[k + 1u] - ct.off[k] == 1)) k = 1u;
            if (k == TXT_MAXS) continue;
        }
        l = (uint32_t)(ct.off[k + 1u] - ct.off[k]) - 1u;
        if (!l) continue;
        r--;
        ct.s[r] = ct.off[k]; ct.l[r] = (uint16_t)l;
        if (!q) ct.acc = r;
        if (l > m) m = l;
    }
    ct.max = m - 32u;
    while (r) ct.l[--r] = 0;
}

/* what there is to show, and whether it moved */
FW_XOV FW_LINE static void ov_txt(ov_t *o)
{
    uint32_t hdr = FW_IN(IN_TOC_HDR), id = ((hdr >> TOC_H_TXG_SH) & 7u) | TX_ON, now = FW_CYCLES;
    o->tvis = 0;
    if (!(hdr & TOC_H_TXT) || !(o->g & OVG_CDDA)) { o->tx = 0; return; }
    if ((o->tx & 15u) != id) {
        ct.i = 0; ct.k = 1; ct.off[0] = 8; ct.tr = ~0u;
        o->tx = (uint8_t)id;
    }
    if (!(o->tx & TX_RDY)) return;
    uint32_t tr = tc.state == TOC_READY ? tc.r_cur : 0;
    if (tr != ct.tr) ov_txts(tr, now);
    else if (ct.max && now - ct.t0 >= (ct.so == 0 || ct.so == ct.max ? TXT_HOLD : TXT_STEP)) {
        ct.so = ct.so == ct.max ? 0 : ct.so + 1u;
        ct.t0 = now; ct.dirty = 7u;
    }
    o->tvis = 1;
    if (!ct.dirty) o->fresh |= OV_FR_TXT;
}

/* one row on screen */
FW_XOV FW_LINE static void ov_txtr(ov_t *o)
{
    uint32_t r = ct.dirty & 1u ? 0 : ct.dirty & 2u ? 1u : 2u, l = ct.l[r], at = ct.so;
    uint32_t acc = r == ct.acc ? G_ACC : 0u;
    if (l <= 32u) at = 0; else if (at > l - 32u) at = l - 32u;
    const uint8_t *p = xd_txt + ct.s[r] + at, *e = xd_txt + ct.s[r] + l;
    volatile uint32_t *d = &FW_OV(OV_CELLS2 + 32u * r);
    if (!l) e = p;
    for (uint32_t i = 0; i < 32u; i++) {
        uint32_t c = G_NONE;
        if (p < e) {
            c = *p++;
            c = (c < 0x40u ? G_BANK2 | (c & 0x3fu) : c >= 0x60u ? G_BANK2 | (c & 31u) : c - 'A' + 16u) | acc;
        }
        d[i] = c;
    }
    ct.dirty &= ct.dirty - 1u;
    if (!ct.dirty) o->fresh |= OV_FR_TXT;
}
#endif
