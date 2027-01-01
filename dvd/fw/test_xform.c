/* test_xform.c -- host tests of xform.h against the RTL modules' behaviour, written
 * out independently here. Exhaustive where the input space allows.
 * Built and run by tools/fw_build.sh (make test) and bench/dvd/run_fw_xform.sh. */
#include <stdio.h>
#include "xform.h"

/* secs_bcd.sv's algorithm, transcribed: clamp, then repeated subtraction */
static uint32_t ref_secs_bcd(uint32_t s)
{
    uint32_t t = s & 0x1ffffu, h = 0, a = 0, b = 0, c = 0;
    if (t > 35999u) t = 35999u;
    while (t >= 3600u) { t -= 3600u; h++; }
    while (t >= 600u)  { t -= 600u;  a++; }
    while (t >= 60u)   { t -= 60u;   b++; }
    while (t >= 10u)   { t -= 10u;   c++; }
    return h << 24 | a << 20 | b << 16 | c << 12 | (t & 15u) << 8;
}

int main(void)
{
    int bad = 0;
    for (uint32_t s = 0; s < (1u << 18); s++)        /* every 17-bit input, and bit 17 */
        if (secs_bcd(s) != ref_secs_bcd(s)) {
            if (bad++ < 5) printf("secs_bcd(%u) = %08x, want %08x\n", s, secs_bcd(s), ref_secs_bcd(s));
        }
    printf("test_xform: secs_bcd %s (%d bad)\n", bad ? "FAIL" : "PASS", bad);
    return bad != 0;
}
