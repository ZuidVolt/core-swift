// Sources/CoreCxx/core_pool.cpp
#include "core_pool.hpp"

void CRPool::init(u8* _Nullable mem, usize cap, usize block_sz, usize block_aln) noexcept {
    buffer = mem;
    capacity = cap;
    block_size = block_sz;
    block_align = (block_aln < sizeof(void*)) ? sizeof(void*) : block_aln;
    allocated_count = 0;
    free_list = nullptr;
    total_blocks = 0;
    actual_block_size = 0;

    if (mem == nullptr || cap == 0 || block_sz == 0) {
        return;
    }

    // Align the starting base address if not already aligned
    usize align_mask = block_align - 1;
    uptr base_addr = reinterpret_cast<uptr>(mem);
    usize padding = (block_align - (base_addr & align_mask)) & align_mask;

    if (padding >= cap) {
        return;
    }

    u8* aligned_start = mem + padding;
    usize usable_cap = cap - padding;

    // The actual block size must fit a pointer (for the free-list node) and satisfy block_align
    usize min_sz = (block_sz < sizeof(void*)) ? sizeof(void*) : block_sz;
    actual_block_size = (min_sz + align_mask) & ~align_mask;

    total_blocks = usable_cap / actual_block_size;
    if (total_blocks == 0) {
        return;
    }

    // Construct the intrusive free-list linking all blocks
    u8* curr = aligned_start;
    for (usize i = 0; i < total_blocks - 1; ++i) {
        u8* next = curr + actual_block_size;
        *reinterpret_cast<void**>(curr) = next;
        curr = next;
    }
    *reinterpret_cast<void**>(curr) = nullptr;

    buffer = aligned_start;
    capacity = total_blocks * actual_block_size;
    free_list = aligned_start;
}

void* _Nullable CRPool::alloc() noexcept {
    if (free_list == nullptr) {
        return nullptr;
    }

    void* ptr = free_list;
    free_list = *reinterpret_cast<void**>(ptr);
    ++allocated_count;
    return ptr;
}

void CRPool::dealloc(void* _Nonnull ptr) noexcept {
    if (!owns(ptr)) {
        return;
    }

    *reinterpret_cast<void**>(ptr) = free_list;
    free_list = ptr;
    if (allocated_count > 0) {
        --allocated_count;
    }
}

void CRPool::reset() noexcept {
    init(buffer, capacity, block_size, block_align);
}

bool CRPool::owns(const void* _Nonnull ptr) const noexcept {
    if (buffer == nullptr || actual_block_size == 0) {
        return false;
    }

    const u8* p = static_cast<const u8*>(ptr);
    if (p < buffer || p >= buffer + capacity) {
        return false;
    }

    usize offset = static_cast<usize>(p - buffer);
    return (offset % actual_block_size) == 0;
}

usize CRPool::remaining_blocks() const noexcept {
    return (allocated_count <= total_blocks) ? (total_blocks - allocated_count) : 0;
}

extern "C" {

void core_pool_init(CRPool* _Nonnull pool, u8* _Nullable mem, usize cap, usize block_sz,
                    usize block_aln) noexcept {
    pool->init(mem, cap, block_sz, block_aln);
}

void* _Nullable core_pool_alloc(CRPool* _Nonnull pool) noexcept {
    return pool->alloc();
}

void core_pool_dealloc(CRPool* _Nonnull pool, void* _Nonnull ptr) noexcept {
    pool->dealloc(ptr);
}

void core_pool_reset(CRPool* _Nonnull pool) noexcept {
    pool->reset();
}

bool core_pool_owns(const CRPool* _Nonnull pool, const void* _Nonnull ptr) noexcept {
    return pool->owns(ptr);
}

usize core_pool_remaining_blocks(const CRPool* _Nonnull pool) noexcept {
    return pool->remaining_blocks();
}

} // extern "C"
