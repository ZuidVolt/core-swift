#include "core_table.hpp"

// ============================================================================
// Core Table Lifecycle
// ============================================================================

void core_table_ctrl_init(u8* _Nonnull ctrl, usize capacity) noexcept {
    usize i = 0;
    const u32 empty_word = 0x80808080U;
    while (i + 4U <= capacity) {
        __builtin_memcpy(ctrl + i, &empty_word, 4);
        i += 4U;
    }
    while (i < capacity) {
        ctrl[i] = CORE_CTRL_EMPTY;
        i += 1U;
    }
}

void core_table_set_tag(u8* _Nonnull ctrl, usize capacity, usize slot, u8 h2) noexcept {
    (void)capacity;
    ctrl[slot] = h2;
}

void core_table_clear_tag(u8* _Nonnull ctrl, usize capacity, usize slot) noexcept {
    (void)capacity;
    ctrl[slot] = CORE_CTRL_DELETED;
}

// ============================================================================
// Direct Probe Group API
// ============================================================================

u32 core_probe_group(core_probe_seq* _Nonnull seq, const u8* _Nonnull ctrl,
                     usize* _Nonnull out_group_start, isize* _Nonnull out_empty_slot,
                     isize* _Nonnull out_deleted_slot, bool* _Nonnull out_has_next) noexcept {
    const usize group_start = seq->group_idx << 4U;
    *out_group_start = group_start;

    core_group_result res = core_probe_group_fast(seq, ctrl, true);

    if (res.empty_mask != 0) {
        u32 bit = (u32)__builtin_ctz((u32)res.empty_mask);
        *out_empty_slot = (isize)(group_start + (usize)bit);
    } else {
        *out_empty_slot = -1;
    }

    if (res.deleted_mask != 0) {
        u32 bit = (u32)__builtin_ctz((u32)res.deleted_mask);
        *out_deleted_slot = (isize)(group_start + (usize)bit);
    } else {
        *out_deleted_slot = -1;
    }

    *out_has_next = (seq->step < seq->num_groups);
    return (u32)res.match_mask;
}

// ============================================================================
// SIMD Group Probing & Lookup (Callback interface)
// ============================================================================

isize core_table_lookup(const u8* _Nonnull ctrl, usize capacity, u64 hash,
                        core_key_equals_fn _Nonnull equals_fn, const void* _Nullable user_ctx,
                        isize* _Nullable out_insert_slot) noexcept {
    if (out_insert_slot != nullptr) {
        *out_insert_slot = -1;
    }

    core_probe_seq seq = core_probe_init(capacity, hash);
    isize first_tombstone = -1;
    bool has_next = true;

    while (has_next) {
        usize group_start = 0;
        isize empty_slot = -1;
        isize deleted_slot = -1;
        u32 match_mask =
            core_probe_group(&seq, ctrl, &group_start, &empty_slot, &deleted_slot, &has_next);

        while (match_mask != 0) {
            u32 bit = (u32)__builtin_ctz(match_mask);
            usize slot = group_start + (usize)bit;
            if (equals_fn(user_ctx, slot)) {
                return (isize)slot;
            }
            match_mask &= (match_mask - 1U);
        }

        if (empty_slot >= 0) {
            if (out_insert_slot != nullptr) {
                *out_insert_slot = (first_tombstone >= 0) ? first_tombstone : empty_slot;
            }
            return -1;
        }

        if (first_tombstone < 0 && deleted_slot >= 0) {
            first_tombstone = deleted_slot;
        }
    }

    if (out_insert_slot != nullptr) {
        *out_insert_slot = first_tombstone;
    }
    return -1;
}
