/* mmio.h -- the spike's memory map (docs/firmware_model.md phase 1).
 *
 *   0x0000_0000  TCM: code, data and stack, one RAM on both buses (16 KiB in the spike)
 *   0x1000_0000  MMIO
 *     +0x00  TRACE  (W) one result word; the bench, the ISS and the host build log it
 *     +0x04  DONE   (W) end of run: 1 = pass, anything else = fail code
 *     +0x08  MARK   (W) a cycle mark: the bench prints the clock count at each write
 *
 * Built natively (-DFW_HOST) the same macros print, so one C source gives the host's
 * expected trace.
 */
#pragma once
#include <stdint.h>

#ifdef FW_HOST
#include <stdio.h>
#include <stdlib.h>
#define TRACE(v)  printf("T %08x\n", (unsigned)(uint32_t)(v))
#define DONE(v)   do { printf("D %08x\n", (unsigned)(uint32_t)(v)); exit(0); } while (0)
#define MARK(v)   ((void)(v))
#else
#define MMIO(off) (*(volatile uint32_t *)(0x10000000u + (off)))
#define TRACE(v)  (MMIO(0x00) = (uint32_t)(v))
#define DONE(v)   do { MMIO(0x04) = (uint32_t)(v); for (;;) ; } while (0)
#define MARK(v)   (MMIO(0x08) = (uint32_t)(v))
#endif
