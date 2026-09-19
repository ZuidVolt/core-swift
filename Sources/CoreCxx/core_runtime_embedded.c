// Sources/CoreCxx/core_runtime_embedded.c
#if !defined(__APPLE__) && !defined(__linux__) && defined(__arm__)
#include <errno.h>
#include <stddef.h>

extern void* memalign(size_t alignment, size_t size);

int posix_memalign(void** memptr, size_t alignment, size_t size) {
    if (!memptr) {
        return EINVAL;
    }
    void* ptr = memalign(alignment, size);
    if (!ptr) {
        return ENOMEM;
    }
    *memptr = ptr;
    return 0;
}
#endif
