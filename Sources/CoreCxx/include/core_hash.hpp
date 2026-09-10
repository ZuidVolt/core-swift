#pragma once
#include "core_concepts.hpp"
#include "core_freestanding.hpp"

// ============================================================================
// Freestanding Hash Core (Wyhash64 & SplitMix64)
// ============================================================================

#ifdef __cplusplus
extern "C" {
#endif

/// 64-bit SplitMix64 integer avalanche permutation.
/// Guarantees uniform bit distribution for 64-bit integer values in ~2 CPU cycles.
CR_NODISCARD static constexpr u64 core_splitmix64(u64 x) noexcept {
    x ^= x >> 30U;
    x *= 0xbf58476d1ce4e5b9ULL;
    x ^= x >> 27U;
    x *= 0x94d049bb133111ebULL;
    x ^= x >> 31U;
    return x;
}

#ifdef __SIZEOF_INT128__
static inline u64 _core_wymum(u64 a_val, u64 b_val) noexcept {
    unsigned __int128 r = (unsigned __int128)a_val * (unsigned __int128)b_val;
    return (u64)(r ^ (r >> 64U));
}
#else
static inline u64 _core_wymum(u64 a_val, u64 b_val) noexcept {
    u64 ha = a_val >> 32U;
    u64 la = (u32)a_val;
    u64 hb = b_val >> 32U;
    u64 lb = (u32)b_val;
    u64 rh = ha * hb;
    u64 rm0 = ha * lb;
    u64 rm1 = hb * la;
    u64 rl = la * lb;
    u64 t = rl + (rm0 << 32U);
    u64 c = (t < rl) ? 1U : 0U;
    u64 lo = t + (rm1 << 32U);
    c += (lo < t) ? 1U : 0U;
    u64 hi = rh + (rm0 >> 32U) + (rm1 >> 32U) + c;
    return hi ^ lo;
}
#endif

static inline u64 _core_wyr8(const u8* _Nonnull p) noexcept {
    u64 v = 0;
    __builtin_memcpy(&v, p, 8);
    return v;
}

static inline u64 _core_wyr4(const u8* _Nonnull p) noexcept {
    u32 v = 0;
    __builtin_memcpy(&v, p, 4);
    return (u64)v;
}

static inline u64 _core_wyr3(const u8* _Nonnull p, usize k) noexcept {
    return (((u64)p[0]) << 16U) | (((u64)p[k >> 1U]) << 8U) | ((u64)p[k - 1U]);
}

/// Freestanding Wyhash64 algorithm.
/// High-speed, high-quality, non-cryptographic hash for arbitrary byte slices.
CR_NODISCARD static inline u64 core_wyhash(const void* _Nullable key, usize len,
                                           u64 seed) noexcept {
    if (key == nullptr || len == 0) {
        return core_splitmix64(seed);
    }
    const u8* _Nonnull p = (const u8*)key;
    const u64 wyp0 = 0xa0761d6478bd642fULL;
    const u64 wyp1 = 0xe7037ed1a0b428dbULL;
    const u64 wyp2 = 0x8ebc6af09c88c6e3ULL;
    const u64 wyp3 = 0x589965cc75374cc3ULL;

    u64 a = 0;
    u64 b = 0;
    seed ^= _core_wymum(seed ^ wyp0, wyp1);

    if (len <= 16) {
        if (len >= 4) {
            a = (_core_wyr4(p) << 32U) | _core_wyr4(p + ((len >> 3U) << 2U));
            b = (_core_wyr4(p + len - 4) << 32U) | _core_wyr4(p + len - 4 - ((len >> 3U) << 2U));
        } else if (len > 0) {
            a = _core_wyr3(p, len);
            b = 0;
        } else {
            a = 0;
            b = 0;
        }
    } else {
        usize l = len;
        if (l > 48) {
            u64 see1 = seed;
            u64 see2 = seed;
            do {
                seed = _core_wymum(_core_wyr8(p) ^ wyp1, _core_wyr8(p + 8) ^ seed);
                see1 = _core_wymum(_core_wyr8(p + 16) ^ wyp2, _core_wyr8(p + 24) ^ see1);
                see2 = _core_wymum(_core_wyr8(p + 32) ^ wyp3, _core_wyr8(p + 40) ^ see2);
                p += 48;
                l -= 48;
            } while (l > 48);
            seed ^= see1 ^ see2;
        }
        while (l > 16) {
            seed = _core_wymum(_core_wyr8(p) ^ wyp1, _core_wyr8(p + 8) ^ seed);
            p += 16;
            l -= 16;
        }
        a = _core_wyr8(p + l - 16);
        b = _core_wyr8(p + l - 8);
    }
    a ^= wyp1;
    b ^= seed;
    _core_wymum(a, b);
    return _core_wymum(a ^ wyp0 ^ (u64)len, b ^ wyp1);
}

#ifdef __cplusplus
}
#endif

// ============================================================================
// C++23 Concepts & Hash Constraints
// ============================================================================

#ifdef __cplusplus

template <typename T>
concept cr_hash_key = requires(const T& a, const T& b) {
    { a == b } -> same_as<bool>;
};

template <typename H, typename K>
concept cr_hasher = requires(H h, const K& k) {
    { h(k) } -> same_as<u64>;
};

template <typename K>
concept cr_hashable = requires(const K& k) {
    { k.hash() } -> same_as<u64>;
};

struct cr_default_hasher {
    template <typename K>
        requires cr_hashable<K>
    constexpr u64 operator()(const K& k) const noexcept {
        return k.hash();
    }

    constexpr u64 operator()(u64 k) const noexcept { return core_splitmix64(k); }
    constexpr u64 operator()(i64 k) const noexcept { return core_splitmix64((u64)k); }
    constexpr u64 operator()(u32 k) const noexcept { return core_splitmix64((u64)k); }
    constexpr u64 operator()(i32 k) const noexcept { return core_splitmix64((u64)k); }
    u64 operator()(const void* _Nullable p) const noexcept { return core_splitmix64((u64)(uptr)p); }
};

#endif
