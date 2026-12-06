import CoreCxx
import Foundation
import PropertyBased
import Testing

@testable import Core

// Virtual clock state for deterministic backend tests. Advanced only by the
// virtual hooks below — time stands still unless the test says otherwise.
// Sleeping advances wall time too (the physical model: real sleeps age both).
nonisolated(unsafe) var virtualNanos: UInt64 = 0
nonisolated(unsafe) var virtualWallNanos: Int64 = 1_700_000_000_000_000_000

private func virtualNow() -> UInt64 { virtualNanos }

private func virtualWall() -> Int64 { virtualWallNanos }

private func virtualSleep(_ nanos: UInt64) {
    virtualNanos += nanos
    virtualWallNanos += Int64(nanos)
}

nonisolated(unsafe) var virtualMicros: UInt64 = 0
private func virtualNowMicros() -> UInt64 { virtualMicros }
private func virtualSleepMicros(_ us: UInt64) { virtualMicros += us }
private func virtualWallMicros() -> Int64 { Int64(virtualMicros) }

private func withVirtualClock<R>(resolution: Duration = .nanoseconds(1), _ body: () throws -> R) rethrows -> R {
    virtualNanos = 1_000_000_000
    virtualWallNanos = 1_700_000_000_000_000_000
    let backend = ClockBackend(
        nowNanos: virtualNow, sleepNanos: virtualSleep, wallNanos: virtualWall,
        minimumResolution: resolution)
    return try Clock.withBackend(backend, body)
}

// Single serialized suite: every test here shares the global Clock.backend
// (host or virtual). Parallel execution would let a virtual-clock swap fire
// mid-read in a host-clock test and fake a monotonicity violation.
@Suite("Time Tests", .serialized)
struct TimeTests {

    @Test("Host capability selection matches Swift and C++ configuration")
    func testHostCapabilitySelection() {
        #if !CORE_FREESTANDING && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
            #expect(CORE_HAS_HOST_SERVICES == 1)
            #expect(
                unsafeBitCast(Allocator.default.proc, to: UInt.self)
                    == unsafeBitCast(Allocator.system.proc, to: UInt.self))
            #expect(Clock.backend.nowNanos() > 0)
        #else
            #expect(CORE_HAS_HOST_SERVICES == 0)
            #expect(
                unsafeBitCast(Allocator.default.proc, to: UInt.self)
                    == unsafeBitCast(Allocator.uninitialized.proc, to: UInt.self))
            #expect(core_virtual_reserve(4096) == nil)
            #expect(Clock.minimumResolution == Duration.microseconds(1))
            #expect(FS.File.defaultBackend.getErrno() == 0)
        #endif
        withVirtualClock {
            #expect(Clock.measure { Clock.sleep(Duration.seconds(2)) } == Duration.seconds(2))
        }
        #expect(FS.File.defaultBackend.platform == IO.Platform.current)
    }

    #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
        @Test("VirtualIO real waits do not advance the installed virtual clock")
        func testVirtualIOHostWait() {
            withVirtualClock {
                let io = VirtualIO()
                let reactor = io.reactorCreate(cloexec: 1)
                var event = VirtualIO.VirtualReactor.Event(token: 0, flags: 0, error: 0)
                let before = virtualNanos
                let wallBefore = virtualWallNanos
                let result = withUnsafeMutablePointer(to: &event) { pointer in
                    io.reactorPoll(reactorFd: reactor, events: pointer, maxEvents: 1, timeoutNanos: 1)
                }
                #expect(result == 0)
                #expect(virtualNanos == before)
                #expect(virtualWallNanos == wallBefore)
            }
        }
    #endif

    @Test("Duration unit constructors and accessors")
    func testDurationUnits() {
        #expect(Duration.seconds(5).nanoseconds == 5_000_000_000)
        #expect(Duration.milliseconds(2).nanoseconds == 2_000_000)
        #expect(Duration.microseconds(3).nanoseconds == 3_000)
        #expect(Duration.minutes(1).nanoseconds == 60_000_000_000)
        #expect(Duration.hours(1).nanoseconds == 3_600_000_000_000)
        #expect(Duration.days(1).nanoseconds == 86_400_000_000_000)
        #expect(Duration.seconds(5).asMillis == 5_000)
        #expect(Duration.milliseconds(1500).asSecs == 1)
        #expect(Duration.seconds(-5).asSecs == -5)
        #expect(abs(Duration.milliseconds(1500).asSeconds - 1.5) < 0.000_001)
        #expect(Duration.zero.isZero)
        #expect(Duration.seconds(-1).isNegative)
        #expect(Duration.seconds(-3).magnitude == Duration.seconds(3))
        #expect(Duration(nanoseconds: Int64.min).magnitude == Duration(nanoseconds: Int64.max))
    }

    @Test("Duration arithmetic, comparison, saturation boundaries")
    func testDurationArithmetic() {
        #expect(Duration.seconds(1) + Duration.seconds(2) == Duration.seconds(3))
        #expect(Duration.seconds(3) - Duration.seconds(1) == Duration.seconds(2))
        #expect(Duration.seconds(2) * 3 == Duration.seconds(6))
        #expect(-Duration.seconds(1) == Duration(nanoseconds: -1_000_000_000))
        #expect(Duration.seconds(1) < Duration.seconds(2))

        let max = Duration(nanoseconds: Int64.max)
        let min = Duration(nanoseconds: Int64.min)
        #expect(max.addingSaturating(Duration.seconds(1)) == max)
        #expect(min.addingSaturating(Duration(nanoseconds: -1)) == min)
        #expect(max.subtractingSaturating(Duration(nanoseconds: -1)) == max)
        #expect(min.subtractingSaturating(Duration.seconds(1)) == min)
        #expect(max.checkedAdd(Duration.seconds(1)) == nil)
        #expect(min.checkedSub(Duration.seconds(1)) == nil)
        #expect(Duration.seconds(1).checkedAdd(Duration.seconds(2)) == Duration.seconds(3))
    }

    @Test("Duration small-range add/sub round-trip property")
    func testDurationAddSubRoundTrip() async {
        let gen = Gen.int(in: -1_000_000_000_000...1_000_000_000_000).map { Int64($0) }
        await propertyCheck(input: gen, gen) { a, b in
            let da = Duration(nanoseconds: a)
            let db = Duration(nanoseconds: b)
            #expect((da + db) - db == da)
            #expect(da + db == db + da)
        }
    }

    @Test("Duration float constructors round and saturate")
    func testDurationFloatConstructors() {
        #expect(Duration.floatSeconds(1.5) == Duration.milliseconds(1500))
        #expect(Duration.floatMilliseconds(0.5) == Duration.microseconds(500))
        #expect(Duration.floatSeconds(0.1).nanoseconds == 100_000_000)
        #expect(Duration.floatSeconds(Double.infinity) == Duration(nanoseconds: Int64.max))
        #expect(Duration.floatSeconds(-Double.infinity) == Duration(nanoseconds: Int64.min))
        #expect(Duration.floatSeconds(Double.nan) == .zero)
        #expect(Duration.floatMilliseconds(Double.nan) == .zero)
    }

    @Test("Clock.minimumResolution is positive; virtual backend overrides it")
    func testMinimumResolution() {
        #expect(Clock.minimumResolution.nanoseconds > 0)
        #expect(Clock.minimumResolution < Duration.seconds(1))
        withVirtualClock(resolution: Duration.nanoseconds(42)) {
            #expect(Clock.minimumResolution == Duration.nanoseconds(42))
        }
        #expect(Clock.minimumResolution.nanoseconds > 0)
    }

    @Test("Clock.measure times its closure")
    func testMeasure() {
        // Exact on the virtual clock; smoke (non-negative, fast) on host.
        withVirtualClock {
            let elapsed = Clock.measure {
                Clock.sleep(Duration.seconds(4))
            }
            #expect(elapsed == Duration.seconds(4))
        }
        let host = Clock.measure {}
        #expect(host >= .zero)
    }

    @Test("Instant.duration(to:) matches flipped durationSince")
    func testDurationTo() {
        withVirtualClock {
            let start = Instant.now()
            Clock.sleep(Duration.seconds(2))
            let end = Instant.now()
            #expect(start.duration(to: end) == end.durationSince(start))
            #expect(start.duration(to: end) == Duration.seconds(2))
        }
    }

    @Test("Duration layout: 8 bytes, bitwise-relocatable through List")
    func testDurationLayout() {
        #expect(MemoryLayout<Duration>.size == 8)
        #expect(MemoryLayout<Duration>.stride == 8)
        #expect(MemoryLayout<Instant>.size == 8)
        #expect(MemoryLayout<Stopwatch>.size == 24)
        var list = List<Duration>(capacity: 4)
        list.append(Duration.seconds(1))
        list.append(Duration.seconds(2))
        #expect(list.count == 2)
        #expect(list[1] == Duration.seconds(2))
    }

    @Test("Instant now/elapsed are non-negative on the host backend")
    func testHostNow() {
        let start = Instant.now()
        #expect(start.elapsed().nanoseconds >= 0)
        #expect(Instant.now() >= start)
    }

    @Test("Reversed instants saturate, checked variant reports nil")
    func testReversal() {
        // Deterministic separation via the virtual clock: consecutive host
        // reads can return identical ticks, which would fake a pass.
        withVirtualClock {
            let early = Instant.now()
            Clock.sleep(Duration.seconds(1))
            let late = Instant.now()
            #expect(late.durationSince(early) == Duration.seconds(1))
            #expect(early.durationSince(late) == .zero)
            #expect(early.checkedDurationSince(late) == nil)
            #expect(late.checkedDurationSince(early) == Duration.seconds(1))
            #expect((late - early) == Duration.seconds(1))
            #expect((early - late) == .zero)
        }
    }

    @Test("Instant advance and deadline arithmetic")
    func testAdvance() {
        withVirtualClock {
            let t0 = Instant.now()
            let t1 = t0.advanced(by: Duration.seconds(10))
            #expect(t1 > t0)
            #expect((t0 + Duration.seconds(10)) == t1)
            #expect(t1.durationSince(t0) == Duration.seconds(10))
            #expect(t0.checkedAdvanced(by: Duration.seconds(1)) != nil)
            // Int64.min has no positive counterpart: always unsatisfiable.
            #expect(t0.checkedAdvanced(by: Duration(nanoseconds: Int64.min)) == nil)
        }
    }

    @Test("Virtual clock: deterministic elapsed and sleep")
    func testVirtualClock() {
        withVirtualClock {
            let t0 = Instant.now()
            Clock.sleep(Duration.seconds(5))
            #expect(t0.elapsed() == Duration.seconds(5))
            let t1 = Instant.now()
            #expect(t1.durationSince(t0) == Duration.seconds(5))
        }
    }

    @Test("Backend restoration on scope exit")
    func testBackendRestoration() {
        withVirtualClock {
            Clock.sleep(Duration.seconds(7))
        }
        let frozen = virtualNanos
        // Host backend restored: a real sleep must not advance virtual time.
        Clock.sleep(Duration.milliseconds(2))
        #expect(virtualNanos == frozen)
    }

    @Test("Monotonicity smoke: 10k host samples non-decreasing")
    func testMonotonicSmoke() {
        var prev = Instant.now()
        for _ in 0..<10_000 {
            let cur = Instant.now()
            #expect(cur >= prev)
            prev = cur
        }
    }

    @Test("Zero and negative sleeps return immediately")
    func testNonPositiveSleep() {
        Clock.sleep(.zero)
        Clock.sleep(Duration.seconds(-1))
    }

    @Test("Short sleep waits at least the requested duration")
    func testShortSleep() {
        let start = Instant.now()
        Clock.sleep(Duration.milliseconds(5))
        let elapsed = start.elapsed()
        #expect(elapsed >= Duration.milliseconds(5))
        #expect(elapsed < Duration.seconds(5))
    }

    @Test("Accurate sleep meets its deadline")
    func testAccurateSleep() {
        let start = Instant.now()
        Clock.accurateSleep(Duration.milliseconds(2), spinThreshold: Duration.microseconds(500))
        #expect(start.elapsed() >= Duration.milliseconds(2))
    }

    @Test("Stopwatch banks exact virtual time across runs")
    func testVirtualStopwatch() {
        withVirtualClock {
            var sw = Stopwatch()
            #expect(sw.elapsed() == .zero)
            sw.start()
            Clock.sleep(Duration.seconds(3))
            sw.stop()
            #expect(sw.elapsed() == Duration.seconds(3))
            Clock.sleep(Duration.seconds(10))
            #expect(sw.elapsed() == Duration.seconds(3))
            sw.start()
            Clock.sleep(Duration.seconds(2))
            #expect(sw.elapsed() == Duration.seconds(5))
            sw.reset()
            #expect(sw.elapsed() == .zero)
            #expect(!sw.isRunning)
        }
    }

    @Test("Restarting a running stopwatch is a no-op")
    func testRestartNoop() {
        withVirtualClock {
            var sw = Stopwatch()
            sw.start()
            Clock.sleep(Duration.seconds(1))
            sw.start()
            Clock.sleep(Duration.seconds(1))
            sw.stop()
            #expect(sw.elapsed() == Duration.seconds(2))
        }
    }

    @Test("Async sleep(for:) waits at least the requested duration")
    func testAsyncSleepFor() async throws {
        let start = Instant.now()
        try await Clock.sleep(for: Duration.milliseconds(5))
        #expect(start.elapsed() >= Duration.milliseconds(5))
    }

    @Test("Async sleep(for:) with non-positive duration returns immediately")
    func testAsyncSleepNonPositive() async throws {
        try await Clock.sleep(for: .zero)
        try await Clock.sleep(for: Duration.seconds(-1))
    }

    @Test("Async sleep(until:) honors past and near-future deadlines")
    func testAsyncSleepUntil() async throws {
        // Past deadline: no suspension.
        try await Clock.sleep(until: Instant.now() - Duration.seconds(10))
        // Near-future deadline: real suspension, bounded.
        let start = Instant.now()
        try await Clock.sleep(until: start + Duration.milliseconds(5))
        #expect(start.elapsed() >= Duration.milliseconds(5))
    }

    @Test("Async sleep honors task cancellation")
    func testAsyncSleepCancellation() async {
        let task = Task {
            try await Clock.sleep(for: Duration.seconds(60))
        }
        task.cancel()
        do {
            try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // Expected path.
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("Async measure times its closure")
    func testAsyncMeasure() async throws {
        let elapsed = await Clock.measure {
            try? await Clock.sleep(for: Duration.milliseconds(5))
        }
        #expect(elapsed >= Duration.milliseconds(5))
    }

    @Test("WallClock.now tracks the host epoch")
    func testWallNow() {
        let moment = WallClock.now()
        // Sanity: between 2020 and 2100.
        #expect(moment.epochSeconds > 1_577_836_800)
        #expect(moment.epochSeconds < 4_102_444_800)
        #expect(moment.asSeconds > 0)
    }

    @Test("UnixMoment reversal policy: saturate by default, nil when checked")
    func testWallReversal() {
        withVirtualClock {
            let early = WallClock.now()
            Clock.sleep(Duration.seconds(10))
            let late = WallClock.now()
            #expect(late.durationSince(early) == Duration.seconds(10))
            #expect(late.checkedDurationSince(early) == Duration.seconds(10))
            #expect(early.durationSince(late) == .zero)
            #expect(early.checkedDurationSince(late) == nil)
            #expect((late - early) == Duration.seconds(10))
            #expect(late.duration(to: early) == .zero)
            #expect(early.duration(to: late) == Duration.seconds(10))
        }
    }

    @Test("UnixMoment advance, operators, comparison")
    func testWallAdvance() {
        let t0 = UnixMoment(epochNanos: 1_700_000_000_000_000_000)
        #expect((t0 + Duration.seconds(60)).epochSeconds == t0.epochSeconds + 60)
        #expect((t0 - Duration.seconds(60)).epochSeconds == t0.epochSeconds - 60)
        #expect(t0.advanced(by: Duration.seconds(1)) > t0)
        #expect(t0.checkedAdvanced(by: Duration(nanoseconds: Int64.max)) == nil)
        #expect(t0 < t0 + Duration.seconds(1))
    }

    #if FoundationInterop && !Embedded
        @Test("Date bridge round-trips to sub-microsecond precision")
        func testDateBridge() {
            let date = Foundation.Date()
            let moment = UnixMoment(date)
            #expect(abs(moment.asDate.timeIntervalSince(date)) < 0.000_001)
            // Whole seconds survive Double exactly (1.7e9 << 2^53); nanoseconds
            // do not (1.7e18 >> 2^53) — the bridge is log-line-precise, not exact.
            #expect(UnixMoment(moment.asDate).epochSeconds == moment.epochSeconds)
        }

        @Test("TimeInterval bridge matches floatSeconds policy")
        func testTimeIntervalBridge() {
            #expect(Duration(timeInterval: 1.5) == Duration.floatSeconds(1.5))
            #expect(abs(Duration.seconds(2).timeInterval - 2.0) < 0.000_000_001)
        }
    #endif

    @Test("Duration division matches Foundation Duration division")
    func testDurationDivisionParity() {
        #expect(Duration.seconds(3) / Duration.seconds(2) == 1.5)
        #expect(Duration.milliseconds(1) / Duration.seconds(2) == 0.0005)
        // Behavioral agreement with the stdlib type on identical inputs.
        let ours = Duration.milliseconds(750) / Duration.seconds(2)
        let theirs = Swift::Duration.milliseconds(750) / Swift::Duration.seconds(2)
        #expect(ours == theirs)
        #expect((Duration.seconds(1) / Duration.zero).isInfinite)
        #expect((Duration.zero / Duration.zero).isNaN)
    }

    @Test("Instant intervals agree with ContinuousClock within tolerance")
    func testInstantFoundationAgreement() {
        let ours0 = Instant.now()
        let theirs0 = ContinuousClock.now
        Thread.sleep(forTimeInterval: 0.05)
        let ours1 = Instant.now()
        let theirs1 = ContinuousClock.now
        let ours = ours1.durationSince(ours0)
        let theirs = theirs0.duration(to: theirs1)
        // Different kernel clocks (MONOTONIC vs UPTIME_RAW): agreement to
        // 50ms proves the same physical interval, not bit identity.
        let theirsNanos =
            theirs.components.seconds * 1_000_000_000 + theirs.components.attoseconds / 1_000_000_000
        let theirsAsOurs = Duration(nanoseconds: theirsNanos)
        let delta = ours > theirsAsOurs ? ours - theirsAsOurs : theirsAsOurs - ours
        #expect(delta < Duration.milliseconds(50))
        #expect(ours >= Duration.milliseconds(40))
    }

    @Test("Clock.measure agrees with ContinuousClock.measure on shared work")
    func testMeasureParity() {
        let work = { Thread.sleep(forTimeInterval: 0.01) }
        let ours = Clock.measure(work)
        let theirs = ContinuousClock().measure(work)
        #expect(ours >= Duration.milliseconds(8))
        let theirsNanos =
            theirs.components.seconds * 1_000_000_000 + theirs.components.attoseconds / 1_000_000_000
        let theirsAsOurs = Duration(nanoseconds: theirsNanos)
        let delta = ours > theirsAsOurs ? ours - theirsAsOurs : theirsAsOurs - ours
        #expect(delta < Duration.milliseconds(50))
    }

    @Test("Microsecond resolution backend processes ticks and durations natively")
    func testMicrosecondClockBackend() {
        virtualMicros = 500_000
        let backend = ClockBackend.microseconds(
            nowTicks: virtualNowMicros,
            sleepTicks: virtualSleepMicros,
            wallTicks: virtualWallMicros,
            minimumResolution: .microseconds(1)
        )
        Clock.withBackend(backend) {
            let t0 = Instant.now()
            #expect(t0.rawTicks == 500_000)
            #expect(t0.rawNanos == 500_000_000)

            Clock.sleep(.microseconds(150))
            #expect(virtualMicros == 500_150)

            let t1 = Instant.now()
            #expect(t1.ticksSince(t0) == 150)
            #expect(t0.elapsedTicks() == 150)
            #expect(t1.durationSince(t0) == Duration.microseconds(150))

            let advanced = t0.advanced(by: .microseconds(50))
            #expect(advanced.rawTicks == 500_050)

            let wall = WallClock.now()
            #expect(wall.epochNanos == 500_150_000)
        }
    }
}
