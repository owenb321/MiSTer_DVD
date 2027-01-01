/* hli_host.c -- dvd/fw/hli.h compiled natively as a coroutine on nav_pci's own window
 * (docs/firmware_model.md 4n "Verification"). Every HL_R / HL_W is one real bus access through
 * the hw_* port, so nav_pci.sv is exercised as the CPU exercises it, but the code between two
 * accesses takes no time. That is what the older nav_pci suites need: they compress the
 * presentation clock up to 300x, where a real CPU's pass would last a quarter of a second.
 * The CPU at its real speed is bench/dvd/fw_hli_tb.sv.
 *
 * DPI: hli_step(cycle, ack, rdata, &stb, &we, &addr, &wdata) once per clock (bench/dvd/hli_box.sv). */
#include <stdint.h>
#include <string.h>
#include <ucontext.h>

static uint32_t bus(int we, uint32_t a, uint32_t v);
#define HLI_HOST
#define FW_XHLI
#define FW_XHLIN __attribute__((noinline))
#define HL_R(a)    bus(0, (a), 0)
#define HL_W(a, v) ((void)bus(1, (a), (v)))
#ifndef HLI_H
#define HLI_H "../dvd/fw/hli.h"
#endif
#include HLI_H

static ucontext_t top, co;
static char stack[65536];
static struct { int stb, we; uint32_t a, v, r, cyc; } b;
static hli_t hl;

static uint32_t bus(int we, uint32_t a, uint32_t v)
{
    b.stb = 1; b.we = we; b.a = a; b.v = v;
    swapcontext(&co, &top);
    return b.r;
}
static void run(void)
{
    for (;;) { hli_pass(&hl, b.cyc); b.stb = 0; swapcontext(&co, &top); }
}
#ifdef __cplusplus
extern "C"
#endif
void hli_step(int cyc, int ack, int rdata, int *stb, int *we, int *addr, int *wdata)
{
    static int up;
    if (!up) {
        up = 1;
        getcontext(&co);
        co.uc_stack.ss_sp = stack; co.uc_stack.ss_size = sizeof stack; co.uc_link = 0;
        makecontext(&co, run, 0);
    }
    b.cyc = (uint32_t)cyc;
    if (!b.stb || ack) { b.r = (uint32_t)rdata; swapcontext(&top, &co); }
    *stb = b.stb; *we = b.we; *addr = (int)b.a; *wdata = (int)b.v;
}
