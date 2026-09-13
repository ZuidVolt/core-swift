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

// ============================================================================
// Platform Descriptor Operations (atomic pipe2, flash-safe sync, file locking)
// ============================================================================

/// Creates a pipe with guaranteed close-on-exec and optional non-blocking flag.
/// flags: 1 = O_CLOEXEC, 2 = O_NONBLOCK.
CR_NODISCARD i32 core_pipe2(i32* _Nonnull fds, i32 flags) noexcept;

/// Barrier-syncs file data to persistent storage.
/// On Darwin uses fcntl(fd, F_FULLFSYNC); on Linux uses fdatasync(fd).
CR_NODISCARD i32 core_fdatasync(i32 fd) noexcept;

/// Applies or removes an advisory lock on an open file.
/// operation matches flock flags (LOCK_SH=1, LOCK_EX=2, LOCK_NB=4, LOCK_UN=8).
CR_NODISCARD i32 core_flock(i32 fd, i32 operation) noexcept;

/// Truncates or extends an open file to the specified length.
CR_NODISCARD i32 core_ftruncate(i32 fd, i64 length) noexcept;

/// Duplicates a file descriptor with close-on-exec set atomically (F_DUPFD_CLOEXEC).
CR_NODISCARD i32 core_duplicate(i32 fd) noexcept;

/// Gets the file status flags (F_GETFL).
CR_NODISCARD i32 core_get_flags(i32 fd) noexcept;

/// Sets the file status flags (F_SETFL).
CR_NODISCARD i32 core_set_flags(i32 fd, i32 flags) noexcept;

/// Returns 1 if O_NONBLOCK is set, 0 if not set, or -1 on error.
CR_NODISCARD i32 core_is_nonblocking(i32 fd) noexcept;

/// Enables (enable != 0) or disables (enable == 0) non-blocking mode on the descriptor.
CR_NODISCARD i32 core_set_nonblocking(i32 fd, i32 enable) noexcept;

/// Vectored write of multiple buffers using writev(2).
CR_NODISCARD i64 core_writev(i32 fd, const void* _Nullable iovs, i32 count) noexcept;

/// Vectored read of multiple buffers using readv(2).
CR_NODISCARD i64 core_readv(i32 fd, void* _Nullable iovs, i32 count) noexcept;

/// Atomically opens a file relative to a directory file descriptor using openat(2).
CR_NODISCARD i32 core_openat(i32 dirfd, const char* _Nonnull path, i32 flags, u32 mode) noexcept;

#ifdef __cplusplus
}
#endif
