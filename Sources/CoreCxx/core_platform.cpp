#include "core_platform.hpp"

#ifndef CORE_VM_PROVIDER_EXTERNAL
#if CORE_HAS_HOST_SERVICES && !defined(CORE_VM_PROVIDER_STUB)

#ifdef __APPLE__
static constexpr u32 CR_MAP_ANON = 0x1000U;
#elif defined(__linux__)
static constexpr u32 CR_MAP_ANON = 0x0020U;
#endif

static constexpr u32 CR_PROT_READ = 0x01U;
static constexpr u32 CR_PROT_WRITE = 0x02U;
static constexpr u32 CR_MAP_PRIVATE = 0x0002U;

extern "C" {
void* mmap(void* addr, usize len, i32 prot, i32 flags, i32 fd, isize offset) noexcept;
i32 munmap(void* addr, usize len) noexcept;
}

void* _Nullable core_virtual_reserve(usize size) noexcept {
    if (size == 0) {
        return nullptr;
    }
    const i32 prot = static_cast<i32>(CR_PROT_READ | CR_PROT_WRITE);
    const i32 flags = static_cast<i32>(CR_MAP_PRIVATE | CR_MAP_ANON);
    void* ptr = mmap(nullptr, size, prot, flags, -1, 0);
    if (ptr == reinterpret_cast<void*>(static_cast<isize>(-1))) {
        return nullptr;
    }
    return ptr;
}

void core_virtual_free(void* _Nonnull ptr, usize size) noexcept {
    if (size > 0) {
        munmap(ptr, size);
    }
}

usize core_page_size() noexcept {
#if defined(__APPLE__) && defined(__arm64__)
    return 16384;
#else
    return 4096;
#endif
}

#else
void* _Nullable core_virtual_reserve([[maybe_unused]] usize size) noexcept {
    return nullptr;
}

void core_virtual_free([[maybe_unused]] void* _Nonnull ptr, [[maybe_unused]] usize size) noexcept {}

usize core_page_size() noexcept {
    return 4096;
}
#endif
#endif

#if CORE_HAS_HOST_SERVICES

extern "C" {
i32 pipe(i32* fds) noexcept;
i32 fcntl(i32 fd, i32 cmd, ...) noexcept;
i32 flock(i32 fd, i32 operation) noexcept;
i32 ftruncate(i32 fd, i64 length) noexcept;
isize writev(i32 fd, const void* iov, i32 iovcnt) noexcept;
isize readv(i32 fd, void* iov, i32 iovcnt) noexcept;
i32 openat(i32 dirfd, const char* path, i32 oflag, ...) noexcept;
i32 socket(i32 domain, i32 type, i32 protocol) noexcept;
i32 socketpair(i32 domain, i32 type, i32 protocol, i32* sv) noexcept;
i32 bind(i32 sockfd, const void* addr, u32 addrlen) noexcept;
i32 listen(i32 sockfd, i32 backlog) noexcept;
i32 accept(i32 sockfd, void* addr, u32* addrlen) noexcept;
i32 connect(i32 sockfd, const void* addr, u32 addrlen) noexcept;
i32 shutdown(i32 sockfd, i32 how) noexcept;
i32 getsockname(i32 sockfd, void* addr, u32* addrlen) noexcept;
i32 getpeername(i32 sockfd, void* addr, u32* addrlen) noexcept;
i32 setsockopt(i32 sockfd, i32 level, i32 optname, const void* optval, u32 optlen) noexcept;
i32 getsockopt(i32 sockfd, i32 level, i32 optname, void* optval, u32* optlen) noexcept;
#ifdef __APPLE__
i32 kqueue(void) noexcept;
struct cr_darwin_kevent {
    usize ident;
    i16 filter;
    u16 flags;
    u32 fflags;
    isize data;
    void* udata;
};
struct cr_darwin_timespec {
    isize tv_sec;
    isize tv_nsec;
};
i32 kevent(i32 kq, const cr_darwin_kevent* changelist, i32 nchanges, cr_darwin_kevent* eventlist,
           i32 nevents, const cr_darwin_timespec* timeout) noexcept;
typedef void* cr_posix_spawn_file_actions_t;
typedef void* cr_posix_spawnattr_t;
i32 posix_spawnp(i32* pid, const char* path, const cr_posix_spawn_file_actions_t* file_actions,
                 const cr_posix_spawnattr_t* attrp, char* const argv[],
                 char* const envp[]) noexcept;
i32 posix_spawn(i32* pid, const char* path, const cr_posix_spawn_file_actions_t* file_actions,
                const cr_posix_spawnattr_t* attrp, char* const argv[], char* const envp[]) noexcept;
i32 posix_spawn_file_actions_init(cr_posix_spawn_file_actions_t* file_actions) noexcept;
i32 posix_spawn_file_actions_destroy(cr_posix_spawn_file_actions_t* file_actions) noexcept;
i32 posix_spawn_file_actions_adddup2(cr_posix_spawn_file_actions_t* file_actions, i32 fd,
                                     i32 newfd) noexcept;
i32 posix_spawn_file_actions_addchdir_np(cr_posix_spawn_file_actions_t* file_actions,
                                         const char* path) noexcept;
i32 posix_spawnattr_init(cr_posix_spawnattr_t* attrp) noexcept;
i32 posix_spawnattr_destroy(cr_posix_spawnattr_t* attrp) noexcept;
i32 posix_spawnattr_setflags(cr_posix_spawnattr_t* attrp, short flags) noexcept;
i32 posix_spawnattr_setpgroup(cr_posix_spawnattr_t* attrp, i32 pgroup) noexcept;
i32 posix_spawnattr_setsigmask(cr_posix_spawnattr_t* attrp, const void* sigmask) noexcept;
i32 posix_spawnattr_setsigdefault(cr_posix_spawnattr_t* attrp, const void* sigdefault) noexcept;
i32 posix_spawnattr_set_qos_class_np(cr_posix_spawnattr_t* attrp, i32 qos_class) noexcept;
// NOLINTNEXTLINE(bugprone-reserved-identifier,cert-dcl37-c,cert-dcl51-cpp)
char*** _NSGetEnviron(void) noexcept;
#elif defined(__linux__)
i32 pipe2(i32* fds, i32 flags) noexcept;
i32 fdatasync(i32 fd) noexcept;
i32 accept4(i32 sockfd, void* addr, u32* addrlen, i32 flags) noexcept;
i32 epoll_create1(i32 flags) noexcept;
struct cr_linux_epoll_event {
    u32 events;
    u64 data;
#if defined(__x86_64__)
} __attribute__((packed));
#else
};
#endif
i32 epoll_ctl(i32 epfd, i32 op, i32 fd, cr_linux_epoll_event* event) noexcept;
i32 epoll_wait(i32 epfd, cr_linux_epoll_event* events, i32 maxevents, i32 timeout) noexcept;
struct cr_posix_spawn_file_actions_t {
    i32 __allocated;
    i32 __used;
    void* __actions;
    i32 __pad[16];
};
struct cr_posix_spawnattr_t {
    char __pad[336];
};
i32 posix_spawnp(i32* pid, const char* path, const cr_posix_spawn_file_actions_t* file_actions,
                 const cr_posix_spawnattr_t* attrp, char* const argv[],
                 char* const envp[]) noexcept;
i32 posix_spawn(i32* pid, const char* path, const cr_posix_spawn_file_actions_t* file_actions,
                const cr_posix_spawnattr_t* attrp, char* const argv[], char* const envp[]) noexcept;
i32 posix_spawn_file_actions_init(cr_posix_spawn_file_actions_t* file_actions) noexcept;
i32 posix_spawn_file_actions_destroy(cr_posix_spawn_file_actions_t* file_actions) noexcept;
i32 posix_spawn_file_actions_adddup2(cr_posix_spawn_file_actions_t* file_actions, i32 fd,
                                     i32 newfd) noexcept;
i32 posix_spawn_file_actions_addchdir_np(cr_posix_spawn_file_actions_t* file_actions,
                                         const char* path) noexcept;
i32 posix_spawnattr_init(cr_posix_spawnattr_t* attrp) noexcept;
i32 posix_spawnattr_destroy(cr_posix_spawnattr_t* attrp) noexcept;
i32 posix_spawnattr_setflags(cr_posix_spawnattr_t* attrp, short flags) noexcept;
i32 posix_spawnattr_setpgroup(cr_posix_spawnattr_t* attrp, i32 pgroup) noexcept;
i32 posix_spawnattr_setsigmask(cr_posix_spawnattr_t* attrp, const void* sigmask) noexcept;
i32 posix_spawnattr_setsigdefault(cr_posix_spawnattr_t* attrp, const void* sigdefault) noexcept;
isize syscall(isize number, ...) noexcept;
extern char** environ;
#endif
#ifdef __APPLE__
constexpr i32 CR_P_PID = 1;
constexpr u32 CR_WEXITED = 0x00000004U;
constexpr u32 CR_WNOHANG = 0x00000001U;
constexpr u32 CR_WNOWAIT = 0x00000020U;
// NOLINTNEXTLINE(bugprone-reserved-identifier,cert-dcl37-c,cert-dcl51-cpp)
int* __error(void) noexcept;
#elif defined(__linux__)
constexpr i32 CR_P_PID = 1;
constexpr u32 CR_WEXITED = 4U;
constexpr u32 CR_WNOHANG = 1U;
constexpr u32 CR_WNOWAIT = 0x01000000U;
// NOLINTNEXTLINE(bugprone-reserved-identifier,cert-dcl37-c,cert-dcl51-cpp)
int* __errno_location(void) noexcept;
#endif

struct cr_siginfo_t {
    i32 si_signo;
    i32 si_errno;
    i32 si_code;
    i32 si_pid;
    char padding[112];
};

i32 waitid(i32 idtype, u32 id, void* infop, i32 options) noexcept;
i32 waitpid(i32 pid, i32* status, i32 options) noexcept;
i32 kill(i32 pid, i32 sig) noexcept;
i32 sigemptyset(void* set) noexcept;
i32 sigfillset(void* set) noexcept;
i32 fork(void) noexcept;
i32 setsid(void) noexcept;
i32 setgid(u32 gid) noexcept;
i32 setuid(u32 uid) noexcept;
i32 setgroups(i32 size, const u32* list) noexcept;
void _exit(i32 status) noexcept;
isize read(i32 fd, void* buf, usize count) noexcept;
isize write(i32 fd, const void* buf, usize count) noexcept;
i32 close(i32 fd) noexcept;
}

i32 core_pipe2(i32* _Nonnull fds, i32 flags) noexcept {
    const auto uflags = static_cast<u32>(flags);
#ifdef __linux__
    i32 linux_flags = 0;
    if ((uflags & 1U) != 0U) {
        linux_flags |= 02000000;
    } // O_CLOEXEC
    if ((uflags & 2U) != 0U) {
        linux_flags |= 04000;
    } // O_NONBLOCK
    return pipe2(fds, linux_flags);
#elif defined(__APPLE__)
    if (pipe(fds) != 0) {
        return -1;
    }
    if ((uflags & 1U) != 0U) { // O_CLOEXEC
        (void)fcntl(fds[0], 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);
        (void)fcntl(fds[1], 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);
    }
    if ((uflags & 2U) != 0U) { // O_NONBLOCK
        (void)fcntl(fds[0], 4 /* F_SETFL */, 0x0004 /* O_NONBLOCK */);
        (void)fcntl(fds[1], 4 /* F_SETFL */, 0x0004 /* O_NONBLOCK */);
    }
    return 0;
#else
    return -1;
#endif
}

i32 core_fdatasync(i32 fd) noexcept {
#ifdef __APPLE__
    return fcntl(fd, 51 /* F_FULLFSYNC */);
#elif defined(__linux__)
    return fdatasync(fd);
#else
    return -1;
#endif
}

i32 core_flock(i32 fd, i32 operation) noexcept {
    return flock(fd, operation);
}

i32 core_ftruncate(i32 fd, i64 length) noexcept {
    return ftruncate(fd, length);
}

i32 core_duplicate(i32 fd) noexcept {
#ifdef __APPLE__
    return fcntl(fd, 67 /* F_DUPFD_CLOEXEC */, 0);
#elif defined(__linux__)
    return fcntl(fd, 1030 /* F_DUPFD_CLOEXEC */, 0);
#else
    return -1;
#endif
}

i32 core_get_flags(i32 fd) noexcept {
    return fcntl(fd, 3 /* F_GETFL */, 0);
}

i32 core_set_flags(i32 fd, i32 flags) noexcept {
    return fcntl(fd, 4 /* F_SETFL */, flags);
}

i32 core_is_nonblocking(i32 fd) noexcept {
    const i32 flags = core_get_flags(fd);
    if (flags < 0) {
        return -1;
    }
    const auto uflags = static_cast<u32>(flags);
#ifdef __APPLE__
    return ((uflags & 0x0004U /* O_NONBLOCK */) != 0U) ? 1 : 0;
#elif defined(__linux__)
    return ((uflags & 04000U /* O_NONBLOCK */) != 0U) ? 1 : 0;
#else
    return 0;
#endif
}

i32 core_set_nonblocking(i32 fd, i32 enable) noexcept {
    const i32 cur = core_get_flags(fd);
    if (cur < 0) {
        return -1;
    }
    const auto ucur = static_cast<u32>(cur);
#ifdef __APPLE__
    constexpr u32 nonblock = 0x0004U;
#elif defined(__linux__)
    constexpr u32 nonblock = 04000U;
#else
    constexpr u32 nonblock = 0U;
#endif
    const u32 updated = (enable != 0) ? (ucur | nonblock) : (ucur & ~nonblock);
    return core_set_flags(fd, static_cast<i32>(updated));
}

i64 core_writev(i32 fd, const void* _Nullable iovs, i32 count) noexcept {
    if (iovs == nullptr || count <= 0) {
        return 0;
    }
    return static_cast<i64>(writev(fd, iovs, count));
}

i64 core_readv(i32 fd, void* _Nullable iovs, i32 count) noexcept {
    if (iovs == nullptr || count <= 0) {
        return 0;
    }
    return static_cast<i64>(readv(fd, iovs, count));
}

i32 core_openat(i32 dirfd, const char* _Nonnull path, i32 flags, u32 mode) noexcept {
    return openat(dirfd, path, flags, mode);
}

// ============================================================================
// Socket Operations Implementation
// ============================================================================

i32 core_socket(i32 domain, i32 type, i32 protocol, i32 nonblocking, i32 cloexec) noexcept {
#ifdef __linux__
    i32 flags = type;
    if (cloexec != 0) {
        flags |= 02000000; // SOCK_CLOEXEC
    }
    if (nonblocking != 0) {
        flags |= 04000; // SOCK_NONBLOCK
    }
    return socket(domain, flags, protocol);
#elif defined(__APPLE__)
    const i32 fd = socket(domain, type, protocol);
    if (fd < 0) {
        return -1;
    }
    if (cloexec != 0) {
        (void)fcntl(fd, 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);
    }
    if (nonblocking != 0) {
        (void)core_set_nonblocking(fd, 1);
    }
    return fd;
#else
    return -1;
#endif
}

i32 core_socketpair(i32 domain, i32 type, i32 protocol, i32 nonblocking, i32 cloexec,
                    i32* _Nonnull fds) noexcept {
#ifdef __linux__
    i32 flags = type;
    if (cloexec != 0) {
        flags |= 02000000; // SOCK_CLOEXEC
    }
    if (nonblocking != 0) {
        flags |= 04000; // SOCK_NONBLOCK
    }
    return socketpair(domain, flags, protocol, fds);
#elif defined(__APPLE__)
    if (socketpair(domain, type, protocol, fds) != 0) {
        return -1;
    }
    if (cloexec != 0) {
        (void)fcntl(fds[0], 2, 1);
        (void)fcntl(fds[1], 2, 1);
    }
    if (nonblocking != 0) {
        (void)core_set_nonblocking(fds[0], 1);
        (void)core_set_nonblocking(fds[1], 1);
    }
    return 0;
#else
    return -1;
#endif
}

i32 core_bind(i32 fd, const void* _Nonnull addr, u32 addrlen) noexcept {
    return bind(fd, addr, addrlen);
}

i32 core_listen(i32 fd, i32 backlog) noexcept {
    return listen(fd, backlog);
}

i32 core_accept(i32 fd, void* _Nullable addr, u32* _Nullable addrlen, i32 nonblocking,
                i32 cloexec) noexcept {
#ifdef __linux__
    i32 flags = 0;
    if (cloexec != 0) {
        flags |= 02000000; // SOCK_CLOEXEC
    }
    if (nonblocking != 0) {
        flags |= 04000; // SOCK_NONBLOCK
    }
    return accept4(fd, addr, addrlen, flags);
#elif defined(__APPLE__)
    const i32 client_fd = accept(fd, addr, addrlen);
    if (client_fd < 0) {
        return -1;
    }
    if (cloexec != 0) {
        (void)fcntl(client_fd, 2, 1);
    }
    if (nonblocking != 0) {
        (void)core_set_nonblocking(client_fd, 1);
    }
    return client_fd;
#else
    return -1;
#endif
}

i32 core_connect(i32 fd, const void* _Nonnull addr, u32 addrlen) noexcept {
    return connect(fd, addr, addrlen);
}

i32 core_shutdown(i32 fd, i32 how) noexcept {
    return shutdown(fd, how);
}

i32 core_getsockname(i32 fd, void* _Nonnull addr, u32* _Nonnull addrlen) noexcept {
    return getsockname(fd, addr, addrlen);
}

i32 core_getpeername(i32 fd, void* _Nonnull addr, u32* _Nonnull addrlen) noexcept {
    return getpeername(fd, addr, addrlen);
}

i32 core_setsockopt(i32 fd, i32 level, i32 optname, const void* _Nullable optval,
                    u32 optlen) noexcept {
    return setsockopt(fd, level, optname, optval, optlen);
}

i32 core_getsockopt(i32 fd, i32 level, i32 optname, void* _Nullable optval,
                    u32* _Nullable optlen) noexcept {
    return getsockopt(fd, level, optname, optval, optlen);
}

// ============================================================================
// Event Demultiplexer Implementation
// ============================================================================

i32 core_reactor_create(i32 cloexec) noexcept {
#ifdef __APPLE__
    const i32 kq = kqueue();
    if (kq < 0) {
        return -1;
    }
    if (cloexec != 0) {
        (void)fcntl(kq, 2, 1);
    }
    return kq;
#elif defined(__linux__)
    const i32 flags = (cloexec != 0) ? 02000000 : 0;
    return epoll_create1(flags);
#else
    return -1;
#endif
}

i32 core_reactor_ctl(i32 reactor_fd, i32 op, i32 target_fd, u32 interests, u64 token) noexcept {
    if (reactor_fd < 0 || target_fd < 0) {
        return -1;
    }
#ifdef __APPLE__
    if (op == 3 /* DEL */) {
        cr_darwin_kevent del_ev[2];
        del_ev[0].ident = static_cast<usize>(target_fd);
        del_ev[0].filter = -1;     // EVFILT_READ
        del_ev[0].flags = 0x0002U; // EV_DELETE
        del_ev[0].fflags = 0;
        del_ev[0].data = 0;
        del_ev[0].udata = nullptr;

        del_ev[1].ident = static_cast<usize>(target_fd);
        del_ev[1].filter = -2;     // EVFILT_WRITE
        del_ev[1].flags = 0x0002U; // EV_DELETE
        del_ev[1].fflags = 0;
        del_ev[1].data = 0;
        del_ev[1].udata = nullptr;
        (void)kevent(reactor_fd, del_ev, 2, nullptr, 0, nullptr);
        return 0;
    }

    cr_darwin_kevent evs[2];
    i32 count = 0;
    const u16 base_flags =
        static_cast<u16>(0x0001U /* EV_ADD */ | 0x0004U /* EV_ENABLE */ |
                         (((interests & 4U) != 0U) ? 0x0020U /* EV_CLEAR */ : 0U) |
                         (((interests & 8U) != 0U) ? 0x0010U /* EV_ONESHOT */ : 0U));
    void* udata_ptr = reinterpret_cast<void*>(static_cast<uptr>(token));

    if ((interests & 1U) != 0U) {
        evs[count].ident = static_cast<usize>(target_fd);
        evs[count].filter = -1; // EVFILT_READ
        evs[count].flags = base_flags;
        evs[count].fflags = 0;
        evs[count].data = 0;
        evs[count].udata = udata_ptr;
        count++;
    } else if (op == 2 /* MOD */) {
        evs[count].ident = static_cast<usize>(target_fd);
        evs[count].filter = -1;
        evs[count].flags = 0x0002U /* EV_DELETE */;
        evs[count].fflags = 0;
        evs[count].data = 0;
        evs[count].udata = nullptr;
        count++;
    }

    if ((interests & 2U) != 0U) {
        evs[count].ident = static_cast<usize>(target_fd);
        evs[count].filter = -2; // EVFILT_WRITE
        evs[count].flags = base_flags;
        evs[count].fflags = 0;
        evs[count].data = 0;
        evs[count].udata = udata_ptr;
        count++;
    } else if (op == 2 /* MOD */) {
        evs[count].ident = static_cast<usize>(target_fd);
        evs[count].filter = -2;
        evs[count].flags = 0x0002U /* EV_DELETE */;
        evs[count].fflags = 0;
        evs[count].data = 0;
        evs[count].udata = nullptr;
        count++;
    }

    if (count == 0) {
        return 0;
    }
    return kevent(reactor_fd, evs, count, nullptr, 0, nullptr);
#elif defined(__linux__)
    cr_linux_epoll_event ev;
    ev.events = 0;
    if ((interests & 1U) != 0U) {
        ev.events |= 0x001U; /* EPOLLIN */
    }
    if ((interests & 2U) != 0U) {
        ev.events |= 0x004U; /* EPOLLOUT */
    }
    if ((interests & 4U) != 0U) {
        ev.events |= 0x80000000U; /* EPOLLET */
    }
    if ((interests & 8U) != 0U) {
        ev.events |= 0x40000000U; /* EPOLLONESHOT */
    }
    ev.data = token;

    i32 linux_op = 1; // EPOLL_CTL_ADD
    if (op == 2) {
        linux_op = 3; // EPOLL_CTL_MOD
    } else if (op == 3) {
        linux_op = 2; // EPOLL_CTL_DEL
    }
    return epoll_ctl(reactor_fd, linux_op, target_fd, &ev);
#else
    return -1;
#endif
}

i32 core_reactor_poll(i32 reactor_fd, core_reactor_event_t* _Nonnull events, i32 max_events,
                      i64 timeout_nanos) noexcept {
    if (reactor_fd < 0 || max_events <= 0) {
        return -1;
    }
#ifdef __APPLE__
    cr_darwin_timespec ts;
    const cr_darwin_timespec* pts = nullptr;
    if (timeout_nanos >= 0) {
        ts.tv_sec = static_cast<isize>(timeout_nanos / 1000000000LL);
        ts.tv_nsec = static_cast<isize>(timeout_nanos % 1000000000LL);
        pts = &ts;
    }
    const i32 chunk = (max_events > 64) ? 64 : max_events;
    cr_darwin_kevent raw_events[64];
    const i32 n = kevent(reactor_fd, nullptr, 0, raw_events, chunk, pts);
    if (n <= 0) {
        return n;
    }
    for (i32 i = 0; i < n; ++i) {
        events[i].token = static_cast<u64>(reinterpret_cast<uptr>(raw_events[i].udata));
        u32 f = 0;
        if (raw_events[i].filter == -1) {
            f |= 1U;
        } // readable
        if (raw_events[i].filter == -2) {
            f |= 2U;
        } // writable
        if ((raw_events[i].flags & 0x8000U /* EV_EOF */) != 0U) {
            f |= 4U;
        } // hangup
        if ((raw_events[i].flags & 0x4000U /* EV_ERROR */) != 0U) {
            f |= 8U;
        } // error
        events[i].flags = f;
        events[i].error =
            ((raw_events[i].flags & 0x4000U) != 0U) ? static_cast<i32>(raw_events[i].data) : 0;
    }
    return n;
#elif defined(__linux__)
    i32 timeout_ms = -1;
    if (timeout_nanos == 0) {
        timeout_ms = 0;
    } else if (timeout_nanos > 0) {
        const i64 ms = (timeout_nanos + 999999LL) / 1000000LL;
        timeout_ms = (ms > 2147483647LL) ? 2147483647 : static_cast<i32>(ms);
    }
    const i32 chunk = (max_events > 64) ? 64 : max_events;
    cr_linux_epoll_event raw_events[64];
    const i32 n = epoll_wait(reactor_fd, raw_events, chunk, timeout_ms);
    if (n <= 0) {
        return n;
    }
    for (i32 i = 0; i < n; ++i) {
        events[i].token = raw_events[i].data;
        u32 f = 0;
        if ((raw_events[i].events & 0x001U) != 0U) {
            f |= 1U;
        }
        if ((raw_events[i].events & 0x004U) != 0U) {
            f |= 2U;
        }
        if ((raw_events[i].events & (0x010U | 0x2000U)) != 0U) {
            f |= 4U;
        }
        if ((raw_events[i].events & 0x008U) != 0U) {
            f |= 8U;
        }
        events[i].flags = f;
        events[i].error = 0;
    }
    return n;
#else
    return -1;
#endif
}

// ============================================================================
// Process Operations Implementation
// ============================================================================

#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__))
// pidfd numbers are jointly allocated on x86_64/aarch64/riscv64; gate on the
// two CI arches and keep the kill(pid) fallback elsewhere. (An earlier
// revision used 422 here, which is preadv2, not pidfd_send_signal — the
// pidfd branch silently signaled nothing. Verified against the kernel
// syscall tables: pidfd_send_signal = 424, pidfd_open = 434.)
static constexpr isize CR_NR_pidfd_open = 434;
static constexpr isize CR_NR_pidfd_send_signal = 424;

// Best-effort pidfd for an unreaped child. Safe against PID reuse: our own
// reap is the only thing that frees the pid, and it happens after this
// returns. CLOEXEC so spawned grandchildren never inherit it. Any failure
// yields -1 and the caller keeps pid-based kill/wait.
static i32 core_pidfd_open(i32 pid) noexcept {
    const isize pfd = syscall(CR_NR_pidfd_open, static_cast<isize>(pid), 0);
    if (pfd < 0) {
        return -1;
    }
    const i32 fd = static_cast<i32>(pfd);
    if (fcntl(fd, 2 /* F_SETFD */, 1 /* FD_CLOEXEC */) != 0) {
        (void)close(fd);
        return -1;
    }
    return fd;
}
#endif

i32 core_spawn(i32* _Nonnull out_pid, i32* _Nonnull out_pidfd, const char* _Nonnull path,
               const char* _Nullable const* _Nonnull argv,
               const char* _Nullable const* _Nullable envp,
               const core_spawn_file_actions_t* _Nullable actions) noexcept {
    *out_pid = -1;
    *out_pidfd = -1;

#if defined(__APPLE__) || defined(__linux__)
    i32 rc = 0;
    u16 flags = 0x0008U | 0x0004U; // POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
#ifdef __APPLE__
    flags |= 0x2000U; // POSIX_SPAWN_CLOEXEC_DEFAULT
#endif

    cr_posix_spawn_file_actions_t fa;
#ifdef __APPLE__
    fa = nullptr;
#endif
    rc = posix_spawn_file_actions_init(&fa);
    if (rc != 0) {
        return rc;
    }

    if (actions != nullptr) {
        if (actions->stdin_fd >= 0) {
            rc = posix_spawn_file_actions_adddup2(&fa, actions->stdin_fd, 0);
            if (rc != 0) {
                (void)posix_spawn_file_actions_destroy(&fa);
                return rc;
            }
        }
        if (actions->stdout_fd >= 0) {
            rc = posix_spawn_file_actions_adddup2(&fa, actions->stdout_fd, 1);
            if (rc != 0) {
                (void)posix_spawn_file_actions_destroy(&fa);
                return rc;
            }
        }
        if (actions->stderr_fd >= 0) {
            rc = posix_spawn_file_actions_adddup2(&fa, actions->stderr_fd, 2);
            if (rc != 0) {
                (void)posix_spawn_file_actions_destroy(&fa);
                return rc;
            }
        }
        if (actions->working_dir != nullptr) {
            rc = posix_spawn_file_actions_addchdir_np(&fa, actions->working_dir);
            if (rc != 0) {
                (void)posix_spawn_file_actions_destroy(&fa);
                return rc;
            }
        }
    }

    char* const* actual_env = nullptr;
    if (envp != nullptr) {
        actual_env =
            reinterpret_cast<char* const*>(const_cast<void*>(reinterpret_cast<const void*>(envp)));
    } else {
#ifdef __APPLE__
        actual_env = *_NSGetEnviron();
#elif defined(__linux__)
        actual_env = environ;
#endif
    }

    char* const* actual_argv =
        reinterpret_cast<char* const*>(const_cast<void*>(reinterpret_cast<const void*>(argv)));

    cr_posix_spawnattr_t attr;
#ifdef __APPLE__
    attr = nullptr;
#endif
    rc = posix_spawnattr_init(&attr);
    if (rc != 0) {
        (void)posix_spawn_file_actions_destroy(&fa);
        return rc;
    }

    char no_signals[128] = {0};
    char all_signals[128] = {0};
    (void)sigemptyset(no_signals);
    (void)sigfillset(all_signals);
    (void)posix_spawnattr_setsigmask(&attr, no_signals);
    (void)posix_spawnattr_setsigdefault(&attr, all_signals);

    if (actions != nullptr) {
        if (actions->process_group_id >= 0) {
            flags |= 0x0002U; // POSIX_SPAWN_SETPGROUP (both OSes)
            (void)posix_spawnattr_setpgroup(&attr, actions->process_group_id);
        }
#ifdef __APPLE__
        if (actions->qos_class != -1) {
            (void)posix_spawnattr_set_qos_class_np(&attr, actions->qos_class);
        }
#endif
        if (actions->create_session != 0) {
#ifdef __linux__
            flags |= 0x0080U; // POSIX_SPAWN_SETSID (Linux; Darwin uses 0x0400)
#else
            flags |= 0x0400U; // POSIX_SPAWN_SETSID (Darwin)
#endif
        }
    }
    // Fail loudly on rejected flags: glibc validates (e.g. an out-of-range
    // bit returns EINVAL) and a silent ignore would drop sigmask/sigdefault
    // setsid together, spawning children with the parent's mask.
    rc = posix_spawnattr_setflags(&attr, static_cast<short>(flags));
    if (rc != 0) {
        (void)posix_spawnattr_destroy(&attr);
        (void)posix_spawn_file_actions_destroy(&fa);
        return rc;
    }

    if (actions != nullptr && actions->configurator != nullptr) {
        const i32 cfg_rc = actions->configurator(
            actions->configurator_ctx, static_cast<void*>(&attr), static_cast<void*>(&fa));
        if (cfg_rc != 0) {
            (void)posix_spawnattr_destroy(&attr);
            (void)posix_spawn_file_actions_destroy(&fa);
            return cfg_rc;
        }
    }

    if (actions != nullptr && actions->has_credentials != 0) {
        // Pre-fork execution path for setting UID/GID/supplementary groups
        i32 pipefd[2];
        if (pipe(pipefd) != 0) {
            (void)posix_spawnattr_destroy(&attr);
            (void)posix_spawn_file_actions_destroy(&fa);
            return 12; // ENOMEM
        }
        (void)fcntl(pipefd[0], 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);
        (void)fcntl(pipefd[1], 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);

        const i32 child = fork();
        if (child < 0) {
            (void)close(pipefd[0]);
            (void)close(pipefd[1]);
            (void)posix_spawnattr_destroy(&attr);
            (void)posix_spawn_file_actions_destroy(&fa);
            return 12;
        }

        if (child == 0) {
            // Child process
            (void)close(pipefd[0]);
            if (actions->create_session != 0) {
                (void)setsid();
            }
            if (actions->sgroups_count > 0 && actions->sgroups != nullptr &&
                setgroups(actions->sgroups_count, actions->sgroups) != 0) {
                const i32 err = 1; // EPERM
                (void)write(pipefd[1], &err, sizeof(err));
                (void)close(pipefd[1]);
                _exit(127);
            }
            if (actions->group_id != 0 && setgid(actions->group_id) != 0) {
                const i32 err = 1; // EPERM
                (void)write(pipefd[1], &err, sizeof(err));
                (void)close(pipefd[1]);
                _exit(127);
            }
            if (actions->user_id != 0 && setuid(actions->user_id) != 0) {
                const i32 err = 1; // EPERM
                (void)write(pipefd[1], &err, sizeof(err));
                (void)close(pipefd[1]);
                _exit(127);
            }

            // POSIX_SPAWN_SETEXEC is Apple-only (0x40 is USEVFORK on Linux,
            // which must not be set here — the manual fork above already
            // happened, so the child wants a plain exec spawn).
#ifdef __APPLE__
            flags |= 0x0040U; // POSIX_SPAWN_SETEXEC
#endif
            (void)posix_spawnattr_setflags(&attr, static_cast<short>(flags));
            i32 exec_pid = 0;
            const i32 spawn_rc = posix_spawn(&exec_pid, path, &fa, &attr, actual_argv, actual_env);
            (void)write(pipefd[1], &spawn_rc, sizeof(spawn_rc));
            (void)close(pipefd[1]);
            _exit(127);
        }

        // Parent process
        (void)close(pipefd[1]);
        i32 child_err = 0;
        const isize nread = read(pipefd[0], &child_err, sizeof(child_err));
        (void)close(pipefd[0]);
        (void)posix_spawnattr_destroy(&attr);
        (void)posix_spawn_file_actions_destroy(&fa);

        if (nread > 0 && child_err != 0) {
            (void)waitpid(child, nullptr, 0);
            return child_err;
        }

        *out_pid = child;
#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__))
        const i32 pfd = core_pidfd_open(child);
        if (pfd >= 0) {
            *out_pidfd = pfd;
        }
#endif
        return 0;
    }

    // Direct zero-allocation posix_spawnp path
    i32 pid = 0;
    if (actions != nullptr && actions->strict_executable_path != 0) {
        rc = posix_spawn(&pid, path, &fa, &attr, actual_argv, actual_env);
    } else {
        rc = posix_spawnp(&pid, path, &fa, &attr, actual_argv, actual_env);
    }
    (void)posix_spawnattr_destroy(&attr);
    (void)posix_spawn_file_actions_destroy(&fa);

    if (rc != 0) {
        return rc;
    }

    *out_pid = pid;

#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__))
    // Best-effort: keep -1 (pid-based kill/wait) when the kernel predates 5.3.
    const i32 pfd = core_pidfd_open(pid);
    if (pfd >= 0) {
        *out_pidfd = pfd;
    }
#endif

    return 0;
#else
    return 38; // ENOSYS
#endif
}

i32 core_waitpid(i32 pid, i32 /*pidfd*/, i32* _Nonnull out_status, i32 options) noexcept {
#if defined(__APPLE__) || defined(__linux__)
    return waitpid(pid, out_status, options);
#else
    return -1;
#endif
}

i32 core_kill(i32 pid, i32 pidfd, i32 signal, i32 to_process_group) noexcept {
#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__))
    if (to_process_group == 0 && pidfd >= 0) {
        const isize res = syscall(CR_NR_pidfd_send_signal, static_cast<isize>(pidfd),
                                  static_cast<isize>(signal), nullptr, 0);
        if (res == 0) {
            return 0;
        }
        // ESRCH/EPERM from a valid pidfd is authoritative (target gone or
        // denied): falling back to kill(pid) could signal a recycled pid.
        // EBADF means the borrowed pidfd outlived its owner — only then is
        // the pid-based fallback safe-ish (and the best available).
        if (*__errno_location() != 9 /* EBADF */) {
            return -1;
        }
    }
    const i32 target_pid = (to_process_group != 0) ? -pid : pid;
    return kill(target_pid, signal);
#elif defined(__APPLE__)
    const i32 target_pid = (to_process_group != 0) ? -pid : pid;
    return kill(target_pid, signal);
#else
    return -1;
#endif
}

i32 core_process_peek_exited(i32 pid) noexcept {
#if defined(__APPLE__) || defined(__linux__)
    while (true) {
        cr_siginfo_t info{};
        const i32 rc = waitid(CR_P_PID, static_cast<u32>(pid), &info,
                              static_cast<i32>(CR_WEXITED | CR_WNOHANG | CR_WNOWAIT));
        if (rc == 0) {
            if (info.si_pid == 0 && info.si_signo == 0) {
                return 0; // Still running
            }
            return 1; // Exited
        }
#ifdef __APPLE__
        if (*__error() == 4 /* EINTR */) {
            continue;
        }
#elif defined(__linux__)
        if (*__errno_location() == 4 /* EINTR */) {
            continue;
        }
#endif
        return 1; // Error or already reaped
    }
#else
    return kill(pid, 0) == 0 ? 0 : 1;
#endif
}

const char* _Nullable const* _Nullable core_get_environ(void) noexcept {
#ifdef __APPLE__
    char*** p = _NSGetEnviron();
    return p != nullptr ? *p : nullptr;
#elif defined(__linux__) || defined(__unix__)
    extern char** environ;
    return environ;
#else
    return nullptr;
#endif
}

#if __has_include(<libc_private.h>)
#include <libc_private.h>
#endif

void core_lock_environ(void) noexcept {
#if __has_include(<libc_private.h>)
    environ_lock_np();
#else
    (void)0;
#endif
}

void core_unlock_environ(void) noexcept {
#if __has_include(<libc_private.h>)
    environ_unlock_np();
#else
    (void)0;
#endif
}

#else
// Bare-metal / freestanding microcontroller stub
i32 core_pipe2(i32* _Nonnull /*fds*/, i32 /*flags*/) noexcept {
    return -1;
}

i32 core_fdatasync(i32 /*fd*/) noexcept {
    return -1;
}

i32 core_flock(i32 /*fd*/, i32 /*operation*/) noexcept {
    return -1;
}

i32 core_ftruncate(i32 /*fd*/, i64 /*length*/) noexcept {
    return -1;
}

i32 core_duplicate(i32 /*fd*/) noexcept {
    return -1;
}

i32 core_get_flags(i32 /*fd*/) noexcept {
    return -1;
}

i32 core_set_flags(i32 /*fd*/, i32 /*flags*/) noexcept {
    return -1;
}

i32 core_is_nonblocking(i32 /*fd*/) noexcept {
    return -1;
}

i32 core_set_nonblocking(i32 /*fd*/, i32 /*enable*/) noexcept {
    return -1;
}

i64 core_writev(i32 /*fd*/, const void* _Nullable /*iovs*/, i32 /*count*/) noexcept {
    return -1;
}

i64 core_readv(i32 /*fd*/, void* _Nullable /*iovs*/, i32 /*count*/) noexcept {
    return -1;
}

i32 core_openat(i32 /*dirfd*/, const char* _Nonnull /*path*/, i32 /*flags*/,
                u32 /*mode*/) noexcept {
    return -1;
}

i32 core_socket(i32 /*domain*/, i32 /*type*/, i32 /*protocol*/, i32 /*nonblocking*/,
                i32 /*cloexec*/) noexcept {
    return -1;
}

i32 core_socketpair(i32 /*domain*/, i32 /*type*/, i32 /*protocol*/, i32 /*nonblocking*/,
                    i32 /*cloexec*/, i32* _Nonnull /*fds*/) noexcept {
    return -1;
}

i32 core_bind(i32 /*fd*/, const void* _Nonnull /*addr*/, u32 /*addrlen*/) noexcept {
    return -1;
}

i32 core_listen(i32 /*fd*/, i32 /*backlog*/) noexcept {
    return -1;
}

i32 core_accept(i32 /*fd*/, void* _Nullable /*addr*/, u32* _Nullable /*addrlen*/,
                i32 /*nonblocking*/, i32 /*cloexec*/) noexcept {
    return -1;
}

i32 core_connect(i32 /*fd*/, const void* _Nonnull /*addr*/, u32 /*addrlen*/) noexcept {
    return -1;
}

i32 core_shutdown(i32 /*fd*/, i32 /*how*/) noexcept {
    return -1;
}

i32 core_getsockname(i32 /*fd*/, void* _Nonnull /*addr*/, u32* _Nonnull /*addrlen*/) noexcept {
    return -1;
}

i32 core_getpeername(i32 /*fd*/, void* _Nonnull /*addr*/, u32* _Nonnull /*addrlen*/) noexcept {
    return -1;
}

i32 core_setsockopt(i32 /*fd*/, i32 /*level*/, i32 /*optname*/, const void* _Nullable /*optval*/,
                    u32 /*optlen*/) noexcept {
    return -1;
}

i32 core_getsockopt(i32 /*fd*/, i32 /*level*/, i32 /*optname*/, void* _Nullable /*optval*/,
                    u32* _Nullable /*optlen*/) noexcept {
    return -1;
}

i32 core_reactor_create(i32 /*cloexec*/) noexcept {
    return -1;
}

i32 core_reactor_ctl(i32 /*reactor_fd*/, i32 /*op*/, i32 /*target_fd*/, u32 /*interests*/,
                     u64 /*token*/) noexcept {
    return -1;
}

i32 core_reactor_poll(i32 /*reactor_fd*/, core_reactor_event_t* _Nonnull /*events*/,
                      i32 /*max_events*/, i64 /*timeout_nanos*/) noexcept {
    return -1;
}

i32 core_spawn(i32* _Nonnull /*out_pid*/, i32* _Nonnull /*out_pidfd*/,
               const char* _Nonnull /*path*/, const char* _Nullable const* _Nonnull /*argv*/,
               const char* _Nullable const* _Nullable /*envp*/,
               const core_spawn_file_actions_t* _Nullable /*actions*/
               ) noexcept {
    return 38; // ENOSYS
}

i32 core_waitpid(i32 /*pid*/, i32 /*pidfd*/, i32* _Nonnull /*out_status*/,
                 i32 /*options*/) noexcept {
    return -1;
}

i32 core_kill(i32 /*pid*/, i32 /*pidfd*/, i32 /*signal*/, i32 /*to_process_group*/) noexcept {
    return -1;
}

i32 core_process_peek_exited(i32 /*pid*/) noexcept {
    return 1;
}

const char* _Nullable const* _Nullable core_get_environ(void) noexcept {
    return nullptr;
}

void core_lock_environ(void) noexcept {
    (void)0;
}

void core_unlock_environ(void) noexcept {
    (void)0;
}
#endif

u32 core_atomic_load32_acquire(const u32* _Nonnull ptr) noexcept {
#if CORE_HAS_HOST_SERVICES
    return __atomic_load_n(ptr, __ATOMIC_ACQUIRE);
#else
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    u32 v = *ptr;
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    return v;
#endif
}

void core_atomic_store32_release(u32* _Nonnull ptr, u32 val) noexcept {
#if CORE_HAS_HOST_SERVICES
    __atomic_store_n(ptr, val, __ATOMIC_RELEASE);
#else
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    *ptr = val;
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
#endif
}

void core_memory_barrier(void) noexcept {
#if CORE_HAS_HOST_SERVICES
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
#else
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
#endif
}
