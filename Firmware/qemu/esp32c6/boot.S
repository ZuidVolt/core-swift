    // Minimal RV32 startup for QEMU virt: set sp, zero .bss, run init_array,
    // call firmware_main, print "HI" over the 16550A, halt. Single hart
    // (-smp 1): no election needed. No CSRs touched: M-mode and S-mode safe.
    .option arch, rv32imac
    .section .text.boot, "ax"
    .global _start
    .type _start, %function
_start:
    la sp, __stack_top
    la t0, __bss_start
    la t1, __bss_end
    bgeu t0, t1, .Lbss_done
.Lbss_loop:
    sw zero, 0(t0)
    addi t0, t0, 4
    bltu t0, t1, .Lbss_loop
.Lbss_done:
    la s0, __init_array_start
    la s1, __init_array_end
.Linit_loop:
    beq s0, s1, .Linit_done
    lw t0, 0(s0)
    addi s0, s0, 4
    jalr ra, 0(t0)
    j .Linit_loop
.Linit_done:
    call firmware_main
    // Fall-through hello proves the full path executed (16550A @0x10000000:
    // THR @0x0, LSR.TX-empty bit 5 @0x5).
    li t1, 0x10000000
    li t0, 'H'
    jal .Lputc
    li t0, 'I'
    jal .Lputc
    li t0, '\n'
    jal .Lputc
.Lhang:
    wfi
    j .Lhang
.Lputc:
    // t1 = base, t0 = char; poll LSR.THRE (bit 5)
    li t2, 5
    add t2, t1, t2
.Lpoll:
    lbu t3, 0(t2)
    andi t3, t3, 0x20
    beqz t3, .Lpoll
    sb t0, 0(t1)
    ret
