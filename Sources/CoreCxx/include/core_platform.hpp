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

// ============================================================================
// Platform Socket Operations (atomic creation, non-blocking, cloexec)
// ============================================================================

/// Creates an endpoint for communication.
/// nonblocking: 1 = non-blocking, 0 = blocking.
/// cloexec: 1 = close-on-exec, 0 = retain.
CR_NODISCARD i32 core_socket(i32 domain, i32 type, i32 protocol, i32 nonblocking,
                             i32 cloexec) noexcept;

/// Creates an atomic pair of connected sockets.
CR_NODISCARD i32 core_socketpair(i32 domain, i32 type, i32 protocol, i32 nonblocking, i32 cloexec,
                                 i32* _Nonnull fds) noexcept;

/// Assigns a local address to a socket.
CR_NODISCARD i32 core_bind(i32 fd, const void* _Nonnull addr, u32 addrlen) noexcept;

/// Marks the socket as a passive socket accepting incoming connections.
CR_NODISCARD i32 core_listen(i32 fd, i32 backlog) noexcept;

/// Accepts an incoming connection on a listening socket.
CR_NODISCARD i32 core_accept(i32 fd, void* _Nullable addr, u32* _Nullable addrlen, i32 nonblocking,
                             i32 cloexec) noexcept;

/// Connects a socket to a remote address.
CR_NODISCARD i32 core_connect(i32 fd, const void* _Nonnull addr, u32 addrlen) noexcept;

/// Shuts down all or part of a full-duplex connection.
CR_NODISCARD i32 core_shutdown(i32 fd, i32 how) noexcept;

/// Gets the local address bound to a socket.
CR_NODISCARD i32 core_getsockname(i32 fd, void* _Nonnull addr, u32* _Nonnull addrlen) noexcept;

/// Gets the remote peer address of a connected socket.
CR_NODISCARD i32 core_getpeername(i32 fd, void* _Nonnull addr, u32* _Nonnull addrlen) noexcept;

/// Sets socket options.
CR_NODISCARD i32 core_setsockopt(i32 fd, i32 level, i32 optname, const void* _Nullable optval,
                                 u32 optlen) noexcept;

/// Gets socket options.
CR_NODISCARD i32 core_getsockopt(i32 fd, i32 level, i32 optname, void* _Nullable optval,
                                 u32* _Nullable optlen) noexcept;

// ============================================================================
// Platform Event Demultiplexer (kqueue on Darwin, epoll on Linux)
// ============================================================================

/// Reactor event representation matching 64-bit user data, flags, and error.
typedef struct {
    u64 token;
    u32 flags; // 1 = readable, 2 = writable, 4 = hangup, 8 = error
    i32 error;
} core_reactor_event_t;

/// Creates an event demultiplexer instance (kqueue or epoll_create1).
CR_NODISCARD i32 core_reactor_create(i32 cloexec) noexcept;

/// Registers, modifies, or unregisters interest in descriptor events.
/// op: 1 = ADD, 2 = MOD, 3 = DEL
/// interests: 1 = read, 2 = write, 4 = edge-triggered, 8 = oneshot
CR_NODISCARD i32 core_reactor_ctl(i32 reactor_fd, i32 op, i32 target_fd, u32 interests,
                                  u64 token) noexcept;

/// Waits for events on the reactor up to max_events or until timeout_nanos expires (-1 for
/// infinite).
CR_NODISCARD i32 core_reactor_poll(i32 reactor_fd, core_reactor_event_t* _Nonnull events,
                                   i32 max_events, i64 timeout_nanos) noexcept;

#ifdef __cplusplus
}
#endif
