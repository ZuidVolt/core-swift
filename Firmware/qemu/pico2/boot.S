    // Minimal Cortex-M33 startup for QEMU mps2-an505 probe 1: set MSP,
    // zero .bss, print "HI" over CMSDK UART0, halt.
    // NOTE: CMSDK UART drops output unless CTRL.TX_EN is set (unlike PL011).
    .cpu cortex-m33
    .thumb
    .syntax unified
    .section .text.boot, "ax"
    .global Reset_Handler
    .type Reset_Handler, %function
    .global _start
_start:
Reset_Handler:
    ldr r0, =__stack_top
    msr msp, r0
    ldr r0, =__bss_start
    ldr r1, =__bss_end
    cmp r0, r1
    bhs .Lbss_done
.Lbss_loop:
    movs r2, #0
    str r2, [r0], #4
    cmp r0, r1
    blo .Lbss_loop
.Lbss_done:
    // Run .init_array before touching any library state.
    ldr r0, =__init_array_start
    ldr r1, =__init_array_end
    cmp r0, r1
    bhs .Linit_done
.Linit_loop:
    ldr r2, [r0], #4
    blx r2
    cmp r0, r1
    blo .Linit_loop
.Linit_done:
    bl firmware_main
    // Fall-through hello proves the full C -> Swift -> back path executed.
    ldr r1, =0x40200000
    // CTRL.TX_EN = 1 (required: without it TX data is dropped)
    movs r0, #1
    str r0, [r1, #8]
    movs r0, #'H'
    bl .Lputc
    movs r0, #'I'
    bl .Lputc
    movs r0, #'\n'
    bl .Lputc
.Lhang:
    wfi
    b .Lhang
.Lputc:
    // r1 = base, r0 = char; poll STATE.TXFULL (bit 0)
    ldr r2, [r1, #4]
    tst r2, #1
    bne .Lputc
    str r0, [r1, #0]
    bx lr
    // Vector table at 0x0 (VTOR reset value): SP + Reset.
    .section .vectors, "a"
    .global __vectors
__vectors:
    .word __stack_top
    .word Reset_Handler
