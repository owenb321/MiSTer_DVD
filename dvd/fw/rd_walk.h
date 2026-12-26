/* rd_walk.h -- phase 3 job 2: the PGC walker's three walks (docs/firmware_model.md 4e).
 *
 * The specification is the RTL it replaced: dvd/dvd_iso_reader.sv's S_WALK_RD /
 * S_WALK_CAP byte walker (phases P_ACTL, P_SUBP, P_HDR, P_CMDH, P_CMD, P_PMAP, P_CELL,
 * P_PTT) and the cell block's P_CELL arm, as of the v0.12.0 reader.
 *
 *   JOB_PGCHDR  PGC@12: audio_control[8] (16 B) and subp_control[32] (128 B) ->
 *               pgc_ctl words; PGC@156..233 (78 B): next/prev/goup, still time, the
 *               palette, the three table offsets; the command table; the program map
 *   JOB_CELLS   the cell playback table (24 B a cell): the cell memories, cellf_*, the
 *               title span, the running elapsed time
 *   JOB_PTT     one title's PTT entries (4 B each) -> ptt_mem, ptt_hit
 *
 * ★ Every write is made at the byte that triggered it in the RTL, between the same two
 * sector reads. The walker emitted as it consumed bytes, and the trace sees sd_rd and
 * sd_lba interleaved with the strobes: a record that straddles a sector end has its
 * first fields' writes before the read and the rest after. So this is a byte walk, not
 * a record copy: wk_byte() runs once a byte and fires the byte's events. Bytes come from
 * the window a word at a time (the window assembles an unaligned word in hardware).
 *
 * Records are stored byte-swapped, k->rb.b[i ^ 3] = byte i, so an aligned big-endian
 * field is one word load (VexRiscv_Lite shifts one bit a cycle).
 *
 * Arithmetic is at the RTL's widths, overflow and clamps included (the trace proves it).
 */
#pragma once

#define WK_ACTL  0u
#define WK_SUBP  1u
#define WK_HDR   2u
#define WK_CMDH  3u
#define WK_CMD   4u
#define WK_PMAP  5u
#define WK_CELL  6u
#define WK_PTT   7u

/* JOB_PGCHDR / JOB_CELLS / JOB_PTT register writes (the reader's 11'h400 + k) */
#define W_CTL_D   0x20u   /* pgc_ctl_wdata (staged) */
#define W_CTL_A   0x21u   /* pgc_ctl_waddr + pgc_ctl_we: the strobe */
#define W_NAVB    0x22u   /* {sel[10:8], byte}: next/prev/goup_pgcn hi/lo, byte by byte */
#define W_STILL   0x23u   /* pgc_still_time */
#define W_CPBOFF  0x24u   /* cell_pb_off16 */
#define W_PAL_D   0x25u   /* pal_wdata (staged) */
#define W_PAL_A   0x26u   /* pal_waddr + pal_we */
#define W_CMDNR   0x27u   /* {cell, post, pre} */
#define W_CMD     0x28u   /* {waddr[19:8], data}: cmd_we */
#define W_FX      0x29u   /* {waddr[15:8], bit}: fx_we */
#define W_LINK    0x2Au   /* {sel[16], pgcn}: link_pgcn_c (1) / _u (0) */
#define W_PM      0x2Bu   /* {waddr[14:8], data}: pm_we */
#define W_JCELL   0x2Cu
#define W_CF_RBN  0x30u   /* cellf_rbn (staged) */
#define W_CF_ST   0x31u   /* cell_start_mem's value (staged) */
#define W_CF_SECS 0x32u   /* cellf_secs (staged) */
#define W_RUNSECS 0x33u   /* run_secs = title_secs_o */
#define W_TFIRST  0x34u
#define W_TSTART  0x35u
#define W_CF_GO   0x36u   /* {idx}: byte 11's strobe */
#define W_CL_LAST 0x37u   /* cellf_last (staged) */
#define W_TLAST   0x38u
#define W_TEND    0x39u
#define W_CL_LV   0x3Au   /* cell_lv_mem's value (staged) */
#define W_CL_META 0x3Bu   /* cell_meta_mem[31:0] (staged) */
#define W_CL_GO   0x3Cu   /* {last[17], heur[16], cat[15:8], idx[7:0]}: byte 23's strobe */
#define W_PTT_A   0x40u   /* ptt_waddr (staged) */
#define W_PTT_D   0x41u   /* ptt_wdata + ptt_we */
#define W_PTT_HIT 0x42u

/* read-only inputs (the window's 11'h000 + k) */
#define RD_R(k)   (*(volatile uint32_t *)(0x20002000u + 4u * (k)))
#define R_PTTLBA  0x05u
#define R_TTU0    0x06u
#define R_NRPTT   0x07u
#define R_WANT    0x08u
#define R_PGCSEC  0x09u
#define R_PGCOFF  0x0Au
#define R_MISC    0x0Bu   /* {dom[31:30], use_jcell[24], jpgn[23:16], nr_pgm[15:8], nr_cells} */
#define R_CPBOFF  0x0Cu

#define DOM_FP    0u

/* ---- the RTL's arithmetic ------------------------------------------------ */

/* bcd_time_add.sv's bcd8_add / bcd8_sub / bcd_mod on bytes, the carry kept apart (*c in
 * and out) so it is never shifted out of bit 8: 5-bit digit sums with their 4-bit wraps,
 * exactly (malformed digits included). */
static inline __attribute__((always_inline)) uint32_t bcd8_addc(uint32_t x, uint32_t y, uint32_t *c)
{
    uint32_t o = (x & 15u) + (y & 15u) + *c, c1 = o > 9u, t;
    if (c1) o -= 10u;
    t = (x >> 4) + (y >> 4) + c1;                   /* bytes: >> 4 is the high digit */
    if (t > 9u) { *c = 1; return (((t - 10u) & 15u) << 4) | (o & 15u); }
    *c = 0; return ((t & 15u) << 4) | (o & 15u);
}
static inline __attribute__((always_inline)) uint32_t bcd8_sub(uint32_t x, uint32_t y)
{
    uint32_t br = (x & 15u) < (y & 15u);
    uint32_t o = br ? (x & 15u) + 10u - (y & 15u) : (x & 15u) - (y & 15u);
    return ((((x >> 4) - (y >> 4) - br) & 15u) << 4) | (o & 15u);
}
static inline __attribute__((always_inline)) uint32_t bcd_modc(uint32_t d, uint32_t m, uint32_t *c)
{
    if (*c) { uint32_t z = 0; return bcd8_addc(d, 0x40u, &z); }   /* the carry stays */
    if (d >= m) { *c = 1; return bcd8_sub(d, m); }
    return d;
}
/* bcd_time_add.sv: s = a + b, rate from b. Operands as little-endian byte views of the
 * packed word ([0] = rate|frames, [1] = ss, [2] = mm, [3] = hh), so no wide shift: the
 * word form spent ~700 cycles a cell in shifts by 8..28 (1 bit a cycle here). */
FW_XHOT static void bcd_time_add(uint8_t *s, const uint8_t *a, const uint8_t *b)
{
    uint32_t rate = b[0] & 0xC0u, fps = rate == 0x40u ? 0x25u : 0x30u, c = 0;
    uint32_t ff = bcd_modc(bcd8_addc(a[0] & 0x3Fu, b[0] & 0x3Fu, &c), fps, &c);
    uint32_t ss = bcd_modc(bcd8_addc(a[1], b[1], &c), 0x60u, &c);
    uint32_t mm = bcd_modc(bcd8_addc(a[2], b[2], &c), 0x60u, &c);
    uint32_t hh = bcd8_addc(a[3], b[3], &c);
    s[0] = (uint8_t)(rate | (ff & 0x3Fu));
    s[1] = (uint8_t)ss; s[2] = (uint8_t)mm; s[3] = (uint8_t)hh;
}
/* bcd_secs_cl: hh/mm/ss BCD bytes -> seconds, clamped to 35,999. Digit tables instead of
 * five multiplies (~33 cycles each); 16 entries, so malformed digits sum as the RTL's do
 * (the largest sum, 604,065, fits its 20 bits: no wrap to model). */
static const uint32_t T36000[16] = { 0, 36000, 72000, 108000, 144000, 180000, 216000, 252000,
    288000, 324000, 360000, 396000, 432000, 468000, 504000, 540000 };
static const uint32_t T3600[16] = { 0, 3600, 7200, 10800, 14400, 18000, 21600, 25200, 28800,
    32400, 36000, 39600, 43200, 46800, 50400, 54000 };
static const uint16_t T600[16] = { 0, 600, 1200, 1800, 2400, 3000, 3600, 4200, 4800, 5400,
    6000, 6600, 7200, 7800, 8400, 9000 };
static const uint16_t T60[16] = { 0, 60, 120, 180, 240, 300, 360, 420, 480, 540, 600, 660,
    720, 780, 840, 900 };
static const uint8_t T10[16] = { 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130,
    140, 150 };
static inline __attribute__((always_inline)) uint32_t bcd_secs(uint32_t hh, uint32_t mm, uint32_t ss)
{
    uint32_t v = T36000[hh >> 4] + T3600[hh & 15u] + T600[mm >> 4] + T60[mm & 15u]
               + T10[ss >> 4] + (ss & 15u);
    return v > 35999u ? 35999u : v;
}
/* pb_dur_w: the cell's seconds plus the frame round-up, clamped; ff = the rate|frames byte */
static inline __attribute__((always_inline)) uint32_t pb_dur(uint32_t pb, uint32_t ff)
{
    uint32_t fr = T10[(ff >> 4) & 3u] + (ff & 15u);
    uint32_t up = (ff & 0xC0u) == 0x40u ? fr >= 13u : fr >= 15u;
    return pb >= 35999u ? 35999u : pb + up;        /* <= 35,999: the RTL's 16 bits hold it */
}
/* cmd_fixed_w, with b7 the command's last byte */
static inline __attribute__((always_inline)) uint32_t cmd_fixed(uint32_t b0, uint32_t b1, uint32_t b7)
{
    uint32_t op = b1 & 15u, s = b7 & 31u;
    if (((b1 >> 4) & 7u) != 0) return 0;
    if ((b0 >> 5) == 0) return 1;
    if ((b0 >> 5) != 1) return 0;
    return (b0 & 0x10u) || op == 0 || op == 4 || op == 5 || op == 6 || op == 7 ||
           (op == 1 && s != 2 && s != 6 && s != 13 && s != 16);
}

/* ---- the cursor ---------------------------------------------------------- */

/* the walk restarts at pgc + off: walk_sec_w / walk_off_w (17-bit sum) */
static inline __attribute__((always_inline)) void wk_at(walk_t *k, uint32_t off)
{
    uint32_t sum = (k->pgc_off + off) & 0x1FFFFu;
    k->sec = k->pgc_sec + (sum >> 11);
    k->off = sum & 0x7FFu;
}

FW_XMEM static void wk_init(rd_t *r)
{
    walk_t *k = &r->k;
    uint32_t misc = RD_R(R_MISC);
    k->pbs = RD_PBSEC;
    k->i = 0; k->i8 = 0;
    k->pgc_sec = RD_R(R_PGCSEC);
    k->pgc_off = RD_R(R_PGCOFF) & 0x7FFu;
    k->dom = misc >> 30;
    k->use_jcell = (misc >> 24) & 1u;
    k->jpgn = (misc >> 16) & 0xFFu;
    k->nr_pgm = (misc >> 8) & 0xFFu;
    k->nr_cells = misc & 0xFFu;
    if (r->job == JOB_PGCHDR) {
        k->ph = WK_ACTL; k->left = 16; wk_at(k, 12);
    } else if (r->job == JOB_CELLS) {
        k->ph = WK_CELL; k->left = (k->nr_cells * 24u) & 0x1FFFu;
        k->bi = 0; k->wi = 0;
        wk_at(k, RD_R(R_CPBOFF) & 0xFFFFu);
    } else {                                    /* JOB_PTT */
        uint32_t ttu0 = RD_R(R_TTU0);
        k->ph = WK_PTT; k->left = (RD_R(R_NRPTT) * 4u) & 0x1FFFu;
        k->want = RD_R(R_WANT) & 0xFFFFu;
        k->sec = RD_R(R_PTTLBA) + ((ttu0 & 0x1FFFFFu) >> 11);
        k->off = ttu0 & 0x7FFu;
    }
}

#define WK_MOVED 1      /* the cursor moved: the rest of this word is not the walk's */
#define WK_GO    2      /* the job ended */
#define WK_NEWPH 4      /* a new phase starts at the next byte: reload k->i / k->left */

/* after the header (or the command table): the program map, or the GO */
FW_XMEM static int wk_pmap_or_go(rd_t *r)
{
    walk_t *k = &r->k;
    if (k->pmap_off != 0 && k->nr_pgm != 0 && k->dom != DOM_FP) {
        k->ph = WK_PMAP; k->i = 0; k->left = k->nr_pgm; wk_at(k, k->pmap_off);
        return WK_MOVED;
    }
    RD_GO = GO_NEXT; r->live = 0;
    return WK_GO;
}

/* A command's byte 7 (i = its index in the table walk): a PRE LinkPGCN names the 0-cell
 * follow's target; a cell command gets its FIXED bit (cmd_fixed) */
static inline __attribute__((always_inline)) void wk_cmd7(walk_t *k, uint32_t i, uint32_t b0,
                                                          uint32_t b1, uint32_t b6, uint32_t v)
{
    uint32_t c = (i >> 3) & 1023u;
    if (c < k->pre && b0 == 0x20u && (b1 & 15u) == 4u)
        RD_W(W_LINK) = (((b1 >> 4) & 7u) ? 0x10000u : 0u) | (b6 & 0x7Fu) << 8 | v;
    if (c >= k->cc_first && ((c - k->cc_first) & 1023u) < 255u)
        RD_W(W_FX) = (((c & 0xFFu) - (k->cc_first & 0xFFu) + 1u) & 0xFFu) << 8
                   | cmd_fixed(b0, b1, v);
}

/* A cell record's byte 11 (first_sector complete): the start, the running sums, the
 * title span's first sector, then the cellf strobe. Byte 23 (last_sector complete): the
 * still heuristic, the meta word, then the cell strobe. Shared by the byte walk (a record
 * that straddles a sector end) and wk_step's whole-record path. */
FW_XHOT static void wk_cell11(walk_t *k)
{
    uint32_t wi = k->wi, cat = k->rb.b[0 ^ 3], first = k->rb.w[2];
    uint32_t dur = pb_dur(k->pb, k->rb.b[7 ^ 3]);
    uint32_t bt = cat & 0x30u, bm = cat & 0xC0u;
    uint32_t sib = bt == 0x10u && bm >= 0x80u, bfirst = bt == 0x10u && bm == 0x40u;
    uint32_t start = wi == 0 ? 0u : sib ? k->blk_eltm.w : k->run_eltm.w;
    uint32_t secs = wi == 0 ? 0u : sib ? k->blk_secs : k->run_secs;
    uint32_t nrun;
    if (bfirst) {
        k->blk_eltm.w = wi == 0 ? 0u : k->run_eltm.w;
        k->blk_secs = wi == 0 ? 0u : k->run_secs;
    }
    if (wi == 0) { nrun = dur; k->run_eltm.w = k->rb.w[1]; }
    else if (sib) nrun = k->run_secs;
    else {
        uint32_t n = k->run_secs + dur;
        nrun = n > 35999u ? 35999u : n;
        bcd_time_add(k->run_eltm.b, k->run_eltm.b, k->rb.b + 4);   /* + playback_time */
    }
    k->run_secs = nrun;
    k->first = first;
    RD_W(W_CF_RBN) = first;
    RD_W(W_CF_ST) = start;
    RD_W(W_CF_SECS) = secs;
    RD_W(W_RUNSECS) = nrun;
    if (wi == 0 || first < k->tfirst) { k->tfirst = first; RD_W(W_TFIRST) = first; }
    if (wi == 0) RD_W(W_TSTART) = first;
    RD_W(W_CF_GO) = wi;
}
FW_XHOT static void wk_cell23(walk_t *k, uint32_t last)
{
    /* volatile: built with byte/halfword stores, not shifts (in registers GCC packs a
     * union with shift pairs, 16 cycles a bit-16 shift here) */
    volatile union { uint32_t w; uint8_t b[4]; uint16_t h[2]; } m, g;
    uint32_t wi = k->wi, lastr = k->rb.w[5], lv = k->rb.w[4];
    uint32_t still = k->rb.b[2 ^ 3], pb = k->pb, sz = lastr - k->first, hit = 0;
    if (lastr == lv && sz < 1024u && pb != 0) {
        uint32_t p2 = pb << 1, p32 = p2 << 4;       /* 30 * pb without a multiply */
        __asm__("" : "+r"(p2));
        hit = sz <= p32 - p2;
    }
    RD_W(W_CL_LAST) = lastr;
    if (wi == 0 || lastr > k->tlast) { k->tlast = lastr; RD_W(W_TLAST) = lastr; }
    RD_W(W_TEND) = lastr;
    RD_W(W_CL_LV) = lv;
    m.h[1] = (uint16_t)pb_dur(pb, k->rb.b[7 ^ 3]);
    m.b[1] = (uint8_t)(still ? still : hit ? (pb > 254u ? 254u : pb) : 0u);
    m.b[0] = k->rb.b[3 ^ 3];
    RD_W(W_CL_META) = m.w;
    /* [17] = the last cell: cell_count lands with this strobe, as it did with the
     * walker's last byte; [16] = the heuristic made it a still */
    g.b[0] = (uint8_t)wi;
    g.b[1] = k->rb.b[0 ^ 3];
    g.h[1] = (uint16_t)((last ? 2u : 0u) | (still == 0 && hit ? 1u : 0u));
    RD_W(W_CL_GO) = g.w;
    k->wi = (wi + 1u) & 0xFFu;
}

/* One byte at the cursor (already advanced past it): i is its index in the phase, last
 * whether it is the phase's last. Inlined into wk_step's loop, which keeps the index and
 * count in registers: as a call, its prologue and the struct traffic were ~60 % of a
 * walk's cycles (PC profile, 2026-12-26). A phase change writes k->i / k->left and says
 * so (WK_NEWPH, or WK_MOVED when the cursor moved too). */
static inline __attribute__((always_inline)) int wk_byte(rd_t *r, uint32_t ph, uint32_t v,
                                                         uint32_t i, uint32_t i8, uint32_t last)
{
    walk_t *k = &r->k;
    switch (ph) {
    case WK_ACTL:                                   /* 8 x u16 -> pgc_ctl 32..39 */
        if (i & 1u) {
            RD_W(W_CTL_D) = k->p1 << 8 | v;
            RD_W(W_CTL_A) = 32u + (i >> 1);
        } else k->p1 = v;
        if (last) { k->ph = WK_SUBP; k->i = 0; k->left = 128; return WK_NEWPH; }
        return 0;
    case WK_SUBP:                                   /* 32 x u32 -> pgc_ctl 0..31 */
        k->rb.b[(i & 3u) ^ 3u] = (uint8_t)v;
        if ((i & 3u) == 3u) { RD_W(W_CTL_D) = k->rb.w[0]; RD_W(W_CTL_A) = i >> 2; }
        if (last) { k->ph = WK_HDR; k->i = 0; k->left = 78; wk_at(k, 156); return WK_MOVED; }
        return 0;
    case WK_HDR:                                    /* PGC@156..233 */
        k->rb.b[i ^ 3u] = (uint8_t)v;
        if (i < 6u) RD_W(W_NAVB) = i << 8 | v;      /* next/prev/goup, a byte at a time */
        else if (i == 7u) RD_W(W_STILL) = v;
        else if (i >= 8u && i <= 71u && (i & 3u) == 3u && k->dom != DOM_FP) {
            RD_W(W_PAL_D) = k->rb.w[i >> 2];
            RD_W(W_PAL_A) = ((i >> 2) - 2u) & 15u;
        } else if (i == 73u) k->cmd_off = k->rb.w[18] >> 16;
        else if (i == 75u) k->pmap_off = k->rb.w[18] & 0xFFFFu;
        else if (i == 77u) {
            RD_W(W_CPBOFF) = k->rb.w[19] >> 16;
            if (k->cmd_off != 0) {
                k->ph = WK_CMDH; k->i = 0; k->left = 8; wk_at(k, k->cmd_off);
                return WK_MOVED;
            }
            RD_W(W_CMDNR) = 0;
            return wk_pmap_or_go(r);
        }
        return 0;
    case WK_CMDH: {                                 /* nr_pre, nr_post, nr_cell, last_byte */
        uint32_t s;
        k->rb.b[i ^ 3u] = (uint8_t)v;
        if (i != 7u) return 0;
        k->pre = k->rb.w[0] >> 16; k->post = k->rb.w[0] & 0xFFFFu;
        k->cellc = k->rb.w[1] >> 16;
        RD_W(W_CMDNR) = (k->cellc > 255u ? 255u : k->cellc) << 16
                      | (k->post > 255u ? 255u : k->post) << 8
                      | (k->pre > 255u ? 255u : k->pre);
        k->cc_first = ((k->pre & 1023u) + (k->post & 1023u)) & 1023u;
        s = (k->pre + k->post + k->cellc) & 0xFFFFu;    /* 16-bit, as the RTL compared */
        if (s == 0 || s > 511u) return wk_pmap_or_go(r);
        k->ph = WK_CMD; k->i = 0;
        k->left = (((k->pre & 1023u) + (k->post & 1023u) + (k->cellc & 1023u)) & 1023u) << 3;
        return WK_NEWPH;                            /* the commands follow at once */
    }
    case WK_CMD: {                                  /* every byte -> cmd_*; byte 7 decides */
        uint32_t j = i & 7u;
        RD_W(W_CMD) = (i8 & 0xFFF00u) | v;          /* i8 = i << 8, kept by wk_step */
        if (j == 0) k->b0 = v;
        else if (j == 1) k->b1 = v;
        else if (j == 6) k->b6 = v;
        else if (j == 7) wk_cmd7(k, i, k->b0, k->b1, k->b6, v);
        if (last) return wk_pmap_or_go(r);
        return 0;
    }
    case WK_PMAP:                                   /* program n -> its entry cell */
        RD_W(W_PM) = (i8 & 0x7F00u) | v;
        if (k->use_jcell && k->jpgn != 0 && v != 0 &&
            (i + 1u == k->jpgn || (k->jpgn == 0xFFu && last)))
            RD_W(W_JCELL) = (v - 1u) & 0xFFu;
        if (last) { RD_GO = GO_NEXT; r->live = 0; return WK_GO; }
        return 0;
    /* The cell record (24 B): category@0, still@2, cmd_nr@3, playback_time@4..7 (BCD
     * dvd_time with rate|frames), first_sector@8, last_vobu_start@16, last_sector@20.
     * First_sector completes at byte 11 (cell_first/cell_start strobe), the rest at 23.
     * These notes moved here with the walk from the reader's cell block.
     *
     * ★ A MULTI-ANGLE BLOCK OCCUPIES ONE SLOT ON THE TIMELINE, NOT N. A sibling angle
     * cell (block_type 1, block_mode 2 IN or 3 LAST) is an alternative rendering of the
     * block first cell's span, so it inherits that cell's start (blk_eltm/blk_secs,
     * latched at the block-first cell) and adds nothing to the running total. Measured
     * on "Grave of the Fireflies" (VTS_01 PGC1, 13 two-angle pairs): summing every cell
     * ran the clock to 2:58:45 on a 1:30:03 title, and seek_time's nearest-at-or-below
     * pick landed on a sibling and published 8:00 (the field report "+8 minutes when
     * seeking during the beginning chapter"). ⚠ Publishing the running total for a
     * sibling instead was the first cut of that fix: it hands the sibling the NEXT
     * block's start and froze the preview clock at one chapter's length
     * (iso_reader_angle_tb TEST F).
     *
     * The running start is a BCD prefix sum (bcd_time_add, rate-aware frame carry, so
     * truncation cannot accumulate), self-initialising at cell 0; run_secs is its binary
     * twin, saturating at the 9:59:59 C_PBTM maximum, updated at the same byte.
     *
     * The stored duration rounds the frame field to the nearest second (pb_dur):
     * interactive discs author short screens as "N s + (fps-1) frames". Weakest Link's
     * 1 s + 24 f reveal screens truncated to 1 s fell under RESID_MIN and flashed by
     * (docs/dvd_nav.md "Authored cell duration"). Rate 01 = 25 fps, anything else takes
     * the 30 fps threshold. pb (whole seconds, truncated) stays the heuristic's input,
     * in lockstep with tools/iso_nav_check.py.
     *
     * The still heuristic is libdvdnav's (vm.c get_current_position): a still authored
     * with still_time 0 and signalled only by a playback_time longer than its content
     * (last_sector == last_vobu_start, < 1024 sectors, <= 30 sectors a second). It
     * clamps to 254 (255 is the indefinite hold); the heur flag (meta[16]) lets the
     * timed-still load use the full 16-bit duration. */
    case WK_CELL: {
        uint32_t bi = k->bi;
        k->rb.b[bi ^ 3u] = (uint8_t)v;
        k->bi = bi == 23u ? 0u : bi + 1u;
        if (bi == 6u) k->pb = bcd_secs(k->rb.b[4 ^ 3], k->rb.b[5 ^ 3], v);
        else if (bi == 11u) wk_cell11(k);
        else if (bi == 23u) wk_cell23(k, last);
        if (last) { RD_GO = GO_NEXT; r->live = 0; return WK_GO; }
        return 0;
    }
    case WK_PTT:                                    /* {pgcn hi, lo, -, pgn} */
        k->rb.b[(i & 3u) ^ 3u] = (uint8_t)v;
        if ((i & 3u) == 3u) {
            uint32_t pgcn = k->rb.w[0] >> 16;
            RD_W(W_PTT_A) = (i >> 2) & 0x3FFu;
            RD_W(W_PTT_D) = pgcn << 8 | v;
            if (pgcn == k->want) RD_W(W_PTT_HIT) = 1u;
        }
        if (last) { RD_GO = GO_NEXT; r->live = 0; return WK_GO; }
        return 0;
    }
    return 0;
}

/* The byte walk, one window word: the phase's state from k and back. Every phase takes
 * this path; the cell table and the command table take it only for a record that
 * straddles a sector end (wk_cell_rec / wk_cmd_rec take the rest whole). wk_byte is
 * inlined here, which makes this ~3.5 KB: it is FW_XMEM, outside the hot set. */
FW_XMEM static int wk_word(rd_t *r)
{
    walk_t *k = &r->k;
    uint32_t ph = k->ph, i = k->i, i8 = k->i8, left = k->left, off = k->off, sec = k->sec;
    union { uint32_t w; uint8_t b[4]; } t;
    uint32_t n, j;
    t.w = RD_PBU(off);
    n = 2048u - off; if (n > 4u) n = 4u;
    for (j = 0; j < n; j++) {
        int rc;
        if (off == 2047u) { off = 0; sec++; } else off++;
        rc = wk_byte(r, ph, t.b[j], i, i8, left == 1u);
        i++; i8 += 256u; left--;
        if (rc) {
            if (rc == WK_GO) return 1;
            ph = k->ph; i = k->i; i8 = i << 8; left = k->left;
            if (rc == WK_MOVED) { off = k->off; sec = k->sec; break; }   /* wk_at */
        }
    }
    k->ph = (uint8_t)ph; k->i = i; k->i8 = i8; k->left = left; k->off = off; k->sec = sec;
    return 0;
}

/* PGC@12..233 whole when it lies inside the resident sector (it is contiguous: ACTL@12,
 * SUBP@28, the header@156): the same writes in the same order as the byte walk's ACTL,
 * SUBP and HDR phases, then its hand-over to the command table or the program map. Reads
 * 224 bytes (the header's last word whole). 1: the job ended. */
FW_XMEM static int wk_hdr_rec(rd_t *r)
{
    walk_t *k = &r->k;
    volatile union { uint32_t w; uint8_t b[4]; uint16_t h[2]; } q, t;
    uint8_t *b = k->rb.b;
    uint32_t off = k->off, j, n, a;
    for (j = 0, n = 32u; j < 16u; j += 2u, n++) {   /* ACTL: 8 x BE u16 -> pgc_ctl 32..39 */
        q.w = RD_PBU(off + j);
        t.b[1] = q.b[0]; t.b[0] = q.b[1];
        RD_W(W_CTL_D) = t.h[0];
        RD_W(W_CTL_A) = n;
    }
    for (n = 0; j < 144u; j += 4u, n++) {          /* SUBP: 32 x BE u32 -> pgc_ctl 0..31 */
        q.w = RD_PBU(off + j);
        t.b[3] = q.b[0]; t.b[2] = q.b[1]; t.b[1] = q.b[2]; t.b[0] = q.b[3];
        RD_W(W_CTL_D) = t.w;
        RD_W(W_CTL_A) = n;
    }
    for (j = 0; j < 80u; j += 4u) {                 /* the header, byte i at b[i ^ 3] */
        q.w = RD_PBU(off + 144u + j);
        b[j + 3u] = q.b[0]; b[j + 2u] = q.b[1]; b[j + 1u] = q.b[2]; b[j] = q.b[3];
    }
    for (j = 0, a = 0; j < 6u; j++, a += 256u)       /* next/prev/goup, a byte at a time */
        RD_W(W_NAVB) = a | b[j ^ 3u];
    RD_W(W_STILL) = b[7 ^ 3];
    if (k->dom != DOM_FP)
        for (j = 2; j < 18u; j++) { RD_W(W_PAL_D) = k->rb.w[j]; RD_W(W_PAL_A) = j - 2u; }
    k->cmd_off = k->rb.h[37];                       /* @228 */
    k->pmap_off = k->rb.h[36];                      /* @230 */
    RD_W(W_CPBOFF) = k->rb.h[39];                   /* @232 */
    if (k->cmd_off != 0) {
        k->ph = WK_CMDH; k->i = 0; k->i8 = 0; k->left = 8; wk_at(k, k->cmd_off);
        return 0;
    }
    RD_W(W_CMDNR) = 0;
    if (wk_pmap_or_go(r) == WK_GO) return 1;
    k->i8 = 0;
    return 0;
}

/* The program map whole when it lies inside the resident sector: it is the walk's last
 * phase, so this always ends the job. */
FW_XMEM static int wk_pmap_rec(rd_t *r)
{
    walk_t *k = &r->k;
    uint32_t off = k->off, n = k->left, i, a = k->i8, v;
    for (i = k->i; n != 0; i++, a += 256u, n--) {
        v = RD_PBU(off++) & 0xFFu;
        RD_W(W_PM) = (a & 0x7F00u) | v;
        if (k->use_jcell && k->jpgn != 0 && v != 0 &&
            (i + 1u == k->jpgn || (k->jpgn == 0xFFu && n == 1u)))
            RD_W(W_JCELL) = (v - 1u) & 0xFFu;
    }
    RD_GO = GO_NEXT; r->live = 0;
    return 1;
}

/* A whole cell record inside the resident sector: no READ can fall inside it, so firing
 * byte 11's then byte 23's events is the byte walk's own order. Bytes arrive as window
 * words, scattered through a volatile buffer (stores, not shifts). 1: the job ended. */
FW_XHOT static int wk_cell_rec(rd_t *r)
{
    walk_t *k = &r->k;
    volatile union { uint32_t w; uint8_t b[4]; } q;
    uint8_t *b = k->rb.b;
    uint32_t off = k->off, j, last = k->left == 24u;
    for (j = 0; j < 24u; j += 4u) {                 /* byte i at b[i ^ 3] */
        q.w = RD_PBU(off + j);
        b[j + 3u] = q.b[0]; b[j + 2u] = q.b[1]; b[j + 1u] = q.b[2]; b[j] = q.b[3];
    }
    k->pb = bcd_secs(b[4 ^ 3], b[5 ^ 3], b[6 ^ 3]);
    wk_cell11(k);
    wk_cell23(k, last);
    if (last) { RD_GO = GO_NEXT; r->live = 0; return 1; }
    off += 24u; if (off == 2048u) { off = 0; k->sec++; }
    k->off = off; k->i += 24u; k->i8 += 24u * 256u; k->left -= 24u;
    return 0;
}

/* A whole command inside the resident sector: its eight cmd_* strobes in byte order, then
 * byte 7's decision, as the byte walk fires them. 1: the job ended. */
FW_XHOT static int wk_cmd_rec(rd_t *r)
{
    walk_t *k = &r->k;
    uint32_t off = k->off, a = k->i8 & 0xFFF00u, a2, j, b0, b1, b6, v;
    b0 = RD_PBU(off) & 0xFFu;
    RD_W(W_CMD) = a | b0;
    b1 = RD_PBU(off + 1u) & 0xFFu;
    RD_W(W_CMD) = (a + 0x100u) | b1;
    for (j = 2, a2 = a + 0x200u; j < 6u; j++, a2 += 256u)
        RD_W(W_CMD) = a2 | (RD_PBU(off + j) & 0xFFu);
    b6 = RD_PBU(off + 6u) & 0xFFu;
    RD_W(W_CMD) = (a + 0x600u) | b6;
    v = RD_PBU(off + 7u) & 0xFFu;
    RD_W(W_CMD) = (a + 0x700u) | v;
    k->b0 = b0; k->b1 = b1; k->b6 = b6;
    wk_cmd7(k, k->i + 7u, b0, b1, b6, v);
    off += 8u; if (off == 2048u) { off = 0; k->sec++; }
    k->off = off; k->i += 8u; k->i8 += 8u * 256u; k->left -= 8u;
    if (k->left == 0) {
        if (wk_pmap_or_go(r) == WK_GO) return 1;
        k->i8 = k->i << 8;                          /* the program map (wk_at moved k) */
    }
    return 0;
}

/* A slice of the walk: records and words while the cycle budget lasts. A cell record or a
 * command that lies inside the resident sector is taken whole; everything else goes a word
 * at a time. Measured on iso_reader_pgcmax_tb (255 cells, 511 commands): see
 * docs/firmware_model.md §4e. */
FW_XHOT static void wk_step(rd_t *r)
{
    walk_t *k = &r->k;
    for (;;) {
        uint32_t off = k->off;
        if (k->sec != k->pbs) {                     /* S_WALK_RD's refill */
            RD_READ = k->sec; k->pbs = k->sec;
            return;
        }
        if (k->ph == WK_ACTL && k->i == 0 && off <= 2048u - 224u) {
            if (wk_hdr_rec(r)) return;
        } else if (k->ph == WK_PMAP && k->left != 0 && off + k->left <= 2048u) {
            if (wk_pmap_rec(r)) return;
        } else if (k->ph == WK_CELL && k->bi == 0 && k->left >= 24u && off <= 2048u - 24u) {
            if (wk_cell_rec(r)) return;
        } else if (k->ph == WK_CMD && (k->i & 7u) == 0 && k->left >= 8u && off <= 2048u - 8u) {
            if (wk_cmd_rec(r)) return;
        } else if (wk_word(r)) return;
        if (FW_CYCLES - r->t0 > RD_SLICE) return;
    }
}
