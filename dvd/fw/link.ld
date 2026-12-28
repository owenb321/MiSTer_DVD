/* link.ld -- the TCM at 0 (16 KiB), and XMEM at 0x4000_0000: cold code in DDR3
 * (dvd/fw/xmem.h, docs/firmware_model.md 4c). XMEM is 64 KiB (its hosts, spubuf and the bitmap) less
 * the last word, which tools/fw_mif.py fills to balance the image's sum to 0xF1A5C0DE. */
ENTRY(_start)
MEMORY { TCM (rwx) : ORIGIN = 0x00000000, LENGTH = 16K
         XMEM (rx) : ORIGIN = 0x40000000, LENGTH = 65532
         XDATA (rw) : ORIGIN = 0x40010000, LENGTH = 896K }
SECTIONS {
    /* Cold code (FW_COLD: .text.unlikely*) first, then the hot code in one contiguous run:
     * the I-cache is 4 KiB, direct-mapped, and the main loop's lines must not alias each
     * other (docs/firmware_model.md 4b, "The I-cache"). The first matching pattern wins,
     * so the unlikely sections are taken before .text.* can claim them. */
    .text : { KEEP(*(.text.start)) *(.text.unlikely .text.unlikely.*)
              *(.text.startup .text.startup.*) *(.text .text.*)
              *(.rodata*) *(.srodata*) *(.rovol*) } > TCM
    .xtext : { *(.xtext.hot) *(.xtext.mnt) *(.xtext.fet) *(.xtext.lk) *(.xtext.vm) *(.xtext.hli) *(.xtext.ov)
               *(.xtext .xtext.*) } > XMEM   /* FW_XHOT first (xmem.h) */
    .data : { *(.data*) *(.sdata*) } > TCM
    .bss  : { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > TCM
    /* tables in DDR3 (xdata.h): no contents in the image, none at reset */
    .xdata (NOLOAD) : { *(.xdata.cf) *(.xdata.lg) *(.xdata) . = ALIGN(4); __gp0 = .; *(.xdata.gp) } > XDATA   /* xd_cfirst first, at 0x4001_0000, then
                                               * the logo's state, 0x4001_0400: the benches' addresses */
    /* what gp reaches, 4 KB around it: the VCD player's structs (FW_XGP). The linker turns each
     * lui + load of theirs into one load off gp, which start.S sets */
    __global_pointer$ = __gp0 + 0x800;
    /* the DVD VM's state (vm.h): the top 96 bytes, a fixed address for the benches, and not
     * in .bss, so vm_init zeroes it, not the C runtime. The stack starts below it. */
    .vmstate 0x3FA0 (NOLOAD) : { *(.vmstate) } > TCM
    __stack_top = 0x3FA0;
}
/* No initialized mutable data. The image is the TCM's power-up contents and start.S does
 * no copy, so after emu's reset (the CPU restarts, the TCM keeps what it holds) a .data
 * variable would start from its LAST value, not its initializer. Use const (it lands in
 * .rodata) or initialize at run time (zeroed .bss). */
/* The stack is what .bss leaves of the TCM. The deepest call chain is a few hundred bytes
 * (docs/firmware_model.md 4k); a table that eats into it must fail here, not on the board. */
ASSERT(__stack_top - __bss_end >= 640, "link.ld: less than 640 bytes of TCM left for the stack")
ASSERT(SIZEOF(.vmstate) <= 96, "link.ld: the VM's state outgrew its 96 bytes")
ASSERT(SIZEOF(.data) == 0, "link.ld: .data/.sdata must be empty (no copy at reset; see the comment)")
