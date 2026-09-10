#pragma once
#include "core_freestanding.hpp"

// ============================================================================
// Platform Virtual Memory Interface (bypasses standard libc malloc)
// ============================================================================

#ifdef __cplusplus
extern "C" {
#endif

/// Reserves address space with read-write protection.
/// Returns nullptr on failure or in freestanding environments without an OS.
CR_NODISCARD void* _Nullable core_virtual_reserve(usize size) noexcept;

/// Releases previously reserved virtual memory address space.
void core_virtual_free(void* _Nonnull ptr, usize size) noexcept;

/// Returns the system virtual memory page size in bytes.
CR_NODISCARD usize core_page_size() noexcept;

#ifdef __cplusplus
}
#endif
