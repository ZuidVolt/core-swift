#pragma once

#if defined(CORE_HAS_HOST_OS) && CORE_HAS_HOST_OS != 0
#define CORE_HAS_HOST_SERVICES 1
#elif !defined(CORE_FREESTANDING) && defined(__STDC_HOSTED__) && __STDC_HOSTED__ != 0 &&           \
    (defined(__APPLE__) || defined(__linux__))
#define CORE_HAS_HOST_SERVICES 1
#else
#define CORE_HAS_HOST_SERVICES 0
#endif

#ifndef __clang__
#ifndef _Nonnull
#define _Nonnull
#endif
#ifndef _Nullable
#define _Nullable
#endif
#ifndef _Null_unspecified
#define _Null_unspecified
#endif
#endif

// ============================================================================
// 0. Validation Contract: C++ Never Traps, Swift Owns All Bounds Checking
// ----------------------------------------------------------------------------
// CoreCxx functions MUST NOT trap at runtime: no assert(), no abort(), no
// __builtin_trap(), no __builtin_unreachable(). A C++ trap bypasses the Swift
// Panic hook (no embedded cleanup, no test interception) — it is a black hole.
//
// Instead, two rules apply:
//
//  1. C++ functions are TOTAL over their inputs: invalid arguments produce
//     sentinel results (nullptr, false, -1, 0), never traps. Callers decide
//     what a sentinel means (panic, fallible return, nil propagation).
//  2. All input validation lives in Swift, at the FFI boundary, using the
//     standard library `precondition` — which is mode-coupled (present in
//     debug and release, stripped under `-Ounchecked`), unlike the always-on
//     `runtimePrecondition` family. Non-power-of-two alignments, nil buffers,
//     out-of-range indices, and table capacities (power-of-two >= 16) must be
//     rejected there, before C++ runs.
//
// Invariants C++ cannot check itself (SIMD tail readability, table load
// factors, `_Nonnull` pointer validity) are established Swift-side at
// allocation/init time and assumed, never re-checked per call. This contract
// is enforced by Scripts/EmbeddedCheck.swift, which fails the build on any
// runtime trap primitive in CoreCxx sources.
// ============================================================================

// ============================================================================
// 1. Language Feature & Standard Library Elimination
// ============================================================================

// Forbid Standard Library runtime headers (always enforced)
#if defined(_LIBCPP_VERSION) || defined(__GLIBCXX__) || defined(_MSVC_STL_VERSION)
#error "FATAL: Standard library headers (<...>) are prohibited in CoreCxx."
#endif

// Enforce zero exceptions and zero RTTI in freestanding / bare-metal builds
#if (defined(__STDC_HOSTED__) && __STDC_HOSTED__ == 0) || defined(CORE_STRICT_EMBEDDED)
#if defined(__EXCEPTIONS) || defined(__cpp_exceptions)
#error "FATAL: CoreCxx must be built without C++ exceptions (-fno-exceptions)."
#endif

#if defined(__GXX_RTTI) || defined(__cpp_rtti)
#error "FATAL: CoreCxx must be built without RTTI (-fno-rtti)."
#endif
#endif

// ============================================================================
// 2. Rust-Level Type Soundness & Safety Enforcements (Clang Pragmas)
// ============================================================================

#pragma clang diagnostic push
#pragma clang diagnostic error "-Wconversion"
#pragma clang diagnostic error "-Wsign-conversion"
#pragma clang diagnostic error "-Wcast-qual"
#pragma clang diagnostic error "-Wnull-dereference"
#pragma clang diagnostic error "-Wshadow"
#pragma clang diagnostic error "-Wimplicit-fallthrough"
#pragma clang diagnostic error "-Wuninitialized"
#pragma clang diagnostic error "-Wpointer-arith"
#pragma clang diagnostic error "-Wstrict-aliasing"
#pragma clang diagnostic error "-Wunused-result"
#pragma clang diagnostic error "-Wzero-as-null-pointer-constant"
#pragma clang diagnostic error "-Wformat=2"
#pragma clang diagnostic error "-Wmissing-noreturn"
#pragma clang diagnostic error "-Wnullability"
#pragma clang diagnostic error "-Wnullability-completeness"
#pragma clang diagnostic error "-Wnullable-to-nonnull-conversion"

// ============================================================================
// 3. Poisoned Runtime Identifiers
// ============================================================================

// Ban standard namespace symbols
#pragma clang poison std

// Ban all heap allocation facilities
#pragma clang poison malloc
#pragma clang poison calloc
#pragma clang poison realloc
#pragma clang poison reallocarray
#pragma clang poison free
#pragma clang poison valloc
#pragma clang poison posix_memalign
#pragma clang poison aligned_alloc
#pragma clang poison strdup
#pragma clang poison strndup

// Ban dangerous stack allocation (prevents unbounded stack overflows)
#pragma clang poison alloca

// Ban platform process, signal, and non-local jump controls
#pragma clang poison system
#pragma clang poison exit
#pragma clang poison quick_exit
#pragma clang poison _Exit
#pragma clang poison abort
// #pragma clang poison fork // disabled for Sources/CoreCxx/core_platform.cpp
#pragma clang poison execve
#pragma clang poison longjmp
#pragma clang poison setjmp
// #pragma clang poison signal // disabled for Sources/CoreCxx/include/core_platform.hpp

// Ban standard libc file, console, and string I/O operations
#pragma clang poison printf
#pragma clang poison fprintf
#pragma clang poison sprintf
#pragma clang poison snprintf
#pragma clang poison puts
#pragma clang poison putchar
#pragma clang poison scanf
#pragma clang poison sscanf
#pragma clang poison fopen
#pragma clang poison fclose
#pragma clang poison fread
#pragma clang poison fwrite

// ============================================================================
// 4. Fundamental Types & Compiler Attributes
// ============================================================================

// Rust-like primitive types via compiler intrinsics
using u8 = unsigned char;
using u16 = unsigned short;
using u32 = unsigned int;
using u64 = unsigned long long;

#ifdef __SIZE_TYPE__
using usize = __SIZE_TYPE__;
#else
using usize = decltype(sizeof(0));
#endif

#ifdef __UINTPTR_TYPE__
using uptr = __UINTPTR_TYPE__;
#else
using uptr = decltype(sizeof(0));
#endif

using i8 = signed char;
using i16 = signed short;
using i32 = signed int;
using i64 = signed long long;

#ifdef __PTRDIFF_TYPE__
using isize = __PTRDIFF_TYPE__;
#else
using isize = decltype(static_cast<i8*>(nullptr) - static_cast<i8*>(nullptr));
#endif

// Static alignment invariants
static_assert(sizeof(u8) == 1 && sizeof(i8) == 1, "Expected 8-bit byte representations");
static_assert(sizeof(u16) == 2 && sizeof(i16) == 2, "Expected 16-bit halfword representations");
static_assert(sizeof(u32) == 4 && sizeof(i32) == 4, "Expected 32-bit word representations");
static_assert(sizeof(u64) == 8 && sizeof(i64) == 8, "Expected 64-bit doubleword representations");

// 1. Endianness: Swift standard libraries assume Little Endian by default.
// Guard against accidental big-endian compilation targets.
static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
              "FATAL: CoreCxx only supports Little-Endian architectures.");

// 2. Pointer & Index Consistency
// usize must match raw machine word size exactly (4 bytes on 32-bit, 8 on 64-bit)
static_assert(sizeof(usize) == sizeof(void*), "FATAL: usize size does not match pointer width.");

// 3. Two's Complement Integer Guarantee (standardized in C++20, verify sanity)
static_assert(-1 == static_cast<i32>(~0U), "FATAL: Target platform is not two's complement.");

// 4. Strict Alignment Requirements
// Ensure alignof(void*) is an expected power of two (4 or 8)
static_assert(alignof(void*) == 4 || alignof(void*) == 8,
              "FATAL: Unsupported pointer alignment boundary.");

// Ergonomic macros for enforcing usage invariants
#define CR_NODISCARD [[nodiscard]]
#define CR_INLINE __attribute__((always_inline)) inline
#define CR_NONNULL __attribute__((nonnull))

// ============================================================================
// 5. Clang Generic Vector Extensions & SIMD Primitives
// ============================================================================

#if defined(__clang__) || defined(__GNUC__)
typedef u8 u8x16 __attribute__((vector_size(16)));
typedef u16 u16x8 __attribute__((vector_size(16)));
typedef u32 u32x4 __attribute__((vector_size(16)));
typedef u64 u64x2 __attribute__((vector_size(16)));

typedef i8 i8x16 __attribute__((vector_size(16)));
typedef i16 i16x8 __attribute__((vector_size(16)));
typedef i32 i32x4 __attribute__((vector_size(16)));
typedef i64 i64x2 __attribute__((vector_size(16)));
#endif

// ============================================================================
// 6. Freestanding Optional Value Container
// ============================================================================

struct cr_nullopt_t {
    explicit constexpr cr_nullopt_t(int /*unused*/) {}
};
inline constexpr cr_nullopt_t cr_nullopt{0};

template <typename T> class cr_optional {
public:
    constexpr cr_optional() noexcept : val_{}, has_val_(false) {}
    constexpr cr_optional(cr_nullopt_t /*unused*/) noexcept : val_{}, has_val_(false) {}
    constexpr cr_optional(const T& val) noexcept : val_(val), has_val_(true) {}

    constexpr bool has_value() const noexcept { return has_val_; }
    constexpr explicit operator bool() const noexcept { return has_val_; }

    constexpr const T& value() const noexcept { return val_; }
    constexpr T& value() noexcept { return val_; }

    constexpr const T& operator*() const noexcept { return val_; }
    constexpr T& operator*() noexcept { return val_; }

    constexpr const T* _Nonnull operator->() const noexcept { return &val_; }
    constexpr T* _Nonnull operator->() noexcept { return &val_; }

    constexpr void reset() noexcept {
        has_val_ = false;
        val_ = T{};
    }

private:
    T val_;
    bool has_val_;
};
