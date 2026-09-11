#include "core_bytes.hpp"

static constexpr u64 K_REPEAT_01 = 0x0101010101010101ULL;
static constexpr u64 K_REPEAT_80 = 0x8080808080808080ULL;

extern "C" {

bool core_bytes_equal(const u8* _Nullable a, const u8* _Nullable b, usize len) noexcept {
    if (len == 0 || a == b) {
        return true;
    }
    if (a == nullptr || b == nullptr) {
        return false;
    }

    usize idx = 0;
#if defined(__clang__) || defined(__GNUC__)
    while (idx + 16U <= len) {
        u8x16 c1;
        u8x16 c2;
        __builtin_memcpy(&c1, a + idx, sizeof(u8x16));
        __builtin_memcpy(&c2, b + idx, sizeof(u8x16));
        u64x2 diff = reinterpret_cast<u64x2>(c1 ^ c2);
        if ((diff[0] | diff[1]) != 0) {
            return false;
        }
        idx += 16U;
    }
#endif

    while (idx + 8U <= len) {
        u64 w1 = 0;
        u64 w2 = 0;
        __builtin_memcpy(&w1, a + idx, sizeof(u64));
        __builtin_memcpy(&w2, b + idx, sizeof(u64));
        if (w1 != w2) {
            return false;
        }
        idx += 8U;
    }

    while (idx < len) {
        if (a[idx] != b[idx]) {
            return false;
        }
        idx += 1U;
    }

    return true;
}

isize core_bytes_find_byte(const u8* _Nullable data, usize len, u8 target) noexcept {
    if (data == nullptr || len == 0) {
        return -1;
    }

    usize idx = 0;
    const u32 n32 = static_cast<u32>(target) * 0x01010101U;
    const u64 needle64 = (static_cast<u64>(n32) << 32U) | static_cast<u64>(n32);

    while (idx + 8U <= len) {
        u64 word = 0;
        __builtin_memcpy(&word, data + idx, sizeof(u64));

        const u64 diff = word ^ needle64;
        const u64 match = (diff - K_REPEAT_01) & (~diff) & K_REPEAT_80;
        if (match != 0) {
            const usize byte_offset = static_cast<usize>(__builtin_ctzll(match)) / 8U;
            return static_cast<isize>(idx + byte_offset);
        }
        idx += 8U;
    }

    while (idx < len) {
        if (data[idx] == target) {
            return static_cast<isize>(idx);
        }
        idx += 1U;
    }

    return -1;
}

u32 core_bytes_crc32(u32 init_crc, const u8* _Nullable data, usize len) noexcept {
    if (data == nullptr || len == 0) {
        return init_crc;
    }

    u32 crc = ~init_crc;
    for (usize i = 0; i < len; ++i) {
        crc ^= static_cast<u32>(data[i]);
        for (u32 k = 0; k < 8U; ++k) {
            const u32 mask = static_cast<u32>(0U - (crc & 1U));
            crc = (crc >> 1U) ^ (0xEDB88320U & mask);
        }
    }
    return ~crc;
}

void core_bytes_to_hex(const u8* _Nonnull src, usize len, char* _Nonnull dst) noexcept {
    static const char hex_chars[] = "0123456789abcdef";
    for (usize i = 0; i < len; ++i) {
        const u32 b = static_cast<u32>(src[i]);
        dst[i * 2U] = hex_chars[(b >> 4U) & 0x0FU];
        dst[(i * 2U) + 1U] = hex_chars[b & 0x0FU];
    }
}

} // extern "C"
