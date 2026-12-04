#if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
    #if canImport(Darwin)
        import Darwin
    #elseif os(Linux) && canImport(Glibc)
        import Glibc
    #elseif os(Linux) && canImport(Musl)
        import Musl
    #endif

    @usableFromInline
    internal func hostMonotonicNanos() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(bitPattern: Int64(ts.tv_nsec))
    }

    @usableFromInline
    internal func hostSleepNanos(_ nanos: UInt64) {
        var remaining = nanos
        while remaining > 0 {
            var req = timespec(
                tv_sec: time_t(remaining / 1_000_000_000),
                tv_nsec: Int(remaining % 1_000_000_000)
            )
            var rem = timespec()
            if nanosleep(&req, &rem) == 0 { return }
            remaining = UInt64(rem.tv_sec) * 1_000_000_000 + UInt64(bitPattern: Int64(rem.tv_nsec))
        }
    }

    /// Kernel-reported `CLOCK_MONOTONIC` resolution (stdlib reads the same
    /// value for its `minimumResolution`). Falls back to 1µs if the call
    /// fails — resolution must never report zero.
    @usableFromInline
    internal func hostClockResolution() -> Duration {
        var res = timespec()
        if clock_getres(CLOCK_MONOTONIC, &res) == 0 {
            let nanos = Int64(res.tv_sec) * 1_000_000_000 + Int64(res.tv_nsec)
            if nanos > 0 { return Duration(nanoseconds: nanos) }
        }
        return .microseconds(1)
    }

    @usableFromInline
    internal func hostWallNanos() -> Int64 {
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        return Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
    }
#endif
