/* rd.h -- the reader's parse jobs (docs/firmware_model.md 4d).
 *
 * A parse that moved out of dvd/dvd_iso_reader.sv runs here as a JOB. The reader opens
 * one by entering S_FW; this file polls for it once a pass, CLAIMs it, and runs the job
 * a slice at a time: each slice either issues a sector read (READ, then the pass returns
 * and a later pass resumes when JOB.busy falls), ends the job (GO), or stops at a
 * record boundary when its cycle slice is spent. Nothing here waits in a loop.
 *
 * The window (fw_io's 0x2000_0000 range, passed to the reader's rw_* port):
 *   RD_PBU(i)      parse_buf[i..i+3] (wrapping at 2048), byte i in [7:0]: an UNALIGNED
 *                  word (only while the job is owned and the reader is in S_FW). The
 *                  shadow is filled a word at a time: VexRiscv here spends ~2 cycles an
 *                  instruction, and a byte loop (9 instructions a byte) made the mount
 *                  walk ~10x slower than the FSM it replaced
 *   RD_JOB         {on, busy, 0, seq[15:8], job[7:0]}
 *   RD_CLAIM       write the seq being claimed; every other write is dropped unless the
 *                  claimed seq is the open job's
 *   RD_READ        read one sector into parse_buf (returns to S_FW)
 *   RD_GO          end the job with one of the GO codes (any other: S_ERROR + fw_bad)
 *   RD_PBSEC       the sector resident in parse_buf
 *   RD_R(k)        the job's inputs (R_*; the reader's 11'h000 + k)
 *   RD_W(k)        the job's register writes (k below; the reader's 11'h400 + k)
 */
#pragma once
#include <stdint.h>
#include "io.h"
#include "xdata.h"

#define RD_PBU(i)    (*(volatile uint32_t *)(0x20000000u + 4u * (i)))
#define RD_JOB       (*(volatile uint32_t *)0x20002000u)
#define RD_CLAIM     (*(volatile uint32_t *)0x20002004u)
#define RD_READ      (*(volatile uint32_t *)0x20002008u)
#define RD_GO        (*(volatile uint32_t *)0x2000200Cu)
#define RD_PBSEC     (*(volatile uint32_t *)0x20002010u)
#define RD_R(k)   (*(volatile uint32_t *)(0x20002000u + 4u * (k)))
#define RD_W(k)      (*(volatile uint32_t *)(0x20003000u + 4u * (k)))

#define JOB_ON       0x80000000u
#define JOB_BUSY     0x40000000u
#define JOB_SEG      (1u << 27)        /* trick play on a raw disc: the segment has given its picture */
#define JOB_ITEM     0x10000000u       /* a raw image's play item has been handed out to its end (4s) */
#define JOB_MAP      0x20000000u       /* no job: the mapped stream wants its next run (rd_vr.h) */

#define JOB_MOUNT    1u                /* the mount walk (rd_mount.h) */
#define JOB_SRP      7u                /* the PGC lookup (rd_look.h), PGCIT known */
#define JOB_JUMP     9u                /* a jump: its IFO (rd_sel.h), its hops, the lookup */
#define JOB_TMAP     10u               /* a time seek's sector (rd_tmap.h) */
                                       /* (2 to 6 and 8 are retired) */
/* where a job hands over: one list for every job (rd_look.h, rd_pgc.h, rd_tmap.h have
 * the rest; 3 and 7 are free) */
#define GO_PLAY      8u                /* the cells are in: S_PGC_DONE (rd_pgc.h) */
#define GO_FLAT      5u                /* not ISO9660: S_FLAT_INIT */
#define GO_ERROR     6u
#define GO_ILLEGAL   0xFFu             /* no job accepts it: S_ERROR + fw_bad */

/* JOB_MOUNT's register writes (dvd_iso_reader.sv, the window's 11'h400 + k) */
#define W_ISO        0x00u             /* {iso_error, iso_mode} */
#define W_VMGI       0x01u             /* vmgi_found <= 1 */
#define W_EXT_HI     0x05u             /* extent start (staged) */
#define W_EXT_LO     0x06u             /* extent blocks (staged) */
#define W_EXT_ADDR   0x07u             /* ext_mem[k] <= staged: the strobe (the playing set's
                                        * VOBs, rd_sel.h) */
#define W_FAULT      0x17u             /* fw_bad <= 1: a table was too small (never silent) */
#define W_BEST       0x11u             /* best_vtsn: the largest title set */
#define W_BEST_MVTS  0x14u             /* best_mnu_vts: the one with the largest menu VOB */

/* Cycles a job may spend in one pass: 300 us at 27 MHz. A pass's own work is ~2.5k
 * cycles, so a 3,000-cycle slice spent ~45 % of a mount walk on passes; at 8,100 it is
 * ~24 %. A job runs at a mount or a jump, when no transport output is time-critical, and
 * the pass stays well under a millisecond (docs/firmware_model.md 4d). */
#define RD_SLICE     8100u
#define RD_FETCH_N   45u               /* the reader's rbuf shadow (S_FETCH) */

typedef struct {                       /* JOB_MOUNT's state (rd_mount.h) */
    uint8_t  ph, walk;
    uint8_t  ps;                       /* the file starts with a program stream's pack header */
    uint32_t vd, dir_lba, dir_remain, p;
    uint32_t all_n;
    uint32_t grp_vts, grp_valid, grp_base, grp_total;
    uint32_t grp_ifo, grp_bup, grp_mnu, grp_mblk;
    uint32_t pend_ifo, pend_ifo_vts, pend_bup, pend_bup_vts;
    uint32_t pend_mnu, pend_mblk, pend_mnu_vts;
    uint32_t best_total, best_mblk;
} mount_t;

typedef struct {                       /* the walks' state (rd_walk.h) */
    uint8_t  ph;
    uint32_t sec, off, pbs;            /* the cursor; the sector resident in parse_buf */
    uint32_t i, left, i8;              /* byte index in the phase; bytes left in it; i << 8 */
    uint32_t pgc_sec, pgc_off, dom, use_jcell, jpgn, nr_pgm, nr_cells, want;
    uint32_t cpb;                      /* cell_playback_offset (PGC@232) */
    uint16_t link[2];                  /* the last LinkPGCN in PRE: [0] unconditional, [1] not */
    uint32_t p1, cmd_off, pmap_off, pre, post, cellc, cc_first, b0, b1, b6;
    uint32_t bi, wi, pb, first, run_secs, blk_secs;
    uint32_t tstart, tfirst, tlast;    /* the loaded title's span (rd_tmap.h reads it) */
    union { uint32_t w; uint8_t b[4]; } run_eltm, blk_eltm;   /* BCD dvd_time; b[3] = hh */
    union { uint32_t w[20]; uint16_t h[40]; uint8_t b[80]; } rb;   /* the record, byte i at
                                       * b[i ^ 3]: an aligned BE u32 is w[], a BE u16 h[] */
} walk_t;

typedef struct {                       /* the PGC lookup's state (rd_look.h) */
    uint32_t flags, dom, want, srp_i, nr, ut, pit_sec, pit_off;
    uint32_t best_secs, best_pgcn;
    uint8_t  ph, scan, scan_title, dur, dur_pick, ttn_pick;
} look_t;

#define NVTS 100u                      /* rows are indexed by the name's two digits */
enum { IFO_VMG, IFO_TT, IFO_MNU };
typedef struct {                       /* the title sets and the selection (rd_sel.h) */
    uint16_t bc[NVTS];                 /* {base[13:4], cnt[3:0]} in xd_ext; 0: not there */
    uint32_t vmgi, vmgi_bup, vmgm, vmgm_blk;   /* the VMGI (0: none), its .BUP, VIDEO_TS.VOB */
    uint32_t ifo, bup;                 /* the playing selection's VTSI (or its .BUP) */
    uint32_t jifo, jbup;               /* a VTSM jump's */
    uint16_t cur_bc;                   /* the selection's extents */
    uint8_t  best_vts, picked;         /* the largest set; a pick has succeeded */
    uint8_t  probe, kind;              /* the Title probe is running; the IFO being opened */
} sel_t;

enum { VT_ATTR, VT_HDR, VT_OFF, VT_WALK, VT_DONE, VT_RES, VT_ROFF, VT_RPGC, VT_MAT, VT_PIT };
typedef struct {                       /* the title chain's state (rd_vtsi.h) */
    uint32_t lba, ttn, nr, last, res;  /* VTS_PTT_SRPT: its LBA, header, the title */
    uint8_t  ph, reld, hit;            /* reld: a reload the lookup asked for; hit: the
                                        * table names want_pgcn */
} vtsi_t;

enum { TM_START, TM_MAT, TM_TAB, TM_TAB2, TM_HDR, TM_ENT, TM_LAND };
typedef struct {                       /* the time-map seek (rd_tmap.h) */
    uint32_t sec, off, tmu, nent;      /* the loaded PGC's map header, cached while v */
    uint32_t pgcn, s, k, r;
    uint8_t  ph, v;
} tmap_t;

enum { JP_START, JP_GATE, JP_BUP, JP_RAW, JP_HOP, JP_TTSRP };
enum { PC_NONE, PC_HDR, PC_WALK, PC_CHK, PC_CELLS };   /* the PGC chain (rd_pgc.h) */

typedef struct {
    uint8_t  live, seq, job;
    uint8_t  pc;                       /* PC_*: the PGC chain's step; 0: not in it */
    uint8_t  follow;                   /* 0-cell PGCs followed in this job */
    uint8_t  jp;                       /* 1 + JP_*: in rd_sel.h or rd_jump.h; 0: past them */
    uint32_t j_off;                    /* JumpTT's entry in the TT_SRPT sector */
    uint8_t  vt;                       /* the lookup is in rd_vtsi.h's chain, not its own */
    uint8_t  fx;                       /* the fetch crossed a sector end: resume it */
    uint8_t  sh;                       /* the shadow is in rb (a crossing fetch); else the
                                        * fields are read from the window at fb */
    uint32_t fb;                       /* the fetch's base (parse_buf offset, 11 bits) */
    union { uint32_t w[12]; uint8_t b[48]; } rb;   /* the shadow (the reader's rbuf):
                                                    * b[0..44], little-endian in w */
    uint32_t t0;                       /* this pass's slice began */
    uint32_t jobs, bad_go;             /* counters: jobs taken, jobs refused */
    union { mount_t m; walk_t k; };    /* nothing of a walk outlives a mount */
    sel_t    s;
    look_t   l;
    vtsi_t   v;
    tmap_t   t;
} rd_t;

/* The reader's 45-byte shadow fetch at r->fb, exactly as S_FETCH does it, quirks
 * included: bytes past parse_buf's end come from the NEXT sector, which the fetch reads
 * into parse_buf (pb_sec + 1), and later fetches read that sector. Returns 0 when it
 * issued that read (the caller returns; the next pass resumes here), 1 when the shadow is
 * ready.
 *
 * ★ Speed: VexRiscv_Lite's shifter moves one bit a cycle and its multiply is iterative,
 * and a byte loop costs ~9 instructions a byte, so a byte shadow made the mount walk ~10x
 * slower than the FSM. In the common case nothing is copied: sh8()/sh32() read the field
 * straight from the window, which assembles the unaligned little-endian word in hardware.
 * Only a crossing fetch (bytes from two sectors) keeps a byte copy in rb. */
FW_XFET static int rd_fetch(rd_t *r)
{
    uint32_t base = r->fb & 0x7FFu, i;
    uint32_t n = base + RD_FETCH_N > 2048u ? 2048u - base : RD_FETCH_N;
    if (n == RD_FETCH_N) { r->sh = 0; return 1; }
    if (!r->fx) {                              /* bytes base..2047, then the next sector */
        for (i = 0; i < n; i++) r->rb.b[i] = (uint8_t)RD_PBU(base + i);
        r->fx = 1;
        RD_READ = RD_PBSEC + 1u;
        return 0;
    }
    for (i = n; i < RD_FETCH_N; i++) r->rb.b[i] = (uint8_t)RD_PBU(i - n);
    r->fx = 0; r->sh = 1;
    return 1;
}
/* ★ always_inline: out of line, -Os put these in the TCM, where their lines shared the
 * direct-mapped I-cache's sets with the XMEM code calling them, and every call evicted
 * its caller (1,288 line misses in one mount walk). */
static inline __attribute__((always_inline)) uint32_t le32(const uint8_t *b) {
    return b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24;
}
/* shadow byte / little-endian word k (k + 3 < 45) */
static inline __attribute__((always_inline)) uint32_t sh8(const rd_t *r, uint32_t k) {
    return r->sh ? r->rb.b[k] : (RD_PBU((r->fb & 0x7FFu) + k) & 0xFFu);
}
static inline __attribute__((always_inline)) uint32_t sh32(const rd_t *r, uint32_t k) {
    return r->sh ? le32(r->rb.b + k) : RD_PBU((r->fb & 0x7FFu) + k);
}
#define C4(a, b, c, d) ((uint32_t)(a) | (uint32_t)(b) << 8 | (uint32_t)(c) << 16 | (uint32_t)(d) << 24)

#include "pal.h"
static uint32_t vcd_on;                        /* TCM, zero at reset: 1 a raw CD image has just been mounted, 2 with
                                                * tables and playing by them (pbc.h), 3 without */
static uint32_t vcd_t0;                        /* pbc.h's last visit */
static FW_XGP uint32_t vc_ok;                /* the tables are this disc's (rd_vcd.h) */
static void vc_step(rd_t *r, int first);
#include "rd_mount.h"
#include "rd_walk.h"
#include "rd_look.h"
#include "rd_pgc.h"
#include "rd_vtsi.h"
#include "rd_jump.h"
#include "rd_sel.h"
#include "rd_tmap.h"
#include "coro.h"
#include "rd_udf.h"
#include "rd_uvts.h"
#include "rd_vr.h"
#include "rd_flat.h"
#include "rd_vcd.h"
#include "pbc.h"

/* Once a pass: find the open job, claim it, run a slice. */
/* An open job's pass. Out of line and out of main's run of cache lines: inlined, its ~90
 * instructions sat among the ones every idle pass executes (docs/firmware_model.md 7d). */
FW_COLD static void rd_job(rd_t *r, uint32_t j)
{
    uint32_t seq = (j >> 8) & 0xFFu;
    if (!r->live || r->seq != seq) {           /* a new job: claim it, reset its state */
        RD_CLAIM = seq;
        r->live = 1; r->seq = (uint8_t)seq; r->job = (uint8_t)j; r->fx = 0;
        r->jobs++;
        r->pc = PC_NONE; r->follow = 0; r->vt = 0; r->jp = 0;
        if (r->job == JOB_MOUNT) { mount_init(&r->m); if (fw_xok()) sl_init(&r->s); }
        else if (r->job == JOB_SRP && fw_xok()) lk_init(r);
        else if (r->job == JOB_TMAP) r->t.ph = TM_START;
        else if (r->job == JOB_JUMP) r->jp = 1 + JP_START;
    }
    if (j & JOB_BUSY) return;                  /* a sector read is in flight */
    r->t0 = FW_CYCLES;
    if (!fw_xok()) {                           /* no image: the job's code is in DDR3.
                                                * fw_fault is already set (telemetry). */
        if (r->job == JOB_MOUNT) RD_W(W_ISO) = 3u;     /* iso_mode | iso_error */
        RD_GO = r->job == JOB_MOUNT ? GO_ERROR : GO_ILLEGAL;
        r->live = 0;
        return;
    }
    /* ★ A READ waits inside the slice: a step that issued one returns, and the pass
     * spins on JOB_BUSY until the sector is in or the slice is spent. Yielding at every
     * READ cost a whole main-loop pass (~2.5k cycles, the other modules' work) per
     * sector: a menu PGCIT scan of 84 SRPs took 418k cycles against the FSM's 185k
     * (iso_reader_atmos, 2026-12-26). The slice still bounds what the other modules
     * wait (docs/firmware_model.md 4d). */
    for (;;) {
        switch (r->job) {
        case JOB_MOUNT: mount_step(r); break;
        case JOB_TMAP: tm_step(r); break;
        case JOB_SRP: case JOB_JUMP:        /* and JOB_MOUNT past its walk (sl_mounted) */
            if (r->pc) pc_step(r); else if (r->jp) jp_step(r); else if (r->vt) vt_step(r); else lk_step(r);
            break;
        default: r->bad_go++; RD_GO = GO_ILLEGAL; r->live = 0; break;
        }
        if (!r->live) return;
        while ((RD_JOB & JOB_BUSY) && FW_CYCLES - r->t0 <= RD_SLICE) ;
        if ((RD_JOB & JOB_BUSY) || FW_CYCLES - r->t0 > RD_SLICE) return;
    }
}

static inline void rd_pass(rd_t *r)
{
    uint32_t j = RD_JOB;
    if (j & JOB_ON) { rd_job(r, j); return; }
    r->live = 0;
    if (j & JOB_MAP) vr_map();
}
