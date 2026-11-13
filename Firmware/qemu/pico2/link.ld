ENTRY(Reset_Handler)
SECTIONS
{
    . = 0x10000000;
    .vectors : {
        KEEP(*(.vectors))
    }
    .text : {
        KEEP(*(.text.boot))
        *(.text*)
    }
    .rodata : {
        *(.rodata*)
    }
    .data : {
        *(.data*)
    }
    .init_array : {
        __init_array_start = .;
        KEEP(*(.init_array*))
        __init_array_end = .;
    }
    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        __bss_end = .;
    }
    . = ALIGN(16);
    __stack_top = . + 0x10000;
}
