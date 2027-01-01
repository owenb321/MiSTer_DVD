/* hli.h -- the disc menus' buttons (docs/firmware_model.md 4n): which authored HLI is on
 * screen, which button is selected, and what fires.
 *
 * A port of dvd/nav_pci.sv's decisions as they stood on 2026-12-26 (kept as
 * bench/dvd/ref/nav_pci_hw.sv, bench/dvd/fw_hli_tb.sv's oracle), rule for rule. The RTL's
 * comments hold the disc and the hardware round behind each rule; the names here are its names.
 * dvd/nav_pci.sv keeps the capture, the commit latch, the latched inputs and the output
 * registers, and this file sees them through fw_io's third window.
 *
 * In one paragraph: the parse front runs a VBUF depth ahead of the screen, so a parsed HLI waits
 * in a PENDING slot (two of them, for a disc that authors a sequence of windows) until the
 * presentation clock reaches its start. A clock that cannot be trusted (a menu hop that kept the
 * buffer, a timeline that restarted) cannot schedule anything, and then the menu settling, or a
 * one second timer, promotes instead. The selection persists across HLIs, as SPRM8 does.
 *
 * Runs from DDR3 (.xtext), once a pass. HLI_HOST (tools/hli_host.c) compiles the same code
 * natively, as a coroutine on the same window, for the benches whose clock is compressed. */
#pragma once
#include <stdint.h>

#ifndef HLI_HOST
#define HL_R(a)      (*(volatile uint32_t *)(0x20008000u + (a)))
#define HL_W(a, v)   (*(volatile uint32_t *)(0x20008000u + (a)) = (v))
#define FW_XHLI      __attribute__((section(".xtext.hli")))
#define FW_XHLIN     __attribute__((noinline, section(".xtext.hli")))
#endif

/* the window's registers (nav_pci.sv; +0x0000..+0x0EFF is the store) */
#define HR_STAT      0x2000u
#define HR_STC       0x2004u
#define HR_CM_STC    0x2008u
#define HR_VALS      0x200Cu               /* {hl_btnn, numpad, forced} x 6 bits */
#define HW_ACK       0x2000u
#define HW_TAKE      0x2004u
#define HW_X         0x2008u
#define HW_Y         0x200Cu
#define HW_COLI      0x2010u
#define HW_CMD_HI    0x2014u
#define HW_CMD_LO    0x2018u
#define HW_TRC       0x201Cu
#define HW_STATE     0x2020u
#define HW_CLAIM     0x2024u
#define HW_VPTM      0x2028u

#define HS_UP        0x001u                /* STAT: latched inputs, cleared through ACK */
#define HS_DN        0x002u
#define HS_LF        0x004u
#define HS_RT        0x008u
#define HS_ACT       0x010u
#define HS_NUM       0x020u
#define HS_FORCE     0x040u
/* (while a commit waits, these two are only what came BEFORE it: the shell holds the rest) */
#define HS_RA        0x080u                /* the clock re-anchored */
#define HS_SETTLED   0x100u                /* the menu parked */
#define HS_CM        0x400u                /* a commit waits */
#define HS_LIVE      0x2000u
#define HS_FRESH     0x4000u
#define HS_KEEP      0x8000u
#define HS_DISP(s)   ((s) >> 17 & 7u)      /* {disp_mode, disp_wide} */
#define HS_BANK(s)   ((s) >> 20 & 7u)
#define HS_FILL(s)   ((s) >> 23 & 7u)
#define HS_OWN       0x80000000u

#define HP_ACT       0x010000u             /* STATE's pulses */
#define HP_ARM       0x020000u
#define HP_MOVE      0x040000u
#define HP_RJ        0x080000u
#define HP_RJ_OK     0x100000u
#define HP_FB        0x200000u
#define HP_LOAD      0x400000u             /* nothing: a button to load and no pulse */

/* Times in 90 kHz ticks (T) or clk_sys cycles (C). The reasons are nav_pci_hw.sv's. */
#ifndef HLI_FALLBACK
#define HLI_FALLBACK 27000000u             /* C: PROMOTE_FALLBACK, ~1 s */
#endif
#define HLI_HORIZON  360000u               /* T: FUTURE_HORIZON, 4 s */
#define HLI_RJ_TOL   9000                  /* T: RJ_TOL, 0.1 s behind */
#define HLI_RJ_WAIT  4095u                 /* C: the new clock has crossed into clk_sys */
#ifndef HLI_FLASH
#define HLI_FLASH    0xFFFFFFu             /* C: the ACT colour, ~0.62 s */
#endif
#define HLI_RESTART  63000                 /* T: a start 0.7 s back is a timeline restart */

typedef struct {                           /* an HLI waiting for its window */
    uint32_t sptm;                         /* (two words: a copy is not a memcpy call) */
    uint32_t v : 1, bank : 3, ss : 2, ns : 6, pre : 1, forever : 1;
} hli_slot_t;
typedef struct {
    hli_slot_t nxt, nx2;                   /* the head, and one strictly later */
    uint32_t off_sptm, h_sptm;             /* the parked disarm; the window on screen */
    uint32_t last, age, rj_t0, act_t0;
    uint32_t cs;                           /* the last commit's STC, while just */
    uint32_t todo;                         /* STATE's pulses for a promotion whose button is not loaded yet */
    uint32_t coli_sel, coli_act;
    uint8_t off_v, settled_seen, coherent, rj_on, act_on, just, judged;
    uint8_t armed, bank, ns, forever, sel; /* the HLI on screen, the selection */
    uint8_t grp, disp, act_mode, link[4];  /* the fetched button; the display its group is for */
} hli_t;

/* A bank, and the big-endian word that holds PCI byte n < 0x300 of it. vobu_s_ptm is kept at
 * 0x4C. ⚠ SPEED (4n): this CPU shifts a bit a cycle and a line of DDR3 code costs ~38, so
 * fields come out of memory as halfwords and bytes (HL_H, HL_B), or by the window's wiring
 * (HW_X, HW_Y), not by shifting. */
typedef uint32_t hl_base_t;
static inline hl_base_t hl_bank(uint32_t bank) { return ((bank << 1) + bank) << 8; }
#define HL_P(b, n)      HL_R((b) + ((n) & ~3u))
/* halfword k / byte k of big-endian words held in memory */
#define HL_H(a, k)      (((const hl_half *)(a))[(k) ^ 1u])
#define HL_B(a, k)      (((const uint8_t *)(a))[(k) ^ 3u])
typedef uint16_t __attribute__((may_alias)) hl_half;
typedef uint32_t __attribute__((may_alias)) hl_word;

FW_XHLIN static void hl_state(const hli_t *h, uint32_t pulses)
{
    uint32_t pend = (h->nxt.v && h->nxt.ns) || (h->nx2.v && h->nx2.ns);
    uint32_t seen = (h->nxt.v && h->nxt.ns > 1u) || (h->armed && h->ns > 1u);
    HL_W(HW_STATE, h->sel | (uint32_t)h->ns << 6 | (uint32_t)h->armed << 12 | pend << 13 | seen << 14 | pulses);
}

/* The button group for this display (BUTTON GROUPS BY DISPLAY MODE): the first of the 1..3
 * authored whose type matches, else group 1. */
FW_XHLI static uint32_t hl_group(hl_base_t b, uint32_t disp, uint32_t *grns)
{
    uint32_t w = HL_P(b, 0x6C), a = HL_B(&w, 2), c = HL_B(&w, 3), n = a >> 4 & 3u;
    uint32_t want = !(disp & 1u) ? 0u : disp < 2u ? 1u : disp < 4u ? 2u : disp < 6u ? 4u : 1u;
    *grns = n;
    if (n < 2u) return 0;                        /* one group: it, or the fallback, which is it */
    if (want ? (a & want) : !(a & 7u)) return 0;
    a = c >> 4;
    if (want ? (a & want) : !(a & 7u)) return 1;
    if (n == 3u && (want ? (c & want) : !(c & 7u))) return 2;
    return 0;
}

/* Load the selected button: rectangle, links, auto-action, command and its colour pair. */
FW_XHLIN static void hl_fetch(hli_t *h, uint32_t disp)
{
    hl_base_t b = hl_bank(h->bank);
    uint32_t grns, g = hl_group(b, disp, &grns), a[5], n = h->sel - 1u;
    uint32_t p = 0x8Eu + (n << 4) + (n << 1);    /* 18 bytes a button */
    const hl_half *r;
    if (g) { n = grns == 2u ? 324u : 216u; p += n; if (g == 2u) p += n; }
    h->grp = (uint8_t)g; h->disp = (uint8_t)disp;
    for (uint32_t i = 0, q = p; i < 5; i++, q += 4u)     /* 0x300 on: the page 0 no HLI uses */
        a[i] = HL_P(b, q >= 0x300u ? q - 0x300u : q);
    r = (const hl_half *)a + (p & 2u ? 1 : 0);           /* the record starts at an even byte: */
#define HL_RH(k)  (*(const hl_half *)((uintptr_t)(r + (k)) ^ 2u))   /* its halfword k */
    uint32_t h0 = HL_RH(0), h1 = HL_RH(1), h3 = HL_RH(3), h4 = HL_RH(4);
    /* {coln[1:0], x1[9:0], 00, x2[9:0]}, {mode[1:0], y1[9:0], 00, y2[9:0]}, up, dn, lf, rt, cmd[8] */
    HL_W(HW_X, h0 << 16 | h1);
    HL_W(HW_Y, h1 << 16 | HL_RH(2));
    h->act_mode = (uint8_t)(h1 & 0xC0u);
    h->link[0] = h3 >> 8 & 0x3fu; h->link[1] = h3 & 0x3fu;
    h->link[2] = h4 >> 8 & 0x3fu; h->link[3] = h4 & 0x3fu;
    HL_W(HW_CMD_HI, (uint32_t)HL_RH(5) << 16 | HL_RH(6));
    HL_W(HW_CMD_LO, (uint32_t)HL_RH(7) << 16 | HL_RH(8));
    p = 0x74u;                                   /* 0x76, 0x7E, 0x86; colour 0 is authored, and means 1 */
    if (h0 & 0x8000u) p += h0 & 0x4000u ? 16u : 8u;
    a[0] = HL_P(b, p); a[1] = HL_P(b, p + 4u); a[2] = HL_P(b, p + 8u);
    h->coli_sel = (uint32_t)HL_H(a, 1) << 16 | HL_H(a, 2);
    h->coli_act = (uint32_t)HL_H(a, 3) << 16 | HL_H(a, 4);
    HL_W(HW_COLI, h->act_on ? h->coli_act : h->coli_sel);
}

FW_XHLIN static void hl_fire(hli_t *h, uint32_t now)
{
    h->act_on = 1; h->act_t0 = now;
    HL_W(HW_COLI, h->coli_act);
    hl_state(h, HP_ACT);
}

FW_XHLI static void hl_select(hli_t *h, uint32_t b, uint32_t disp) { h->sel = (uint8_t)b; hl_fetch(h, disp); }

/* the keys, against the menu on screen */
FW_XHLIN static void hl_keys(hli_t *h, uint32_t st, uint32_t now)
{
    uint32_t vals = HL_R(HR_VALS);
    if (h->armed) {
        uint32_t to = 0;
        if (st & HS_ACT) hl_fire(h, now);        /* the button that was selected */
        for (uint32_t i = 0; i < 4; i++) {       /* up, down, left, right: a later one wins */
            uint32_t l = h->link[i];             /* 0 and out of range: stay */
            if ((st >> i & 1u) && l && l <= h->ns && l != h->sel) to = l;
        }
        if (to) {
            hl_select(h, to, HS_DISP(st));
            hl_state(h, HP_MOVE);
            if (h->act_mode == 0x40u) hl_fire(h, now);   /* auto-action: arriving fires it */
        }
    }
    if (st & HS_FORCE) {                         /* the VM: SetHL_BTNN, a link's button */
        uint32_t f = vals & 0x3fu;
        if (!h->armed) h->sel = (uint8_t)f;      /* kept for the next HLI */
        else if (f <= h->ns) hl_select(h, f, HS_DISP(st));
        hl_state(h, 0);
    }
    if (st & HS_NUM) {                           /* a digit: select and activate */
        uint32_t n = vals >> 6 & 0x3fu;
        if (h->armed && n && n <= h->ns) { hl_select(h, n, HS_DISP(st)); hl_fire(h, now); }
    }
}

FW_XHLI static void hl_reanchor(hli_t *h, uint32_t now) { h->coherent = 0; h->rj_on = 1; h->rj_t0 = now; }

/* The scheduled path needs a clock the pending HLI was authored against. */
FW_XHLI static uint32_t hl_trusted(const hli_t *h, uint32_t st)
{
    return ((st & HS_FRESH) || h->settled_seen) && h->coherent;
}
FW_XHLI static uint32_t hl_sched(const hli_t *h, uint32_t st, uint32_t stc)
{
    return h->nxt.v && h->nxt.pre && (int32_t)(stc - h->nxt.sptm) >= 0 && hl_trusted(h, st);
}
/* an early commit waiting for its own window is not stuck (within the horizon) */
FW_XHLI static uint32_t hl_future(const hli_t *h, uint32_t st, uint32_t stc)
{
    return hl_trusted(h, st) && h->nxt.pre && (int32_t)(stc - h->nxt.sptm) < 0
        && h->nxt.sptm - stc < HLI_HORIZON;
}

/* waiting with nothing to wait for: the fallback timer's time */
FW_XHLI static uint32_t hl_stuck(const hli_t *h, uint32_t st, uint32_t stc)
{
    return h->nxt.v && h->nxt.ns && (st & HS_LIVE) && !hl_sched(h, st, stc) && !hl_future(h, st, stc);
}

FW_XHLI static void hl_disarm(hli_t *h) { h->armed = 0; h->forever = 0; }

/* the head comes on screen */
FW_XHLIN static void hl_promote(hli_t *h, uint32_t st, uint32_t pulses)
{
    hli_slot_t n = h->nxt;
    uint32_t was = h->armed;
    h->nxt = h->nx2; h->nx2.v = 0;
    h->age = 0;
    HL_W(HW_TRC, n.sptm);
    if (!n.ns) { hl_disarm(h); hl_state(h, pulses); return; }
    h->armed = 1; h->bank = (uint8_t)n.bank; h->ns = (uint8_t)n.ns; h->forever = (uint8_t)n.forever;
    h->h_sptm = n.sptm;
    uint32_t w = HL_P(hl_bank(n.bank), 0x74), fosl = HL_B(&w, 0) & 0x3fu, foac = n.ss == 1u ? HL_B(&w, 1) & 0x3fu : 0u;
    if ((st & HS_KEEP) && h->sel && h->sel <= n.ns)
        ;                                        /* a restore's button stands */
    else if (fosl && fosl <= n.ns && (!was || n.ss == 1u))
        h->sel = (uint8_t)fosl;                  /* forced select, on a NEW HLI only */
    else if (!h->sel || h->sel > n.ns)
        h->sel = 1;
    if (foac && foac <= n.ns) h->sel = (uint8_t)foac;   /* forced activate only SELECTS */
    h->todo = pulses | HP_ARM;                   /* its button is the next pass's work */
}

/* the next thing the clock brings about by `stc`: a disarm due first, then the head. One a
 * pass; 1 = something happened, and there may be more. */
FW_XHLIN static int hl_timed(hli_t *h, uint32_t st, uint32_t stc)
{
    int did = 1;
    uint32_t sched = hl_sched(h, st, stc);
    uint32_t fb = !sched && h->nxt.v && h->nxt.ns && (st & HS_LIVE) && !hl_future(h, st, stc)
               && ((st & HS_SETTLED) || h->age >= HLI_FALLBACK);
    if (h->off_v && (int32_t)(stc - h->off_sptm) >= 0 && hl_trusted(h, st)
        && (!(sched || fb) || (int32_t)(h->off_sptm - h->nxt.sptm) <= 0)
        && !(h->armed && h->forever)) {
        h->off_v = 0;
        hl_disarm(h);
        hl_state(h, 0);
    } else if (sched || fb)
        hl_promote(h, st, fb ? HP_FB : 0u);
    else did = 0;
    /* A park proves the display caught up, so the clock is trusted from here on: AFTER the
     * promotion the park itself brings, as in the RTL (settled_seen is a cycle behind). The
     * other way round, a disarm parked on the old timeline goes first and the menu stays dark. */
    if ((st & HS_SETTLED) && !h->settled_seen) h->settled_seen = did = 1;   /* trusted now: look again */
    return did;
}

/* the waiting commit goes to a slot, or nowhere */
FW_XHLIN static void hl_commit(hli_t *h, uint32_t bank, uint32_t stc)
{
    hli_slot_t f;
    hl_base_t b = hl_bank(bank);
    uint32_t w[3];
    w[0] = HL_P(b, 0x60);
    f.v = 1; f.bank = bank & 7u;
    f.ss = HL_B(w, 1) & 3u;
    if (!f.ss) {                                 /* a disarm at the VOBU's start: the earliest */
        uint32_t v = HL_P(b, 0x4C);
        if (!h->off_v || (int32_t)(v - h->off_sptm) < 0) { h->off_v = 1; h->off_sptm = v; }
        return;
    }
    w[1] = HL_P(b, 0x64); w[2] = HL_P(b, 0x68);
    f.sptm = (uint32_t)HL_H(w, 1) << 16 | HL_H(w, 2);
    f.forever = (HL_H(w, 3) & HL_H(w, 4)) == 0xffffu;
    w[0] = HL_P(b, 0x70);
    f.ns = HL_B(w, 1) & 0x3fu;
    f.pre = (int32_t)(stc - f.sptm) < 0;         /* committed before its window */
    if (h->armed && f.ss == 2u && f.sptm == h->h_sptm) return;   /* arm_is_cont */
    int32_t d = (int32_t)(f.sptm - h->nxt.sptm);
    uint32_t restart = h->nxt.v && d < -HLI_RESTART;
    if (!h->nxt.v || restart || (!h->nxt.pre && f.pre) || d < 0) {
        h->nxt = f;
        h->coherent = 1;
        if (restart) h->off_v = 0;
        if (h->nx2.v && f.sptm == h->nx2.sptm) h->nx2.v = 0;   /* its duplicate in the queue */
    } else if (d > 0 && (!h->nx2.v || (int32_t)(f.sptm - h->nx2.sptm) < 0))
        h->nx2 = f;
}

/* a bank no slot, the screen or the fill uses: five banks, at most four in use */
FW_XHLI static uint32_t hl_free(const hli_t *h, uint32_t fill)
{
    uint32_t used = 1u << fill | (h->armed ? 1u << h->bank : 0u)
                  | (h->nxt.v ? 1u << h->nxt.bank : 0u) | (h->nx2.v ? 1u << h->nx2.bank : 0u);
    uint32_t b = 0;
    while (used >> b & 1u) b++;
    return b;
}

FW_XHLIN static void hl_claim(hli_t *h, uint32_t now)
{
    hl_word *p = (hl_word *)h;                   /* the module's reset (a load, seek or jump) */
    for (uint32_t i = 0; i < sizeof *h / 4u; i++) p[i] = 0;
    h->last = now;
    HL_W(HW_CLAIM, 1);
    uint32_t b = HL_R(HR_VALS) >> 12 & 0x3fu;    /* SPRM8 outlives it: the selection's seed */
    h->sel = (uint8_t)(b ? b : 1u);
    hl_state(h, 0);
}

FW_XHLIN static void hli_pass(hli_t *h, uint32_t now)
{
    /* The STC before STAT: the re-anchor's pulse crosses into clk_sys ahead of the clock it
     * moves, so a clock read first can be older than the flags but never newer. The other order
     * could promote on the new timeline without knowing the clock had left the old one. */
    uint32_t stc = HL_R(HR_STC), st = HL_R(HR_STAT);
    if (!(st & HS_OWN)) { hl_claim(h, now); st = HL_R(HR_STAT); }
    if (h->act_on && now - h->act_t0 >= HLI_FLASH) { h->act_on = 0; HL_W(HW_COLI, h->coli_sel); }
    if (h->todo) {                               /* the arm shows with its button, or not at all */
        hl_fetch(h, HS_DISP(st));
        hl_state(h, h->todo);
        h->todo = 0;
        return;
    }
    /* ONE KIND OF WORK A PASS (the pass budget, 4n): a promotion's button, else keys, else a commit, else the clock. What a
     * pass leaves alone it does not acknowledge, so it is there, in the same order, for the next. */
    uint32_t in = st & (HS_UP | HS_DN | HS_LF | HS_RT | HS_ACT | HS_NUM | HS_FORCE);
    if (in) { HL_W(HW_ACK, in); hl_keys(h, st, now); return; }
    if (h->just && (st & (HS_RA | HS_SETTLED))) {
        /* what the last commit made due at once, before the clock left or the menu parked */
        if (!hl_timed(h, st & ~HS_SETTLED, h->cs)) {
            if (!hl_stuck(h, st, h->cs)) h->age = 0;
            h->just = 0;
        }
        return;
    }
    if (st & HS_RA) {
        HL_W(HW_ACK, HS_RA);
        hl_reanchor(h, now);
    }
    if (st & HS_CM) {
        uint32_t cs = HL_R(HR_CM_STC), bank = HS_BANK(st);
        if (!h->judged) {                        /* what was due before it goes first, a pass at a time */
            HL_W(HW_VPTM, HL_P(hl_bank(bank), 0x4C));
            h->judged = !hl_timed(h, st, cs);
            return;
        }
        h->judged = 0;
        if (st & HS_SETTLED) HL_W(HW_ACK, HS_SETTLED);   /* it was before this commit: a later one is after TAKE */
        hl_commit(h, bank, cs);
        h->just = 1; h->cs = cs;
        hl_state(h, 0);                          /* the slots are final: STATE, then TAKE */
        HL_W(HW_TAKE, hl_free(h, HS_FILL(st)));
        return;
    }
    uint32_t dt = now - h->last;
    h->last = now;
    if (!(h->nxt.v | h->off_v | h->armed | h->rj_on | (st & HS_SETTLED))) return;   /* idle */

    if (h->rj_on && now - h->rj_t0 >= HLI_RJ_WAIT) {   /* RE-JUDGE on the new clock */
        h->rj_on = 0;
        if (h->nxt.v) {
            uint32_t ok = h->nxt.ns && (int32_t)(h->nxt.sptm - stc) >= -HLI_RJ_TOL;
            if (h->nx2.v && h->nx2.ns && (int32_t)(h->nx2.sptm - stc) >= -HLI_RJ_TOL) h->nx2.pre = 1;
            if (ok) { h->nxt.pre = 1; h->coherent = 1; }
            HL_W(HW_TRC, h->nxt.sptm);
            hl_state(h, HP_RJ | (ok ? HP_RJ_OK : 0u));
        }
    }
    if (hl_stuck(h, st, stc)) {
        if (h->age < HLI_FALLBACK) h->age += dt;
    } else h->age = 0;
    h->just = 0;
    if (hl_timed(h, st, stc)) return;            /* a park stays latched until it has nothing to bring */
    if (st & HS_SETTLED) HL_W(HW_ACK, HS_SETTLED);
    /* the display changed (an OSD aspect, a menu's V_ATR landing after the arm) */
    if (h->armed && h->disp != HS_DISP(st)) h->todo = HP_LOAD;
}
