    // Minimal AArch64 startup for QEMU raspi3b probe 1: park secondary
    // cores, set up a stack, zero .bss, print "HI" over the PL011, halt.
    .arch armv8-a
    .section .text.boot, "ax"
    .global _start
    .type _start, %function
_start:
    mrs x0, mpidr_el1
    and x0, x0, #3
    cbz x0, .Lprimary
.Lpark:
    wfe
    b .Lpark
.Lprimary:
    ldr x0, =__stack_top
    mov sp, x0
    ldr x0, =__bss_start
    ldr x1, =__bss_end
    cmp x0, x1
    b.hs .Lbss_done
.Lbss_loop:
    str xzr, [x0], #8
    cmp x0, x1
    b.lo .Lbss_loop
.Lbss_done:
    // Run .init_array (C++ static init + Swift global initializers) before
    // touching any library state. _start never returns, so lr needs no save.
    ldr x0, =__init_array_start
    ldr x1, =__init_array_end
    cmp x0, x1
    b.hs .Linit_done
.Linit_loop:
    ldr x2, [x0], #8
    blr x2
    cmp x0, x1
    b.lo .Linit_loop
.Linit_done:
    bl firmware_main
    // Fall through to the PL011 hello: proves the full path (C startup ->
    // Swift -> back) executed even if the Swift side printed nothing.
    ldr x1, =0x3F201000 // BCM2837 PL011 UART0 base
    mov w0, #'H'
    bl .Lputc
    mov w0, #'I'
    bl .Lputc
    mov w0, #'\n'
    bl .Lputc
.Lhang:
    wfe
    b .Lhang
.Lputc:
    ldr w2, [x1, #0x18] // FR
    tst w2, #0x20 // TXFF
    b.ne .Lputc
    str w0, [x1, #0x00] // DR
    ret
