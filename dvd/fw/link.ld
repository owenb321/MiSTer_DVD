/* link.ld -- the spike's single TCM at 0, 16 KiB. */
ENTRY(_start)
MEMORY { TCM (rwx) : ORIGIN = 0x00000000, LENGTH = 16K }
SECTIONS {
    .text : { KEEP(*(.text.start)) *(.text*) *(.rodata*) *(.srodata*) *(.rovol*) } > TCM
    .data : { *(.data*) *(.sdata*) } > TCM
    .bss  : { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > TCM
    __stack_top = ORIGIN(TCM) + LENGTH(TCM);
}
/* No initialized mutable data. The image is the TCM's power-up contents and start.S does
 * no copy, so after emu's reset (the CPU restarts, the TCM keeps what it holds) a .data
 * variable would start from its LAST value, not its initializer. Use const (it lands in
 * .rodata) or initialize at run time (zeroed .bss). */
ASSERT(SIZEOF(.data) == 0, "link.ld: .data/.sdata must be empty (no copy at reset; see the comment)")
