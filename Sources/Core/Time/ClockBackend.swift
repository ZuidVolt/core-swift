/// Resolution and frequency scale of a clock backend.
public enum ClockResolution: Sendable, BitwiseCopyable, Equatable, Hashable {
    case nanoseconds  // 1 GHz (Darwin, Linux host OS)
    case microseconds  // 1 MHz (RP2040, ESP32)
    case milliseconds  // 1 kHz (Cortex-M SysTick)
    case custom(frequencyHz: UInt64)
}

/// Reads the current monotonic time in ticks. C-convention so firmware
/// can install a `SysTick`/timer-register reader with zero ARC.
public typealias MonotonicNowHook = @convention(c) () -> UInt64

/// Sleeps at least `ticks` units. C-convention, same rationale.
public typealias SleepTicksHook = @convention(c) (UInt64) -> Void
public typealias SleepNanosHook = SleepTicksHook

/// Reads the current wall time as ticks since the Unix epoch.
/// C-convention so firmware with an RTC can install a reader with zero ARC.
/// May jump forwards or backwards (NTP steps, manual sets) — callers must
/// use the fallible `UnixMoment` differencing, never assume monotonicity.
public typealias WallTicksHook = @convention(c) () -> Int64
public typealias WallNowHook = WallTicksHook

/// The installed timing backend: resolution plus function pointers and opaque context.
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
public struct ClockBackend: Copyable, @unchecked Sendable {
    public var resolution: ClockResolution
    public var nowTicks: MonotonicNowHook
    public var sleepTicks: SleepTicksHook
    public var wallTicks: WallTicksHook
    public var minimumResolution: Duration
    public var context: UnsafeMutableRawPointer?

    @inlinable
    public var nowNanos: MonotonicNowHook {
        get { nowTicks }
        set { nowTicks = newValue }
    }

    @inlinable
    public var sleepNanos: SleepTicksHook {
        get { sleepTicks }
        set { sleepTicks = newValue }
    }

    @inlinable
    public var wallNanos: WallTicksHook {
        get { wallTicks }
        set { wallTicks = newValue }
    }

    @inlinable
    public init(
        resolution: ClockResolution = .nanoseconds,
        nowTicks: MonotonicNowHook,
        sleepTicks: SleepTicksHook,
        wallTicks: WallTicksHook,
        minimumResolution: Duration = .microseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) {
        self.resolution = resolution
        self.nowTicks = nowTicks
        self.sleepTicks = sleepTicks
        self.wallTicks = wallTicks
        self.minimumResolution = minimumResolution
        self.context = context
    }

    @inlinable
    public init(
        nowNanos: MonotonicNowHook,
        sleepNanos: SleepNanosHook,
        wallNanos: WallNowHook,
        minimumResolution: Duration = .microseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) {
        self.init(
            resolution: .nanoseconds,
            nowTicks: nowNanos,
            sleepTicks: sleepNanos,
            wallTicks: wallNanos,
            minimumResolution: minimumResolution,
            context: context
        )
    }

    @inlinable
    public static func nanoseconds(
        nowTicks: MonotonicNowHook,
        sleepTicks: SleepTicksHook,
        wallTicks: WallTicksHook,
        minimumResolution: Duration = .nanoseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) -> Self {
        Self(
            resolution: .nanoseconds,
            nowTicks: nowTicks,
            sleepTicks: sleepTicks,
            wallTicks: wallTicks,
            minimumResolution: minimumResolution,
            context: context
        )
    }

    @inlinable
    public static func microseconds(
        nowTicks: MonotonicNowHook,
        sleepTicks: SleepTicksHook,
        wallTicks: WallTicksHook,
        minimumResolution: Duration = .microseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) -> Self {
        Self(
            resolution: .microseconds,
            nowTicks: nowTicks,
            sleepTicks: sleepTicks,
            wallTicks: wallTicks,
            minimumResolution: minimumResolution,
            context: context
        )
    }

    @inlinable
    public static func milliseconds(
        nowTicks: MonotonicNowHook,
        sleepTicks: SleepTicksHook,
        wallTicks: WallTicksHook,
        minimumResolution: Duration = .milliseconds(1),
        context: UnsafeMutableRawPointer? = nil
    ) -> Self {
        Self(
            resolution: .milliseconds,
            nowTicks: nowTicks,
            sleepTicks: sleepTicks,
            wallTicks: wallTicks,
            minimumResolution: minimumResolution,
            context: context
        )
    }
}

#if CORE_FREESTANDING || Embedded || hasFeature(Embedded) || arch(arm) || !(canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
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
    #if !Embedded
        /// Task-local scoped clock backend for concurrency isolation.
        @TaskLocal
        public static var localBackend: ClockBackend?
    #endif

    #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// Default process-wide host clock backend.
        public static nonisolated(unsafe) var defaultBackend = ClockBackend(
            resolution: .nanoseconds,
            nowTicks: hostMonotonicNanos,
            sleepTicks: hostSleepNanos,
            wallTicks: hostWallNanos,
            minimumResolution: hostClockResolution()
        )
    #else
        /// Default process-wide clock backend. Starts unconfigured on embedded firmware.
        public static nonisolated(unsafe) var defaultBackend = ClockBackend(
            resolution: .nanoseconds,
            nowTicks: unconfiguredMonotonicNanos,
            sleepTicks: unconfiguredSleepNanos,
            wallTicks: unconfiguredWallNanos
        )
    #endif

    /// The active clock backend.
    ///
    /// When executing within a `withBackend` scope, returns the scoped Task-local
    /// backend. Otherwise, returns the process-wide `defaultBackend`.
    @inlinable
    public static var backend: ClockBackend {
        get {
            #if !Embedded
                if let local = localBackend {
                    return local
                }
            #endif
            return defaultBackend
        }
        set {
            defaultBackend = newValue
        }
    }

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
    public static func withBackend<R, E: Error>(_ newBackend: ClockBackend, _ body: () throws(E) -> R) rethrows -> R {
        #if !Embedded
            return try $localBackend.withValue(newBackend) {
                try body()
            }
        #else
            let previous = defaultBackend
            defaultBackend = newBackend
            defer { defaultBackend = previous }
            return try body()
        #endif
    }

    /// Sleeps at least `duration`. Zero/negative returns immediately (Go/Odin
    /// convention). Overshoot is scheduler-granularity (~0.3ms measured on
    /// macOS for a 1ms sleep) — pass a tolerance, not an exacto knife.
    @inlinable
    public static func sleep(_ duration: Duration) {
        if duration.nanoseconds <= 0 { return }
        switch backend.resolution {
        case .nanoseconds:
            backend.sleepTicks(UInt64(bitPattern: duration.nanoseconds))
        case .microseconds:
            let us = duration.asMicros
            if us > 0 {
                backend.sleepTicks(UInt64(bitPattern: us))
            }
        case .milliseconds:
            let ms = duration.asMillis
            if ms > 0 {
                backend.sleepTicks(UInt64(bitPattern: ms))
            }
        case .custom(let freq):
            let ticks = (UInt64(bitPattern: duration.nanoseconds) &* freq) / 1_000_000_000
            if ticks > 0 {
                backend.sleepTicks(ticks)
            }
        }
    }

    /// Measures the elapsed time to execute `work` (stdlib `measure` parity).
    @inlinable
    public static func measure<E: Error>(_ work: () throws(E) -> Void) rethrows -> Duration {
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
        let bulk = duration - spinThreshold
        if bulk.nanoseconds > 0 {
            sleep(bulk)
        }
        while Instant.now() < deadline {
            // Intentional busy-spin: do not yield, do not relax.
        }
    }
}
