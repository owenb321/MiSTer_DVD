/* pal.h -- the PGC's palette, YCbCr to RGB (docs/firmware_model.md 7d), ported from
 * dvd/pgc_palette.sv, which stays as the bench oracle (bench/dvd/run_fw_logo.sh [pal]).
 * BT.601 studio swing in 1/256ths: 1.164, 1.596, 0.392, 0.813, 2.017. Each entry is converted
 * once, as it is loaded; dvd/ov_draw.sv holds the result. No #include of io.h, so the bench can
 * compile pal_rgb for the host. */
#ifndef PAL_H
#define PAL_H
#include <stdint.h>
#ifndef FW_XMEM
#define FW_XMEM
#endif

static inline uint32_t pal_clip(int32_t v) { v >>= 8; return v < 0 ? 0u : v > 255 ? 255u : (uint32_t)v; }

/* e: the IFO's word, {reserved, Y, Cr, Cb} */
FW_XMEM static uint32_t pal_rgb(uint32_t e)
{
    int32_t y = (int32_t)((e >> 16) & 0xffu) - 16;
    int32_t v = (int32_t)((e >> 8) & 0xffu) - 128, u = (int32_t)(e & 0xffu) - 128;
    y = y < 0 ? 0 : 298 * y;
    return pal_clip(y + 409 * v) << 16 | pal_clip(y - 100 * u - 208 * v) << 8 | pal_clip(y + 516 * u);
}
#endif
