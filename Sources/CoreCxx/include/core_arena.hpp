// Sources/CoreCxx/include/core_arena.hpp
#pragma once
#include "core_concepts.hpp"
#include "core_freestanding.hpp"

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
