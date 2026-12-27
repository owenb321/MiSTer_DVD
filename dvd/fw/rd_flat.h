/* rd_flat.h -- a plain .mpg/.VOB's exact running time (docs/firmware_model.md 4q, phase 6 job 4).
 *
 * The specification is main/support/dvd/dvd_flat.cpp: the earliest PTS at the head and the
 * latest at the tail give the running time, three samples inside must agree with it to a
 * quarter (a file whose clock restarts is not timed at all), and the rate goes out as a
 * one-entry track table of kind 3, which dvd/lin_rate.sv's successor uses from the first frame.
 *
 * What differs: the reads. Main takes 256 KB at each end and 64 KB per sample. Here each end
 * stops after FL_ENOUGH stamps, because B-pictures put the earliest and the latest within that
 * many pictures of the ends, and a sample at its first. So a mount reads tens of sectors. And
 * a packet's payload is stepped over by its length, where Main looks at every byte.
 * And the file is recognised by its first bytes, a pack header, not by its name.
 *
 * The table is Main's when Main sent one (toc_store.sv refuses ours then), and the probe stops
 * as soon as it sees it.
 */
#pragma once
#define FL_WIN    128u                         /* sectors looked at, at most, at each end */
#define FL_SAMPLE 32u                          /* and per sample inside */
#define FL_CHUNK  16u                          /* the tail is searched backwards this much at a time */
#define FL_ENOUGH 6u
#define FL_CARRY  32u                          /* a header may cross a sector end: its longest form is 29 */
#define FL_MASK   0x1FFFFFFFFull
#define FL_HALF   0x100000000ull

typedef struct {
    uint32_t carry[FL_CARRY / 4];              /* the last bytes of the sector before */
    uint32_t have, sid, n;                     /* sid: the first video stream seen; n: stamps taken */
    uint32_t frame, known;                     /* the frame period, and whether a header gave it */
    uint64_t first, start, last;               /* first: this scan's first; start: the earliest at the head */
    uint32_t tail;                             /* 1: keep the latest after start; 0: the earliest */
} flat_t;
static flat_t fl;

#ifndef FW_HOST
FW_XMEM static int fl_taken(void) { return (FW_IN(IN_TOC_HDR) & TOC_H_VALID) != 0; }
#endif
/* a byte / an unaligned word of the scan's window: o < 0 is the sector before */
FW_XMEM static uint32_t fl8(int o) { return o < 0 ? ((const uint8_t *)fl.carry)[o + (int)FL_CARRY] : PB8(o); }

/* 33 bits around three marker bits, as in dvd_flat.cpp's read_pts */
FW_XMEM static void fl_pts(int o, uint32_t sid)
{
    uint32_t b0 = fl8(o), b2 = fl8(o + 2), b4 = fl8(o + 4);
    uint64_t v;
    if ((b0 & 0xE0u) != 0x20u || !(b0 & b2 & b4 & 1u)) return;
    v = (uint64_t)(b0 >> 3 & 1u) << 32 |
        ((b0 >> 1 & 3u) << 30 | fl8(o + 1) << 22 | (b2 >> 1) << 15 | fl8(o + 3) << 7 | b4 >> 1);
    fl.sid = sid;
    if (!fl.n++) fl.first = v;
    if (fl.tail) {
        uint64_t d = (v - fl.start) & FL_MASK;
        if (d < FL_HALF && d > fl.last) fl.last = d;        /* else before the start: not the end */
    } else if (fl.n == 1u || ((v - fl.start) & FL_MASK) >= FL_HALF) fl.start = v;
}
/* a start code at o: a sequence header's frame rate, or a video packet's PTS. Returns where to
 * look next: past a packet, but not past its sector, so one false code costs one sector at most.
 * A video packet is looked into only until the frame rate is known. */
FW_XMEM static void fl_pes(int o, uint32_t c);
FW_XMEM static int fl_code(int o, uint32_t c)
{
    static const uint16_t k_frame[9] __attribute__((section(".xtext.str"))) =
        { 0, 3754, 3750, 3600, 3003, 3000, 1800, 1502, 1500 };
    if (c == 0xB3u) {
        uint32_t k = fl8(o + 7) & 15u;
        if (k && k < 9u) { fl.frame = k_frame[k]; fl.known = 1; }
    }
    if (c < 0xBCu || c > 0xEFu) return o + 3;               /* no packet: a pack, a picture */
    if ((c & 0xF0u) == 0xE0u) { fl_pes(o, c); if (!fl.known) return o + 6; }
    return o + 6 + (int)(fl8(o + 4) << 8 | fl8(o + 5));
}
FW_XMEM static void fl_pes(int o, uint32_t c)
{
    uint32_t b, k;
    if (fl.sid && c != fl.sid) return;
    o += 6;
    b = fl8(o);
    if ((b & 0xC0u) == 0x80u) { if (fl8(o + 1) & 0x80u) fl_pts(o + 3, c); return; }
    for (k = 0; b == 0xFFu && k < 16u; k++) b = fl8(++o);   /* MPEG-1: stuffing, a buffer size */
    if ((b & 0xC0u) == 0x40u) o += 2;
    fl_pts(o, c);
}
/* The sectors lba..lba+n, until enough stamps. 0: unreadable, or Main's table has arrived */
FW_XMEM static int fl_scan(uint32_t lba, uint32_t n, uint32_t enough)
{
    fl.have = 0;
    for (; n; n--, lba++) {
        int o = fl.have ? -(int)FL_CARRY : 0, stop = 256;
        uint32_t i, w;
        if (fl_taken() || !uv_rd(lba)) return 0;
        while (o < 2048 - (int)FL_CARRY) {
            if (o >= stop) { stop += 256; uv_poll(); }
            if (o < 0) w = fl8(o) | fl8(o + 1) << 8 | fl8(o + 2) << 16 | fl8(o + 3) << 24;
            else {                                          /* the hot loop: most bytes end here */
                while (((w = PB32(o)) & 0xFF0000u) > 0x10000u && o < stop) o += 3;
                if (o >= 2048 - (int)FL_CARRY) break;
            }
            if ((w & 0xFF0000u) > 0x10000u) { o += 3; continue; }   /* byte 2 is in no start code's first three */
            if ((w & 0xFFFFFFu) == 0x010000u) { o = fl_code(o, w >> 24); continue; }
            o++;
        }
        for (i = 0; i < FL_CARRY / 4; i++) fl.carry[i] = PB32(2048u - FL_CARRY + 4u * i);
        fl.have = 1;
        if (fl.n >= enough) return 1;
        uv_poll();
    }
    return 1;
}
/* blocks: the file's length, rounded up. Returns its rate in blocks per 10 s, 0: not timed */
FW_XMEM static uint32_t fl_rate(uint32_t blocks)
{
    uint32_t win = blocks < FL_WIN ? blocks : FL_WIN, at, s;
    uint64_t dur;
    fl.sid = fl.n = fl.tail = fl.known = 0; fl.frame = 3003u; fl.start = fl.last = 0;
    if (!fl_scan(0, win, FL_ENOUGH) || !fl.n) return 0;
    fl.tail = 1; fl.n = 0; fl.sid = 0;
    for (at = 0; at < win && fl.n < FL_ENOUGH; ) {          /* 16 sectors, then the 16 before them */
        uint32_t c = win - at < FL_CHUNK ? win - at : FL_CHUNK;
        at += c;
        if (!fl_scan(blocks - at, c, 0xFFFFFFFFu)) return 0;
    }
    if (!fl.last) return 0;
    dur = fl.last + fl.frame;
    if (blocks > 4u * FL_WIN)                               /* does the clock run straight through? */
        for (s = 1; s <= 3u; s++) {
            uint64_t t, pred = (dur >> 2) * s;
            fl.n = 0; fl.sid = 0;
            if (!fl_scan((blocks >> 2) * s, FL_SAMPLE, 1)) return 0;
            if (!fl.n) continue;
            t = (fl.first - fl.start) & FL_MASK;
            if ((t > pred ? t - pred : pred - t) > dur >> 2) return 0;
        }
    if (dur >> 32) { dur >>= 1; blocks >>= 1; }             /* past 13 hours: a rate is a ratio */
    return dur >> 32 ? 0u : vr_blk10(blocks, (uint32_t)dur);
}
FW_XMEM static void fl_open(uint32_t blocks)
{
    uint32_t r = fl_rate(blocks);
    if (!r) return;                                         /* the clock measures as it plays */
    uv_w(W_TOC_START, 0u);
    uv_w(W_TOC_ENT, 1u << 26 | r << 10);
    uv_w(W_TOC_TOT, blocks);
    uv_w(W_TOC_GO, 3u << 12 | 1u);                          /* kind 3: a rate, no stops */
}

#ifndef FW_HOST
FW_XMEM static void fl_co(void)
{
    fl_open(uv.total);
    vr.res = VR_NOT;
    for (;;) co_yield();
}
/* JOB_MOUNT, a program stream: one turn of the probe, then the flat path as ever */
FW_XMEM static void fl_step(rd_t *r, int first)
{
    vr_t0 = r->t0;
    if (first) {
        uint32_t lo = RD_R(R_SIZE_LO), hi = RD_R(R_SIZE_HI);
        uv.total = (hi << 21) + (lo >> 11) + ((lo & 2047u) != 0);   /* the last sector may be short */
        uv.res = 0;
        vr.res = VR_BUSY;
        co_start(fl_co);
    }
    if (!co_resume()) { RD_W(W_FAULT) = 1u; vr.res = VR_NOT; }
    if (vr.res == VR_BUSY) return;
    RD_GO = GO_FLAT;
    r->live = 0;
}
#endif
