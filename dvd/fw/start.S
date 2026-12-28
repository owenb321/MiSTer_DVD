/* start.S -- reset entry: zero registers, stack, zero .bss, call main (one RAM, no copy). */
    .section .text.start
    .globl _start
_start:
    /* zero every register: the register file's power-up contents are not defined,
     * and main's prologue saves callee-saved registers before writing them (the
     * bench saw X stores; the ISS starts at 0) */
    li    x1, 0
    li    x2, 0
    li    x4, 0
    li    x5, 0
    li    x6, 0
    li    x7, 0
    li    x8, 0
    li    x9, 0
    li    x10, 0
    li    x11, 0
    li    x12, 0
    li    x13, 0
    li    x14, 0
    li    x15, 0
    li    x16, 0
    li    x17, 0
    li    x18, 0
    li    x19, 0
    li    x20, 0
    li    x21, 0
    li    x22, 0
    li    x23, 0
    li    x24, 0
    li    x25, 0
    li    x26, 0
    li    x27, 0
    li    x28, 0
    li    x29, 0
    li    x30, 0
    li    x31, 0
    la    sp, __stack_top
    .option push
    .option norelax
    la    gp, __global_pointer$   /* link.ld: the VCD player's data */
    .option pop
    la    t0, __bss_start
    la    t1, __bss_end
1:  bgeu  t0, t1, 2f
    sw    zero, 0(t0)
    addi  t0, t0, 4
    j     1b
2:  call  main
    li    t0, 0x10000004       /* main returned: DONE(return value) */
    sw    a0, 0(t0)
3:  j     3b
