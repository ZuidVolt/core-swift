#include "core_arena.hpp"

void* _Nullable CRArena::alloc(usize size, usize alignment) noexcept {
    if (buffer == nullptr || size == 0 || alignment == 0) {
        return nullptr;
    }

    // Determine padding needed to reach alignment boundary
    uptr current_addr = reinterpret_cast<uptr>(buffer) + offset;
    usize mask = alignment - 1;
    usize padding = (alignment - (current_addr & mask)) & mask;

    // Totality: offset/padding/size are untrusted inputs (FFI boundary).
    // Unchecked addition wraps, turning a huge request into a small
    // new_offset that passes the capacity check and corrupts memory.
    usize new_offset = 0;
    if (__builtin_add_overflow(offset, padding, &new_offset) ||
        __builtin_add_overflow(new_offset, size, &new_offset) || new_offset > capacity) {
        return nullptr;
    }

    void* ptr = static_cast<void*>(buffer + offset + padding);
    offset = new_offset;
    return ptr;
}

void CRArena::reset() noexcept {
    offset = 0;
}

usize CRArena::remaining() const noexcept {
    return (offset <= capacity) ? (capacity - offset) : 0;
}

extern "C" {

void* _Nullable core_arena_alloc(CRArena* _Nonnull arena, usize size, usize alignment) noexcept {
    return arena->alloc(size, alignment);
}

void core_arena_reset(CRArena* _Nonnull arena) noexcept {
    arena->reset();
}

usize core_arena_remaining(const CRArena* _Nonnull arena) noexcept {
    return arena->remaining();
}

} // extern "C"
