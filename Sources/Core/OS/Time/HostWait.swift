#if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
    #if canImport(Darwin)
        import Darwin
    #elseif os(Linux) && canImport(Glibc)
        import Glibc
    #elseif os(Linux) && canImport(Musl)
        import Musl
    #endif
#endif

internal func hostWaitNanos(_ nanos: Int64) {
    #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
        var ts = timespec(tv_sec: Int(nanos / 1_000_000_000), tv_nsec: Int(nanos % 1_000_000_000))
        nanosleep(&ts, nil)
    #else
        panic("Real host waits are unavailable; CORE_ENABLE_HOST_THREADS is required on freestanding hosts")
    #endif
}
