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
// Hosted-Embedded Libc Bridge (variadic open + errno macro)
// ============================================================================

// Non-variadic open(2) wrapper for hosted-embedded Swift: variadic C
// functions are not importable under Embedded, so the hosted-embedded
// configuration (Embedded + CORE_HAS_HOST_OS) calls this instead of
// Darwin.open / Glibc.open. Hosted platforms only; bare-metal never
// references this symbol (see core_host_shim.c).
CR_NODISCARD i32 core_host_open(const char* _Nonnull path, i32 flags, u32 mode) noexcept;

// Returns the calling thread's errno value. The errno macro itself is not
// importable under Embedded, so hosted-embedded calls this instead of
// Darwin.errno / Glibc.errno. Hosted platforms only.
CR_NODISCARD i32 core_host_errno(void) noexcept;

// Zeroes the calling thread's errno. Needed wherever C reports errors
// out-of-band (readdir returns NULL at end-of-stream and on error; only a
// pre-zeroed errno distinguishes them). Same importability story as above.
void core_host_errno_set(i32 value) noexcept;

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

// ============================================================================
// Platform Process Operations (zero-allocation spawning, reaping, signaling)
// ============================================================================

/// Action descriptors for stdin, stdout, and stderr remapping during process spawn.
typedef struct core_spawn_file_actions_t {
    i32 stdin_fd;                      // fd in parent to become child stdin (-1 to inherit)
    i32 stdout_fd;                     // fd in parent to become child stdout (-1 to inherit)
    i32 stderr_fd;                     // fd in parent to become child stderr (-1 to inherit)
    const char* _Nullable working_dir; // working directory (nullptr to inherit)
    i32 create_session;                // 1 to create new process session (setsid), 0 otherwise
    i32 process_group_id;         // -1 to inherit, 0 to set to child pid, > 0 for explicit pgid
    i32 has_credentials;          // 1 if uid/gid/groups provided, 0 otherwise
    u32 user_id;                  // target UID
    u32 group_id;                 // target GID
    i32 sgroups_count;            // number of supplementary groups
    const u32* _Nullable sgroups; // supplementary group IDs array
    i32 qos_class;                // Darwin QoS class (-1 for default, or QOS_CLASS_*)
    i32 (*_Nullable configurator)(void* _Nullable ctx, void* _Nonnull spawn_attrs,
                                  void* _Nonnull file_actions) noexcept;
    void* _Nullable configurator_ctx; // Context pointer passed to configurator
    i32 strict_executable_path = 0;
} core_spawn_file_actions_t;

/// Spawns a process with file descriptor redirection and optional working directory.
/// Darwin uses posix_spawnp with file actions; Linux uses clone3(CLONE_PIDFD) or fork_exec.
/// Returns 0 on success, or POSIX errno on failure.
CR_NODISCARD i32 core_spawn(i32* _Nonnull out_pid, i32* _Nonnull out_pidfd,
                            const char* _Nonnull path, const char* _Nullable const* _Nonnull argv,
                            const char* _Nullable const* _Nullable envp,
                            const core_spawn_file_actions_t* _Nullable actions) noexcept;

/// Waits for child process state changes (waitpid).
/// Returns reaped PID on success, 0 if WNOHANG and not ready, or -1 on failure.
CR_NODISCARD i32 core_waitpid(i32 pid, i32 pidfd, i32* _Nonnull out_status, i32 options) noexcept;

/// Sends a signal to a child process (pidfd_send_signal on Linux, kill on Darwin).
/// Returns 0 on success, or -1 on failure.
CR_NODISCARD i32 core_kill(i32 pid, i32 pidfd, i32 signal, i32 to_process_group) noexcept;

/// Peeks non-blockingly and non-reapingly whether a process has exited.
/// Returns 1 if exited, 0 if still running, or -1 on error.
CR_NODISCARD i32 core_process_peek_exited(i32 pid) noexcept;

/// Returns the host process environment variable list (environ or _NSGetEnviron()).
CR_NODISCARD const char* _Nullable const* _Nullable core_get_environ(void) noexcept;

/// Locks/unlocks the host process environment table for snapshotting.
/// Apple-only real locking via <libc_private.h> (same approach as
/// swift-subprocess); no-op everywhere else.
void core_lock_environ(void) noexcept;
void core_unlock_environ(void) noexcept;

// ============================================================================
// Platform Atomic Primitives (Freestanding & Embedded Safe)
// ============================================================================

/// Atomic 32-bit load with acquire memory ordering semantics.
CR_NODISCARD u32 core_atomic_load32_acquire(const u32* _Nonnull ptr) noexcept;

/// Atomic 32-bit store with release memory ordering semantics.
void core_atomic_store32_release(u32* _Nonnull ptr, u32 val) noexcept;

/// Full compiler and hardware memory barrier.
void core_memory_barrier(void) noexcept;

#ifdef __cplusplus
}
#endif
