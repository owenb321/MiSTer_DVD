/* player.c -- the player firmware (docs/firmware_model.md). Phase 2 pilot: the
 * transport layer's seconds -> BCD conversion, replacing dvd/secs_bcd.sv.
 *
 * One main loop, no interrupts (section 5): each pass services every job once, with
 * bounded work. A pass is ~1k cycles today (~40 us at 27 MHz; worst update measured
 * 1,855 cycles by bench/dvd/fw_xform_tb.sv); the HUD reads these clocks every ~1.2 ms.
 * Each OUT word is written with one full-word store, so a reader never sees it torn. */
#include "io.h"
#include "xform.h"

/* which input feeds which output: by name, so io.h is the one place the map lives */
static const uint8_t bcd_job[4][2] = {
    { IN_SECS0, OUT_BCD0 }, { IN_SECS1, OUT_BCD1 },
    { IN_SECS2, OUT_BCD2 }, { IN_SECS3, OUT_BCD3 },
};

int main(void)
{
    for (;;) {
        for (uint32_t k = 0; k < 4; k++)
            FW_OUT(bcd_job[k][1]) = secs_bcd(FW_IN(bcd_job[k][0]));
    }
}
