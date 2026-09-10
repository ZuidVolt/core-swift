// Sources/CoreCxx/include/core_concepts.hpp
#pragma once
#include "core_freestanding.hpp"

// Type relation concepts
template <typename T, typename U>
concept same_as = __is_same(T, U);

// Layout concepts (vital for gb.h style data layouts)
template <typename T>
concept trivially_copyable = __is_trivially_copyable(T);

template <typename T>
concept trivial_layout = __is_trivial(T);

// Numeric concepts
template <typename T>
concept is_pointer = __is_pointer(T);

template <typename T>
concept unsigned_integer = __is_unsigned(T) && !same_as<T, bool>;

// Allocator interface concept (compile-time duck typing)
template <typename A>
concept CoreAllocator = requires(A a, usize size, usize align) {
    { a.alloc(size, align) } -> same_as<void* _Nullable>;
    { a.reset() } -> same_as<void>;
};

// Pool allocator concept with deallocation
template <typename A>
concept CorePoolAllocator = requires(A a, void* _Nonnull ptr) {
    { a.alloc() } -> same_as<void* _Nullable>;
    { a.dealloc(ptr) } -> same_as<void>;
    { a.reset() } -> same_as<void>;
};
