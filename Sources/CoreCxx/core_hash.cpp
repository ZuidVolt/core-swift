// Sources/CoreCxx/core_hash.cpp
//
// Header-free freestanding C++20 SHA-256 (FIPS 180-4) and BLAKE2s-256 (RFC 7693).
// Zero heap allocations, zero standard library headers, Embedded-safe across
// ARM64, x86_64, ARM Cortex-M (RP2040/RP2350), and RISC-V (ESP32-C6).

#include "core_cxx_abi.h"

namespace {

inline u32 rotr32(u32 x, u32 n) noexcept {
    return (x >> n) | (x << (32U - n));
}

inline u32 load_be32(const u8* p) noexcept {
    return (static_cast<u32>(p[0]) << 24U) | (static_cast<u32>(p[1]) << 16U) |
           (static_cast<u32>(p[2]) << 8U) | static_cast<u32>(p[3]);
}

inline void store_be32(u8* p, u32 v) noexcept {
    p[0] = static_cast<u8>(v >> 24U);
    p[1] = static_cast<u8>(v >> 16U);
    p[2] = static_cast<u8>(v >> 8U);
    p[3] = static_cast<u8>(v);
}

inline u32 load_le32(const u8* _Nonnull p) noexcept {
    return static_cast<u32>(p[0]) | (static_cast<u32>(p[1]) << 8U) |
           (static_cast<u32>(p[2]) << 16U) | (static_cast<u32>(p[3]) << 24U);
}

inline void store_le32(u8* p, u32 v) noexcept {
    p[0] = static_cast<u8>(v);
    p[1] = static_cast<u8>(v >> 8U);
    p[2] = static_cast<u8>(v >> 16U);
    p[3] = static_cast<u8>(v >> 24U);
}

// ============================================================================
// SHA-256 (FIPS 180-4)
// ============================================================================

constexpr u32 kSha256K[64] = {
    0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U,
    0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU,
    0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU,
    0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U,
    0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
    0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
    0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U,
    0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
    0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U,
    0xc67178f2U,
};

inline void sha256_compress(u32 state[8], const u8 block[64]) noexcept {
#if defined(__clang__) && defined(__aarch64__) && defined(__ARM_FEATURE_SHA2) && !defined(CORE_NO_HW_CRYPTO)
    using u32x4 = u32 __attribute__((ext_vector_type(4)));

    auto sha256h = [](u32x4 abcd, u32x4 efgh, u32x4 wk) noexcept -> u32x4 {
        // NOLINTNEXTLINE(portability-no-assembler)
        asm("sha256h %q0, %q1, %2.4s" : "+w"(abcd) : "w"(efgh), "w"(wk));
        return abcd;
    };
    auto sha256h2 = [](u32x4 efgh, u32x4 abcd, u32x4 wk) noexcept -> u32x4 {
        // NOLINTNEXTLINE(portability-no-assembler)
        asm("sha256h2 %q0, %q1, %2.4s" : "+w"(efgh) : "w"(abcd), "w"(wk));
        return efgh;
    };
    auto sha256su0 = [](u32x4 w0, u32x4 w1) noexcept -> u32x4 {
        // NOLINTNEXTLINE(portability-no-assembler)
        asm("sha256su0 %0.4s, %1.4s" : "+w"(w0) : "w"(w1));
        return w0;
    };
    auto sha256su1 = [](u32x4 w0, u32x4 w2, u32x4 w3) noexcept -> u32x4 {
        // NOLINTNEXTLINE(portability-no-assembler)
        asm("sha256su1 %0.4s, %1.4s, %2.4s" : "+w"(w0) : "w"(w2), "w"(w3));
        return w0;
    };
    auto load_k = [](usize idx) noexcept -> u32x4 {
        return u32x4{kSha256K[idx], kSha256K[idx + 1], kSha256K[idx + 2], kSha256K[idx + 3]};
    };
    auto load_msg = [block](usize idx) noexcept -> u32x4 {
        return u32x4{
            load_be32(block + ((idx + 0) * 4)),
            load_be32(block + ((idx + 1) * 4)),
            load_be32(block + ((idx + 2) * 4)),
            load_be32(block + ((idx + 3) * 4)),
        };
    };

    const u32x4 abcd_init = u32x4{state[0], state[1], state[2], state[3]};
    const u32x4 efgh_init = u32x4{state[4], state[5], state[6], state[7]};
    u32x4 abcd = abcd_init;
    u32x4 efgh = efgh_init;

    u32x4 m0 = load_msg(0);
    u32x4 m1 = load_msg(4);
    u32x4 m2 = load_msg(8);
    u32x4 m3 = load_msg(12);

    auto round4 = [&](u32x4 m, usize k_idx) noexcept {
        const u32x4 wk = m + load_k(k_idx);
        const u32x4 prev_abcd = abcd;
        abcd = sha256h(abcd, efgh, wk);
        efgh = sha256h2(efgh, prev_abcd, wk);
    };

    // Rounds 0..15
    round4(m0, 0);
    round4(m1, 4);
    round4(m2, 8);
    round4(m3, 12);

    // Rounds 16..63 (3 groups of 16 rounds)
    for (usize r = 16; r < 64; r += 16) {
        m0 = sha256su1(sha256su0(m0, m1), m2, m3);
        round4(m0, r + 0);
        m1 = sha256su1(sha256su0(m1, m2), m3, m0);
        round4(m1, r + 4);
        m2 = sha256su1(sha256su0(m2, m3), m0, m1);
        round4(m2, r + 8);
        m3 = sha256su1(sha256su0(m3, m0), m1, m2);
        round4(m3, r + 12);
    }

    abcd += abcd_init;
    efgh += efgh_init;
    state[0] = abcd[0];
    state[1] = abcd[1];
    state[2] = abcd[2];
    state[3] = abcd[3];
    state[4] = efgh[0];
    state[5] = efgh[1];
    state[6] = efgh[2];
    state[7] = efgh[3];
#else
    u32 w[64];
    for (usize i = 0; i < 16; ++i) {
        w[i] = load_be32(block + i * 4);
    }
    for (usize i = 16; i < 64; ++i) {
        const u32 s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        const u32 s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }

    u32 a = state[0];
    u32 b = state[1];
    u32 c = state[2];
    u32 d = state[3];
    u32 e = state[4];
    u32 f = state[5];
    u32 g = state[6];
    u32 h = state[7];

    for (usize i = 0; i < 64; ++i) {
        const u32 S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        const u32 ch = (e & f) ^ ((~e) & g);
        const u32 temp1 = h + S1 + ch + kSha256K[i] + w[i];
        const u32 S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        const u32 maj = (a & b) ^ (a & c) ^ (b & c);
        const u32 temp2 = S0 + maj;

        h = g;
        g = f;
        f = e;
        e = d + temp1;
        d = c;
        c = b;
        b = a;
        a = temp1 + temp2;
    }

    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
    state[5] += f;
    state[6] += g;
    state[7] += h;
#endif
}

// ============================================================================
// BLAKE2s-256 (RFC 7693)
// ============================================================================

constexpr u32 kBlake2sIV[8] = {
    0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU,
    0x510e527fU, 0x9b05688cU, 0x1f83d9abU, 0x5be0cd19U,
};

constexpr u8 kBlake2sSigma[10][16] = {
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3},
    {11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4},
    {7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8},
    {9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13},
    {2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9},
    {12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11},
    {13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10},
    {6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0},
};

inline void blake2s_g(u32& a, u32& b, u32& c, u32& d, u32 x, u32 y) noexcept {
    a = a + b + x;
    d = rotr32(d ^ a, 16);
    c = c + d;
    b = rotr32(b ^ c, 12);
    a = a + b + y;
    d = rotr32(d ^ a, 8);
    c = c + d;
    b = rotr32(b ^ c, 7);
}

inline void blake2s_compress(core_blake2s_ctx_t* ctx, const u8 block[64], bool is_last) noexcept {
    u32 m[16];
    for (usize i = 0; i < 16; ++i) {
        m[i] = load_le32(block + (i * 4));
    }

    u32 v[16];
    for (usize i = 0; i < 8; ++i) {
        v[i] = ctx->h[i];
        v[i + 8] = kBlake2sIV[i];
    }
    v[12] ^= ctx->t[0];
    v[13] ^= ctx->t[1];
    if (is_last) {
        v[14] = ~v[14];
    }

    for (usize r = 0; r < 10; ++r) {
        const u8* s = kBlake2sSigma[r];
        blake2s_g(v[0], v[4], v[8], v[12], m[s[0]], m[s[1]]);
        blake2s_g(v[1], v[5], v[9], v[13], m[s[2]], m[s[3]]);
        blake2s_g(v[2], v[6], v[10], v[14], m[s[4]], m[s[5]]);
        blake2s_g(v[3], v[7], v[11], v[15], m[s[6]], m[s[7]]);
        blake2s_g(v[0], v[5], v[10], v[15], m[s[8]], m[s[9]]);
        blake2s_g(v[1], v[6], v[11], v[12], m[s[10]], m[s[11]]);
        blake2s_g(v[2], v[7], v[8], v[13], m[s[12]], m[s[13]]);
        blake2s_g(v[3], v[4], v[9], v[14], m[s[14]], m[s[15]]);
    }

    for (usize i = 0; i < 8; ++i) {
        ctx->h[i] ^= v[i] ^ v[i + 8];
    }
}

inline void blake2s_inc_counter(core_blake2s_ctx_t* ctx, u32 inc) noexcept {
    ctx->t[0] += inc;
    if (ctx->t[0] < inc) {
        ctx->t[1] += 1U;
    }
}

} // namespace

extern "C" {

void core_sha256_init(core_sha256_ctx_t* ctx) noexcept {
    ctx->state[0] = 0x6a09e667U;
    ctx->state[1] = 0xbb67ae85U;
    ctx->state[2] = 0x3c6ef372U;
    ctx->state[3] = 0xa54ff53aU;
    ctx->state[4] = 0x510e527fU;
    ctx->state[5] = 0x9b05688cU;
    ctx->state[6] = 0x1f83d9abU;
    ctx->state[7] = 0x5be0cd19U;
    ctx->total_bytes = 0;
    ctx->buffer_len = 0;
    ctx->_pad = 0;
}

void core_sha256_update(core_sha256_ctx_t* ctx, const u8* data, usize len) noexcept {
    if (len == 0 || data == nullptr) {
        return;
    }
    ctx->total_bytes += static_cast<u64>(len);
    usize offset = 0;

    if (ctx->buffer_len > 0) {
        const usize take = (64U - ctx->buffer_len < len) ? (64U - ctx->buffer_len) : len;
        for (usize i = 0; i < take; ++i) {
            ctx->buffer[ctx->buffer_len + i] = data[i];
        }
        ctx->buffer_len += static_cast<u32>(take);
        offset += take;
        if (ctx->buffer_len == 64U) {
            sha256_compress(ctx->state, ctx->buffer);
            ctx->buffer_len = 0;
        }
    }

    while (offset + 64U <= len) {
        sha256_compress(ctx->state, data + offset);
        offset += 64U;
    }

    while (offset < len) {
        ctx->buffer[ctx->buffer_len++] = data[offset++];
    }
}

void core_sha256_final(core_sha256_ctx_t* ctx, u8* out_digest32) noexcept {
    const u64 bit_len = ctx->total_bytes * 8ULL;
    ctx->buffer[ctx->buffer_len++] = 0x80U;

    if (ctx->buffer_len > 56U) {
        while (ctx->buffer_len < 64U) {
            ctx->buffer[ctx->buffer_len++] = 0;
        }
        sha256_compress(ctx->state, ctx->buffer);
        ctx->buffer_len = 0;
    }

    while (ctx->buffer_len < 56U) {
        ctx->buffer[ctx->buffer_len++] = 0;
    }

    store_be32(ctx->buffer + 56, static_cast<u32>(bit_len >> 32U));
    store_be32(ctx->buffer + 60, static_cast<u32>(bit_len));
    sha256_compress(ctx->state, ctx->buffer);

    for (usize i = 0; i < 8; ++i) {
        store_be32(out_digest32 + (i * 4), ctx->state[i]);
    }
}

void core_blake2s_init(core_blake2s_ctx_t* ctx) noexcept {
    for (usize i = 0; i < 8; ++i) {
        ctx->h[i] = kBlake2sIV[i];
    }
    // Parameter block: digest_len = 32 (0x20), key_len = 0, fanout = 1, depth = 1 -> 0x01010020
    ctx->h[0] ^= 0x01010020U;
    ctx->t[0] = 0;
    ctx->t[1] = 0;
    ctx->buffer_len = 0;
    ctx->_pad = 0;
}

void core_blake2s_update(core_blake2s_ctx_t* ctx, const u8* data, usize len) noexcept {
    if (len == 0 || data == nullptr) {
        return;
    }
    usize offset = 0;
    while (offset < len) {
        if (ctx->buffer_len == 64U) {
            blake2s_inc_counter(ctx, 64U);
            blake2s_compress(ctx, ctx->buffer, false);
            ctx->buffer_len = 0;
        }
        const usize take =
            (64U - ctx->buffer_len < len - offset) ? (64U - ctx->buffer_len) : (len - offset);
        for (usize i = 0; i < take; ++i) {
            ctx->buffer[ctx->buffer_len + i] = data[offset + i];
        }
        ctx->buffer_len += static_cast<u32>(take);
        offset += take;
    }
}

void core_blake2s_final(core_blake2s_ctx_t* ctx, u8* out_digest32) noexcept {
    blake2s_inc_counter(ctx, ctx->buffer_len);
    while (ctx->buffer_len < 64U) {
        ctx->buffer[ctx->buffer_len++] = 0;
    }
    blake2s_compress(ctx, ctx->buffer, true);
    for (usize i = 0; i < 8; ++i) {
        store_le32(out_digest32 + (i * 4), ctx->h[i]);
    }
}

// ============================================================================
// Ascon-Hash256 (NIST SP 800-232, finalized August 2025)
// ============================================================================

static inline u64 rotr64(u64 x, u32 n) noexcept {
    return (x >> n) | (x << (64U - n));
}

static inline u64 load_le64(const u8* _Nonnull p) noexcept {
    return static_cast<u64>(p[0]) | (static_cast<u64>(p[1]) << 8U) |
           (static_cast<u64>(p[2]) << 16U) | (static_cast<u64>(p[3]) << 24U) |
           (static_cast<u64>(p[4]) << 32U) | (static_cast<u64>(p[5]) << 40U) |
           (static_cast<u64>(p[6]) << 48U) | (static_cast<u64>(p[7]) << 56U);
}

static inline void store_le64(u8* p, u64 v) noexcept {
    p[0] = static_cast<u8>(v);
    p[1] = static_cast<u8>(v >> 8U);
    p[2] = static_cast<u8>(v >> 16U);
    p[3] = static_cast<u8>(v >> 24U);
    p[4] = static_cast<u8>(v >> 32U);
    p[5] = static_cast<u8>(v >> 40U);
    p[6] = static_cast<u8>(v >> 48U);
    p[7] = static_cast<u8>(v >> 56U);
}

static inline void ascon_round(u64 s[5], u64 rc) noexcept {
    s[2] ^= rc;
    s[0] ^= s[4];
    s[4] ^= s[3];
    s[2] ^= s[1];

    const u64 t0 = (~s[0]) & s[1];
    const u64 t1 = (~s[1]) & s[2];
    const u64 t2 = (~s[2]) & s[3];
    const u64 t3 = (~s[3]) & s[4];
    const u64 t4 = (~s[4]) & s[0];

    s[0] ^= t1;
    s[1] ^= t2;
    s[2] ^= t3;
    s[3] ^= t4;
    s[4] ^= t0;

    s[1] ^= s[0];
    s[0] ^= s[4];
    s[3] ^= s[2];
    s[2] = ~s[2];

    s[0] ^= rotr64(s[0], 19) ^ rotr64(s[0], 28);
    s[1] ^= rotr64(s[1], 61) ^ rotr64(s[1], 39);
    s[2] ^= rotr64(s[2], 1) ^ rotr64(s[2], 6);
    s[3] ^= rotr64(s[3], 10) ^ rotr64(s[3], 17);
    s[4] ^= rotr64(s[4], 7) ^ rotr64(s[4], 41);
}

static inline void ascon_p12(u64 s[5]) noexcept {
    ascon_round(s, 0xf0ULL);
    ascon_round(s, 0xe1ULL);
    ascon_round(s, 0xd2ULL);
    ascon_round(s, 0xc3ULL);
    ascon_round(s, 0xb4ULL);
    ascon_round(s, 0xa5ULL);
    ascon_round(s, 0x96ULL);
    ascon_round(s, 0x87ULL);
    ascon_round(s, 0x78ULL);
    ascon_round(s, 0x69ULL);
    ascon_round(s, 0x5aULL);
    ascon_round(s, 0x4bULL);
}

void core_ascon256_init(core_ascon256_ctx_t* ctx) noexcept {
    // NIST SP 800-232 §5.1 Ascon-Hash256 IV = 0x0000080100cc0002 followed by p^12
    ctx->s[0] = 0x0000080100cc0002ULL;
    ctx->s[1] = 0;
    ctx->s[2] = 0;
    ctx->s[3] = 0;
    ctx->s[4] = 0;
    ascon_p12(ctx->s);
    ctx->buffer_len = 0;
    ctx->_pad = 0;
}

void core_ascon256_update(core_ascon256_ctx_t* ctx, const u8* data, usize len) noexcept {
    if (len == 0 || data == nullptr) {
        return;
    }
    usize offset = 0;
    if (ctx->buffer_len > 0) {
        const usize take = (8U - ctx->buffer_len < len) ? (8U - ctx->buffer_len) : len;
        for (usize i = 0; i < take; ++i) {
            ctx->buffer[ctx->buffer_len + i] = data[i];
        }
        ctx->buffer_len += static_cast<u32>(take);
        offset += take;
        if (ctx->buffer_len == 8U) {
            ctx->s[0] ^= load_le64(ctx->buffer);
            ascon_p12(ctx->s);
            ctx->buffer_len = 0;
        }
    }
    while (offset + 8U <= len) {
        ctx->s[0] ^= load_le64(data + offset);
        ascon_p12(ctx->s);
        offset += 8U;
    }
    while (offset < len) {
        ctx->buffer[ctx->buffer_len++] = data[offset++];
    }
}

void core_ascon256_final(core_ascon256_ctx_t* ctx, u8* out_digest32) noexcept {
    u64 last = 0;
    for (u32 i = 0; i < ctx->buffer_len; ++i) {
        last |= static_cast<u64>(ctx->buffer[i]) << (i * 8U);
    }
    last |= 0x01ULL << (ctx->buffer_len * 8U);
    ctx->s[0] ^= last;
    ascon_p12(ctx->s);

    store_le64(out_digest32 + 0, ctx->s[0]);
    ascon_p12(ctx->s);
    store_le64(out_digest32 + 8, ctx->s[0]);
    ascon_p12(ctx->s);
    store_le64(out_digest32 + 16, ctx->s[0]);
    ascon_p12(ctx->s);
    store_le64(out_digest32 + 24, ctx->s[0]);
}

// ============================================================================
// rapidhash (official wyhash successor, SMHasher3 #1 portable hash)
// ============================================================================

static inline void rapid_mum(u64* a, u64* b) noexcept {
#ifdef __SIZEOF_INT128__
    __uint128_t r = static_cast<__uint128_t>(*a) * static_cast<__uint128_t>(*b);
    *a = static_cast<u64>(r);
    *b = static_cast<u64>(r >> 64U);
#else
    u64 ha = *a >> 32U;
    u64 hb = *b >> 32U;
    u64 la = static_cast<u32>(*a);
    u64 lb = static_cast<u32>(*b);
    u64 rh = ha * hb;
    u64 rm0 = ha * lb;
    u64 rm1 = hb * la;
    u64 rl = la * lb;
    u64 t = rl + (rm0 << 32U);
    u64 c = t < rl ? 1ULL : 0ULL;
    u64 lo = t + (rm1 << 32U);
    c += lo < t ? 1ULL : 0ULL;
    u64 hi = rh + (rm0 >> 32U) + (rm1 >> 32U) + c;
    *a = lo;
    *b = hi;
#endif
}

static inline u64 rapid_mix(u64 a, u64 b) noexcept {
    rapid_mum(&a, &b);
    return a ^ b;
}

static inline u64 rapid_read_small(const u8* _Nonnull p, usize k) noexcept {
    return (static_cast<u64>(p[0]) << 56U) | (static_cast<u64>(p[k >> 1U]) << 32U) |
           static_cast<u64>(p[k - 1]);
}

u64 core_rapidhash(const u8* data, usize len, u64 seed) noexcept {
    constexpr u64 s0 = 0x2d358dccaa6c78a5ULL;
    constexpr u64 s1 = 0x8bb84b93962eacc9ULL;
    constexpr u64 s2 = 0x4b33a62ed433d4a3ULL;

    seed ^= rapid_mix(seed ^ s0, s1) ^ static_cast<u64>(len);
    u64 a = 0;
    u64 b = 0;

    if (data == nullptr || len == 0) {
        a = 0;
        b = 0;
    } else if (len <= 16) {
        if (len >= 4) {
            const u8* plast = data + len - 4;
            a = (static_cast<u64>(load_le32(data)) << 32U) | static_cast<u64>(load_le32(plast));
            const u64 delta = (len & 24U) >> (len >> 3U);
            b = (static_cast<u64>(load_le32(data + delta)) << 32U) |
                static_cast<u64>(load_le32(plast - delta));
        } else {
            a = rapid_read_small(data, len);
            b = 0;
        }
    } else {
        usize i = len;
        const u8* p = data;
        if (i > 48) {
            u64 see1 = seed;
            u64 see2 = seed;
            do {
                seed = rapid_mix(load_le64(p) ^ s0, load_le64(p + 8) ^ seed);
                see1 = rapid_mix(load_le64(p + 16) ^ s1, load_le64(p + 24) ^ see1);
                see2 = rapid_mix(load_le64(p + 32) ^ s2, load_le64(p + 40) ^ see2);
                p += 48;
                i -= 48;
            } while (i >= 48);
            seed ^= see1 ^ see2;
        }
        if (i > 16) {
            seed = rapid_mix(load_le64(p) ^ s2, load_le64(p + 8) ^ seed ^ s1);
            if (i > 32) {
                seed = rapid_mix(load_le64(p + 16) ^ s2, load_le64(p + 24) ^ seed);
            }
        }
        a = load_le64(p + i - 16);
        b = load_le64(p + i - 8);
    }

    a ^= s1;
    b ^= seed;
    rapid_mum(&a, &b);
    return rapid_mix(a ^ s0 ^ static_cast<u64>(len), b ^ s1);
}

} // extern "C"
