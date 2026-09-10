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

#else
// Bare-metal / freestanding microcontroller stub
void* _Nullable core_virtual_reserve(usize /*size*/) noexcept {
    return nullptr;
}

void core_virtual_free(void* _Nonnull /*ptr*/, usize /*size*/) noexcept {}

usize core_page_size() noexcept {
    return 4096;
}
#endif
