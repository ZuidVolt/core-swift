#ifndef CORE_VM_ABI_H
#define CORE_VM_ABI_H

typedef __SIZE_TYPE__ core_vm_size_t;

#ifdef __cplusplus
#define CORE_VM_NOEXCEPT noexcept
extern "C" {
#else
#define CORE_VM_NOEXCEPT
#endif

#ifdef __clang__
#define CORE_VM_NULLABLE _Nullable
#define CORE_VM_NONNULL _Nonnull
#else
#define CORE_VM_NULLABLE
#define CORE_VM_NONNULL
#endif

void* CORE_VM_NULLABLE core_virtual_reserve(core_vm_size_t size) CORE_VM_NOEXCEPT;
void core_virtual_free(void* CORE_VM_NONNULL ptr, core_vm_size_t size) CORE_VM_NOEXCEPT;
core_vm_size_t core_page_size(void) CORE_VM_NOEXCEPT;

#ifdef __cplusplus
}
#endif

#undef CORE_VM_NOEXCEPT
#undef CORE_VM_NULLABLE
#undef CORE_VM_NONNULL

#endif
