/* coro.h -- one coroutine, for a parse that reads a disc the way a person would write it
 * (docs/firmware_model.md 4q). The reader's other jobs are state machines: each remembers where
 * it was and returns at every sector read. A filesystem walk is too deep for that to stay
 * readable, so it runs on a stack of its own and hands control back (co_yield) at each read
 * and when its slice is spent; the main loop sees exactly what it sees from the others.
 *
 * There is one, it never nests, and nothing preempts it: no interrupts, no allocation. An
 * abandoned one (a new disc) is simply not resumed again. The lowest word of its stack holds a
 * mark that co_resume checks, so an overflow is a fault, not a corrupted variable.
 */
#pragma once
#include <stdint.h>
#define CO_STACK 1024u                         /* bytes, TCM */
#define CO_MARK  0xC0F0C0F0u

static uint32_t co_stk[CO_STACK / 4] __attribute__((aligned(16)));
static uint32_t co_main_sp, co_sp;             /* co_sp 0: none started */

/* save ra and s0-s11 on this stack, swap stacks, restore the other side's */
void co_swap(uint32_t *save, uint32_t load);
__asm__(
    ".pushsection .xtext,\"ax\",@progbits\n.globl co_swap\n.type co_swap,@function\nco_swap:\n"
    " addi sp,sp,-64\n sw ra,0(sp)\n sw s0,4(sp)\n sw s1,8(sp)\n sw s2,12(sp)\n sw s3,16(sp)\n"
    " sw s4,20(sp)\n sw s5,24(sp)\n sw s6,28(sp)\n sw s7,32(sp)\n sw s8,36(sp)\n sw s9,40(sp)\n"
    " sw s10,44(sp)\n sw s11,48(sp)\n sw sp,0(a0)\n mv sp,a1\n"
    " lw ra,0(sp)\n lw s0,4(sp)\n lw s1,8(sp)\n lw s2,12(sp)\n lw s3,16(sp)\n lw s4,20(sp)\n"
    " lw s5,24(sp)\n lw s6,28(sp)\n lw s7,32(sp)\n lw s8,36(sp)\n lw s9,40(sp)\n lw s10,44(sp)\n"
    " lw s11,48(sp)\n addi sp,sp,64\n ret\n.size co_swap,.-co_swap\n.popsection\n");

/* fn must not return: it ends by yielding for good */
FW_XMEM static void co_start(void (*fn)(void))
{
    uint32_t *f = co_stk + CO_STACK / 4 - 16;
    co_stk[0] = CO_MARK;
    f[0] = (uint32_t)fn;                       /* co_swap's ra slot; the s registers: whatever */
    co_sp = (uint32_t)f;
}
/* run it to its next yield. 0: its stack overflowed, and it must not be resumed again */
FW_XMEM static int co_resume(void)
{
    co_swap(&co_main_sp, co_sp);
    return co_stk[0] == CO_MARK;
}
FW_XMEM static void co_yield(void) { co_swap(&co_sp, co_main_sp); }
