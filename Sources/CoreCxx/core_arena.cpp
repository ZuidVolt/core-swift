#include "core_arena.hpp"

void* _Nullable CRArena::alloc(usize size, usize alignment) noexcept {
    if (buffer == nullptr || size == 0) {
        return nullptr;
    }

    // Determine padding needed to reach alignment boundary
    uptr current_addr = reinterpret_cast<uptr>(buffer + offset);
    usize mask = alignment - 1;
    usize padding = (alignment - (current_addr & mask)) & mask;

    usize new_offset = offset + padding + size;
    if (new_offset > capacity) {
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
