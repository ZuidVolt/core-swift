// Sources/Core/Platform/PlatformTraits.swift

/// Compile-time capability traits for the active target platform.
///
/// Driven by build manifest capability definitions (`-D CORE_HAS_HOST_OS`, `-D CORE_HAS_VIRTUAL_MEM`,
/// `-D CORE_HAS_THREADS`) with comprehensive compiler-predicate fallbacks for standalone compilation.
public enum PlatformTraits: Sendable {
    #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// Whether the target is running on a hosted operating system (Darwin, Linux, Windows) with standard libc services.
        public static let hasHostOS: Bool = true
    #else
        /// Whether the target is running on a hosted operating system (Darwin, Linux, Windows) with standard libc services.
        public static let hasHostOS: Bool = false
    #endif

    #if CORE_HAS_VIRTUAL_MEM || (CORE_HAS_HOST_OS && !CORE_VM_PROVIDER_STUB) || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// Whether the target provides MMU page-level virtual memory address space reservation (`mmap` / `VirtualAlloc`).
        public static let hasVirtualMemory: Bool = true
    #else
        /// Whether the target provides MMU page-level virtual memory address space reservation (`mmap` / `VirtualAlloc`).
        public static let hasVirtualMemory: Bool = false
    #endif

    #if CORE_HAS_THREADS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// Whether native thread creation and OS synchronization primitives (`pthread`) are available.
        public static let hasThreads: Bool = true
    #else
        /// Whether native thread creation and OS synchronization primitives (`pthread`) are available.
        public static let hasThreads: Bool = false
    #endif
}
