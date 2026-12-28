/* xdata.h -- the firmware's tables in DDR3 (docs/firmware_model.md 4q).
 *
 * XDATA is CPU bytes 0x4001_0000..0x400E_FFFF: read/write, behind the same port and line
 * buffer as the cold code (dvd/fw_xmem.sv). A read costs up to ~40 cycles, a write ~10, so
 * it is for tables a parse fills once and a job looks up, never for the per-pass path.
 *
 * It is NOT initialised, not by the C runtime and not by a core reset: every table here is
 * written by the job that owns it before anything reads it. Touch it only from XMEM code
 * (which already implies fw_xok(): the copy finished, so the port is up).
 */
#pragma once
#include <stdint.h>
#define FW_XDATA __attribute__((section(".xdata")))
/* starts on an I-cache line. Where the overlay code sits in the 4 KB cache is worth 300 cycles of the worst
 * pass (run_fw_hud.sh seed 2: 5,402 of 5,400 without, 5,083 with; 2026-12-28): the VCD code moved it */
#define FW_LINE  __attribute__((aligned(32)))
#define FW_XGP   __attribute__((section(".xdata.gp")))    /* small, much used, by large code: within gp's reach (link.ld) */

/* The spec's most title VOBs: 99 title sets of 9 parts. */
#define MAXEXT 891u

typedef struct { uint32_t lba, blocks; } xt_ext_t;
typedef struct { uint32_t ifo, bup, mnu, mblk; } xt_row_t;   /* VTSI, its .BUP, the menu VOB */

static FW_XDATA xt_ext_t xd_ext[MAXEXT];      /* every title VOB, in directory order (rd_mount.h) */
/* the loaded PGC's cells' first sectors (written by rd_walk.h, read for ov.h's notches), at a
 * fixed address (link.ld): the benches read and write it there */
static __attribute__((section(".xdata.cf"))) uint32_t xd_cfirst[256];
static FW_XDATA xt_row_t xd_row[100];         /* the title sets, by the name's two digits (rd_sel.h) */
