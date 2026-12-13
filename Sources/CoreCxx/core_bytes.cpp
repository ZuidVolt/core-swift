#include "core_bytes.hpp"

namespace {

#if !defined(__ARM_FEATURE_CRC32) && defined(__BYTE_ORDER__) &&                                    \
    (__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
struct CoreCrc32Tables {
    u32 t[8][256];
};

constexpr CoreCrc32Tables make_crc32_tables() noexcept {
    CoreCrc32Tables r{};
    for (u32 i = 0; i < 256U; ++i) {
        u32 c = i;
        for (u32 k = 0; k < 8U; ++k) {
            const u32 mask = static_cast<u32>(0U - (c & 1U));
            c = (c >> 1U) ^ (0xEDB88320U & mask);
        }
        r.t[0][i] = c;
    }
    for (u32 i = 0; i < 256U; ++i) {
        for (u32 s = 1; s < 8U; ++s) {
            r.t[s][i] = (r.t[s - 1][i] >> 8U) ^ r.t[0][r.t[s - 1][i] & 0xFFU];
        }
    }
    return r;
}

constexpr CoreCrc32Tables K_CRC32_TABLES = make_crc32_tables();
#endif

struct CoreB64DecodeTable {
    u8 t[256];
};

constexpr CoreB64DecodeTable make_b64_decode_table(bool url_safe) noexcept {
    CoreB64DecodeTable r{};
    for (u32 i = 0; i < 256U; ++i) {
        r.t[i] = 0xFFU;
    }
    for (u8 i = 0; i < 26U; ++i) {
        r.t[static_cast<u8>('A') + i] = i;
        r.t[static_cast<u8>('a') + i] = static_cast<u8>(i + 26U);
    }
    for (u8 i = 0; i < 10U; ++i) {
        r.t[static_cast<u8>('0') + i] = static_cast<u8>(i + 52U);
    }
    r.t[static_cast<u8>(url_safe ? '-' : '+')] = 62U;
    r.t[static_cast<u8>(url_safe ? '_' : '/')] = 63U;
    return r;
}

constexpr CoreB64DecodeTable K_B64_DEC_STD = make_b64_decode_table(false);
constexpr CoreB64DecodeTable K_B64_DEC_URL = make_b64_decode_table(true);

} // namespace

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
#if defined(__ARM_FEATURE_CRC32) && defined(__clang__)
    while (len >= 8U) {
        u64 word = 0;
        __builtin_memcpy(&word, data, sizeof(u64));
        crc = __builtin_arm_crc32d(crc, word);
        data += 8U;
        len -= 8U;
    }
    while (len > 0U) {
        crc = __builtin_arm_crc32b(crc, *data++);
        len -= 1U;
    }
#elif defined(__BYTE_ORDER__) && (__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__)
    while (len >= 8U) {
        u32 lo = 0;
        u32 hi = 0;
        __builtin_memcpy(&lo, data, sizeof(u32));
        __builtin_memcpy(&hi, data + 4U, sizeof(u32));
        lo ^= crc;
        crc = K_CRC32_TABLES.t[7][lo & 0xFFU] ^ K_CRC32_TABLES.t[6][(lo >> 8U) & 0xFFU] ^
              K_CRC32_TABLES.t[5][(lo >> 16U) & 0xFFU] ^ K_CRC32_TABLES.t[4][lo >> 24U] ^
              K_CRC32_TABLES.t[3][hi & 0xFFU] ^ K_CRC32_TABLES.t[2][(hi >> 8U) & 0xFFU] ^
              K_CRC32_TABLES.t[1][(hi >> 16U) & 0xFFU] ^ K_CRC32_TABLES.t[0][hi >> 24U];
        data += 8U;
        len -= 8U;
    }
    while (len > 0U) {
        crc = (crc >> 8U) ^ K_CRC32_TABLES.t[0][(crc ^ *data++) & 0xFFU];
        len -= 1U;
    }
#else
    for (usize i = 0; i < len; ++i) {
        crc ^= static_cast<u32>(data[i]);
        for (u32 k = 0; k < 8U; ++k) {
            const u32 mask = static_cast<u32>(0U - (crc & 1U));
            crc = (crc >> 1U) ^ (0xEDB88320U & mask);
        }
    }
#endif
    return ~crc;
}

void core_bytes_to_hex(const u8* _Nonnull src, usize len, char* _Nonnull dst) noexcept {
    static constexpr u8 hex_chars[17] = "0123456789abcdef";
    usize i = 0;
#if defined(__clang__) && (defined(__aarch64__) || defined(__x86_64__))
    constexpr u8 kA = static_cast<u8>('a' - '0' - 10);
    const u8x16 m0f = {
        0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F,
        0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F, 0x0F,
    };
    const u8x16 k9 = {9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9};
    const u8x16 k0 = {
        '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0', '0',
    };
    const u8x16 kadj = {kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA, kA};
    for (; i + 16U <= len; i += 16U) {
        u8x16 v;
        __builtin_memcpy(&v, src + i, 16U);
        const u8x16 hi = v >> 4U;
        const u8x16 lo = v & m0f;
        const u8x16 hi_c = hi + k0 + (static_cast<u8x16>(hi > k9) & kadj);
        const u8x16 lo_c = lo + k0 + (static_cast<u8x16>(lo > k9) & kadj);
        const u8x16 out0 = __builtin_shufflevector(hi_c, lo_c, 0, 16, 1, 17, 2, 18, 3, 19, 4, 20, 5,
                                                   21, 6, 22, 7, 23);
        const u8x16 out1 = __builtin_shufflevector(hi_c, lo_c, 8, 24, 9, 25, 10, 26, 11, 27, 12, 28,
                                                   13, 29, 14, 30, 15, 31);
        __builtin_memcpy(dst + (2U * i), &out0, 16U);
        __builtin_memcpy(dst + (2U * i) + 16U, &out1, 16U);
    }
#endif
    for (; i < len; ++i) {
        const u32 b = static_cast<u32>(src[i]);
        dst[i * 2U] = static_cast<char>(hex_chars[(b >> 4U) & 0x0FU]);
        dst[(i * 2U) + 1U] = static_cast<char>(hex_chars[b & 0x0FU]);
    }
}

usize core_bytes_b64_encode_blocks(const u8* _Nonnull src, usize len, u8* _Nonnull dst,
                                   const u8* _Nonnull alphabet) noexcept {
    usize i = 0;
    for (; i + 3U <= len; i += 3U) {
        const u32 v = (static_cast<u32>(src[i]) << 16U) | (static_cast<u32>(src[i + 1U]) << 8U) |
                      static_cast<u32>(src[i + 2U]);
        dst[0] = alphabet[(v >> 18U) & 63U];
        dst[1] = alphabet[(v >> 12U) & 63U];
        dst[2] = alphabet[(v >> 6U) & 63U];
        dst[3] = alphabet[v & 63U];
        dst += 4U;
    }
    return i;
}

usize core_bytes_b64_decode_blocks(const u8* _Nonnull src, usize len, u8* _Nonnull dst,
                                   bool url_safe) noexcept {
    const u8* dec_table = url_safe ? K_B64_DEC_URL.t : K_B64_DEC_STD.t;
    usize i = 0;
    for (; i + 4U <= len; i += 4U) {
        const u32 a = dec_table[src[i]];
        const u32 b = dec_table[src[i + 1U]];
        const u32 c = dec_table[src[i + 2U]];
        const u32 d = dec_table[src[i + 3U]];
        if (((a | b | c | d) & 0x80U) != 0U) {
            return static_cast<usize>(-1);
        }
        const u32 v = (a << 18U) | (b << 12U) | (c << 6U) | d;
        dst[0] = static_cast<u8>(v >> 16U);
        dst[1] = static_cast<u8>(v >> 8U);
        dst[2] = static_cast<u8>(v);
        dst += 3U;
    }
    return i;
}

} // extern "C"
