/* pbsub.h -- the subtitles of an SVCD (OGT) and of a CVD (docs/vcd_svcd.md 3e).
 *
 * Both are 2-bit bitmaps with four colours of their own, in 0xBD packets. Every unit is written
 * again as a DVD subtitle unit, and dvd/spu_decode.sv shows it at its PTS as it would a DVD's.
 *
 *   dvd/cd_sub.sv -> sb_take: whole units into a ring (xd_run, a DVD-VR table: no raw disc has one)
 *                 -> sb_conv: the oldest one becomes xd_spu, a few symbols a visit
 *                 -> sb_send: just before its time, because spu_decode holds one unit
 *
 * OGT packet: stream, packet number (bit 7: the last), page number (two bytes); the page is then
 * its size, flags, and what the flags say is there: a duration; the area (x, y, w, h) and its four
 * colours {Y, Cb, Cr, opacity}; one or two highlighted areas inside it, each with four of its own;
 * the picture, which is a byte (a scroll, shown at once here; its time follows), the odd lines'
 * offset, the even lines, the odd lines. Two bits a pixel; a 0 is followed by two bits of run
 * length less one. Lines end on a byte. A page without a picture recolours (or moves) the one of
 * the same number; without that, or with nothing at all, it takes the old one away.
 * CVD: the unit is its size less 4, the offset of its commands (4 bytes each), the lines. A nibble
 * is two bits of count, two of colour; 0 fills the line with the next one's colour.
 * ⚠ A read from DDR3 costs 15 to 25 cycles, so what the loops use is in the TCM (si, sc: 84 of its
 * last 112 bytes); with all of it in DDR3 a visit took 60,000 cycles. The code comes from DDR3 too
 * and the main loop evicts it, about 1,000 cycles a visit: hence few long visits, not many short
 * ones. While a unit is on its way a pass is up to 10,000 cycles (0.4 ms) and not the usual 5,400;
 * the overlays, which set that limit, can wait 1.2 ms (docs/vcd_svcd.md 3e).
 * Positions of both are on a plane 704 pixels wide, whatever the picture's width: emu.sv maps it.
 * The OGT part follows the SVCD specification (1.0, chapter V.5). ⚠ It has Cb before Cr, and so do
 * VLC's notes on the format; VLC's own code reads them the other way round. The CVD part follows
 * VLC, there being no description. No real disc of either has been tried.
 *
 * ⚠ A DVD unit's length is 16 bits and spu_decode holds 52 KB of it. An image whose DVD form is
 * longer (a screen of noise) is left out and raises the firmware fault.
 */
#pragma once
#define SB_RING   (sizeof xd_run & ~3u)        /* 96 KB: the longest unit is 64 KB */
#define SB_CAP    53248u                       /* spu_decode's SPU_CAP */
#define SB_Q      16u
#define SB_SLICE  96u                          /* bytes a visit, in and out, at most */
#define SB_TIME   5000u                        /* cycles a visit's loop may start a turn in (above) */
#define SB_LEAD   4u                           /* sent this long before its time, x 22.8 ms */

typedef struct { uint32_t at, len, pts, hi, cvd, page; } sb_u_t;       /* a unit in the ring */
typedef struct { uint32_t x, y, cal[4]; } sb_hl_t;             /* a highlighted area, as HW_X and HW_Y; x 0: none */
static struct {                                /* the unit arriving */
    uint32_t at, len, out;                     /* its place, its bytes so far; OUT_SUB as written */
    uint16_t sz;                               /* a CVD's size */
    uint8_t  h, on, skip, last, img, pkt;      /* the packet: bytes so far, a unit is arriving, not ours, ... */
    uint32_t page;                             /* the page's number */
} si;
static struct {                                /* the unit being converted */
    uint32_t at, len, cvd, wd, ow, oh;         /* the unit; the source's width, the box's size */
    uint32_t p, bits, b, x, y;                 /* reading: the next byte, bits left of the last one, it; pixel, line */
    uint32_t col, xs, n, nib;                  /* a run not written yet, from xs; xd_spu: bytes, a nibble waiting */
} sc;
typedef struct {
    sb_u_t   q[SB_Q];                          /* q[r..w): complete; q[w]: arriving */
    uint32_t r, w;
    uint32_t turn, sel;                        /* in or across next; the stream chosen, as pb.sub */
    uint32_t st;                               /* 0 nothing, 1 converting, 2 ready, 3 being sent */
    uint32_t base, o2, hg, ox, oy, odd;        /* the image, its odd lines; its height, its place; xd_spu's odd lines */
    uint32_t dur, cal[4], set, pv, s, sent;        /* duration, colours, the palette half, sending: next byte, count */
    uint32_t held, end, hdur, only;            /* xd_spu's page and where its commands go; its duration; only areas change */
    sb_hl_t  hl[2], hp[2];                     /* the converted unit's areas; the sent one's, */
    uint32_t hw, hon;                          /* waiting for its time (pv); some are on the screen */
} sb_t;
static FW_XGP sb_t sb;
static FW_XDATA uint8_t xd_spu[SB_CAP];

#define SB_U (&sb.q[sb.r % SB_Q])
FW_XMEM static uint8_t *sb_at(uint32_t i) { return (uint8_t *)xd_run + (i >= SB_RING ? i - SB_RING : i); }
FW_XMEM static uint32_t sb_b(uint32_t i)       /* byte i of the unit being converted; past its end 0 */
{
    return i < sc.len ? *sb_at(sc.at + i) : 0u;
}
FW_XMEM static uint32_t sb_h(uint32_t i) { return sb_b(i) << 8 | sb_b(i + 1u); }
FW_XMEM static uint32_t sb_cal(uint32_t i)     /* an OGT colour, as a DVD palette has it: Y Cr Cb, opacity */
{
    uint32_t v = sb_h(i + 2u);
    return sb_b(i) << 24 | (v & 0xFF00u) << 8 | sb_b(i + 1u) << 8 | (v & 255u);
}
FW_XMEM static uint32_t sb_full(void)          /* no room for another visit's bytes, or no slot */
{
    uint32_t n = sb.r == sb.w ? 0u : si.at + SB_RING - SB_U->at;
    if (n >= SB_RING) n -= SB_RING;
    return sb.w - sb.r == SB_Q - 1u || SB_RING - n - si.len < SB_SLICE;
}

/* ---- in ---- */
FW_XMEM static void sb_open(uint32_t v)        /* a unit starts in this packet */
{
    sb_u_t *u = &sb.q[sb.w % SB_Q];
    u->pts = FW_IN(IN_SUB_PTS); u->hi = v >> SUB_I_PTS32 & 1u; u->cvd = sb.sel > 4u; u->page = VC_NONE;
    u->at = si.at; si.len = 0; si.on = 1;
}
FW_XMEM static void sb_take(void)
{
    uint32_t k, t, v, b, t0, sel = sb.sel;
    if (sb_full()) return;                                     /* the byte waits, and so does the demux */
    t0 = FW_CYCLES;
    for (k = 0; k < SB_SLICE && FW_CYCLES - t0 < SB_TIME; k++) {
        for (t = 0; !((v = FW_IN(IN_SUB)) & SUB_I_FULL); t++) if (t == 4u) return;
        b = v & 255u;
        if (si.h > 3u && !(v & (SUB_I_FIRST | SUB_I_LAST))         /* most bytes: nothing to decide */
            && (si.skip || (si.len > 4u && si.at + si.len < SB_RING && (sel <= 4u || si.len < si.sz + 3u)))) {
            if (!si.skip) { *(volatile uint8_t *)((uint8_t *)xd_run + si.at + si.len) = (uint8_t)b; si.len++; }
            si.out ^= SUB_O_POP; FW_OUT(OUT_SUB) = si.out;
            continue;
        }
        if (v & SUB_I_FIRST) {
            si.h = si.skip = 0;
            if (sel > 4u) {                                    /* a CVD unit starts where there is a PTS */
                si.h = 4;
                if (v & SUB_I_PTS) sb_open(v); else si.skip = !si.on;
            }
        }
        if (si.skip) ;
        else if (si.h == 0) si.skip = b != sel - 1u;
        else if (si.h == 1u) {
            si.last = b & 0x80u; b &= 0x7Fu;
            if (!b) sb_open(v);
            else if (!si.on || b != si.pkt + 1u) si.on = 0, si.skip = 1;
            si.pkt = b;
        } else if (si.h == 2u) si.img = b;
        else if (si.h == 3u) {
            b |= (uint32_t)si.img << 8;
            if (!si.pkt) si.page = sb.q[sb.w % SB_Q].page = b; else if (b != si.page) si.on = 0, si.skip = 1;
        } else {
            *sb_at(si.at + si.len) = (uint8_t)b;
            if (si.len < 2u) si.sz = (uint16_t)(si.sz << 8 | b);
            si.len++;
            if (sel > 4u ? si.len > 4u && si.len >= si.sz + 4u : si.last && (v & SUB_I_LAST)) {
                si.on = 0; si.skip = 1; sb.q[sb.w % SB_Q].len = si.len; sb.w++;
                si.at += si.len; if (si.at >= SB_RING) si.at -= SB_RING;
                si.len = 0; k = SB_SLICE;
            }
            if (si.len > 65540u) si.on = 0, si.skip = 1;            /* no unit is that long */
        }
        if (si.h < 4u) si.h++;
        si.out ^= SUB_O_POP; FW_OUT(OUT_SUB) = si.out;
    }
}

/* ---- across ---- */
FW_XMEM static __attribute__((noinline)) void sb_put(uint32_t v, uint32_t k)       /* k bytes, the high one first */
{
    while (k--) { if (sc.n < SB_CAP) xd_spu[sc.n] = (uint8_t)(v >> 8u * k); sc.n++; }
}
FW_XMEM static __attribute__((noinline)) void sb_nib(uint32_t v, uint32_t k)       /* k nibbles, the high one first */
{
    while (k--) {
        uint32_t d = v >> 4u * k & 15u;
        if (!sc.nib) sc.nib = 0x10u | d;
        else {
            if (sc.n < SB_CAP) xd_spu[sc.n] = (uint8_t)(sc.nib << 4 | d);
            sc.n++; sc.nib = 0;
        }
    }
}
FW_XMEM static uint32_t sb_x(uint32_t x) { return x > sc.ow ? sc.ow : x; }     /* a column, inside the box */
FW_XMEM static __attribute__((noinline)) void sb_flush(uint32_t x, uint32_t eol)      /* the run up to x, as DVD codes */
{
    uint32_t n = sb_x(x) - sb_x(sc.xs), k;
    sc.xs = x;
    if (sc.y >= sc.oh) return;
    if (eol && n >= 64u) { sb_nib(sc.col, 4); n = 0; }     /* 000c: to the end of the line */
    while (n) {
        k = n > 255u ? 255u : n; n -= k;
        sb_nib(k << 2 | sc.col, k < 4u ? 1u : k < 16u ? 2u : k < 64u ? 3u : 4u);
    }
    if (eol && sc.nib) sb_nib(0, 1);
}
FW_XMEM static __attribute__((noinline)) uint32_t sb_peek(void)
{
    return sc.b = sc.p < sc.len ? *sb_at(sc.at + sc.p) : 0u;
}
FW_XMEM static __attribute__((noinline)) uint32_t sb_get(void)                        /* the next two bits; past the end 0 */
{
    if (!sc.bits) {
        sb_peek();
        sc.p++; sc.bits = 8;
    }
    sc.bits -= 2u;
    return sc.b >> sc.bits & 3u;
}
FW_XMEM static void sb_area(uint32_t x, uint32_t y)
{
    sb.ox = x; sb.oy = y; sc.ow = sc.wd; sc.oh = sb.hg;
    if (sb.ox >= 720u || sb.oy >= 576u) sc.ow = 0;
    else {
        if (sc.ow > 720u - sb.ox) sc.ow = 720u - sb.ox;
        if (sc.oh > 576u - sb.oy) sc.oh = 576u - sb.oy;
    }
}
/* highlighted area k, at i. It is relative to the picture's box (x, y) and stays inside it */
FW_XMEM static void sb_hl(sb_hl_t *h, uint32_t i, uint32_t x, uint32_t y)
{
    uint32_t a = sb_h(i), b = sb_h(i + 2u), w = sb_h(i + 4u), t = sb_h(i + 6u), k;
    if (a >= sc.ow || b >= sc.oh || !w || !t) return;
    if (w > sc.ow - a) w = sc.ow - a;
    if (t > sc.oh - b) t = sc.oh - b;
    h->x = 0x80000000u | (x + a) << 20 | (x + a + w - 1u) << 8;
    h->y = (y + b) << 12 | (y + b + t - 1u);
    for (k = 0; k < 4u; k++) h->cal[k] = sb_cal(i + 8u + 4u * k);
}
enum { SB_NONE, SB_PIC, SB_SAME, SB_AREAS };   /* a unit: takes the picture away; has one; changes it; its areas only */
FW_XMEM static uint32_t sb_ogt(void)
{
    uint32_t f = sb_h(2), i = 4, k, x, y, same = SB_U->page == sb.held;
    if (f & 0x800u) { sb.dur = sb_h(4) << 16 | sb_h(6); i = 8; }
    if (!(f & 0xF80u) || !(f & 0x200u ? f & 0x400u : same)) return SB_NONE;
    if (f & 0x400u) {
        x = sb_h(i); y = sb_h(i + 2u);
        for (k = 0; k < 4u; k++) sb.cal[k] = sb_cal(i + 8u + 4u * k);
        if (f & 0x200u) {
            sc.wd = sb_h(i + 4u); sb.hg = sb_h(i + 6u);
            if (!sc.wd || !sb.hg || sc.wd > 2048u || sb.hg > 2048u) return SB_NONE;
            sb_area(x, y);
            if (!sc.ow) return SB_NONE;
        } else if (x + sc.ow <= 720u && y + sc.oh <= 576u) { sb.ox = x; sb.oy = y; }
        i += 24u;
    }
    for (k = 0; k < 2u; k++) if (f & 0x100u >> k) { sb_hl(&sb.hl[sb.hl[0].x != 0], i, sb.ox, sb.oy); i += 24u; }
    if (!(f & 0x200u)) return f & 0x400u || sb.dur || sb.hdur ? SB_SAME : SB_AREAS;
    i += sb_b(i) & 0x70u ? 5u : 1u;                            /* a scroll has its time after it */
    sb.base = i + 2u; sb.o2 = sb.base + sb_h(i);
    return SB_PIC;
}
FW_XMEM static uint32_t sb_head(void)          /* the unit's own fields */
{
    uint32_t i, x = 0, y = 0;
    sb.dur = sb.o2 = sb.hl[0].x = sb.hl[1].x = 0;
    if (!SB_U->cvd) return sb_ogt();
    sc.wd = sb.hg = 0;
    for (i = 0; i < 4u; i++) sb.cal[i] = 0;
    {   /* a CVD's: commands in any order */
        uint32_t t = 0, xe = 0, ye = 0;
        for (i = sb_h(2); i + 4u <= sc.len; i += 4u) {
            uint32_t c = sb_b(i), a = sb_b(i + 1u), l = sb_h(i + 2u);
            if (c == 0x04u) sb.dur = a << 16 | l;
            else if (c == 0x17u) { x = (a & 15u) << 6 | l >> 10; y = l & 1023u; }
            else if (c == 0x1Fu) { xe = (a & 15u) << 6 | l >> 10; ye = l & 1023u; }
            else if (c >= 0x24u && c <= 0x27u) sb.cal[c - 0x24u] = a << 24 | (l & 255u) << 16 | (l & 0xFF00u);  /* Y Cb Cr there */
            else if (c == 0x37u) t = l;
            else if (c == 0x4Fu) sb.o2 = l;
        }
        for (i = 0; i < 4u; i++) sb.cal[i] |= (t >> 4u * i & 15u) << 4;
        sc.wd = xe + 1u - x; sb.hg = ye + 1u - y; sb.base = 4;
        if (xe < x || ye < y) return SB_NONE;
    }
    sb_area(x, y);
    return sc.ow ? SB_PIC : SB_NONE;
}
FW_XMEM static void sb_end(void);
FW_XMEM static void sb_begin(void)
{
    uint32_t k;
    sc.at = SB_U->at; sc.len = SB_U->len; sc.cvd = SB_U->cvd;      /* here, in the TCM: a page has 80 bytes of fields */
    k = sb_head();
    sb.only = k == SB_AREAS;
    if (sb.only) { sb.st = 2; return; }
    sc.nib = 0;
    if (k == SB_SAME) { sc.n = sb.end; sb_end(); return; }
    if (k == SB_NONE) {                                        /* a DVD's way: an invisible picture, two lines of two */
        for (k = 0; k < 4u; k++) sb.cal[k] = 0;
        sb.ox = sb.oy = sb.dur = 0; sc.ow = sc.oh = 2; sb.held = VC_NONE;
        sc.n = 4; sb_put(0, 4); sb.odd = 6;
        sb_end();
        return;
    }
    sc.p = sb.base; sc.bits = sc.x = sc.y = sc.xs = sc.col = 0; sc.n = 4;
    sb.st = 1; sb.held = SB_U->page;
}
FW_XMEM static void sb_end(void)               /* the commands after the picture: DVD's */
{
    uint32_t c = sc.n, k = sb.set ? 8u : 4u, d = sb.dur >> 10, i, a = 0;
    sb.end = c; sb.hdur = d;
    for (i = 0; i < 4u; i++) a |= (sb.cal[i] >> 4 & 15u) << 4u * i;
    if (d > 0xFFFFu) d = 0xFFFFu;
    sb_put(d ? c + 24u : c, 4);                                                 /* 24 bytes: at once; where the next is */
    sb_put(0x01033210u + k * 0x1111u, 4);                                       /* show; colours */
    sb_put(0x04000005u | a << 8, 4);                                            /* contrasts; the area: */
    sb_put(sb.ox << 20 | (sb.ox + sc.ow - 1u) << 8 | sb.oy >> 4, 4);
    sb_put(sb.oy << 28 | (sb.oy + sc.oh - 1u) << 16 | 0x0600u, 4);              /* the lines: 4 and odd */
    sb_put(0x040000FFu | sb.odd << 8, 4);
    if (d) { sb_put(d << 16 | (c + 24u), 4); sb_put(0x02FFu, 2); }              /* hide */
    sb.st = 2;
    if (sc.n > SB_CAP) { RD_W(W_FAULT) = 1u; sb.st = 0; sb.r++; sb.held = VC_NONE; return; }
    d = sc.n;
    sc.n = 0; sb_put(d << 16 | c, 4); sc.n = d;
}
FW_XMEM static void sb_conv(void)
{
    uint32_t n, v, k = 0, x = sc.x, t0 = FW_CYCLES;
    while (++k & 7u || FW_CYCLES - t0 < SB_TIME) {
        n = sc.col | sc.col << 2; n |= n << 4;                 /* no multiply: 34 cycles */
        if (!sc.bits && !sc.cvd && sb_peek() == (n ? n : 0x33u)) {     /* a byte of the same colour */
            sc.p++; x += sc.col ? 4u : 8u;
            goto pix;
        }
        v = sb_get();
        if (sc.cvd) {
            n = v; v = sb_get();
            if (!n && !v) { (void)sb_get(); v = sb_get(); n = 2048; }  /* a count of 0 with a colour: no pixels */
        } else n = v ? 1u : sb_get() + 1u;
        if (n && v != sc.col) { sb_flush(x, 0); sc.col = v; }
        x += n;
    pix:
        if (x >= sc.wd || sc.p > sc.len + 2048u) {             /* the line is over */
            sb_flush(x > sc.wd ? sc.wd : x, 1);
            x = sc.xs = sc.bits = 0;
            sc.y += 2u;
            if (sc.y >= sb.hg) {
                if ((sc.y & 1u) || sb.hg < 2u) {
                    if (!(sc.y & 1u)) sb.odd = sc.n;
                    sb_end();
                    return;
                }
                sc.y = 1; sb.odd = sc.n; if (sb.o2) sc.p = sb.o2;
            }
        }
    }
    sc.x = x;
}

/* ---- out ---- */
/* the highlighted areas change, at their unit's time. The first is the menus' highlight, colours
 * 12-15; the second is dvd/cd_hl2.sv's, colours 0-3. A list on the screen has both for its box */
FW_XMEM static void sb_light(void)
{
    uint32_t i, k, c;
    sb.hw = 0;
    if (PB_SEL || !(sb.hp[0].x | sb.hon)) return;
    FW_OUT(OUT_SUB_HX) = 0;
    for (i = 0; i < 2u; i++) {
        sb_hl_t *h = &sb.hp[i];
        if (!h->x) continue;
        c = i ? 0x32100000u : 0xFEDC0000u;
        for (k = 0; k < 4u; k++) {
            FW_OV(OV_PAL + (i ? k : 12u + k)) = pal_rgb(h->cal[k] >> 8);
            c |= (h->cal[k] >> 4 & 15u) << 4u * k;
        }
        if (i) { FW_OUT(OUT_SUB_HY) = h->y; FW_OUT(OUT_SUB_HC) = c; FW_OUT(OUT_SUB_HX) = h->x; }
        else { HL_W(HW_X, h->x & 0x7FFFFFFFu); HL_W(HW_Y, h->y); HL_W(HW_COLI, c); }
    }
    sb.hon = sb.hp[0].x != 0;
    HL_W(HW_STATE, sb.hon << 12);
}
FW_XMEM static void sb_send(uint32_t k)
{
    uint32_t i;
    if (sb.st == 2u) {
        int32_t d = (int32_t)(((SB_U->pts >> 11) - (k >> VCD_I_STC)) << 19) >> 19;     /* until its time, x 22.8 ms */
        uint32_t full = sb_full(), e = (SB_U->pts >> 11) - sb.pv - 1u;                 /* not before the last one's time */
        if (d > 440) { sb.st = 0; sb.r++; return; }            /* ten seconds ahead: the viewer jumped back */
        if (d > (int32_t)(e < SB_LEAD ? e : SB_LEAD) && !full) return;
        if (sb.hw) sb_light();                                 /* the last one's, if this could not wait */
        for (i = 0; i < sizeof sb.hp / 4u; i++) ((uint32_t *)sb.hp)[i] = ((uint32_t *)sb.hl)[i];
        sb.hw = 1; sb.pv = SB_U->pts >> 11;
        if (sb.only) { sb.st = 0; sb.r++; return; }
        for (i = 0; i < 4u; i++) FW_OV(OV_PAL + (sb.set ? 8u : 4u) + i) = pal_rgb(sb.cal[i] >> 8);
        FW_OUT(OUT_SUB_PTS) = SB_U->pts;
        sb.st = 3; sb.s = 0; return;                       /* its bytes from the next visit on */
    }
    uint32_t s = sb.s, n = sc.n, o = (si.out & (SUB_O_PUSH | SUB_O_POP)) | SB_U->hi << SUB_O_PTS32;
    for (i = 0; i < SB_SLICE && s < n; i++, s++) {
        o ^= SUB_O_PUSH;
        FW_OUT(OUT_SUB) = o | xd_spu[s] | (uint32_t)!s << SUB_O_FIRST;
    }
    si.out = o; sb.s = s;
    if (s == n) { sb.st = 0; sb.r++; sb.set ^= 1u; sb.sent++; }
}
/* a visit. k: IN_VCD. Not 0: there is more to do at once */
FW_XMEM static uint32_t sb_pass(uint32_t k)
{
    uint32_t full;
    if (sb.sel != pb.sub) {                                    /* another stream, or none */
        uint32_t o = si.out & (SUB_O_PUSH | SUB_O_POP), s = sb.set;
        sb.hp[0].x = 0; sb_light();
        for (uint32_t i = 0; i < sizeof sb / 4u; i++) ((uint32_t *)&sb)[i] = 0;
        sb.held = VC_NONE;
        si.at = si.len = si.on = 0; si.skip = 1; si.out = o; sb.set = s & 1u; sb.sel = pb.sub;
    }
    if (!sb.sel) return 0;
    if (sb.hw && !(((k >> VCD_I_STC) - sb.pv) & 0x1000u)) { sb_light(); return 1; }
    full = FW_IN(IN_SUB) & SUB_I_FULL;
    sb.turn ^= 1u;                                             /* in and across by turns, when there is both */
    if (full && (sb.turn || sb.r == sb.w)) sb_take();
    else if (sb.st > 1u) sb_send(k);
    else if (sb.st) sb_conv();
    else if (sb.r != sb.w) sb_begin();
    return full || (sb.st & 1u);
}
