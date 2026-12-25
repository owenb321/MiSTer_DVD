/* link.ld -- the spike's single TCM at 0, 16 KiB. */
ENTRY(_start)
MEMORY { TCM (rwx) : ORIGIN = 0x00000000, LENGTH = 16K }
SECTIONS {
    /* Cold code (FW_COLD: .text.unlikely*) first, then the hot code in one contiguous run:
     * the I-cache is 2 KiB, direct-mapped, and the main loop's lines must not alias each
     * other (docs/firmware_model.md 4b, "The I-cache"). The first matching pattern wins,
     * so the unlikely sections are taken before .text.* can claim them. */
    .text : { KEEP(*(.text.start)) *(.text.unlikely .text.unlikely.*)
              *(.text.startup .text.startup.*) *(.text .text.*)
              *(.rodata*) *(.srodata*) *(.rovol*) } > TCM
    .data : { *(.data*) *(.sdata*) } > TCM
    .bss  : { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > TCM
    __stack_top = ORIGIN(TCM) + LENGTH(TCM);
}
/* No initialized mutable data. The image is the TCM's power-up contents and start.S does
 * no copy, so after emu's reset (the CPU restarts, the TCM keeps what it holds) a .data
 * variable would start from its LAST value, not its initializer. Use const (it lands in
 * .rodata) or initialize at run time (zeroed .bss). */
ASSERT(SIZEOF(.data) == 0, "link.ld: .data/.sdata must be empty (no copy at reset; see the comment)")
