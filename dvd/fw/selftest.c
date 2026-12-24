/* selftest.c -- every RV32IM instruction class, results to TRACE.
 * Three builds of this one file must produce the same trace: the RTL CPU in
 * bench/dvd/fw_cpu_tb.sv, tools/rv32_iss.py, and the host (-DFW_HOST). */
#include "mmio.h"

/* volatile so gcc cannot fold the operands; .rodata by hand, as gcc files const volatile
 * under .data, which link.ld refuses; .rovol is placed in .text by link.ld */
__attribute__((section(".rovol.vi"))) static const volatile int32_t vi[8] = { 0, 1, -1, 7, -7, 0x7fffffff, (int32_t)0x80000000, 12345 };
__attribute__((section(".rovol.vb"))) static const volatile uint8_t vb[8] = { 0x00, 0x7f, 0x80, 0xff, 0x12, 0x34, 0x56, 0x78 };
static uint32_t crc_tab[256];

/* The M instructions forced with inline asm: a C '/' lets gcc branch around the spec's
 * edge cases (x/0, INT_MIN/-1), so the hardware would never execute them. The host
 * build spells the RISC-V rules out instead. */
#ifdef FW_HOST
static uint32_t op_mulh(int32_t a, int32_t b)    { return (uint32_t)(((int64_t)a * b) >> 32); }
static uint32_t op_mulhu(uint32_t a, uint32_t b) { return (uint32_t)(((uint64_t)a * b) >> 32); }
static uint32_t op_mulhsu(int32_t a, uint32_t b) { return (uint32_t)(((int64_t)a * (int64_t)(uint64_t)b) >> 32); }
static uint32_t op_div(int32_t a, int32_t b)
{ return b == 0 ? 0xffffffffu : (a == (int32_t)0x80000000 && b == -1) ? (uint32_t)a : (uint32_t)(a / b); }
static uint32_t op_rem(int32_t a, int32_t b)
{ return b == 0 ? (uint32_t)a : (a == (int32_t)0x80000000 && b == -1) ? 0 : (uint32_t)(a % b); }
static uint32_t op_divu(uint32_t a, uint32_t b)  { return b == 0 ? 0xffffffffu : a / b; }
static uint32_t op_remu(uint32_t a, uint32_t b)  { return b == 0 ? a : a % b; }
#else
#define RV_OP(name, insn) \
    static uint32_t name(uint32_t a, uint32_t b) \
    { uint32_t r; __asm__ volatile (insn " %0, %1, %2" : "=r"(r) : "r"(a), "r"(b)); return r; }
RV_OP(op_mulh, "mulh")
RV_OP(op_mulhu, "mulhu")
RV_OP(op_mulhsu, "mulhsu")
RV_OP(op_div, "div")
RV_OP(op_rem, "rem")
RV_OP(op_divu, "divu")
RV_OP(op_remu, "remu")
#endif

static uint32_t crc32(const volatile uint8_t *p, int n)
{
    uint32_t c = 0xffffffffu;
    while (n--)
        c = crc_tab[(c ^ *p++) & 0xff] ^ (c >> 8);
    return ~c;
}

static void isort(uint32_t *a, int n)
{
    for (int i = 1; i < n; i++) {
        uint32_t x = a[i];
        int j = i - 1;
        while (j >= 0 && a[j] > x) { a[j + 1] = a[j]; j--; }
        a[j + 1] = x;
    }
}

int main(void)
{
    MARK(1);
    /* M extension, every operand pair including the spec's div-by-zero and overflow */
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++) {
            int32_t a = vi[i], b = vi[j];
            uint32_t ua = (uint32_t)a, ub = (uint32_t)b;
            TRACE((uint32_t)a * (uint32_t)b);
            TRACE(op_mulh(a, b));
            TRACE(op_mulhu(ua, ub));
            TRACE(op_mulhsu(a, ub));
            TRACE(op_div(a, b));
            TRACE(op_rem(a, b));
            TRACE(op_divu(ua, ub));
            TRACE(op_remu(ua, ub));
        }
    MARK(2);
    /* shifts, compares, logic */
    for (int i = 0; i < 8; i++)
        for (int s = 0; s < 32; s += 5) {
            int32_t a = vi[i];
            TRACE((uint32_t)a << s);
            TRACE((uint32_t)a >> s);
            TRACE((uint32_t)(a >> s));
            TRACE(a < vi[(i + 3) & 7]);
            TRACE((uint32_t)a < (uint32_t)vi[(i + 3) & 7]);
            TRACE(a ^ (a << 3) ^ ~(uint32_t)s);
        }
    /* loads: signed/unsigned byte and half */
    for (int i = 0; i < 8; i++) {
        TRACE((int8_t)vb[i]);
        TRACE(vb[i]);
        const volatile uint16_t *h = (const volatile uint16_t *)vb;
        TRACE((int16_t)h[i >> 1]);
        TRACE(h[i >> 1]);
    }
    /* stores: byte and half into a word */
    volatile uint32_t w = 0;
    ((volatile uint8_t *)&w)[1] = 0xa5;
    ((volatile uint16_t *)&w)[1] = 0x5aa5;
    TRACE(w);
    MARK(3);
    /* a table build + CRC (loops, loads, xor) and an insertion sort (branches) */
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (int k = 0; k < 8; k++)
            c = (c & 1) ? 0xedb88320u ^ (c >> 1) : c >> 1;
        crc_tab[n] = c;
    }
    TRACE(crc32(vb, 8));
    uint32_t a[32];
    uint32_t x = 0x12345678u;
    for (int i = 0; i < 32; i++) { x = x * 1103515245u + 12345u; a[i] = x; }
    isort(a, 32);
    for (int i = 0; i < 32; i++)
        TRACE(a[i]);
    MARK(4);
    DONE(1);
    return 1;
}
