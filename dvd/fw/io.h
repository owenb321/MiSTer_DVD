/* io.h -- the player firmware's view of the core: dvd/fw_io.sv's register map and the
 * slot numbers emu.sv wires (tools/check_fw_io_wiring.py checks the two agree).
 *
 * IN slots are core -> firmware (read), OUT slots firmware -> core (write; reset 0).
 * Add a slot here, wire it in emu.sv's fw_io instance, and extend the check.
 */
#pragma once
#include <stdint.h>

#define FW_IN(k)    (*(volatile uint32_t *)(0x30000000u + 4u * (k)))
#define FW_OUT(k)   (*(volatile uint32_t *)(0x30000100u + 4u * (k)))
#define FW_TIME_US  (*(volatile uint32_t *)0x30000200u)
#define FW_CYCLES   (*(volatile uint32_t *)0x30000204u)
#define FW_EVENTS   (*(volatile uint32_t *)0x30000300u)   /* read; write 1s to clear */
#define FW_IO_ERR   (*(volatile uint32_t *)0x30000304u)

/* ---- IN slots ---- */
#define IN_SECS0    0   /* secs_bcd: lin_cur_secs_w                        [16:0] */
#define IN_SECS1    1   /*           lin_total_secs_w                      [16:0] */
#define IN_SECS2    2   /*           scrub target secs, else lin preview  [16:0] */
#define IN_SECS3    3   /*           seek_prev_secs_w                      [16:0] */
#define FW_NIN      4

/* ---- OUT slots ---- */
#define OUT_BCD0    0   /* {4'd0, h, m10, m1, s10, s1, 8'h00} of IN_SECS0 */
#define OUT_BCD1    1
#define OUT_BCD2    2
#define OUT_BCD3    3
#define FW_NOUT     4
