// Sources/CoreCxx/include/core_pool.hpp
#pragma once
#include "core_concepts.hpp"
#include "core_freestanding.hpp"

/// A freestanding fixed-block pool allocator with an intrusive singly-linked free-list.
/// Provides O(1) allocation and O(1) deallocation with zero external fragmentation.
struct CRPool {
    u8* _Nullable buffer;
    usize capacity;
    usize block_size;
    usize block_align;
    usize actual_block_size;
    void* _Nullable free_list;
    usize allocated_count;
    usize total_blocks;

    constexpr CRPool()
        : buffer(nullptr), capacity(0), block_size(0), block_align(0), actual_block_size(0),
          free_list(nullptr), allocated_count(0), total_blocks(0) {}

    constexpr CRPool(u8* _Nullable mem, usize cap, usize block_sz, usize block_aln)
        : buffer(nullptr), capacity(0), block_size(0), block_align(0), actual_block_size(0),
          free_list(nullptr), allocated_count(0), total_blocks(0) {
        init(mem, cap, block_sz, block_aln);
    }

    void init(u8* _Nullable mem, usize cap, usize block_sz, usize block_aln) noexcept;
    void* _Nullable alloc() noexcept;
    void dealloc(void* _Nonnull ptr) noexcept;
    void reset() noexcept;
    bool owns(const void* _Nonnull ptr) const noexcept;
    usize remaining_blocks() const noexcept;

    static constexpr usize required_buffer_size(usize block_count, usize block_sz,
                                                usize block_aln) noexcept {
        const usize align = (block_aln < sizeof(void*)) ? sizeof(void*) : block_aln;
        const usize min_sz = (block_sz < sizeof(void*)) ? sizeof(void*) : block_sz;
        const usize actual_sz = (min_sz + (align - 1U)) & ~(align - 1U);
        return (block_count * actual_sz) + align;
    }
};

// Validate that CRPool conforms to CorePoolAllocator concept at compile-time
static_assert(CorePoolAllocator<CRPool>);
