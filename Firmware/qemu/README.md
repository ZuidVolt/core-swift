# Firmware/QEMU board smoke packs

Link Core into real bare-metal firmware, boot it in QEMU, and require
`FIRMWARE RESULT: PASS` on the serial console. Compile-to-object proves the
guards agree; only link+run proves IO-free Core actually executes on silicon
(or its emulation).

## Boards

| Dir | Target | QEMU machine | UART | Link base | Notes |
|---|---|---|---|---|---|
| `zero2w/` | aarch64-none-none-elf (Cortex-A53) | `raspi3b` | PL011 @0x3F201000 | 0x80000 | Secondary cores parked via MPIDR; TX needs no setup |
| `pico2/` | armv8m.main-none-none-eabi (Cortex-M33) | `mps2-an505` | CMSDK @0x40200000 | **0x10000000** | TZ board boots secure from `init-svtor`; `CTRL.TX_EN` must be set or TX is silently dropped |
| `esp32c6/` | riscv32-none-none-eabi (RV32IMAC) | `virt` (+`-bios none -smp 1`) | **16550A @0x10000000** (not PL011) | 0x80000000 | Default BIOS overlaps the load address; `-bios none -smp 1` keeps one M-mode hart |

`zero2w` ≈ Pi Zero 2W (quad A53), `pico2` ≈ Pico 2's M33 cluster,
`esp32c6` ≈ XIAO ESP32-C6's RV32 core (ISA-level; ESP32-C6 peripherals are
only in Espressif's QEMU fork).

## Layout

- `shared/support.c` — freestanding shims: memset/memcpy/memmove,
  ARM EABI aliases, stack guard, deterministic `arc4random_buf` (NOT
  cryptographic — route to the SoC RNG on hardware), trapping
  `free`/`posix_memalign` (a reached trap proves a live heap path instead
  of hiding it), and the UART drivers. Per-board knobs:
  `-DUART_PL011|-DUART_CMSDK|-DUART_16550 -DUART_BASE=0x...`.
- `shared/firmware.swift` — one firmware for all boards: T1 Duration math,
  T2 Swift global init, T3 `FS.File.backend.platform == .freestanding`
  (proves Core's own global initializer ran; zeroed memory reads `.darwin`).
  Closure-free by necessity (capturing closures lower to heap boxes).
- `<board>/boot.S` — reset: park secondaries (where applicable), stack,
  `.bss`, `.init_array`, call `firmware_main`, fall-through hello, halt.
- `<board>/link.ld` — memory layout with `KEEP(.init_array)` and stack top.

## Run

Via the check (builds everything, links, boots, greps):

```
./Scripts/EmbeddedCheck        # includes the QEMU stage
```

Manually with Seal (see `Scripts/Seal.swift`; it owns the verbose steps):

```
Seal cc --target=aarch64-none-none-elf --mcpu=cortex-a53 \
    -D "UART_PL011 UART_BASE=0x3F201000" -o boot.o Firmware/qemu/zero2w/boot.S
Seal cc --target=aarch64-none-none-elf --mcpu=cortex-a53 \
    -D "UART_PL011 UART_BASE=0x3F201000" -o support.o Firmware/qemu/shared/support.c
# swiftc firmware.swift (Embedded + Extern, board triple, -I <Core.swiftmodule dir>)
Seal link --target=aarch64-none-none-elf --mcpu=cortex-a53 \
    -T Firmware/qemu/zero2w/link.ld --gc-sections --fuse-ld=lld \
    -o fw.elf boot.o firmware.o support.o <Core.o> <libCoreCxx.a>
Seal qemu --kernel=fw.elf --machine=raspi3b \
    --expect="FIRMWARE RESULT: PASS" --timeout=15
```

## Findings that shaped this layout

- MPS2 boots from `init-svtor`, not from 0x0: mps2-an505 vectors at
  0x10000000 (verified via QEMU monitor `info qtree`). Linking at 0x0
  lockups reading garbage vectors — the first time link address mattered.
- CMSDK UART silently drops TX unless `CTRL.TX_EN` is set (verified against
  QEMU's `hw/char/cmsdk-apb-uart.c`: TXFULL stays set forever otherwise,
  so a blind FR poll hangs).
- RISC-V `virt` is a 16550A at 0x10000000, not a PL011 at 0x09000000
  (that address is the AArch64 virt map; GDB `memory read` proved it
  unmapped here).
- QEMU's default RISC-V BIOS overlaps a 0x80000000 load; `-bios none`
  keeps one M-mode hart at the ELF entry.
- Swift `StaticString.utf8Start` traversal miscompiles under `-Osize`
  Embedded here; all firmware text goes out as C string literals instead.
