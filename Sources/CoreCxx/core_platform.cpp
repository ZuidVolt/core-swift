#include "core_platform.hpp"

#if (defined(__APPLE__) || defined(__linux__)) && !defined(__ARM_EABI__) && !defined(__arm__)

#ifdef __APPLE__
static constexpr u32 CR_MAP_ANON = 0x1000U;
#elifdef __linux__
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

extern "C" {
i32 pipe(i32* fds) noexcept;
i32 fcntl(i32 fd, i32 cmd, ...) noexcept;
i32 flock(i32 fd, i32 operation) noexcept;
i32 ftruncate(i32 fd, i64 length) noexcept;
isize writev(i32 fd, const void* iov, i32 iovcnt) noexcept;
isize readv(i32 fd, void* iov, i32 iovcnt) noexcept;
i32 openat(i32 dirfd, const char* path, i32 oflag, ...) noexcept;
#ifdef __linux__
i32 pipe2(i32* fds, i32 flags) noexcept;
i32 fdatasync(i32 fd) noexcept;
#endif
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
#elifdef __APPLE__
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
#elifdef __linux__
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
#elifdef __linux__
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
#elifdef __linux__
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
#elifdef __linux__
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

#else
// Bare-metal / freestanding microcontroller stub
void* _Nullable core_virtual_reserve(usize /*size*/) noexcept {
    return nullptr;
}

void core_virtual_free(void* _Nonnull /*ptr*/, usize /*size*/) noexcept {}

usize core_page_size() noexcept {
    return 4096;
}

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
#endif
