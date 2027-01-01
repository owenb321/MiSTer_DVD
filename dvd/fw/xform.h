/* xform.h -- the transport layer's pure functions (no I/O), shared by the firmware and
 * its host tests. Each one names the RTL module it replaces; that module's behaviour,
 * including its clamps, is the specification (docs/firmware_model.md phase 2). */
#pragma once
#include <stdint.h>

/* dvd/secs_bcd.sv: seconds -> packed BCD {4'd0, h, m10, m1, s10, s1, 8'h00}, clamped
 * at 9:59:59 (SEC_CAP 35,999). The input is the RTL's 17-bit port. */
static inline uint32_t secs_bcd(uint32_t secs)
{
    uint32_t t = secs & 0x1ffffu;
    if (t > 35999u) t = 35999u;
    /* repeated subtraction, as the RTL does: the core's MUL and DIV are iterative (~34
     * cycles each), so four divides and four multiplies cost ~270 cycles a call, up to
     * four calls a pass; at most 9+5+9+5 trips here (fw_pass.svh's budget) */
    uint32_t h = 0, m10 = 0, m1 = 0, s10 = 0;
    while (t >= 3600u) { t -= 3600u; h++; }
    while (t >= 600u)  { t -= 600u;  m10++; }
    while (t >= 60u)   { t -= 60u;   m1++; }
    while (t >= 10u)   { t -= 10u;   s10++; }
    return h << 24 | m10 << 20 | m1 << 16 | s10 << 12 | t << 8;
}
