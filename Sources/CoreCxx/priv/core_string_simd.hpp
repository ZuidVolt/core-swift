#pragma once
#include "core_freestanding.hpp"

// ============================================================================
// Freestanding String View & SIMD Acceleration Leaf
// ============================================================================

#ifdef __cplusplus
extern "C" {
#endif

typedef struct core_string_view {
    const char* _Nullable data;
    usize length;

#ifdef __cplusplus
    constexpr core_string_view() noexcept : data(nullptr), length(0) {}
    constexpr core_string_view(const char* _Nullable d, usize l) noexcept : data(d), length(l) {}

    constexpr const char* _Nullable data_ptr() const noexcept { return data; }
    constexpr usize size() const noexcept { return length; }
    constexpr bool empty() const noexcept { return length == 0; }

    constexpr char operator[](usize idx) const noexcept { return data[idx]; }

    constexpr bool operator==(const core_string_view& other) const noexcept {
        if (length != other.length) {
            return false;
        }
        if (data == other.data) {
            return true;
        }
        if (data == nullptr || other.data == nullptr) {
            return false;
        }
        for (usize i = 0; i < length; ++i) {
            if (data[i] != other.data[i]) {
                return false;
            }
        }
        return true;
    }
#endif
} core_string_view;

/// Finds the first index of `needle` in `data` within `len` bytes.
/// Returns the 0-based index if found, or -1 if not found.
CR_NODISCARD isize core_simd_find_byte(const u8* _Nullable data, usize len, u8 needle) noexcept;

/// Checks whether all bytes in `data` up to `len` are valid 7-bit ASCII (< 0x80).
/// Returns 1 if all bytes are ASCII, 0 otherwise.
CR_NODISCARD i32 core_simd_is_ascii(const u8* _Nullable data, usize len) noexcept;

/// Compares two memory buffers lexicographically.
/// Returns < 0 if s1 < s2, 0 if s1 == s2, and > 0 if s1 > s2.
CR_NODISCARD i32 core_simd_memcmp(const void* _Nullable s1, const void* _Nullable s2,
                                  usize len) noexcept;

#ifdef __cplusplus
}
#endif
