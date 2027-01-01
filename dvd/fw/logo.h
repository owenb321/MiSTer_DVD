/* logo.h -- the idle logo's motion, colours and file check (docs/firmware_model.md 7d), ported
 * from dvd/idle_logo.sv, which stays as the bench oracle (bench/dvd/run_fw_logo.sh) and whose
 * header has the measurements behind the constants. dvd/logo_draw.sv holds the bitmap, takes
 * boot.rom in and draws. Included by ov.h: the logo is one of its turns, the first after an
 * OVG_TICK, so a move lands in the vertical blanking the tick opened.
 *
 * Rules kept: every refresh moves it; a wall re-rolls that axis's speed (never the speeds a
 * file or a player set) and steps the colour; both walls at once flash white for 45 refreshes,
 * and with a player at it 3 px of tolerance; Angle steps the trajectory by its smallest notch
 * and never re-rolls it. A 2x logo too large for the window is drawn 1x.
 *
 * Differences from the RTL:
 *   - it stands still while hidden, and starts again from there;
 *   - the file is judged each time from what the receiver stored, so a second download with a
 *     bad header gives the default logo (idle_logo kept the previous one; Main sends one file,
 *     once, at core load);
 *   - ★ a file's speeds are used. idle_logo decoded them and never did, so `--speed` only
 *     stopped the re-roll;
 *   - the 1.2 s before the first show counts from the reset alone, not again from a download.
 */
#ifndef LOGO_H
#define LOGO_H

#ifndef LG_DLY
#define LG_DLY       33554431u      /* idle_logo's logo_boot_dly: Main sends boot.rom inside it */
#endif
#define LG_POS       0x65u          /* dvd/logo_draw.sv's window */
#define LG_END       0x66u
#define LG_ART       0x67u
#define LG_USER      (1u << 24)
#define LG_2X        (1u << 25)
#define LG_ON        (1u << 26)
#define LG_CTOL      3u             /* CORNER_TOL */

/* In DDR3, one line: read at the top of a turn, written at its end. ov_t's lg says whether it
 * holds anything yet (0 after a reset). */
typedef struct {
    uint32_t x, y;                  /* Q12.4 */
    uint32_t t0;
    uint8_t  vx, vy;                /* toward 0 */
    uint8_t  sx, sy;                /* 1/16 px a refresh */
    uint8_t  ci, ct, man, spd;      /* colour, corner flash left, the player owns the speeds, the
                                     * file's speeds as last taken */
    uint32_t art;                   /* the first turn's answers for the second: LG_ART's flags, */
    uint16_t w, h;                  /* the size drawn, */
    uint8_t  hx, hy, corner, fspd;  /* the walls hit, a corner, the file's speeds (0 = none) */
} lg_t;
static __attribute__((section(".xdata.lg"))) lg_t xd_lg;    /* a fixed address (link.ld): the bench reads sx, sy */

FW_XSTR uint32_t lg_pal[8] = {      /* red orange yellow green teal blue purple pink */
    0xFF3B30u, 0xFF9500u, 0xFFD60Au, 0x34C759u, 0x00C7BEu, 0x0A84FFu, 0xAF52DEu, 0xFF2D55u };

/* one axis: moved, or put on the wall it reached (1). hi: the far wall */
static inline uint32_t lg_axis(uint32_t *p, uint8_t *v, uint32_t s, uint32_t hi)
{
    if (*v) {
        if (*p <= s) { *p = 0; *v = 0; return 1; }
        *p -= s;
    } else {
        if (*p + s >= hi << 4) { *p = hi << 4; *v = 1; return 1; }
        *p += s;
    }
    return 0;
}
/* how far (px) the wall it is heading for was */
static inline uint32_t lg_to(uint32_t p, uint32_t v, uint32_t hi)
{
    p >>= 4;
    return v ? p : hi > p ? hi - p : 0u;
}

/* eight words; a struct assignment this size would call memcpy, which there is none of */
static inline void lg_copy(lg_t *d, const lg_t *s)
{
    typedef uint32_t __attribute__((may_alias)) w_t;
    w_t *a = (w_t *)d; const w_t *b = (const w_t *)s;
    for (uint32_t i = 0; i < sizeof(lg_t) / 4u; i++) a[i] = b[i];
}

/* Two turns: one, cold code and all, made a pass of 5,458 cycles. The first is where it goes. */
FW_XOV static void ov_logo(ov_t *o)
{
    uint32_t a = FW_IN(IN_LOGO), aw = o->g & OVG_WH, ah = (o->g >> OVG_H_SH) & OVG_WH;
    uint32_t w = 201u, h = 58u, spd = 0, art = 0, one = 1;     /* the default: tools/idle_logo.py */
    lg_t l;

    o->lgt = 0;
    if (o->lg) lg_copy(&l, &xd_lg);
    else { l.x = 100u << 4; l.y = 80u << 4; l.vx = l.vy = 0; l.sx = 14; l.sy = 9;
           l.ci = l.ct = l.man = l.spd = 0; l.t0 = FW_CYCLES; o->lg = 1; }

    /* the file: magic, dimensions and exact length, or the default */
    uint32_t fmt = (a >> 16) & 1u, fw = a & 0xffu, fh = (a >> 8) & 0xffu;
    uint32_t dims = fmt ? fh <= 63u : fw - 1u < 128u && fh - 1u < 32u;
    fw += fmt; fh += fmt;
    if ((a & LGH_GOOD) == LGH_GOOD && dims && ((a >> 20) & 0xffu) == (fh << fmt) - 1u) {
        art = LG_USER; w = fw; h = fh; one = fmt && (a & LGH_1X); spd = FW_IN(IN_LOGO_COL) >> 24;
    }
    if (!one && w << 1 <= aw && h << 1 <= ah) { w <<= 1; h <<= 1; art |= LG_2X; }
    uint32_t xh = aw > w ? aw - w : 0u, yh = ah > h ? ah - h : 0u;

    if (!l.man && l.spd != spd) {              /* a file's speeds, or back to this logo's own */
        l.spd = (uint8_t)spd;
        l.sx = (uint8_t)(spd ? spd & 15u : 14u); l.sy = (uint8_t)(spd ? spd >> 4 : 9u);
    }
    uint32_t dx = lg_to(l.x, l.vx, xh), dy = lg_to(l.y, l.vy, yh);
    uint32_t hx = lg_axis(&l.x, &l.vx, l.sx, xh), hy = lg_axis(&l.y, &l.vy, l.sy, yh);
    l.corner = (uint8_t)((hx && hy) || (l.man && ((hx && dy <= LG_CTOL) || (hy && dx <= LG_CTOL))));
    l.hx = (uint8_t)hx; l.hy = (uint8_t)hy; l.fspd = (uint8_t)spd;
    l.w = (uint16_t)w; l.h = (uint16_t)h; l.art = art;
    lg_copy(&xd_lg, &l);
}

/* ... and the second: the speeds to come, the colour, and the registers */
FW_XOV static void ov_logo2(ov_t *o)
{
    lg_t l;
    lg_copy(&l, &xd_lg);
    uint32_t now = FW_CYCLES, art = l.art, ci = l.ci, sx = l.sx, sy = l.sy;
    if (!l.fspd && !l.man) {
        if (l.hx) l.sx = (uint8_t)(12u + (now & 3u));
        if (l.hy) l.sy = (uint8_t)(8u + ((now >> 2) & 3u));
    }
    if (o->nud) {                              /* Angle: 8..15, carrying into 5..12 */
        o->nud = 0; l.man = 1;
        uint32_t wrap = sx >= 15u || sx < 8u;
        l.sx = (uint8_t)(wrap ? 8u : sx + 1u);
        if (wrap) l.sy = (uint8_t)(sy >= 12u || sy < 5u ? 5u : sy + 1u);
        l.hx = 1;
    }
    if (l.hx || l.hy) l.ci = (uint8_t)((ci + 3u) & 7u);
    if (l.ct || l.corner) art |= 0xFFFFFFu;
    else if ((art & LG_USER) && (FW_IN(IN_LOGO) & LGH_FIX)) art |= FW_IN(IN_LOGO_COL) & 0xFFFFFFu;
    else art |= lg_pal[ci];
    if (l.corner) l.ct = 45; else if (l.ct) l.ct--;

    if (o->lg == 1 && now - l.t0 >= LG_DLY) o->lg = 2;
    if (o->lg == 2) art |= LG_ON;
    uint32_t px = l.x >> 4, py = l.y >> 4;
    FW_OV(LG_POS) = px | py << 12;
    FW_OV(LG_END) = (px + l.w) | (py + l.h) << 12;
    FW_OV(LG_ART) = art;
    lg_copy(&xd_lg, &l);
}
#endif
