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
    uint32_t h = t / 3600u;   t -= h * 3600u;
    uint32_t m10 = t / 600u;  t -= m10 * 600u;
    uint32_t m1 = t / 60u;    t -= m1 * 60u;
    uint32_t s10 = t / 10u;   t -= s10 * 10u;
    return h << 24 | m10 << 20 | m1 << 16 | s10 << 12 | t << 8;
}
