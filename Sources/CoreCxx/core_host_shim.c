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
#endif

#else

// Bare-metal and unknown platforms: no hosted libc to bridge.
typedef int core_host_shim_empty_tu_guard;

#endif
