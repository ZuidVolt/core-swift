// Sources/Core/Time/Stopwatch.swift

/// Measures accumulated run time across multiple start/stop cycles (Odin
/// `Stopwatch` shape). While running, `elapsed()` includes the open interval;
/// `stop()` banks it; `reset()` zeroes everything.
///
/// Copyable value: snapshot it mid-run without disturbing the original.
public struct Stopwatch: Copyable, BitwiseCopyable, Sendable {
    @usableFromInline
    internal var running: Bool

    @usableFromInline
    internal var startTime: Instant

    @usableFromInline
    internal var accumulation: Duration

    @inlinable
    public init() {
        self.running = false
        self.startTime = Instant(rawNanos: 0)
        self.accumulation = .zero
    }

    /// Starts counting. Restarting a running stopwatch is a no-op.
    @inlinable
    public mutating func start() {
        if !running {
            running = true
            startTime = Instant.now()
        }
    }

    /// Banks the open interval and stops counting. Stopping a stopped
    /// stopwatch is a no-op.
    @inlinable
    public mutating func stop() {
        if running {
            accumulation += startTime.elapsed()
            running = false
        }
    }

    /// Zeroes the accumulation and stops counting.
    @inlinable
    public mutating func reset() {
        accumulation = .zero
        running = false
    }

    /// Total accumulated time, including the open interval while running.
    @inlinable
    public func elapsed() -> Duration {
        running ? accumulation + startTime.elapsed() : accumulation
    }

    @inlinable
    public var isRunning: Bool { running }
}
