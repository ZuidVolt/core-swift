// Sources/Core/Time/ClockAsync.swift
//
// Async clock APIs. Hosted-only (`#if !Embedded`): suspension needs the Swift
// concurrency task runtime, which does not exist on bare metal. Firmware
// waits with synchronous `Clock.sleep` / `accurateSleep` (or its own
// timer-interrupt scheduler) instead.

#if !Embedded
    extension Clock {
        /// Async sleep for at least `duration` (stdlib `sleep(for:)` parity,
        /// minus cooperative-wakeup `tolerance`, which has no meaning for a
        /// one-shot suspension — see `Clock.sleep` docs).
        ///
        /// Backend note: suspension goes through `Task.sleep`, *not* the
        /// installed `ClockBackend` — virtual time does not advance async
        /// sleepers. Deterministic tests should prefer sync `Clock.sleep`
        /// under `withBackend`; use this for real-time suspension only.
        ///
        /// Throws `CancellationError` if the task is cancelled while
        /// suspended. Zero/negative durations return immediately.
        ///
        /// Untyped `throws`: `Task.sleep` itself is untyped in the stdlib,
        /// so narrowing to `throws(CancellationError)` would require `as!`
        /// (a trap) to satisfy the compiler. The per-throw box is the
        /// honest price of the stdlib boundary; cancellation still
        /// propagates (verified: `waitForExit` unwinds on cancel).
        @diagnose(
            UntypedThrows, as: ignored, reason: "Task.sleep is untyped in the stdlib; narrowing needs as! (a trap)")
        public static func sleep(for duration: Duration) async throws {
            if duration.nanoseconds <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(bitPattern: duration.nanoseconds))
        }

        /// Async sleep until `deadline` (stdlib `sleep(until:)` parity).
        /// Past deadlines return immediately without suspending. Same
        /// backend note as `sleep(for:)`: virtual time does not apply here.
        /// Same untyped-`throws` position as `sleep(for:)` above: `Task.sleep`
        /// is untyped in the stdlib, so narrowing needs `as!` (a trap).
        @diagnose(
            UntypedThrows, as: ignored, reason: "Task.sleep is untyped in the stdlib; narrowing needs as! (a trap)")
        public static func sleep(until deadline: Instant) async throws {
            let remaining = deadline.durationSince(Instant.now())
            if remaining.isZero { return }
            try await Task.sleep(nanoseconds: UInt64(bitPattern: remaining.nanoseconds))
        }

        /// Async measure: elapsed time to execute `work` (stdlib parity).
        public static func measure<E: Error>(_ work: () async throws(E) -> Void) async rethrows -> Duration {
            let start = Instant.now()
            try await work()
            return start.elapsed()
        }
    }
#endif
