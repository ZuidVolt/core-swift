// Sources/Core/Time/ClockBackend.swift
#if !CORE_FREESTANDING && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && canImport(Glibc)))
    #if canImport(Darwin)
        import Darwin
    #elseif os(Linux) && canImport(Glibc)
        import Glibc
    #endif
#endif

/// Reads the current monotonic time in nanoseconds. C-convention so firmware
/// can install a `SysTick`/timer-register reader with zero ARC.
public typealias MonotonicNowHook = @convention(c) () -> UInt64

/// Sleeps at least `nanos` nanoseconds. C-convention, same rationale.
public typealias SleepNanosHook = @convention(c) (UInt64) -> Void

/// Reads the current wall time as nanoseconds since the Unix epoch.
/// C-convention so firmware with an RTC can install a reader with zero ARC.
/// May jump forwards or backwards (NTP steps, manual sets) — callers must
/// use the fallible `UnixMoment` differencing, never assume monotonicity.
public typealias WallNowHook = @convention(c) () -> Int64

/// The installed timing backend: three function pointers plus opaque context.
///
/// Mirrors the `Panic.handler` / `Allocator.default` pattern:
/// - On hosted targets this defaults to `clock_gettime(CLOCK_MONOTONIC)` /
///   `nanosleep` / `clock_gettime(CLOCK_REALTIME)` and needs no configuration.
/// - On embedded targets this starts **unconfigured** — firmware installs a
///   hardware-timer reader (and optionally an RTC reader) at boot before any
///   timing call can fire.
/// - Tests install a virtual clock via `Clock.withBackend`, which restores the
///   previous backend on scope exit (deterministic simulation for free:
///   virtual time advances only when the test says so).
public struct ClockBackend: Copyable {
    public var nowNanos: MonotonicNowHook
    public var sleepNanos: SleepNanosHook
    public var wallNanos: WallNowHook
    public var minimumResolution: Duration
    public var context: UnsafeMutableRawPointer?

    @inlinable
    public init(
        nowNanos: MonotonicNowHook,
        sleepNanos: SleepNanosHook,
        wallNanos: WallNowHook,
        minimumResolution: Duration = .microseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) {
        self.nowNanos = nowNanos
        self.sleepNanos = sleepNanos
        self.wallNanos = wallNanos
        self.minimumResolution = minimumResolution
        self.context = context
    }
}

#if !CORE_FREESTANDING && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && canImport(Glibc)))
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
#else
    @usableFromInline
    internal func unconfiguredMonotonicNanos() -> UInt64 {
        fatalError("Clock.backend accessed before firmware installed a timer hook")
    }

    @usableFromInline
    internal func unconfiguredSleepNanos(_: UInt64) {
        fatalError("Clock.backend accessed before firmware installed a timer hook")
    }

    @usableFromInline
    internal func unconfiguredWallNanos() -> Int64 {
        fatalError("Clock.backend accessed before firmware installed an RTC hook")
    }
#endif

/// The system clock: backend registry plus sleep primitives.
///
/// ### Foundation parity
/// Behavioral counterpart to Swift's `Clock` protocol (`ContinuousClock`
/// specifically), minus what a sync embedded-first library cannot carry:
/// | Foundation / stdlib | Core |
/// |---|---|
/// | `clock.now` | `Instant.now()` |
/// | `clock.minimumResolution` | `Clock.minimumResolution` |
/// | `clock.sleep(for:)` (async) | `Clock.sleep(for:)` (async, `#if !Embedded`: needs the task runtime) |
/// | `clock.sleep(until:tolerance:)` | `Clock.sleep(until:)` (async) for suspension; `Clock.accurateSleep` covers the exact-deadline end; cooperative-wakeup `tolerance` has no sync/async one-shot equivalent and is omitted |
/// | `clock.measure(work)` | `Clock.measure(work)` (sync and async overloads) |
/// | `Instant.advanced(by:)` / `duration(to:)` | same names, same semantics |
/// | `ContinuousClock` vs `SuspendingClock` | one clock: `CLOCK_MONOTONIC` (excludes suspend; daemon hosts don't sleep — documented, not abstracted) |
/// | `Task.sleep` | omitted: needs an async task runtime, absent on bare metal |
/// | `Duration` attosecond components | omitted by design: `Int64` nanos cover ±292y; sub-nanosecond precision is below every backend's resolution |
///
/// ### Edge cases (read before depending on time)
/// - **Granularity**: consecutive `now()` calls can return *identical* values
///   (measured: even high-res clocks repeat). Never assert strict increase on
///   live time; consult `minimumResolution` for tick distinguishability.
/// - **Overshoot**: `sleep` wakes *at least* `duration` late by scheduler
///   granularity (~0.3ms measured for 1ms). Pass tolerances, not exacto knives.
/// - **Suspend**: `CLOCK_MONOTONIC` stops during system sleep (unlike Apple's
///   `ContinuousClock`, which is boot-time-based). Irrelevant for always-awake
///   daemon hosts; wrong clock for laptop-wall-time accounting.
/// - **Cross-boot**: instants are opaque and epoch-unspecified. Never persist,
///   serialize, or compare across launches.
/// - **Reversal**: virtualization/hardware bugs can violate monotonicity;
///   `durationSince` saturates to `.zero`, `checkedDurationSince` reports `nil`.
///
/// Single-owner rule (same contract as `Panic.handler`): the hosted default
/// is installed at startup; swap only under serialized test scopes via
/// `withBackend`. No locks anywhere on this path.
public enum Clock {
    #if !CORE_FREESTANDING && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && canImport(Glibc)))
        /// Active backend. Defaults to the host vDSO/clock path (~17ns/read).
        public static nonisolated(unsafe) var backend = ClockBackend(
            nowNanos: hostMonotonicNanos,
            sleepNanos: hostSleepNanos,
            wallNanos: hostWallNanos,
            minimumResolution: hostClockResolution()
        )
    #else
        /// Active backend. Starts unconfigured — install a hardware-timer
        /// hook during device boot before any timing call can fire.
        public static nonisolated(unsafe) var backend = ClockBackend(
            nowNanos: unconfiguredMonotonicNanos,
            sleepNanos: unconfiguredSleepNanos,
            wallNanos: unconfiguredWallNanos
        )
    #endif

    /// The minimum non-zero resolution between two `now()` calls, as reported
    /// by the backend (kernel `clock_getres` on hosted). Ticks closer than
    /// this are indistinguishable — see granularity note above.
    @inlinable
    public static var minimumResolution: Duration {
        backend.minimumResolution
    }

    /// Temporarily installs `newBackend` for `body`, restoring the previous
    /// backend on exit. The virtual-time primitive for deterministic tests.
    @inlinable
    public static func withBackend<R>(_ newBackend: ClockBackend, _ body: () throws -> R) rethrows -> R {
        let previous = Self.backend
        Self.backend = newBackend
        defer { Self.backend = previous }
        return try body()
    }

    /// Sleeps at least `duration`. Zero/negative returns immediately (Go/Odin
    /// convention). Overshoot is scheduler-granularity (~0.3ms measured on
    /// macOS for a 1ms sleep) — pass a tolerance, not an exacto knife.
    @inlinable
    public static func sleep(_ duration: Duration) {
        if duration.nanoseconds <= 0 { return }
        backend.sleepNanos(UInt64(bitPattern: duration.nanoseconds))
    }

    /// Measures the elapsed time to execute `work` (stdlib `measure` parity).
    @inlinable
    public static func measure(_ work: () throws -> Void) rethrows -> Duration {
        let start = Instant.now()
        try work()
        return start.elapsed()
    }

    /// Accurate sleep: bulk-sleeps to within a spin threshold of the deadline,
    /// then busy-spins on `now()` for the remainder (Odin `accurate_sleep`
    /// pattern, ~µs accuracy on Linux). Burns CPU — never use in an event
    /// loop or on battery; that is what `sleep` is for.
    ///
    /// - Parameters:
    ///   - duration: Total time to wait. Zero/negative returns immediately.
    ///   - spinThreshold: How close to the deadline to switch from sleeping to
    ///     spinning. Larger burns more CPU but absorbs scheduler overshoot.
    @inlinable
    public static func accurateSleep(_ duration: Duration, spinThreshold: Duration = .milliseconds(1)) {
        if duration.nanoseconds <= 0 { return }
        let deadline = Instant.now().advanced(by: duration)
        let bulk = duration.nanoseconds - spinThreshold.nanoseconds
        if bulk > 0 {
            backend.sleepNanos(UInt64(bitPattern: bulk))
        }
        while Instant.now() < deadline {
            // Intentional busy-spin: do not yield, do not relax.
        }
    }
}
