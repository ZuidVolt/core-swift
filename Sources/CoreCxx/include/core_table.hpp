#pragma once
#include "core_concepts.hpp"
#include "core_freestanding.hpp"
#include "core_hash.hpp"

// ============================================================================
// Freestanding Swiss Table 16 / Boost FOA SIMD Engine
// ============================================================================

#ifdef __cplusplus
extern "C" {
#endif

#define CORE_CTRL_EMPTY ((u8)0x80)
#define CORE_CTRL_SENTINEL ((u8)0xFE)
#define CORE_CTRL_DELETED ((u8)0xFF)

/// Callback to compare the key stored at `slot_idx` with the search key.
/// Returns true if equal, false otherwise.
typedef bool (*core_key_equals_fn)(const void* _Nullable user_ctx, usize slot_idx);

/// Triangular quadratic group probing sequence state.
typedef struct core_probe_seq {
    usize group_idx;
    usize step;
    usize num_groups;
    u8 h2;
} core_probe_seq;

/// Initializes a probe sequence for given table capacity and hash.
CR_NODISCARD static inline core_probe_seq core_probe_init(usize capacity, u64 hash) noexcept {
    core_probe_seq seq;
    seq.num_groups = capacity >> 4U;
    seq.group_idx = (usize)((hash >> 7U) & (u64)(seq.num_groups - 1U));
    seq.step = 0;
    seq.h2 = (u8)(hash & 0x7FU);
    return seq;
}

/// Packed probe group result (8 bytes, returns in single 64-bit register).
typedef struct core_group_result {
    u16 match_mask;
    u16 empty_mask;
    u16 deleted_mask;
    u16 _reserved;
} core_group_result;

/// Bitmask helper using 64-bit SWAR.
static inline u32 core_vector_to_bitmask(u8x16 v) noexcept {
#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ >= 8)
    u64 w0 = 0;
    u64 w1 = 0;
    __builtin_memcpy(&w0, &v, 8);
    __builtin_memcpy(&w1, ((const u8*)&v) + 8, 8);
    const u64 mask = 0x8080808080808080ULL;
    const u64 mult = 0x0002040810204081ULL;
    const u32 b0 = (u32)(((w0 & mask) * mult) >> 56U);
    const u32 b1 = (u32)(((w1 & mask) * mult) >> 56U);
    return b0 | (b1 << 8U);
#else
    u32 mask = 0;
    for (usize i = 0; i < 16; ++i) {
        mask |= (((u32)v[i] >> 7U) & 1U) << (u32)i;
    }
    return mask;
#endif
}

/// Probes the current group, returning match, empty, and deleted masks in a register.
/// Uses algebraic empty-mask derivation: empty_mask = special_mask ^ del_mask.
/// If `has_tombstones` is false, tombstone checking is completely bypassed.
CR_NODISCARD static inline core_group_result core_probe_group_fast(core_probe_seq* _Nonnull seq,
                                                                   const u8* _Nonnull ctrl,
                                                                   bool has_tombstones) noexcept {
    const usize group_start = seq->group_idx << 4U;
    u8x16 group;
    __builtin_memcpy(&group, ctrl + group_start, 16);

    // 1. Match H2
    u8x16 h2_vec = {
        seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2,
        seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2,
    };
    u8x16 match_vec = (group == h2_vec);
    u16 match_mask = (u16)core_vector_to_bitmask(match_vec);

    // 2. Derive Empty & Deleted
    u16 special_mask = (u16)core_vector_to_bitmask(group);
    u16 del_mask = 0;

    if (has_tombstones && special_mask != 0) {
        u8x16 del_vec = {
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
        };
        u8x16 del_match = (group == del_vec);
        del_mask = (u16)core_vector_to_bitmask(del_match);
    }

    // 3. Advance triangular probe
    seq->step += 1U;
    seq->group_idx = (seq->group_idx + seq->step) & (seq->num_groups - 1U);

    core_group_result res;
    res.match_mask = match_mask;
    res.empty_mask = special_mask ^ del_mask;
    res.deleted_mask = del_mask;
    res._reserved = 0;
    return res;
}

/// Probes the current group, returning the 16-bit match mask for H2.
/// Outputs:
///   - out_group_start: Base slot index of the probed group (group_idx * 16).
///   - out_empty_slot: First empty slot in group (-1 if none).
///   - out_deleted_slot: First tombstone slot in group (-1 if none).
///   - out_has_next: false if all groups have been exhausted, true otherwise.
/// Automatically advances seq to the next triangular group.
CR_NODISCARD u32 core_probe_group(core_probe_seq* _Nonnull seq, const u8* _Nonnull ctrl,
                                  usize* _Nonnull out_group_start, isize* _Nonnull out_empty_slot,
                                  isize* _Nonnull out_deleted_slot,
                                  bool* _Nonnull out_has_next) noexcept;

/// Initializes a control byte buffer for a table of given capacity.
/// The buffer `ctrl` must have at least `capacity` bytes allocated.
/// `capacity` must be a power of two >= 16.
void core_table_ctrl_init(u8* _Nonnull ctrl, usize capacity) noexcept;

/// Performs a 16-byte SIMD lookup for `hash` with triangular quadratic probing.
/// Returns:
///   - The slot index if the key was found.
///   - -1 if not found.
/// If `out_insert_slot` is non-null and key is not found, receives the first
/// available slot (recycling a tombstone if encountered, or the first empty slot).
CR_NODISCARD isize core_table_lookup(const u8* _Nonnull ctrl, usize capacity, u64 hash,
                                     core_key_equals_fn _Nonnull equals_fn,
                                     const void* _Nullable user_ctx,
                                     isize* _Nullable out_insert_slot) noexcept;

/// Sets the control byte at `slot` to `h2` (where h2 < 0x80).
void core_table_set_tag(u8* _Nonnull ctrl, usize capacity, usize slot, u8 h2) noexcept;

/// Clears the control byte at `slot` (marks as CORE_CTRL_DELETED).
void core_table_clear_tag(u8* _Nonnull ctrl, usize capacity, usize slot) noexcept;

/// Returns true if the table has exceeded the 87.5% load factor threshold (14/16).
CR_NODISCARD static inline bool core_table_rehash_needed(usize count, usize tombstones,
                                                         usize capacity) noexcept {
    return ((count + tombstones) * 16U) >= (capacity * 14U);
}

#ifdef __cplusplus
}
#endif
