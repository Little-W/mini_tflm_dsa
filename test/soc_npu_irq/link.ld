OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY { ram (rwx) : ORIGIN = 0, LENGTH = 512K }
SECTIONS {
  .text : { KEEP(*(.text.start)) *(.text*) *(.rodata*) } > ram
  .data : { __global_pointer$ = . + 0x800; *(.sdata*) *(.data*) } > ram
  .bss : { . = ALIGN(4); __bss_start = .; *(.sbss*) *(.bss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > ram
  _stack_top = ORIGIN(ram) + LENGTH(ram);
}
