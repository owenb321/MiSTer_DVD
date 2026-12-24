/* link.ld -- the spike's single TCM at 0, 16 KiB. */
ENTRY(_start)
MEMORY { TCM (rwx) : ORIGIN = 0x00000000, LENGTH = 16K }
SECTIONS {
    .text : { KEEP(*(.text.start)) *(.text*) *(.rodata*) *(.srodata*) } > TCM
    .data : { *(.data*) *(.sdata*) } > TCM
    .bss  : { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > TCM
    __stack_top = ORIGIN(TCM) + LENGTH(TCM);
}
