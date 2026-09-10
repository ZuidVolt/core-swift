#include "core_string_simd.hpp"

// ============================================================================
// Freestanding Word-at-a-Time and Vectorized Operations
// ============================================================================

static constexpr u64 K_REPEAT_01 = 0x0101010101010101ULL;
static constexpr u64 K_REPEAT_80 = 0x8080808080808080ULL;

extern "C" {

isize core_simd_find_byte(const u8* data, usize len, u8 needle) noexcept {
    if (data == nullptr || len == 0) {
        return -1;
    }

    usize idx = 0;
    const u32 n32 = static_cast<u32>(needle) * 0x01010101U;
    const u64 needle64 = (static_cast<u64>(n32) << 32U) | static_cast<u64>(n32);

    // Word-at-a-time search (8 bytes per iteration)
    while (idx + 8 <= len) {
        u64 word = 0;
        __builtin_memcpy(&word, data + idx, sizeof(u64));

        const u64 diff = word ^ needle64;
        const u64 match = (diff - K_REPEAT_01) & (~diff) & K_REPEAT_80;
        if (match != 0) {
            const usize byte_offset = static_cast<usize>(__builtin_ctzll(match)) / 8U;
            return static_cast<isize>(idx + byte_offset);
        }
        idx += 8;
    }

    // Scalar cleanup for remaining bytes
    while (idx < len) {
        if (data[idx] == needle) {
            return static_cast<isize>(idx);
        }
        idx += 1;
    }

    return -1;
}

i32 core_simd_is_ascii(const u8* data, usize len) noexcept {
    if (data == nullptr || len == 0) {
        return 1;
    }

    usize idx = 0;

    // Word-at-a-time check (8 bytes per iteration)
    while (idx + 8 <= len) {
        u64 word = 0;
        __builtin_memcpy(&word, data + idx, sizeof(u64));

        if ((word & K_REPEAT_80) != 0) {
            return 0;
        }
        idx += 8;
    }

    // Scalar cleanup
    while (idx < len) {
        if (data[idx] >= 0x80) {
            return 0;
        }
        idx += 1;
    }

    return 1;
}

i32 core_simd_memcmp(const void* s1, const void* s2, usize len) noexcept {
    if (s1 == s2 || len == 0) {
        return 0;
    }
    if (s1 == nullptr) {
        return -1;
    }
    if (s2 == nullptr) {
        return 1;
    }

    const auto* p1 = static_cast<const u8*>(s1);
    const auto* p2 = static_cast<const u8*>(s2);
    usize idx = 0;

    // Fast-forward identical 8-byte chunks
    while (idx + 8 <= len) {
        u64 w1 = 0;
        u64 w2 = 0;
        __builtin_memcpy(&w1, p1 + idx, sizeof(u64));
        __builtin_memcpy(&w2, p2 + idx, sizeof(u64));

        if (w1 != w2) {
            break;
        }
        idx += 8;
    }

    // Byte-by-byte lexicographical comparison
    while (idx < len) {
        if (p1[idx] != p2[idx]) {
            return (p1[idx] < p2[idx]) ? -1 : 1;
        }
        idx += 1;
    }

    return 0;
}

} // extern "C"
