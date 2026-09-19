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

// Numeric & pointer concepts
template <typename T> struct core_is_ptr {
    static constexpr bool value = false;
};
template <typename T> struct core_is_ptr<T*> {
    static constexpr bool value = true;
};

template <typename T>
concept is_pointer = core_is_ptr<T>::value;

template <typename T> struct core_is_unsigned_int {
    static constexpr bool value = false;
};
template <> struct core_is_unsigned_int<unsigned char> {
    static constexpr bool value = true;
};
template <> struct core_is_unsigned_int<unsigned short> {
    static constexpr bool value = true;
};
template <> struct core_is_unsigned_int<unsigned int> {
    static constexpr bool value = true;
};
template <> struct core_is_unsigned_int<unsigned long> {
    static constexpr bool value = true;
};
template <> struct core_is_unsigned_int<unsigned long long> {
    static constexpr bool value = true;
};

template <typename T>
concept unsigned_integer = core_is_unsigned_int<T>::value;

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
