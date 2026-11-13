// support.c — shared freestanding board support for the QEMU smoke harness.
//
// Per-board knobs via -D (see Firmware/qemu/<board>/):
//   UART_PL011 | UART_CMSDK   UART model
//   UART_BASE=0x...           UART0 base address
//
// Leaf shims the toolchain and the Swift runtime assume on hosted
// platforms. All are freestanding-safe (compiler headers only, no traps
// except the deliberate halts):
//   * memset/memcpy/memmove: compiler-emitted block operations. Byte-wise
//     and overlap-safe (memmove).
//   * __stack_chk_guard/__stack_chk_fail: Swift emits stack protectors even
//     under Embedded. We KEEP the protection: a fixed canary (NOT random -
//     noted) plus a halt on mismatch. Real firmware should seed the canary
//     from a TRNG at boot.
//   * arc4random_buf: referenced by the Swift stdlib Hasher seed
//     initializer. Deterministic LCG fill. NOT cryptographic. Real boards
//     must route this to the SoC RNG.
//   * free/posix_memalign: the Swift runtime references these for box/error
//     allocation. Bare-metal firmware provides no heap unless it opts in
//     (cf. CorePico.installHeap). These deliberately TRAP instead of
//     silently bump-allocating: reaching them means a live path allocates,
//     which the smoke must surface rather than hide.

#include <stddef.h>
#include <stdint.h>

void *memset(void *d, int c, size_t n) {
    uint8_t *p = (uint8_t *)d;
    for (size_t i = 0; i < n; i++) {
        p[i] = (uint8_t)c;
    }
    return d;
}

void *memcpy(void *d, const void *s, size_t n) {
    uint8_t *dp = (uint8_t *)d;
    const uint8_t *sp = (const uint8_t *)s;
    for (size_t i = 0; i < n; i++) {
        dp[i] = sp[i];
    }
    return d;
}

void *memmove(void *d, const void *s, size_t n) {
    uint8_t *dp = (uint8_t *)d;
    const uint8_t *sp = (const uint8_t *)s;
    if (dp < sp) {
        for (size_t i = 0; i < n; i++) {
            dp[i] = sp[i];
        }
    } else if (dp > sp) {
        for (size_t i = n; i > 0; i--) {
            dp[i - 1] = sp[i - 1];
        }
    }
    return d;
}

uintptr_t __stack_chk_guard = (uintptr_t)0x5A5A5AA5UL;

void __stack_chk_fail(void) {
    __builtin_trap();
}

void free(void *p) {
    (void)p;
    __builtin_trap();
}

int posix_memalign(void **memptr, size_t align, size_t size) {
    (void)memptr;
    (void)align;
    (void)size;
    __builtin_trap();
    return 0;
}

// 32-bit LCG: no 64-bit multiplies, so no compiler-rt helpers are needed
// on 32-bit targets (M33/RV32 lack 64-bit multiply instructions).
// ARM EABI memory aliases emitted by the compiler on 32-bit ARM targets
// (e.g. __aeabi_memclr from zeroed stores). All route into the byte-wise
// primitives above. Note __aeabi_memset takes (dest, n, c) — unlike memset.
void __aeabi_memclr(void *d, size_t n) { memset(d, 0, n); }
void __aeabi_memclr4(void *d, size_t n) { memset(d, 0, n); }
void __aeabi_memclr8(void *d, size_t n) { memset(d, 0, n); }
void __aeabi_memset(void *d, size_t n, int c) { memset(d, c, n); }
void __aeabi_memcpy(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memcpy4(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memcpy8(void *d, const void *s, size_t n) { memcpy(d, s, n); }
void __aeabi_memmove(void *d, const void *s, size_t n) { memmove(d, s, n); }
void __aeabi_memmove4(void *d, const void *s, size_t n) { memmove(d, s, n); }
void __aeabi_memmove8(void *d, const void *s, size_t n) { memmove(d, s, n); }

static uint32_t rngState = 0x12345678UL;

void arc4random_buf(void *buf, size_t n) {
    uint8_t *p = (uint8_t *)buf;
    for (size_t i = 0; i < n; i++) {
        rngState = rngState * 1664525UL + 1013904223UL;
        p[i] = (uint8_t)(rngState >> 24);
    }
}

// --- UART ---

#ifndef UART_BASE
#error "support.c needs -DUART_BASE=0x... and -DUART_PL011 or -DUART_CMSDK"
#endif

#if defined(UART_CMSDK)
// ARM CMSDK APB UART (MPS2/MPS3): DATA @0x0, STATE @0x4 (TXFULL bit 0),
// CTRL @0x8 (TX_EN bit 0). Transmission is DROPPED unless TX_EN is set,
// so uart_init() must run before any output. Verified against QEMU's
// hw/char/cmsdk-apb-uart.c.
#define UART_DATA_OFF 0x00u
#define UART_STATE_OFF 0x04u
#define UART_CTRL_OFF 0x08u
#define UART_TXFULL 0x01u

void uart_init(void) {
    *(volatile uint32_t *)((uintptr_t)UART_BASE + UART_CTRL_OFF) = 0x01u;
}

void uart_putc(char c) {
    while ((*(volatile uint32_t *)((uintptr_t)UART_BASE + UART_STATE_OFF) & UART_TXFULL) != 0u) {}
    *(volatile uint32_t *)((uintptr_t)UART_BASE + UART_DATA_OFF) = (uint32_t)(uint8_t)c;
}
#elif defined(UART_PL011)
// ARM PL011 (raspi): DR @0x0, FR @0x18 (TXFF bit 5). Transmits
// from reset; no init needed.
#define UART_DR_OFF 0x00u
#define UART_FR_OFF 0x18u
#define UART_TXFF 0x20u

void uart_init(void) {}

void uart_putc(char c) {
    while ((*(volatile uint32_t *)((uintptr_t)UART_BASE + UART_FR_OFF) & UART_TXFF) != 0u) {}
    *(volatile uint32_t *)((uintptr_t)UART_BASE + UART_DR_OFF) = (uint32_t)(uint8_t)c;
}
#elif defined(UART_16550)
// 16550A (RISC-V virt @0x10000000): THR @0x0, LSR @0x5 (THRE bit 5).
// QEMU ignores baud setup; THR writes transmit immediately.
#define UART_THR_OFF 0x00u
#define UART_LSR_OFF 0x05u
#define UART_THRE 0x20u

void uart_init(void) {}

void uart_putc(char c) {
    while ((*(volatile uint8_t *)((uintptr_t)UART_BASE + UART_LSR_OFF) & UART_THRE) == 0u) {}
    *(volatile uint8_t *)((uintptr_t)UART_BASE + UART_THR_OFF) = (uint8_t)c;
}
#else
#error "support.c needs -DUART_PL011, -DUART_CMSDK, or -DUART_16550"
#endif

void uart_puts(const char *s) {
    while (*s != '\0') {
        uart_putc(*s);
        s++;
    }
}
