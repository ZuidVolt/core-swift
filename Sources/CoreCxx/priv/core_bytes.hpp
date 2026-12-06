#pragma once
#include "core_freestanding.hpp"

#ifdef __cplusplus
extern "C" {
#endif

/// Compares two byte sequences of length `len` for equality using word-at-a-time comparison.
CR_NODISCARD bool core_bytes_equal(const u8* _Nullable a, const u8* _Nullable b,
                                   usize len) noexcept;

/// Scans for the first occurrence of `target` byte in `data`. Returns 0-based index or -1 if not
/// found.
CR_NODISCARD isize core_bytes_find_byte(const u8* _Nullable data, usize len, u8 target) noexcept;

/// Computes IEEE 802.3 CRC32 checksum over `data`.
CR_NODISCARD u32 core_bytes_crc32(u32 init_crc, const u8* _Nullable data, usize len) noexcept;

/// Converts `len` binary bytes into `len * 2` lowercase hexadecimal ASCII characters.
void core_bytes_to_hex(const u8* _Nonnull src, usize len, char* _Nonnull dst) noexcept;

#ifdef __cplusplus
}
#endif
