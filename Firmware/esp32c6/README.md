# CoreESP Firmware (Seeed Studio XIAO ESP32-C6)

Verified on **ESP32-C6FH4 (rev v0.2, 160 MHz RISC-V, 4 MB flash, USB-Serial/JTAG)** with **ESP-IDF v5.5** and **Swift 6.4.3 Embedded**.

## Key Linker Requirements (Proven on Hardware)
1. **`.got` / `.got.plt` → `drom_seg`:** Swift/LLVM on `riscv32` emits GOT relocations (e.g. `__stack_chk_guard`). ESP-IDF's `sections.ld` discards `.got.plt` by default, and placing `.got` in `sram_seg` after `_heap_start` causes `heap_init` to overwrite `.got` at boot. `patch_sections_ld.cmake` places `.got` and `.got.plt` in `drom_seg` (read-only flash).
2. **Discard `.swift_modhash`:** Prevents GNU `ld` from placing `.swift_modhash` between `.flash.rodata` and `.flash.init_array`.

## Baseline Hardware Measurements (`core_esp_probe`)
- **App binary size:** `165.8 KB` (`84%` of 1 MB app partition free, including ESP-IDF + FreeRTOS + USB-Serial/JTAG + `Core` + `AsconHash256` + `SHA256` + `UUID.v4`)
- **Heap usage by `Core`:** `0 bytes` (`461,728 B` free before and after)
