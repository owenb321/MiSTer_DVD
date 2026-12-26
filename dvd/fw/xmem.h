/* xmem.h -- code that runs from DDR3 (docs/firmware_model.md 4c).
 *
 * FW_XMEM places a function in .xtext, linked at the XMEM window (0x4000_0000, link.ld):
 * its bytes travel as the power-up contents of spu_decode's spubuf, dvd/fw_xmem.sv copies
 * them to DDR3 at configuration, and the CPU fetches them through a one-line buffer and the
 * I-cache. A miss costs a DDR3 round trip, so only cold code goes there: event handlers and
 * parsers, never the main loop's per-pass path.
 *
 * Rules:
 *  - The image is read-only: no writable data in XMEM (.xtext holds code and the
 *    function's own constant tables only; gcc keeps .rodata in the TCM).
 *  - Calls between the TCM and XMEM are auipc+jalr (gcc's `call`, linker relaxation keeps
 *    jal only in range), so they reach.
 *  - Never call into XMEM unless the copy verified (fw_xok()): with a dropped or corrupt
 *    image the window holds garbage, and the caller must degrade visibly instead.
 */
#pragma once
#define FW_XMEM __attribute__((noinline, cold, section(".xtext")))
/* FW_XHOT: XMEM code that runs in a tight loop (the PGC walk's records, rd_walk.h). Linked
 * first and contiguous (link.ld), so the set cannot alias itself in the direct-mapped
 * I-cache: one DDR3 fill per line per slice, not one per call. */
#define FW_XHOT __attribute__((noinline, section(".xtext.hot")))
/* FW_XMNT, FW_XFET, FW_XLK: the mount walk's loop, the shadow fetch both use, the PGC lookup's
 * loop. Linked in this order, contiguous, for the same reason: with the mount walk's two
 * halves wherever -Os left them, an unrelated job's code moved them onto each other's lines
 * and the walk of a 75-title-set disc went from 260k to 454k cycles (2026-12-26). */
#define FW_XMNT __attribute__((noinline, section(".xtext.mnt")))
#define FW_XFET __attribute__((noinline, section(".xtext.fet")))
#define FW_XLK  __attribute__((noinline, section(".xtext.lk")))
