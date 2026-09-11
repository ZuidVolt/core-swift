// Sources/CoreCxx/include/core_arena.hpp
#pragma once
#include "core_concepts.hpp"
#include "core_freestanding.hpp"

// this is kept, even though that's not used, so that swift clang can find this headerfile
#include "core_platform.hpp"
#include "core_string_simd.hpp"
#include "core_pool.hpp"
#include "core_hash.hpp"
#include "core_table.hpp"
#include "core_bytes.hpp"

struct CRArena {
    u8* _Nullable buffer;
    usize capacity;
    usize offset;

    constexpr CRArena() : buffer(nullptr), capacity(0), offset(0) {}
    constexpr CRArena(u8* _Nullable mem, usize cap) : buffer(mem), capacity(cap), offset(0) {}

    void* _Nullable alloc(usize size, usize alignment) noexcept;
    void reset() noexcept;
    usize remaining() const noexcept;
};

// Validate that CoreArena conforms to our concept at compile-time
static_assert(CoreAllocator<CRArena>);

// Constrained generic helper: Only works with trivially copyable data
template <trivially_copyable T>
inline T* _Nullable arena_push(CRArena& arena, usize count = 1) noexcept {
    return static_cast<T*>(arena.alloc(sizeof(T) * count, alignof(T)));
}
