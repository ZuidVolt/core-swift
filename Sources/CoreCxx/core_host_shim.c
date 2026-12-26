// core_host_shim.c — Hosted-embedded libc bridge (variadic open + errno macro).
//
// Embedded Swift cannot import variadic C functions (open(2)) or access errno
// macros (Darwin.errno / Glibc.errno). The hosted-embedded configuration
// (Embedded language mode + CORE_HAS_HOST_OS on a macOS/Linux host) routes
// these two operations through this shim, keeping the Swift call sites
// unchanged. Bare-metal targets never reference these symbols; below they
// compile to an empty translation unit.
//
// Contract: total functions, sentinel results, no traps (mirrors the C++
// validation contract in core_freestanding.hpp §0). Nil paths are rejected
// Swift-side before these run; a nil path here returns -1 defensively.

#if defined(__APPLE__) || defined(__linux__)

typedef signed int core_shim_i32;
typedef unsigned int core_shim_u32;

_Static_assert(sizeof(core_shim_i32) == 4, "expected 32-bit int");
_Static_assert(sizeof(core_shim_u32) == 4, "expected 32-bit unsigned int");

#if defined(__APPLE__)
typedef unsigned short core_shim_mode_t;
int* __error(void);
#else
typedef unsigned int core_shim_mode_t;
int* __errno_location(void);
#endif

// Declared variadic to match libc; always called below with exactly three
// arguments, which is well-defined for the real variadic definition.
int open(const char* path, int flags, ...);

core_shim_i32 core_host_open(const char* path, core_shim_i32 flags, core_shim_u32 mode) {
    if (path == 0) {
        return -1;
    }
    return open(path, (int)flags, (core_shim_mode_t)mode);
}

core_shim_i32 core_host_errno(void) {
#if defined(__APPLE__)
    return *__error();
#else
    return *__errno_location();
#endif
}

void core_host_errno_set(core_shim_i32 value) {
#if defined(__APPLE__)
    *__error() = (int)value;
#else
    *__errno_location() = (int)value;
#endif
}

#if defined(__APPLE__)
extern int fcntl(int fd, int cmd, ...);

core_shim_i32 core_host_preallocate_darwin(core_shim_i32 fd, unsigned long long delta) {
    struct {
        unsigned int fst_flags;
        int fst_posmode;
        long long fst_offset;
        long long fst_length;
        long long fst_bytesalloc;
    } store;
    store.fst_flags = 0x00000002U;  // F_ALLOCATECONTIG
    store.fst_posmode = 3;          // F_PEOFPOSMODE
    store.fst_offset = 0;
    store.fst_length = (long long)delta;
    store.fst_bytesalloc = 0;
    if (fcntl((int)fd, 42 /* F_PREALLOCATE */, &store) == 0) {
        return 0;
    }
    store.fst_flags = 0x00000004U;  // F_ALLOCATEALL
    return fcntl((int)fd, 42 /* F_PREALLOCATE */, &store) == 0 ? 0 : -1;
}

extern int clonefile(const char *src, const char *dst, unsigned int flags);

core_shim_i32 core_host_clone_file(const char *src, const char *dst) {
    if (src == (const char *)0 || dst == (const char *)0) {
        return -1;
    }
    return (core_shim_i32)clonefile(src, dst, 0U);
}

long long core_host_copy_file_range(core_shim_i32 in_fd, core_shim_i32 out_fd, __SIZE_TYPE__ len) {
    (void)in_fd;
    (void)out_fd;
    (void)len;
    *__error() = 45;  // ENOTSUP
    return -1;
}
#elif defined(__linux__)
extern int close(int fd);
extern int unlink(const char *path);
extern int ioctl(int fd, unsigned long request, ...);
extern long copy_file_range(int fd_in, long long *off_in, int fd_out, long long *off_out,
                            __SIZE_TYPE__ len, unsigned int flags);

long long core_host_copy_file_range(core_shim_i32 in_fd, core_shim_i32 out_fd, __SIZE_TYPE__ len) {
    if (len == 0) {
        return 0;
    }
    return (long long)copy_file_range((int)in_fd, (long long *)0, (int)out_fd, (long long *)0, len,
                                      0U);
}

core_shim_i32 core_host_clone_file(const char *src, const char *dst) {
    if (src == (const char *)0 || dst == (const char *)0) {
        return -1;
    }
    int src_fd = open(src, 0 /* O_RDONLY */);
    if (src_fd < 0) {
        return -1;
    }
    // O_WRONLY (1) | O_CREAT (0100 = 64) | O_EXCL (0200 = 128) = 193
    int dst_fd = open(dst, 1 | 64 | 128, (core_shim_mode_t)0644);
    if (dst_fd < 0) {
        int saved = *__errno_location();
        (void)close(src_fd);
        *__errno_location() = saved;
        return -1;
    }
    int rc = ioctl(dst_fd, 0x40049409UL /* FICLONE */, src_fd);
    int saved = *__errno_location();
    (void)close(dst_fd);
    (void)close(src_fd);
    if (rc != 0) {
        (void)unlink(dst);
        *__errno_location() = saved;
        return -1;
    }
    return 0;
}
#endif

// Cryptographically secure OS entropy fill (arc4random_buf on Darwin, getrandom on Linux/Musl).
// Returns 0 on success, -1 on failure.
#if defined(__APPLE__)
extern void arc4random_buf(void *buf, __SIZE_TYPE__ nbytes);

core_shim_i32 core_host_random_bytes(void *buf, __SIZE_TYPE__ len) {
    if (len == 0) {
        return 0;
    }
    if (buf == (void *)0) {
        return -1;
    }
    arc4random_buf(buf, len);
    return 0;
}
#elif defined(__linux__)
extern long getrandom(void *buf, __SIZE_TYPE__ buflen, unsigned int flags);
extern int *__errno_location(void);

core_shim_i32 core_host_random_bytes(void *buf, __SIZE_TYPE__ len) {
    if (len == 0) {
        return 0;
    }
    if (buf == (void *)0) {
        return -1;
    }
    unsigned char *p = (unsigned char *)buf;
    __SIZE_TYPE__ rem = len;
    while (rem > 0) {
        long n = getrandom(p, rem, 0);
        if (n > 0) {
            p += (__SIZE_TYPE__)n;
            rem -= (__SIZE_TYPE__)n;
        } else if (n == -1 && *__errno_location() == 4 /* EINTR */) {
            continue;
        } else {
            return -1;
        }
    }
    return 0;
}
#endif

#else

// Bare-metal and unknown platforms: no hosted libc to bridge.
typedef int core_host_shim_empty_tu_guard;

#endif
